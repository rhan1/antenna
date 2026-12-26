import AVFoundation
import AntennaCore
import AppKit
import Network
import XCTest
import os
@testable import Antenna

/// Local HLS server on 127.0.0.1 with controllable per-stream stalls, HTTP errors, and full line cuts.
final class ControllableHLS: @unchecked Sendable {
    private let listener: NWListener
    private let media: [String: Data]
    private let vodPlaylist: Data
    private let livePlaylist: Data
    private let queue = DispatchQueue(label: "antenna.test-controllable-hls")
    private let lock = NSLock()
    private var log: [String] = []
    private var held: [NWConnection] = []
    private var _offline = false
    private var heldMedia = Set<String>()

    func holdMedia(_ names: Set<String>) {
        lock.withLock { heldMedia = names }
    }

    func requestedMedia(_ name: String) -> Bool {
        lock.withLock { log.contains { $0.hasPrefix("/\(name)/") && !$0.hasSuffix(".m3u8") } }
    }
    private var _holdAfterFirst = Set<String>()
    private var _httpErrors: [String: Int] = [:]

    var offline: Bool {
        get { lock.withLock { _offline } }
        set {
            let toCancel: [NWConnection] = lock.withLock {
                _offline = newValue
                if newValue { let h = held; held = []; return h }
                return []
            }
            toCancel.forEach { $0.cancel() }
        }
    }

    func setHoldAfterFirst(_ name: String, _ hold: Bool) {
        let toCancel: [NWConnection] = lock.withLock {
            if hold { _holdAfterFirst.insert(name); return [] }
            _holdAfterFirst.remove(name)
            let h = held; held = []; return h
        }
        toCancel.forEach { $0.cancel() }
    }

    func setHTTPError(_ name: String, code: Int?) {
        let toCancel: [NWConnection] = lock.withLock {
            _httpErrors[name] = code
            let h = held; held = []; return h
        }
        toCancel.forEach { $0.cancel() }
    }

    static func start(copying source: LoopbackHLS) async throws -> ControllableHLS {
        let base = source.url("seed").deletingLastPathComponent()
        var media: [String: Data] = [:]
        for file in ["init.mp4", "s0.m4s", "s1.m4s", "s2.m4s", "s3.m4s", "s4.m4s", "s5.m4s"] {
            let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent(file))
            media[file] = data
        }
        var vod = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        for i in 0..<30 { vod += "#EXTINF:2.0,\ns\(i % 6).m4s\n" }
        vod += "#EXT-X-ENDLIST\n"
        var live = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        for i in 0..<3 { live += "#EXTINF:2.0,\ns\(i).m4s\n" }
        let server = try ControllableHLS(media: media, vodPlaylist: Data(vod.utf8), livePlaylist: Data(live.utf8))
        for _ in 0..<250 where (server.listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        guard (server.listener.port?.rawValue ?? 0) != 0 else { throw URLError(.cannotConnectToHost) }
        return server
    }

