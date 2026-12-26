import AVFoundation
import AntennaCore
import AppKit

/// Overlay labels never consume a tile's click or contextual menu.
private final class BatmanOverlay: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One independent AVPlayer, including fallback, legible output and view-local diagnostics.
@MainActor
final class BatmanTileView: NSView, AVPlayerItemLegibleOutputPushDelegate {
    let index: Int
    let player = AVPlayer()
    private let video = AVPlayerLayer()
    private let focusBorder = CALayer()
    private let hoverPill = BatmanOverlay()
    private let hoverLabel = NSTextField(labelWithString: "")
    private let muteButton = MuteButtonView()
    private let captionPill = BatmanOverlay()
    private let captionLabel = NSTextField(wrappingLabelWithString: "")
    private let unavailableLabel = NSTextField(labelWithString: "Unavailable")
    private var tracking: NSTrackingArea?
    private var pointerInside = false
    var forcedHover = false { didSet { updateHover() } }
    var audible = false { didSet { focusBorder.isHidden = !audible; muteButton.muted = !audible } }
    var enlarged = false { didSet { applyQuality() } }
    var peakBitrate: Double = 0 { didSet { applyQuality() } }
    private(set) var channel: Channel?
    private(set) var language = ""
    private(set) var unavailable = false
    var unavailableMessage: String { unavailableLabel.stringValue }
    var captionText: String { captionLabel.stringValue }
    var captionVisible: Bool { !captionPill.isHidden }
    private(set) var hasLegibleGroup = false
    private(set) var legibleResolved = false
    /// Broadcast caption text (WebVTT / CEA-608) actually arrived for the current item. HLS items often expose a
    /// legible group with nothing in it, so this, not the group, decides whether live transcription is needed.
    private(set) var receivedBroadcastCaption = false
    /// When captions were last enabled on the current item (grace period before falling back to transcription).
    private(set) var captionsEnabledAt: Date?
    private(set) var stallCount = 0
    private(set) var playbackErrors: [String] = []
    private var firstPlayingMediaTime: Double?
    private var hadPlayed = false
    private var lastStall: Date?
    private var streams: [StreamSource] = []
    private var streamIndex = 0
    private var lastPlayed: StreamSource?
    private var userPick = false
    private var channelTimeout: DispatchWorkItem?
    private var stopped = false
    private var captionsEnabled = false
    private var legibleGroup: AVMediaSelectionGroup?
    private var legibleOutput: AVPlayerItemLegibleOutput?
    private(set) var routeCountry: String?
    private var resolvedURL: URL?
    private var routeTask: Task<Void, Never>?
    private var loadGeneration = 0
    var resolveURL: ((Channel, StreamSource, _ directFailureStatus: Int?) async -> (url: URL, country: String?, failure: String?))?
    var onRecoverRoute: ((Error) -> Bool)?
    /// The channel failed on its region server and was not repaired in place: the next try takes another one.
    var onRouteFailed: (() -> Void)?
    var onReleaseRoute: (() -> Void)?
    static let channelStartTimeout: TimeInterval = 40
    static let startTimeout: TimeInterval = 20
    static let stallTimeout: TimeInterval = 30
    static let retryDelay: TimeInterval = 2
    static let unavailableRetryDelay: TimeInterval = 120
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    var isNetworkAvailable: () -> Bool = { true }
    private var playingSince: TimeInterval?
    private var streamRetried = false
    private var channelRetried = false
    private var retryLoadWork: DispatchWorkItem?
    private var captionTask: Task<Void, Never>?
    private var startupWork: DispatchWorkItem?
    private var stallWork: DispatchWorkItem?
    private(set) var exhausted = false
    var onExhausted: ((Int) -> Void)?
    var onPlaying: ((Int, StreamSource) -> Void)?
    private var retryWork: DispatchWorkItem?
    private var statusObserver: NSKeyValueObservation?
    private var timeObserver: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    var onClick: ((Int, Int) -> Void)?
    var onMuteToggle: ((Int) -> Void)?
    var onSecondClickDown: ((Int) -> Void)?
    var onStall: ((Int) -> Void)?
    var onCaptionAvailabilityChanged: ((Int) -> Void)?
    var contextMenu: (() -> NSMenu)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(index: Int, frame: NSRect) {
        self.index = index
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        player.isMuted = true
        player.volume = 0
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        video.player = player
        video.videoGravity = .resizeAspectFill
        video.masksToBounds = true
        layer?.addSublayer(video)
        focusBorder.borderWidth = 2
        focusBorder.borderColor = NSColor(srgbRed: 46/255, green: 184/255, blue: 176/255, alpha: 1).cgColor
        focusBorder.isHidden = true
        layer?.addSublayer(focusBorder)
        configurePill(hoverPill, opacity: 0.55)
        hoverLabel.font = .systemFont(ofSize: 12, weight: .medium)
        hoverLabel.textColor = .white
        hoverLabel.lineBreakMode = .byTruncatingTail
        hoverPill.addSubview(hoverLabel)
        addSubview(hoverPill)
        muteButton.muted = true
        muteButton.onToggle = { [weak self] in
            guard let self else { return }
            if let onMuteToggle = self.onMuteToggle { onMuteToggle(self.index) }
            else { self.onClick?(self.index, 1) }
        }
        addSubview(muteButton)
        configurePill(captionPill, opacity: 0.6)
        captionLabel.alignment = .center
        captionLabel.textColor = .white
        captionLabel.maximumNumberOfLines = 2
        captionLabel.lineBreakMode = .byWordWrapping
        captionPill.addSubview(captionLabel)
        addSubview(captionPill)
        captionPill.isHidden = true
        unavailableLabel.font = .systemFont(ofSize: 13)
        unavailableLabel.textColor = NSColor.white.withAlphaComponent(0.45)
        unavailableLabel.alignment = .center
        addSubview(unavailableLabel)
        unavailableLabel.isHidden = true
        updateHover()
        timeObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let item = p.currentItem
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self, !self.stopped, let item, self.player.currentItem === item else { return }
                if status != .waitingToPlayAtSpecifiedRate { self.stallWork?.cancel(); self.stallWork = nil }
                if status == .playing {
                    let first = !self.hadPlayed
                    self.hadPlayed = true
                    if self.playingSince == nil { self.playingSince = self.uptime() }
                    if first {
                        self.channelTimeout?.cancel(); self.channelTimeout = nil
                        let stream = self.streams[self.streamIndex]
                        self.lastPlayed = stream
                        self.onPlaying?(self.index, stream)
                    }
                    if self.firstPlayingMediaTime == nil {
                        let time = self.player.currentTime().seconds
                        if time.isFinite {
                            self.firstPlayingMediaTime = time
                            BatmanProof.event("tile \(self.index) first playing \(self.channel?.id ?? "")")
                        }
                    }
                    self.startupWork?.cancel()
                    self.startupWork = nil
                } else if status == .waitingToPlayAtSpecifiedRate, self.hadPlayed { self.noteStall() }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configurePill(_ view: NSView, opacity: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(opacity).cgColor
        view.layer?.cornerRadius = 5
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = bounds
        focusBorder.frame = bounds
        CATransaction.commit()
        // Measure the text itself: a truncating label's intrinsic width can lag a text change.
        let textWidth = ceil((hoverLabel.stringValue as NSString).size(withAttributes: [.font: hoverLabel.font ?? NSFont.systemFont(ofSize: 12, weight: .medium)]).width) + 4
        let pillWidth = min(max(0, bounds.width - 16), textWidth + 14)
        hoverPill.frame = NSRect(x: 8, y: 8, width: pillWidth, height: 25)
        hoverLabel.frame = NSRect(x: 7, y: 4, width: max(0, pillWidth - 14), height: 17)
        muteButton.frame = NSRect(x: bounds.width - 36, y: bounds.height - 36, width: 28, height: 28)
        unavailableLabel.frame = NSRect(x: 0, y: (bounds.height - 20)/2, width: bounds.width, height: 20)
        layoutCaption()
        applyQuality()
    }

    private func layoutCaption() {
        let font = NSFont.systemFont(ofSize: max(12, min(20, bounds.height * 0.075)), weight: .semibold)
        captionLabel.font = font
        let maxWidth = max(1, bounds.width - 32)
        let measured = (captionLabel.stringValue as NSString).boundingRect(
            with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font])
        let width = min(maxWidth, ceil(measured.width))
        let height = min(ceil(font.ascender - font.descender + font.leading) * 2, ceil(measured.height))
        captionPill.frame = NSRect(x: (bounds.width - width - 16)/2, y: bounds.height - height - 16,
                                   width: width + 16, height: height + 10)
        captionLabel.frame = NSRect(x: 8, y: 5, width: width, height: height)
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); applyQuality() }

    private func applyQuality() {
        let scale = window?.backingScaleFactor ?? 1
        player.currentItem?.preferredMaximumResolution = enlarged ? .zero : NSSize(width: bounds.width * scale, height: bounds.height * scale)
        player.currentItem?.preferredPeakBitRate = enlarged ? 0 : peakBitrate
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { pointerInside = true; updateHover() }
    override func mouseExited(with event: NSEvent) { pointerInside = false; updateHover() }
    private func updateHover() {
        hoverPill.isHidden = !(pointerInside || forcedHover) || channel == nil
        muteButton.isHidden = !(pointerInside || forcedHover) || channel == nil
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(superview)
        if event.clickCount >= 2 { onSecondClickDown?(index) }
    }
    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)), event.clickCount == 1 || event.clickCount == 2 else { return }
        onClick?(index, event.clickCount)
    }
    override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if !muteButton.isHidden, muteButton.frame.contains(local) { return muteButton }
        return self
    }

    nonisolated static func orderedStreams(for channel: Channel, preferred: StreamSource?) -> [StreamSource] {
        var streams = MPVEnginePolicy.streams(for: channel, mpvAvailable: false)
        if let preferred, let i = streams.firstIndex(of: preferred), i > 0 {
            streams.insert(streams.remove(at: i), at: 0)
        }
        return streams
    }

    func load(_ channel: Channel, language: String, flag: String, captions: Bool,
              preferred: StreamSource? = nil, userPick: Bool = false) {
        stop()
        stopped = false
        video.player = player
        self.channel = channel
        self.language = language
        captionsEnabled = captions
        stallCount = 0
        lastStall = nil
        playbackErrors = []
        hoverLabel.stringValue = [flag, channel.name].filter { !$0.isEmpty }.joined(separator: " ")
        self.userPick = userPick
        lastPlayed = nil
        streams = Self.orderedStreams(for: channel, preferred: preferred)
        streamIndex = 0
        streamRetried = false
        channelRetried = false
        playingSince = nil
        updateHover()
        needsLayout = true
        loadStream()
    }

    func reload() {
        guard let channel else { return }
        channelTimeout?.cancel(); channelTimeout = nil
        if let lastPlayed { streams = Self.orderedStreams(for: channel, preferred: lastPlayed) }
        stopped = false
        video.player = player
        retryWork?.cancel(); retryWork = nil
        retryLoadWork?.cancel(); retryLoadWork = nil
        streamIndex = 0
        streamRetried = false
        channelRetried = false
        playingSince = nil
        loadStream()
    }

    private func detachItem(keepingRoute: Bool = false) {
        stallWork?.cancel(); stallWork = nil
        retryLoadWork?.cancel(); retryLoadWork = nil
        loadGeneration += 1
        routeTask?.cancel(); routeTask = nil
        if !keepingRoute {
            routeCountry = nil
            resolvedURL = nil
            onReleaseRoute?()
        }
        startupWork?.cancel(); startupWork = nil
        captionTask?.cancel(); captionTask = nil
        statusObserver = nil
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications = []
        if let output = legibleOutput { player.currentItem?.remove(output) }
        legibleOutput = nil
        legibleGroup = nil
        hasLegibleGroup = false
        legibleResolved = false
        receivedBroadcastCaption = false
        captionsEnabledAt = captionsEnabled ? Date() : nil
        hadPlayed = false
        playingSince = nil
        firstPlayingMediaTime = nil
        showCaption("")
        player.pause()
        player.replaceCurrentItem(with: nil)
    }

    private func loadStream() {
        guard !stopped else { return }
        detachItem()
        exhausted = false
        guard streams.indices.contains(streamIndex) else { exhaust(); return }
        unavailable = false
        unavailableLabel.isHidden = true
        guard isNetworkAvailable() else { return }
        if !userPick, channelTimeout == nil {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.exhaust() }
            }
            channelTimeout = work
            runLater(Self.channelStartTimeout, work)
        }
        let stream = streams[streamIndex]
        let generation = loadGeneration
        routeTask = Task { [weak self] in
            guard let self, let channel = self.channel else { return }
            let resolved = await self.resolveURL?(channel, stream, nil) ?? (url: stream.url, country: nil, failure: nil)
            guard !Task.isCancelled, !self.stopped, generation == self.loadGeneration else { return }
            if let failure = resolved.failure { self.fail(failure); return }
            self.routeCountry = resolved.country
            self.resolvedURL = resolved.url
            self.loadAsset(stream, url: resolved.url)
        }
    }

    private func loadAsset(_ stream: StreamSource, url: URL) {
        var options: [String: Any] = [:]
        if let ua = stream.userAgent, !ua.isEmpty { options[AVURLAssetHTTPUserAgentKey] = ua }
        if !stream.httpHeaders.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.httpHeaders }
        let asset = AVURLAsset(url: url, options: routeCountry == nil ? options : [:])
        let item = AVPlayerItem(asset: asset)
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.fail(item.error.map(Self.describe) ?? "player item failed", error: item.error)
            }
        }
        let nc = NotificationCenter.default
        notifications.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] n in
            let error = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item else { return }
                self.fail(error.map(Self.describe) ?? "failed to play", error: error)
            }
        })
        notifications.append(nc.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item else { return }
                self.noteStall()
            }
        })
        notifications.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.player.currentItem === item else { return }
                self.fail("stream ended")
            }
        })
        player.replaceCurrentItem(with: item)
        applyQuality()
        onCaptionAvailabilityChanged?(index) // invalidates any transcriber attached to the preceding item
        let timeout = DispatchWorkItem { [weak self, weak item] in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item, !self.hadPlayed else { return }
                self.fail("not playing within 20 s")
            }
        }
        startupWork = timeout
        runLater(Self.startTimeout, timeout)
        captionTask = Task { [weak self, weak item] in
            do {
                let group = try await asset.loadMediaSelectionGroup(for: .legible)
                guard !Task.isCancelled, let self, let item, self.player.currentItem === item else { return }
                self.legibleGroup = group
                self.hasLegibleGroup = group != nil
                self.legibleResolved = true
                self.configureCaptions()
                self.onCaptionAvailabilityChanged?(self.index)
            } catch {
                guard !Task.isCancelled, let self, let item, self.player.currentItem === item else { return }
                self.legibleResolved = true
                self.onCaptionAvailabilityChanged?(self.index)
            }
        }
        player.play()
    }

    private func fail(_ message: String, error: Error? = nil) {
        guard !stopped else { return }
        BatmanProof.event("tile \(index) failed: \(message)")
        playbackErrors.append("\(channel?.id ?? ""): \(message)")
        guard isNetworkAvailable() else { detachItem(); return }
        if routeCountry != nil, let url = resolvedURL, streams.indices.contains(streamIndex),
           let error, onRecoverRoute?(error) == true {
            let stream = streams[streamIndex]
            detachItem(keepingRoute: true)
            loadAsset(stream, url: url)
            return
        }
        if routeCountry != nil { onRouteFailed?() }
        if let since = playingSince, uptime() - since >= FeedRecoveryPolicy.healthyAfter {
            streamRetried = false
            channelRetried = false
        }
        if hadPlayed && !streamRetried {
            streamRetried = true
            if streams.count <= 1 { channelRetried = true }
            loadStream()
            return
        }
        streamRetried = false
        streamIndex += 1
        if streams.indices.contains(streamIndex) {
            loadStream()
            return
        }
        if !streams.isEmpty && !channelRetried {
            channelRetried = true
            streamIndex = 0
            detachItem()
            let generation = loadGeneration
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.stopped, generation == self.loadGeneration, self.isNetworkAvailable() else { return }
                    self.loadStream()
                }
            }
            retryLoadWork = work
            runLater(Self.retryDelay, work)
            return
        }
        exhaust()
    }

    private func exhaust() {
        guard !stopped, !exhausted, isNetworkAvailable() else { return }
        exhausted = true
        channelTimeout?.cancel(); channelTimeout = nil
        detachItem()
        onCaptionAvailabilityChanged?(index)
        if let onExhausted { onExhausted(index) } else { markUnavailable() }
    }

    func markUnavailable(channelName: String? = nil) {
        channelTimeout?.cancel(); channelTimeout = nil
        unavailableLabel.stringValue = channelName.map { "\($0) is not playing" } ?? "Unavailable"
        detachItem()
        unavailable = true
        unavailableLabel.isHidden = false
        onCaptionAvailabilityChanged?(index)
        retryWork?.cancel(); retryWork = nil
        guard !streams.isEmpty, !stopped else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopped, self.isNetworkAvailable() else { return }
                self.reload()
            }
        }
        retryWork = work
        runLater(Self.unavailableRetryDelay, work)
    }

    private func noteStall() {
        if let since = playingSince, uptime() - since >= FeedRecoveryPolicy.healthyAfter {
            streamRetried = false
            channelRetried = false
        }
        playingSince = nil
        if hadPlayed, player.timeControlStatus == .waitingToPlayAtSpecifiedRate, stallWork == nil {
            let generation = loadGeneration
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, generation == self.loadGeneration, self.hadPlayed,
                          self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                    self.fail("stalled for \(Int(Self.stallTimeout)) s")
                }
            }
            stallWork = work
            runLater(Self.stallTimeout, work)
        }
        let now = Date()
        // AVFoundation commonly sends KVO and a notification for the same stall.
        guard lastStall.map({ now.timeIntervalSince($0) > 0.5 }) ?? true else { return }
        lastStall = now
        stallCount += 1
        onStall?(index)
    }

    var secondsAdvanced: Double {
        let time = player.currentTime().seconds
        guard let firstPlayingMediaTime, time.isFinite else { return 0 }
        return max(0, time - firstPlayingMediaTime)
    }
    var isPlaying: Bool { player.timeControlStatus == .playing && secondsAdvanced > 0 }
    var observedBitrate: Int { BatmanProof.bitrate(player.currentItem?.accessLog()?.events.last?.observedBitrate ?? 0) }
    var indicatedBitrate: Int { BatmanProof.bitrate(player.currentItem?.accessLog()?.events.last?.indicatedBitrate ?? 0) }

    func setCaptions(_ enabled: Bool) {
        captionsEnabled = enabled
        captionsEnabledAt = enabled ? Date() : nil
        configureCaptions()
    }

    /// The language of the playing channel became known; nothing is loaded again.
    func learnLanguage(_ language: String) {
        self.language = language
        configureCaptions()
    }

    private func configureCaptions() {
        guard let item = player.currentItem else { return }
        if let output = legibleOutput { item.remove(output) }
        legibleOutput = nil
        showCaption("")
        guard let group = legibleGroup else { return }
        guard captionsEnabled else { item.select(nil, in: group); return }
        let closedCaption = group.options.first { $0.mediaType == .closedCaption }
        let preferred = group.options.first {
            let tag = $0.extendedLanguageTag ?? $0.locale?.identifier ?? ""
            return !language.isEmpty && tag.replacingOccurrences(of: "_", with: "-").split(separator: "-").first?.lowercased() == language.lowercased()
        }
        let fallback = group.options.first { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        let output = AVPlayerItemLegibleOutput()
        output.suppressesPlayerRendering = true
        output.advanceIntervalForDelegateInvocation = 0
        output.setDelegate(self, queue: .main)
        item.add(output)
        legibleOutput = output
        item.select(closedCaption ?? preferred ?? fallback, in: group)
    }

    nonisolated func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        MainActor.assumeIsolated {
            guard output === legibleOutput, captionsEnabled else { return }
            let text = strings.map(\.string).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && !receivedBroadcastCaption {
                receivedBroadcastCaption = true
                BatmanProof.event("tile \(index) broadcast captions arrived")
                onCaptionAvailabilityChanged?(index)
            }
            showCaption(text)
        }
    }

    func showCaption(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        captionLabel.stringValue = captionsEnabled ? text : ""
        captionPill.isHidden = !captionsEnabled || text.isEmpty
        needsLayout = true
    }

    func stop() {
        stopped = true
        channelTimeout?.cancel(); channelTimeout = nil
        retryWork?.cancel(); retryWork = nil
        retryLoadWork?.cancel(); retryLoadWork = nil
        detachItem()
        video.player = nil
        player.isMuted = true
        player.volume = 0
    }

    nonisolated private static func describe(_ error: Error) -> String {
        let e = error as NSError
        var message = "\(e.domain) \(e.code): \(e.localizedDescription)"
        if let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError { message += " (\(underlying.domain) \(underlying.code))" }
        return message
    }
}
