// Shared helpers for tests of the real Mac app objects (AppModel, PlayerController, AppDelegate).
//
// - `AppSandbox`: a temporary data folder and defaults suite. `makeModel()` builds a muted AppModel with a fake
//   network path; `launchApp(...)` runs the real AppDelegate launch, muted, its window outside every display.
// - `FakeClock`: drives PlayerController's retries and reloads by hand. Its timers (20 s start, 15 s stall) stay real
//   unless a test sets `makeTimer`.
// - `FakeNetworkPath`: pushes network changes. `LoopbackHLS`: a small video server on 127.0.0.1 that logs requests.
// - `deadURL` refuses at once. `waitUntil` polls without blocking the main thread.
//
// No sound, no window on a display, no internet, nothing of the user's own settings.

import AVFoundation
import AntennaCore
import AppKit
import Network
import XCTest
@testable import Antenna

let deadURL = URL(string: "http://127.0.0.1:1/dead.m3u8")!

func testChannel(_ id: String, _ urls: URL...) -> Channel {
    Channel(id: id, name: "Test \(id)", country: "US", streams: urls.map { StreamSource(url: $0) })
}

/// Polls `condition` on the main actor; false when it did not become true within `seconds`.
@MainActor
func waitUntil(_ seconds: TimeInterval = 60, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() >= deadline { return false }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return true
}

// MARK: - The app

@MainActor
final class AppSandbox {
    let folder: URL
    let defaults: UserDefaults
    let clock = FakeClock()
    let network = FakeNetworkPath()
    private var suite: String { folder.appendingPathComponent("defaults").path }
    private var models: [AppModel] = []
    /// NSApplication does not retain its delegate, and the app under test expects to live until the process ends.
    private static var launched: [AppDelegate] = []

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-app-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("defaults").path))
        NSApplication.shared.setActivationPolicy(.prohibited)
        Offscreen.isOn = true
    }

    /// The app's own model and player with recovery running, on the fake clock and the fake network path.
    func makeModel(channels: [Channel] = [], availabilityStore: AvailabilityStore? = nil,
                   store: CatalogStore? = nil, logos: LogoCache? = nil, schedule: ScheduleService? = nil) -> AppModel {
        let model = AppModel(prefs: Preferences(defaults: defaults),
                             store: store ?? CatalogStore(cacheDirectory: folder, fetcher: FailingFetcher()),
                             schedule: schedule ?? ScheduleService(providers: []),
                             logos: logos ?? LogoCache(directory: folder.appendingPathComponent("Logos", isDirectory: true)),
                             forceMuted: true,
                             availabilityStore: availabilityStore ?? AvailabilityStore(cacheDirectory: folder, isSelfTest: true))
        model.isSelfTest = true
        model.playerController.selfTest = true
        model.setCatalogForTesting(Catalog(channels: channels))
        useFakes(in: model.playerController)
        model.startNetworkMonitor(network)
        models.append(model)
        return model
    }

    /// The real launch: menus, player window and first channel, as `--self-test --offscreen --muted` does it.
    func launchApp(channels: [Channel], start: String, pins: [String] = []) throws -> AppDelegate {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let catalog = folder.appendingPathComponent("fixture-catalog.json")
        try encoder.encode(Catalog(channels: channels)).write(to: catalog)
        var options = LaunchOptions()
        options.selfTestSeconds = 1_000_000 // the self-test ends the process when its time is up; never here
        options.offscreen = true
        options.muted = true
        options.offlineCatalog = true
        options.dataDir = folder.path
        options.defaultsSuite = suite
        options.regionFixtureCatalog = catalog.path
        options.channel = start
        options.seedPins = pins
        let app = AppDelegate(options: options)
        Self.launched.append(app)
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        models.append(app.model)
        return app
    }

    private func useFakes(in player: PlayerController) {
        player.uptime = { [clock] in clock.now }
        player.runLater = { [clock] in clock.schedule(after: $0, $1) }
        player.startRecovery(monitor: network)
    }

    /// Stops playback, hides the off-screen windows and removes the folder.
    func close() {
        for model in models { model.stopPlayback() }
        for window in NSApp.windows where window is PlayerWindow { window.orderOut(nil) }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Presses Cmd-`key` through the app's real main menu, in this process only.
@MainActor
func pressCommand(_ key: String) throws -> Bool {
    let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: 0, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
    return try XCTUnwrap(NSApp.mainMenu).performKeyEquivalent(with: event)
}

// MARK: - Fakes

@MainActor
final class FakeClock {
    private(set) var now: TimeInterval = 1000
    private var work: [(due: TimeInterval, item: DispatchWorkItem)] = []
    /// Delayed work that is still going to run.
    var pending: Int { work.filter { !$0.item.isCancelled }.count }

    func schedule(after delay: TimeInterval, _ item: DispatchWorkItem) { work.append((now + delay, item)) }

    /// For `PlayerController.makeTimer`, in tests that need the start and stall timeouts on this clock too.
    func makeTimer(_ delay: TimeInterval, _ block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer(timeInterval: delay, repeats: false, block: block)
        schedule(after: delay, DispatchWorkItem { if timer.isValid { timer.fire() } })
        return timer
    }

    /// Moves time forward and runs what falls due, in order.
    func advance(by seconds: TimeInterval) {
        let end = now + seconds
        while let next = work.indices.filter({ work[$0].due <= end }).min(by: { work[$0].due < work[$1].due }) {
            let (due, item) = work.remove(at: next)
            now = max(now, due)
            if !item.isCancelled { item.perform() }
        }
        now = end
    }
}

final class FakeNetworkPath: NetworkPathMonitoring, @unchecked Sendable {
    static let wifi = NetworkPathSnapshot(satisfied: true, interfaces: ["en0"])
    static let vpn = NetworkPathSnapshot(satisfied: true, interfaces: ["en0", "utun4"])
    static let down = NetworkPathSnapshot(satisfied: false, interfaces: [])
    private let lock = NSLock()
    private var handlers: [@Sendable (NetworkPathSnapshot) -> Void] = []
    func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void) { lock.withLock { handlers.append(handler) } }
    func stop() { lock.withLock { handlers.removeAll() } }

    /// Reports a network change and returns once the player has seen it.
    @MainActor func push(_ snapshot: NetworkPathSnapshot) async {
        let current = lock.withLock { handlers }
        for handler in current { handler(snapshot) }
        await Task { @MainActor in }.value
    }
}

