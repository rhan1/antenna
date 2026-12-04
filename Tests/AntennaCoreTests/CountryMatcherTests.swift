import XCTest
@testable import AntennaCore

final class CountryMatcherTests: XCTestCase {
    let options: [(code: String, name: String, flag: String, count: Int)] = [
        ("AE", "United Arab Emirates", "", 5), ("GB", "United Kingdom", "", 9), ("US", "United States", "", 20),
        ("CI", "Côte d'Ivoire", "", 2), ("IN", "India", "", 30), ("ID", "Indonesia", "", 7), ("FR", "France", "", 4),
    ]
    func codes(_ q: String) -> [String] { CountryMatcher.rank(options, query: q).map { $0.code } }

    func testEmptyQueryKeepsOrder() { XCTAssertEqual(codes(""), options.map { $0.code }) }
    func testCodeAndAliasFirst() {
        XCTAssertEqual(codes("us").first, "US")
        XCTAssertEqual(codes("UK").first, "GB")
        XCTAssertEqual(codes("usa").first, "US")
    }
    func testPrefixBeforeSubstring() { XCTAssertEqual(codes("ind"), ["IN", "ID"]) }
    func testWordPrefix() { XCTAssertEqual(codes("kingdom"), ["GB"]) }
    func testDiacriticsIgnored() { XCTAssertEqual(codes("cote"), ["CI"]) }
    func testNoMatch() { XCTAssertEqual(codes("zzz"), []) }
}
