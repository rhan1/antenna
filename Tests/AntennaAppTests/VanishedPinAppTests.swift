import AntennaCore
import XCTest
@testable import Antenna

// bar-18
@MainActor
final class VanishedPinAppTests: XCTestCase {
    func testAVanishedPinGivesWayBeforeALiveOne() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "b", "gone", "c"]
        let model = sandbox.makeModel(channels: ["a", "b", "c", "d"].map { testChannel($0, deadURL) })
        model.togglePinned("d")
        XCTAssertEqual(model.pinned, ["a", "b", "c", "d"])
        XCTAssertEqual(Preferences(defaults: sandbox.defaults).pinned, ["a", "b", "c", "d"])
    }

    func testPinsStayWhileTheChannelListIsNotThereYet() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "b", "c", "d"]
        let model = sandbox.makeModel(channels: Seed.channels)
        model.togglePinned(Seed.channels[0].id)
        XCTAssertEqual(model.pinned, ["b", "c", "d", Seed.channels[0].id])
    }

    func testAVanishedPinStaysWhileThereIsRoom() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        Preferences(defaults: sandbox.defaults).pinned = ["a", "gone"]
        let model = sandbox.makeModel(channels: ["a", "d"].map { testChannel($0, deadURL) })
        model.togglePinned("d")
        XCTAssertEqual(model.pinned, ["a", "gone", "d"])
    }
}

/// The public list as its server sends it; a test changes the stations and addresses between two fetches.
private final class ChangingList: CatalogFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: String] = [:]
    func fetch(_ name: String) async throws -> Data { Data(lock.withLock { files[name] ?? "[]" }.utf8) }

    /// `stations` and `feeds` are the JSON rows of channels.json and feeds.json; `addresses` are (station, "station@feed" or nil, title, address).
    func set(_ stations: [String], feeds: [String] = [], _ addresses: [(String?, String, String)]) {
        let rows = addresses.map { station, title, address in
            #"{\#(station.map { #""channel":"\#($0.replacingOccurrences(of: "@", with: #"","feed":""#))","# } ?? "")"title":"\#(title)","url":"http://localhost:1/\#(address).m3u8"}"#
        }
        lock.withLock { files = ["channels": "[" + stations.joined(separator: ",") + "]", "feeds": "[" + feeds.joined(separator: ",") + "]", "streams": "[" + rows.joined(separator: ",") + "]"] }
    }
}

