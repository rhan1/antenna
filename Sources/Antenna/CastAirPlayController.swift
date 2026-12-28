import AntennaCore
import AppKit
import AVFoundation
import AVKit
import os

@MainActor
final class CastAirPlayController: NSObject, @preconcurrency AVRoutePickerViewDelegate, NSPopoverDelegate {
    /// Owned by this controller. Route, playback, and audio changes go through the controller.
    let player = AVPlayer()
    /// On activation, pause local playback synchronously before returning from this callback.
    var onChange: ((Bool, String) -> Void)?
    /// Terminal playback failures end the session and use this callback.
    var onError: ((String) -> Void)?
    /// Return true when the caller loads another version on the same AirPlay route instead of ending it.
    var onStreamFailed: ((String) -> Bool)?
    /// The picker was closed and no TV connected in time.
    var onNoRoute: (() -> Void)?
    /// The TV came back after a channel change had interrupted the route.
    var onRouteBack: (() -> Void)?

    private var state: CastAirPlayState = .idle
    private var playerObserver: NSKeyValueObservation?
    private var itemObserver: NSKeyValueObservation?
    private var itemNotifications: [NSObjectProtocol] = []
    private var routeObserver: NSKeyValueObservation?
    private var routeID: UUID?
    private var pendingRoute: DispatchWorkItem?
    private var pendingReturn: DispatchWorkItem?
    private var playingObserver: NSKeyValueObservation?
    private var loaded: (stream: StreamSource, url: URL)?
    var waitsForRoute: Bool { state.isWaiting }
    var pickerPopover: NSPopover?
    /// Delayed work; a test replaces it to drive time by hand.
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private var audioMuted = true
    private var audioVolume: Float = 1

    // KVO can announce route loss off the main thread. Close the audio gate in the
    // prior callback and keep it closed through any subsequent reactivation of that route.
    private struct RouteAudio {
        var permitsPlayback = false
        var disconnected = false
        /// Antenna replaced the item: losing the route is no disconnection until the new one plays.
        var switching = false
    }
    private var routeAudio: OSAllocatedUnfairLock<RouteAudio>?