// MARK: - Local video

/// Serves one silent 60 s test video at `/<name>/index.m3u8` for every name, on 127.0.0.1 only.
final class LoopbackHLS: @unchecked Sendable {
    private let listener: NWListener
    private let files: [String: Data]
    private let queue = DispatchQueue(label: "antenna.test-hls")
    private let lock = NSLock()
    private var log: [String] = []
    private var dropped: Set<String> = []
    private var short: Set<String> = []
    private var hung: Set<String> = []
    private var truncated: [String: @Sendable () -> Bool] = [:]
    private var refused: [String: Bool] = [:]
    private var refusedTV: Set<String> = []
    private var requiredHeaders: [String: [String: String]] = [:]
    private var cors: [String: String] = [:]
    private var replaced: [String: Data] = [:]
    private var heldConnections: [NWConnection] = []

    static func start() async throws -> LoopbackHLS {
        let server = try LoopbackHLS(files: await TestVideo.files())
        for _ in 0..<250 where (server.listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        guard (server.listener.port?.rawValue ?? 0) != 0 else { throw URLError(.cannotConnectToHost) }
        return server
    }

    private init(files: [String: Data]) throws {
        self.files = files
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(connection, Data())
        }
        listener.start(queue: queue)
    }

    func url(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/\(name)/index.m3u8")! }
    /// How often the playlist of `name` was asked for.
    var requests: [String] { lock.withLock { log } }
    func playlistRequests(_ name: String) -> Int { lock.withLock { log.filter { $0 == "/\(name)/index.m3u8" }.count } }
    /// Close connections for `name` with no HTTP response, simulating a lost network.
    func setDrop(_ name: String, _ on: Bool) { lock.withLock { if on { dropped.insert(name) } else { dropped.remove(name) } } }
    /// Serve a 1-segment (2 s) playlist for `name` so playback starts and ends shortly after.
    func setShort(_ name: String, _ on: Bool) { lock.withLock { if on { short.insert(name) } else { short.remove(name) } } }
    /// Accept requests for `name` and never answer, simulating a socket orphaned by a VPN switch.
    func setHang(_ name: String, _ on: Bool) { lock.withLock { if on { hung.insert(name) } else { hung.remove(name) } } }
    /// Break off answers for `name` half way for as long as `condition` holds, simulating connections lost in transfer.
    func setTruncate(_ name: String, while condition: @escaping @Sendable () -> Bool) { lock.withLock { truncated[name] = condition } }
    /// This server is also an HTTP or SOCKS5 proxy (no login) to itself, standing in for a region server.
    var asProxy: ProxyConfig { ProxyConfig(host: "127.0.0.1", port: Int(listener.port!.rawValue)) }
    /// Answer "403 Forbidden" for `name`; with `exceptViaProxy` only to requests that do not come through `asProxy`.
    func setRefuse(_ name: String, exceptViaProxy: Bool = false) { lock.withLock { refused[name] = exceptViaProxy } }
    /// Answer "403 Forbidden" to direct fetches from the pretend TV (which sends Origin), allowing fetches from the Mac.
    func setRefuseTV(_ name: String) { _ = lock.withLock { refusedTV.insert(name) } }
    /// Answer "403 Forbidden" unless every header in `headers` matches the request.
    func setRequiredHeaders(_ name: String, _ headers: [String: String]) { lock.withLock { requiredHeaders[name] = headers } }
    /// Send `Access-Control-Allow-Origin` for `name`.
    func setCORS(_ name: String, _ origin: String) { lock.withLock { cors[name] = origin } }
    /// Serve `name` as a master playlist that offers the videos of `variants`, in this order.
    func setVariants(_ name: String, _ variants: [String]) {
        let lines = variants.map { "#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=320x180\n/\($0)/index.m3u8\n" }
        lock.withLock { replaced["/\(name)/index.m3u8"] = Data(("#EXTM3U\n" + lines.joined()).utf8) }
    }
    /// Serve `name` as a 4K master playlist whose only video AVPlayer declines, so the second player opens it.
    /// `localhost`, because the app never opens a rendition on a bare IP address.
    func fourKURL(_ name: String) -> URL {
        let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=9000000,RESOLUTION=3840x2160,CODECS=\"hev1.2.4.L153.B0\"\nmedia.m3u8\n"
        lock.withLock {
            replaced["/\(name)/index.m3u8"] = Data(master.utf8)
            replaced["/\(name)/media.m3u8"] = files["index.m3u8"]
        }
        return URL(string: "http://localhost:\(listener.port!.rawValue)/\(name)/index.m3u8")!
    }
    /// The whole video as one plain file, which only the second player opens.
    func fileURL(_ name: String) -> URL { URL(string: "http://localhost:\(listener.port!.rawValue)/\(name)/whole.mp4")! }
    /// The 4K rendition of `name` gets another address, as servers with expiring links do; the old one is gone.
    func moveRendition(_ name: String) {
        lock.withLock {
            let master = String(decoding: replaced["/\(name)/index.m3u8"]!, as: UTF8.self)
            replaced["/\(name)/index.m3u8"] = Data(master.replacingOccurrences(of: "media.m3u8", with: "moved.m3u8").utf8)
            replaced["/\(name)/moved.m3u8"] = replaced.removeValue(forKey: "/\(name)/media.m3u8")
        }
    }
    /// Give the video of `name` a codec no player knows.
    func setUndecodable(_ name: String) { setCodec(name, "zzzz") }
    /// Label the video of `name` with another codec name; "avc2" is one that only the second player takes.
    func setCodec(_ name: String, _ codec: String) {
        var initial = files["init.mp4"]!
        while let old = initial.range(of: Data("avc1".utf8)), codec != "avc1" { initial.replaceSubrange(old, with: Data(codec.utf8)) }
        lock.withLock { replaced["/\(name)/init.mp4"] = initial }
    }
    /// Serve `name` as silent sound without a video track, which is all AVPlayer sees of a video it cannot decode.
    func setSoundOnly(_ name: String, _ on: Bool) {
        let frame: [UInt8] = [0xFF, 0xF1, 0x50, 0x40, 0x01, 0xBF, 0xFC, 0x00, 0xC8, 0x00, 0x80, 0x23, 0x80] // AAC, 1024 samples
        let segments = String(repeating: "#EXTINF:2.0,\nsound.aac\n", count: 30)
        lock.withLock {
            replaced["/\(name)/index.m3u8"] = on ? Data(("#EXTM3U\n#EXT-X-TARGETDURATION:2\n" + segments + "#EXT-X-ENDLIST\n").utf8) : nil
            replaced["/\(name)/sound.aac"] = on ? Data((0..<86).flatMap { _ in frame }) : nil
        }
    }
    /// The playlist of `name` arrives, its video sits on an address that refuses every connection.
    func setUnreachableSegments(_ name: String) {
        let playlist = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2.0,\nhttp://127.0.0.1:1/a.ts\n#EXT-X-ENDLIST\n"
        lock.withLock { replaced["/\(name)/media.m3u8"] = Data(playlist.utf8) }
    }
    func stop() {
        let held = lock.withLock { let old = heldConnections; heldConnections.removeAll(); return old }
        for connection in held { connection.cancel() }
        listener.cancel()
    }

    private func receive(_ connection: NWConnection, _ buffer: Data, viaProxy: Bool = false) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            let all = buffer + (data ?? Data())
            if !viaProxy, all.first == 5 { self.socks(connection, all); return }
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                let request = String(decoding: all[..<end.lowerBound], as: UTF8.self)
                if request.hasPrefix("CONNECT ") {
                    connection.send(content: Data("HTTP/1.1 200 OK\r\n\r\n".utf8), completion: .contentProcessed { _ in })
                    self.receive(connection, Data(all[end.upperBound...]), viaProxy: true)
                } else { self.answer(connection, request, viaProxy: viaProxy) }
            } else if done || error != nil { connection.cancel() } else { self.receive(connection, all, viaProxy: viaProxy) }
        }
    }

    /// A SOCKS5 greeting `05 01 00`, then `05 01 00 <address> <port>`.
    private func socks(_ connection: NWConnection, _ buffer: Data, greeted: Bool = false) {
        let bytes = [UInt8](buffer)
        let length: Int? = !greeted ? (bytes.count >= 2 ? 2 + Int(bytes[1]) : nil)
            : bytes.count >= 5 ? (bytes[3] == 3 ? 7 + Int(bytes[4]) : bytes[3] == 4 ? 22 : 10) : nil
        if let length, bytes.count >= length {
            let reply: [UInt8] = greeted ? [5, 0, 0, 1, 0, 0, 0, 0, 0, 0] : [5, 0]
            connection.send(content: Data(reply), completion: .contentProcessed { _ in })
            let rest = Data(bytes[length...])
            if greeted { receive(connection, rest, viaProxy: true) } else { socks(connection, rest, greeted: true) }
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, !done, error == nil else { connection.cancel(); return }
            self.socks(connection, buffer + (data ?? Data()), greeted: greeted)
        }
    }

    private func answer(_ connection: NWConnection, _ request: String, viaProxy: Bool) {
        let lines = request.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let parts = path.split(separator: "/").map(String.init)
        let stream = parts.first ?? ""
        let name = parts.last ?? ""
        let (isDropped, isShort, isHung) = lock.withLock { () -> (Bool, Bool, Bool) in
            log.append(path)
            return (dropped.contains(stream), short.contains(stream), hung.contains(stream))
        }
        if isDropped { connection.cancel(); return }
        if isHung { lock.withLock { heldConnections.append(connection) }; return }
        var status = "404 Not Found", body = Data(), extra = ""
        let file = lock.withLock { replaced[path] } ?? ((name == "index.m3u8" && isShort) ? files["short.m3u8"] : files[name])
        if let file {
            (status, body) = ("200 OK", file)
            // AVPlayer may ask for parts of a file.
            if let range = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                let ends = range.dropFirst("range: bytes=".count).split(separator: "-", omittingEmptySubsequences: false)
                if let from = ends.first.flatMap({ Int($0) }), from < file.count {
                    let to = min(ends.last.flatMap { Int($0) } ?? file.count - 1, file.count - 1)
                    if to >= from {
                        (status, body) = ("206 Partial Content", file.subdata(in: from..<to + 1))
                        extra = "Content-Range: bytes \(from)-\(to)/\(file.count)\r\n"
                    }
                }
            }
        }
        var requestHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                requestHeaders[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        if let origin = lock.withLock({ cors[stream] }) { extra += "Access-Control-Allow-Origin: \(origin)\r\n" }
        if let exceptViaProxy = lock.withLock({ refused[stream] }), !(exceptViaProxy && viaProxy) { (status, body, extra) = ("403 Forbidden", Data(), "") }
        if requestHeaders["origin"] != nil, lock.withLock({ refusedTV.contains(stream) }) { (status, body, extra) = ("403 Forbidden", Data(), "") }
        if let needed = lock.withLock({ requiredHeaders[stream] }),
           needed.contains(where: { requestHeaders[$0.key.lowercased()] != $0.value }) { (status, body, extra) = ("403 Forbidden", Data(), "") }
        let type = name.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
        if let cut = lock.withLock({ truncated[stream] }), cut() { body = body.prefix(body.count / 2) }
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}