// guide-23
@MainActor
final class MovedChannelAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var list: ChangingList!
    private var store: CatalogStore!
    private var prefs: Preferences { Preferences(defaults: sandbox.defaults) }

    override func setUp() async throws {
        sandbox = try AppSandbox()
        list = ChangingList()
        store = CatalogStore(cacheDirectory: sandbox.folder, fetcher: list)
    }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func refresh(_ model: AppModel) async {
        model.refreshCatalogIfNeeded(force: true)
        await model.catalogRefreshTask?.value
    }

    private func id(_ model: AppModel, _ name: String) throws -> String {
        try XCTUnwrap(model.catalog.channels.first { $0.name == name }?.id)
    }

    func testStarPinRecentAndStartChannelFollowTheSuccessor() async throws {
        list.set([#"{"id":"a"}"#, #"{"id":"old"}"#, #"{"id":"b"}"#], [("a", "", "a"), ("old", "", "old"), ("b", "", "b")])
        prefs.favorites = ["a@main", "old@main", "b@main"]
        prefs.pinned = ["b@main", "old@main", "a@main"]
        prefs.recents = ["old@main", "b@main"]
        prefs.lastChannelID = "old@main"
        let model = sandbox.makeModel(store: store)
        await refresh(model)
        XCTAssertEqual(model.favorites, ["a@main", "old@main", "b@main"])

        // Two steps at once: "old" became "middle", which closed too.
        list.set([#"{"id":"a"}"#, #"{"id":"old","closed":"2026-01-01","replaced_by":"middle"}"#,
                  #"{"id":"middle","closed":"2026-02-01","replaced_by":"new"}"#, #"{"id":"new","name":"Another name"}"#, #"{"id":"b"}"#],
                 [("a", "", "a"), ("old", "", "old"), ("new", "", "new"), ("b", "", "b")])
        await refresh(model)
        XCTAssertEqual(model.favorites, ["a@main", "new@main", "b@main"])
        XCTAssertEqual(model.pinned, ["b@main", "new@main", "a@main"])
        XCTAssertEqual(model.recents, ["new@main", "b@main"])
        XCTAssertEqual(prefs.favorites, model.favorites)
        XCTAssertEqual(prefs.pinned, model.pinned)
        XCTAssertEqual(prefs.recents, model.recents)
        XCTAssertEqual(prefs.lastChannelID, "new@main")
    }

    func testTheNextStartFollowsWithTheSavedList() async throws {
        list.set([#"{"id":"old","closed":"2026-01-01","replaced_by":"new"}"#, #"{"id":"new"}"#], [("new", "", "new")])
        _ = try await store.refresh(force: true)
        prefs.favorites = ["old@main"]
        prefs.lastChannelID = "old@main"
        let model = sandbox.makeModel(store: store)
        XCTAssertEqual(model.favorites, ["new@main"])
        model.setCatalogForTesting(store.loadCached())
        model.playLaunchChannel()
        XCTAssertEqual(model.current?.id, "new@main")
    }

    func testAStarFollowsTheOnlyRowWithItsName() async throws {
        let model = sandbox.makeModel(store: store)
        list.set([#"{"id":"a"}"#], [("a", "", "a"), (nil, "Headlines", "one")])
        await refresh(model)
        let old = try id(model, "Headlines")
        prefs.favorites = []
        for id in ["a@main", old] { model.toggleFavorite(id) }
        model.togglePinned(old)

        list.set([#"{"id":"a"}"#], [("a", "", "a"), (nil, "Headlines", "two")])
        await refresh(model)
        let new = try id(model, "Headlines")
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(model.favorites, ["a@main", new])
        XCTAssertEqual(model.pinned, [new])
    }

    func testTwoRowsWithTheNameAreNoMatchAndTheStarComesBack() async throws {
        let model = sandbox.makeModel(store: store)
        list.set([], [(nil, "Headlines", "one")])
        await refresh(model)
        let old = try id(model, "Headlines")
        prefs.favorites = []
        model.toggleFavorite(old)

        list.set([], [(nil, "Headlines", "two"), (nil, "Headlines", "three")])
        await refresh(model)
        XCTAssertEqual(model.favorites, [old])
        XCTAssertEqual(model.favoriteChannels, [])

        list.set([], [(nil, "Headlines", "one"), (nil, "Headlines", "three")])
        await refresh(model)
        XCTAssertEqual(model.favoriteChannels.map(\.id), [old])
        // The other channel of that name was there all along: it is not this one under a new id.
        list.set([], [(nil, "Headlines", "three"), (nil, "Other", "four")])
        await refresh(model)
        XCTAssertEqual(model.favorites, [old])
    }

    func testNoDoubleEntryWhenTheNewIDIsAlreadySaved() async throws {
        list.set([#"{"id":"old","closed":"2026-01-01","replaced_by":"new"}"#, #"{"id":"new"}"#, #"{"id":"b"}"#], [("new", "", "new"), ("b", "", "b")])
        prefs.favorites = ["old@main", "b@main", "new@main"]
        prefs.pinned = ["b@main", "old@main", "new@main"]
        prefs.recents = ["new@main", "b@main", "old@main"]
        let model = sandbox.makeModel(store: store)
        await refresh(model)
        XCTAssertEqual(model.favorites, ["new@main", "b@main"])
        XCTAssertEqual(model.pinned, ["b@main", "new@main"])
        XCTAssertEqual(model.recents, ["new@main", "b@main"])
    }

    func testACircleOfSuccessorsEndsAndTheStarStays() async {
        list.set([#"{"id":"x","closed":"2026-01-01","replaced_by":"y"}"#, #"{"id":"y","closed":"2026-01-01","replaced_by":"x"}"#,
                  #"{"id":"z","closed":"2026-01-01","replaced_by":"z"}"#, #"{"id":"b"}"#], [("b", "", "b")])
        prefs.favorites = ["x@main", "z@main", "b@main"]
        let model = sandbox.makeModel(store: store)
        await refresh(model)
        XCTAssertEqual(model.favorites, ["x@main", "z@main", "b@main"])
        XCTAssertEqual(model.favoriteChannels.map(\.id), ["b@main"])
    }

    func testABrokenOrBuiltInListMovesNothing() async throws {
        let model = sandbox.makeModel(store: store)
        let names = ["a", "b", "c", "d"]
        let stations = names.map { #"{"id":"\#($0)","name":"Station \#($0)"}"# }
        list.set(stations, names.map { ($0, "", $0) })
        await refresh(model)
        prefs.favorites = []
        for name in names { model.toggleFavorite(name + "@main") }
        let saved = model.favorites

        // The station file came back empty: only an address without a station is left, with a familiar name.
        list.set([], [(nil, "Station a", "other")])
        await refresh(model)
        XCTAssertNotNil(model.catalog.channels.first { $0.name == "Station a" })
        XCTAssertEqual(model.favorites, saved)
        model.setCatalogForTesting(Catalog(channels: Seed.channels))
        XCTAssertEqual(model.favorites, saved)

        list.set(stations, names.map { ($0, "", $0) })
        await refresh(model)
        XCTAssertEqual(model.favoriteChannels.map(\.id), saved)
    }

    /// The app starts again with the list that the last fetch saved.
    private func nextLaunch() -> AppModel {
        let model = sandbox.makeModel(store: store)
        model.setCatalogForTesting(store.loadCached())
        return model
    }

    private let twoFeeds = [#"{"channel":"x","id":"East","is_main":true}"#, #"{"channel":"x","id":"West","name":"West"}"#]
    private let xStations = [#"{"id":"x","name":"X"}"#, #"{"id":"a"}"#, #"{"id":"b"}"#, #"{"id":"c"}"#]
    private let others: [(String?, String, String)] = [("a", "", "a"), ("b", "", "b"), ("c", "", "c")]

    func testAStarNeverMovesToAnotherFeedThatWasThereAllAlong() async throws {
        let both: [(String?, String, String)] = [("x@East", "X", "east"), ("x@West", "X West", "west")]
        for stars in [["x@East", "x@West"], ["x@East"]] {
            for restart in [false, true] {
                prefs.favorites = stars
                prefs.pinned = ["x@East"]
                var model = sandbox.makeModel(store: store)
                list.set(xStations, feeds: twoFeeds, others + both)
                await refresh(model)
                XCTAssertEqual(try id(model, "X"), "x@East")
                if restart { model = nextLaunch() }

                // The main feed has no address for a day, so the other one is named plain "X".
                list.set(xStations, feeds: twoFeeds, others + [both[1]])
                await refresh(model)
                XCTAssertEqual(try id(model, "X"), "x@West")
                XCTAssertEqual(model.favorites, stars)
                XCTAssertEqual(model.pinned, ["x@East"])
                if restart { model = nextLaunch() }

                list.set(xStations, feeds: twoFeeds, others + both)
                await refresh(model)
                XCTAssertEqual(model.favoriteChannels.map(\.id), stars)
                XCTAssertEqual(model.pinnedChannels.map(\.id), ["x@East"])
            }
        }
    }

    func testAStarNeverMovesByNameOntoASavedID() async throws {
        let model = sandbox.makeModel(store: store)
        list.set(xStations, others + [(nil, "Headlines", "one")])
        await refresh(model)
        let old = try id(model, "Headlines")
        list.set(xStations, others + [(nil, "Headlines", "two")])
        let next = try await store.refresh(force: true)
        let new = try XCTUnwrap(next.channels.first { $0.name == "Headlines" }?.id)
        prefs.favorites = [old, "a@main"]
        model.togglePinned(old)
        prefs.recents = [new]
        await refresh(model)
        XCTAssertEqual(model.favorites, [old, "a@main"])
        XCTAssertEqual(model.pinned, [old])
        XCTAssertEqual(model.recents, [new])
    }

    func testAnEmptyFeedsFileMovesNothing() async throws {
        let model = sandbox.makeModel(store: store)
        list.set(xStations, feeds: twoFeeds, others + [("x", "X", "east")])
        await refresh(model)
        prefs.favorites = []
        model.toggleFavorite("x@East")

        list.set(xStations, others + [("x", "X", "east")])
        await refresh(model)
        XCTAssertEqual(try id(model, "X"), "x@main")
        XCTAssertEqual(model.favorites, ["x@East"])

        list.set(xStations, feeds: twoFeeds, others + [("x", "X", "east")])
        await refresh(model)
        XCTAssertEqual(model.favoriteChannels.map(\.id), ["x@East"])
    }

    func testAListThatShrinksForGoodIsAcceptedAtTheNextStart() async throws {
        let many: [(String?, String, String)] = (0..<40).map { (nil, "Row \($0)", "row\($0)") }
        let few = Array(many.prefix(27))
        prefs.defaults.set(12_000, forKey: "listedChannels")
        var model = sandbox.makeModel(store: store)
        XCTAssertNil(prefs.defaults.object(forKey: "listedChannels"))
        list.set([], many + [(nil, "Headlines", "one")])
        await refresh(model)
        let old = try id(model, "Headlines")
        prefs.favorites = []
        model.toggleFavorite(old)

        list.set([], few + [(nil, "Headlines", "one")])
        await refresh(model)
        model = nextLaunch()
        list.set([], few + [(nil, "Headlines", "two")])
        await refresh(model)
        let new = try id(model, "Headlines")
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(model.favorites, [new])
    }

    func testAListBeforeThePictureKeepsStartChannelStarAndPins() async throws {
        list.set(xStations, others + [("x", "", "x"), (nil, "Headlines", "one")])
        _ = try await store.refresh(force: true)
        let old = try XCTUnwrap(store.loadCached().channels.first { $0.name == "Headlines" }?.id)
        prefs.favorites = [old]
        prefs.pinned = ["a@main", "b@main", "c@main", "x@main"]
        prefs.noteWatched(old)
        let model = nextLaunch()
        model.playLaunchChannel()
        XCTAssertEqual(model.current?.id, old)

        list.set(xStations, others + [("x", "", "x"), (nil, "Headlines", "two")])
        await refresh(model)
        let new = try id(model, "Headlines")
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(model.playerController.channel?.id, old, "it plays on")
        model.play(id: new)
        XCTAssertEqual(model.current?.id, old, "it is the channel that already plays")
        XCTAssertTrue(model.isFavorite(old))
        model.noteWatched(old) // the picture
        XCTAssertEqual(prefs.lastChannelID, new)
        XCTAssertEqual(prefs.recents, [new])
        XCTAssertFalse(model.isPinned(old))
        model.togglePinned(old)
        XCTAssertEqual(model.pinnedChannels.map(\.id), ["b@main", "c@main", "x@main", new])
        XCTAssertTrue(model.isPinned(old))
        model.toggleFavorite(old)
        XCTAssertEqual(model.favorites, [])
        XCTAssertFalse(model.isFavorite(old))

        let next = nextLaunch()
        next.playLaunchChannel()
        XCTAssertEqual(next.current?.id, new)
    }

    func testAPlayingChannelThatIsNotSavedYetIsSavedUnderItsNewID() async throws {
        let model = sandbox.makeModel(store: store)
        list.set(xStations, others + [(nil, "Headlines", "one")])
        await refresh(model)
        let old = try id(model, "Headlines")
        model.play(id: old)
        for address in ["two", "three"] {
            list.set(xStations, others + [(nil, "Headlines", address)])
            await refresh(model)
        }
        model.noteWatched(old)
        XCTAssertEqual(model.recentChannels.map(\.name), ["Headlines"])
        XCTAssertEqual(prefs.lastChannelID, try id(model, "Headlines"))

        model.play(id: "a@main")
        XCTAssertFalse(model.isPinned(old))
        model.noteWatched("a@main")
        XCTAssertEqual(prefs.lastChannelID, "a@main")
    }
}
