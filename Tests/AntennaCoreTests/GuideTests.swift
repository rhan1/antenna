import Foundation
import XCTest
@testable import AntennaCore

final class GuideTests: XCTestCase {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var guideMapURL: URL {
        repoRoot.appendingPathComponent("Resources/guide-map.json")
    }

    // MARK: - Gzip

    func testGzipRoundTripWithFNAMEAndPlainXMLPassthrough() throws {
        // Generated with `/usr/bin/gzip -N` on `guide-fixture.xml` (flags = 0x08 FNAME).
        let base64 = "H4sICHpEEGsAA2d1aWRlLWZpeHR1cmUueG1sALMpKbOzSc5IzMtLzVHITLFVSlSys0nJLC7ISazUzUvMTbVztNFH4dvoQ5Xb2RQU5acXJebmpioUlyQWldgqGRkYmRkCCUMTAyBQ0AaRSkDJ/AIkOVNkOahZEHtLMktyUu3cqzILFNwyK0pKi1IVgjPyy230IRI2+nALgWygwwFcIx5xvQAAAA=="
        let gzipped = try XCTUnwrap(Data(base64Encoded: base64))
        XCTAssertEqual(gzipped[3] & 0x08, 0x08)

        let expectedXML = #"<tv><channel id="a"><display-name>A</display-name></channel><programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="a"><title>Gzip Fixture Show</title></programme></tv>"#
        let decompressed = try GuideGzip.decompress(gzipped)
        XCTAssertEqual(String(data: decompressed, encoding: .utf8), expectedXML)

        let plain = Data(expectedXML.utf8)
        XCTAssertEqual(try GuideGzip.decompress(plain), plain)
    }

    func testGzipOptionalHeaderFlagsAndErrors() throws {
        // Take the FNAME fixture and build a version with FEXTRA + FNAME + FCOMMENT + FHCRC.
        let base64 = "H4sICHpEEGsAA2d1aWRlLWZpeHR1cmUueG1sALMpKbOzSc5IzMtLzVHITLFVSlSys0nJLC7ISazUzUvMTbVztNFH4dvoQ5Xb2RQU5acXJebmpioUlyQWldgqGRkYmRkCCUMTAyBQ0AaRSkDJ/AIkOVNkOahZEHtLMktyUu3cqzILFNwyK0pKi1IVgjPyy230IRI2+nALgWygwwFcIx5xvQAAAA=="
        let base = try XCTUnwrap(Data(base64Encoded: base64))
        // Original header: 10 bytes + "guide-fixture.xml\0" (18 bytes) = 28 bytes.
        let deflateAndTrailer = base.subdata(in: 28..<base.count)

        var custom = Data([0x1f, 0x8b, 0x08, 0x1e, 0, 0, 0, 0, 0, 255]) // FHCRC(2) + FEXTRA(4) + FNAME(8) + FCOMMENT(10)
        custom.append(contentsOf: [0x03, 0x00, 0x41, 0x42, 0x43])       // FEXTRA: 3 bytes
        custom.append(contentsOf: "name.xml\0".utf8)                    // FNAME
        custom.append(contentsOf: "comment\0".utf8)                     // FCOMMENT
        custom.append(contentsOf: [0x12, 0x34])                         // FHCRC: 2 bytes
        custom.append(deflateAndTrailer)

        let decompressed = try GuideGzip.decompress(custom)
        XCTAssertTrue(String(decoding: decompressed, as: UTF8.self).contains("Gzip Fixture Show"))

        // Size mismatch in ISIZE trailer should throw.
        var badSize = base
        badSize[badSize.count - 1] ^= 0xff
        XCTAssertThrowsError(try GuideGzip.decompress(badSize))
    }

    // MARK: - XMLTV parsing

