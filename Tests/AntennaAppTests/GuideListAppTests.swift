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
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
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

    // RB-7
    func testAClosedGuideWaitsWithNewFavoritesAndANewList() async throws {
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        controller.hideSilently()
        await settle()
        let before = guide.revision
        var lookups = 0
        let watching = guide.$index.dropFirst().sink { _ in lookups += 1 }
        defer { watching.cancel() }

        model.toggleFavorite("ch40")
        await settle()
        XCTAssertEqual(guide.revision, before, "a star ranked the list of a closed guide")
        model.setCatalogForTesting(Catalog(channels: channels + [testChannel("new", deadURL)]))
        await settle()
        XCTAssertEqual(guide.revision, before, "a new channel list ranked the list of a closed guide")
        XCTAssertEqual(lookups, 0, "a new channel list was sorted in for a closed guide")

        controller.show(activate: false)
        defer { controller.hideSilently() }
        XCTAssertEqual(guide.rows.first?.id, "ch40", "the opened guide does not show the new favorite")
        XCTAssertTrue(guide.rows.contains { $0.id == "new" }, "the opened guide shows the old list")
        XCTAssertEqual(lookups, 1)
        XCTAssertEqual(guide.revision, before + 1)
    }

    // RB-11
    func testTheDotFollowsAChannelChosenOutsideTheGrid() async throws {
        let model = sandbox.makeModel(channels: channels)
        model.play(channels[0])
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertNil(guide.selectedRowID)
        let grid = controller.grid
        let before = grid.drawCount
        XCTAssertGreaterThan(before, 0)

        model.play(channels[1])
        let redrawn = await waitUntil(2) { grid.drawCount > before }
        XCTAssertTrue(redrawn, "the dot stays on the old channel")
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

/// How often check results reach the open guide.
@MainActor
final class GuideAvailabilityAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private let channels = (0..<3).map { testChannel("ch\($0)", URL(string: "https://host\($0).test/live.m3u8")!) }
    private let storeClock = AppAvailabilityClock()
    private var store: AvailabilityStore!
    private var model: AppModel!
    private var guide: GuideModel!

    private func settle() async { try? await Task.sleep(nanoseconds: 800_000_000) }

    private func start() async {
        store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { [storeClock] in storeClock.now() })
        model = sandbox.makeModel(channels: channels, availabilityStore: store)
        guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        guide.uptime = { [clock = sandbox.clock] in clock.now }
        guide.runLater = { [clock = sandbox.clock] in clock.schedule(after: $0, $1) }
        let mapped = await waitUntil(5) { self.model.availability.streamIDsByChannel.count == 3 }
        XCTAssertTrue(mapped)
        await settle()
    }

    /// Two refusals from the channel's own server, apart in time.
    private func goesOffline(_ channel: Channel) async {
        let stream = AvailabilityStream(source: channel.streams[0])
        for _ in 0..<2 {
            storeClock.advance(60)
            await store.recordPlayback(stream, succeeded: false, httpStatus: 404)
        }
        await store.flush()
        let marked = await waitUntil(5) { self.model.isChannelUnavailable(channel) }
        XCTAssertTrue(marked)
        await settle()
    }

    func testCheckResultsReachTheListAFewTimesAMinuteAndYourOwnSwitchAtOnce() async {
        await start()
        let before = guide.revision
        storeClock.advance(60)
        await store.recordPlayback(AvailabilityStream(source: channels[0].streams[0]), succeeded: true)
        let seen = await waitUntil(5) { self.model.availability.status(for: self.channels[0]) == .ok }
        XCTAssertTrue(seen)
        await settle()
        XCTAssertEqual(guide.revision, before, "a result that changes no row rebuilt the list")

        await goesOffline(channels[1])
        XCTAssertEqual(guide.rows.count, 3, "the list changed again right after the last pass")
        sandbox.clock.advance(by: 15)
        await settle()
        XCTAssertEqual(guide.rows.map(\.id), ["ch0", "ch2"])

        guide.setHideUnavailable(false)
        let shown = await waitUntil(5) { self.guide.rows.count == 3 }
        XCTAssertTrue(shown, "the switch waited for the next pass")
    }

    func testAClosedGuideRunsOnceWhenItOpens() async {
        await start()
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.hideSilently()
        await settle()
        let before = guide.revision
        await goesOffline(channels[1])
        sandbox.clock.advance(by: 60)
        await settle()
        XCTAssertEqual(guide.revision, before, "the closed guide was still filtering")
        controller.show(activate: false)
        XCTAssertEqual(guide.rows.map(\.id), ["ch0", "ch2"])
        XCTAssertEqual(guide.revision, before + 1)
        controller.hideSilently()
    }
}
