import AVFoundation
import CoreImage
import AntennaCore
import Combine
import Foundation

/// Drives AVPlayer for the current channel through `PlaybackStateMachine` (retries, fallback streams, "Channel unavailable").
@MainActor
final class PlayerController: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var phase: PlaybackStateMachine.Phase = .idle
    @Published private(set) var channel: Channel?
    /// Frames of the current item, pulled by VideoView.
    private(set) var videoOutput: AVPlayerItemVideoOutput?
    /// Pixel size of the last frame shown.
    var lastFrameSize: CGSize = .zero
    /// The last frame shown (for window captures, which cannot read the IOSurface-backed layer).
    var lastPixelBuffer: CVPixelBuffer?

    func latestFrameImage() -> CGImage? {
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
        self.channel = channel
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
        apply(machine.handle(event))
    }

    private func detachItem() {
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
        let stream = channel.streams[streamIndex]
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
            guard it.status == .failed else { return }
            let message = it.error.map { Self.describe($0) } ?? "player item failed"
            Task { @MainActor in self?.send(.failed(message)) }
        })
        let nc = NotificationCenter.default
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] n in
            let err = n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let message = err.map { Self.describe($0) } ?? "failed to play"
            Task { @MainActor in self?.send(.failed(message)) }
        })
        notificationTokens.append(nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.send(.failed("stream ended")) }
        })
        player.replaceCurrentItem(with: item)
        player.play()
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
