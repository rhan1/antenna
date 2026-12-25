import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// What the header and the rows of the real guide say, and where the timeline stays.
@MainActor
final class GuideHeaderAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func openGuide(_ model: AppModel, store: GuideSourcesStore? = nil) async -> (GuideModel, GuideWindowController) {
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: store)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.setContentSize(GuideWindowController.defaultSize)
        await settle()
        return (guide, controller)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 600_000_000) }

    func testPlayingAnotherChannelLetsGoOfTheClickedRow() async {
        let channels = (0..<8).map { testChannel("ch\($0)", deadURL) }
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }

        controller.grid.activateRow(2)
        XCTAssertEqual(model.current?.id, "ch2")
        XCTAssertNil(guide.detailsChannel, "the playing channel's header lost the on-now text")

        controller.grid.selectRow(4)
        XCTAssertEqual(guide.detailsChannel?.id, "ch4", "a row picked with the arrows shows its facts")
        model.play(channels[6])
        XCTAssertNil(guide.selectedRowID, "the header still belongs to the old row")
        XCTAssertNil(guide.detailsChannel)
    }

    func testTheArrowsGoOnFromTheClickedRowAfterItIsLetGo() async throws {
        let channels = (0..<8).map { testChannel("ch\($0)", deadURL) }
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        controller.grid.activateRow(3)
        model.play(channels[6])
        await settle()
        guide.recompute()
        await settle()
        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 125))
        controller.grid.keyDown(with: down)
        XCTAssertEqual(guide.selectedRowID, "ch4", "Down left the clicked place")
    }

    private struct Provider: RegionProxyProvider {
        let id = "test"; let displayName = "Test"
        func supportedCountries() async throws -> [String] { ["GB"] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? { nil }
    }

    func testARowNordCanPlayKeepsItsNormalLine() async {
        let channel = Channel(id: "a", name: "A", country: "GB", categories: ["business"],
                              streams: [StreamSource(url: URL(string: "https://host.test/live.m3u8")!)])
        let clock = AppAvailabilityClock()
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        let model = sandbox.makeModel(channels: [channel], availabilityStore: store)
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        let mapped = await waitUntil(5) { model.availability.streamIDsByChannel.count == 1 }
        XCTAssertTrue(mapped)
        for _ in 0..<2 {
            clock.advance(60)
            await store.recordPlayback(AvailabilityStream(source: channel.streams[0]), succeeded: false, httpStatus: 403)
        }
        await store.flush()
        let blocked = await waitUntil(5) { model.availability.status(for: channel) == .blocked }
        XCTAssertTrue(blocked)

        XCTAssertTrue(guide.rowLine(channel).hasSuffix("Not available in your region"), guide.rowLine(channel))
        model.regionRouter.provider = Provider()
        model.regionRouter.settings.defaultMode = .whenBlocked
        XCTAssertTrue(guide.rowLine(channel).hasSuffix("Business"), guide.rowLine(channel))
        model.regionRouter.settings.channelOverrides["a"] = .off
        XCTAssertTrue(guide.rowLine(channel).hasSuffix("Not available in your region"), guide.rowLine(channel))
    }

    private struct Listings: GuideFetcher {
        func fetch(_ url: URL) async throws -> Data {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = "yyyyMMddHHmmss Z"
            let start = Date().addingTimeInterval(-3600)
            let programs = (0..<41).map { hour in
                let a = start.addingTimeInterval(Double(hour) * 3600)
                return "<programme start=\"\(f.string(from: a))\" stop=\"\(f.string(from: a.addingTimeInterval(3600)))\" channel=\"long\"><title>Show</title></programme>"
            }
            return Data("<tv>\(programs.joined())</tv>".utf8)
        }
    }

    private func longGuide(channels: [Channel]) -> GuideSourcesStore {
        GuideSourcesStore(cacheDirectory: sandbox.folder,
                          map: GuideSourceMap(rows: [GuideSourceMapRow(iptvChannel: channels[0].iptvChannelID!, feed: nil,
                                                                       source: "PU", sourceChannel: "long")]),
                          fetcher: Listings(), urlResolver: { _ in URL(string: "https://guide.test/pu.xml")! })
    }

    private var listed: [Channel] {
        (0..<60).map { i in
            var c = testChannel(String(format: "ch%02d", i), deadURL)
            c.iptvChannelID = c.id
            return c
        }
    }

    func testScrollingDownDoesNotPullTheTimelineBack() async {
        let channels = listed
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model, store: longGuide(channels: channels))
        defer { controller.hideSilently() }
        let grid = controller.grid
        let loaded = await waitUntil(10) { guide.dataEnd != nil }
        XCTAssertTrue(loaded)
        await settle()
        let far = 40 * GuideGridView.slotWidth
        grid.setOffset(CGPoint(x: far, y: 0))
        await settle()
        XCTAssertEqual(grid.offset.x, far, "20 hours ahead is inside the listings")
        grid.setOffset(CGPoint(x: far, y: 40 * GuideGridView.rowHeight))
        await settle()
        grid.setOffset(grid.offset)
        XCTAssertEqual(grid.offset.x, far, "scrolling down moved the timeline")
    }

    func testANewHalfHourKeepsTheScrolledTimeInPlace() async {
        let model = sandbox.makeModel(channels: listed)
        let (_, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let grid = controller.grid
        let half = GuideGridView.slotSeconds
        grid.setOffset(CGPoint(x: 1000, y: 0))
        grid.moveAxis(to: grid.axisStart.addingTimeInterval(half))
        XCTAssertEqual(grid.offset.x, 1000 - GuideGridView.slotWidth, "the times shifted under the reader")
        grid.setOffset(.zero)
        grid.moveAxis(to: grid.axisStart.addingTimeInterval(half))
        XCTAssertEqual(grid.offset.x, 0, "an unscrolled guide follows now")
    }
}
