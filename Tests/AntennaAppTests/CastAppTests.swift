import AVFoundation
import AVKit
@testable import AntennaCore
import IOKit.pwr_mgt
import Network
import SwiftUI
import Vision
import XCTest
@testable import Antenna

/// scripts/dev/fake-cast-receiver.py on 127.0.0.1, steered through its `--control` commands.
@MainActor
final class PretendTV {
    private let process = Process()
    private let commands = Pipe()
    private let log: URL
    let device: CastDevice

    init(folder: URL) async throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/dev/fake-cast-receiver.py")
        log = folder.appendingPathComponent("tv.log")
        let ready = folder.appendingPathComponent("tv.json")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--port", "0", "--log", log.path, "--ready-file", ready.path, "--control"]
        process.standardInput = commands
        try process.run()
        let started = await waitUntil(20) { FileManager.default.fileExists(atPath: ready.path) }
        guard started, let info = try JSONSerialization.jsonObject(with: Data(contentsOf: ready)) as? [String: Any],
              let port = (info["port"] as? Int).flatMap({ NWEndpoint.Port(rawValue: UInt16($0)) }) else {
            process.terminate()
            throw URLError(.cannotConnectToHost)
        }
        device = CastDevice(id: "tv", name: "Antenna Test TV", model: "", endpoint: .hostPort(host: "127.0.0.1", port: port))
    }

    func tell(_ command: String) { commands.fileHandleForWriting.write(Data((command + "\n").utf8)) }
    func stop() { process.terminate(); process.waitUntilExit() }

    private var events: [[String: Any]] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }
    func count(_ event: String) -> Int { events.filter { $0["event"] as? String == event }.count }
    /// Everything Antenna sent of one type, in order.
    func received(_ type: String) -> [[String: Any]] {
        events.filter { $0["direction"] as? String == "in" }.compactMap { $0["payload"] as? [String: Any] }
            .filter { $0["type"] as? String == type }
    }
    /// The channel each LOAD asked for, by its name on `LoopbackHLS`.
    var loads: [String] {
        received("LOAD").compactMap { (($0["media"] as? [String: Any])?["contentId"] as? String).flatMap(URL.init(string:)) }
            .map { $0.pathComponents.dropFirst().first ?? "" }
    }
}

/// Stands in for the TV of an AirPlay route: every AVPlayer reports `active` until `remove()`.
@MainActor
private final class PretendRoute {
    nonisolated(unsafe) private static var active = false
    private let method = class_getInstanceMethod(AVPlayer.self, NSSelectorFromString("isExternalPlaybackActive"))!
    private let original: IMP

    init() {
        Self.active = false
        let answer: @convention(block) (AnyObject) -> Bool = { _ in PretendRoute.active }
        original = method_setImplementation(method, imp_implementationWithBlock(answer))
    }

    func set(_ on: Bool, for player: AVPlayer) {
        player.willChangeValue(forKey: "externalPlaybackActive")
        Self.active = on
        player.didChangeValue(forKey: "externalPlaybackActive")
    }

    func remove() { method_setImplementation(method, original) }
}

