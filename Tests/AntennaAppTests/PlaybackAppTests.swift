import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// The first checks of the app itself: switching, network changes, pins and recents through its own objects.
@MainActor
final class PlaybackAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
    }

    override func tearDown() async throws {
        sandbox?.close()
        server?.stop()
        sandbox = nil
        server = nil
    }

    func testDeadAddressMovesToTheNext() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("news", deadURL, server.url("second")))
        let moved = await waitUntil {
            if player.phase == .playing(stream: 1) { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(moved, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.errors.filter { $0.hasPrefix("stream 0 ") }.count, PlaybackStateMachine.maxRetries + 1,
                       "the dead address gets its retries first: \(player.errors)")
        XCTAssertFalse(player.errors.contains { $0.hasPrefix("stream 1") }, "the next address plays at the first try: \(player.errors)")
        XCTAssertGreaterThan(server.playlistRequests("second"), 0)
        XCTAssertFalse(player.everUnavailable)
    }

    func testNetworkChangeReloadsOnce() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("news", server.url("news")))
        let started = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(sandbox.clock.pending, 0, "the first report is only the starting point")

        // A VPN switch reports several changes in a row.
        for change in [FakeNetworkPath.down, FakeNetworkPath.vpn, FakeNetworkPath.wifi, FakeNetworkPath.vpn] {
            await sandbox.network.push(change)
        }
        XCTAssertEqual(sandbox.clock.pending, 1)
        XCTAssertEqual(player.playSessionCount, 1, "nothing reloads before the network has settled")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)

        let again = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(again, "phase \(player.phase), errors \(player.errors)")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)
        XCTAssertEqual(sandbox.clock.pending, 0)
        XCTAssertEqual(model.current?.id, "news")
    }

    func testCommandOneToFourPlayThePins() async throws {
        let pins = ["p1", "p2", "p3", "p4"]
        let channels = (["start"] + pins).map { testChannel($0, server.url($0)) }
        let app = try sandbox.launchApp(channels: channels, start: "start", pins: pins)
        let model = try XCTUnwrap(app.model)
        XCTAssertEqual(model.current?.id, "start")
        XCTAssertTrue(model.playerController.player.isMuted)
        let shown = NSApp.windows.filter(\.isVisible).map(\.frame)
        XCTAssertFalse(shown.contains { OffscreenGeometry.intersectsAny($0, screens: NSScreen.screens.map(\.frame)) })

        for number in [3, 1, 4, 2] {
            XCTAssertTrue(try pressCommand("\(number)"), "Cmd-\(number) is not in the menu")
            XCTAssertEqual(model.current?.id, "p\(number)")
            let plays = await waitUntil { model.playerController.phase == .playing(stream: 0) }
            XCTAssertTrue(plays, "Cmd-\(number): \(model.playerController.phase), \(model.playerController.errors)")
            XCTAssertGreaterThan(server.playlistRequests("p\(number)"), 0)
        }
        XCTAssertEqual(model.pinned, pins)
    }

    func testPlayedChannelLandsInRecentsOnce() async throws {
        let channels = [testChannel("dead", deadURL), testChannel("news", server.url("news")), testChannel("music", server.url("music"))]
        let app = try sandbox.launchApp(channels: channels, start: "dead")
        let model = try XCTUnwrap(app.model)
        // The app's own window pulls the pictures: a channel counts as played with its first picture.
        func watch(_ id: String) async {
            model.play(id: id)
            let seen = await waitUntil { model.recents.first == id }
            XCTAssertTrue(seen, "\(id): \(model.playerController.phase), \(model.playerController.errors)")
        }
        await watch("news")
        XCTAssertEqual(model.recents, ["news"], "a channel that never played does not count")

        model.playerController.lastFrameSize = .zero
        app.reloadChannel(nil)
        let reloaded = await waitUntil { model.playerController.playSessionCount == 3 && model.playerController.lastFrameSize != .zero }
        XCTAssertTrue(reloaded, "phase \(model.playerController.phase), errors \(model.playerController.errors)")
        XCTAssertEqual(model.recents, ["news"])
        XCTAssertEqual(try XCTUnwrap(model.popularityHistory.snapshot()["news"]).count, 1, accuracy: 0.01, "a reload is not a second watch")

        await watch("music")
        await watch("news")
        XCTAssertEqual(model.recents, ["news", "music"])
        XCTAssertEqual(model.prefs.recents, ["news", "music"])
        XCTAssertEqual(model.prefs.lastChannelID, "news")
    }
}
