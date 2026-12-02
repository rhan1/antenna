import AVFoundation
import CoreImage
import AntennaCore
import Combine
import Foundation

/// Drives AVPlayer for the current channel through `PlaybackStateMachine` (retries, fallback streams, "Channel unavailable").
@MainActor
final class PlayerController: ObservableObject {
    private(set) var playSessionCount = 0
    private(set) var engineSetupSeconds: Double = 0
    private(set) var codecProbeSeconds: Double = 0
    let player = AVPlayer()
    @Published private(set) var engineName = "av"
    private(set) var mpvEngine: MPVEngine?
    var selfTest = false
    var onPlaybackObservation: ((StreamSource, Bool) -> Void)?
    private var audioMuted = true
    private var audioVolume: Float = 1
    private var currentStreamIndex = 0
    private var mpvOnlyStreams = Set<Int>()
    private var formatProbe: Task<Void, Never>?
    private var resolvedFormatVariant: URL?
    private var mpvLoadRequests = 0
    private var observedSuccess = false
    private var observedMPVFailure = false
    var hasActivePlayback: Bool {
        if case .loading = phase { return true }
        return player.currentItem != nil || (engineName == "mpv" && mpvEngine != nil)
    }
    var presentationSize: CGSize { engineName == "mpv" ? (mpvEngine?.snapshot.presentationSize ?? .zero) : (player.currentItem?.presentationSize ?? .zero) }
    var secondsAdvanced: Double {
        if engineName == "mpv" { return mpvEngine?.snapshot.secondsAdvanced ?? 0 }
        let now = player.currentTime().seconds
        return firstPlayingMediaTime.map { now.isFinite ? max(0, now - $0) : 0 } ?? 0
    }
    var isPlaying: Bool {
        if engineName == "mpv" { return mpvEngine?.snapshot.state == .playing }
        return player.timeControlStatus == .playing
    }
    func setAudio(muted: Bool, volume: Float) {
        audioMuted = muted; audioVolume = volume
        player.isMuted = muted; player.volume = volume
        mpvEngine?.setAudio(muted: muted, volume: volume)
    }
    func recordDecodedFrame() {
        guard !observedSuccess, let stream = currentStream else { return }
        observedSuccess = true
        onPlaybackObservation?(stream, true)
    }
    private var currentStream: StreamSource? {
        guard let channel, channel.streams.indices.contains(currentStreamIndex) else { return nil }
        return channel.streams[currentStreamIndex]
    }
    @Published private(set) var phase: PlaybackStateMachine.Phase = .idle
    @Published private(set) var channel: Channel?
    /// Frames of the current item, pulled by VideoView.
    private(set) var videoOutput: AVPlayerItemVideoOutput?
    /// Pixel size of the last frame shown.
    var lastFrameSize: CGSize = .zero
    /// The last frame shown (for window captures, which cannot read the IOSurface-backed layer).
    var lastPixelBuffer: CVPixelBuffer?

    func latestFrameImage() -> CGImage? {
        if engineName == "mpv" { return mpvEngine?.latestFrameImage() }
        guard let pb = lastPixelBuffer else { return nil }
        let ci = CIImage(cvPixelBuffer: pb)
        return CIContext(options: nil).createCGImage(ci, from: ci.extent)
    }

    private var machine = PlaybackStateMachine()
    private var timer: Timer?
    private var pendingLoad: DispatchWorkItem?
    private var itemObservers: [NSKeyValueObservation] = []
    private var playerObserver: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    private var hasPlayedCurrentItem = false

