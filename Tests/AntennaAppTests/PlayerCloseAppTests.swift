import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-2
@MainActor
final class PlayerCloseAppTests: XCTestCase {
    func testCommandWClosesThePlayerAndAChannelBringsItBack() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL), testChannel("music", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app } as? PlayerWindow)
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "Window" })
        let close = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "w" })
        let minimize = try XCTUnwrap(menu.items.first { $0.keyEquivalent == "m" })

        // A window that refuses the command beeps when it is sent one, so ask first.
        let closes = window.validateMenuItem(close), minimizes = window.validateMenuItem(minimize)
        XCTAssertTrue(closes, "Cmd-W is greyed out on the player")
        XCTAssertTrue(minimizes, "Cmd-M is greyed out on the player")
        guard closes, minimizes else { return }

        var minimized = 0
        window.miniaturizeWindow = { _ in minimized += 1 }
        window.performMiniaturize(minimize)
        XCTAssertEqual(minimized, 1)

        window.performClose(close)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(sandbox.isPlaying(app.model), "a closed player makes no sound")

        app.model.play(id: "music")
        let back = await waitUntil(5) { window.isVisible }
        XCTAssertTrue(back, "a channel was started and its window stayed closed")
    }

    // RB-8
    func testReloadBringsAClosedPlayerBack() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app } as? PlayerWindow)
        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(sandbox.isPlaying(app.model))

        app.reloadChannel(nil)
        XCTAssertTrue(sandbox.isPlaying(app.model))
        XCTAssertTrue(window.isVisible, "the channel plays and its window stayed closed")

        app.openGuide(nil)
        XCTAssertFalse(window.isVisible)
        app.reloadChannel(nil)
        XCTAssertFalse(window.isVisible, "the guide shows the picture, the small window stays away")
        app.popOutPlayer()
    }
}

private extension AppSandbox {
    func isPlaying(_ model: AppModel) -> Bool { model.playerController.hasActivePlayback }
}
