import XCTest
@testable import AntennaCore

final class QuickSwitchRankingTests: XCTestCase {
    private func channel(
        _ id: String,
        _ name: String,
        altNames: [String] = [],
        country: String? = nil,
        categories: [String] = []
    ) -> Channel {
        Channel(id: id, name: name, altNames: altNames, country: country, categories: categories, streams: [])
    }

    func testCNComesBeforeCinema() {
        let rows = [
            channel("cinema-plain", "Cinema"),
            channel("cinema-cn", "Cinema", country: "CN"),
            channel("cnbc", "CNBC Asia"),
            channel("cnn-intl", "CNN International"),
            channel("cnn", "CNN"),
        ]
        let ranked = QuickSwitchRanking.rank(rows, query: "cn", favorites: [])
        XCTAssertEqual(ranked.map(\.id), ["cnn", "cnbc", "cnn-intl", "cinema-cn"])
        XCTAssertFalse(ranked.contains { $0.id == "cinema-plain" })
    }

    func testMatchingFavoriteComesFirstAndNonMatchingFavoriteIsExcluded() {
        let rows = [
            channel("exact", "CNN"),
            channel("prefix-fav", "CNN International"),
            channel("nonmatch-fav", "Bloomberg TV"),
        ]
        let ranked = QuickSwitchRanking.rank(
            rows,
            query: "cnn",
            favorites: ["nonmatch-fav", "prefix-fav"]
        )
        XCTAssertEqual(ranked.map(\.id), ["prefix-fav", "exact"])
    }

    func testQualityOrderExactThenPrefixThenWordPrefixThenSubstringThenOther() {
        let rows = [
            channel("other", "Global Feed", altNames: ["Alpha Channel"], country: "US", categories: ["news"]),
            channel("substring", "MyAlphaTV"),
            channel("word-prefix", "World Alpha News"),
            channel("prefix", "Alpha News"),
            channel("exact", "Alpha"),
        ]
        let ranked = QuickSwitchRanking.rank(rows, query: "alpha", favorites: [])
        XCTAssertEqual(ranked.map(\.id), ["exact", "prefix", "word-prefix", "substring", "other"])
    }

    func testTiesByShorterNameThenName() {
        let rows = [
            channel("b-long", "CN Bravo"),
            channel("a-long", "CN Alpha"),
            channel("b-short", "CNB"),
            channel("a-short", "CNA"),
        ]
        let ranked = QuickSwitchRanking.rank(rows, query: "cn", favorites: [])
        XCTAssertEqual(ranked.map(\.id), ["a-short", "b-short", "a-long", "b-long"])
    }

    func testEmptyQueryReturnsFavoritesInOrder() {
        let rows = [
            channel("a", "Alpha"),
            channel("b", "Beta"),
            channel("c", "Gamma"),
        ]
        let ranked = QuickSwitchRanking.rank(rows, query: "   ", favorites: ["c", "missing", "a", "c"])
        XCTAssertEqual(ranked.map(\.id), ["c", "a"])
    }

    func testDiacriticFoldingAndMultiTokenAcrossFields() {
        let rows = [
            channel("tele", "Tele One", country: "US", categories: ["news"]),
            channel("other", "Tele Two", country: "FR", categories: ["sports"]),
        ]
        XCTAssertEqual(QuickSwitchRanking.rank(rows, query: "telé", favorites: []).map(\.id), ["tele", "other"])
        XCTAssertEqual(QuickSwitchRanking.rank(rows, query: "telé us news", favorites: []).map(\.id), ["tele"])
    }

    func testTimingOn12000SyntheticRows() {
        let categories = ["news", "business", "sports", "movies", "music"]
        let countries = ["US", "GB", "FR", "DE", "JP"]
        var rows: [Channel] = []
        rows.reserveCapacity(12_000)
        for i in 0..<12_000 {
            let name: String
            switch i {
            case 4200: name = "CNN"
            case 8400: name = "CNBC World"
            default: name = "Synthetic Channel \(i)"
            }
            rows.append(channel(
                "synth-\(i)",
                name,
                altNames: ["Alt \(i)"],
                country: countries[i % countries.count],
                categories: [categories[i % categories.count]]
            ))
        }

        // Prime lazy fold cache (realistic interactive usage after catalog load / first keystroke).
        _ = QuickSwitchRanking.rank(rows, query: "c", favorites: ["synth-10", "synth-20"])

        let clock = ContinuousClock()
        var results: [Channel] = []
        // Best of 5 warm runs: one keystroke's cost, not the machine's momentary load.
        var ms = Double.infinity
        for _ in 0..<5 {
            let elapsed = clock.measure {
                results = QuickSwitchRanking.rank(rows, query: "cn", favorites: ["synth-8400"])
            }
            ms = min(ms, Double(elapsed.components.seconds) * 1000.0
                + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0)
        }
        print(String(format: "QuickSwitchRanking 12,000 rows timing: %.2f ms", ms))

        XCTAssertEqual(results.first?.id, "synth-8400")
        XCTAssertTrue(results.contains { $0.id == "synth-4200" })
        XCTAssertLessThan(ms, timingBudget(20))
    }
}
