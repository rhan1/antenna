import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// Clicks and drags on the rows of the real guide, and the Cast button in its header.
@MainActor
final class GuideClickAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private let channels = (0..<6).map { testChannel("ch\($0)", deadURL) }

    private func openGuide(_ model: AppModel) async -> (GuideModel, GuideWindowController) {
        let guide = GuideModel(app: model, dataDir: sandbox.folder, offline: true, guideStore: nil)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.setContentSize(GuideWindowController.defaultSize)
        await settle()
        return (guide, controller)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 600_000_000) }

    /// One mouse event on the channel name of row `row`, `down` points below its middle.
    private func mouse(_ type: NSEvent.EventType, _ grid: GuideGridView, row: Int, down: CGFloat = 0) throws -> NSEvent {
        let point = NSPoint(x: 120, y: GuideGridView.headerHeight + (CGFloat(row) + 0.5) * GuideGridView.rowHeight + down - grid.offset.y)
        return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: grid.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: grid.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    private func click(_ grid: GuideGridView, row: Int) throws {
        grid.mouseDown(with: try mouse(.leftMouseDown, grid, row: row))
        grid.mouseUp(with: try mouse(.leftMouseUp, grid, row: row))
    }

    func testClickingAFailedChannelTriesItAgain() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (_, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        try click(controller.grid, row: 2)
        XCTAssertEqual(model.current?.id, "ch2")
        let failed = await waitUntil(60) {
            if model.playerController.isUnavailable { return true }
            self.sandbox.clock.advance(by: 1)
            return false
        }
        XCTAssertTrue(failed, "the dead channel never said it is unavailable")
        let sessions = model.playerController.playSessionCount
        try click(controller.grid, row: 2)
        XCTAssertEqual(model.playerController.playSessionCount, sessions + 1, "the click did not try again")
        try click(controller.grid, row: 2)
        XCTAssertEqual(model.playerController.playSessionCount, sessions + 1, "a click restarted a channel that is starting")
    }

    func testDraggingAFavoriteMovesItWithoutPlayingIt() async throws {
        let model = sandbox.makeModel(channels: channels)
        for id in ["ch0", "ch1", "ch2"] { model.toggleFavorite(id) }
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        guide.filter.favoritesOnly = true
        await settle()
        XCTAssertEqual(guide.rows.map(\.id), ["ch0", "ch1", "ch2"])
        let grid = controller.grid
        model.play(channels[0])

        grid.mouseDown(with: try mouse(.leftMouseDown, grid, row: 2))
        XCTAssertEqual(model.current?.id, "ch0", "the press alone switched the channel")
        grid.mouseDragged(with: try mouse(.leftMouseDragged, grid, row: 0, down: -20))
        grid.mouseUp(with: try mouse(.leftMouseUp, grid, row: 0, down: -20))
        XCTAssertEqual(model.favorites.filter { $0.hasPrefix("ch") }, ["ch2", "ch0", "ch1"])
        XCTAssertEqual(model.current?.id, "ch0", "the drag switched the channel")
        await settle()

        grid.mouseDown(with: try mouse(.leftMouseDown, grid, row: 2))
        XCTAssertEqual(model.current?.id, "ch0", "the channel started before the button was released")
        grid.mouseUp(with: try mouse(.leftMouseUp, grid, row: 2))
        XCTAssertEqual(model.current?.id, "ch1", "a plain click no longer plays")
        XCTAssertEqual(guide.selectedRowID, "ch1")
    }

    private func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }

    func testTheCastButtonHasItsNeighborsLabelAndIsAsWideAsIt() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (_, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        model.play(channels[0])
        await settle()
        let content = try XCTUnwrap(controller.grid.window?.contentView)
        let cast = try XCTUnwrap(buttons(in: content).first { $0.accessibilityLabel() == "Cast to a TV" })
        // 75 pt in the approved picture: 10 pt padding, the icon, the word at 13 pt medium, 10 pt padding.
        XCTAssertEqual(cast.frame.width, 75, accuracy: 1, "the box is not sized by its content")
        XCTAssertEqual(cast.frame.height, 26, accuracy: 1)
        XCTAssertEqual(cast.title, "", "the system button still draws its own word")
        XCTAssertLessThanOrEqual(cast.image?.size.width ?? 0, 1, "the system button still draws its own icon")
        let edge = content.convert(NSPoint(x: cast.bounds.maxX - 3, y: cast.bounds.midY), from: cast)
        XCTAssertIdentical(content.hitTest(content.superview?.convert(edge, from: content) ?? edge), cast, "the box does not take the click")
        if let out = ProcessInfo.processInfo.environment["PROBE_PNG"], let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        }
    }
}
