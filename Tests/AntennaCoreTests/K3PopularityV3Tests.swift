import Foundation
import XCTest
@testable import AntennaCore

final class K3PopularResourceV3Tests: XCTestCase {
    private static var popularJSONURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/popular.json")
    }

    func testPopularResourceSchemaAndMinimumCount() throws {
        struct RawRow: Decodable {
            let iptvChannel: String
            let tier: Int
            let preferredFeed: String?
        }
        let data = try Data(contentsOf: Self.popularJSONURL)
        let rows = try JSONDecoder().decode([RawRow].self, from: data)
        XCTAssertGreaterThanOrEqual(rows.count, 150, "popular.json must list at least 150 channels")

        var seen = Set<String>()
        for row in rows {
            XCTAssertFalse(row.iptvChannel.isEmpty)
            XCTAssertFalse(row.iptvChannel.contains("@"), "Curated ID must be station id, not feed id: \(row.iptvChannel)")
            XCTAssertFalse(row.iptvChannel.hasPrefix("stream:"), "Curated ID must not be loose stream: \(row.iptvChannel)")
            XCTAssertTrue((1...3).contains(row.tier), "Tier out of range 1...3 for \(row.iptvChannel): \(row.tier)")
            XCTAssertTrue(seen.insert(row.iptvChannel).inserted, "Duplicate curated id: \(row.iptvChannel)")
        }
    }
}

final class K3PopularityV3Tests: XCTestCase {
    private func makeChannel(
        id: String,
        name: String,
        iptvID: String? = nil,
        streamCount: Int = 1,
        hasLogo: Bool = false,
        country: String? = "US",
        categories: [String] = ["news"],
        isSeed: Bool = false
    ) -> Channel {
        let streams = (0..<streamCount).map {
            StreamSource(url: URL(string: "https://example.test/\(id)/\($0).m3u8")!)
        }
        return Channel(
            id: id,
            name: name,
            country: country,
            categories: categories,
            logoURL: hasLogo ? URL(string: "https://example.test/logo.png") : nil,
            streams: streams,
            iptvChannelID: iptvID,
            isSeed: isSeed
        )
    }

    func testScoreWeightHierarchyRedGreen() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let popular = try PopularityCatalog(rows: [
            .init(iptvChannel: "Tier1.us", tier: 1),
            .init(iptvChannel: "Tier2.us", tier: 2),
            .init(iptvChannel: "Tier3.us", tier: 3),
        ])

        let fav = makeChannel(id: "Fav.us@SD", name: "Fav", iptvID: "Fav.us", streamCount: 1)
        let watched = makeChannel(id: "Watched.us@SD", name: "Watched", iptvID: "Watched.us", streamCount: 1)
        let tier1 = makeChannel(id: "Tier1.us@SD", name: "Tier1", iptvID: "Tier1.us", streamCount: 1)
        let tier2 = makeChannel(id: "Tier2.us@SD", name: "Tier2", iptvID: "Tier2.us", streamCount: 1)
        let tier3 = makeChannel(id: "Tier3.us@SD", name: "Tier3", iptvID: "Tier3.us", streamCount: 1)
        let manyStreams = makeChannel(id: "Many.us@SD", name: "Many", iptvID: "Many.us", streamCount: 8)
        let guided = makeChannel(id: "Guided.us@SD", name: "Guided", iptvID: "Guided.us", streamCount: 1)
        let withLogo = makeChannel(id: "Logo.us@SD", name: "Logo", iptvID: "Logo.us", streamCount: 1, hasLogo: true)
        let plain = makeChannel(id: "Plain.us@SD", name: "Plain", iptvID: "Plain.us", streamCount: 1, hasLogo: false)

        let context = PopularityContext(
            favorites: [fav.id],
            watched: [watched.id: PopularityWatchRecord(count: 1, updatedAt: now)],
            popular: popular,
            guideChannelIDs: [guided.id],
            now: now
        )

