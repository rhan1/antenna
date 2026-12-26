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

    // RB-9
    func testPictureStepsBackWhenTheAppInFrontOpensAWindowLater() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })
        let fullScreen = try XCTUnwrap(app.fullScreenController)
        let clock = sandbox.clock
        fullScreen.runLater = { clock.schedule(after: $0, $1) }
        let other = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        app.togglePlayerFullScreen(nil)
        defer { fullScreen.exit() }
        let raised = window.level
        let screen = ScreenGeometry.topLeftRect(fromAppKit: window.frame)
        func switchTo(_ running: NSRunningApplication) async {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: NSWorkspace.shared,
                                                       userInfo: [NSWorkspace.applicationUserInfoKey: running])
            await Task { @MainActor in }.value
        }

        fullScreen.windowsOfApp = { _ in [] }
        await switchTo(other)
        XCTAssertEqual(window.level, raised)
        for _ in 0..<3 {
            clock.advance(by: 1)
            let looksAgain = await waitUntil(2) { clock.pending == 1 }
            XCTAssertTrue(looksAgain, "nobody looks again while the app in front has no window")
        }
        fullScreen.windowsOfApp = { _ in [screen.insetBy(dx: 100, dy: 100)] }
        clock.advance(by: 1)
        let lowered = await waitUntil(2) { window.level == .normal }
        XCTAssertTrue(lowered, "the picture covers the window that was opened after the switch")
        XCTAssertEqual(clock.pending, 0, "still looking although the picture stepped back")

        await switchTo(.current)
        XCTAssertEqual(window.level, raised)
        XCTAssertEqual(clock.pending, 0, "looking while Antenna is in front")

        fullScreen.windowsOfApp = { _ in [] }
        await switchTo(other)
        fullScreen.windowsOfApp = { _ in [screen] }
        clock.advance(by: 1)
        await switchTo(.current)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(window.level, raised, "a late answer lowered the picture after the return to Antenna")

        fullScreen.windowsOfApp = { _ in [] }
        await switchTo(other)
        fullScreen.exit()
        XCTAssertEqual(clock.pending, 0, "still looking after full screen ended")
    }
}
