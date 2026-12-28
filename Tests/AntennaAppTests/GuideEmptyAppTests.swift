import AntennaCore
import AppKit
import SwiftUI
import XCTest
@testable import Antenna

/// Empty guide states: what the real guide says when nothing matches, how many are hidden, and clearing filters.
@MainActor
final class GuideEmptyAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private let storeClock = AppAvailabilityClock()

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func openGuide(_ model: AppModel) async -> (GuideModel, GuideWindowController) {
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        controller.setContentSize(GuideWindowController.defaultSize)
        await settle()
        return (guide, controller)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 250_000_000) }

    private func emptyHost(in grid: GuideGridView) -> NSHostingView<EmptyGuideView>? {
        grid.subviews.compactMap { $0 as? NSHostingView<EmptyGuideView> }.first
    }

    private func markOffline(_ channel: Channel, in store: AvailabilityStore, model: AppModel) async {
        let stream = AvailabilityStream(source: channel.streams[0])
        for _ in 0..<2 {
            storeClock.advance(60)
            await store.recordPlayback(stream, succeeded: false, httpStatus: 404)
        }
        await store.flush()
        let marked = await waitUntil(5) { model.isChannelUnavailable(channel) }
        XCTAssertTrue(marked)
    }

    func testEmptySearchShowsMessageAndClearsFilters() async throws {
        let channels = [
            Channel(id: "us1", name: "Coast News", country: "US", categories: ["news"], streams: [StreamSource(url: deadURL, quality: "1080p")]),
            Channel(id: "et1", name: "Addis One", country: "ET", categories: ["news"], streams: [StreamSource(url: deadURL, quality: "720p")]),
        ]
        let model = sandbox.makeModel(channels: channels)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        XCTAssertNil(emptyHost(in: controller.grid))

        guide.filter.searchText = "zzzz"
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.emptyText, "No channels match")
        let host = try XCTUnwrap(emptyHost(in: controller.grid), "missing empty guide view")
        XCTAssertEqual(host.rootView.headline, "No channels match")
        XCTAssertNil(host.rootView.detail)
        // Empty overlay starts below the time/count header row.
        XCTAssertEqual(host.frame.minY, GuideGridView.headerHeight, accuracy: 0.5)

        host.rootView.clear()
        await settle()
        XCTAssertEqual(guide.filter, DirectoryFilter())
        XCTAssertEqual(guide.rows.map(\.id), ["us1"], "clearing goes back to the default country")
        XCTAssertNil(emptyHost(in: controller.grid), "empty view stayed after clearing")
        XCTAssertTrue(guide.hideUnavailable, "clearing a search should keep Hide unavailable on")
    }

    func testGuideStartsOnTheUnitedStatesUntilACountryIsPicked() async throws {
        let channels = [("us1", "US"), ("et1", "ET"), ("gb1", "GB")].map {
            Channel(id: $0.0, name: "Station \($0.0)", country: $0.1, categories: ["news"], streams: [StreamSource(url: deadURL)])
        }
        let model = sandbox.makeModel(channels: channels)
        model.toggleFavorite("et1")
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        func shown() -> Set<String> { Set(guide.rows.map(\.id)) }

        XCTAssertEqual(shown(), ["us1"], "start")
        XCTAssertEqual(guide.shownFilter.country, "US")
        guide.filter.category = "news"
        XCTAssertEqual(shown(), ["us1"], "another filter keeps the default country")
        guide.filter.category = nil
        guide.filter.searchText = "station"
        XCTAssertEqual(shown(), ["us1", "et1", "gb1"], "search covers every country")
        XCTAssertNil(guide.shownFilter.country, "the Country button must not name a country the list ignores")
        guide.filter.searchText = ""
        XCTAssertEqual(shown(), ["us1"], "search cleared")
        guide.filter.favoritesOnly = true
        XCTAssertEqual(shown(), ["et1"], "Favorites covers every country")
        guide.filter.favoritesOnly = false

        guide.showAllCountries()
        XCTAssertEqual(shown(), ["us1", "et1", "gb1"], "All Countries")
        guide.filter.country = "GB"
        XCTAssertEqual(shown(), ["gb1"], "his own pick")
        guide.filter.country = nil
        XCTAssertEqual(shown(), ["us1", "et1", "gb1"], "the default does not come back by itself")
        guide.clearFilters()
        XCTAssertEqual(shown(), ["us1"], "Clear filters goes back to the start")
    }

    func testEmptyHiddenCountryCountsHiddenChannelsAndClears() async throws {
        let channels = [
            Channel(id: "us1", name: "Coast News", country: "US", streams: [StreamSource(url: URL(string: "https://us1.test/live.m3u8")!)]),
            Channel(id: "et1", name: "Addis One", country: "ET", streams: [StreamSource(url: URL(string: "https://et1.test/live.m3u8")!)]),
            Channel(id: "et2", name: "Addis Two", country: "ET", streams: [StreamSource(url: URL(string: "https://et2.test/live.m3u8")!)]),
        ]
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { [storeClock] in storeClock.now() })
        let model = sandbox.makeModel(channels: channels, availabilityStore: store)
        model.setCatalogForTesting(Catalog(channels: channels, countries: [
            CatalogCountry(code: "US", name: "United States", flag: ""),
            CatalogCountry(code: "ET", name: "Ethiopia", flag: ""),
        ]))
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let mapped = await waitUntil(5) { model.availability.streamIDsByChannel.count == 3 }
        XCTAssertTrue(mapped)
        await markOffline(channels[1], in: store, model: model)
        await markOffline(channels[2], in: store, model: model)

        guide.filter.country = "ET"
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.rows.count, 0)
        XCTAssertEqual(guide.hiddenCount, 2)
        XCTAssertEqual(guide.emptyText, "No channels match")
        let host = try XCTUnwrap(emptyHost(in: controller.grid), "missing empty guide view")
        XCTAssertEqual(host.rootView.headline, "No channels match")
        XCTAssertEqual(host.rootView.detail, "2 hidden as unavailable")

        host.rootView.clear()
        await settle()
        XCTAssertEqual(guide.filter, DirectoryFilter())
        XCTAssertEqual(guide.rows.map(\.id), ["us1"])
        XCTAssertNil(emptyHost(in: controller.grid))
    }

    func testEmptyFavoritesAndQualityAndAllHiddenStates() async throws {
        let channels = [
            Channel(id: "c1", name: "Alpha", country: "US", streams: [StreamSource(url: URL(string: "https://c1.test/live.m3u8")!, quality: "720p")]),
        ]
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { [storeClock] in storeClock.now() })
        let model = sandbox.makeModel(channels: channels, availabilityStore: store)
        let (guide, controller) = await openGuide(model)
        defer { controller.hideSilently() }
        let mapped = await waitUntil(5) { model.availability.streamIDsByChannel.count == 1 }
        XCTAssertTrue(mapped)

        // Only Favorites on and none saved: "No favorites yet" and no second line.
        guide.filter.favoritesOnly = true
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.emptyText, "No favorites yet")
        let favHost = try XCTUnwrap(emptyHost(in: controller.grid))
        XCTAssertEqual(favHost.rootView.headline, "No favorites yet")
        XCTAssertNil(favHost.rootView.detail)
        favHost.rootView.clear()
        await settle()
        XCTAssertEqual(guide.rows.count, 1)

        // Quality filter with no matches uses the same empty state and keeps the time/count header strip.
        guide.filter.minQualityLines = 2160
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.emptyText, "No channels match")
        let qualityHost = try XCTUnwrap(emptyHost(in: controller.grid))
        XCTAssertEqual(qualityHost.rootView.headline, "No channels match")
        let bitmap = try XCTUnwrap(controller.grid.bitmapImageRepForCachingDisplay(in: controller.grid.bounds))
        controller.grid.cacheDisplay(in: controller.grid.bounds, to: bitmap)
        let headerColor = try XCTUnwrap(bitmap.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB))
        // axisBackground is 0.19; old quality empty state wiped it out to background (0.11).
        XCTAssertGreaterThan(headerColor.redComponent, 0.15, "header row was wiped out")
        qualityHost.rootView.clear()
        await settle()
        XCTAssertEqual(guide.rows.count, 1)

        // A favorite stays in Favorites with the words for why it cannot play, when it goes offline there and when Favorites opens again.
        guide.runLater = { DispatchQueue.main.async(execute: $1) }
        model.toggleFavorite("c1")
        guide.filter.favoritesOnly = true
        await settle()
        await markOffline(channels[0], in: store, model: model)
        await settle()
        XCTAssertTrue(guide.hideUnavailable)
        XCTAssertEqual(guide.rows.map(\.id), ["c1"], "the check result took the favorite away")
        guide.filter.favoritesOnly = false
        guide.filter.favoritesOnly = true
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.rows.map(\.id), ["c1"])
        XCTAssertTrue(guide.rowLine(channels[0]).contains("Offline"))
        XCTAssertEqual(guide.hiddenCount, 0)
        XCTAssertNil(emptyHost(in: controller.grid))

        // Outside Favorites it is still hidden and counted.
        guide.filter.favoritesOnly = false
        await settle()
        controller.grid.layoutSubtreeIfNeeded()
        XCTAssertEqual(guide.rows.count, 0)
        XCTAssertEqual(guide.hiddenCount, 1)
        XCTAssertEqual(guide.emptyText, "No channels match")
        let hiddenHost = try XCTUnwrap(emptyHost(in: controller.grid))
        XCTAssertEqual(hiddenHost.rootView.headline, "No channels match")
        XCTAssertEqual(hiddenHost.rootView.detail, "1 hidden as unavailable")
        hiddenHost.rootView.clear()
        // The only channel is unavailable, so Clear filters also turns Hide unavailable off.
        let revealed = await waitUntil(5) { guide.filter == DirectoryFilter() && !guide.hideUnavailable && guide.rows.count == 1 }
        XCTAssertTrue(revealed, "Clear filters left every channel hidden")
    }
}
