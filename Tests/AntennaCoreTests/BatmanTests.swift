import CoreGraphics
import XCTest
@testable import AntennaCore

final class BatmanTests: XCTestCase {
    func testReplacementPrefersCountryThenSpareCountries() {
        let wall = BatmanLineup.resolve(count: 20, isPlayable: { _ in true }).slots.map(\.id)
        XCTAssertTrue(wall.contains("BBCNews.uk@NorthAmerica"))
        let entries = BatmanLineup.replacementEntries(region: "United Kingdom", excluding: wall)
        XCTAssertEqual(entries.first?.id, "SkyNews.ie@SD")
        XCTAssertFalse(entries.contains { BatmanLineup.sameChannel($0.id, "BBCNews.uk@UKHD") })
        XCTAssertFalse(entries.contains { BatmanLineup.sameChannel($0.id, "CNNInternational.us@Other") })
        // After the slot's own country: a country not yet on the wall, never a second US channel.
        XCTAssertEqual(entries.dropFirst().first?.id, "ArirangTV.kr@HD")
        let occupied = wall.filter { $0 != "RT.ru@HD" }
        let russia = BatmanLineup.replacementEntries(region: "Russia", excluding: occupied, failed: ["RT.ru@HD"])
        XCTAssertEqual(russia.prefix(2).map(\.id), ["RT.ru@SD", "360News.ru@SD"])
        XCTAssertEqual(russia.dropFirst(2).first?.region, "South Korea")
        XCTAssertFalse(russia.contains { $0.id == "RT.ru@HD" })
        XCTAssertEqual(BatmanLineup.replacementEntries(region: "Russia", excluding: wall).first?.id, "360News.ru@SD")
        XCTAssertEqual(russia.first(where: { $0.region == "United States" })?.id, "NBCNewsNOW.us@SD")
        XCTAssertLessThan(russia.firstIndex { $0.region == "Italy" } ?? -1, russia.firstIndex { $0.region == "United States" } ?? -1)
        // Positive controls: unused variants remain candidates until their channel is occupied/exhausted.
        XCTAssertTrue(BatmanLineup.replacementEntries(region: "United Kingdom", excluding: []).contains { $0.id == "BBCNews.uk@NorthAmerica" })
        XCTAssertTrue(BatmanLineup.replacementEntries(region: "United Kingdom",
            excluding: BatmanLineup.defaultEntries.map(\.id)).isEmpty)
    }

