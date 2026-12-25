import AntennaCore
import XCTest
@testable import Antenna

// bar-18
@MainActor
final class VanishedPinAppTests: XCTestCase {
    func testAVanishedPinGivesWayBeforeALiveOne() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "b", "gone", "c"]
        let model = sandbox.makeModel(channels: ["a", "b", "c", "d"].map { testChannel($0, deadURL) })
        model.togglePinned("d")
        XCTAssertEqual(model.pinned, ["a", "b", "c", "d"])
        XCTAssertEqual(Preferences(defaults: sandbox.defaults).pinned, ["a", "b", "c", "d"])
    }

    func testPinsStayWhileTheChannelListIsNotThereYet() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "b", "c", "d"]
        let model = sandbox.makeModel(channels: Seed.channels)
        model.togglePinned(Seed.channels[0].id)
        XCTAssertEqual(model.pinned, ["b", "c", "d", Seed.channels[0].id])
    }

    func testAVanishedPinStaysWhileThereIsRoom() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "gone"]
        let model = sandbox.makeModel(channels: ["a", "d"].map { testChannel($0, deadURL) })
        model.togglePinned("d")
        XCTAssertEqual(model.pinned, ["a", "gone", "d"])
    }
}
