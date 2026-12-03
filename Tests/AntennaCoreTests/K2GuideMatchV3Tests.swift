import Foundation
import XCTest
@testable import AntennaCore

private actor CountingGuideFetcher: GuideFetcher {
    var payloads: [URL: Data] = [:]
    var fetchedURLs: [URL] = []

    func stub(_ url: URL, data: Data) { payloads[url] = data }

    func fetch(_ url: URL) async throws -> Data {
        fetchedURLs.append(url)
        guard let data = payloads[url] else { throw URLError(.fileDoesNotExist) }
        return data
    }
}

final class K2GuideMatchV3Tests: XCTestCase {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("k2-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testNameMatchingRedAmbiguousDroppedAndGreenUniqueKept() {
        let catalog: [GuideSourcesMatcher.CatalogEntry] = [
            // RED: ambiguous on catalog side (two distinct channels share normalized name + country)
            .init(iptvChannel: "NewsOneA.us", feed: "SD", name: "News One", country: "US"),
            .init(iptvChannel: "NewsOneB.us", feed: "SD", name: "News One!", country: "US"),
            // RED: unique on catalog side, duplicate on source side
            .init(iptvChannel: "LocalDup.us", feed: "SD", name: "Local Dup", country: "US"),
            // RED: country mismatch
            .init(iptvChannel: "WrongCountry.us", feed: "SD", name: "Global Wire", country: "US"),
            // GREEN: unique on both sides, punctuation/diacritics normalized ("&" -> "and", "+" -> "plus")
            .init(iptvChannel: "UniqueChannel.us", feed: "SD", name: "Café & News+", country: "US"),
            // GREEN: UK / GB country normalization matches uniquely
            .init(iptvChannel: "BritChannel.uk", feed: "HD", name: "Brit Channel", country: "UK"),
        ]

        let sources: [GuideSourcesMatcher.SourceChannelEntry] = [
            .init(source: "PU", sourceChannel: "src-ambig-1", displayName: "News One", country: "US"),
            .init(source: "PU", sourceChannel: "src-dup-1", displayName: "Local Dup", country: "US", duplicateGroup: "PU"),
            .init(source: "PU", sourceChannel: "src-dup-2", displayName: "Local Dup", country: "US", duplicateGroup: "PU"),
            .init(source: "PU", sourceChannel: "src-au-1", displayName: "Global Wire", country: "AU"),
            .init(source: "PU", sourceChannel: "src-unique-1", displayName: "Cafe and News Plus", country: "US"),
            .init(source: "PG", sourceChannel: "src-gb-1", displayName: "Brit Channel", country: "GB"),
        ]

        let rows = GuideSourcesMatcher.match(catalog: catalog, sources: sources)

        // RED assertions: ambiguous, one-sided-duplicate, and cross-country names are dropped.
        XCTAssertFalse(rows.contains { $0.iptvChannel == "NewsOneA.us" || $0.iptvChannel == "NewsOneB.us" })
        XCTAssertFalse(rows.contains { $0.iptvChannel == "LocalDup.us" })
        XCTAssertFalse(rows.contains { $0.iptvChannel == "WrongCountry.us" })

        // GREEN assertions: unique matches are kept with method == .name.
        let uniqueRow = rows.first { $0.iptvChannel == "UniqueChannel.us" }
        XCTAssertEqual(uniqueRow?.source, "PU")
        XCTAssertEqual(uniqueRow?.sourceChannel, "src-unique-1")
        XCTAssertEqual(uniqueRow?.method, .name)

        let ukRow = rows.first { $0.iptvChannel == "BritChannel.uk" }
        XCTAssertEqual(ukRow?.source, "PG")
        XCTAssertEqual(ukRow?.sourceChannel, "src-gb-1")
        XCTAssertEqual(ukRow?.method, .name)
    }

