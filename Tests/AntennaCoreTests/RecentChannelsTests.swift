import Foundation
import XCTest
@testable import AntennaCore

final class RecentChannelsTests: XCTestCase {
    func testMostRecentFirst() {
        let first = RecentChannels.noteWatched("first", recents: [])
        let second = RecentChannels.noteWatched("second", recents: first)
        XCTAssertEqual(second, ["second", "first"])
        XCTAssertEqual(RecentChannels.barItems(recents: second, favorites: [], current: nil, limit: 30), second)
    }

    func testDeduplicatesAndMovesToFront() {
        XCTAssertEqual(RecentChannels.noteWatched("b", recents: ["a", "b", "a", "c", "b"]), ["b", "a", "c"])
    }

    func testCapsHistoryAt30() {
        var recents: [String] = []
        for i in 0..<35 { recents = RecentChannels.noteWatched("c\(i)", recents: recents) }
        XCTAssertEqual(recents, (5..<35).reversed().map { "c\($0)" })
        XCTAssertEqual(recents.count, 30)
        XCTAssertEqual(RecentChannels.noteWatched("c20", recents: recents).count, 30)
    }

    func testExcludesCurrentAndDeduplicatesBar() {
        XCTAssertEqual(RecentChannels.barItems(recents: ["current", "b", "b", "a", "c"],
                                               favorites: ["current", "favorite"], current: "current", limit: 30),
                       ["b", "a", "c"])
    }

    func testPersistenceRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-recents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = folder.appendingPathComponent("defaults").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let prefs = Preferences(defaults: defaults)
        let favorites = prefs.favorites
        for i in 0..<35 { prefs.noteWatched("c\(i)") }
        prefs.noteWatched("c20")
        defaults.synchronize()
        let reopened = Preferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened.recents, ["c20"] + (5..<35).reversed().filter { $0 != 20 }.map { "c\($0)" })
        XCTAssertEqual(reopened.lastChannelID, "c20")
        XCTAssertEqual(reopened.favorites, favorites)
        XCTAssertEqual(defaults.stringArray(forKey: "recents"), reopened.recents)
    }

    func testFavoritesFillToThreeAfterRecentsWithoutDuplicates() {
        XCTAssertEqual(RecentChannels.barItems(recents: ["current", "recent", "recent"],
                                               favorites: ["current", "recent", "f2", "f2", "f1", "f3"],
                                               current: "current", limit: 30), ["recent", "f2", "f1"])
        XCTAssertEqual(RecentChannels.barItems(recents: ["a", "b"], favorites: ["b", "c", "d"],
                                               current: nil, limit: 30), ["a", "b", "c"])
        XCTAssertEqual(RecentChannels.barItems(recents: [], favorites: ["z", "a", "b", "c"],
                                               current: nil, limit: 30), ["z", "a", "b"])
    }

    func testNoFavoritesAfterThreeRecentsAndLimitKeepsPrefix() {
        let recents = ["d", "c", "b", "a"]
        XCTAssertEqual(RecentChannels.barItems(recents: recents, favorites: ["favorite"], current: nil, limit: 30), recents)
        XCTAssertEqual(RecentChannels.barItems(recents: recents, favorites: [], current: nil, limit: 2), ["d", "c"])
        XCTAssertEqual(RecentChannels.barItems(recents: recents, favorites: [], current: nil, limit: 0), [])
        XCTAssertEqual(RecentChannels.barItems(recents: recents, favorites: [], current: nil, limit: -1), [])
    }

    func testBarCanShowMoreThanSixRecents() {
        let recents = (1...12).map { "c\($0)" }
        XCTAssertEqual(RecentChannels.barItems(recents: recents, favorites: [], current: nil, limit: 30), recents)
    }

    func testEmptyEverything() {
        XCTAssertEqual(RecentChannels.barItems(recents: [], favorites: [], current: nil, limit: 30), [])
    }
}