        let ordered = [fav, watched, tier1, tier2, tier3, manyStreams, guided, withLogo, plain]
        let scores = ordered.map { PopularityRanking.score($0, context: context) }
        for i in 0..<(scores.count - 1) {
            XCTAssertGreaterThan(scores[i], scores[i + 1], "\(ordered[i].id) should outrank \(ordered[i + 1].id)")
        }
    }

    func testWatchCountDecaysOverThirtyDaysAndPersistsInTempSuite() throws {
        let suitePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("antenna-k3-test-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: suitePath + ".plist") }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suitePath))

        let store = PopularityHistoryStore(defaults: defaults)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try store.noteWatched("CNN.us@SD", at: t0)

        let snap = PopularityHistoryStore(defaults: defaults).snapshot()
        let rec = try XCTUnwrap(snap["CNN.us@SD"])
        XCTAssertEqual(rec.decayedCount(at: t0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(rec.decayedCount(at: t0.addingTimeInterval(30 * 86400)), 0.5, accuracy: 0.0001)
        XCTAssertEqual(rec.decayedCount(at: t0.addingTimeInterval(60 * 86400)), 0.25, accuracy: 0.0001)
    }

    func testPopularPrefixOutranksObscureExactAndMatchesQueryGates() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let popular = try PopularityCatalog(rows: [
            .init(iptvChannel: "CNN.us", tier: 1),
            .init(iptvChannel: "CNBC.us", tier: 1),
            .init(iptvChannel: "BBCNews.uk", tier: 1),
            .init(iptvChannel: "FoxNewsChannel.us", tier: 1),
            .init(iptvChannel: "AlJazeera.qa", tier: 1, preferredFeed: "English"),
            .init(iptvChannel: "BloombergTV.us", tier: 1, preferredFeed: "Plus"),
        ])

        let channels = [
            makeChannel(id: "CN.xx@SD", name: "CN", iptvID: "CN.xx", country: "XX"),
            makeChannel(id: "CNN.us@SD", name: "CNN", iptvID: "CNN.us", streamCount: 4),
            makeChannel(id: "CNBC.us@SD", name: "CNBC", iptvID: "CNBC.us", streamCount: 2),
            makeChannel(id: "BBC.xx@SD", name: "BBC", iptvID: "BBC.xx", country: "XX"),
            makeChannel(id: "BBCNews.uk@HD", name: "BBC News", iptvID: "BBCNews.uk", streamCount: 8, country: "GB"),
            makeChannel(id: "Fox.xx@SD", name: "Fox", iptvID: "Fox.xx", country: "XX"),
            makeChannel(id: "FoxNewsChannel.us@SD", name: "Fox News", iptvID: "FoxNewsChannel.us", streamCount: 3),
            makeChannel(id: "AlJazeera.qa@Arabic", name: "Al Jazeera Arabic", iptvID: "AlJazeera.qa", country: "QA"),
            makeChannel(id: "AlJazeera.qa@English", name: "Al Jazeera English", iptvID: "AlJazeera.qa", country: "QA"),
            makeChannel(id: Seed.firstLaunchChannelID, name: "BloombergTV.us@Plus", iptvID: "BloombergTV.us", streamCount: 6, isSeed: true),
            makeChannel(id: "bloomberg-us", name: "Bloomberg TV US", iptvID: "BloombergTV.us", streamCount: 3, isSeed: true),
        ]

        let context = PopularityContext(popular: popular, now: now)

        // Popular prefix/word-prefix ("CNN", "CNBC") outranks obscure exact match ("CN").
        let cn = PopularityRanking.rank(channels, query: "cn", context: context)
        XCTAssertEqual(cn.first?.name, "CNN")
        XCTAssertTrue(cn.prefix(3).contains { $0.name == "CNBC" })
        XCTAssertGreaterThan(cn.firstIndex { $0.name == "CN" } ?? -1, 1)

        XCTAssertTrue(PopularityRanking.rank(channels, query: "bbc", context: context).prefix(2).contains { $0.name == "BBC News" })
        XCTAssertTrue(PopularityRanking.rank(channels, query: "fox", context: context).prefix(3).contains { $0.name == "Fox News" })
        XCTAssertEqual(PopularityRanking.rank(channels, query: "al j", context: context).first?.name, "Al Jazeera English")
        XCTAssertEqual(PopularityRanking.rank(channels, query: "bloom", context: context).first?.name, "BloombergTV.us@Plus")
    }

    func testEmptyQueryPreservesFavoriteOrderThenPopularityAndUnavailableLast() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let popular = try PopularityCatalog(rows: [.init(iptvChannel: "CNN.us", tier: 1)])
        let a = makeChannel(id: "A.us@SD", name: "Alpha", iptvID: "A.us")
        let b = makeChannel(id: "B.us@SD", name: "Beta", iptvID: "B.us")
        let cnn = makeChannel(id: "CNN.us@SD", name: "CNN", iptvID: "CNN.us")
        let dead = makeChannel(id: "Dead.us@SD", name: "Dead", iptvID: "Dead.us")

        let context = PopularityContext(
            favorites: [b.id, a.id],
            popular: popular,
            unavailableChannelIDs: [dead.id],
            now: now
        )
        let ranked = PopularityRanking.rank([dead, a, cnn, b], query: "", context: context)
        XCTAssertEqual(ranked.map(\.id), [b.id, a.id, cnn.id, dead.id])
    }

    func testCatalogValidationRejectsBadRows() {
        XCTAssertThrowsError(try PopularityCatalog(rows: [.init(iptvChannel: "CNN.us@SD", tier: 1)]))
        XCTAssertThrowsError(try PopularityCatalog(rows: [.init(iptvChannel: "CNN.us", tier: 4)]))
        XCTAssertThrowsError(try PopularityCatalog(rows: [
            .init(iptvChannel: "CNN.us", tier: 1),
            .init(iptvChannel: "CNN.us", tier: 2),
        ]))
    }
}
