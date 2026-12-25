import AntennaCore
import AppKit
import AVFoundation
import Foundation
#if ANTENNA_MPV
import CLibMPV
import Darwin
#endif

struct MPVEngineSnapshot: Sendable {
    enum State: String, Sendable { case stopped, loading, playing, stalled, failed }
    var state: State = .stopped
    var presentationSize: CGSize = .zero
    var mediaTime: Double = 0
    var firstPlayingMediaTime: Double?
    var secondsAdvanced: Double = 0
    var startupSeconds: Double?
    var muted = true
    var volume: Float = 1
    var hardwareDecoder: String?
    var errors: [String] = []
    /// The stream arrived but holds nothing this Mac can decode; false for connection errors, which may pass.
    var undecodable = false
    var loadCount = 0
    var numericStats: [String: Double] = [:]
    var audioOutput: String?
    var videoSync: String?
    /// JSON-ready diagnostics; absent libmpv properties remain absent, never zero-filled.
    var engineStats: [String: Any] {
        var result: [String: Any] = numericStats
        result["hwdec"] = hardwareDecoder ?? "unknown"
        result["audioOutput"] = audioOutput ?? "unknown"
        result["videoSync"] = videoSync ?? "unknown"
        result["renderScheduling"] = "serial OpenGL queue + IOSurface"
        return result
    }
}

enum MPVEngineError: LocalizedError {
    case unavailable
    case operation(String, Int32)
    case rendering(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "This build does not include libmpv. Install mpv and rebuild."
        case .operation(let operation, let code):
            #if ANTENNA_MPV
            return "libmpv \(operation): \(String(cString: mpv_error_string(code))) (\(code))"
            #else
            return "libmpv \(operation): \(code)"
            #endif
        case .rendering(let message): return message
        }
    }
}

/// Controller integration:
/// 1. Keep AVPlayer for HLS until `.unplayable` or `isAVFormatError` proves a
///    decode/format problem. Consult MPVEnginePolicy before advancing streams.
/// 2. Create this engine with the current mute/volume and self-test flag, insert
///    `view` underneath the existing overlays in VideoView, then call `load`.
/// 3. Forward the shared mute/volume to `setAudio`; translate `onStateChange` to
///    the retry machine and `snapshot` to test metrics. Stop AVPlayer on handoff.
/// 4. Reparent the SAME view when docking; do not load again. `loadCount` measures
///    continuity. The view consumes no input and draws no controls or OSD.
/// 5. Call `shutdown` when discarding the engine. No preferences or cache paths
///    are read or written by this component.
@MainActor
final class MPVEngine {
    static var isAvailable: Bool {
        #if ANTENNA_MPV
        true
        #else
        false
        #endif
    }

    private(set) var snapshot = MPVEngineSnapshot()
    var onUpdate: ((MPVEngineSnapshot) -> Void)?
    /// State transitions only, so a failed item is forwarded to retries once.
    var onStateChange: ((MPVEngineSnapshot) -> Void)?
    let view: MPVEngineView
    #if ANTENNA_MPV
    private let core: MPVEngineCore
    #endif
    private var closed = false
    private var playbackActivity: NSObjectProtocol?

    init(muted: Bool, volume: Float, selfTest: Bool) throws {
        #if ANTENNA_MPV
        // Keep the normal audio device and clock in self-tests; silence precedes initialize/load.
        let core = try MPVEngineCore(muted: selfTest || muted, volume: selfTest ? 0 : volume, selfTest: selfTest)
        self.core = core
        do { view = try MPVEngineView(handle: core.handle) }
        catch { core.destroy(); throw error }
        snapshot.muted = selfTest || muted
        snapshot.volume = selfTest ? 0 : Self.clampedVolume(volume)
        let proofStart = ProcessInfo.processInfo.systemUptime
        var lastProofSample = proofStart - 1
        core.start { [weak self] value in
            guard let self, !self.closed else { return }
            let previous = self.snapshot.state
            var measured = value
            measured.numericStats.merge(self.view.timingStats) { _, renderer in renderer }
            self.snapshot = measured
            if selfTest {
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastProofSample >= 0.99 {
                    lastProofSample = now
                    self.view.samplePresentationMetrics()
                    var sample = measured.engineStats
                    sample["elapsed"] = now - proofStart
                    sample["state"] = measured.state.rawValue
                    sample["mediaTime"] = measured.mediaTime
                    sample["secondsAdvanced"] = measured.secondsAdvanced
                    var usage = rusage()
                    if getrusage(RUSAGE_SELF, &usage) == 0 {
                        sample["cpuSeconds"] = [usage.ru_utime, usage.ru_stime].reduce(0.0) {
                            $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000
                        }
                    }
                    if let data = try? JSONSerialization.data(withJSONObject: sample, options: [.sortedKeys]),
                       let line = String(data: data, encoding: .utf8) {
                        print("mpv-sample " + line)
                    }
                }
            }
            self.onUpdate?(measured)
            if previous != measured.state { self.onStateChange?(measured) }
        }
        #else
        throw MPVEngineError.unavailable
        #endif
    }

