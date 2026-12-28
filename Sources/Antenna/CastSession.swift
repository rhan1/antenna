import AntennaCore
import AppKit
import Combine
import Foundation

/// One remote session shared by the floating player, guide, menus and keys.
@MainActor
final class CastSession: ObservableObject {
    enum Destination { case chromecast(CastDevice), airPlay }
    @Published private(set) var deviceName: String?
    @Published private(set) var state = "idle"
    /// The TV plays the chosen channel; before that it connects or fills its buffer.
    @Published private(set) var playsOnTV = false
    @Published private(set) var notice: String?
    /// The cast ended without the Mac being asked: it stays quiet until the user wants the channel here.
    @Published private(set) var stoppedOnTV = false
    /// The TV is connected and waits for another channel: nothing of the chosen one plays there.
    @Published private(set) var hasNoVersion = false
    @Published private(set) var devices: [CastDevice] = []
    @Published private(set) var tvSearch = CastSearch.searching
    /// The Chromecast's own volume, once the TV has reported it.
    @Published private(set) var tvVolume: CastVolume?
    private(set) var loadedURLs: [String] = []
    private(set) var errors: [String] = []
    private unowned let model: AppModel
    let airPlay = CastAirPlayController()
    let discovery = CastDiscovery()
    private let client = CastClient()
    private var destination: Destination?
    private var loadTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var started: AnyCancellable?
    private var generation = 0
    /// The load that takes over the picture AirPlay has just connected with.
    private var adoptingGeneration: Int?
    private enum RouteStep { case direct, viaMac, viaRegion }
    /// What is left to try for the current channel: direct, then through this Mac, then through the region server.
    private var versions: [(stream: StreamSource, step: RouteStep)] = []
    private var triedHere = Set<URL>()
    private var triedViaMac = Set<StreamSource>()
    private var triedViaRegion = Set<StreamSource>()
    /// What the TV was last asked to play for the current channel.
    private var sentURL: URL?
    private var airPlayPlaying: AnyCancellable?
    private var playedSince: TimeInterval?
    private var playedOnTV = false
    private static let noVersionText = "This channel has no version a TV can play"
    private static let stoppedText = "Stopped on the TV"
    private static let hangLimit: TimeInterval = 20
    /// Runs while the TV shows its loading circle.
    private var hangReload: DispatchWorkItem?
    private var reloadedHang = false
    private var smoothSince: TimeInterval?
    private var suppressCallbacks = false
    var isActive: Bool { destination != nil }
    var localPlaybackPaused: Bool { isActive && !model.playerController.isPlaying }

