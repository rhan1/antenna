import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// Cmd-F opens the guide with focus in the search box and keeps focus there when pressed again.
@MainActor
final class GuideSearchShortcutAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func type(_ text: String, into window: NSWindow) throws {
        for character in text {
            let s = String(character)
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil,
                characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0))
            window.sendEvent(event)
        }
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    func testCommandFFocusesTheSearchBoxWhenOpeningAndWhileOpen() async throws {
        let channels = [
            Channel(id: "bbc", name: "BBC News", streams: [StreamSource(url: deadURL)]),
            Channel(id: "cnn", name: "CNN International", streams: [StreamSource(url: deadURL)]),
        ]
        let app = try sandbox.launchApp(channels: channels, start: "bbc")
        defer { app.popOutPlayer() }

        // Closed guide -> Cmd-F opens the guide and puts the cursor in the search box.
        XCTAssertTrue(try pressCommand("f"))
        let guideController = try XCTUnwrap(app.guideController)
        XCTAssertTrue(guideController.isOpen)
        await settle()

        try type("cnn", into: guideController.window)
        await settle()
        XCTAssertEqual(guideController.guide.filter.searchText, "cnn", "typing after Cmd-F did not enter the search box")
        XCTAssertEqual(guideController.guide.rows.map(\.id), ["cnn"])

        // Pressing Cmd-F again while already in the search box keeps focus in the search box.
        XCTAssertTrue(try pressCommand("f"))
        await settle()
        XCTAssertFalse(guideController.window.firstResponder === guideController.grid, "Cmd-F moved focus back to the grid")
        try type("bbc", into: guideController.window)
        await settle()
        XCTAssertEqual(guideController.guide.filter.searchText, "bbc", "Cmd-F did not keep focus in the search box")
        XCTAssertEqual(guideController.guide.rows.map(\.id), ["bbc"])

        // Clicking back to the grid and pressing Cmd-F returns focus to the search box.
        guideController.window.makeFirstResponder(guideController.grid)
        XCTAssertTrue(guideController.window.firstResponder === guideController.grid)
        XCTAssertTrue(try pressCommand("f"))
        await settle()
        try type("cnn", into: guideController.window)
        await settle()
        XCTAssertEqual(guideController.guide.filter.searchText, "cnn", "Cmd-F from the grid did not focus the search box")

        // Closing and reopening with Cmd-G still gives keyboard focus to the grid.
        app.popOutPlayer()
        XCTAssertFalse(guideController.isOpen)
        XCTAssertTrue(try pressCommand("g"))
        await settle()
        XCTAssertTrue(guideController.isOpen)
        XCTAssertTrue(guideController.window.firstResponder === guideController.grid, "Cmd-G should keep focus on the grid")
    }
}