    func testXMLTVParsingAllFieldsAndFiltering() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="wanted"><display-name>Wanted</display-name></channel>
          <programme start="20261202150000 +0100" stop="20261202163000 +0100" channel="wanted">
            <title lang="en">Markets &amp; Macro</title>
            <desc>Daily coverage &lt;live&gt; from London.</desc>
            <episode-num system="xmltv_ns">0.1.</episode-num>
            <episode-num system="onscreen">S1 Ep2 Special</episode-num>
            <category>Business</category>
            <category>News</category>
            <icon src="https://example.com/poster.png?a=1&amp;b=2"/>
            <rating><icon src="https://example.com/tvpg.png"/></rating>
          </programme>
          <programme start="20261202163000 +0000" stop="20261202170000 +0000" channel="wanted">
            <title><![CDATA[Tech Close]]></title>
            <episode-num system="xmltv_ns">1.3.0/1</episode-num>
          </programme>
          <programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="unwanted">
            <title>Should Be Dropped</title>
          </programme>
        </tv>
        """

        let parsed = GuideXMLTVParser.parse(Data(xml.utf8), channels: ["wanted"])
        XCTAssertNil(parsed["unwanted"])
        let items = parsed["wanted"] ?? []
        XCTAssertEqual(items.count, 2)
        guard items.count == 2 else { return }

        let first = items[0]
        XCTAssertEqual(first.title, "Markets & Macro")
        XCTAssertEqual(first.start, XMLTVParser.parseDate("20261202140000 +0000")) // 15:00 +0100 == 14:00 UTC
        XCTAssertEqual(first.stop, XMLTVParser.parseDate("20261202153000 +0000"))
        XCTAssertEqual(first.description, "Daily coverage <live> from London.")
        XCTAssertEqual(first.episode, "S1 Ep2 Special") // onscreen preferred over xmltv_ns
        XCTAssertEqual(first.categories, ["Business", "News"])
        XCTAssertEqual(first.iconURL?.absoluteString, "https://example.com/poster.png?a=1&b=2")

        let second = items[1]
        XCTAssertEqual(second.title, "Tech Close")
        XCTAssertEqual(second.episode, "S2 E4") // 1.3 -> 1-based S2 E4
    }

    // MARK: - GuideMap matching

    func testGuideMapMatching() throws {
        let map = try GuideMap.load(from: Self.guideMapURL)
        XCTAssertGreaterThanOrEqual(map.rows.count, 17)

        let plusCatalog = Channel(id: "BloombergTV.us@Plus", name: "Bloomberg TV+", streams: [], iptvChannelID: "BloombergTV.us")
        let plusSeed = try XCTUnwrap(Seed.channels.first { $0.id == "bloomberg-plus" })
        let usCatalog = Channel(id: "BloombergTV.us@US", name: "Bloomberg TV US", streams: [], iptvChannelID: "BloombergTV.us")
        let bbcAny = Channel(id: "BBCNews.uk@HD", name: "BBC News", streams: [], iptvChannelID: "BBCNews.uk")
        let loose = Channel(id: "stream:1234", name: "Loose", streams: [])

        XCTAssertEqual(GuideMap.feedID(of: plusCatalog), "Plus")
        XCTAssertEqual(GuideMap.feedID(of: plusSeed), "Plus")
        XCTAssertNil(GuideMap.feedID(of: loose))

        let plusRows = map.matchingRows(for: plusCatalog)
        XCTAssertEqual(plusRows.map(\.source), ["SG", "PU", "PG"])
        XCTAssertEqual(map.matchingRows(for: plusSeed).map(\.source), ["SG", "PU", "PG"])
        XCTAssertTrue(plusRows[0].matches(plusCatalog))
        XCTAssertTrue(plusRows[0].matches(plusSeed))
        XCTAssertFalse(plusRows[0].matches(usCatalog))

        let usRows = map.matchingRows(for: usCatalog)
        // Plex US lists every Bloomberg TV US slot as "Episode 1" (a placeholder), so that mapping is not shipped.
        XCTAssertEqual(usRows.map(\.source), [])

        let bbcRows = map.matchingRows(for: bbcAny)
        XCTAssertEqual(bbcRows.map(\.source), ["O"])
        XCTAssertNil(bbcRows[0].feed)
        XCTAssertTrue(bbcRows[0].matches(bbcAny))
        XCTAssertFalse(map.hasMatch(for: loose))
    }

    // MARK: - GuideStore 6h caching, stale fallback, coverage & provider

    private final class FakeGuideFetcher: GuideFetcher, @unchecked Sendable {
        private let lock = NSLock()
        private var responses: [URL: Result<Data, Error>]
        private var counts: [URL: Int] = [:]

        init(responses: [URL: Result<Data, Error>]) {
            self.responses = responses
        }

        func setResponse(_ result: Result<Data, Error>, for url: URL) {
            lock.lock()
            responses[url] = result
            lock.unlock()
        }

        func fetchCount(for url: URL) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return counts[url, default: 0]
        }

        func fetch(_ url: URL) async throws -> Data {
            let result = lock.withLock {
                counts[url, default: 0] += 1
                return responses[url]
            }
            guard let result else { throw URLError(.fileDoesNotExist) }
            return try result.get()
        }
    }

    private final class MutableClock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    func testStoreSixHourRuleAndStaleFallback() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mapURL = dir.appendingPathComponent("map.json")
        let mapRows = [
            GuideMap.Row(iptvChannel: "BloombergTV.us", feed: "Plus", source: "SG", sourceChannel: "CH_SG")
        ]
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(mapRows).write(to: mapURL)

        let sgURL = try XCTUnwrap(GuideSource.url(for: "SG"))
        func makeXML(title: String) -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <tv>
              <programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="CH_SG">
                <title>\(title)</title>
              </programme>
            </tv>
            """.utf8)
        }

        let clock = MutableClock(XMLTVParser.parseDate("20261202143000 +0000")!)
        let fetcher = FakeGuideFetcher(responses: [sgURL: .success(makeXML(title: "First Feed"))])
        let store = GuideStore(cacheDirectory: dir, mapURL: mapURL, fetcher: fetcher, now: { clock.now })
        let plusSeed = try XCTUnwrap(Seed.channels.first { $0.id == "bloomberg-plus" })

        XCTAssertTrue(store.hasGuide(plusSeed))
        let snap1 = await store.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 1)
        XCTAssertEqual(snap1.current(for: plusSeed, at: clock.now)?.title, "First Feed")

        // Second load within 6 h: reuses cache without fetching.
        clock.now.addTimeInterval(5 * 3600 + 59 * 60)
        let snap2 = await store.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 1)
        XCTAssertEqual(snap2.current(for: plusSeed, at: XMLTVParser.parseDate("20261202143000 +0000")!)?.title, "First Feed")

        // Fresh store instance (simulating relaunch) within 6 h: reuses disk cache without fetching.
        let relaunched = GuideStore(cacheDirectory: dir, mapURL: mapURL, fetcher: fetcher, now: { clock.now })
        _ = await relaunched.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 1)

        // After 6 h: refetches new data.
        clock.now.addTimeInterval(2 * 60)
        fetcher.setResponse(.success(makeXML(title: "Refreshed Feed")), for: sgURL)
        let snap3 = await store.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 2)
        XCTAssertEqual(snap3.current(for: plusSeed, at: XMLTVParser.parseDate("20261202143000 +0000")!)?.title, "Refreshed Feed")

        // Failed refetch after another 6 h: stale copy still returned (even on a fresh store).
        clock.now.addTimeInterval(6 * 3600 + 60)
        fetcher.setResponse(.failure(URLError(.notConnectedToInternet)), for: sgURL)
        let offlineRelaunched = GuideStore(cacheDirectory: dir, mapURL: mapURL, fetcher: fetcher, now: { clock.now })
        let snap4 = await offlineRelaunched.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 3)
        XCTAssertEqual(snap4.current(for: plusSeed, at: XMLTVParser.parseDate("20261202143000 +0000")!)?.title, "Refreshed Feed")
        _ = await offlineRelaunched.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 3)
        let retryRelaunch = GuideStore(cacheDirectory: dir, mapURL: mapURL, fetcher: fetcher, now: { clock.now })
        _ = await retryRelaunch.loadAll()
        XCTAssertEqual(fetcher.fetchCount(for: sgURL), 3)

        // Coverage and ScheduleProvider integration.
        let uncovered = Channel(id: "Other.xx@SD", name: "Other", streams: [], iptvChannelID: "Other.xx")
        let coverage = GuideCoverage.compute(channels: [plusSeed, uncovered], store: offlineRelaunched)
        XCTAssertEqual(coverage.listed, 2)
        XCTAssertEqual(coverage.withGuide, 1)
        XCTAssertEqual(coverage.text, "1 of 2 channels have a program guide")

        let provider = GuideScheduleProvider(store: offlineRelaunched)
        XCTAssertTrue(provider.covers(plusSeed))
        XCTAssertFalse(provider.covers(uncovered))
        let provided = try await provider.programs(for: plusSeed)
        XCTAssertEqual(provided.map(\.title), ["Refreshed Feed"])
    }

    // MARK: - Snapshot window, current/upcoming & preference fallback

    func testSnapshotWindowCurrentUpcomingAndFallbackRow() {
        func d(_ s: String) -> Date { XMLTVParser.parseDate(s)! }
        let map = GuideMap(rows: [
            GuideMap.Row(iptvChannel: "BloombergTV.us", feed: "Plus", source: "SG", sourceChannel: "SG_EMPTY"),
            GuideMap.Row(iptvChannel: "BloombergTV.us", feed: "Plus", source: "PU", sourceChannel: "PU_ID"),
        ])
        let programs = [
            GuideProgram(title: "Show 3", start: d("20261202160000 +0000"), stop: d("20261202170000 +0000")),
            GuideProgram(title: "Show 1", start: d("20261202140000 +0000"), stop: d("20261202150000 +0000")),
            GuideProgram(title: "Show 2", start: d("20261202150000 +0000"), stop: d("20261202160000 +0000")),
            GuideProgram(title: "Show 4", start: d("20261202170000 +0000"), stop: d("20261202180000 +0000")),
        ]
        // SG_EMPTY has no programs, so snapshot should fall back to PU_ID.
        let snapshot = GuideSnapshot(
            loadedAt: d("20261202143000 +0000"),
            map: map,
            programsBySourceChannel: ["PU": ["PU_ID": programs]]
        )
        let plus = Channel(id: "BloombergTV.us@Plus", name: "Plus", streams: [], iptvChannelID: "BloombergTV.us")

        XCTAssertEqual(snapshot.current(for: plus, at: d("20261202143000 +0000"))?.title, "Show 1")
        XCTAssertEqual(snapshot.current(for: plus, at: d("20261202150000 +0000"))?.title, "Show 2")
        XCTAssertNil(snapshot.current(for: plus, at: d("20261202180000 +0000")))

        XCTAssertEqual(snapshot.upcoming(for: plus, after: d("20261202143000 +0000"), count: 2).map(\.title), ["Show 2", "Show 3"])
        XCTAssertEqual(snapshot.upcoming(for: plus, after: d("20261202150000 +0000"), count: 2).map(\.title), ["Show 3", "Show 4"])

        // Window [14:30, 16:00) overlaps Show 1 and Show 2, NOT Show 3 (starts at 16:00).
        let window = snapshot.programs(for: plus, from: d("20261202143000 +0000"), to: d("20261202160000 +0000"))
        XCTAssertEqual(window.map(\.title), ["Show 1", "Show 2"])
    }

    // MARK: - Live network test (opt-in via ANTENNA_LIVE=1)

    func testLiveGuideMapAndPlusNow() async throws {
        guard ProcessInfo.processInfo.environment["ANTENNA_LIVE"] == "1" else {
            throw XCTSkip("Set ANTENNA_LIVE=1 to run live guide fetch test")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let map = try GuideMap.load(from: Self.guideMapURL)
        let store = GuideSourcesStore(cacheDirectory: dir, mapURL: Self.guideMapURL)
        let snapshot = await store.ensureLoaded(sourceCodes: map.referencedSourceCodes)

        var resolving = 0
        for row in map.rows {
            let count = snapshot.programCount(source: row.source, sourceChannel: row.sourceChannel)
            if count > 0 { resolving += 1 }
            print("row \(row.iptvChannel)/\(row.feed ?? "any") \(row.source):\(row.sourceChannel) programs=\(count)")
        }
        print("LIVE guide-map: mapped=\(map.rows.count) resolving=\(resolving)")

        let plusSeed = try XCTUnwrap(Seed.channels.first { $0.id == "bloomberg-plus" })
        let now = Date()
        let plusNow = snapshot.current(for: plusSeed, at: now)
        if let plusNow {
            print("LIVE plus-now: \(plusNow.title) \(plusNow.start)-\(plusNow.stop)")
        } else {
            print("LIVE plus-now: <none> \(now)-\(now)")
        }

        XCTAssertEqual(resolving, map.rows.count)
        XCTAssertFalse(plusNow?.title.isEmpty ?? true)
    }
}