/// Makes the test video once per test run with the system encoder, so no media file sits in the repository.
private enum TestVideo {
    private static let made = Task { try await make() }
    static func files() async throws -> [String: Data] { try await made.value }

    private final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        let lock = NSLock()
        var initial = Data()
        var segments: [Data] = []
        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType) {
            lock.withLock { if segmentType == .initialization { initial = data } else { segments.append(data) } }
        }
    }

    private static func make() async throws -> [String: Data] {
        let (seconds, fps, segment, width, height) = (60, 10, 2, 320, 180)
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(value: CMTimeValue(segment), timescale: 1)
        writer.initialSegmentStartTime = .zero
        let collector = Collector()
        writer.delegate = collector
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoMaxKeyFrameIntervalKey: fps * segment, AVVideoAllowFrameReorderingKey: false]])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? URLError(.cannotCreateFile) }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<seconds * fps {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? URLError(.cannotCreateFile) }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var made: CVPixelBuffer?
            // Not from the adaptor's pool: on a very busy Mac the encoder can take it away in between, and the test process crashed.
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            guard let buffer = made else { throw URLError(.cannotCreateFile) }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer)!, Int32(frame % 200 + 20), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
                throw writer.error ?? URLError(.cannotCreateFile)
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? URLError(.cannotCreateFile) }
        let (initial, segments) = collector.lock.withLock { (collector.initial, collector.segments) }
        var playlist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(segment)\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        var files = ["init.mp4": initial]
        for (index, data) in segments.enumerated() {
            files["s\(index).m4s"] = data
            playlist += "#EXTINF:\(segment).0,\ns\(index).m4s\n"
        }
        files["whole.mp4"] = segments.reduce(initial, +)
        files["index.m3u8"] = Data((playlist + "#EXT-X-ENDLIST\n").utf8)
        let shortPlaylist = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(segment)\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:\(segment).0,\ns0.m4s\n#EXT-X-ENDLIST\n"
        files["short.m3u8"] = Data(shortPlaylist.utf8)
        return files
    }
}
