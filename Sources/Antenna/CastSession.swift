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
    @Published private(set) var notice: String?
    /// The cast ended without the Mac being asked: it stays quiet until the user wants the channel here.
    @Published private(set) var stoppedOnTV = false
    @Published private(set) var devices: [CastDevice] = []
    /// The Chromecast's own volume, once the TV has reported it.
    @Published private(set) var tvVolume: CastVolume?
    private(set) var loadedURLs: [String] = []
    private(set) var errors: [String] = []
    private unowned let model: AppModel
    let airPlay = CastAirPlayController()
    private let discovery = CastDiscovery()
    private let client = CastClient()
    private var destination: Destination?
    private var loadTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var started: AnyCancellable?
    private var generation = 0
    private var suppressCallbacks = false
    private var browsing = false
    var isActive: Bool { destination != nil }
    var localPlaybackPaused: Bool { isActive && !model.playerController.isPlaying }

    init(model: AppModel) {
        self.model = model
        discovery.onChange = { [weak self] devices in self?.devices = devices }
        client.onVolume = { [weak self] volume in self?.tvVolume = volume }
        client.onLoaded = { [weak self] url in self?.loadedURLs.append(url.absoluteString) }
        client.onState = { [weak self] value in
            guard let self, !self.suppressCallbacks, case .chromecast = self.destination else { return }
            self.state = value
            // Unexpected termination supplies onError synchronously. A canceled LOAD
            // can also emit stopped while a channel switch starts a replacement LOAD.
        }
        client.onError = { [weak self] reason in self?.failed(reason) }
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
            } else if case .airPlay = self.destination { self.failed("The AirPlay route ended") }
        }
        airPlay.onError = { [weak self] reason in self?.failed(reason) }
    }

    func discover() {
        guard !browsing else { return }
        browsing = true
        discovery.start()
        // AVRouteDetector may initiate system discovery. Self-tests use only the fake Cast receiver.
        if !model.isSelfTest { airPlay.startDiscovery() }
    }

    static func compatibleStream(for channel: Channel) -> StreamSource? {
        CastStreamPolicy.preferred(for: channel)
    }

    func cast(to device: CastDevice) {
        guard !model.isSelfTest || device.name == "Antenna Test TV" else {
            failed("Self-tests can connect only to Antenna Test TV")
            return
        }
        begin(.chromecast(device), name: device.name)
    }

    func chooseAirPlay(relativeTo view: NSView) {
        guard !model.isSelfTest, let channel = model.current,
              let stream = Self.compatibleStream(for: channel) else { return }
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
    }

    func load(_ channel: Channel) {
        guard let destination else { return }
        generation += 1
        let expected = generation
        loadTask?.cancel()
        state = "connecting"
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                guard let stream = Self.compatibleStream(for: channel) else {
                    throw CastSessionError.noCompatibleStream
                }
                let player = self.model.playerController
                let alreadyRouted = player.channel?.id == channel.id && player.route == "proxy"
                let result = await self.model.regionRouter.playableURL(for: stream, channel: channel,
                    streams: self.model.streamAvailability(channel, stream: stream),
                    directFailureStatus: alreadyRouted ? 403 : nil, forCasting: true)
                try Task.checkCancellation()
                guard self.generation == expected else { return }
                if let failure = result.route.failure { throw CastSessionError.route(failure) }
                let media = CastMedia(url: result.url, title: channel.name, imageURL: channel.logoURL)
                switch destination {
                case .chromecast(let device):
                    // The sender reuses this receiver's live session, or reconnects if
                    // a canceled initial LOAD closed it before the channel switch.
                    try await self.client.cast(to: device, media: media)
                case .airPlay:
                    self.loadedURLs.append(result.url.absoluteString)
                    self.airPlay.setAudio(muted: self.model.muted, volume: self.model.volume)
                    self.airPlay.prepare(stream: stream, title: channel.name,
                        resolvedURL: result.url == stream.url ? nil : result.url)
                    self.state = "playing"
                }
            } catch is CancellationError { }
            catch {
                guard self.generation == expected else { return }
                self.failed(error.localizedDescription)
            }
        }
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
        notice = "Stopped on the TV"
        stoppedOnTV = true
    }

    func shutdown() {
        stop(resume: false)
        discovery.stop(); airPlay.stopDiscovery(); airPlay.stop()
        browsing = false
        noticeTask?.cancel()
    }

    func waitForStop() async { await client.waitForStop() }

    private func failed(_ reason: String) {
        guard !suppressCallbacks else { return }
        errors.append(reason)
        stop(resume: true)
        notice = "Casting stopped: \(reason)"
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

private enum CastSessionError: LocalizedError {
    case noCompatibleStream, route(String)
    var errorDescription: String? {
        switch self {
        case .noCompatibleStream: return "This channel has no TV-compatible HLS stream"
        case .route(let reason): return reason
        }
    }
}
