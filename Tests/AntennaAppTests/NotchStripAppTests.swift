import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-11
@MainActor
final class NotchStripAppTests: XCTestCase {
    func testBarStaysWithThePointerBesideTheNotch() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let root = PlayerRootView(model: sandbox.makeModel())
        root.frame = NSRect(x: 0, y: 0, width: 1800, height: 1169)
        root.fullScreenSafeInsets = NSEdgeInsets(top: 38, left: 0, bottom: 0, right: 0)
        root.isPlayerFullScreen = true
        root.layoutSubtreeIfNeeded()

        root.simulatedPointer = CGPoint(x: 200, y: 50)
        XCTAssertTrue(root.barVisible)
        root.simulatedPointer = CGPoint(x: 200, y: 0)
        XCTAssertTrue(root.barVisible, "the bar fades with the pointer at the very top")
        root.simulatedPointer = CGPoint(x: 200, y: 600)
        XCTAssertFalse(root.barVisible)
    }
}