    override init() {
        super.init()
        Self.silence(player)
        player.allowsExternalPlayback = false
        player.actionAtItemEnd = .pause
        playerObserver = player.observe(\.status, options: [.new]) { [weak self] player, change in
            guard change.newValue == .failed else { return }
            let message = player.error?.localizedDescription ?? "The AirPlay player failed"
            DispatchQueue.main.async { [weak self] in self?.handle(.failure(message)) }
        }
        playingObserver = player.observe(\.timeControlStatus) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.player.timeControlStatus == .playing, self.externalAudioPermitted else { return }
                self.handle(.playing)
                self.routeAudio?.withLock { $0.switching = false }
            }
        }
    }

    deinit {
        pendingRoute?.cancel()
        pendingReturn?.cancel()
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        Self.silence(player)
        player.allowsExternalPlayback = false
    }

    /// Pass the selected stream and optionally the receiver-reachable relay URL supplied by the cast session.
    /// With `adopting`, a picture that is loaded already from the same address stays; returns whether it did.
    @discardableResult
    func prepare(stream: StreamSource, title: String, resolvedURL: URL? = nil, adopting: Bool = false) -> Bool {
        let url = resolvedURL ?? stream.url
        if adopting, let loaded, loaded == (stream, url), itemObserver != nil, player.currentItem?.status != .failed {
            playExternally()
            return true
        }
        loaded = (stream, url)
        var options: [String: Any] = [:]
        if resolvedURL == nil {
            if let userAgent = stream.userAgent, !userAgent.isEmpty {
                options[AVURLAssetHTTPUserAgentKey] = userAgent
            }
            let headers = stream.httpHeaders
            if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        }
        prepare(asset: AVURLAsset(url: url, options: options), title: title)
        return false
    }

    private func prepare(asset: AVURLAsset, title: String) {
        Self.silence(player)
        _ = state.handle(.prepare)
        guard player.status != .failed else {
            handle(.failure(player.error?.localizedDescription ?? "The AirPlay player failed"))
            return
        }

        stopObservingItem()
        let item = AVPlayerItem(asset: asset)
        observeItem(item, title: title)
        _ = state.handle(.itemReplaced)
        if state.isConnected { routeAudio?.withLock { $0.switching = true } }
        player.replaceCurrentItem(with: item)
        playExternally()
        channelChanges()
    }

    /// A TV that is waited for gets the whole time again for another channel.
    func channelChanges() {
        if state.isWaiting { waitForRoute() }
    }

    private func waitForRoute() {
        pendingReturn?.cancel()
        // As in the picker, the route comes back only through playback: roll without sound until it does.
        Self.silence(player)
        player.play()
        let work = DispatchWorkItem { [weak self] in self?.handle(.returnTimeOver) }
        pendingReturn = work
        runLater(CastAirPlayState.returnTime, work)
    }

    /// Present the native control from the AirPlay menu item, anchored to a visible view.
    func showPicker(relativeTo anchor: NSView) {
        guard !Offscreen.isOn else { return }
        guard player.currentItem != nil else { return }
        guard anchor.window?.isVisible == true, !anchor.visibleRect.isEmpty else {
            handle(.failure("An open window is needed to choose an AirPlay device"))
            return
        }
        if let popover = pickerPopover, popover.isShown {
            popover.show(relativeTo: anchor.visibleRect, of: anchor, preferredEdge: .maxY)
            return
        }
        player.allowsExternalPlayback = true
        let picker = AVRoutePickerView(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
        picker.player = player
        picker.delegate = self
        let controller = NSViewController()
        controller.view = picker
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        popover.contentSize = picker.frame.size
        pickerPopover = popover
        popover.show(relativeTo: anchor.visibleRect, of: anchor, preferredEdge: .maxY)
    }

    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        guard pickerPopover?.contentViewController?.view === routePickerView, state != .idle else { return }
        pendingRoute?.cancel()
        guard routeObserver == nil else { return }
        let id = UUID()
        routeID = id
        let audio = OSAllocatedUnfairLock(initialState: RouteAudio())
        routeAudio = audio
        routeObserver = player.observe(\.isExternalPlaybackActive, options: [.initial, .prior, .old, .new]) {
            [weak self] player, change in
            if change.isPrior {
                if change.oldValue ?? player.isExternalPlaybackActive {
                    audio.withLock { $0.permitsPlayback = false }
                    Self.silence(player)
                }
                return
            }
            guard let active = change.newValue else { return }
            let leftExternalRoute = !active && change.oldValue == true
            audio.withLock {
                if leftExternalRoute, !$0.switching { $0.disconnected = true }
                $0.permitsPlayback = active && !$0.disconnected
            }
            if !active { Self.silence(player) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.routeID == id else { return }
                if active {
                    guard self.externalAudioPermitted else { return }
                    let cameBack = self.state.isWaiting
                    if cameBack {
                        self.pendingReturn?.cancel()
                        self.pendingReturn = nil
                        self.routeAudio?.withLock { $0.switching = false }
                    }
                    // The public macOS picker does not expose the selected route's name.
                    self.handle(.routeChanged(active: true, name: nil))
                    if self.routeID == id { self.playExternally() }
                    if cameBack { self.onRouteBack?() }
                } else if leftExternalRoute {
                    if self.state == .prepared {
                        self.handle(.failure("AirPlay disconnected before playback started"))
                    } else {
                        self.handle(.routeChanged(active: false, name: nil))
                        self.channelChanges()
                    }
                }
            }
        }
        if state == .prepared {
            // The route becomes active through playback. Preroll with the audio
            // gate closed; only the external-route callback can enable TV audio.
            Self.silence(player)
            player.play()
        }
    }

    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        // Let AVKit finish dismissing its menu before closing the hosting popover.
        DispatchQueue.main.async { [weak self, weak routePickerView] in
            guard let self, let routePickerView,
                  self.pickerPopover?.contentViewController?.view === routePickerView else { return }
            self.pickerPopover?.close()
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, pickerPopover === popover else { return }
        pickerPopover = nil
        guard state == .prepared else { return }
        guard routeObserver != nil else {
            stop()
            return
        }
        // AVKit reports both selection and cancellation as dismissal. Allow a
        // selected route to connect, then drop unconfirmed playback and say so.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .prepared else { return }
            self.stop()
            self.onNoRoute?()
        }
        pendingRoute = work
        runLater(PlaybackStateMachine.startTimeout, work)
    }

    func setAudio(muted: Bool, volume: Float) {
        audioMuted = muted
        audioVolume = volume.isFinite ? min(max(volume, 0), 1) : 0
        applyAudio()
    }

    func stop() {
        handle(.stop(reason: "AirPlay stopped"))
    }

    private var externalAudioPermitted: Bool {
        player.isExternalPlaybackActive && routeAudio?.withLock { $0.permitsPlayback } == true
    }

    private func playExternally() {
        guard state.isConnected, externalAudioPermitted else { return }
        player.play()
        applyAudio()
    }

    private func applyAudio() {
        // Silent already, and it has to keep rolling.
        if state.isWaiting { return }
        guard state.isConnected, externalAudioPermitted else {
            Self.silence(player)
            return
        }
        player.volume = audioVolume
        player.isMuted = audioMuted
        if !externalAudioPermitted { Self.silence(player) }
    }

    private nonisolated static func silence(_ player: AVPlayer) {
        player.isMuted = true
        player.volume = 0
        player.pause()
    }

    private func handle(_ event: CastAirPlayState.Event) {
        let update = state.handle(event)
        if state == .idle {
            Self.silence(player)
            pendingRoute?.cancel()
            pendingRoute = nil
            pendingReturn?.cancel()
            pendingReturn = nil
            loaded = nil
            routeID = nil
            routeAudio = nil
            routeObserver = nil
            player.allowsExternalPlayback = false
            stopObservingItem()
            player.replaceCurrentItem(with: nil)
            let popover = pickerPopover
            pickerPopover = nil
            popover?.close()
        }
        switch update {
        case .changed(let active, let message):
            pendingRoute?.cancel()
            pendingRoute = nil
            onChange?(active, message)
        case .failed(let message): onError?(message)
        case nil: break
        }
    }

    private func observeItem(_ item: AVPlayerItem, title: String) {
        let failure = title.isEmpty ? "The AirPlay stream could not play" : "Could not play \(title) over AirPlay"
        itemObserver = item.observe(\.status, options: [.new]) { [weak self] item, change in
            guard change.newValue == .failed else { return }
            let message = item.error?.localizedDescription ?? failure
            DispatchQueue.main.async { [weak self] in
                guard let self, self.player.currentItem === item, self.itemObserver != nil else { return }
                self.stopObservingItem()
                if self.onStreamFailed?(message) == true { return }
                self.handle(.failure(message))
            }
        }
        let center = NotificationCenter.default
        itemNotifications = [
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: nil) {
                [weak self] notification in
                let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let message = error?.localizedDescription ?? failure
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.player.currentItem === item, self.itemObserver != nil else { return }
                    self.stopObservingItem()
                    if self.onStreamFailed?(message) == true { return }
                    self.handle(.failure(message))
                }
            },
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.player.currentItem === item, self.itemObserver != nil else { return }
                    self.stopObservingItem()
                    if self.onStreamFailed?("AirPlay stream ended") == true { return }
                    self.handle(.stop(reason: "AirPlay stream ended"))
                }
            },
        ]
    }

    private func stopObservingItem() {
        itemObserver = nil
        for token in itemNotifications { NotificationCenter.default.removeObserver(token) }
        itemNotifications.removeAll()
    }
}
