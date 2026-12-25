import XCTest
@testable import AntennaCore

final class CountryMatcherTests: XCTestCase {
    let options: [(code: String, name: String, flag: String, count: Int)] = [
        ("AE", "United Arab Emirates", "", 5), ("UK", "United Kingdom", "", 9), ("US", "United States", "", 20),
        ("CI", "Côte d'Ivoire", "", 2), ("IN", "India", "", 30), ("ID", "Indonesia", "", 7), ("FR", "France", "", 4),
    ]
    func codes(_ q: String) -> [String] { CountryMatcher.rank(options, query: q).map { $0.code } }

    func testEmptyQueryKeepsOrder() { XCTAssertEqual(codes(""), options.map { $0.code }) }
    func testCodeAndAliasFirst() {
        XCTAssertEqual(codes("us").first, "US")
        XCTAssertEqual(codes("UK").first, "UK")
        XCTAssertEqual(codes("usa").first, "US")
    }
    func testPrefixBeforeSubstring() { XCTAssertEqual(codes("ind"), ["IN", "ID"]) }
    func testWordPrefix() { XCTAssertEqual(codes("kingdom"), ["UK"]) }
    func testDiacriticsIgnored() { XCTAssertEqual(codes("cote"), ["CI"]) }
    func testNoMatch() { XCTAssertEqual(codes("zzz"), []) }

    /// Names and codes as the live channel list spells them.
    private let listed: [(code: String, name: String)] = [
        ("UK", "United Kingdom"), ("US", "United States"), ("TR", "Turkiye"), ("MO", "Macao"), ("MM", "Myanmar"),
    ]
    private let shortcuts = ["britain": "UK", "England": "UK", "gb": "UK", "uk": "UK", "usa": "US",
                             "turkey": "TR", "Macau": "MO", "burma": "MM"]

    func testShortcutsUseTheListsOwnCodes() {
        let rows = listed.map { (code: $0.code, name: $0.name, flag: "", count: 1) }
        for (query, code) in shortcuts {
            XCTAssertEqual(CountryMatcher.rank(rows, query: query).first?.code, code, query)
        }
        for (prefix, code) in [("turke", "TR"), ("engl", "UK"), ("brit", "UK"), ("burm", "MM")] {
            XCTAssertEqual(CountryMatcher.rank(rows, query: prefix).first?.code, code, prefix)
        }
    }

    func testChannelSearchUsesTheSameShortcuts() {
        let channels = listed.map {
            Channel(id: $0.code, name: "Station \($0.code)", country: $0.code, categories: ["news"], streams: [])
        }
        let index = DirectoryIndex.build(channels: channels, data: DirectoryData(),
                                         countries: listed.map { CatalogCountry(code: $0.code, name: $0.name, flag: "") })
        let context = PopularityContext(popular: try! PopularityCatalog(), now: Date())
        for (query, code) in shortcuts {
            let filtered = DirectoryFilter(searchText: query).apply(to: channels, data: DirectoryData(), index: index,
                                                                    favorites: [], hasGuide: { _ in false }, sort: .name)
            XCTAssertEqual(filtered.map(\.id), [code], "guide filter: \(query)")
            XCTAssertEqual(PopularityRanking.rank(channels, query: query, context: context).map(\.id), [code], "ranking: \(query)")
        }
        for (query, code) in [("usa news", "US"), ("england news", "UK"), ("turkey news", "TR")] {
            let filtered = DirectoryFilter(searchText: query).apply(to: channels, data: DirectoryData(), index: index,
                                                                    favorites: [], hasGuide: { _ in false }, sort: .name)
            XCTAssertEqual(filtered.map(\.id), [code], "guide filter: \(query)")
            XCTAssertEqual(PopularityRanking.rank(channels, query: query, context: context).map(\.id), [code], "ranking: \(query)")
        }
    }
}