    func load(_ source: StreamSource, resolvedURL: URL? = nil) {
        guard !closed else { return }
        #if ANTENNA_MPV
        if playbackActivity == nil {
            playbackActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .idleDisplaySleepDisabled], reason: "Live video playback")
        }
        core.load(source, resolvedURL: resolvedURL)
        #endif
    }

    /// Unit volume, matching AVPlayer (0...1). Self-tests always remain muted.
    func setAudio(muted: Bool, volume: Float) {
        guard !closed else { return }
        #if ANTENNA_MPV
        core.setAudio(muted: muted, volume: Self.clampedVolume(volume))
        #endif
    }

    func stop() {
        guard !closed else { return }
        if let playbackActivity { ProcessInfo.processInfo.endActivity(playbackActivity) }
        playbackActivity = nil
        #if ANTENNA_MPV
        core.stop()
        #endif
    }

    func latestFrameImage() -> CGImage? { view.latestFrameImage() }

    func shutdown() {
        guard !closed else { return }
        closed = true
        if let playbackActivity { ProcessInfo.processInfo.endActivity(playbackActivity) }
        playbackActivity = nil
        onUpdate = nil
        onStateChange = nil
        #if ANTENNA_MPV
        // Drain control work while the render queue can still service callbacks.
        core.shutdown(renderer: view)
        #endif
    }

    deinit {
        if let playbackActivity { ProcessInfo.processInfo.endActivity(playbackActivity) }
        #if ANTENNA_MPV
        core.shutdown(renderer: view)
        #endif
    }

    nonisolated static func clampedVolume(_ volume: Float) -> Float {
        volume.isFinite ? min(1, max(0, volume)) : 0
    }

    /// Traverse wrapped AVFoundation errors, excluding network/auth/timeouts.
    nonisolated static func isAVFormatError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        var seen = Set<ObjectIdentifier>()
        while let value = current, seen.insert(ObjectIdentifier(value)).inserted {
            if value.domain == AVFoundationErrorDomain,
               [AVError.Code.fileFormatNotRecognized.rawValue,
                AVError.Code.decoderNotFound.rawValue,
                AVError.Code.decodeFailed.rawValue].contains(value.code) { return true }
            // VideoToolbox: missing decoder, unsupported format, decoder failure.
            if value.domain == NSOSStatusErrorDomain,
               [-12906, -12910, -12911].contains(value.code) { return true }
            current = value.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}