    private init(media: [String: Data], vodPlaylist: Data, livePlaylist: Data) throws {
        self.media = media
        self.vodPlaylist = vodPlaylist
        self.livePlaylist = livePlaylist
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
    func playlistRequests(_ name: String) -> Int { lock.withLock { log.filter { $0 == "/\(name)/index.m3u8" }.count } }

    func stop() {
        listener.cancel()
        let toCancel: [NWConnection] = lock.withLock { let h = held; held = []; return h }
        toCancel.forEach { $0.cancel() }
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        if offline { connection.cancel(); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { connection.cancel(); return }
            if self.offline { connection.cancel(); return }
            let all = buffer + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(connection, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil { connection.cancel() } else { self.receive(connection, all) }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let path = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let parts = path.split(separator: "/").map(String.init)
        let streamName = parts.first ?? ""
        let fileName = parts.last ?? ""
        let state: (offline: Bool, hold: Bool, errorCode: Int?) = lock.withLock {
            log.append(path)
            return (_offline, _holdAfterFirst.contains(streamName), _httpErrors[streamName])
        }
        if state.offline { connection.cancel(); return }
        if fileName != "index.m3u8", lock.withLock({ heldMedia.contains(streamName) }) {
            lock.withLock { held.append(connection) }
            return
        }
        if let code = state.errorCode {
            let head = "HTTP/1.1 \(code) Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        var status = "404 Not Found", body = Data(), extra = ""
        let file: Data?
        if fileName == "index.m3u8" {
            file = state.hold ? livePlaylist : vodPlaylist
        } else {
            file = media[fileName]
        }
        if let file {
            (status, body) = ("200 OK", file)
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
        let type = fileName.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp4"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nAccept-Ranges: bytes\r\n\(extra)Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}

@MainActor
final class BatmanWallAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var ctrlServer: ControllableHLS?
    private var controller: BatmanController?
    private var normalWindow: PlayerWindow?
    private var switcher: QuickSwitchController?

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
        Offscreen.isOn = true
        Offscreen.size = CGSize(width: 1800, height: 1169)
    }

    override func tearDown() async throws {
        switcher?.close()
        switcher = nil
        controller?.exit("test teardown")
        controller = nil
        normalWindow?.orderOut(nil)
        normalWindow = nil
        ctrlServer?.stop()
        ctrlServer = nil
        sandbox?.close()
        server?.stop()
        sandbox = nil
        server = nil
    }

    private func defaultCatalog(extra: [Channel] = [], urlFor: ((String) -> [URL])? = nil) -> [Channel] {
        var channels = BatmanLineup.defaultEntries.map { entry in
            let urls = urlFor?(entry.id) ?? [server.url(entry.id)]
            return Channel(id: entry.id, name: entry.id, streams: urls.map { StreamSource(url: $0) })
        }
        channels.append(contentsOf: extra)
        return channels
    }

    private func makeController(channels: [Channel], useFakeClock: Bool = false,
                                monitor: NetworkPathMonitoring? = nil) -> (AppModel, BatmanController, QuickSwitchController) {
        let model = sandbox.makeModel(channels: channels)
        let window = PlayerWindow(frame: Offscreen.virtualScreen)
        let root = PlayerRootView(model: model)
        window.contentView = root
        normalWindow = window
        let qs = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {})
        switcher = qs
        var options = LaunchOptions()
        options.offscreen = true
        options.muted = true
        options.selfTestSeconds = 1_000_000
        let ctrl = BatmanController(model: model, window: window, root: root, options: options,
            prepareEntry: {}, quickSwitch: { qs }, networkMonitor: monitor)
        if useFakeClock {
            ctrl.uptime = { [clock = sandbox.clock] in clock.now }
            ctrl.runLater = { [clock = sandbox.clock] in clock.schedule(after: $0, $1) }
        }
        controller = ctrl
        return (model, ctrl, qs)
    }

    func testReplacingTileKeepsNeighborsAndExcludesFailedChannels() async throws {
        let custom = testChannel("CustomNews.xx@SD", server.url("CustomNews.xx@SD"))
        let (_, ctrl, qs) = makeController(channels: defaultCatalog(extra: [custom]))
        ctrl.enter()
        let initialReady = await waitUntil(15) {
            ctrl.tiles.count == 20 && ctrl.tiles.allSatisfy { $0.channel != nil }
        }
        XCTAssertTrue(initialReady, "initial 20 tiles did not load: \(ctrl.tiles.map { $0.channel?.id ?? "" })")
        let shown = NSApp.windows.filter(\.isVisible).map(\.frame)
        XCTAssertFalse(shown.contains { OffscreenGeometry.intersectsAny($0, screens: NSScreen.screens.map(\.frame)) })

        let initialIDs = ctrl.tiles.map { $0.channel?.id ?? "" }
        XCTAssertEqual(initialIDs[4], "France24.fr@English")
        XCTAssertEqual(initialIDs[5], "tagesschau24.de@SD")
        XCTAssertEqual(initialIDs[19], "ABCNews.au@Sydney")
        let tile5Ready = await waitUntil(15) { ctrl.tiles[5].player.currentItem != nil }
        XCTAssertTrue(tile5Ready)
        let germanyItemBefore = try XCTUnwrap(ctrl.tiles[5].player.currentItem)

        // Replace France (tile 4) with an off-wall channel through the real QuickSwitch pick handler.
        ctrl.showQuickSwitch(for: 4)
        qs.onPick?(custom)
        qs.close()
        let replaced = await waitUntil(15) { ctrl.tiles[4].channel?.id == custom.id }
        XCTAssertTrue(replaced, "tile 4 did not switch to custom: \(ctrl.tiles[4].channel?.id ?? "")")
        var expected = initialIDs
        expected[4] = custom.id
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, expected,
                       "replacing tile 4 must not shift neighbors or drop Australia")
        XCTAssertTrue(ctrl.tiles[5].player.currentItem === germanyItemBefore,
                      "neighbor tile 5 must not reload when tile 4 is replaced")

        // Now test automatic session replacement followed by a second resolve pass.
        ctrl.exit("reset for auto-replacement check")
        let (model2, ctrl2, qs2) = makeController(channels: defaultCatalog(extra: [custom]))
        model2.prefs.batmanOverrides = [:]
        ctrl2.enter()
        let ready2 = await waitUntil(15) {
            ctrl2.tiles.count == 20 && ctrl2.tiles.allSatisfy { $0.channel != nil }
        }
        XCTAssertTrue(ready2)
        // Simulate France 24 exhausting on tile 4 -> try the French listing.
        ctrl2.tiles[4].onExhausted?(4)
        let autoReplaced = await waitUntil(15) { ctrl2.tiles[4].channel?.id != "France24.fr@English" }
        XCTAssertTrue(autoReplaced)
        XCTAssertEqual(ctrl2.tiles[4].channel?.id, "France24.fr@French")

        // Trigger a second resolveLineup pass by swapping tile 0.
        ctrl2.showQuickSwitch(for: 0)
        qs2.onPick?(custom)
        qs2.close()
        let swapped0 = await waitUntil(15) { ctrl2.tiles[0].channel?.id == custom.id }
        XCTAssertTrue(swapped0)
        let afterIDs = ctrl2.tiles.map { $0.channel?.id ?? "" }
        XCTAssertEqual(afterIDs[4], "France24.fr@French", "session replacement must stay at tile 4")
        XCTAssertEqual(afterIDs[5], "tagesschau24.de@SD", "tile 5 must stay Germany")
        XCTAssertEqual(afterIDs[19], "ABCNews.au@Sydney", "Australia must stay at tile 19")
        XCTAssertFalse(afterIDs.contains("France24.fr@English"),
                       "failed listing France24.fr@English must not return on a later resolve pass")
    }

    func testOpeningAndReplacementUseFirstWorkingAddress() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400)
        hls.setHTTPError("bad", code: 503)
        hls.setHTTPError("blocked", code: 403)
        let channels = defaultCatalog { id in
            switch id {
            case "MilenioTelevision.mx@SD": return [hls.url("bad"), hls.url("blocked"), hls.url("good"), hls.url("unused")]
            case "SkyNews.ie@SD": return [hls.url("primary"), hls.url("backup")]
            default: return [hls.url(id)]
            }
        }
        let (_, ctrl, _) = makeController(channels: channels)
        ctrl.enter()
        let ready = await waitUntil(10) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.channel != nil } }
        XCTAssertTrue(ready)
        XCTAssertEqual(ctrl.tiles[1].channel?.id, "MilenioTelevision.mx@SD")
        XCTAssertGreaterThan(hls.playlistRequests("good"), 0)
        XCTAssertEqual(hls.playlistRequests("unused"), 0)
        XCTAssertEqual(hls.playlistRequests("backup"), 0)
        hls.setHTTPError("primary", code: 404)
        ctrl.tiles[3].onExhausted?(3)
        let changed = await waitUntil(10) { ctrl.tiles[3].channel?.id != "BBCNews.uk@NorthAmerica" }
        XCTAssertTrue(changed)
        XCTAssertEqual(ctrl.tiles[3].channel?.id, "SkyNews.ie@SD")
        let playing = await waitUntil(10) { [1, 3].allSatisfy { ctrl.tiles[$0].player.timeControlStatus == .playing } }
        XCTAssertTrue(playing)
        XCTAssertGreaterThan(hls.playlistRequests("backup"), 0)
        XCTAssertEqual(hls.playlistRequests("bad"), 1)
        XCTAssertEqual(hls.playlistRequests("blocked"), 1)
        XCTAssertEqual(hls.playlistRequests("primary"), 2)
    }

    func testStartupBudgetAndRememberedPlayingAddress() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400)
        hls.holdMedia(["hang1", "hang2", "hang3", "slow"])
        let channels = defaultCatalog { id in
            switch id {
            case "MilenioTelevision.mx@SD": return ["hang1", "hang2", "hang3"].map { hls.url($0) }
            case "RecordNews.br@SD": return [hls.url("slow"), hls.url("plays")]
            default: return [hls.url(id)]
            }
        }
        let (_, ctrl, _) = makeController(channels: channels, useFakeClock: true)
        ctrl.enter()
        let waiting = await waitUntil(10) { hls.requestedMedia("hang1") && hls.requestedMedia("slow") }
        XCTAssertTrue(waiting)
        sandbox.clock.advance(by: 20)
        let second = await waitUntil(10) { hls.requestedMedia("hang2") && ctrl.tiles[2].isPlaying }
        XCTAssertTrue(second)
        sandbox.clock.advance(by: 19)
        XCTAssertEqual(ctrl.tiles[1].channel?.id, "MilenioTelevision.mx@SD")
        sandbox.clock.advance(by: 1)
        let resolved = await waitUntil(10) {
            ctrl.tiles[1].channel?.id != "MilenioTelevision.mx@SD" || hls.requestedMedia("hang3")
        }
        XCTAssertTrue(resolved)
        XCTAssertEqual(ctrl.tiles[1].channel?.id, "Canal44.mx@SD")
        XCTAssertFalse(hls.requestedMedia("hang3"))
        XCTAssertEqual(ctrl.tiles[2].channel?.id, "RecordNews.br@SD")

        _ = await ctrl.finishProof()
        hls.holdMedia([])
        let slow = hls.playlistRequests("slow"), plays = hls.playlistRequests("plays")
        XCTAssertGreaterThan(slow, 0)
        XCTAssertGreaterThan(plays, 0)
        ctrl.enter()
        let reopened = await waitUntil(10) { ctrl.tiles.count == 4 && ctrl.tiles[2].isPlaying }
        XCTAssertTrue(reopened)
        XCTAssertEqual(hls.playlistRequests("slow"), slow)
        XCTAssertGreaterThan(hls.playlistRequests("plays"), plays)
    }

    func testStallRetriesSameChannelAndTriesOtherAddressesBeforeReplacing() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        hls.setHoldAfterFirst("us-0", true)
        hls.setHoldAfterFirst("mx-0", true)
        Offscreen.size = CGSize(width: 600, height: 400) // 2x2 wall: US, MX, BR, UK

        let channels = defaultCatalog { id in
            switch id {
            case "CNNInternational.us@NorthAmerica": return [hls.url("us-0"), hls.url("us-1")]
            case "MilenioTelevision.mx@SD": return [hls.url("mx-0")]
            default: return [hls.url(id)]
            }
        }
        let (_, ctrl, _) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        ctrl.enter()
        let started = await waitUntil(15) {
            ctrl.tiles.count == 4
                && ctrl.tiles[0].channel?.id == "CNNInternational.us@NorthAmerica"
                && ctrl.tiles[1].channel?.id == "MilenioTelevision.mx@SD"
                && ctrl.tiles[0].player.timeControlStatus == .playing
                && ctrl.tiles[1].player.timeControlStatus == .playing
        }
        XCTAssertTrue(started, "tiles did not start playing")

        // Both tiles finish segment 0 and stall on held segment 1.
        let stalled = await waitUntil(15) {
            ctrl.tiles[0].player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                && ctrl.tiles[1].player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        }
        XCTAssertTrue(stalled, "tiles did not enter real AVPlayer stall")

        // us-0 stays dead (503) while us-1 is healthy; mx-0 recovers from its brief hiccup.
        let us0Before = hls.playlistRequests("us-0")
        let mx0Before = hls.playlistRequests("mx-0")
        hls.setHTTPError("us-0", code: 503)
        hls.setHoldAfterFirst("mx-0", false)

        // Force the 30-second stall timeout with the fake clock.
        sandbox.clock.advance(by: BatmanTileView.stallTimeout)

        let recovered = await waitUntil(10) {
            hls.playlistRequests("us-1") > 0
                && ctrl.tiles[0].player.timeControlStatus == .playing
                && hls.playlistRequests("mx-0") > mx0Before
                && ctrl.tiles[1].player.timeControlStatus == .playing
        }
        XCTAssertTrue(recovered, "tile0=\(ctrl.tiles[0].channel?.id ?? "") us0=\(hls.playlistRequests("us-0")) us1=\(hls.playlistRequests("us-1")) tile1=\(ctrl.tiles[1].channel?.id ?? "") mx0=\(hls.playlistRequests("mx-0"))")
        XCTAssertEqual(ctrl.tiles[0].channel?.id, "CNNInternational.us@NorthAmerica",
                       "multi-address channel must try its other address instead of replacing")
        XCTAssertGreaterThan(hls.playlistRequests("us-0"), us0Before, "stalled stream must be retried before moving on")
        XCTAssertGreaterThan(hls.playlistRequests("us-1"), 0, "channel's second address must be tried")
        XCTAssertEqual(ctrl.tiles[1].channel?.id, "MilenioTelevision.mx@SD",
                       "temporary stall must retry the same channel instead of replacing")
    }

    func testNetworkDropKeepsLineupAndReloadsOwnChannels() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        // Use live playlists on US and France so cutting the server causes immediate AVPlayer failure/stall.
        let channels = defaultCatalog { id in [hls.url(id)] }
        let (_, ctrl, _) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        ctrl.enter()
        let ready = await waitUntil(15) {
            ctrl.tiles.count == 20
                && ctrl.tiles.allSatisfy { $0.channel != nil }
                && ctrl.tiles[0].player.timeControlStatus == .playing
                && ctrl.tiles[4].player.timeControlStatus == .playing
        }
        XCTAssertTrue(ready, "20-tile wall did not start playing")
        await sandbox.network.push(FakeNetworkPath.wifi)
        let initialIDs = ctrl.tiles.map { $0.channel?.id ?? "" }

        // Simulate a 60-second network drop: path goes down and server drops connections.
        await sandbox.network.push(FakeNetworkPath.down)
        hls.offline = true
        // Force a mid-outage stream failure on tile 4 (as AVPlayer emits when sockets die).
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                                        object: ctrl.tiles[4].player.currentItem)
        for _ in 0..<6 {
            try await Task.sleep(nanoseconds: 100_000_000)
            sandbox.clock.advance(by: 10)
        }
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, initialIDs,
                       "nothing may be replaced while the network is down")

        // Network returns: server comes back and path becomes satisfied.
        hls.offline = false
        let before0 = hls.playlistRequests("CNNInternational.us@NorthAmerica")
        let before4 = hls.playlistRequests("France24.fr@English")
        await sandbox.network.push(FakeNetworkPath.wifi)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)

        let reloaded = await waitUntil(15) {
            hls.playlistRequests("CNNInternational.us@NorthAmerica") > before0
                && hls.playlistRequests("France24.fr@English") > before4
                && ctrl.tiles[0].player.timeControlStatus == .playing
                && ctrl.tiles[4].player.timeControlStatus == .playing
        }
        XCTAssertTrue(reloaded, "tiles did not reload own channels after network returned: tile0=\(ctrl.tiles[0].channel?.id ?? "") req0=\(hls.playlistRequests("CNNInternational.us@NorthAmerica"))/\(before0) tile4=\(ctrl.tiles[4].channel?.id ?? "") req4=\(hls.playlistRequests("France24.fr@English"))/\(before4)")
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, initialIDs,
                       "wall must keep its original channels after network returns")
    }

    func testWakeReloadsOwnChannelsWithoutReplacing() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400)
        let (_, ctrl, _) = makeController(channels: defaultCatalog { [hls.url($0)] }, useFakeClock: true, monitor: sandbox.network)
        ctrl.enter()
        let ready = await waitUntil(15) {
            ctrl.tiles.count == 4 && ctrl.tiles[0].player.timeControlStatus == .playing
        }
        XCTAssertTrue(ready)
        let initialIDs = ctrl.tiles.map { $0.channel?.id ?? "" }

        ctrl.handleSleep()
        hls.offline = true
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                                        object: ctrl.tiles[0].player.currentItem)
        sandbox.clock.advance(by: 60)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, initialIDs, "nothing may be replaced during sleep")

        hls.offline = false
        let before0 = hls.playlistRequests("CNNInternational.us@NorthAmerica")
        ctrl.handleWake()
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        let reloaded = await waitUntil(15) {
            hls.playlistRequests("CNNInternational.us@NorthAmerica") > before0
                && ctrl.tiles[0].player.timeControlStatus == .playing
        }
        XCTAssertTrue(reloaded, "wake did not reload tile 0")
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, initialIDs)
    }

    func testWallOpenedWithoutInternetRecoversOnRetryAndNetworkReturn() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles: US, MX, BR, UK
        let channels = defaultCatalog { [hls.url($0)] }
        let expected = ["CNNInternational.us@NorthAmerica", "MilenioTelevision.mx@SD", "RecordNews.br@SD", "BBCNews.uk@NorthAmerica"]

        // Part A: wall opens while server drops connections (no answer); periodic retry brings tiles up.
        hls.offline = true
        let (_, ctrl, _) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        ctrl.enter()
        let initiallyEmpty = await waitUntil(10) {
            ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.unavailable && $0.channel == nil }
        }
        XCTAssertTrue(initiallyEmpty, "tiles should start unavailable when opened offline")

        hls.offline = false
        sandbox.clock.advance(by: 5)
        let recoveredByTimer = await waitUntil(10) {
            ctrl.tiles.allSatisfy { !$0.unavailable && $0.channel != nil }
                && ctrl.tiles[0].player.timeControlStatus == .playing
        }
        XCTAssertTrue(recoveredByTimer, "empty tiles did not re-check and recover when internet came back: \(ctrl.tiles.map { ($0.channel?.id ?? "nil", $0.unavailable) })")
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, expected)
        ctrl.exit("end part A")

        // Part B: network starts down at wall open, then returns -> tiles resolve and play.
        hls.offline = true
        let (_, ctrl2, _) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        await sandbox.network.push(FakeNetworkPath.down)
        ctrl2.enter()
        let emptyWhileDown = await waitUntil(10) {
            ctrl2.tiles.count == 4 && ctrl2.tiles.allSatisfy { $0.unavailable && $0.channel == nil }
        }
        XCTAssertTrue(emptyWhileDown)

        hls.offline = false
        await sandbox.network.push(FakeNetworkPath.wifi)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        let recoveredByNetwork = await waitUntil(10) {
            ctrl2.tiles.allSatisfy { !$0.unavailable && $0.channel != nil }
                && ctrl2.tiles[0].player.timeControlStatus == .playing
        }
        XCTAssertTrue(recoveredByNetwork, "wall opened while network down did not recover when network returned")
        XCTAssertEqual(ctrl2.tiles.map { $0.channel?.id ?? "" }, expected)
        ctrl2.exit("end part B")

        // Part C: Reset Lineup clears cached dead probe results so recovered channels come back.
        hls.setHTTPError("CNNInternational.us@NorthAmerica", code: 503)
        let (_, ctrl3, _) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        ctrl3.enter()
        let fallbackLoaded = await waitUntil(10) {
            ctrl3.tiles.count == 4 && ctrl3.tiles[0].channel?.id == "CNNInternational.us@Europe"
        }
        XCTAssertTrue(fallbackLoaded, "expected fallback US channel while primary returned 503, got \(ctrl3.tiles.first?.channel?.id ?? "nil")")

        hls.setHTTPError("CNNInternational.us@NorthAmerica", code: nil)
        let menu = try XCTUnwrap(ctrl3.tiles[0].contextMenu?())
        let resetItem = try XCTUnwrap(menu.item(withTitle: "Reset Lineup"))
        let action = try XCTUnwrap(resetItem.action)
        _ = (resetItem.target as AnyObject?)?.perform(action, with: resetItem)
        let resetRecovered = await waitUntil(10) {
            ctrl3.tiles[0].channel?.id == "CNNInternational.us@NorthAmerica"
        }
        XCTAssertTrue(resetRecovered, "Reset Lineup did not clear cached dead probe status: got \(ctrl3.tiles[0].channel?.id ?? "nil")")
    }

    func testReplaceChannelLoadsPickDirectlyAndTriesAllAddresses() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles: US, MX, BR, UK

        hls.setHTTPError("pick-dead-0", code: 404)
        hls.setHTTPError("all-dead-0", code: 404)
        hls.setHTTPError("all-dead-1", code: 404)
        let multiAddrPick = testChannel("MultiAddrPick.xx@SD", hls.url("pick-dead-0"), hls.url("pick-live-1"))
        let allDeadPick = testChannel("AllDeadPick.xx@SD", hls.url("all-dead-0"), hls.url("all-dead-1"))
        let channels = defaultCatalog(extra: [multiAddrPick, allDeadPick]) { [hls.url($0)] }

        let (_, ctrl, qs) = makeController(channels: channels, useFakeClock: true, monitor: sandbox.network)
        ctrl.enter()
        let ready = await waitUntil(10) {
            ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.channel != nil }
        }
        XCTAssertTrue(ready)

        // Part A: pick whose first address returns 404 must still load directly and play its second address.
        ctrl.showQuickSwitch(for: 1)
        qs.onPick?(multiAddrPick)
        qs.close()
        let playedBackup = await waitUntil(10) {
            ctrl.tiles[1].channel?.id == multiAddrPick.id
                && hls.playlistRequests("pick-live-1") > 0
                && ctrl.tiles[1].player.timeControlStatus == .playing
        }
        XCTAssertTrue(playedBackup, "pick with dead first address did not play second address: tile1=\(ctrl.tiles[1].channel?.id ?? "nil") dead0=\(hls.playlistRequests("pick-dead-0")) live1=\(hls.playlistRequests("pick-live-1"))")
        XCTAssertEqual(ctrl.tiles[0].channel?.id, "CNNInternational.us@NorthAmerica")
        XCTAssertEqual(ctrl.tiles[2].channel?.id, "RecordNews.br@SD")
        XCTAssertEqual(ctrl.tiles[3].channel?.id, "BBCNews.uk@NorthAmerica")

        // Part B: pick whose addresses all fail must try every address and stay unavailable on that tile (never silently skipped or auto-replaced).
        ctrl.showQuickSwitch(for: 2)
        qs.onPick?(allDeadPick)
        qs.close()
        let markedUnavailable = await waitUntil(10) {
            sandbox.clock.advance(by: BatmanTileView.retryDelay)
            return ctrl.tiles[2].channel?.id == allDeadPick.id && ctrl.tiles[2].unavailable
        }
        XCTAssertTrue(markedUnavailable, "dead user pick did not stay unavailable on tile 2: tile2=\(ctrl.tiles[2].channel?.id ?? "nil") unavailable=\(ctrl.tiles[2].unavailable)")
        XCTAssertEqual(ctrl.tiles[2].unavailableMessage, "\(allDeadPick.name) is not playing")
        XCTAssertGreaterThan(hls.playlistRequests("all-dead-0"), 0, "first address must be tried")
        XCTAssertGreaterThan(hls.playlistRequests("all-dead-1"), 0, "second address must be tried")

        // Part C: picking that same channel again after its second address comes up retries it instead of sticking on a cached dead probe.
        hls.setHTTPError("all-dead-1", code: nil)
        ctrl.showQuickSwitch(for: 2)
        qs.onPick?(allDeadPick)
        qs.close()
        let retriedAndPlayed = await waitUntil(10) {
            ctrl.tiles[2].channel?.id == allDeadPick.id
                && !ctrl.tiles[2].unavailable
                && ctrl.tiles[2].player.timeControlStatus == .playing
        }
        XCTAssertTrue(retriedAndPlayed, "picking the channel again did not reload and play: tile2=\(ctrl.tiles[2].channel?.id ?? "nil") unavailable=\(ctrl.tiles[2].unavailable)")
    }

    // MARK: A new lineup while the wall is running

    private func pick(_ channel: Channel, for index: Int, _ ctrl: BatmanController, _ qs: QuickSwitchController) {
        ctrl.showQuickSwitch(for: index)
        qs.onPick?(channel)
        qs.close()
    }

    func testNewLineupGoesOnReplacingATileThatGaveUp() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles: US, MX, BR, UK
        let spare = "SkyNews.ie@SD"
        let custom = testChannel("CustomNews.xx@SD", hls.url("custom"))
        hls.holdMedia(["BBCNews.uk@NorthAmerica"])
        let channels = defaultCatalog(extra: [custom]) { [$0 == spare ? self.server.url($0) : hls.url($0)] }
        let (_, ctrl, qs) = makeController(channels: channels, useFakeClock: true)
        ctrl.enter()
        let ready = await waitUntil(15) {
            ctrl.tiles.count == 4 && [0, 1, 2].allSatisfy { ctrl.tiles[$0].isPlaying } && hls.requestedMedia("BBCNews.uk@NorthAmerica")
        }
        XCTAssertTrue(ready)

        // Tile 3 gives up; the check of its spare gets no answer while he picks a channel for tile 0.
        server.setHang(spare, true)
        let asked = server.playlistRequests(spare)
        sandbox.clock.advance(by: BatmanTileView.channelStartTimeout)
        let looking = await waitUntil(3) { self.server.playlistRequests(spare) > asked }
        XCTAssertTrue(looking)
        XCTAssertEqual(ctrl.tiles[3].channel?.id, "BBCNews.uk@NorthAmerica")
        XCTAssertFalse(ctrl.tiles[3].unavailable)
        server.setHang(spare, false)
        pick(custom, for: 0, ctrl, qs)

        let replaced = await waitUntil(10) { ctrl.tiles[3].channel?.id == spare && ctrl.tiles[3].isPlaying }
        XCTAssertTrue(replaced, "tile 3 stayed black: \(ctrl.tiles[3].channel?.id ?? "nil") unavailable=\(ctrl.tiles[3].unavailable)")
    }

    func testPickingAChannelTheAppPutOnAnotherTileKeepsThePick() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles: US, MX, BR, UK
        let (model, ctrl, qs) = makeController(channels: defaultCatalog { [hls.url($0)] }, useFakeClock: true)
        ctrl.enter()
        let ready = await waitUntil(10) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.channel != nil } }
        XCTAssertTrue(ready)
        hls.setHTTPError("Canal44.mx@SD", code: 404)
        ctrl.tiles[1].onExhausted?(1)
        let replaced = await waitUntil(10) { ctrl.tiles[1].channel?.id == "France24.fr@English" }
        XCTAssertTrue(replaced, "tile 1 shows \(ctrl.tiles[1].channel?.id ?? "nil")")

        pick(try XCTUnwrap(model.channel(id: "France24.fr@English")), for: 3, ctrl, qs)
        let settled = await waitUntil(10) { ctrl.tiles[1].channel?.id != "France24.fr@English" || ctrl.tiles[3].channel?.id != "France24.fr@English" }
        XCTAssertTrue(settled)
        XCTAssertEqual(ctrl.tiles[3].channel?.id, "France24.fr@English", "his pick must stay on its tile")
        XCTAssertNotNil(ctrl.tiles[1].channel)
        XCTAssertNotEqual(ctrl.tiles[1].channel?.id, "France24.fr@English")
        XCTAssertEqual(ctrl.tiles[0].channel?.id, "CNNInternational.us@NorthAmerica")
        XCTAssertEqual(ctrl.tiles[2].channel?.id, "RecordNews.br@SD")
    }

    func testOneChannelWithSilentAddressesDoesNotHoldUpTheWall() async throws {
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles: US, MX, BR, UK
        let silent = (0..<5).map { "silent\($0)" }
        (silent + ["slowhost"]).forEach { server.setHang($0, true) }
        let channels = defaultCatalog { id in
            switch id {
            case "CBSNews247.us@SD": return silent.map { self.server.url($0) }
            case "MilenioTelevision.mx@SD":
                // The same server under another host name.
                var other = URLComponents(url: self.server.url("otherhost"), resolvingAgainstBaseURL: false)!
                other.host = "localhost"
                return [self.server.url("slowhost"), other.url!]
            default: return [self.server.url(id)]
            }
        }
        let (_, ctrl, _) = makeController(channels: channels, useFakeClock: true)
        ctrl.enter()
        let asked = await waitUntil(3) { self.server.playlistRequests("silent0") == 1 && self.server.playlistRequests("otherhost") > 0 }
        XCTAssertTrue(asked, "addresses on another host are asked side by side")
        XCTAssertEqual(server.playlistRequests("silent1"), 0, "one request at a time to the same host")
        let others = BatmanLineup.defaultEntries.map(\.id).filter { !["CBSNews247.us@SD", "MilenioTelevision.mx@SD"].contains($0) }
        let onlyOneLeft = await waitUntil(5) {
            others.allSatisfy { self.server.playlistRequests($0) > 0 } && self.sandbox.clock.pending == 1
        }
        XCTAssertTrue(onlyOneLeft, "every other channel is answered, only the limit of the silent one still runs")
        sandbox.clock.advance(by: 5)
        let opened = await waitUntil(8) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.channel != nil } }
        XCTAssertTrue(opened, "the wall is still black after the 5 s limit of one channel")
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" },
                       ["CNNInternational.us@NorthAmerica", "MilenioTelevision.mx@SD", "RecordNews.br@SD", "BBCNews.uk@NorthAmerica"])
    }

    func testSwapKeepsTheOtherTilesWhenASkippedCountryAnswersLater() async throws {
        Offscreen.size = CGSize(width: 600, height: 400) // 4 tiles
        let mexico = ["MilenioTelevision.mx@SD", "Canal44.mx@SD"]
        mexico.forEach { server.setDrop($0, true) }
        let custom = testChannel("CustomNews.xx@SD", server.url("custom"))
        let (model, ctrl, qs) = makeController(channels: defaultCatalog(extra: [custom]), useFakeClock: true)
        ctrl.enter()
        let ready = await waitUntil(10) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.player.currentItem != nil } }
        XCTAssertTrue(ready)
        let shown = ["RecordNews.br@SD", "BBCNews.uk@NorthAmerica", "France24.fr@English"]
        XCTAssertEqual(ctrl.tiles.dropFirst().map { $0.channel?.id ?? "" }, shown)
        let items = ctrl.tiles.map { $0.player.currentItem }

        mexico.forEach { server.setDrop($0, false) }
        let before = server.playlistRequests("MilenioTelevision.mx@SD")
        pick(custom, for: 0, ctrl, qs)
        let askedAgain = await waitUntil(10) { self.server.playlistRequests("MilenioTelevision.mx@SD") > before }
        XCTAssertTrue(askedAgain)
        _ = await waitUntil(2) { ctrl.tiles[1].channel?.id != shown[0] }
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, [custom.id] + shown, "swapping tile 0 must not move the others")
        for index in 1..<4 { XCTAssertTrue(ctrl.tiles[index].player.currentItem === items[index], "tile \(index) loaded again") }

        // His pick still wins over a tile that shows the same channel; only that tile gets another one.
        pick(try XCTUnwrap(model.channel(id: "RecordNews.br@SD")), for: 3, ctrl, qs)
        let filled = await waitUntil(10) { ctrl.tiles[1].channel?.id == "MilenioTelevision.mx@SD" }
        XCTAssertTrue(filled)
        XCTAssertEqual(ctrl.tiles.map { $0.channel?.id ?? "" }, [custom.id, "MilenioTelevision.mx@SD", shown[1], "RecordNews.br@SD"])

        // Reset Lineup still brings the built-in order back, also when he picks a channel before it is done.
        let reset = try XCTUnwrap(ctrl.tiles[0].contextMenu?().item(withTitle: "Reset Lineup"))
        _ = (reset.target as AnyObject?)?.perform(try XCTUnwrap(reset.action), with: reset)
        pick(custom, for: 0, ctrl, qs)
        let standard = await waitUntil(10) {
            ctrl.tiles.map { $0.channel?.id ?? "" } == [custom.id, "MilenioTelevision.mx@SD", "RecordNews.br@SD", "BBCNews.uk@NorthAmerica"]
        }
        XCTAssertTrue(standard)
    }

    // MARK: Leaving the wall and menu shortcuts on it

    func testLeavingTheWallAlwaysStartsTheCurrentChannelAgain() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        server.setHang("slow", true)
        let slow = testChannel("slow", server.url("slow")), dead = testChannel("dead")
        let (model, ctrl, _) = makeController(channels: [slow, dead])
        let player = model.playerController

        model.play(slow)
        guard case .loading = player.phase else { return XCTFail("\(player.phase)") }
        ctrl.enter()
        XCTAssertEqual(player.phase, .idle)
        ctrl.exit()
        guard case .loading = player.phase else { return XCTFail("a channel that was loading stays \(player.phase) after the wall") }

        model.play(dead)
        XCTAssertEqual(player.phase, .unavailable)
        _ = await ctrl.finishProof()
        ctrl.enter()
        XCTAssertEqual(player.phase, .idle)
        ctrl.exit()
        XCTAssertEqual(player.phase, .unavailable, "a dead channel shows its Reload button again")
        XCTAssertTrue(player.showsReloadButton)
    }

    func testWallOpensAgainRightAfterLeaving() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let news = testChannel("news", server.url("news"))
        let (model, ctrl, _) = makeController(channels: [news])
        model.play(news)
        let playing = await waitUntil { model.playerController.isPlaying && model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(playing)
        ctrl.enter()
        XCTAssertTrue(ctrl.isActive)
        server.setHang("news", true) // the normal channel does not come back by itself
        ctrl.exit()
        XCTAssertFalse(ctrl.isActive)
        ctrl.enter()
        XCTAssertTrue(ctrl.isActive, "Cmd-B right after leaving is ignored")
        ctrl.exit()
        server.setHang("news", false)
    }

    private func launchWithWall(_ channels: [Channel], pins: [String] = []) throws -> (AppDelegate, AppModel, BatmanController) {
        Offscreen.size = CGSize(width: 600, height: 400)
        let app = try sandbox.launchApp(channels: channels, start: "start", pins: pins)
        app.toggleBatmanMode(nil)
        let wall = try XCTUnwrap(app.batmanController)
        controller = wall
        XCTAssertTrue(wall.isActive)
        return (app, try XCTUnwrap(app.model), wall)
    }

    func testGuideAndSettingsLeaveTheWallFirst() async throws {
        let (app, model, wall) = try launchWithWall([testChannel("start", server.url("start"))])
        defer { NSApp.windows.filter { $0.title == "Settings" }.forEach { $0.orderOut(nil) }; app.popOutPlayer() }

        for key in ["g", "l", "f"] {
            if !wall.isActive { app.toggleBatmanMode(nil) }
            XCTAssertTrue(wall.isActive)
            XCTAssertNotEqual(app.guideController?.isOpen, true)
            XCTAssertTrue(try pressCommand(key))
            XCTAssertFalse(wall.isActive, "Cmd-\(key.uppercased()) opens the guide behind the wall")
            XCTAssertEqual(app.guideController?.isOpen, true)
            XCTAssertNotNil(app.guideController?.dockedView)
            XCTAssertTrue(model.playerController.hasActivePlayback)
        }

        // The guide shortcut inside the wall's channel search.
        app.toggleBatmanMode(nil)
        XCTAssertTrue(wall.isActive)
        XCTAssertTrue(try pressCommand("k"))
        let panel = try XCTUnwrap(app.quickSwitchController?.panelWindow)
        XCTAssertTrue(panel.isVisible)
        panel.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, characters: "g", charactersIgnoringModifiers: "g", isARepeat: false, keyCode: 5)))
        XCTAssertFalse(wall.isActive)
        XCTAssertEqual(app.guideController?.isOpen, true)

        app.toggleBatmanMode(nil)
        XCTAssertTrue(wall.isActive)
        XCTAssertTrue(try pressCommand(","))
        XCTAssertFalse(wall.isActive, "Settings open behind the wall")
        XCTAssertTrue(NSApp.windows.contains { $0.title == "Settings" && $0.isVisible })
    }

    func testChannelShortcutsLeaveTheWallAndPlayThatChannel() async throws {
        let channels = ["start", "p1", "p2", "f1", "f2", "f3"].map { testChannel($0, server.url($0)) }
        ["f1", "f2", "f3"].forEach(Preferences(defaults: sandbox.defaults).toggleFavorite)
        let (app, model, wall) = try launchWithWall(channels, pins: ["p1", "p2"])
        let sessions = model.playerController.playSessionCount

        XCTAssertTrue(try pressCommand("2"))
        XCTAssertFalse(wall.isActive, "Cmd-2 stays on the wall")
        XCTAssertEqual(model.current?.id, "p2")
        XCTAssertEqual(model.playerController.playSessionCount, sessions + 1, "the picked channel starts once, the old one not at all")
        let pinPlays = await waitUntil(15) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(pinPlays, "\(model.playerController.phase)")
        XCTAssertEqual(model.playerController.channel?.id, "p2")

        app.toggleBatmanMode(nil)
        XCTAssertTrue(wall.isActive)
        XCTAssertTrue(try pressCommand("3")) // no third pin: the third favorite
        XCTAssertFalse(wall.isActive)
        XCTAssertEqual(model.playerController.channel?.id, "f3")
    }

    func testReloadStarAndFullScreenOnTheWallLeaveTheHiddenPlayerAlone() async throws {
        let hls = try await ControllableHLS.start(copying: server)
        ctrlServer = hls
        let ids = ["CNNInternational.us@NorthAmerica", "MilenioTelevision.mx@SD", "RecordNews.br@SD", "BBCNews.uk@NorthAmerica"]
        let (app, model, wall) = try launchWithWall([testChannel("start", server.url("start"))] + ids.map { testChannel($0, hls.url($0)) })
        let up = await waitUntil { wall.tiles.count == 4 && wall.tiles.allSatisfy(\.isPlaying) }
        XCTAssertTrue(up)
        let sessions = model.playerController.playSessionCount
        let frame = NSApp.windows.first { $0 is PlayerWindow && $0.isVisible }?.frame

        wall.tiles[1].markUnavailable()
        wall.focus(3)
        let before = ids.map(hls.playlistRequests)
        let items = wall.tiles.map(\.player.currentItem)
        let favorites = model.favorites
        XCTAssertTrue(try pressCommand("r"))
        let reloaded = await waitUntil(15) {
            wall.tiles[1].isPlaying && wall.tiles[3].isPlaying && wall.tiles[3].player.currentItem !== items[3]
                && hls.playlistRequests(ids[1]) > before[1] && hls.playlistRequests(ids[3]) > before[3]
        }
        XCTAssertTrue(reloaded, "Cmd-R reloads neither the dead tile nor the one you hear")
        XCTAssertFalse(wall.tiles[1].unavailable)
        XCTAssertTrue(wall.tiles[0].player.currentItem === items[0] && wall.tiles[2].player.currentItem === items[2],
                      "healthy silent tiles play on")
        XCTAssertEqual(model.playerController.playSessionCount, sessions, "the hidden player is not started")

        _ = try pressCommand("d")
        XCTAssertEqual(model.favorites, favorites, "Cmd-D stars the hidden channel")
        app.togglePlayerFullScreen(nil)
        XCTAssertEqual(app.fullScreenController?.isFullScreen, false)
        app.doubleSize(nil)
        XCTAssertEqual(NSApp.windows.first { $0 is PlayerWindow && $0.isVisible }?.frame, frame)
        XCTAssertTrue(wall.isActive)
    }

    // MARK: Captions, sound, quality and other apps

    private final class CapturedTranscriber: BatmanTranscribing {
        var onText: ((String) -> Void)?
        var onStopped: ((String?) -> Void)?
        var transcript: [String] = []
        var diagnostics: [String: Any] = [:]
        var startCount = 0
        var stopCount = 0
        func start(item: AVPlayerItem) async throws { startCount += 1 }
        func stop() { stopCount += 1 }
    }

    private func directory(_ languages: [String: [String]]) -> DirectoryData {
        DirectoryData(details: languages.mapValues { codes in
            var details = ChannelDetails()
            details.languages = codes.map { DirectoryNamedCode(code: $0, name: $0) }
            return details
        }, fetchedAt: Date())
    }

    func testPickedChannelIsTranscribedInItsDirectoryLanguage() async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(directory(["english": ["eng", "spa"], "german": ["deu"], "unknown": []]))
            .write(to: sandbox.folder.appendingPathComponent("directory.json"))
        let picks = ["english", "german", "unknown"].map { testChannel($0, server.url($0)) }
        let ids = ["CNNInternational.us@NorthAmerica", "MilenioTelevision.mx@SD", "RecordNews.br@SD", "BBCNews.uk@NorthAmerica"]
        let (app, model, wall) = try launchWithWall([testChannel("start", server.url("start"))] + ids.map { testChannel($0, server.url($0)) } + picks)
        XCTAssertNil(app.guideController, "the guide was never open")
        var asked: [String] = []
        wall.makeTranscriber = { asked.append($0); return $0.isEmpty ? nil : CapturedTranscriber() }
        model.prefs.batmanCaptions = true
        let up = await waitUntil { wall.tiles.count == 4 && wall.tiles.allSatisfy(\.isPlaying) }
        XCTAssertTrue(up)

        for (pick, language) in zip(picks, ["en", "de"]) {
            wall.showQuickSwitch(for: 1)
            let switcher = try XCTUnwrap(app.quickSwitchController)
            switcher.onPick?(pick)
            switcher.close()
            let playing = await waitUntil { wall.tiles[1].channel?.id == pick.id && wall.tiles[1].isPlaying }
            XCTAssertTrue(playing)
            let item = wall.tiles[1].player.currentItem
            wall.focus(1)
            let transcribed = await waitUntil(5) { wall.transcribingIndex == 1 && asked.last == language }
            XCTAssertTrue(transcribed, "\(pick.id) gets no live captions, asked for \(asked)")
            XCTAssertTrue(wall.tiles[1].player.currentItem === item, "learning the language does not restart the picture")
        }

        wall.showQuickSwitch(for: 1)
        let switcher = try XCTUnwrap(app.quickSwitchController)
        switcher.onPick?(picks[2])
        switcher.close()
        let playing = await waitUntil { wall.tiles[1].channel?.id == "unknown" && wall.tiles[1].isPlaying && wall.tiles[1].legibleResolved }
        XCTAssertTrue(playing)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(wall.transcribingIndex, "a channel without a known language is never transcribed as English")
    }

    func testLanguagesLoadTheDirectoryWithoutTheGuide() async throws {
        struct API: CatalogFetcher {
            func fetch(_ name: String) async throws -> Data {
                Data((name == "feeds" ? #"[{"channel":"News.xx","id":"SD","is_main":true,"languages":["spa","eng"]}]"# : "[]").utf8)
            }
        }
        let listed = [testChannel("News.xx@SD", deadURL)] + (0..<10).map { testChannel("c\($0)", deadURL) }
        let model = sandbox.makeModel(channels: listed)
        let none = await model.directoryLanguages()
        XCTAssertNil(none)
        model.directoryStore = DirectoryStore(cacheDirectory: sandbox.folder, fetcher: API())
        let languages = await model.directoryLanguages()
        XCTAssertEqual(languages, ["News.xx@SD": "es"])
        XCTAssertNil(model.availabilityDetails, "the channel checks keep their own state")
    }

    func testLeavingALargeTileKeepsItsSound() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let (_, ctrl, _) = makeController(channels: defaultCatalog(), useFakeClock: true)
        ctrl.enter()
        let ready = await waitUntil(15) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.channel != nil } }
        XCTAssertTrue(ready)
        func doubleClick(_ index: Int) { ctrl.tiles[index].onClick?(index, 1); ctrl.tiles[index].onClick?(index, 2) }
        func singleClick(_ index: Int) { ctrl.tiles[index].onClick?(index, 1); sandbox.clock.advance(by: NSEvent.doubleClickInterval + 0.05) }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))

        doubleClick(1)
        XCTAssertEqual(ctrl.enlargedIndex, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        singleClick(1)
        XCTAssertNil(ctrl.audibleIndex)
        XCTAssertEqual(ctrl.window?.handleKey?(escape), true)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertNil(ctrl.audibleIndex, "Esc turns the sound of a muted tile on")

        // A double-click back leaves the sound as it was before its first click, heard or muted.
        doubleClick(1)
        doubleClick(1)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        doubleClick(1)
        singleClick(1)
        doubleClick(1)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertNil(ctrl.audibleIndex, "a double-click back turns the sound of a muted tile on")
    }

    func testTilesBehindALargeOneDropToTheLowestQuality() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let custom = testChannel("CustomNews.xx@SD", server.url("CustomNews.xx@SD"))
        let (_, ctrl, qs) = makeController(channels: defaultCatalog(extra: [custom]))
        ctrl.enter()
        let ready = await waitUntil(15) { ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy(\.isPlaying) }
        XCTAssertTrue(ready)
        func limits() -> [Double] { ctrl.tiles.map { $0.player.currentItem?.preferredPeakBitRate ?? -1 } }
        let lowest = try XCTUnwrap(BandwidthGovernor.ladder.last)
        ctrl.tiles[2].onStall?(2)
        let before = limits()
        XCTAssertEqual(before, [0, 0, 3_000_000, 0])

        ctrl.toggleEnlarge(1)
        XCTAssertEqual(limits(), [lowest, 0, lowest, lowest], "hidden tiles keep loading at full quality")
        XCTAssertEqual(ctrl.tiles[1].player.currentItem?.preferredMaximumResolution, .zero)
        ctrl.showQuickSwitch(for: 0)
        qs.onPick?(custom)
        qs.close()
        let swapped = await waitUntil(15) { ctrl.tiles[0].channel?.id == custom.id && ctrl.tiles[0].isPlaying }
        XCTAssertTrue(swapped)
        XCTAssertEqual(limits(), [lowest, 0, lowest, lowest], "a channel that starts behind the large one")
        ctrl.toggleEnlarge(1)
        XCTAssertEqual(limits(), before, "back on the wall every tile has its own limit again")

        // The large tile goes away with a smaller screen: the others are on show again.
        ctrl.toggleEnlarge(3)
        Offscreen.size = CGSize(width: 600, height: 200)
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertLessThan(ctrl.tiles.count, 4)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertEqual(limits(), Array(before.prefix(ctrl.tiles.count)))
    }

    func testWallStepsBackOnlyForAnAppOnItsScreen() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let (_, ctrl, _) = makeController(channels: [])
        ctrl.enter()
        let window = try XCTUnwrap(ctrl.window)
        let raised = window.level
        XCTAssertGreaterThan(raised.rawValue, NSWindow.Level.mainMenu.rawValue)
        let screen = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        let other = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        func switchTo(_ running: NSRunningApplication) async {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: running])
            await Task { @MainActor in }.value
        }

        ctrl.windowsOfApp = { _ in [screen.offsetBy(dx: screen.width, dy: 0)] }
        await switchTo(other)
        XCTAssertEqual(window.level, raised, "work on the other screen leaves the wall untouched")
        ctrl.windowsOfApp = { _ in [screen.insetBy(dx: 100, dy: 100)] }
        await switchTo(other)
        XCTAssertEqual(window.level, .normal, "the wall still covers the app on its screen")
        XCTAssertTrue(ctrl.isActive)
        await switchTo(.current)
        XCTAssertEqual(window.level, raised, "back in Antenna the wall covers the screen again")
    }

    // RB-9
    func testWallStepsBackWhenTheAppInFrontOpensAWindowLater() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let (_, ctrl, _) = makeController(channels: [])
        let clock = FakeClock()
        ctrl.runLater = { delay, work in if delay == 1 { clock.schedule(after: delay, work) } }
        ctrl.enter()
        let window = try XCTUnwrap(ctrl.window)
        let raised = window.level
        let screen = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        let other = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        func switchTo(_ running: NSRunningApplication) async {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: running])
            await Task { @MainActor in }.value
        }

        ctrl.windowsOfApp = { _ in [] }
        await switchTo(other)
        XCTAssertEqual(window.level, raised)
        clock.advance(by: 1)
        let looksAgain = await waitUntil(2) { clock.pending == 1 }
        XCTAssertTrue(looksAgain, "nobody looks again while the app in front has no window")
        ctrl.windowsOfApp = { _ in [screen.insetBy(dx: 100, dy: 100)] }
        clock.advance(by: 1)
        let lowered = await waitUntil(2) { window.level == .normal }
        XCTAssertTrue(lowered, "the wall covers the window that was opened after the switch")
        XCTAssertEqual(clock.pending, 0, "still looking although the wall stepped back")

        await switchTo(.current)
        XCTAssertEqual(window.level, raised)
        XCTAssertEqual(clock.pending, 0, "looking while Antenna is in front")

        ctrl.windowsOfApp = { _ in [] }
        await switchTo(other)
        ctrl.exit()
        clock.advance(by: 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(clock.pending, 0, "still looking after the wall ended")
    }

    func testDoubleClickOnHeardTileKeepsSoundAndCaptionsRunning() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let (model, ctrl, _) = makeController(channels: defaultCatalog(), useFakeClock: true)
        var transcribers: [CapturedTranscriber] = []
        ctrl.makeTranscriber = { _ in
            let t = CapturedTranscriber()
            transcribers.append(t)
            return t
        }
        model.prefs.batmanCaptions = true
        ctrl.enter()
        let ready = await waitUntil(15) {
            ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.isPlaying && $0.legibleResolved }
        }
        XCTAssertTrue(ready)

        // Single-click a silent small tile: turns on sound right away.
        ctrl.tiles[1].onClick?(1, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        let started = await waitUntil(5) { ctrl.transcribingIndex == 1 && transcribers.first?.startCount == 1 }
        XCTAssertTrue(started)
        let transcriber = try XCTUnwrap(transcribers.first)
        transcriber.onText?("Live headline")
        let step = min(0.1, NSEvent.doubleClickInterval / 2)
        let pastDoubleClick = NSEvent.doubleClickInterval + 0.05

        // Double-click to enlarge the heard tile: never mutes or stops live captions in between.
        ctrl.tiles[1].onClick?(1, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1, "first click of a double-click muted the heard tile")
        XCTAssertEqual(transcriber.stopCount, 0, "first click of a double-click stopped live captions")
        sandbox.clock.advance(by: step)
        ctrl.tiles[1].onClick?(1, 2)
        XCTAssertEqual(ctrl.enlargedIndex, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        XCTAssertEqual(transcriber.stopCount, 0, "enlarging stopped live captions")
        XCTAssertEqual(transcriber.startCount, 1, "enlarging restarted live captions")
        XCTAssertEqual(transcribers.count, 1)
        sandbox.clock.advance(by: pastDoubleClick)
        XCTAssertEqual(ctrl.audibleIndex, 1, "cancelled first click muted the tile late")
        XCTAssertEqual(transcriber.stopCount, 0)

        // Double-click back from the enlarged heard tile: still never mutes or stops captions.
        ctrl.tiles[1].onClick?(1, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1, "first click of double-click out muted the heard tile")
        XCTAssertEqual(transcriber.stopCount, 0)
        sandbox.clock.advance(by: step)
        ctrl.tiles[1].onClick?(1, 2)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        XCTAssertEqual(transcriber.stopCount, 0)
        XCTAssertEqual(transcriber.startCount, 1)
        sandbox.clock.advance(by: pastDoubleClick)
        XCTAssertEqual(ctrl.audibleIndex, 1)

        // A real single-click on the heard tile mutes once the double-click window passes.
        ctrl.tiles[1].onClick?(1, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1)
        sandbox.clock.advance(by: pastDoubleClick)
        XCTAssertNil(ctrl.audibleIndex)
        XCTAssertEqual(transcriber.stopCount, 1)

        // Double-click back from an enlarged muted tile never flashes sound on in between.
        ctrl.toggleEnlarge(1)
        ctrl.toggleAudible(1)
        XCTAssertEqual(ctrl.enlargedIndex, 1)
        XCTAssertNil(ctrl.audibleIndex)
        ctrl.tiles[1].onClick?(1, 1)
        XCTAssertNil(ctrl.audibleIndex, "first click of double-click out unmuted a muted tile")
        sandbox.clock.advance(by: step)
        ctrl.tiles[1].onClick?(1, 2)
        XCTAssertNil(ctrl.enlargedIndex)
        XCTAssertNil(ctrl.audibleIndex)
        sandbox.clock.advance(by: pastDoubleClick)
        XCTAssertNil(ctrl.audibleIndex)

        // Real mouse events: holding the second press past the double-click window never fires the pending mute.
        let tile = ctrl.tiles[1]
        let window = try XCTUnwrap(ctrl.window)
        let center = tile.convert(NSPoint(x: tile.bounds.midX, y: tile.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, clicks: Int) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        ctrl.focus(1)
        tile.mouseDown(with: try mouse(.leftMouseDown, clicks: 1))
        tile.mouseUp(with: try mouse(.leftMouseUp, clicks: 1))
        XCTAssertEqual(ctrl.audibleIndex, 1)
        tile.mouseDown(with: try mouse(.leftMouseDown, clicks: 2))
        sandbox.clock.advance(by: pastDoubleClick)
        XCTAssertEqual(ctrl.audibleIndex, 1, "holding the second press must not mute the tile")
        tile.mouseUp(with: try mouse(.leftMouseUp, clicks: 2))
        XCTAssertEqual(ctrl.enlargedIndex, 1)
        XCTAssertEqual(ctrl.audibleIndex, 1)
    }

    func testRoutedTileRecoversTransientPlaybackFailureThroughRoutePool() async throws {
        struct StubProxyProvider: RegionProxyProvider {
            let id = "stub"
            let displayName = "Stub"
            let failed: @Sendable () -> Void
            func serverFailed(_ server: ProxyConfig, for countryCode: String) { failed() }
            func supportedCountries() async throws -> [String] { ["US"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? {
                ProxyConfig(host: "127.0.0.1", port: 8080)
            }
        }
        Offscreen.size = CGSize(width: 600, height: 400)
        let channels = BatmanLineup.defaultEntries.map { entry in
            Channel(id: entry.id, name: entry.id,
                    country: entry.id == "CNNInternational.us@NorthAmerica" ? "US" : nil,
                    streams: [StreamSource(url: server.url(entry.id))])
        }
        let (model, ctrl, _) = makeController(channels: channels)
        let badServers = OSAllocatedUnfairLock(initialState: 0)
        model.regionRouter.provider = StubProxyProvider(failed: { badServers.withLock { $0 += 1 } })
        model.regionRouter.settings = RegionRoutingSettings(activeProviderID: "stub", defaultMode: .always)
        var capturedPool: RegionRoutePool?
        ctrl.makeRoutePool = { provider, settings in
            let pool = RegionRoutePool(provider: provider, settings: settings,
                country: CurrentCountryProvider(fetcher: { "VN" }),
                makeRelay: { _, headers in try ProxyRelay(config: nil, headers: headers) })
            capturedPool = pool
            return pool
        }
        ctrl.enter()
        let playing = await waitUntil(15) {
            ctrl.tiles.count == 4 && ctrl.tiles[0].isPlaying && ctrl.tiles[0].routeCountry == "US"
        }
        XCTAssertTrue(playing, "routed tile did not start playing: country=\(ctrl.tiles.first?.routeCountry ?? "nil")")
        let pool = try XCTUnwrap(capturedPool)
        let itemBefore = try XCTUnwrap(ctrl.tiles[0].player.currentItem)
        let portBefore = try XCTUnwrap((itemBefore.asset as? AVURLAsset)?.url.port)
        XCTAssertEqual(pool.relayStats("tile-0")?.playbackRecoveries, 0)

        let transient = NSError(domain: "CoreMediaErrorDomain", code: -12865)
        NotificationCenter.default.post(
            name: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: itemBefore,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: transient]
        )
        let recovered = await waitUntil(15) {
            ctrl.tiles[0].player.currentItem !== itemBefore && ctrl.tiles[0].isPlaying
        }
        XCTAssertTrue(recovered, "routed tile did not resume playing after transient failure")
        XCTAssertEqual(pool.relayStats("tile-0")?.playbackRecoveries, 1,
                       "routed tile did not recover through RegionRoutePool.recoverPlayback")
        let itemAfter = try XCTUnwrap(ctrl.tiles[0].player.currentItem)
        XCTAssertEqual((itemAfter.asset as? AVURLAsset)?.url.port, portBefore,
                       "routed recovery must keep the existing relay")
        XCTAssertEqual(ctrl.tiles[0].routeCountry, "US")

        XCTAssertEqual(badServers.withLock { $0 }, 0, "a repair in place keeps the server")
        // A second transient failure exhausts the one-shot recovery budget and falls through to normal retry.
        NotificationCenter.default.post(
            name: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: itemAfter,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: transient]
        )
        let retried = await waitUntil(15) {
            ctrl.tiles[0].player.currentItem !== itemAfter && ctrl.tiles[0].isPlaying
        }
        XCTAssertTrue(retried, "second transient failure did not fall through to normal retry")
        let portAfterRetry = try XCTUnwrap((ctrl.tiles[0].player.currentItem?.asset as? AVURLAsset)?.url.port)
        XCTAssertEqual(badServers.withLock { $0 }, 1, "the next try takes another server")
        XCTAssertNotEqual(portAfterRetry, portBefore, "normal retry after budget exhaustion opens a fresh relay")
    }

    func testHLSAudioFeedRecoversFromFailedDownloadsAndSequenceJumpBack() async throws {
        let audioServer = try await LoopbackAudioHLS.start()
        defer { audioServer.stop() }
        audioServer.setPlaylist(mediaSequence: 10, segments: [10, 11])

        var virtualNow: TimeInterval = 1000
        var sleepLog: [TimeInterval] = []
        var bufferCount = 0
        var segmentCount = 0
        var errors: [String] = []
        var stoppedReason: String??

        let feed = HLSAudioFeed(url: audioServer.url, headers: [:], language: "en")
        feed.now = { virtualNow }
        feed.sleep = { delay in
            try Task.checkCancellation()
            sleepLog.append(delay)
            virtualNow += delay
            await Task.yield()
        }
        feed.onBuffer = { _ in bufferCount += 1 }
        feed.onSegment = { _, _, _ in segmentCount += 1 }
        feed.onError = { errors.append($0) }
        feed.onStopped = { stoppedReason = .some($0) }

        // Pause the loop on playlist requests once a phase finishes by switching playlist behavior per phase.
        enum Phase { case initial, playlist503ThenAdvance, segment503ThenAdvance, jumpBack, permanentOutage }
        final class ServerState: @unchecked Sendable {
            let lock = NSLock()
            var phase = Phase.initial
            var failedPlaylistOnce = false
            var failedSegment14Once = false
        }
        let state = ServerState()
        var outageStartedAt: TimeInterval?
        var stillRunningAt58 = false

        audioServer.onPlaylist = {
            state.lock.withLock {
                switch state.phase {
                case .initial:
                    return (200, LoopbackAudioHLS.playlist(mediaSequence: 10, segments: [10, 11]))
                case .playlist503ThenAdvance:
                    if !state.failedPlaylistOnce {
                        state.failedPlaylistOnce = true
                        return (503, "")
                    }
                    return (200, LoopbackAudioHLS.playlist(mediaSequence: 11, segments: [11, 12, 13]))
                case .segment503ThenAdvance:
                    if !state.failedSegment14Once {
                        return (200, LoopbackAudioHLS.playlist(mediaSequence: 13, segments: [13, 14]))
                    }
                    return (200, LoopbackAudioHLS.playlist(mediaSequence: 14, segments: [14, 15]))
                case .jumpBack:
                    return (200, LoopbackAudioHLS.playlist(mediaSequence: 0, segments: [0, 1]))
                case .permanentOutage:
                    return (503, "")
                }
            }
        }
        audioServer.onSegmentRequest = { seg in
            state.lock.withLock {
                if state.phase == .segment503ThenAdvance && seg == 14 && !state.failedSegment14Once {
                    state.failedSegment14Once = true
                    return 503
                }
                return 200
            }
        }

        feed.start()
        defer { feed.stop() }

        // Phase 1: initial segments 10 and 11 decode cleanly.
        let initialDone = await waitUntil(10) { segmentCount >= 2 }
        XCTAssertTrue(initialDone, "initial segments did not decode: errors=\(errors)")
        XCTAssertGreaterThan(bufferCount, 0)
        XCTAssertEqual(audioServer.requestedSegments, [10, 11])

        // Phase 2: playlist refresh fails with 503 -> wait 2 s, recover, and jump to newest piece (13, skipping 12).
        state.lock.withLock { state.phase = .playlist503ThenAdvance }
        let afterPlaylist503 = await waitUntil(10) { audioServer.requestedSegments.contains(13) && segmentCount >= 3 }
        XCTAssertTrue(afterPlaylist503, "feed did not recover after failed playlist download: segs=\(audioServer.requestedSegments) errors=\(errors)")
        XCTAssertFalse(audioServer.requestedSegments.contains(12), "after a failed download the feed must jump to the newest piece (13), not older 12")
        XCTAssertTrue(sleepLog.contains(HLSAudioFeed.retryDelay))

        // Phase 3: segment 14 fails with 503 -> wait 2 s, re-fetch playlist, and go on with newest piece (15).
        let segmentsBeforePhase3 = segmentCount
        state.lock.withLock { state.phase = .segment503ThenAdvance }
        let afterSegment503 = await waitUntil(10) { audioServer.requestedSegments.contains(15) && segmentCount > segmentsBeforePhase3 }
        XCTAssertTrue(afterSegment503, "feed did not recover after failed segment download: segs=\(audioServer.requestedSegments) errors=\(errors)")

        // Phase 4: stream restarts its sequence numbers lower (0, 1) -> starts over instead of freezing forever.
        let segmentsBeforeJump = segmentCount
        state.lock.withLock { state.phase = .jumpBack }
        let afterJumpBack = await waitUntil(10) {
            segmentCount > segmentsBeforeJump && (audioServer.requestedSegments.contains(0) || audioServer.requestedSegments.contains(1))
        }
        XCTAssertTrue(afterJumpBack, "feed froze when media sequence jumped back: segs=\(audioServer.requestedSegments)")

        // Phase 5: continuous download failures -> keeps retrying past 58 s, gives up at ~60 s.
        outageStartedAt = virtualNow
        feed.sleep = { delay in
            try Task.checkCancellation()
            sleepLog.append(delay)
            if let start = outageStartedAt, virtualNow - start >= 58, stoppedReason == nil {
                stillRunningAt58 = true
            }
            virtualNow += delay
            await Task.yield()
        }
        state.lock.withLock { state.phase = .permanentOutage }
        let gaveUp = await waitUntil(10) { stoppedReason != nil }
        XCTAssertTrue(gaveUp, "feed never gave up after a minute of download failures")
        XCTAssertTrue(stillRunningAt58, "feed gave up too early (before 58 s)")
        XCTAssertGreaterThanOrEqual(virtualNow - (outageStartedAt ?? virtualNow), HLSAudioFeed.giveUpAfter)
        if case .some(let reason) = stoppedReason {
            XCTAssertNotNil(reason, "give-up stop must report the failure reason")
        }
    }

    func testLiveCaptionsClearWhenStaleAndRecoverAfterTranscriberStops() async throws {
        Offscreen.size = CGSize(width: 600, height: 400)
        let (model, ctrl, _) = makeController(channels: defaultCatalog(), useFakeClock: true)
        var transcribers: [CapturedTranscriber] = []
        ctrl.makeTranscriber = { _ in
            let t = CapturedTranscriber()
            transcribers.append(t)
            return t
        }
        model.prefs.batmanCaptions = true
        ctrl.enter()
        let ready = await waitUntil(15) {
            ctrl.tiles.count == 4 && ctrl.tiles.allSatisfy { $0.isPlaying && $0.legibleResolved }
        }
        XCTAssertTrue(ready)

        ctrl.focus(1)
        let started = await waitUntil(5) { ctrl.transcribingIndex == 1 && transcribers.first?.startCount == 1 }
        XCTAssertTrue(started)
        let first = try XCTUnwrap(transcribers.first)
        let tile = ctrl.tiles[1]

        // Live captions clear after a few seconds with nothing new.
        first.onText?("Breaking news")
        XCTAssertEqual(tile.captionText, "Breaking news")
        XCTAssertTrue(tile.captionVisible)
        sandbox.clock.advance(by: BatmanController.captionClearDelay - 1)
        XCTAssertEqual(tile.captionText, "Breaking news")
        first.onText?("Updated headline")
        sandbox.clock.advance(by: BatmanController.captionClearDelay - 1)
        XCTAssertEqual(tile.captionText, "Updated headline")
        sandbox.clock.advance(by: 1)
        XCTAssertEqual(tile.captionText, "", "stale live caption text was not cleared")
        XCTAssertFalse(tile.captionVisible)

        // When the transcriber stops after giving up, frozen text and transcriptionKey are cleared so it can start again.
        first.onText?("Before outage")
        XCTAssertEqual(tile.captionText, "Before outage")
        first.onStopped?("HTTP 503 fetching playlist")
        XCTAssertEqual(tile.captionText, "", "stopping the transcriber left frozen caption text")
        XCTAssertNil(ctrl.transcribingIndex, "stopping the transcriber left transcribingIndex set")

        let item = try XCTUnwrap(tile.player.currentItem)
        tile.onCaptionAvailabilityChanged?(1)
        let restarted = await waitUntil(5) { transcribers.count == 2 && ctrl.transcribingIndex == 1 }
        XCTAssertTrue(restarted, "transcriptionKey stayed stuck on the same item after stop")
        XCTAssertTrue(tile.player.currentItem === item)
    }

    func testVolumeKeysOnWallDoNotChangeCastTV() async throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/dev/fake-cast-receiver.py")
        let readyFile = sandbox.folder.appendingPathComponent("cast-ready.json")
        let logFile = sandbox.folder.appendingPathComponent("cast-log.jsonl")
        let receiver = Process()
        receiver.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        receiver.arguments = [script.path, "--host", "127.0.0.1", "--port", "0",
                              "--ready-file", readyFile.path, "--log", logFile.path]
        receiver.standardOutput = FileHandle.nullDevice
        receiver.standardError = FileHandle.nullDevice
        try receiver.run()
        defer {
            if receiver.isRunning { receiver.terminate() }
            receiver.waitUntilExit()
        }

        let readyAppeared = await waitUntil(10) {
            (try? Data(contentsOf: readyFile)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["port"] != nil
        }
        XCTAssertTrue(readyAppeared, "fake cast receiver did not start")
        let readyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: readyFile)) as? [String: Any])
        let portNum = try XCTUnwrap(readyJSON["port"] as? Int)
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(portNum)))

        func setVolumePayloads() -> [[String: Any]] {
            guard let text = try? String(contentsOf: logFile, encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { line -> [String: Any]? in
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      obj["event"] as? String == "cast_message",
                      obj["direction"] as? String == "in",
                      let payload = obj["payload"] as? [String: Any],
                      payload["type"] as? String == "SET_VOLUME" else { return nil }
                return payload
            }
        }

        Offscreen.size = CGSize(width: 600, height: 400)
        let channels = defaultCatalog()
        let (model, ctrl, _) = makeController(channels: channels)
        model.volume = 0.8
        model.play(channels[0])
        let tv = CastDevice(id: "test-tv", name: "Antenna Test TV", model: "Antenna Fake Cast Receiver",
                            endpoint: .hostPort(host: "127.0.0.1", port: port))
        model.casting.cast(to: tv)
        let casting = await waitUntil(15) {
            model.casting.isActive && model.casting.state == "playing" && model.casting.tvVolume != nil
        }
        XCTAssertTrue(casting, "cast session did not reach playing: state=\(model.casting.state) errors=\(model.casting.errors)")
        try await Task.sleep(nanoseconds: 200_000_000)
        let beforeWall = setVolumePayloads().count

        ctrl.enter()
        let wallReady = await waitUntil(15) { ctrl.tiles.count == 4 && ctrl.tiles[0].channel != nil }
        XCTAssertTrue(wallReady)
        ctrl.focus(0)

        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125))
        let up = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 126))
        XCTAssertEqual(ctrl.window?.handleKey?(down), true)
        XCTAssertEqual(ctrl.window?.handleKey?(down), true)
        XCTAssertEqual(ctrl.window?.handleKey?(up), true)
        model.toggleMute()
        try await Task.sleep(nanoseconds: 300_000_000)

        let duringWall = setVolumePayloads()
        XCTAssertEqual(duringWall.count, beforeWall,
                       "volume changes while the Batman wall is open sent SET_VOLUME to the TV: \(duringWall.dropFirst(beforeWall))")
        XCTAssertEqual(model.volume, 0.8, accuracy: 0.001, "wall volume keys changed the casting volume")
        XCTAssertEqual(ctrl.volume, 0.75, accuracy: 0.001, "wall volume keys did not change the wall tile volume")

        // After leaving the wall, normal player volume changes reach the TV again.
        ctrl.exit("done testing cast-19")
        model.nudgeVolume(-0.05)
        let afterWallSent = await waitUntil(5) { setVolumePayloads().count > beforeWall }
        XCTAssertTrue(afterWallSent, "volume change after leaving the wall did not reach the TV")
        let lastVol = (setVolumePayloads().last?["volume"] as? [String: Any])?["level"] as? Double
        XCTAssertEqual(lastVol ?? -1, 0.95, accuracy: 0.01, "from the TV's own level, 1.0")

        model.casting.stop()
        await model.casting.waitForStop()

        // Without casting, wall volume keys still update model.volume.
        ctrl.enter()
        let wallAgain = await waitUntil(15) { ctrl.tiles.count == 4 && ctrl.tiles[0].channel != nil }
        XCTAssertTrue(wallAgain)
        ctrl.focus(0)
        XCTAssertEqual(ctrl.window?.handleKey?(down), true)
        XCTAssertEqual(model.volume, 0.75, accuracy: 0.001)
        XCTAssertEqual(ctrl.volume, 0.75, accuracy: 0.001)
    }
}

