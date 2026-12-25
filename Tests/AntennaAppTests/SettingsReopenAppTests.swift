import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-15
@MainActor
final class SettingsReopenAppTests: XCTestCase {
    func testAskingForSettingsAgainKeepsWhatWasTyped() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        app.showSettings(nil)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "Settings" && !before.contains(ObjectIdentifier($0)) })
        defer { window.close() }
        let settings = try XCTUnwrap(window.windowController as? SettingsWindowController)
        settings.model.nordUsername = "fake-user"
        settings.model.nordPassword = "fake-password"

        app.showSettings(nil)
        XCTAssertEqual(settings.model.nordUsername, "fake-user")
        XCTAssertEqual(settings.model.nordPassword, "fake-password")

        window.close()
        app.showSettings(nil)
        XCTAssertEqual(settings.model.nordUsername, "", "a fresh opening starts empty")
        XCTAssertEqual(settings.model.nordPassword, "")
    }
}