    /// Media time when playback first started on the current item, for the self-test's `secondsAdvanced`.
    private(set) var firstPlayingMediaTime: Double?
    /// Every error message seen since the last `play(channel:)`, in order.
    var errors: [String] { machine.errors }
    var everUnavailable = false
    private var loadStartedAt: Date?
    /// Seconds from the last load to the first frame playing.
    private(set) var startupSeconds: Double?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        playerObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        }
    }

    var isUnavailable: Bool { phase == .unavailable }

    func play(_ channel: Channel) {
        playSessionCount += 1
        var channel = channel
        channel.streams = MPVEnginePolicy.streams(for: channel, mpvAvailable: MPVEngine.isAvailable)
        self.channel = channel
        mpvOnlyStreams.removeAll()
        everUnavailable = false
        firstPlayingMediaTime = nil
        startupSeconds = nil
        apply(machine.handle(.start(streamCount: channel.streams.count)))
    }

    func retry() {
        guard channel != nil else { return }
        apply(machine.handle(.retryTapped))
    }

    /// Stops playback completely (no audio from a closed window).
    func stop() {
        apply(machine.handle(.stop))
    }

    // MARK: - State machine plumbing

    private func apply(_ actions: [PlaybackStateMachine.Action]) {
        phase = machine.phase
        for action in actions {
            switch action {
            case .load(let index, let delay):
                pendingLoad?.cancel()
                if delay <= 0 {
                    load(streamIndex: index)
                } else {
                    // Clear the failed item right away so nothing plays or retries underneath.
                    detachItem()
                    let work = DispatchWorkItem { [weak self] in self?.load(streamIndex: index) }
                    pendingLoad = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
            case .armTimer(let seconds):
                timer?.invalidate()
                timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.send(.timerFired) }
                }
            case .cancelTimer:
                timer?.invalidate()
                timer = nil
            case .stopPlayer:
                pendingLoad?.cancel()
                pendingLoad = nil
                detachItem()
            case .showUnavailable:
                everUnavailable = true
            case .hideUnavailable:
                break
            }
        }
        phase = machine.phase
    }

    private func send(_ event: PlaybackStateMachine.Event) {
        if case .unplayable = event, tryMPVFallback(.noDecodableVideo) { return }
        switch event {
        case .failed, .unplayable, .timerFired:
            if let stream = currentStream { onPlaybackObservation?(stream, false) }
        default: break
        }
        apply(machine.handle(event))
    }

    private func tryMPVFallback(_ failure: MPVEnginePolicy.AVFailure) -> Bool {
        guard MPVEnginePolicy.fallbackEngine(current: engineName == "mpv" ? .mpv : .av,
              failure: failure, mpvAvailable: MPVEngine.isAvailable,
              mpvAlreadyTried: mpvOnlyStreams.contains(currentStreamIndex)) != nil,
              let stream = currentStream else { return false }
        mpvOnlyStreams.insert(currentStreamIndex)
        detachItem()
        startMPV(stream)
        return true
    }

    private func handleAVFailure(_ error: Error?, message: String) {
        if let error, MPVEngine.isAVFormatError(error), tryMPVFallback(.unsupportedFormat) { return }
        send(.failed(message))
    }

    private func startMPV(_ stream: StreamSource) {
        do {
            if mpvEngine == nil {
                let setup = Date()
                mpvEngine = try MPVEngine(muted: audioMuted, volume: audioVolume, selfTest: selfTest)
                engineSetupSeconds = Date().timeIntervalSince(setup)
            }
            guard let engine = mpvEngine else { return }
            engineName = "mpv"
            observedSuccess = false; observedMPVFailure = false
            hasPlayedCurrentItem = false
            engine.setAudio(muted: audioMuted, volume: audioVolume)
            mpvLoadRequests += 1
            engine.onUpdate = { [weak self] value in
                guard let self, self.engineName == "mpv", value.loadCount == self.mpvLoadRequests else { return }
                self.lastFrameSize = value.presentationSize
                self.startupSeconds = value.startupSeconds
                switch value.state {
                case .playing:
                    if !self.hasPlayedCurrentItem { self.hasPlayedCurrentItem = true; self.send(.didStartPlaying) }
                    else if case .stalled = self.phase { self.send(.stallEnded) }
                    if value.presentationSize.width > 0 { self.recordDecodedFrame() }
                case .stalled: self.send(.stallBegan)
                case .failed:
                    guard !self.observedMPVFailure else { return }
                    self.observedMPVFailure = true
                    self.send(.failed(value.errors.last ?? "libmpv playback failed"))
                default: break
                }
            }
            engine.load(stream, resolvedURL: resolvedFormatVariant)
        } catch { send(.unplayable(error.localizedDescription)) }
    }

    private func detachItem() {
        formatProbe?.cancel()
        formatProbe = nil
        engineName = "av"
        mpvEngine?.stop()
        mpvEngine?.view.isHidden = true
        lastFrameSize = .zero
        lastPixelBuffer = nil
        itemObservers.removeAll()
        for t in notificationTokens { NotificationCenter.default.removeObserver(t) }
        notificationTokens.removeAll()
        player.pause()
        videoOutput = nil
        player.replaceCurrentItem(with: nil)
    }

    private func load(streamIndex: Int) {
        guard let channel, channel.streams.indices.contains(streamIndex) else { return }
        detachItem()
        currentStreamIndex = streamIndex
        resolvedFormatVariant = nil
        observedSuccess = false
        let stream = channel.streams[streamIndex]
        if mpvOnlyStreams.contains(streamIndex) || MPVEnginePolicy.initialEngine(for: stream.url, mpvAvailable: MPVEngine.isAvailable) == .mpv {
            startMPV(stream)
            return
        }
        // Check a 4K candidate before AVPlayer opens its media connections.
        // Other HLS streams retain the existing immediate AVPlayer path.
        let is4KCandidate = stream.url.absoluteString == Seed.plus4K ||
            (Int((stream.quality ?? "").filter(\.isNumber)) ?? 0) >= 2160
        if MPVEngine.isAvailable, is4KCandidate {
            loadStartedAt = Date()
            formatProbe = Task { [weak self] in
                let began = Date()
                let result = await Self.probeDeclaredVideoFormats(stream)
                self?.codecProbeSeconds = Date().timeIntervalSince(began)
                guard !Task.isCancelled, let self, self.currentStream?.url == stream.url else { return }
                self.resolvedFormatVariant = result.variant
                if result.unsupported {
                    self.send(.unplayable("AVFoundation cannot decode any declared video codec"))
                } else { self.loadAV(stream) }
            }
        } else { loadAV(stream) }
    }

    private func loadAV(_ stream: StreamSource) {
        var options: [String: Any] = [:]
        if let ua = stream.userAgent, !ua.isEmpty { options[AVURLAssetHTTPUserAgentKey] = ua }
        let headers = stream.httpHeaders
        if !headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = headers }
        let asset = AVURLAsset(url: stream.url, options: options)
        let item = AVPlayerItem(asset: asset)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        item.add(output)
        videoOutput = output
        loadStartedAt = Date()
        hasPlayedCurrentItem = false
        firstPlayingMediaTime = nil

        itemObservers.append(item.observe(\.status, options: [.new]) { [weak self] it, _ in
            if it.status == .readyToPlay {
                Task { @MainActor in self?.scheduleVideoCheck() }
            } else if it.status == .failed {
                let message = it.error.map { Self.describe($0) } ?? "player item failed"
                Task { @MainActor in self?.handleAVFailure(it.error, message: message) }
            }
        })
        let nc = NotificationCenter.default
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] n in
            let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = err.map { Self.describe($0) } ?? "failed to play"
            Task { @MainActor in self?.handleAVFailure(err, message: message) }
        })
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.send(.failed("stream ended")) }
        })
        player.replaceCurrentItem(with: item)
        player.play()
        // A live audio-only item can wait for buffering without ever entering
        // .playing. Parsed asset tracks are independent evidence of the same
        // no-decodable-video condition used by scheduleVideoCheck.
        Task { [weak self, weak item] in
            do {
                let videos = try await asset.loadTracks(withMediaType: .video)
                guard videos.isEmpty else { return }
                let audio = try await asset.loadTracks(withMediaType: .audio)
                guard !audio.isEmpty, let self, let item,
                      self.player.currentItem === item else { return }
                self.send(.unplayable("no decodable video track (AVPlayer parsed audio only)"))
            } catch {
                guard let self, let item, self.player.currentItem === item,
                      MPVEngine.isAVFormatError(error) else { return }
                self.handleAVFailure(error, message: Self.describe(error))
            }
        }
    }

    private static func probeDeclaredVideoFormats(_ stream: StreamSource) async -> (unsupported: Bool, variant: URL?) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 5
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: stream.url, timeoutInterval: 4)
        for (key, value) in stream.httpHeaders { request.setValue(value, forHTTPHeaderField: key) }
        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled, data.count <= 512 * 1024,
                  let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let text = String(data: data, encoding: .utf8) else { return (false, nil) }
            let unsupported = MPVEnginePolicy.hasNoPlayableVideoVariant(in: text, supportsCodecs: {
                AVURLAsset.isPlayableExtendedMIMEType("video/mp4; codecs=\"\($0)\"")
            })
            return (unsupported, unsupported ? MPVEnginePolicy.selectHighestBandwidthVariant(
                from: text, baseURL: response.url ?? stream.url) : nil)
        } catch { return (false, nil) } // Network errors are not format evidence.
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard player.currentItem != nil else { return }
        switch status {
        case .playing:
            hasPlayedCurrentItem = true
            if startupSeconds == nil, let t0 = loadStartedAt { startupSeconds = Date().timeIntervalSince(t0) }
            if firstPlayingMediaTime == nil {
                let t = player.currentTime().seconds
                if t.isFinite { firstPlayingMediaTime = t }
            }
            send(.didStartPlaying)
            scheduleVideoCheck()
        case .waitingToPlayAtSpecifiedRate:
            if hasPlayedCurrentItem { send(.stallBegan) }
        case .paused:
            break
        @unknown default:
            break
        }
    }

    /// A stream whose video AVFoundation cannot decode (e.g. HEVC in MPEG-TS) plays audio only and exposes no video
    /// track. Shortly after it starts, treat that as unplayable so the channel moves on to its next stream.
    private func scheduleVideoCheck() {
        guard let item = player.currentItem, checkedItem !== item else { return }
        checkedItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.videoCheckDelay) { [weak self] in
            guard let self, self.player.currentItem === item else { return }
            let kinds = item.tracks.compactMap { $0.assetTrack?.mediaType }
            if !kinds.contains(.video) {
                let list = kinds.map(\.rawValue).joined(separator: ",")
                self.send(.unplayable("no decodable video track (AVPlayer tracks: \(list.isEmpty ? "none" : list))"))
            }
        }
    }

    static let videoCheckDelay: TimeInterval = 3
    private weak var checkedItem: AVPlayerItem?

    nonisolated private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var s = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError { s += " (\(u.domain) \(u.code))" }
        return s
    }
}