/// Local loopback HLS server serving real AAC-in-fMP4 audio segments for HLSAudioFeed tests.
private final class LoopbackAudioHLS: @unchecked Sendable {
    private let listener: NWListener
    private let initSegment: Data
    private let mediaSegment: Data
    private let queue = DispatchQueue(label: "antenna.test-audio-hls")
    private let lock = NSLock()
    private var _requestedSegments: [Int] = []
    private var _playlistBody: String = ""
    var onPlaylist: (@Sendable () -> (Int, String))?
    var onSegmentRequest: (@Sendable (Int) -> Int)?

    var requestedSegments: [Int] { lock.withLock { _requestedSegments } }
    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/audio.m3u8")! }

    static func playlist(mediaSequence: Int, segments: [Int]) -> String {
        var text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:\(mediaSequence)\n#EXT-X-MAP:URI=\"init.mp4\"\n"
        for seg in segments { text += "#EXTINF:2.0,\nseg-\(seg).m4s\n" }
        return text
    }

    func setPlaylist(mediaSequence: Int, segments: [Int]) {
        lock.withLock { _playlistBody = Self.playlist(mediaSequence: mediaSequence, segments: segments) }
    }

    static func start() async throws -> LoopbackAudioHLS {
        let (initData, segData) = try await TestAudioFMP4.segments()
        let server = try LoopbackAudioHLS(initSegment: initData, mediaSegment: segData)
        for _ in 0..<250 where (server.listener.port?.rawValue ?? 0) == 0 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard (server.listener.port?.rawValue ?? 0) != 0 else { throw URLError(.cannotConnectToHost) }
        return server
    }