    func testRefillKeepsShownTilesAndFillsOnlyEmptyOnes() {
        // Mexico was skipped at the opening, so everything after it moved up one tile.
        let shown = [0: "CNNInternational.us@NorthAmerica", 1: "RecordNews.br@SD", 2: "BBCNews.uk@NorthAmerica", 3: "France24.fr@English"]
        func ids(_ count: Int, _ shown: [Int: String], _ overrides: [Int: String] = [:], dead: Set<String> = []) -> [String] {
            BatmanLineup.refill(count: count, shown: shown, overrides: overrides, isPlayable: { !dead.contains($0) },
                                regionFor: { id in BatmanLineup.defaultEntries.first { $0.id == id }?.region }).slots.map(\.id)
        }
        XCTAssertEqual(ids(4, shown, dead: Set(shown.values)), (0..<4).map { shown[$0]! })
        XCTAssertEqual(ids(4, shown, [0: "Custom.xx@SD"]), ["Custom.xx@SD"] + (1..<4).map { shown[$0]! })
        // His pick was on tile 1: only that tile changes, and its own country comes first.
        XCTAssertEqual(ids(4, shown, [3: "RecordNews.br@SD"]), [shown[0]!, "MilenioTelevision.mx@SD", shown[2]!, "RecordNews.br@SD"])
        // Tile 2's own country already sits on tile 1: the missing country, not a second Brazilian or British channel.
        XCTAssertEqual(ids(4, shown.filter { $0.key != 2 })[2], "MilenioTelevision.mx@SD")
        // Mexico stays silent and three tiles are empty: one tile per country, no second British channel.
        XCTAssertEqual(ids(4, [0: shown[0]!], dead: ["MilenioTelevision.mx@SD", "Canal44.mx@SD"]), (0..<4).map { shown[$0]! })
        // A larger wall fills the new tiles only.
        XCTAssertEqual(Array(ids(6, shown).prefix(4)), (0..<4).map { shown[$0]! })
        XCTAssertEqual(ids(6, shown).count, 6)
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
        let core = ["United States", "Mexico", "Brazil", "United Kingdom", "France", "Germany", "Russia", "Ukraine",
                    "Qatar", "Saudi Arabia", "Israel", "Turkey", "Iran", "South Africa", "Egypt",
                    "China", "Japan", "India", "Singapore", "Australia"]
        let extras = ["South Korea", "Nigeria", "Indonesia", "Spain", "Kenya", "Italy"]
        XCTAssertEqual(BatmanLineup.coreCountries, core)
        XCTAssertEqual(BatmanLineup.extraCountries, extras)
        XCTAssertFalse(BatmanLineup.regions.contains("Canada"))
        XCTAssertFalse(BatmanLineup.defaultEntries.contains { ["CBCNewsNetwork.ca@SD", "ABCNewsLive1.us@SD", "CNN.us@SD"].contains($0.id) })
        // The laptop screen fits exactly the core countries; bigger screens add extras in rank order; smaller ones keep core order.
        let laptopTiles = BatmanLayout.grid(for: CGSize(width: 1800, height: 1169)).tiles.count
        XCTAssertEqual(laptopTiles, 20)
        let laptop = BatmanLineup.resolve(count: laptopTiles, isPlayable: { _ in true })
        XCTAssertEqual(laptop.slots.map(\.region), core)
        XCTAssertEqual(laptop.slots.first?.id, "CNNInternational.us@NorthAmerica")
        let projector = BatmanLineup.resolve(count: BatmanLayout.grid(for: CGSize(width: 3840, height: 2160)).tiles.count, isPlayable: { _ in true })
        XCTAssertEqual(projector.slots.map(\.region), core + extras.prefix(5))
        XCTAssertEqual(BatmanLineup.resolve(count: 9, isPlayable: { _ in true }).slots.map(\.region), Array(core.prefix(9)))
        // A dead first channel falls back within its country; a country with nothing playable yields to the next one.
        let fallback = BatmanLineup.resolve(count: 20, isPlayable: { !$0.hasPrefix("CNNInternational.us@") })
        XCTAssertEqual(fallback.slots.first?.id, "NBCNewsNOW.us@SD")
        XCTAssertEqual(fallback.skipped, ["CNNInternational.us@NorthAmerica", "CNNInternational.us@Europe"])
        let noRussia = BatmanLineup.resolve(count: 20, isPlayable: { !["RT.ru@HD", "RT.ru@SD", "360News.ru@SD"].contains($0) })
        XCTAssertFalse(noRussia.slots.contains { $0.region == "Russia" })
        XCTAssertEqual(noRussia.slots[6].region, "Ukraine")
        XCTAssertEqual(noRussia.slots.last?.region, "South Korea")
        let overrides = BatmanLineup.resolve(count: 20, overrides: [0: "NHKWorldJapan.jp@HD"], isPlayable: { _ in true }, regionFor: { _ in "Japan" })
        XCTAssertEqual(overrides.slots[0].id, "NHKWorldJapan.jp@HD")
        XCTAssertEqual(overrides.slots[0].region, "Japan")
        XCTAssertEqual(overrides.slots[0].language, "en")
        XCTAssertTrue(overrides.slots[0].isOverride)
        XCTAssertEqual(overrides.slots.filter { BatmanLineup.sameChannel($0.id, "NHKWorldJapan.jp@SD") }.count, 1)
        let kept = BatmanLineup.resolve(count: 1, overrides: [0: "dead"], isPlayable: { $0 != "dead" })
        XCTAssertEqual(kept.slots[0].id, "dead")
        XCTAssertTrue(kept.slots[0].isOverride)
        XCTAssertEqual(kept.skipped, [])
        let full = BatmanLineup.resolve(count: 25, isPlayable: { _ in true }).slots
        XCTAssertEqual(full.count, 25)
        XCTAssertEqual(Set(full.map { $0.id.components(separatedBy: "@")[0] }).count, full.count)
    }

    func testIsolatedStallsNeverLowerAnotherTile() {
        let start = Date(timeIntervalSince1970: 1000)
        var governor = BandwidthGovernor(tileCount: 20)
        for step in 0..<4 {
            XCTAssertEqual(governor.noteStall(2, at: start.addingTimeInterval(Double(step * 4))), [2])
        }
        XCTAssertEqual(governor.noteStall(2, at: start.addingTimeInterval(16)), [])
        XCTAssertEqual(governor.cap(for: 2), 600_000)
        XCTAssertEqual(governor.levels.filter { $0 > 0 }.count, 1)
        XCTAssertEqual(governor.noteStall(5, at: start.addingTimeInterval(20)), [19])
        XCTAssertEqual(governor.noteStall(5, at: start.addingTimeInterval(76)), [5])
        governor.resize(tileCount: 4)
        governor.resize(tileCount: 20)
        XCTAssertEqual(governor.noteStall(1, at: start.addingTimeInterval(80)), [1])
        governor.exempt = 1
        XCTAssertEqual(governor.noteStall(1, at: start.addingTimeInterval(84)), [])
        XCTAssertEqual(governor.cap(for: 1), 0)
    }

    func testGovernor() {
        let start = Date(timeIntervalSince1970: 1000)
        var governor = BandwidthGovernor(tileCount: 4)
        governor.noteFocus(0, at: start)
        governor.noteFocus(1, at: start.addingTimeInterval(1))
        XCTAssertEqual(governor.noteStall(3, at: start), [3])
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
        // An absolute-path suite keeps test preferences out of ~/Library/Preferences.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("batman-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let name = folder.appendingPathComponent("defaults").path
        let defaults = UserDefaults(suiteName: name)!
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
        defaults.synchronize()
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let leftover = library.appendingPathComponent("Preferences/\(folder.lastPathComponent).plist")
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "the test left a settings file in Library/Preferences")
    }
}