    func testExactIDMatchAndVerifiedPrecedence() {
        let verified = [
            GuideSourceMapRow(
                iptvChannel: "BloombergTV.us",
                feed: "Plus",
                source: "SG",
                sourceChannel: "GBBA3300033C2",
                method: .verified
            ),
        ]

        let catalog: [GuideSourcesMatcher.CatalogEntry] = [
            // Already covered by verified row: must keep verified row and NOT add competing automated row.
            .init(
                iptvChannel: "BloombergTV.us",
                feed: "Plus",
                name: "BloombergTV.us@Plus",
                country: "US",
                streamURLs: ["https://jmp2.uk/plu-54ff7ba69222cb1c2624c584.m3u8"]
            ),
            // Exact ID in URL with non-alphanumeric boundaries -> method == .id.
            .init(
                iptvChannel: "PlutoDemo.us",
                feed: "SD",
                name: "Unrelated Name",
                country: "US",
                streamURLs: ["https://jmp2.uk/plu-6508be683a0d700008c534e4.m3u8"]
            ),
            // Substring inside larger alphanumeric token -> NOT an ID match.
            .init(
                iptvChannel: "Embedded.us",
                feed: "SD",
                name: "Embedded",
                country: "US",
                streamURLs: ["https://example.test/xx6508be683a0d700008c534e4yy.m3u8"]
            ),
        ]

        let sources: [GuideSourcesMatcher.SourceChannelEntry] = [
            .init(source: "PU", sourceChannel: "54ff7ba69222cb1c2624c584", displayName: "BloombergTV.us@Plus", country: "US"),
            .init(source: "PU", sourceChannel: "6508be683a0d700008c534e4", displayName: "ABC News Live", country: "US"),
        ]

        let rows = GuideSourcesMatcher.match(catalog: catalog, sources: sources, verifiedRows: verified)

        let plusRows = rows.filter { $0.iptvChannel == "BloombergTV.us" && $0.feed == "Plus" }
        XCTAssertEqual(plusRows.count, 1)
        XCTAssertEqual(plusRows.first?.method, .verified)
        XCTAssertEqual(plusRows.first?.source, "SG")

        let idRow = rows.first { $0.iptvChannel == "PlutoDemo.us" }
        XCTAssertEqual(idRow?.method, .id)
        XCTAssertEqual(idRow?.sourceChannel, "6508be683a0d700008c534e4")

        XCTAssertFalse(rows.contains { $0.iptvChannel == "Embedded.us" })
    }

    func testDiskCacheSizeCapLRUEvictionRedGreen() {
        let dir = tempDir()
        let cache = GuideSourcesDiskCache(directory: dir, maxBytes: 100)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // GREEN: under the 100-byte limit, both A (40 B) and B (40 B) are kept.
        XCTAssertEqual(cache.write(code: "A", data: Data(repeating: 1, count: 40), fetchedAt: t0, now: t0), [])
        XCTAssertEqual(cache.write(code: "B", data: Data(repeating: 2, count: 40), fetchedAt: t0, now: t0.addingTimeInterval(10)), [])
        XCTAssertEqual(cache.totalBytes(), 80)
        XCTAssertEqual(cache.cachedCodes(), ["A", "B"])

        // Touch A so B becomes least-recently-used.
        XCTAssertNotNil(cache.read(code: "A", now: t0.addingTimeInterval(20)))

        // RED: writing C (50 B) exceeds 100 B -> evicts LRU ("B"), retains A + C (90 B <= 100 B).
        let evicted = cache.write(code: "C", data: Data(repeating: 3, count: 50), fetchedAt: t0, now: t0.addingTimeInterval(30))
        XCTAssertEqual(evicted, ["B"])
        XCTAssertLessThanOrEqual(cache.totalBytes(), 100)
        XCTAssertEqual(Set(cache.cachedCodes()), ["A", "C"])
    }

    func testOnDemandStoreDownloadsOnlyNeededSource() async {
        let urlA = URL(string: "https://guide.test/a.xml.gz")!
        let urlB = URL(string: "https://guide.test/b.xml.gz")!
        let xmlA = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="chA">
            <title>Show A</title>
          </programme>
        </tv>
        """.utf8)
        let xmlB = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="chB">
            <title>Show B</title>
          </programme>
        </tv>
        """.utf8)

        let fetcher = CountingGuideFetcher()
        await fetcher.stub(urlA, data: xmlA)
        await fetcher.stub(urlB, data: xmlB)

        let map = GuideSourceMap(rows: [
            .init(iptvChannel: "ChanA.us", feed: nil, source: "SA", sourceChannel: "chA", method: .name),
            .init(iptvChannel: "ChanB.us", feed: nil, source: "SB", sourceChannel: "chB", method: .name),
        ])
        let urls = ["SA": urlA, "SB": urlB]
        let store = GuideSourcesStore(
            cacheDirectory: tempDir(),
            map: map,
            fetcher: fetcher,
            maxCacheBytes: 1024 * 1024,
            urlResolver: { urls[$0] }
        )

        let chA = Channel(id: "ChanA.us@SD", name: "Chan A", streams: [], iptvChannelID: "ChanA.us")
        let snap = await store.ensureLoaded(for: chA)

        let fetched = await fetcher.fetchedURLs
        XCTAssertEqual(fetched, [urlA], "Only the source needed by Chan A should be downloaded")
        XCTAssertEqual(snap.programCount(source: "SA", sourceChannel: "chA"), 1)
        XCTAssertEqual(snap.programCount(source: "SB", sourceChannel: "chB"), 0)
    }
}