#if ANTENNA_MPV
/// Client API calls run independently of the render queue. A synchronous
/// property read must never hold up GL.
private final class MPVEngineCore: @unchecked Sendable {
    let handle: OpaquePointer
    private let queue = DispatchQueue(label: "io.github.rhan1.antenna.mpv.control", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var closed = false
    private var destroyed = false
    private var value = MPVEngineSnapshot()
    private var loadedAt: Date?
    private var playingAt: Date?
    private var lastMediaTime: Double?
    private var zeroPosSince: Date?
    private var awaitingStart = false
    private var currentEntry: Int64?
    private var loadGeneration: UInt64 = 0
    private var resolveTask: URLSessionDataTask?
    private let resolveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 5
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()
    private let selfTest: Bool
    private var update: (@MainActor (MPVEngineSnapshot) -> Void)?

    init(muted: Bool, volume: Float, selfTest: Bool) throws {
        guard let handle = mpv_create() else { throw MPVEngineError.rendering("libmpv could not allocate a player") }
        self.handle = handle
        self.selfTest = selfTest
        do {
            let options = [
                ("config", "no"), ("load-scripts", "no"), ("ytdl", "no"),
                ("terminal", "no"), ("osc", "no"), ("osd-level", "0"),
                ("sid", "no"), ("sub-visibility", "no"),
                ("input-default-bindings", "no"), ("input-vo-keyboard", "no"),
                ("input-cursor", "no"), ("input-terminal", "no"),
                ("vo", "libmpv"), ("hwdec", "auto-safe"), ("hls-bitrate", "max"),
                ("cache", "yes"), ("demuxer-max-bytes", "50M"),
                ("stream-lavf-o", "reconnect_streamed=1"),
                ("demuxer-lavf-analyzeduration", "1"),
                ("idle", "yes"), ("keep-open", "no"), ("audio-display", "no"),
                ("title", "Antenna"), ("force-window", "no"),
                ("mute", muted ? "yes" : "no"),
                ("volume", Self.mpvVolume(MPVEngine.clampedVolume(volume))),
            ]
            for (name, option) in options {
                try Self.check(mpv_set_option_string(handle, name, option), "option \(name)")
            }
            try Self.check(mpv_initialize(handle), "initialize")
            if selfTest { mpv_request_log_messages(handle, "warn") }
            value.muted = muted
            value.volume = MPVEngine.clampedVolume(volume)
        } catch {
            mpv_terminate_destroy(handle)
            throw error
        }
    }

    func start(update: @escaping @MainActor (MPVEngineSnapshot) -> Void) {
        queue.async { [self] in
            guard !self.closed else { return }
            self.update = update
        }
    }

    /// Runs from `load` to `stop`; a stopped player must not wake the app.
    private func startTimer() {
        guard timer == nil else { return }
        // Events of the stopped stream say nothing about the next one.
        while let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE {}
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.poll() }
        self.timer = timer
        timer.resume()
    }

    func load(_ source: StreamSource, resolvedURL: URL? = nil) {
        queue.async {
            guard !self.closed else { return }
            self.resolveTask?.cancel()
            self.resolveTask = nil
            self.loadGeneration &+= 1
            let generation = self.loadGeneration
            self.value = MPVEngineSnapshot(muted: self.value.muted, volume: self.value.volume,
                                          loadCount: self.value.loadCount + 1)
            self.value.state = .loading
            self.loadedAt = Date()
            self.playingAt = nil
            self.lastMediaTime = nil
            self.zeroPosSince = nil
            self.awaitingStart = true
            self.currentEntry = nil
            self.startTimer()
            self.publish()

            if let resolvedURL {
                self.issueLoad(url: resolvedURL, source: source, generation: generation)
            } else if MPVEnginePolicy.isHLS(source.url) {
                self.resolveAndLoadHLS(source, generation: generation)
            } else {
                self.issueLoad(url: source.url, source: source, generation: generation)
            }
        }
    }

    private func resolveAndLoadHLS(_ source: StreamSource, generation: UInt64) {
        var request = URLRequest(url: source.url)
        request.timeoutInterval = 4
        if let ua = source.userAgent, !ua.isEmpty, !ua.contains("\r"), !ua.contains("\n") {
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        if let ref = source.referrer, !ref.isEmpty, !ref.contains("\r"), !ref.contains("\n") {
            request.setValue(ref, forHTTPHeaderField: "Referer")
        }
        let task = resolveSession.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            var targetURL = source.url
            if let data, data.count <= 512 * 1024,
               let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
               let selected = MPVEnginePolicy.selectHighestBandwidthVariant(
                   from: text, baseURL: response?.url ?? source.url
               ) {
                targetURL = selected
            }
            self.queue.async {
                self.issueLoad(url: targetURL, source: source, generation: generation)
            }
        }
        self.resolveTask = task
        task.resume()
    }

