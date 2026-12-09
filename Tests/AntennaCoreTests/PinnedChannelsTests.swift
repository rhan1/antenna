import Foundation
import XCTest
@testable import AntennaCore

final class PinnedChannelsTests: XCTestCase {
    private func withDefaults(_ body: (UserDefaults, String) throws -> Void) rethrows {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-pins-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = folder.appendingPathComponent("defaults").path
        try body(UserDefaults(suiteName: suite)!, suite)
    }

    func testPinsKeepTheOrderTheyWereAdded() {
        withDefaults { defaults, _ in
            let prefs = Preferences(defaults: defaults)
            XCTAssertEqual(prefs.pinned, [])
            for id in ["c", "a", "b"] { prefs.togglePinned(id) }
            XCTAssertEqual(prefs.pinned, ["c", "a", "b"])
        }
    }

    func testUnpinRemovesOnlyThatChannel() {
        XCTAssertEqual(PinnedChannels.toggled("a", in: ["c", "a", "b"]), ["c", "b"])
        XCTAssertEqual(PinnedChannels.toggled("a", in: ["c", "b"]), ["c", "b", "a"])
    }

    func testFifthPinReplacesTheOldest() {
        XCTAssertEqual(PinnedChannels.toggled("e", in: ["a", "b", "c", "d"]), ["b", "c", "d", "e"])
        XCTAssertEqual(PinnedChannels.normalized(["a", "a", "b", "c", "d", "e"]), ["b", "c", "d", "e"])
    }

    func testPinsPersist() {
        withDefaults { defaults, suite in
            let prefs = Preferences(defaults: defaults)
            for id in ["a", "b", "c", "d", "e"] { prefs.togglePinned(id) }
            XCTAssertEqual(Preferences(defaults: UserDefaults(suiteName: suite)!).pinned, ["b", "c", "d", "e"])
        }
    }

    func testPinsAndFavoritesAreIndependent() {
        withDefaults { defaults, _ in
            let prefs = Preferences(defaults: defaults)
            prefs.favorites = ["x"]
            prefs.togglePinned("a")
            XCTAssertEqual(prefs.favorites, ["x"])
            prefs.toggleFavorite("a")
            prefs.toggleFavorite("a")
            XCTAssertFalse(prefs.isFavorite("a"))
            XCTAssertEqual(prefs.pinned, ["a"])
        }
    }

    func testPinnedChannelsAreNotRepeatedInRecents() {
        XCTAssertEqual(RecentChannels.barItems(recents: ["now", "p1", "r1", "p2", "r2", "r3"], favorites: [],
                                               pinned: ["p1", "p2"], current: "now", limit: 30), ["r1", "r2", "r3"])
        // Nor do they come back as the favorites that fill a short history.
        XCTAssertEqual(RecentChannels.barItems(recents: ["p1", "r1"], favorites: ["p2", "f1", "f2", "f3"],
                                               pinned: ["p1", "p2"], current: nil, limit: 30), ["r1", "f1", "f2"])
    }

    func testPinsTakeTheSpaceBeforeRecents() {
        // Pins come first in the bar, so a narrow bar drops recents before any pin.
        let pins: [CGFloat] = [100, 60, 90, 120], recents: [CGFloat] = [80, 80]
        let tight = HoverBarSpace.plan(width: 400, pillWidths: pins + recents, textIdeal: 300, nowNextFirst: false, spacing: 4, gap: 10)
        XCTAssertEqual(tight.pillCount, 4)
        let tighter = HoverBarSpace.plan(width: 300, pillWidths: pins + recents, textIdeal: 300, nowNextFirst: false, spacing: 4, gap: 10)
        XCTAssertEqual(tighter.pillCount, 3) // never a shorter recent in place of the pin that did not fit
    }
}
