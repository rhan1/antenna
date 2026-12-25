import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-1
@MainActor
final class FullScreenSearchAppTests: XCTestCase {
    func testQuickSwitchOpensAboveTheFullScreenPicture() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })

        app.togglePlayerFullScreen(nil)
        app.openQuickSwitch(nil)
        let search = try XCTUnwrap(app.quickSwitchController)
        defer { search.close() }
        XCTAssertTrue(search.isOpen)
        XCTAssertGreaterThan(search.panelLevelRawValue, window.level.rawValue, "the search box is behind the picture")

        search.close()
        app.togglePlayerFullScreen(nil)
        app.openQuickSwitch(nil)
        XCTAssertEqual(search.panelLevelRawValue, NSWindow.Level.floating.rawValue, "the small player keeps the usual layer")
    }
}