    private init(initSegment: Data, mediaSegment: Data) throws {
        self.initSegment = initSegment
        self.mediaSegment = mediaSegment
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            conn.start(queue: self.queue)
            self.receive(conn, Data())
        }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func receive(_ conn: NWConnection, _ buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { conn.cancel(); return }
            let all = buffer + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(conn, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil { conn.cancel() } else { self.receive(conn, all) }
        }
    }

    private func answer(_ conn: NWConnection, _ request: String) {
        let path = request.components(separatedBy: "\r\n").first?
            .split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var code = 404
        var body = Data()
        var contentType = "application/octet-stream"
        if path == "/audio.m3u8" {
            contentType = "application/vnd.apple.mpegurl"
            if let handler = onPlaylist {
                let (c, text) = handler()
                code = c
                body = Data(text.utf8)
            } else {
                code = 200
                body = Data(lock.withLock { _playlistBody }.utf8)
            }
        } else if path == "/init.mp4" {
            code = 200
            body = initSegment
            contentType = "audio/mp4"
        } else if path.hasPrefix("/seg-"), path.hasSuffix(".m4s"),
                  let seg = Int(path.dropFirst(5).dropLast(4)) {
            lock.withLock { _requestedSegments.append(seg) }
            code = onSegmentRequest?(seg) ?? 200
            if code == 200 {
                body = mediaSegment
                contentType = "audio/mp4"
            }
        }
        let reason = code == 200 ? "OK" : "Error"
        let head = "HTTP/1.1 \(code) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
    }
}

