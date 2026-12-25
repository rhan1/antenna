import XCTest
@testable import AntennaCore

private struct QualityFetcher: AvailabilityFetcher {
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        AvailabilityResponse(statusCode: 200, body: Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100,RESOLUTION=1920x1080\nvideo.m3u8\n".utf8))
    }
}

final class QualityFilterTests: XCTestCase {
    func testLabels() {
        let cases: [(String?, Int)] = [("2160p",2160),("2160",2160),("4K",2160),("4k",2160),("UHD",2160),("4K UHD",2160),("8K",4320),("1080i",1080),("1080p50",1080),("FHD",1080),("Full HD",1080),("720p",720),("HD",720),("576i",576),(nil,0),("",0),("auto",0),("4k rubbish",0)]
        for (label, expected) in cases { XCTAssertEqual(QualityLabel.lines(label), expected, "\(label ?? "nil")") }
    }
    func testMasterAndMedia() {
        let body = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=100,resolution=1280x720,CODECS="x"
        a.m3u8
        #EXT-X-STREAM-INF:RESOLUTION=1920x1080
        b.m3u8
        #EXT-X-STREAM-INF:CODECS="a",RESOLUTION=3840x2160,BANDWIDTH=2
        c.m3u8
        """
        XCTAssertEqual(PlaylistResolution.maxHeight(in: body)?.height, 2160)
        XCTAssertEqual(PlaylistResolution.maxHeight(in: body)?.width, 3840)
        XCTAssertNil(PlaylistResolution.maxHeight(in: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=10\na"))
        XCTAssertNil(PlaylistResolution.maxHeight(in: "#EXTM3U\n#EXTINF:3\na.ts"))
    }
    func testFilterAndPrecedence() {
        func channel(_ id: String, _ quality: String?, _ category: String) -> Channel {
            Channel(id: id, name: id, categories: [category], streams: [StreamSource(url: URL(string: "https://example.com/\(id)")!, quality: quality)])
        }
        let high = channel("high", "2160p", "movies"), low = channel("low", "720p", "movies")
        let unknown = channel("unknown", nil, "movies"), other = channel("other", "2160p", "news")
        let channels = [high, low, unknown, other], data = DirectoryData()
        let index = DirectoryIndex.build(channels: channels, data: data, countries: [])
        let lookup: (Channel) -> Int? = { ["high":1080, "low":1080][$0.id] }
        XCTAssertEqual(effectiveLines(high, verified: lookup(high)), 1080)
        let uhd = DirectoryFilter(minQualityLines: 2160).apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name, verifiedLines: lookup)
        XCTAssertEqual(uhd.map(\.id), ["other"])
        let movies = DirectoryFilter(category: "movies", minQualityLines: 1080).apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name, verifiedLines: lookup)
        XCTAssertEqual(movies.map(\.id), ["high", "low"])
        XCTAssertEqual(effectiveLines(unknown), 0)
        let hd = DirectoryFilter(minQualityLines: 720).apply(to: channels, data: data, index: index, favorites: [], hasGuide: { _ in false }, sort: .name, verifiedLines: lookup)
        XCTAssertFalse(hd.contains { $0.id == "unknown" })
    }
    func testEmptyText() {
        for tier in [QualityTier.uhd, .fullHD, .hd] {
            XCTAssertEqual(tier.emptyText(category: true), "No \(tier.tierWord) channels in this category yet")
            XCTAssertEqual(tier.emptyText(category: false), "No \(tier.tierWord) channels match these filters yet")
        }
        XCTAssertEqual(QualityTier.any.emptyText(category: true), "")
    }
    func testOldAndNewPersistence() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("availability.json")
        try Data(#"{"version":1,"records":{},"hideUnavailable":false}"#.utf8).write(to: file)
        let old = AvailabilityStore(cacheDirectory: dir, isSelfTest: true)
        let oldSnapshot = await old.snapshot()
        XCTAssertFalse(oldSnapshot.hideUnavailable)
        XCTAssertTrue(oldSnapshot.verifiedResolutions.isEmpty)
        let row = Channel(id: "one", name: "One", streams: [StreamSource(url: URL(string: "https://example.com/a.m3u8")!)])
        let store = AvailabilityStore(cacheDirectory: dir, fetcher: QualityFetcher(), isSelfTest: true, checkAvailability: true)
        await store.updateChannels([row])
        await store.setGuideOpen(true)
        let count = await store.runDueChecks()
        XCTAssertEqual(count, 1)
        await store.flush()
        let reloaded = AvailabilityStore(cacheDirectory: dir, isSelfTest: true)
        await reloaded.updateChannels([row])
        let snapshot = await reloaded.snapshot()
        XCTAssertEqual(snapshot.verifiedLines(for: row), 1080)
        XCTAssertEqual(snapshot.verifiedResolutions.values.first?.width, 1920)
        XCTAssertNotNil(snapshot.verifiedResolutions.values.first?.checkedAt)
    }
}
