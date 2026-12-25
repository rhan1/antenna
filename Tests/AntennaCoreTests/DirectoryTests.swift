import XCTest
@testable import AntennaCore

final class DirectoryTests: XCTestCase {
    private func bytes(_ s: String) -> Data { Data(s.utf8) }
    private func fixture() throws -> ([Channel], DirectoryData, DirectoryIndex) {
        let channels = [Channel(id: "A.us@HD", name: "Alpha", country: "US", categories: ["news"], streams: [StreamSource(url: URL(string: "https://example.com/a.m3u8")!, quality: "1080p")]), Channel(id: "A.us@SD", name: "Alpha SD", country: "US", categories: ["news"], streams: [StreamSource(url: URL(string: "https://example.com/b.m3u8")!, quality: "480p")]), Channel(id: "B.fr@main", name: "Beta", country: "FR", categories: ["music"], streams: [StreamSource(url: URL(string: "https://example.com/c.m3u8")!, quality: "720p")]), Channel(id: "stream:unknown", name: "Loose", streams: [])]
        let data = try DirectoryBuilder.build(channels: bytes("""
        [{"id":"A.us","alt_names":["Alternate"],"network":"Network","owners":["Owner"],"country":"US","city":"Boston","subdivision":"US-MA","categories":["news"]},{"id":"B.fr","country":"FR","categories":["music"]},42]
        """), feeds: bytes("""
        [{"channel":"A.us","id":"HD","name":"HD","is_main":true,"languages":["eng"],"broadcast_area":["c/US","r/AMER","s/US-MA"],"format":"1080i"},{"channel":"A.us","id":"SD","name":"SD"},{"channel":"B.fr","id":"main","languages":["fra"]}]
        """), streams: bytes("""
        [{"channel":"A.us","feed":"HD","url":"https://example.com/a.m3u8","labels":["Not 24/7","Geo-blocked"]}]
        """), regions: bytes("[{\"code\":\"AMER\",\"name\":\"Americas\",\"countries\":[\"US\"]},{\"code\":\"EUR\",\"name\":\"Europe\",\"countries\":[\"FR\"]}]"), subdivisions: bytes("[{\"code\":\"US-MA\",\"country\":\"US\",\"name\":\"Massachusetts\"}]"), languages: bytes("[{\"code\":\"eng\",\"name\":\"English\"},{\"code\":\"fra\",\"name\":\"French\"}]"), timezones: bytes("[]"), listed: channels, fetchedAt: nil)
        let index = DirectoryIndex.build(channels: channels, data: data, countries: [CatalogCountry(code: "US", name: "United States", flag: "🇺🇸"), CatalogCountry(code: "FR", name: "France", flag: "🇫🇷")])
        return (channels, data, index)
    }
    func testMappingAndCounts() throws {
        let (_, data, index) = try fixture(); let d = try XCTUnwrap(data.details["A.us@HD"])
        XCTAssertEqual(d.network, "Network"); XCTAssertEqual(d.owners, ["Owner"]); XCTAssertEqual(d.city, "Boston"); XCTAssertEqual(d.languages.first?.name, "English")
        XCTAssertEqual(d.streams.first?.labels, ["Not 24/7", "Geo-blocked"]); XCTAssertEqual(d.feedName, "HD"); XCTAssertEqual(d.otherFeedNames, ["SD"])
        XCTAssertEqual(index.countryCount("US"), 1); XCTAssertEqual(index.international.count, 1)
        for region in index.regions { XCTAssertEqual(region.count, region.countries.reduce(0) { $0 + $1.count }) }
    }
    func testAgeOfTheSavedDirectoryComesFromTheFirstRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        struct NoFetch: CatalogFetcher { func fetch(_ name: String) async throws -> Data { throw URLError(.notConnectedToInternet) } }
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
        let clock = Clock()
        var (_, data, _) = try fixture()
        data.fetchedAt = clock.now
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let file = folder.appendingPathComponent("directory.json")
        try encoder.encode(data).write(to: file)
        let store = DirectoryStore(cacheDirectory: folder, fetcher: NoFetch(), now: { clock.now })
        XCTAssertNotNil(store.loadCached())
        try FileManager.default.removeItem(at: file) // a second read of the file would find nothing
        XCTAssertFalse(store.needsRefresh(), "asking for the age must not read the whole file again")
        XCTAssertNotNil(store.loadCached()?.details["A.us@HD"])
        clock.now += 25 * 3600
        XCTAssertTrue(store.needsRefresh())
    }
    func testFilters() throws {
        let (channels, data, index) = try fixture()
        func check(_ label: String, _ f: DirectoryFilter, excluded: String, kept: String, favorites: [String] = []) {
            let result = f.apply(to: channels, data: data, index: index, favorites: favorites, hasGuide: { $0.id == "A.us@HD" }, sort: .name).map(\.id)
            XCTAssertFalse(result.contains(excluded)); XCTAssertTrue(result.contains(kept)); print("RED/GREEN \(label): excluded=\(excluded) kept=\(kept)")
        }
        check("country", DirectoryFilter(country: "US"), excluded: "B.fr@main", kept: "A.us@HD")
        check("language", DirectoryFilter(language: "eng"), excluded: "B.fr@main", kept: "A.us@HD")
        check("has-guide", DirectoryFilter(hasGuideOnly: true), excluded: "B.fr@main", kept: "A.us@HD")
        check("region", DirectoryFilter(region: "AMER"), excluded: "B.fr@main", kept: "A.us@HD")
        check("category", DirectoryFilter(category: "news"), excluded: "B.fr@main", kept: "A.us@HD")
        check("quality", DirectoryFilter(minQualityLines: 720), excluded: "A.us@SD", kept: "A.us@HD")
        check("favorites-only order", DirectoryFilter(favoritesOnly: true), excluded: "B.fr@main", kept: "A.us@HD", favorites: ["A.us@SD", "A.us@HD"])
        XCTAssertEqual(DirectoryFilter(favoritesOnly: true).apply(to: channels, data: data, index: index, favorites: ["A.us@SD", "A.us@HD"], hasGuide: { _ in false }, sort: .name).map(\.id), ["A.us@SD", "A.us@HD"])
        XCTAssertEqual(DirectoryFilter(searchText: "network english").apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name).map(\.id), ["A.us@HD"])
    }
    func testPerformance() throws {
        let (rows, data, index) = try fixture(); let channels = (0..<12000).map { i in var c = rows[i % rows.count]; c.id += "\(i)"; return c }
        // Per filter: best of 5 warm runs (one keystroke's cost, not the machine's momentary load); report the slower filter.
        var ms = 0.0
        for f in [DirectoryFilter(country: "US"), DirectoryFilter(searchText: "alp")] {
            _ = f.apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name)
            var best = Double.infinity
            for _ in 0..<5 {
                let start = Date()
                _ = f.apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name)
                best = min(best, Date().timeIntervalSince(start) * 1000)
            }
            ms = max(ms, best)
        }
        print("Directory filter 12000 rows: \(ms) ms"); XCTAssertLessThan(ms, timingBudget(30))
    }
    func testLive() async throws {
        guard ProcessInfo.processInfo.environment["ANTENNA_LIVE"] == "1" else { throw XCTSkip("Set ANTENNA_LIVE=1") }
        let f = HTTPCatalogFetcher()
        async let ch = f.fetch("channels"); async let fe = f.fetch("feeds"); async let st = f.fetch("streams"); async let lo = f.fetch("logos"); async let ca = f.fetch("categories"); async let co = f.fetch("countries")
        async let re = f.fetch("regions"); async let su = f.fetch("subdivisions"); async let la = f.fetch("languages"); async let tz = f.fetch("timezones")
        let (channels, feeds, streams, logos, categories, countries, regions, subdivisions, languages, timezones) = try await (ch, fe, st, lo, ca, co, re, su, la, tz)
        let catalog = try CatalogBuilder.build(channels: channels, feeds: feeds, streams: streams, logos: logos, categories: categories, countries: countries, fetchedAt: Date())
        let data = try DirectoryBuilder.build(channels: channels, feeds: feeds, streams: streams, regions: regions, subdivisions: subdivisions, languages: languages, timezones: timezones, listed: catalog.channels, fetchedAt: Date())
        let index = DirectoryIndex.build(channels: catalog.channels, data: data, countries: catalog.countries)
        let amer = index.region("AMER")?.count ?? 0, eur = index.region("EUR")?.count ?? 0, asia = index.region("ASIA")?.count ?? 0, us = index.countryCount("US")
        print("LIVE regions: Americas=\(amer) Europe=\(eur) Asia=\(asia) US=\(us) International=\(index.international.count) rows=\(catalog.channels.count)")
        XCTAssertGreaterThan(amer, 1000); XCTAssertGreaterThan(eur, 1000); XCTAssertGreaterThan(asia, 1000); XCTAssertGreaterThan(us, 1000)
        for region in index.regions { XCTAssertEqual(region.count, region.countries.reduce(0) { $0 + $1.count }) }
    }
}

/// Wall-clock budgets hold for optimized builds (`swift test -c release -Xswiftc -enable-testing`);
/// unoptimized debug builds run the same code several times slower, so they get a 150 ms ceiling.
func timingBudget(_ optimizedMs: Double) -> Double {
    #if DEBUG
    return 150
    #else
    return optimizedMs
    #endif
}
