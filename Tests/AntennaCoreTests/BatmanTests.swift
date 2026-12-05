import CoreGraphics
import XCTest
@testable import AntennaCore

final class BatmanTests: XCTestCase {
    func testReplacementPrefersRegionAndExcludesChannelVariants() {
        let entries = BatmanLineup.replacementEntries(region: "United Kingdom",
            excluding: ["BBCNews.uk@NorthAmerica", "CNN.us@SD"])
        XCTAssertEqual(entries.first?.id, "SkyNews.ie@SD")
        XCTAssertEqual(entries.prefix(2).map(\.region), ["United Kingdom", "United Kingdom"])
        XCTAssertFalse(entries.contains { BatmanLineup.sameChannel($0.id, "BBCNews.uk@UKHD") })
        XCTAssertFalse(entries.contains { BatmanLineup.sameChannel($0.id, "CNN.us@Other") })
        XCTAssertEqual(entries.dropFirst(2).first?.id, "ABCNewsLive1.us@SD")
        // Positive controls: unused variants remain candidates until their channel is occupied/exhausted.
        XCTAssertTrue(BatmanLineup.replacementEntries(region: "United Kingdom", excluding: []).contains { $0.id == "BBCNews.uk@UKHD" })
        XCTAssertTrue(BatmanLineup.replacementEntries(region: "United Kingdom",
            excluding: BatmanLineup.defaultEntries.map(\.id)).isEmpty)
    }

    func testGrids() {
        for (width, height, columns, rows) in [(1800, 1169, 4, 5), (2220, 1386, 5, 5), (1512, 982, 3, 3), (3840, 2160, 5, 5)] {
            let size = CGSize(width: width, height: height)
            let grid = BatmanLayout.grid(for: size)
            XCTAssertEqual(grid.columns, columns)
            XCTAssertEqual(grid.rows, rows)
            XCTAssertEqual(grid.tiles.count, columns * rows)
            XCTAssertEqual(grid.tileAspect, (Double(width) / Double(columns)) / (Double(height) / Double(rows)), accuracy: 1e-12)
            for tile in grid.tiles {
                XCTAssertEqual(tile.width, CGFloat(width) / CGFloat(columns), accuracy: 1)
                XCTAssertEqual(tile.height, CGFloat(height) / CGFloat(rows), accuracy: 1)
            }
            XCTAssertTrue(BatmanLayout.coversExactly(grid.tiles, size: size))
        }
        XCTAssertEqual(BatmanLayout.grid(for: CGSize(width: 7680, height: 4320)).tiles.count, 25)
        XCTAssertEqual(BatmanLayout.grid(for: CGSize(width: 600, height: 400)).columns, 2)
    }

    func testGappedLayoutFailsUnionCheck() {
        let size = CGSize(width: 1800, height: 1169)
        let tiles = BatmanLayout.grid(for: size).tiles
        XCTAssertTrue(BatmanLayout.coversExactly(tiles, size: size))
        var gap = tiles
        gap[gap.count - 1].size.width -= 1
        XCTAssertFalse(BatmanLayout.coversExactly(gap, size: size))
        var overlap = tiles
        overlap[1].origin.x -= 1
        XCTAssertFalse(BatmanLayout.coversExactly(overlap, size: size))
        var outside = tiles
        outside[0].origin.x = -1
        XCTAssertFalse(BatmanLayout.coversExactly(outside, size: size))
    }

