import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-7
@MainActor
final class SettingsOverFullScreenAppTests: XCTestCase {
    func testSettingsOnTheSameScreenLeavesFullScreenFirst() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let fullScreen = try XCTUnwrap(app.fullScreenController)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        app.showSettings(nil)
        let settings = try XCTUnwrap(NSApp.windows.first { $0.title == "Settings" && !before.contains(ObjectIdentifier($0)) })
        defer { settings.close() }
        let home = settings.frame.origin

        // On another screen: full screen stays.
        settings.setFrameOrigin(NSPoint(x: Offscreen.virtualScreen.minX - 3000, y: 0))
        app.togglePlayerFullScreen(nil)
        defer { fullScreen.exit() }
        app.showSettings(nil)
        XCTAssertTrue(fullScreen.isFullScreen, "Settings on another screen ended full screen")

        settings.setFrameOrigin(home)
        app.showSettings(nil)
        XCTAssertFalse(fullScreen.isFullScreen, "Settings opened behind the full-screen picture")
        XCTAssertTrue(settings.isVisible)
    }
}
