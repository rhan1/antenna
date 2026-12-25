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
        let guide = GuideModel(app: model, dataDir: sandbox.folder, offline: true, guideStore: store)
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
        let guide = GuideModel(app: model, dataDir: sandbox.folder, offline: true, guideStore: nil)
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
}