    func testLineup() {
        XCTAssertGreaterThanOrEqual(BatmanLineup.defaultEntries.count, 30)
        let first = BatmanLineup.resolve(count: 14, isPlayable: { _ in true })
        XCTAssertEqual(first.slots.map(\.region), BatmanLineup.regions)
        let fallback = BatmanLineup.resolve(count: 14, isPlayable: { $0 != "CNN.us@SD" })
        XCTAssertEqual(fallback.slots.first?.id, "ABCNewsLive1.us@SD")
        XCTAssertEqual(fallback.skipped, ["CNN.us@SD"])
        let noCanada = BatmanLineup.resolve(count: 14, isPlayable: { $0 != "CBCNewsNetwork.ca@SD" })
        XCTAssertFalse(noCanada.slots.contains { $0.region == "Canada" })
        XCTAssertEqual(noCanada.slots[10].region, "Oceania")
        let overrides = BatmanLineup.resolve(count: 20, overrides: [0: "NHKWorldJapan.jp@HD"], isPlayable: { _ in true }, regionFor: { _ in "Japan" })
        XCTAssertEqual(overrides.slots[0].id, "NHKWorldJapan.jp@HD")
        XCTAssertEqual(overrides.slots[0].region, "Japan")
        XCTAssertEqual(overrides.slots[0].language, "en")
        XCTAssertTrue(overrides.slots[0].isOverride)
        XCTAssertEqual(overrides.slots.filter { BatmanLineup.sameChannel($0.id, "NHKWorldJapan.jp@SD") }.count, 1)
        let rejected = BatmanLineup.resolve(count: 1, overrides: [0: "dead"], isPlayable: { $0 != "dead" })
        XCTAssertEqual(rejected.slots[0].id, "CNN.us@SD")
        XCTAssertEqual(rejected.skipped, ["dead"])
        let thirty = BatmanLineup.resolve(count: 30, isPlayable: { _ in true }).slots
        XCTAssertEqual(thirty.count, 30)
        XCTAssertEqual(Set(thirty.map { $0.id.components(separatedBy: "@")[0] }).count, thirty.count)
    }

    func testGovernor() {
        let start = Date(timeIntervalSince1970: 1000)
        var governor = BandwidthGovernor(tileCount: 4)
        governor.noteFocus(0, at: start)
        governor.noteFocus(1, at: start.addingTimeInterval(1))
        XCTAssertEqual(governor.noteStall(0, at: start), [3])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(1)), [])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(2)), [])
        XCTAssertEqual(governor.levels, [0, 0, 0, 1])
        governor.exempt = 3
        XCTAssertEqual(governor.cap(for: 3), 0)
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(4)), [2])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(8)), [2])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(12)), [2])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(16)), [2])
        XCTAssertEqual(governor.noteStall(0, at: start.addingTimeInterval(20)), [0])
        XCTAssertEqual(governor.levels, [1, 0, 4, 0])
        XCTAssertEqual(governor.tick(now: start.addingTimeInterval(79)), [])
        XCTAssertEqual(governor.tick(now: start.addingTimeInterval(80)), [0, 2])
        XCTAssertEqual(governor.levels, [0, 0, 3, 0])
        XCTAssertEqual(governor.tick(now: start.addingTimeInterval(81)), [])
        XCTAssertEqual(governor.noteStall(-1, at: start), [])
        governor.noteFocus(100, at: start)
        XCTAssertEqual(governor.cap(for: 100), 0)
        governor.resize(tileCount: 6)
        XCTAssertEqual(governor.levels, [0, 0, 3, 0, 0, 0])
        governor.resize(tileCount: 2)
        XCTAssertEqual(governor.levels, [0, 0])
    }

    func testPreferences() {
        let name = "batman-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults: defaults)
        XCTAssertFalse(preferences.batmanCaptions)
        preferences.batmanCaptions = true
        preferences.batmanOverrides = [3: "CNN.us@SD"]
        let reopened = Preferences(defaults: UserDefaults(suiteName: name)!)
        XCTAssertTrue(reopened.batmanCaptions)
        XCTAssertEqual(reopened.batmanOverrides, [3: "CNN.us@SD"])
        defaults.set(["bad": "bad", "3": "CNN.us@SD"], forKey: "batmanLineupOverrides")
        XCTAssertEqual(reopened.batmanOverrides, [3: "CNN.us@SD"])
        reopened.batmanOverrides = [:]
        XCTAssertNil(defaults.object(forKey: "batmanLineupOverrides"))
    }
}
