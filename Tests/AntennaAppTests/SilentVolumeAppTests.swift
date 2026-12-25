import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-12
@MainActor
final class SilentVolumeAppTests: XCTestCase {
    func testVolumeZeroShowsTheCrossAndAClickTurnsSoundFullyOn() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let model = sandbox.makeModel()
        model.muted = false // the player of a test never loads anything, so nothing can be heard
        let root = PlayerRootView(model: model)
        root.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        root.layoutSubtreeIfNeeded()
        let button = try XCTUnwrap(root.subviews.compactMap { $0 as? MuteButtonView }.first)
        XCTAssertFalse(button.muted)

        for _ in 0..<25 { model.nudgeVolume(-0.05) }
        XCTAssertEqual(model.volume, 0)
        let crossed = await waitUntil(5) { button.muted && root.muteVisible }
        XCTAssertTrue(crossed, "volume zero: crossed \(button.muted), visible \(root.muteVisible)")

        button.onToggle()
        XCTAssertEqual(model.volume, 1)
        XCTAssertFalse(model.muted)
        let normal = await waitUntil(5) { !button.muted && !root.muteVisible }
        XCTAssertTrue(normal)

        // Above zero the button mutes and unmutes as before, keeping the volume.
        model.nudgeVolume(-0.5)
        button.onToggle()
        XCTAssertTrue(model.muted)
        button.onToggle()
        XCTAssertFalse(model.muted)
        XCTAssertEqual(model.volume, 0.5)
    }
}