    private func issueLoad(url: URL, source: StreamSource, generation: UInt64) {
        guard !closed, generation == loadGeneration else { return }
        resolveTask = nil
        do {
            // Reapply audio BEFORE load, even when transitioning channels.
            try audio()
            let ua = (source.userAgent?.isEmpty == false) ? source.userAgent! : "libmpv"
            let ref = source.referrer ?? ""
            for (name, header) in [("user-agent", ua), ("referrer", ref)] {
                guard !header.contains("\r"), !header.contains("\n") else {
                    throw MPVEngineError.rendering("Invalid stream HTTP header")
                }
                try Self.check(mpv_set_property_string(handle, name, header), name)
            }
            // A selected HLS rendition is already known to be a media playlist.
            // Open it directly and limit the scan needed to populate track info.
            let selected4KPlaylist = source.qualityLines >= 2160 && url != source.url && MPVEnginePolicy.isHLS(url)
            try Self.check(mpv_set_property_string(handle, "options/demuxer-lavf-format",
                                                   selected4KPlaylist ? "hls" : ""), "set demuxer format")
            try Self.check(mpv_set_property_string(handle, "options/demuxer-lavf-probesize",
                                                   selected4KPlaylist ? "131072" : "5000000"), "set demuxer probe size")
            try Self.check(mpv_set_property_string(handle, "options/demuxer-lavf-probe-info",
                                                   selected4KPlaylist ? "no" : "auto"), "set demuxer probe mode")
            try command(["loadfile", url.absoluteString, "replace"])
        } catch { fail(error.localizedDescription) }
        publish()
    }

    func setAudio(muted: Bool, volume: Float) {
        queue.async {
            guard !self.closed else { return }
            self.value.muted = self.selfTest || muted
            self.value.volume = self.selfTest ? 0 : volume
            do { try self.audio() } catch { self.fail(error.localizedDescription) }
            self.publish()
        }
    }

    private func audio() throws {
        try Self.check(mpv_set_property_string(handle, "mute", value.muted ? "yes" : "no"), "mute")
        try Self.check(mpv_set_property_string(handle, "volume", Self.mpvVolume(value.volume)), "volume")
    }

    /// mpv cubes its volume; AVPlayer's is linear.
    private static func mpvVolume(_ volume: Float) -> String { String(cbrt(volume) * 100) }

    func stop() {
        queue.async {
            guard !self.closed else { return }
            self.timer?.cancel()
            self.timer = nil
            self.loadGeneration &+= 1
            self.resolveTask?.cancel()
            self.resolveTask = nil
            do { try self.command(["stop"]) } catch { self.fail(error.localizedDescription) }
            self.awaitingStart = true
            self.lastMediaTime = nil
            self.zeroPosSince = nil
            self.value.state = .stopped
            self.publish()
        }
    }

    func shutdown(renderer: MPVEngineView) {
        queue.async {
            guard !self.closed else { return }
            self.closed = true
            self.loadGeneration &+= 1
            self.resolveTask?.cancel()
            self.resolveTask = nil
            self.resolveSession.invalidateAndCancel()
            self.timer?.cancel()
            self.timer = nil
            self.update = nil
            // The renderer and core stay retained until disposal completes.
            DispatchQueue.main.async {
                renderer.shutdown()
                self.queue.async {
                    guard !self.destroyed else { return }
                    self.destroyed = true
                    mpv_terminate_destroy(self.handle)
                }
            }
        }
    }

    func destroy() {
        queue.sync {
            guard !destroyed else { return }
            destroyed = true
            closed = true
            loadGeneration &+= 1
            resolveTask?.cancel()
            resolveTask = nil
            resolveSession.invalidateAndCancel()
            timer?.cancel()
            timer = nil
            mpv_terminate_destroy(handle)
        }
    }

    private func command(_ arguments: [String]) throws {
        let strings = arguments.map { strdup($0) }
        defer { strings.forEach { free($0) } }
        var argv: [UnsafePointer<CChar>?] = strings.map { $0.map { UnsafePointer<CChar>($0) } } + [nil]
        try Self.check(mpv_command(handle, &argv), arguments[0])
    }