    init(model: AppModel) {
        self.model = model
        discovery.onChange = { [weak self] devices in self?.devices = devices }
        discovery.onSearchChange = { [weak self] search in self?.tvSearch = search }
        discovery.runLater = { [weak self] delay, work in self?.model.playerController.runLater(delay, work) }
        client.onVolume = { [weak self] volume in self?.tvVolume = volume }
        client.onLoaded = { [weak self] url in self?.loadedURLs.append(url.absoluteString) }
        client.onPlaying = { [weak self] url in
            guard let self, url == self.sentURL else { return }
            self.startedOnTV()
        }
        client.onState = { [weak self] value in
            guard let self, !self.suppressCallbacks, case .chromecast = self.destination else { return }
            self.state = value
            // Unexpected termination supplies onError synchronously. A canceled LOAD
            // can also emit stopped while a channel switch starts a replacement LOAD.
        }
        client.onBuffering = { [weak self] waits in self?.pictureWaits(waits) }
        client.onError = { [weak self] reason in self?.failed(reason) }
        client.onStreamFailed = { [weak self] reason in
            guard let self, self.state == "playing", let channel = self.model.current else { return }
            self.model.regionRouter.serverFailed()
            // One that played well gets all its versions again, like on the Mac.
            if let since = self.playedSince,
               self.model.playerController.uptime() - since >= PlaybackStateMachine.healthyPlayDuration { self.load(channel) }
            else { self.loadNextVersion(of: channel, after: reason) }
        }
        client.onLostContact = { [weak self] reason in self?.endedOnTV(reason) }
        client.onPictureLost = { [weak self] in
            guard let self, self.state == "playing", let channel = self.model.current else { return }
            self.load(channel)
        }
        // Whatever starts the Mac's player (a channel, Reload, Play Here) ends the quiet state.
        started = model.playerController.$phase.sink { [weak self] phase in
            guard let self, self.stoppedOnTV, case .loading = phase else { return }
            self.clearStopped()
        }
        airPlay.onChange = { [weak self] active, name in
            guard let self, !self.suppressCallbacks else { return }
            if active {
                if case .airPlay = self.destination { self.state = "playing"; return }
                self.begin(.airPlay, name: name)
            } else if case .airPlay = self.destination { self.endedOnTV("The AirPlay route ended") }
        }
        airPlayPlaying = airPlay.player.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.airPlayPictureChanged()
        }
        airPlay.onRouteBack = { [weak self] in self?.airPlayPictureChanged() }
        airPlay.runLater = { [weak self] delay, work in self?.model.playerController.runLater(delay, work) }
        airPlay.onError = { [weak self] reason in self?.failed(reason) }
        airPlay.onStreamFailed = { [weak self] reason in
            guard let self, case .airPlay = self.destination, let channel = self.model.current else { return false }
            self.model.regionRouter.serverFailed()
            if let since = self.playedSince,
               self.model.playerController.uptime() - since >= PlaybackStateMachine.healthyPlayDuration {
                self.load(channel)
                return true
            }
            guard !self.versions.isEmpty || self.playedOnTV else { return false }
            self.loadNextVersion(of: channel, after: reason)
            return true
        }
        airPlay.onNoRoute = { [weak self] in self?.report("No TVs found") }
    }

    func discover() {
        discovery.start()
    }

    static func compatibleStream(for channel: Channel) -> StreamSource? {
        CastStreamPolicy.preferred(for: channel)
    }

    /// The versions a TV can play, the one shown on the Mac and those that passed the last check first.
    private func castableVersions(of channel: Channel) -> [StreamSource] {
        let player = model.playerController
        return CastStreamPolicy.ordered(for: channel, playing: player.channel?.id == channel.id ? player.shownStream : nil) {
            model.streamAvailability(channel, stream: $0).map(\.status)
        }
    }

    func cast(to device: CastDevice) {
        guard !model.isSelfTest || device.name == "Antenna Test TV" else {
            failed("Self-tests can connect only to Antenna Test TV")
            return
        }
        begin(.chromecast(device), name: device.name)
    }

    func chooseAirPlay(relativeTo view: NSView) {
        guard !model.isSelfTest, let channel = model.current else { return }
        guard let stream = castableVersions(of: channel).first else {
            // While a TV is connected its card says this already.
            if !isActive { report(Self.noVersionText) }
            return
        }
        if isActive { stop(resume: true) }
        else { airPlay.stop() }
        generation += 1
        let expected = generation
        loadTask?.cancel()
        let player = model.playerController
        let sameChannel = player.channel?.id == channel.id
        if sameChannel, player.route == "command" {
            failed("Casting a blocked channel requires a proxy provider")
            return
        }
        let alreadyRouted = sameChannel && player.route == "proxy"
        loadTask = Task { [weak self, weak view] in
            guard let self, let view else { return }
            var url = stream.url
            if alreadyRouted {
                // Prepare the picker on the existing Mac-only relay. The external
                // route callback creates the LAN URL only after casting starts.
                let result = await self.model.regionRouter.playableURL(for: stream, channel: channel,
                    streams: self.model.streamAvailability(channel, stream: stream), directFailureStatus: 403)
                guard !Task.isCancelled, self.generation == expected else { return }
                if let failure = result.route.failure { self.failed(failure); return }
                url = result.url
            }
            guard !Task.isCancelled, self.generation == expected,
                  self.model.current?.id == channel.id else { return }
            self.airPlay.setAudio(muted: self.model.muted, volume: self.model.volume)
            self.airPlay.prepare(stream: stream, title: channel.name, resolvedURL: url == stream.url ? nil : url)
            self.airPlay.showPicker(relativeTo: view)
        }
    }

    private func begin(_ target: Destination, name: String) {
        let preserveAirPlay: Bool
        if case .airPlay = target { preserveAirPlay = true } else { preserveAirPlay = false }
        stop(resume: false, preservingAirPlay: preserveAirPlay)
        destination = target
        deviceName = name
        state = "connecting"
        notice = nil
        model.playerController.suspendForCasting()
        if let channel = model.current { load(channel) }
        adoptingGeneration = preserveAirPlay ? generation : nil
    }

    /// Reload Channel (Cmd-R) while casting: the TV starts the channel over.
    func reload() {
        guard let channel = model.current else { return }
        model.regionRouter.serverFailed()
        load(channel)
    }

    func load(_ channel: Channel) {
        reloadedHang = false
        startOver(channel)
    }

    private func startOver(_ channel: Channel) {
        let player = model.playerController
        let alreadyRouted = player.channel?.id == channel.id && player.route == "proxy"
        let streams = castableVersions(of: channel)
        if alreadyRouted {
            versions = streams.map { ($0, .viaRegion) }
        } else {
            versions = streams.map { ($0, .direct) } + streams.map { ($0, .viaMac) }
            if model.regionRouter.canRoute(channel) { versions += streams.map { ($0, .viaRegion) } }
        }
        triedHere.removeAll(); triedViaMac.removeAll(); triedViaRegion.removeAll()
        loadNextVersion(of: channel, after: nil)
    }

    /// Tries the versions that are left, one after the other, on the TV that is connected.
    private func loadNextVersion(of channel: Channel, after reason: String?) {
        guard let destination else { return }
        generation += 1
        let expected = generation
        loadTask?.cancel()
        state = "connecting"
        playsOnTV = false
        sentURL = nil
        playedSince = nil
        hasNoVersion = false
        stopWatchingPicture()
        if case .airPlay = destination { airPlay.channelChanges() }
        loadTask = Task { [weak self] in
            var lastReason = reason
            while let self, !self.versions.isEmpty {
                let version = self.versions.removeFirst()
                do {
                    guard try await self.send(version, of: channel, to: destination, generation: expected) else { continue }
                    if case .chromecast = destination {
                        self.playedOnTV = true
                        self.playedSince = self.model.playerController.uptime()
                    }
                    return
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, self.generation == expected else { return }
                    guard error is CastStreamFailure else { self.failed(error.localizedDescription); return }
                    lastReason = error.localizedDescription
                }
            }
            guard let self, !Task.isCancelled, self.generation == expected else { return }
            self.ranOutOfVersions(lastReason)
        }
    }

    /// False when this way to the stream was tried before.
    private func send(_ version: (stream: StreamSource, step: RouteStep), of channel: Channel,
                      to destination: Destination, generation expected: Int) async throws -> Bool {
        let stream = version.stream
        let result: (url: URL, route: RouteDecision)
        switch version.step {
        case .direct:
            result = await model.regionRouter.playableURL(for: stream, channel: channel,
                streams: model.streamAvailability(channel, stream: stream), forCasting: true)
        case .viaMac:
            guard triedHere.contains(stream.url), !triedViaMac.contains(stream) else { return false }
            result = await model.regionRouter.castViaMac(for: stream)
        case .viaRegion:
            if triedViaRegion.contains(stream) { return false }
            result = await model.regionRouter.playableURL(for: stream, channel: channel,
                streams: model.streamAvailability(channel, stream: stream),
                directFailureStatus: 403, forCasting: true)
        }
        try Task.checkCancellation()
        guard generation == expected else { throw CancellationError() }
        switch version.step {
        case .viaMac:
            triedViaMac.insert(stream)
        case .direct, .viaRegion:
            if result.route.route != .direct { triedViaRegion.insert(stream) }
        }
        if let failure = result.route.failure { throw CastStreamFailure(failure) }
        if version.step != .viaMac, result.route.route == .direct, !triedHere.insert(stream.url).inserted { return false }
        var usesFMP4 = false
        if case .chromecast = destination {
            // The relay adds the channel's headers itself.
            usesFMP4 = await CastPlaylist.usesFMP4(at: result.url, headers: result.url == stream.url ? stream.httpHeaders : [:]) == true
            try Task.checkCancellation()
            guard generation == expected else { throw CancellationError() }
        }
        let media = CastMedia(url: result.url, title: channel.name, imageURL: channel.logoURL, usesFMP4: usesFMP4)
        sentURL = result.url
        switch destination {
        case .chromecast(let device):
            // The sender reuses this receiver's session, also one that is still starting.
            do { try await client.cast(to: device, media: media) }
            catch let failure as CastStreamFailure {
                if generation == expected { model.regionRouter.serverFailed() }
                throw failure
            }
        case .airPlay:
            loadedURLs.append(result.url.absoluteString)
            airPlay.setAudio(muted: model.muted, volume: model.volume)
            let kept = airPlay.prepare(stream: stream, title: channel.name,
                resolvedURL: result.url == stream.url ? nil : result.url, adopting: expected == adoptingGeneration)
            state = "playing"
            if kept { airPlayPictureChanged() }
        }
        return true
    }

    private func airPlayPictureChanged() {
        // Without its TV the picture only rolls to bring the route back.
        guard case .airPlay = destination, sentURL != nil, !airPlay.waitsForRoute else { return }
        let status = airPlay.player.timeControlStatus
        pictureWaits(status == .waitingToPlayAtSpecifiedRate)
        if status == .playing { startedOnTV() }
    }

    /// A picture that hangs on the TV is started over once by itself, and again only after it played well.
    private func pictureWaits(_ waits: Bool) {
        guard sentURL != nil else { return }
        let player = model.playerController
        guard waits else {
            hangReload?.cancel(); hangReload = nil
            if smoothSince == nil { smoothSince = player.uptime() }
            return
        }
        if let since = smoothSince, player.uptime() - since >= PlaybackStateMachine.healthyPlayDuration { reloadedHang = false }
        smoothSince = nil
        guard hangReload == nil, !reloadedHang else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isActive, let channel = self.model.current else { return }
            self.reloadedHang = true
            self.model.regionRouter.serverFailed()
            self.startOver(channel)
        }
        hangReload = work
        player.runLater(Self.hangLimit, work)
    }

    private func stopWatchingPicture() {
        hangReload?.cancel(); hangReload = nil
        smoothSince = nil
    }

    private func startedOnTV() {
        playedOnTV = true
        if playedSince == nil { playedSince = model.playerController.uptime() }
        guard !playsOnTV else { return }
        playsOnTV = true
        if let channel = model.current { model.noteWatched(channel.id) }
    }

    private func ranOutOfVersions(_ reason: String?) {
        let text = Self.noVersionText
        guard playedOnTV else {
            // The channel he was just watching on the Mac: it goes on there.
            failed(reason ?? text, notice: reason == nil ? text : nil)
            return
        }
        if !triedHere.isEmpty || !triedViaMac.isEmpty || !triedViaRegion.isEmpty {
            model.regionRouter.endCasting()
        }
        errors.append(reason ?? text)
        state = "stopped"
        hasNoVersion = true
    }

    func setAudio(muted: Bool, volume: Float) {
        // A Chromecast has its own volume: see nudgeVolume and toggleMute.
        if case .airPlay = destination { airPlay.setAudio(muted: muted, volume: volume) }
    }

    /// The volume and mute keys belong to the TV while a Chromecast plays; the Mac keeps its own for later.
    var controlsTVVolume: Bool {
        if case .chromecast = destination { return true }
        return false
    }

    func nudgeVolume(_ delta: Float) {
        guard let tvVolume else { return }
        client.setVolume(level: ((tvVolume.level + Double(delta)) * 100).rounded() / 100)
    }

    func toggleMute() {
        guard let tvVolume else { return }
        // Unmuting a TV that is turned all the way down makes it audible, but never loud.
        if tvVolume.level == 0 { client.setVolume(level: 0.05, muted: false) }
        else { client.setVolume(muted: !tvVolume.muted) }
    }

    func stop(resume: Bool = true, preservingAirPlay: Bool = false) {
        generation += 1
        loadTask?.cancel(); loadTask = nil
        let wasActive = isActive
        clearStopped()
        suppressCallbacks = true
        // Do not tear down a newly selected AirPlay route while adopting it.
        client.stop()
        if !preservingAirPlay { airPlay.stop() }
        destination = nil
        model.regionRouter.endCasting()
        deviceName = nil
        tvVolume = nil
        versions = []
        playsOnTV = false
        sentURL = nil
        playedSince = nil
        hasNoVersion = false
        playedOnTV = false
        stopWatchingPicture()
        state = "idle"
        suppressCallbacks = false
        if wasActive, resume { playHere() }
    }

    func playHere() {
        guard let channel = model.current else { return }
        model.playerController.setAudio(muted: model.muted, volume: model.volume)
        model.playerController.play(channel)
    }

    private func clearStopped() {
        guard stoppedOnTV else { return }
        stoppedOnTV = false
        notice = nil
    }

    private func endedOnTV(_ reason: String) {
        guard !suppressCallbacks else { return }
        errors.append(reason)
        stop(resume: false)
        model.playerController.setAudio(muted: model.muted, volume: model.volume)
        noticeTask?.cancel()
        notice = Self.stoppedText
        stoppedOnTV = true
    }

    func shutdown() {
        stop(resume: false)
        discovery.stop(); airPlay.stop()
        noticeTask?.cancel()
    }

    func waitForStop() async { await client.waitForStop() }

    private func failed(_ reason: String, notice text: String? = nil) {
        guard !suppressCallbacks else { return }
        errors.append(reason)
        stop(resume: true)
        showBriefly(text ?? "Casting stopped: \(reason)")
    }

    /// No cast has begun, so nothing on the Mac changes.
    private func report(_ text: String) {
        errors.append(text)
        showBriefly(text)
    }

    private func showBriefly(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            self.notice = self.stoppedOnTV ? Self.stoppedText : nil
        }
    }
}