@MainActor
final class CastAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var tv: PretendTV!

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
        tv = try await PretendTV(folder: sandbox.folder)
    }

    override func tearDown() async throws {
        sandbox?.close()
        tv?.stop()
        server?.stop()
        (sandbox, server, tv) = (nil, nil, nil)
    }

    private func cast(_ channel: Channel, model: AppModel) async {
        model.play(channel)
        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.state == "playing" }
        XCTAssertTrue(playing, "state \(model.casting.state), errors \(model.casting.errors)")
    }

    /// The Mac makes no sound of its own: nothing loads and nothing plays.
    private func macIsQuiet(_ model: AppModel) -> Bool {
        model.playerController.phase == .idle && !model.playerController.hasActivePlayback
    }

    // cast-1
    func testCastingLeavesTheTVsVolumeAlone() async {
        let model = sandbox.makeModel()
        tv.tell("volume 0.3")
        await cast(testChannel("one", server.url("one")), model: model)
        model.play(testChannel("two", server.url("two")))
        let switched = await waitUntil(15) { tv.loads == ["one", "two"] && model.casting.state == "playing" }
        XCTAssertTrue(switched, "\(tv.loads) \(model.casting.state)")
        XCTAssertEqual(tv.received("SET_VOLUME").count, 0, "nobody pressed a volume key: \(tv.received("SET_VOLUME"))")
    }

    // cast-1
    func testVolumeKeysStartFromTheTVsOwnLevel() async throws {
        let model = sandbox.makeModel()
        let (macVolume, macMuted) = (model.volume, model.muted)
        await cast(testChannel("one", server.url("one")), model: model)
        tv.tell("volume 0.3")
        let heard = await waitUntil(5) { tv.count("control") == 1 }
        XCTAssertTrue(heard)
        try await Task.sleep(nanoseconds: 300_000_000)
        let before = tv.received("SET_VOLUME").count

        model.nudgeVolume(0.05)
        model.nudgeVolume(0.05)
        model.toggleMute()
        let sent = await waitUntil(5) { tv.received("SET_VOLUME").count == before + 3 }
        XCTAssertTrue(sent)
        let volumes = tv.received("SET_VOLUME").dropFirst(before).compactMap { $0["volume"] as? [String: Any] }
        XCTAssertEqual(volumes.first?["level"] as? Double ?? -1, 0.35, accuracy: 0.001)
        XCTAssertEqual(volumes.dropFirst().first?["level"] as? Double ?? -1, 0.4, accuracy: 0.001)
        XCTAssertNil(volumes.first?["muted"], "a louder TV is not a muted or unmuted TV")
        XCTAssertEqual(volumes.last?["muted"] as? Bool, true)
        XCTAssertTrue(model.isSilent, "the mute button shows the TV while casting")
        XCTAssertEqual(model.volume, macVolume, "the Mac keeps its own volume for later")
        XCTAssertEqual(model.muted, macMuted)
    }

    // cast-2
    func testBrokenConnectionIsPickedUpAgain() async {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        tv.tell("vanish")
        let back = await waitUntil(10) { tv.count("client_connected") == 2 && tv.received("GET_STATUS").count >= 4 }
        XCTAssertTrue(back, "connections \(tv.count("client_connected")), errors \(model.casting.errors)")
        XCTAssertTrue(model.casting.isActive, "\(model.casting.errors)")
        XCTAssertEqual(model.casting.state, "playing")
        XCTAssertTrue(macIsQuiet(model), "the TV still plays, so the Mac must not: \(model.playerController.phase)")
        XCTAssertEqual(tv.loads, ["one"], "the picture on the TV is not started over")
        XCTAssertEqual(tv.received("LAUNCH").count, 1)

        // The remote control works again.
        model.play(testChannel("two", server.url("two")))
        let switched = await waitUntil(15) { tv.loads == ["one", "two"] && model.casting.state == "playing" }
        XCTAssertTrue(switched, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.count("client_connected"), 2)
    }

    // cast-2
    func testLostTVLeavesTheMacQuiet() async {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        // While the connection is gone somebody leaves the app on the TV.
        tv.tell("vanish")
        tv.tell("home")
        let ended = await waitUntil(10) { !model.casting.isActive }
        XCTAssertTrue(ended)
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        // Opening the guide or the Dock icon does not start the sound either.
        model.resumeIfStopped()
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")

        model.casting.playHere()
        XCTAssertNil(model.casting.notice)
        let plays = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(plays, "\(model.playerController.phase)")
    }

    // cast-2: the relay of a routed channel sleeps with the Mac, so the TV has given up by the time the Mac is back.
    func testPictureThatDiedMeanwhileIsLoadedAgain() async {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        tv.tell("vanish")
        tv.tell("break-media")
        let again = await waitUntil(15) { tv.loads == ["one", "one"] && model.casting.state == "playing" }
        XCTAssertTrue(again, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(macIsQuiet(model))
    }

    // cast-3
    func testBadChannelKeepsTheTVConnected() async {
        let model = sandbox.makeModel()
        await cast(testChannel("good", server.url("good")), model: model)
        for name in ["bad1", "bad2"] { server.setRefuse(name) }
        model.play(testChannel("bad", server.url("bad1"), server.url("bad2")))
        let gaveUp = await waitUntil(15) { model.casting.state == "stopped" || !model.casting.isActive }
        XCTAssertTrue(gaveUp, model.casting.state)
        XCTAssertEqual(Array(tv.loads.prefix(3)), ["good", "bad1", "bad2"], "the next version is tried")
        XCTAssertEqual(tv.loads.count, 5, "both versions here, then through the Mac")
        XCTAssertFalse(hasCastSleepAssertion(), "a failed channel must not keep the Mac awake")
        XCTAssertTrue(model.casting.isActive, "the TV stays connected")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")

        // A channel without any version a TV can play is no reason to leave either.
        model.play(testChannel("dash", URL(string: "http://127.0.0.1:1/live/stream.mpd")!))
        let none = await waitUntil(5) { model.casting.state == "stopped" || !model.casting.isActive }
        XCTAssertTrue(none, model.casting.state)
        XCTAssertTrue(model.casting.isActive)
        XCTAssertTrue(model.casting.hasNoVersion)

        model.play(testChannel("next", server.url("next")))
        let playing = await waitUntil(15) { tv.loads.last == "next" && model.casting.state == "playing" }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertFalse(model.casting.hasNoVersion)
        XCTAssertEqual(tv.count("client_connected"), 1)
        XCTAssertEqual(tv.received("LAUNCH").count, 1)
    }

    // cast-3
    func testWaitingTVThatClosesItsAppLeavesTheMacQuiet() async {
        let model = sandbox.makeModel()
        await cast(testChannel("good", server.url("good")), model: model)
        server.setRefuse("bad")
        model.play(testChannel("bad", server.url("bad")))
        let waiting = await waitUntil(10) { model.casting.hasNoVersion }
        XCTAssertTrue(waiting, model.casting.state)
        tv.tell("home")
        let ended = await waitUntil(10) { !model.casting.isActive }
        XCTAssertTrue(ended)
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
    }

    // cast-3
    func testChannelThatFailsOnTheTVMovesToItsNextVersion() async {
        let model = sandbox.makeModel()
        await cast(testChannel("tv", server.url("first"), server.url("second")), model: model)
        XCTAssertEqual(tv.loads, ["first"])
        tv.tell("break-media")
        let moved = await waitUntil(15) { tv.loads == ["first", "second"] && model.casting.state == "playing" }
        XCTAssertTrue(moved, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(macIsQuiet(model))
        XCTAssertEqual(tv.count("client_connected"), 1)
    }

    // cast-3
    func testBlockedChannelGoesToTheTVThroughTheRegionServer() async throws {
        struct Provider: RegionProxyProvider {
            let id = "test"; let displayName = "Test"
            let config: ProxyConfig
            func supportedCountries() async throws -> [String] { ["GB"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? { config }
        }
        let model = sandbox.makeModel()
        await cast(testChannel("good", server.url("good")), model: model)
        model.regionRouter.provider = Provider(config: server.asProxy)
        model.regionRouter.settings = RegionRoutingSettings(activeProviderID: "test", defaultMode: .whenBlocked)
        // Neither version opens from here; one of them opens from the channel's country.
        server.setRefuse("dead")
        server.setRefuse("blocked", exceptViaProxy: true)
        var channel = testChannel("uk", server.url("dead"), server.url("blocked"))
        channel.country = "GB"
        model.play(channel)
        let playing = await waitUntil(20) { tv.count("load_succeeded") == 2 && model.casting.state == "playing" }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(Array(tv.loads.prefix(3)), ["good", "dead", "blocked"])
        XCTAssertEqual(tv.loads.count, 7, "both versions here, then through the Mac, then through the region server")
        XCTAssertTrue(macIsQuiet(model))
    }

    // cast-3: the channel he was just watching on the Mac goes on there when the TV cannot play it.
    func testFirstChannelTheTVCannotPlayGoesOnOnTheMac() async {
        let model = sandbox.makeModel()
        model.play(testChannel("one", URL(string: "http://127.0.0.1:1/live/stream.mpd")!))
        model.casting.cast(to: tv.device)
        let ended = await waitUntil(5) { !model.casting.isActive }
        XCTAssertTrue(ended)
        XCTAssertEqual(model.casting.notice, "This channel has no version a TV can play")
        XCTAssertFalse(macIsQuiet(model))
    }

    // cast-10
    func testNetworkChangeJustBeforeACastStartsNothingOnTheMac() async {
        let model = sandbox.makeModel()
        model.play(testChannel("one", server.url("one")))
        let watching = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(watching, "\(model.playerController.phase)")
        await sandbox.network.push(FakeNetworkPath.wifi)
        await sandbox.network.push(FakeNetworkPath.vpn)
        XCTAssertEqual(sandbox.clock.pending, 1, "the reload for the new network waits")

        model.casting.cast(to: tv.device)
        sandbox.clock.advance(by: 2)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        let playing = await waitUntil(15) { model.casting.state == "playing" }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        // The network changes once more while the TV plays.
        await sandbox.network.push(FakeNetworkPath.wifi)
        sandbox.clock.advance(by: 10)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        XCTAssertEqual(tv.loads, ["one"])
    }

    // cast-10: whatever starts the Mac's second player during a cast, it stays silent.
    func testSecondPlayerStaysMutedDuringACast() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let model = sandbox.makeModel()
        (model.playerController.selfTest, model.muted) = (false, false) // the test video has no sound
        let channel = Channel(id: "tv", name: "Test tv", streams: [
            StreamSource(url: server.fourKURL("tv-4k"), quality: "2160p"), StreamSource(url: server.url("tv-1080"), quality: "1080p")])
        await cast(channel, model: model)
        model.playerController.reload()
        let started = await waitUntil(10) { model.playerController.engineName == "mpv" && model.playerController.isPlaying }
        XCTAssertTrue(started, "\(model.playerController.engineName) \(model.playerController.phase)")
        XCTAssertTrue(model.playerController.isActiveEngineMuted)

        model.casting.stop()
        let back = await waitUntil(10) { model.playerController.engineName == "mpv" && model.playerController.isPlaying }
        XCTAssertTrue(back, "\(model.playerController.phase)")
        XCTAssertFalse(model.playerController.isActiveEngineMuted, "after Stop the Mac has its sound back")
    }

    /// What the card in the player says, read from its picture.
    private func cardText(_ model: AppModel) throws -> String {
        let host = NSHostingView(rootView: CastStatusView(session: model.casting).background(.black).environment(\.colorScheme, .dark))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 100)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let folder = ProcessInfo.processInfo.environment["ANTENNA_CARD_PICTURES"] {
            try bitmap.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("card-\(UUID().uuidString).png"))
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func checkCard(says text: String, _ model: AppModel, line: UInt = #line) throws {
        let card = try cardText(model)
        XCTAssertTrue(card.hasPrefix(text), "the card says: \(card)", line: line)
    }

    // cast-12
    func testCardSaysConnectingUntilTheTVPlays() async throws {
        let model = sandbox.makeModel()
        tv.tell("hold on")
        model.play(testChannel("one", server.url("one")))
        model.casting.cast(to: tv.device)
        try checkCard(says: "Connecting to Antenna Test TV", model)
        // The TV has taken the channel and still fills its buffer: its screen is dark.
        let taken = await waitUntil(15) { tv.count("load_succeeded") == 1 && model.casting.state == "playing" }
        XCTAssertTrue(taken, "\(model.casting.state) \(model.casting.errors)")
        try checkCard(says: "Connecting to Antenna Test TV", model)

        tv.tell("hold off")
        var card = ""
        for _ in 0..<50 where !card.hasPrefix("Playing on") {
            try await Task.sleep(nanoseconds: 100_000_000)
            card = try cardText(model)
        }
        XCTAssertTrue(card.hasPrefix("Playing on Antenna Test TV"), card)
    }

    // cast-12
    func testCardSaysConnectingWhileTheTVDoesNotAnswer() async throws {
        let model = sandbox.makeModel()
        tv.tell("silent on")
        let silent = await waitUntil(5) { tv.count("control") == 1 }
        XCTAssertTrue(silent)
        model.play(testChannel("one", server.url("one")))
        model.casting.cast(to: tv.device)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try checkCard(says: "Connecting to Antenna Test TV", model)
        XCTAssertTrue(model.casting.isActive)
    }

    // cast-12, cast-13: AirPlay follows the same rule. No real route; its player stands in for the TV.
    func testAirPlayCountsAsPlayingOnlyOnceItPlays() async throws {
        let model = sandbox.makeModel()
        model.play(testChannel("air", server.url("air")))
        model.casting.airPlay.onChange?(true, "AirPlay")
        let sent = await waitUntil(10) { model.casting.airPlay.player.currentItem != nil && model.casting.state == "playing" }
        XCTAssertTrue(sent, "\(model.casting.state) \(model.casting.errors)")
        try checkCard(says: "Connecting to AirPlay", model)
        XCTAssertEqual(model.recents, [])

        let player = model.casting.airPlay.player
        player.currentItem?.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil)) // nothing loads for a player without a screen
        player.play()
        let watched = await waitUntil(10) { model.recents == ["air"] }
        XCTAssertTrue(watched, "\(model.recents)")
        try checkCard(says: "Playing on AirPlay", model)
    }

    // cast-13
    func testChannelsWatchedOnTheTVAreRemembered() async {
        let channels = ["one", "two", "three", "four", "bad"].map { testChannel($0, server.url($0)) }
        let model = sandbox.makeModel(channels: channels)
        model.casting.cast(to: tv.device)
        for (index, channel) in channels.prefix(3).enumerated() {
            model.play(channel)
            let playing = await waitUntil(15) { tv.count("load_succeeded") == index + 1 && model.casting.state == "playing" }
            XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        }
        let remembered = await waitUntil(5) { model.recents == ["three", "two", "one"] }
        XCTAssertTrue(remembered, "\(model.recents)")
        XCTAssertEqual(model.popularityHistory.snapshot().count, 3)

        // Only what really played counts: not a channel the TV refuses, not one that is still dark.
        server.setRefuse("bad")
        model.play(channels[4])
        let refused = await waitUntil(15) { model.casting.hasNoVersion }
        XCTAssertTrue(refused, model.casting.state)
        tv.tell("hold on")
        model.play(channels[3])
        let taken = await waitUntil(15) { tv.count("load_succeeded") == 4 && model.casting.state == "playing" }
        XCTAssertTrue(taken, "\(tv.loads) \(model.casting.state)")
        XCTAssertEqual(model.recents, ["three", "two", "one"])
        tv.tell("hold off")
        let shown = await waitUntil(5) { model.recents == ["four", "three", "two", "one"] }
        XCTAssertTrue(shown, "\(model.recents)")

        // He quits during the cast and opens Antenna again.
        model.stopPlayback()
        let next = sandbox.makeModel(channels: channels)
        next.playLaunchChannel()
        XCTAssertEqual(next.current?.id, "four")
    }

    // cast-14
    func testReloadStartsAHangingChannelAgainOnTheTV() async throws {
        let app = try sandbox.launchApp(channels: [testChannel("one", server.url("one"))], start: "one")
        let model = app.model!
        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        tv.tell("stall")
        let stalled = await waitUntil(5) { tv.count("control") == 1 }
        XCTAssertTrue(stalled)

        XCTAssertTrue(try pressCommand("r"))
        let again = await waitUntil(10) { tv.loads == ["one", "one"] && model.casting.playsOnTV }
        XCTAssertTrue(again, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        XCTAssertEqual(tv.count("client_connected"), 1)
    }

    // cast-14
    func testHangingChannelIsReloadedOnceByItself() async throws {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        let shown = await waitUntil(5) { model.casting.playsOnTV }
        XCTAssertTrue(shown)
        let idle = sandbox.clock.pending

        // A short hang is over before the time is up.
        tv.tell("stall")
        let noticed = await waitUntil(5) { sandbox.clock.pending == idle + 1 }
        XCTAssertTrue(noticed, "nothing watches the hanging picture")
        sandbox.clock.advance(by: 15)
        tv.tell("hold off")
        let over = await waitUntil(5) { sandbox.clock.pending == idle }
        XCTAssertTrue(over)
        sandbox.clock.advance(by: 15)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(tv.loads, ["one"])

        // A long one is reloaded; the TV hangs again at once and is left alone from then on.
        tv.tell("hold on")
        tv.tell("stall")
        let hangs = await waitUntil(5) { sandbox.clock.pending == idle + 1 }
        XCTAssertTrue(hangs)
        sandbox.clock.advance(by: 19)
        XCTAssertTrue(model.casting.playsOnTV)
        sandbox.clock.advance(by: 2)
        let again = await waitUntil(10) { tv.count("load_succeeded") == 2 && model.casting.state == "playing" }
        XCTAssertTrue(again, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        try await Task.sleep(nanoseconds: 300_000_000)
        sandbox.clock.advance(by: 60)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(tv.loads, ["one", "one"], "only once by itself")
        XCTAssertTrue(model.casting.isActive)
        XCTAssertTrue(macIsQuiet(model))
    }

    /// Two region servers, both the local one; a failed one goes to the end of the list.
    private final class TwoServers: RegionProxyProvider, @unchecked Sendable {
        let id = "test"; let displayName = "Test"
        private let port: Int
        private let lock = NSLock()
        private var list = ["127.0.0.1", "localhost"]
        private var asked: [String] = []
        init(port: Int) { self.port = port }
        /// The servers handed out, in order.
        var used: [String] { lock.withLock { asked } }
        func supportedCountries() async throws -> [String] { ["GB"] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? {
            lock.withLock { asked.append(list[0]); return ProxyConfig(host: list[0], port: port) }
        }
        func serverFailed(_ server: ProxyConfig, for countryCode: String) {
            lock.withLock { list.removeAll { $0 == server.host }; list.append(server.host) }
        }
    }

    private func routeThroughTwoServers(_ model: AppModel) -> TwoServers {
        let servers = TwoServers(port: server.asProxy.port)
        model.regionRouter.provider = servers
        model.regionRouter.settings = RegionRoutingSettings(activeProviderID: "test", defaultMode: .always)
        return servers
    }

    // RA-4
    func testReloadAndAHangingPictureOnTheTVTakeAnotherRegionServer() async {
        let model = sandbox.makeModel()
        let servers = routeThroughTwoServers(model)
        var channel = testChannel("uk", server.url("uk"))
        channel.country = "GB"
        model.casting.cast(to: tv.device)
        model.play(channel)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(servers.used, ["127.0.0.1"])

        model.casting.reload()
        let reloaded = await waitUntil(15) { tv.count("load_succeeded") == 2 && model.casting.playsOnTV }
        XCTAssertTrue(reloaded, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(servers.used, ["127.0.0.1", "localhost"], "Cmd-R went back to the same server")

        let idle = sandbox.clock.pending
        tv.tell("stall")
        let hangs = await waitUntil(5) { sandbox.clock.pending == idle + 1 }
        XCTAssertTrue(hangs)
        sandbox.clock.advance(by: 21)
        let again = await waitUntil(15) { tv.count("load_succeeded") == 3 && model.casting.playsOnTV }
        XCTAssertTrue(again, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(servers.used, ["127.0.0.1", "localhost", "127.0.0.1"], "the hang went back to the same server")
    }

    // RA-4
    func testVersionThatFailsThroughARegionServerPutsThatServerLast() async {
        let model = sandbox.makeModel()
        let servers = routeThroughTwoServers(model)
        server.setRefuse("bad")
        var channel = testChannel("uk", server.url("bad"), server.url("good"))
        channel.country = "GB"
        model.casting.cast(to: tv.device)
        model.play(channel)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(servers.used, ["127.0.0.1", "localhost"], "refused before it played")

        // One that breaks off after good play starts over with all its versions.
        sandbox.clock.advance(by: PlaybackStateMachine.healthyPlayDuration + 1)
        tv.tell("break-media")
        let again = await waitUntil(15) { tv.count("load_succeeded") == 2 && model.casting.playsOnTV }
        XCTAssertTrue(again, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(servers.used.dropFirst(2).first, "127.0.0.1", "broke off while it played")
    }

    // cast-16
    func testTVThatEndsTheCastLeavesTheMacQuiet() async throws {
        let app = try sandbox.launchApp(channels: [testChannel("one", server.url("one")), testChannel("two", server.url("two"))], start: "one")
        let model = app.model!
        model.casting.cast(to: tv.device)
        let first = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(first, "\(model.casting.state) \(model.casting.errors)")
        model.play(id: "two")
        let second = await waitUntil(15) { tv.loads == ["one", "two"] && model.casting.playsOnTV }
        XCTAssertTrue(second, "\(tv.loads) \(model.casting.state)")

        tv.tell("home")
        let ended = await waitUntil(5) { !model.casting.isActive }
        XCTAssertTrue(ended)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
        try await Task.sleep(nanoseconds: 4_500_000_000)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        try checkCard(says: "Stopped on the TV Play Here", model)

        // Cmd-R brings back the channel he saw on the TV, not the one the Mac played before the cast.
        XCTAssertTrue(try pressCommand("r"))
        XCTAssertEqual(model.playerController.channel?.id, "two")
        XCTAssertNil(model.casting.notice)
        let plays = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(plays, "\(model.playerController.phase)")
    }

    // cast-16
    func testStopOnTheMacStillGoesOnThere() async {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        model.casting.stop()
        XCTAssertNil(model.casting.notice)
        let plays = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(plays, "\(model.playerController.phase)")
    }

    // cast-16
    func testAirPlayTVThatEndsTheCastLeavesTheMacQuiet() async {
        let model = sandbox.makeModel()
        model.play(testChannel("air", server.url("air")))
        model.casting.airPlay.onChange?(true, "AirPlay")
        let sent = await waitUntil(10) { model.casting.state == "playing" }
        XCTAssertTrue(sent, "\(model.casting.state) \(model.casting.errors)")
        model.casting.airPlay.onChange?(false, "AirPlay disconnected")
        XCTAssertFalse(model.casting.isActive)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
    }

    // cast-17
    func testSwitchingWhileTheTVStartsKeepsTheConnection() async throws {
        let model = sandbox.makeModel()
        tv.tell("hold-launch on")
        model.play(testChannel("one", server.url("one")))
        model.casting.cast(to: tv.device)
        let opening = await waitUntil(10) { tv.received("LAUNCH").count == 1 }
        XCTAssertTrue(opening, "\(model.casting.state) \(model.casting.errors)")
        for name in ["two", "three"] {
            model.play(testChannel(name, server.url(name)))
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        tv.tell("hold-launch off")
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.count("client_connected"), 1, "the connection is kept")
        XCTAssertEqual(tv.received("LAUNCH").count, 1, "the TV's player is opened once")
        XCTAssertEqual(tv.received("STOP").count, 0)
        XCTAssertEqual(tv.loads, ["three"], "only the last choice reaches the TV")
    }

    // cast-4
    func testVersionKnownToBeDeadIsNotSentToTheTVFirst() async {
        let versions = [("dead", "1080p"), ("blocked", "1080p"), ("unchecked", "720p"), ("works", "480p")]
            .map { StreamSource(url: server.url($0.0), quality: $0.1) }
        let channel = Channel(id: "tv", name: "Test tv", streams: versions)
        let clock = AppAvailabilityClock()
        let model = sandbox.makeModel(channels: [channel],
            availabilityStore: AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() }))
        let links = versions.map { AvailabilityStream(source: $0) }
        // A mark needs a second failure 30 seconds later.
        for _ in 0..<2 {
            await model.availabilityStore.recordPlayback(links[0], succeeded: false, httpStatus: 404)
            await model.availabilityStore.recordPlayback(links[1], succeeded: false, httpStatus: 403)
            clock.advance(30)
        }
        await model.availabilityStore.recordPlayback(links[3], succeeded: true)
        let known = await waitUntil(5) {
            links.map { model.availability.status(forStreamID: $0.id) } == [.offline, .blocked, .unknown, .ok]
        }
        XCTAssertTrue(known, "\(model.availability.records)")

        for name in ["dead", "blocked", "unchecked", "works"] { server.setRefuse(name) }
        model.play(channel)
        model.casting.cast(to: tv.device)
        let tried = await waitUntil(15) { tv.loads.count >= 4 }
        XCTAssertTrue(tried, "\(tv.loads) \(model.casting.errors)")
        XCTAssertEqual(Array(tv.loads.prefix(4)), ["works", "unchecked", "blocked", "dead"])
    }

    // cast-4
    func testVersionPlayingOnTheMacGoesToTheTV() async throws {
        let channel = Channel(id: "tv", name: "Test tv", streams: [
            StreamSource(url: server.url("here"), quality: "720p"), StreamSource(url: server.url("sharper"), quality: "1080p")])
        let app = try sandbox.launchApp(channels: [channel, testChannel("other", server.url("other"))], start: "tv")
        let model = app.model!
        let watching = await waitUntil(15) { model.playerController.phase == .playing(stream: 0) && model.recents == ["tv"] }
        XCTAssertTrue(watching, "\(model.playerController.phase) \(model.recents)")
        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.loads, ["here"])
    }

    // cast-15
    func testAirPlaySaysWhenTheChannelHasNoVersionForATV() async throws {
        let model = sandbox.makeModel()
        model.play(testChannel("dash", URL(string: "http://127.0.0.1:1/live/stream.mpd")!))
        model.isSelfTest = false // self-tests never open the AirPlay picker; this channel does not get that far
        model.casting.chooseAirPlay(relativeTo: NSView())
        model.isSelfTest = true
        XCTAssertEqual(model.casting.notice, "This channel has no version a TV can play")
        try checkCard(says: "This channel has no version a TV can play", model)
        XCTAssertFalse(macIsQuiet(model), "the channel goes on here")
        let gone = await waitUntil(8) { model.casting.notice == nil }
        XCTAssertTrue(gone)
    }

    // cast-15
    func testAirPlayMessageKeepsPlayHereAfterACastEndedAtTheTV() async throws {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        tv.tell("home")
        let ended = await waitUntil(10) { model.casting.stoppedOnTV }
        XCTAssertTrue(ended)
        try pickAirPlayTV(model)
        sandbox.clock.advance(by: 21)
        XCTAssertEqual(model.casting.notice, "No TVs found")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        let back = await waitUntil(8) { model.casting.notice == "Stopped on the TV" }
        XCTAssertTrue(back, "\(model.casting.notice ?? "no card")")
        XCTAssertTrue(model.casting.stoppedOnTV)
    }

    /// The picker opened and closed again, and no TV has answered yet. Its popover is never shown.
    private func pickAirPlayTV(_ model: AppModel) throws {
        let airPlay = model.casting.airPlay
        airPlay.prepare(stream: StreamSource(url: server.url("air")), title: "Test air")
        let picker = AVRoutePickerView()
        let popover = NSPopover()
        popover.contentViewController = NSViewController()
        popover.contentViewController?.view = picker
        airPlay.pickerPopover = popover
        airPlay.routePickerViewWillBeginPresentingRoutes(picker)
        airPlay.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
    }

    // cast-8
    func testAirPlayKeepsThePictureThatJustConnected() async throws {
        let route = PretendRoute()
        defer { route.remove() }
        let model = sandbox.makeModel()
        let channel = testChannel("air", server.url("air"))
        model.play(channel)
        let airPlay = model.casting.airPlay
        try pickAirPlayTV(model)
        let connected = try XCTUnwrap(airPlay.player.currentItem)
        connected.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil))
        let started = await waitUntil(10) { airPlay.player.timeControlStatus == .playing }
        XCTAssertTrue(started)

        route.set(true, for: airPlay.player)
        let adopted = await waitUntil(10) { model.casting.state == "playing" }
        XCTAssertTrue(adopted, "\(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(airPlay.player.currentItem === connected, "the picture that just connected was replaced")
        let shown = await waitUntil(5) { model.casting.playsOnTV }
        XCTAssertTrue(shown, "it plays already, and the card must say so")

        // Cmd-R starts the same address over.
        model.casting.reload()
        let reloaded = await waitUntil(10) { model.casting.loadedURLs.count == 2 && model.casting.state == "playing" }
        XCTAssertTrue(reloaded, "\(model.casting.loadedURLs)")
        XCTAssertFalse(airPlay.player.currentItem === connected, "Reload kept the old picture")
        XCTAssertEqual(model.casting.loadedURLs, [server.url("air"), server.url("air")].map(\.absoluteString))
    }

    /// AirPlay to a pretend TV that has taken over "Test air"; the sound is on.
    private func airPlayCast(_ model: AppModel, _ route: PretendRoute) async throws {
        model.play(testChannel("air", server.url("air")))
        try pickAirPlayTV(model)
        route.set(true, for: model.casting.airPlay.player)
        let playing = await waitUntil(10) { model.casting.state == "playing" }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        model.casting.airPlay.setAudio(muted: false, volume: 0.5) // the test video has no sound
        XCTAssertFalse(model.casting.airPlay.player.isMuted)
    }

    private func airPlaySwitch(_ model: AppModel, to name: String) async {
        model.muted = false
        model.play(testChannel(name, server.url(name)))
        let sent = await waitUntil(10) {
            model.casting.loadedURLs.last == server.url(name).absoluteString && model.casting.state == "playing"
        }
        XCTAssertTrue(sent, "\(model.casting.loadedURLs) \(model.casting.state) \(model.casting.errors)")
    }

    private func isSilent(_ player: AVPlayer) -> Bool { player.isMuted && player.volume == 0 }

    // cast-8
    func testAirPlayWaitsForTheTVWhenAChannelChangeInterruptsIt() async throws {
        let route = PretendRoute()
        defer { route.remove() }
        let model = sandbox.makeModel()
        try await airPlayCast(model, route)
        let player = model.casting.airPlay.player
        await airPlaySwitch(model, to: "two")
        player.currentItem?.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil))
        route.set(false, for: player)
        XCTAssertTrue(isSilent(player), "the Mac must not take over the sound")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(model.casting.isActive, "Antenna's own channel change ended the cast: \(model.casting.errors)")
        sandbox.clock.advance(by: 4)
        // Its picture starts without the TV; that is neither heard nor counted as playing there.
        let rolls = await waitUntil(10) { player.timeControlStatus == .playing }
        XCTAssertTrue(rolls, "the route comes back only through playback")
        model.casting.setAudio(muted: false, volume: 0.9)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(isSilent(player))
        XCTAssertFalse(model.casting.playsOnTV)
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")

        route.set(true, for: player)
        let heard = await waitUntil(5) { !player.isMuted && player.volume == 0.9 && model.casting.playsOnTV }
        XCTAssertTrue(heard, "muted \(player.isMuted), volume \(player.volume), \(model.casting.state)")
        sandbox.clock.advance(by: 6)
        XCTAssertTrue(model.casting.isActive, "\(model.casting.errors)")

        // Now the picture runs on the TV: a route that ends has another reason.
        route.set(false, for: player)
        XCTAssertTrue(isSilent(player))
        let ended = await waitUntil(3) { !model.casting.isActive }
        XCTAssertTrue(ended)
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
    }

    // cast-8
    func testAirPlayTVThatDoesNotComeBackEndsTheCast() async throws {
        let route = PretendRoute()
        defer { route.remove() }
        let model = sandbox.makeModel()
        try await airPlayCast(model, route)
        let player = model.casting.airPlay.player
        await airPlaySwitch(model, to: "two")
        route.set(false, for: player)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(model.casting.isActive, "no wait for the TV: \(model.casting.errors)")
        sandbox.clock.advance(by: 4)
        XCTAssertTrue(model.casting.isActive)

        // Another channel meanwhile gets the whole wait; the old one does not end it.
        await airPlaySwitch(model, to: "three")
        XCTAssertTrue(isSilent(player))
        sandbox.clock.advance(by: 4)
        XCTAssertTrue(model.casting.isActive, "the wait of the old channel ended the cast")
        sandbox.clock.advance(by: 2)
        XCTAssertFalse(model.casting.isActive)
        XCTAssertEqual(model.casting.notice, "Stopped on the TV")
        XCTAssertTrue(macIsQuiet(model), "\(model.playerController.phase)")
        XCTAssertNil(player.currentItem)
    }

    // cast-8
    func testStoppingWhileAirPlayWaitsLeavesNoTimer() async throws {
        let route = PretendRoute()
        defer { route.remove() }
        let model = sandbox.makeModel()
        try await airPlayCast(model, route)
        await airPlaySwitch(model, to: "two")
        route.set(false, for: model.casting.airPlay.player)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(model.casting.isActive, "no wait for the TV: \(model.casting.errors)")
        XCTAssertGreaterThan(sandbox.clock.pending, 0)
        model.casting.stop(resume: false)
        XCTAssertEqual(sandbox.clock.pending, 0)
        sandbox.clock.advance(by: 6)
        XCTAssertNil(model.casting.notice)
        XCTAssertNil(model.casting.airPlay.player.currentItem)
    }

    // cast-15
    func testAirPlayTVThatDoesNotConnectIsReported() async throws {
        let model = sandbox.makeModel()
        model.play(testChannel("one", server.url("one")))
        let watching = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(watching, "\(model.playerController.phase)")
        try pickAirPlayTV(model)
        sandbox.clock.advance(by: 19)
        XCTAssertNil(model.casting.notice, "the TV still has time")
        sandbox.clock.advance(by: 2)
        XCTAssertEqual(model.casting.notice, "No TVs found")
        try checkCard(says: "No TVs found", model)
        XCTAssertNil(model.casting.airPlay.player.currentItem)
        XCTAssertEqual(model.playerController.phase, .playing(stream: 0), "the channel goes on here")

        // Another TV chosen in time: nothing is reported afterwards.
        try pickAirPlayTV(model)
        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.state == "playing" }
        XCTAssertTrue(playing, "\(model.casting.state) \(model.casting.errors)")
        sandbox.clock.advance(by: 21)
        XCTAssertNil(model.casting.notice)
        XCTAssertTrue(model.casting.isActive)
    }

    /// What the Cast menu lists right now.
    private func menuTitles(_ model: AppModel) -> [String] {
        CastMenuController(session: model.casting).menu().items.map(\.title)
    }

    /// Starts the real search, for a kind of service no TV offers.
    private func searchingModel() -> AppModel {
        let model = sandbox.makeModel()
        model.casting.discovery.serviceType = "_antennatest._tcp"
        model.casting.discover()
        return model
    }

    // cast-11
    func testSearchForTVsEndsWithNoTVsFound() {
        let model = searchingModel()
        sandbox.clock.advance(by: 9)
        XCTAssertTrue(menuTitles(model).contains("Searching for TVs…"), "\(menuTitles(model))")
        sandbox.clock.advance(by: 2)
        XCTAssertTrue(menuTitles(model).contains("No TVs found"), "\(menuTitles(model))")
    }

    // cast-11: -65570 is how macOS refuses the local network.
    func testBlockedSearchSaysSoAndSearchesAgainWhenTheMenuOpens() throws {
        let model = searchingModel()
        let first = try XCTUnwrap(model.casting.discovery.browser)
        model.casting.discovery.handle(.ready)
        model.casting.discovery.handle(.waiting(.dns(-65570)))
        XCTAssertTrue(menuTitles(model).contains("Allow Local Network in System Settings"), "\(menuTitles(model))")
        sandbox.clock.advance(by: 11)
        XCTAssertTrue(menuTitles(model).contains("Allow Local Network in System Settings"), "\(menuTitles(model))")

        let controller = CastMenuController(session: model.casting)
        let menu = controller.menu()
        controller.menuNeedsUpdate(menu)
        XCTAssertFalse(model.casting.discovery.browser === first, "no new search")
        XCTAssertTrue(menu.items.map(\.title).contains("Searching for TVs…"), "\(menu.items.map(\.title))")
    }

    // cast-11
    func testFailedSearchStartsAgainWhenTheMenuOpens() {
        let model = searchingModel()
        model.casting.discovery.handle(.failed(.dns(-65537)))
        XCTAssertNil(model.casting.discovery.browser)
        XCTAssertTrue(menuTitles(model).contains("No TVs found"), "\(menuTitles(model))")
        let controller = CastMenuController(session: model.casting)
        controller.menuNeedsUpdate(controller.menu())
        XCTAssertNotNil(model.casting.discovery.browser, "the search does not start again")
        XCTAssertTrue(menuTitles(model).contains("Searching for TVs…"), "\(menuTitles(model))")
    }

    // cast-21: route detection costs much power, and the system's AirPlay picker searches by itself.
    func testSearchForTVsLeavesAirPlayRouteDetectionOff() {
        let model = sandbox.makeModel()
        model.casting.discovery.serviceType = "_antennatest._tcp"
        model.isSelfTest = false // the app as he runs it
        model.casting.discover()
        model.isSelfTest = true
        let detectors = Mirror(reflecting: model.casting.airPlay).children.compactMap { $0.value as? AVRouteDetector }
        XCTAssertFalse(detectors.contains { $0.isRouteDetectionEnabled }, "AirPlay is searched for all the time")
        XCTAssertNotNil(model.casting.discovery.browser, "the Chromecast search stays")
        XCTAssertTrue(menuTitles(model).contains("AirPlay…"))
        model.casting.airPlay.stop()
        model.casting.shutdown()
    }

    /// The segment formats each LOAD named, audio then video.
    private var formats: [[String?]] {
        tv.received("LOAD").compactMap { $0["media"] as? [String: Any] }
            .map { [$0["hlsSegmentFormat"] as? String, $0["hlsVideoSegmentFormat"] as? String] }
    }

    // cast-9
    func testTVIsToldWhenAChannelComesInMP4Pieces() async {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        XCTAssertEqual(formats, [["fmp4", "fmp4"]])
        // Below a list of qualities, the first of them tells.
        server.setVariants("master", ["low", "high"])
        model.play(testChannel("master", server.url("master")))
        let master = await waitUntil(15) { tv.loads == ["one", "master"] && model.casting.state == "playing" }
        XCTAssertTrue(master, "\(tv.loads) \(model.casting.errors)")
        XCTAssertEqual(formats.last, ["fmp4", "fmp4"])
        // A channel in the older pieces is sent as before.
        server.setUnreachableSegments("old")
        let old = URL(string: server.url("old").absoluteString.replacingOccurrences(of: "index", with: "media"))!
        model.play(testChannel("old", old))
        let sent = await waitUntil(15) { tv.loads.count >= 3 }
        XCTAssertTrue(sent, "\(tv.loads) \(model.casting.errors)")
        XCTAssertEqual(formats.dropFirst(2).first, [nil, nil])
    }

    // cast-9: the look goes the way of the cast, so a channel that wants its headers answers it too.
    func testLookAtTheChannelSendsItsHeaders() async {
        let model = sandbox.makeModel()
        server.setRequiredHeaders("hdr", ["User-Agent": "CustomTV/1.0", "Referer": "https://site.example/"])
        model.play(Channel(id: "hdr", name: "Test hdr", streams: [
            StreamSource(url: server.url("hdr"), userAgent: "CustomTV/1.0", referrer: "https://site.example/")]))
        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.errors)")
        XCTAssertEqual(formats, [["fmp4", "fmp4"], ["fmp4", "fmp4"]], "direct, then through the Mac")
    }

    // cast-9
    func testChannelThatDoesNotAnswerTheLookIsSentAsBefore() async {
        let model = sandbox.makeModel()
        server.setHang("slow", true)
        model.play(testChannel("slow", server.url("slow")))
        let begun = Date()
        model.casting.cast(to: tv.device)
        let looked = await waitUntil(2.5) { server.playlistRequests("slow") >= 1 }
        XCTAssertTrue(looked)
        XCTAssertEqual(tv.loads, [])
        let sent = await waitUntil(10) { tv.loads == ["slow"] }
        XCTAssertTrue(sent, "\(tv.loads) \(model.casting.errors)")
        XCTAssertGreaterThan(Date().timeIntervalSince(begun), 2.5, "nothing waited for the answer")
        XCTAssertEqual(formats, [[nil, nil]])
    }

    // cast-9
    func testSwitchingDuringTheLookSendsNothingForTheOldChannel() async throws {
        let model = sandbox.makeModel()
        await cast(testChannel("one", server.url("one")), model: model)
        server.setHang("slow", true)
        model.play(testChannel("slow", server.url("slow")))
        let looked = await waitUntil(5) { server.playlistRequests("slow") == 1 }
        XCTAssertTrue(looked)
        XCTAssertEqual(tv.loads, ["one"], "the TV was not told before the answer")
        model.play(testChannel("two", server.url("two")))
        let switched = await waitUntil(15) { tv.loads.last == "two" && model.casting.playsOnTV }
        XCTAssertTrue(switched, "\(tv.loads) \(model.casting.errors)")
        try await Task.sleep(nanoseconds: 3_500_000_000)
        XCTAssertEqual(tv.loads, ["one", "two"])
        XCTAssertEqual(server.playlistRequests("slow"), 1)
    }

    private func hasCastSleepAssertion() -> Bool {
        var ref: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&ref) == kIOReturnSuccess,
              let all = ref?.takeRetainedValue() as? [NSNumber: [[String: Any]]],
              let mine = all[NSNumber(value: getpid())] else { return false }
        return mine.contains { ($0["AssertName"] as? String) == "Antenna routed casting" }
    }

    // cast-5
    func testVPNOnTheMacRelaysThroughTheMacWithoutARegionServer() async {
        final class CountingProvider: RegionProxyProvider, @unchecked Sendable {
            let id = "test"; let displayName = "Test"
            let config: ProxyConfig
            private let lock = NSLock()
            private var count = 0
            var proxyRequests: Int { lock.withLock { count } }
            init(config: ProxyConfig) { self.config = config }
            func supportedCountries() async throws -> [String] { ["GB"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? {
                lock.withLock { count += 1 }
                return config
            }
        }
        let model = sandbox.makeModel()
        // Channel opens from the Mac (on a whole-Mac VPN), refused directly on the TV's home line.
        server.setRefuseTV("vpn")
        var vpnChannel = testChannel("vpn", server.url("vpn"))
        vpnChannel.country = "GB"
        model.play(vpnChannel)
        let watching = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(watching, "\(model.playerController.phase)")

        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.loads.count, 2, "direct refused, then through the Mac")
        XCTAssertEqual(tv.loads.first, "vpn")
        XCTAssertTrue(hasCastSleepAssertion(), "the Mac must stay awake while relaying")

        // Switching to a channel the TV opens directly releases the relay and sleep assertion.
        model.play(testChannel("open", server.url("open")))
        let direct = await waitUntil(15) { tv.loads.last == "open" && model.casting.playsOnTV }
        XCTAssertTrue(direct, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertFalse(hasCastSleepAssertion(), "direct play does not keep the Mac awake")

        // With a region provider configured and the Mac's VPN already in the channel's country,
        // it still relays through the Mac without asking the region server.
        let provider = CountingProvider(config: server.asProxy)
        model.regionRouter.provider = provider
        model.regionRouter.country = CurrentCountryProvider(fetcher: { "GB" })
        model.regionRouter.settings = RegionRoutingSettings(activeProviderID: "test", defaultMode: .whenBlocked)
        server.setRefuseTV("uk")
        let uk = Channel(id: "uk", name: "Test uk", country: "GB",
                         streams: [StreamSource(url: server.url("uk"), labels: ["Geo-blocked"])])
        model.play(uk)
        let ukPlaying = await waitUntil(15) { tv.count("load_succeeded") == 3 && model.casting.playsOnTV }
        XCTAssertTrue(ukPlaying, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(provider.proxyRequests, 0, "no region server should be used")
        XCTAssertTrue(hasCastSleepAssertion(), "the Mac must stay awake while relaying")

        model.casting.stop()
        XCTAssertFalse(hasCastSleepAssertion(), "stopping releases the sleep assertion")
    }

    // cast-6
    func testChannelRequiringHeadersRelaysThroughTheMac() async {
        let model = sandbox.makeModel()
        let ua = "CustomTV/1.0"
        let ref = "https://site.example/"
        server.setRequiredHeaders("hdr", ["User-Agent": ua, "Referer": ref])
        let channel = Channel(id: "hdr", name: "Test hdr",
                              streams: [StreamSource(url: server.url("hdr"), userAgent: ua, referrer: ref)])
        model.play(channel)
        let watching = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(watching, "\(model.playerController.phase)")

        model.casting.cast(to: tv.device)
        let playing = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playing, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.loads.count, 2, "direct lacks headers, Mac relay adds them")
        XCTAssertEqual(tv.loads.first, "hdr")
        XCTAssertTrue(hasCastSleepAssertion())
        model.casting.stop()
        XCTAssertFalse(hasCastSleepAssertion())
    }

    // cast-6: Press TV shape (720p with Referer + plain second stream)
    func testChannelWithPlainSecondVersionPlaysDirectlyBeforeUsingMacRelay() async {
        let model = sandbox.makeModel()
        let ref = "https://odysee.example/"
        server.setRequiredHeaders("press-ref", ["Referer": ref])
        let channel = Channel(id: "press", name: "Test press", streams: [
            StreamSource(url: server.url("press-ref"), referrer: ref, quality: "720p"),
            StreamSource(url: server.url("press-open")),
        ])
        model.play(channel)
        model.casting.cast(to: tv.device)
        let direct = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(direct, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.loads, ["press-ref", "press-open"])
        XCTAssertFalse(hasCastSleepAssertion(), "the plain version plays directly without relaying")

        // When the plain version is also refused, the Referer version plays through the Mac relay.
        server.setRefuse("press-open")
        model.casting.reload()
        let relayed = await waitUntil(15) { tv.count("load_succeeded") == 2 && model.casting.playsOnTV }
        XCTAssertTrue(relayed, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(hasCastSleepAssertion())
        model.casting.stop()
        XCTAssertFalse(hasCastSleepAssertion())
    }

    // cast-6: AirPlay sends Referer and falls back to the Mac relay when the TV fails direct playback.
    func testAirPlaySendsRefererAndFallsBackToMacRelay() async throws {
        let model = sandbox.makeModel()
        let ref = "https://odysee.example/"
        let ua = "CustomAirPlay/1.0"
        server.setRequiredHeaders("air-ref", ["Referer": ref, "User-Agent": ua])
        let stream = StreamSource(url: server.url("air-ref"), userAgent: ua, referrer: ref)
        let channel = Channel(id: "air-ref", name: "Test air-ref", streams: [stream])

        // 1. Direct prepare (picker preroll) sends Referer as well as User-Agent.
        let airPlay = model.casting.airPlay
        airPlay.prepare(stream: stream, title: channel.name)
        airPlay.player.currentItem?.add(AVPlayerItemVideoOutput(pixelBufferAttributes: nil))
        airPlay.player.play()
        let prerolled = await waitUntil(10) { airPlay.player.timeControlStatus == .playing }
        XCTAssertTrue(prerolled, "AirPlay preroll failed: \(airPlay.player.currentItem?.error?.localizedDescription ?? "none")")
        airPlay.stop()

        // 2. Active AirPlay route: when the TV fails the direct URL, it falls back to the Mac relay with headers.
        model.play(channel)
        airPlay.onChange?(true, "AirPlay")
        let firstSent = await waitUntil(10) { model.casting.loadedURLs.count == 1 && airPlay.player.currentItem != nil }
        XCTAssertTrue(firstSent, "\(model.casting.loadedURLs) \(model.casting.errors)")
        let failedItem = try XCTUnwrap(airPlay.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: failedItem,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: NSURLErrorDomain, code: NSURLErrorNoPermissionsToReadFile)])

        let fellBack = await waitUntil(10) { model.casting.loadedURLs.count == 2 && model.casting.isActive }
        XCTAssertTrue(fellBack, "active=\(model.casting.isActive), urls=\(model.casting.loadedURLs), errors=\(model.casting.errors)")
        let relayURL = try XCTUnwrap(model.casting.loadedURLs.last.flatMap(URL.init(string:)))
        XCTAssertNotEqual(relayURL, stream.url)
        XCTAssertTrue(hasCastSleepAssertion())
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(from: relayURL)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        model.casting.stop()
        XCTAssertFalse(hasCastSleepAssertion())
    }

    // cast-7
    func testChannelWithoutCORSRelaysThroughTheMac() async {
        let model = sandbox.makeModel()
        tv.tell("cors on")
        let armed = await waitUntil(5) { tv.count("control") == 1 }
        XCTAssertTrue(armed)

        // Missing Access-Control-Allow-Origin fails direct and plays through the Mac relay.
        model.play(testChannel("no-cors", server.url("no-cors")))
        model.casting.cast(to: tv.device)
        let playedNoCORS = await waitUntil(15) { model.casting.playsOnTV }
        XCTAssertTrue(playedNoCORS, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertEqual(tv.loads.count, 2)
        XCTAssertEqual(tv.loads.first, "no-cors")
        XCTAssertTrue(hasCastSleepAssertion())

        // Mismatching Access-Control-Allow-Origin fails direct and plays through the Mac relay.
        server.setCORS("wrong-cors", "http://pluto.tv")
        model.play(testChannel("wrong-cors", server.url("wrong-cors")))
        let playedWrongCORS = await waitUntil(15) { tv.count("load_succeeded") == 2 && model.casting.playsOnTV }
        XCTAssertTrue(playedWrongCORS, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertTrue(hasCastSleepAssertion())

        // Open CORS plays directly without keeping the Mac awake.
        server.setCORS("open-cors", "*")
        model.play(testChannel("open-cors", server.url("open-cors")))
        let playedOpen = await waitUntil(15) { tv.loads.last == "open-cors" && model.casting.playsOnTV }
        XCTAssertTrue(playedOpen, "\(tv.loads) \(model.casting.state) \(model.casting.errors)")
        XCTAssertFalse(hasCastSleepAssertion())
    }
}