    private func poll() {
        guard !closed else { return }
        while let event = mpv_wait_event(handle, 0), event.pointee.event_id != MPV_EVENT_NONE {
            switch event.pointee.event_id {
            case MPV_EVENT_LOG_MESSAGE:
                if selfTest, let entry = event.pointee.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee,
                   let message = entry.text {
                    print("libmpv: " + String(cString: message).trimmingCharacters(in: .whitespacesAndNewlines))
                }
            case MPV_EVENT_START_FILE:
                awaitingStart = false
                currentEntry = event.pointee.data?.assumingMemoryBound(to: mpv_event_start_file.self).pointee.playlist_entry_id
            case MPV_EVENT_PLAYBACK_RESTART where !awaitingStart:
                value.state = .playing
                if playingAt == nil { playingAt = Date() }
            case MPV_EVENT_END_FILE where !awaitingStart:
                guard let data = event.pointee.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                      currentEntry == data.playlist_entry_id else { continue }
                if data.reason == MPV_END_FILE_REASON_ERROR {
                    fail(MPVEngineError.operation("playback", data.error).localizedDescription,
                         undecodable: [MPV_ERROR_NOTHING_TO_PLAY.rawValue, MPV_ERROR_UNSUPPORTED.rawValue].contains(data.error))
                } else if data.reason == MPV_END_FILE_REASON_EOF {
                    fail("Stream ended")
                }
            case MPV_EVENT_SHUTDOWN:
                value.state = .stopped
            default: break
            }
        }
        if !awaitingStart, value.state == .playing || value.state == .stalled {
            let width = number("video-params/w")
            let height = number("video-params/h")
            if let width, let height, width > 0, height > 0 {
                value.presentationSize = CGSize(width: width, height: height)
                if let time = number("time-pos"), time.isFinite {
                    value.mediaTime = time
                    if value.firstPlayingMediaTime == nil {
                        if time > 0 {
                            value.firstPlayingMediaTime = time
                            lastMediaTime = time
                            value.startupSeconds = loadedAt.map { Date().timeIntervalSince($0) }
                        } else {
                            if zeroPosSince == nil { zeroPosSince = Date() }
                            if let zeroPosSince, Date().timeIntervalSince(zeroPosSince) >= 0.5 {
                                value.firstPlayingMediaTime = time
                                lastMediaTime = time
                                value.startupSeconds = loadedAt.map { Date().timeIntervalSince($0) }
                            }
                        }
                    } else if let previous = lastMediaTime {
                        let delta = time - previous
                        if delta > 0, delta < 10 {
                            value.secondsAdvanced += delta
                        }
                        lastMediaTime = time
                    }
                }
            } else if let playingAt, Date().timeIntervalSince(playingAt) >= 3 {
                fail("No decodable video track", undecodable: true)
                try? command(["stop"])
                publish()
                return
            }
            var paused: Int32 = 0
            if mpv_get_property(handle, "paused-for-cache", MPV_FORMAT_FLAG, &paused) >= 0 {
                value.state = paused == 0 ? .playing : .stalled
            }
            if selfTest {
                value.hardwareDecoder = string("hwdec-current")
                value.audioOutput = string("current-ao")
                value.videoSync = string("video-sync")
                for (key, property) in [
                    ("droppedFrames", "frame-drop-count"), ("delayedFrames", "vo-delayed-frame-count"),
                    ("decoderDroppedFrames", "decoder-frame-drop-count"), ("avsync", "avsync"),
                    ("mistimedFrames", "mistimed-frame-count"), ("cacheSeconds", "demuxer-cache-duration"),
                    ("cacheSpeed", "cache-speed"),
                    ("estimatedFps", "estimated-vf-fps"), ("containerFps", "container-fps"),
                    ("displayFps", "display-fps"), ("audioBuffer", "audio-buffer"),
                    ("speedCorrection", "audio-speed-correction"),
                ] {
                    if let measurement = number(property), measurement.isFinite { value.numericStats[key] = measurement }
                }
                if let track = string("aid") { value.numericStats["audioTracksSelected"] = track == "no" ? 0 : 1 }
            }
            value.numericStats["mute"] = string("mute") == "yes" ? 1 : 0
            value.numericStats["volume"] = number("volume")
        }
        publish()
    }

    private func string(_ property: String) -> String? {
        guard let result = mpv_get_property_string(handle, property) else { return nil }
        defer { mpv_free(result) }
        return String(cString: result)
    }

    private func number(_ property: String) -> Double? {
        var result: Double = 0
        return mpv_get_property(handle, property, MPV_FORMAT_DOUBLE, &result) >= 0 ? result : nil
    }

    private func fail(_ message: String, undecodable: Bool = false) {
        value.errors.append(message)
        value.undecodable = undecodable
        value.state = .failed
    }

    private func publish() {
        guard let update else { return }
        let snapshot = value
        DispatchQueue.main.async { update(snapshot) }
    }

    private static func check(_ code: Int32, _ operation: String) throws {
        if code < 0 { throw MPVEngineError.operation(operation, code) }
    }
}
#endif
