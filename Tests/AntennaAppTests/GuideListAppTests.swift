import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// The real AppModel, GuideModel and guide window: what stays where while the list changes.
@MainActor
final class GuideListAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private let channels = (0..<60).map { testChannel(String(format: "ch%02d", $0), deadURL) }

    private func openGuide(_ model: AppModel) async -> (GuideModel, GuideWindowController) {
        let guide = GuideModel(app: model, dataDir: sandbox.folder, offline: true, guideStore: nil)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.setContentSize(GuideWindowController.defaultSize)
        await settle()
        return (guide, controller)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    private func firstVisible(_ guide: GuideModel, _ grid: GuideGridView) -> String {
        guide.rows[Int(grid.offset.y / GuideGridView.rowHeight)].id
    }

    private func watch(_ channel: Channel, in model: AppModel) {
        model.playerController.onPlaybackObservation?(channel.streams[0], true, false, nil)
    }

    func testPlayedChannelStaysPutUntilTheGuideOpensAgain() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let grid = controller.grid
        grid.scrollToRow(20)
        grid.activateRow(23)
        let offset = grid.offset
        watch(channels[23], in: model)
        XCTAssertEqual(model.recents.first, "ch23", "the watch was not recorded")
        await settle()
        guide.recompute()
        await settle()
        XCTAssertEqual(guide.rows.firstIndex { $0.id == "ch23" }, 23, "the played channel moved")
        XCTAssertEqual(grid.offset, offset)

        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125))
        grid.keyDown(with: down)
        XCTAssertEqual(guide.selectedRowID, "ch24", "Down left the clicked place")

        controller.hideSilently()
        controller.show(activate: false)
        await settle()
        XCTAssertEqual(guide.rows.first?.id, "ch23", "the next opening did not take the new order")
    }

    func testAFilterChangeTakesTheNewOrder() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        model.play(channels[30])
        watch(channels[30], in: model)
        await settle()
        guide.filter.searchText = "test"
        await settle()
        XCTAssertEqual(guide.rows.first?.id, "ch30")
    }

    func testRowsThatVanishKeepTheFirstVisibleRowInPlace() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let grid = controller.grid
        grid.setOffset(CGPoint(x: 0, y: 20 * GuideGridView.rowHeight + 13))
        await settle()
        model.setCatalogForTesting(Catalog(channels: Array(channels.dropFirst(10))))
        let shrunk = await waitUntil(5) { guide.rows.count == 50 }
        XCTAssertTrue(shrunk)
        await settle()
        XCTAssertEqual(firstVisible(guide, grid), "ch20", "the list jumped under the reader")
        XCTAssertEqual(grid.offset.y, 10 * GuideGridView.rowHeight + 13)
    }

    func testSearchAndFilterStartAtTheTop() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let grid = controller.grid
        grid.scrollToRow(40)
        await settle()
        guide.filter.searchText = "test"
        await settle()
        XCTAssertEqual(grid.offset.y, 0, "search opened in the middle of its results")

        grid.scrollToRow(40)
        await settle()
        guide.filter.hasGuideOnly = false
        guide.filter.searchText = "test ch"
        await settle()
        XCTAssertEqual(grid.offset.y, 0)
    }
}
