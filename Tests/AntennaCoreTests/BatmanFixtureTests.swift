import CoreGraphics
import Foundation
import XCTest
@testable import AntennaCore

final class BatmanFixtureTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Country: Decodable, Equatable {
            struct Channel: Decodable, Equatable { let id: String; let language: String }
            let name: String
            let channels: [Channel]
        }
        struct LayoutCase: Decodable {
            let width: Double, height: Double
            let columns: Int, rows: Int
            /// Set when the size is fractional (dp from whole pixels): coverage is checked on the pixel layout.
            let pixelWidth: Double?, pixelHeight: Double?
        }
        let coreCount: Int
        let countries: [Country]
        let layoutCases: [LayoutCase]
    }

    func testFixtureParity() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: root.appendingPathComponent("Resources/batman-lineup.json")))
        let countries = BatmanLineup.countries.map { country in
            Fixture.Country(name: country.name, channels: country.channels.map { .init(id: $0.id, language: $0.language) })
        }
        XCTAssertEqual(fixture.coreCount, BatmanLineup.coreCount)
        XCTAssertEqual(fixture.countries, countries)
        var mutated = fixture.countries
        mutated.swapAt(0, 1)
        XCTAssertNotEqual(mutated, countries)
        for item in fixture.layoutCases {
            let size = CGSize(width: item.width, height: item.height)
            let grid = BatmanLayout.grid(for: size)
            XCTAssertEqual(grid.columns, item.columns)
            XCTAssertEqual(grid.rows, item.rows)
            let pixels = CGSize(width: item.pixelWidth ?? item.width, height: item.pixelHeight ?? item.height)
            XCTAssertTrue(BatmanLayout.coversExactly(BatmanLayout.tileRects(columns: grid.columns, rows: grid.rows, in: pixels), size: pixels))
        }
    }
}
