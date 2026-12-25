import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-3
@MainActor
final class FullScreenSwitchAppTests: XCTestCase {
    func testPictureStepsBackOnlyForAnAppOnItsScreen() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })
        let fullScreen = try XCTUnwrap(app.fullScreenController)
        let other = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        app.togglePlayerFullScreen(nil)
        defer { fullScreen.exit() }
        let raised = window.level
        XCTAssertGreaterThan(raised.rawValue, NSWindow.Level.mainMenu.rawValue)
        let screen = ScreenGeometry.topLeftRect(fromAppKit: window.frame)

        func switchTo(_ running: NSRunningApplication) async {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: running])
            await Task { @MainActor in }.value
        }

        fullScreen.windowsOfApp = { _ in [screen.offsetBy(dx: screen.width, dy: 0)] }
        await switchTo(other)
        XCTAssertEqual(window.level, raised, "work on the other screen leaves the picture untouched")

        fullScreen.windowsOfApp = { _ in [screen.insetBy(dx: 100, dy: 100)] }
        await switchTo(other)
        XCTAssertEqual(window.level, .normal, "the picture still covers the app on its screen")

        fullScreen.windowsOfApp = { _ in [screen.offsetBy(dx: screen.width, dy: 0)] }
        await switchTo(other)
        XCTAssertEqual(window.level, .normal, "the first app's window is still there")

        await switchTo(.current)
        XCTAssertEqual(window.level, raised, "back in Antenna the picture covers the screen again")
    }
}
