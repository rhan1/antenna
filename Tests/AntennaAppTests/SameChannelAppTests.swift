import AntennaCore
import XCTest
@testable import Antenna

// bar-6
@MainActor
final class SameChannelAppTests: XCTestCase {
    func testChoosingTheWatchedChannelDoesNotRestartIt() async throws {
        let sandbox = try AppSandbox()
        let server = try await LoopbackHLS.start()
        defer { sandbox.close(); server.stop() }
        let channel = testChannel("news", server.url("news"))
        let model = sandbox.makeModel(channels: [channel])
        let player = model.playerController
        model.togglePinned("news")
        model.play(channel)
        XCTAssertEqual(player.playSessionCount, 1)
        model.playPinned(0) // still loading
        XCTAssertEqual(player.playSessionCount, 1, "a loading channel started over")
        let started = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")
        let item = player.player.currentItem
        model.playPinned(0)
        model.play(channel)
        XCTAssertEqual(player.playSessionCount, 1, "the playing channel started over")
        XCTAssertTrue(player.player.currentItem === item)

        // A changed routing choice still reloads it.
        model.setRoutingOverride(.always, channelID: "news")
        XCTAssertEqual(player.playSessionCount, 2)

        // Stopped: choosing it starts it again.
        model.stopPlayback()
        model.playPinned(0)
        XCTAssertEqual(player.playSessionCount, 3)
    }

    func testChoosingADeadChannelAgainRetriesIt() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let channel = testChannel("news", deadURL)
        let model = sandbox.makeModel(channels: [channel])
        let player = model.playerController
        model.play(channel)
        let dead = await waitUntil {
            if player.isUnavailable { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(dead, "phase \(player.phase)")
        let before = player.playSessionCount
        model.play(channel)
        XCTAssertEqual(player.playSessionCount, before + 1)
    }
}