private enum TestAudioFMP4 {
    private static let made = Task { try await make() }
    static func segments() async throws -> (Data, Data) { try await made.value }

    private final class Collector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
        let lock = NSLock()
        var initial = Data()
        var media = Data()
        func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData data: Data, segmentType: AVAssetSegmentType) {
            lock.withLock {
                if segmentType == .initialization { initial = data }
                else if media.isEmpty { media = data }
            }
        }
    }

    private static func make() async throws -> (Data, Data) {
        let sampleRate = 48_000.0
        let writer = AVAssetWriter(contentType: .mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(value: 2, timescale: 1)
        writer.initialSegmentStartTime = .zero
        let collector = Collector()
        writer.delegate = collector
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? URLError(.cannotCreateFile) }
        writer.startSession(atSourceTime: .zero)

        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0
        )
        var formatDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0,
            layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &formatDesc)
        guard let desc = formatDesc else { throw URLError(.cannotCreateFile) }

        let framesPerChunk = 1024
        let byteCount = framesPerChunk * 4
        for chunk in 0..<100 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? URLError(.cannotCreateFile) }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block)
            if let block { CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount) }
            var timing = CMSampleTimingInfo(
                duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)),
                presentationTimeStamp: CMTime(value: CMTimeValue(chunk * framesPerChunk), timescale: CMTimeScale(sampleRate)),
                decodeTimeStamp: .invalid
            )
            var sampleSize = 4
            var sample: CMSampleBuffer?
            CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: block, dataReady: true,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: desc,
                sampleCount: framesPerChunk, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize, sampleBufferOut: &sample)
            if let sample { input.append(sample) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? URLError(.cannotCreateFile) }
        let (initial, media) = collector.lock.withLock { (collector.initial, collector.media) }
        guard !initial.isEmpty, !media.isEmpty else { throw URLError(.cannotCreateFile) }
        return (initial, media)
    }
}
