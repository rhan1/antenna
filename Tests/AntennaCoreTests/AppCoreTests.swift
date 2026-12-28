import CoreGraphics
import XCTest
@testable import AntennaCore

/// A fake player that executes the state machine's actions the way PlayerController does.
private final class FakePlayer {
    var machine = PlaybackStateMachine()
    var loads: [Int] = []
    var timerArmed: TimeInterval?
    var stopped = false
    var unavailableShown = false

    func send(_ e: PlaybackStateMachine.Event) {
        for a in machine.handle(e) {
            switch a {
            case .load(let i, _): loads.append(i); stopped = false
            case .armTimer(let t): timerArmed = t
            case .cancelTimer: timerArmed = nil
            case .stopPlayer: stopped = true
            case .showUnavailable: unavailableShown = true
            case .hideUnavailable: unavailableShown = false
            }
        }
    }
}

final class AppCoreTests: XCTestCase {
    // MARK: Frame rules

    private let builtIn = DisplayInfo(name: "Built-in Retina Display", frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), isMain: true)
    private let side = DisplayInfo(name: "Second Display", frame: CGRect(x: -2220, y: 0, width: 2220, height: 1386), isMain: false)

    func testFirstLaunchCenteredOnMainDisplay() {
        XCTAssertEqual(FrameRules.firstLaunchFrame(displays: [builtIn]), CGRect(x: 566, y: 397, width: 668, height: 376))
    }

    func testFrameRestoreAndFallback() {
        let saved = CGRect(x: 100, y: 100, width: 800, height: 450)
        XCTAssertEqual(FrameRules.launchFrame(saved: saved, displays: [builtIn]), saved) // GREEN: on a display, restored
        let offscreen = CGRect(x: -1500, y: 200, width: 668, height: 376) // was on a second display, now detached
        XCTAssertEqual(FrameRules.launchFrame(saved: offscreen, displays: [builtIn]), FrameRules.firstLaunchFrame(displays: [builtIn])) // RED: falls back
        XCTAssertEqual(FrameRules.launchFrame(saved: offscreen, displays: [builtIn, side]), offscreen)
        XCTAssertEqual(FrameRules.launchFrame(saved: nil, displays: [builtIn, side]), FrameRules.firstLaunchFrame(displays: [builtIn]))
        XCTAssertEqual(FrameRules.launchFrame(saved: CGRect(x: 10, y: 10, width: 100, height: 56), displays: [builtIn]),
                       FrameRules.firstLaunchFrame(displays: [builtIn])) // below the minimum size
    }

    // MARK: Mute button geometry

    func testMuteButtonGeometry668() {
        let r = MuteButtonGeometry.rect(in: CGSize(width: 668, height: 376))
        // side = floor(376 * 0.085) = 31, margin = floor(376 * 0.03) = 11
        XCTAssertEqual(r, CGRect(x: 668 - 11 - 31, y: 376 - 11 - 31, width: 31, height: 31))
        XCTAssertTrue(r.contains(CGPoint(x: 640, y: 350)))   // bottom-right is a hit
        XCTAssertFalse(r.contains(CGPoint(x: 20, y: 350)))   // bottom-left is not
        XCTAssertFalse(r.contains(CGPoint(x: 640, y: 20)))   // top-right is not
        XCTAssertEqual(MuteButtonGeometry.backgroundOpacity, 0.56, accuracy: 0.01)
    }

    func testMuteButtonGeometry1336() {
        let r = MuteButtonGeometry.rect(in: CGSize(width: 1336, height: 752))
        // side = floor(752 * 0.085) = 63, margin = floor(752 * 0.03) = 22
        XCTAssertEqual(r, CGRect(x: 1336 - 22 - 63, y: 752 - 22 - 63, width: 63, height: 63))
        XCTAssertTrue(r.contains(CGPoint(x: 1290, y: 700)))
        XCTAssertFalse(r.contains(CGPoint(x: 668, y: 376)))
    }

    // MARK: Hover zone

    func testHoverZone() {
        let size = CGSize(width: 668, height: 376)
        XCTAssertEqual(HoverZone.barZone(in: size).height, 53) // 14 % of 376 = 52.6 -> 53
        XCTAssertTrue(HoverZone.showsBar(at: CGPoint(x: 334, y: 20), in: size))   // top strip: bar
        XCTAssertFalse(HoverZone.showsBar(at: CGPoint(x: 334, y: 188), in: size)) // mid-video: no bar
        XCTAssertFalse(HoverZone.showsBar(at: CGPoint(x: 640, y: 350), in: size)) // over the mute button: no bar
        XCTAssertFalse(HoverZone.showsBar(at: nil, in: size))                     // pointer outside
        XCTAssertEqual(HoverZone.barZone(in: CGSize(width: 320, height: 180)).height, 40) // minimum 40 pt
        XCTAssertTrue(HoverZone.showsMuteButton(pointerInside: true, muted: false))
        XCTAssertTrue(HoverZone.showsMuteButton(pointerInside: false, muted: true))
        XCTAssertFalse(HoverZone.showsMuteButton(pointerInside: false, muted: false))
    }

    // MARK: Preferences

    private func freshPrefs() -> (Preferences, String) {
        // An absolute-path suite keeps test preferences out of ~/Library/Preferences.
        let name = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-tests-\(UUID().uuidString)").path
        return (Preferences(defaults: UserDefaults(suiteName: name)!), name)
    }

    private func cleanup(_ name: String) {
        try? FileManager.default.removeItem(atPath: name + ".plist")
    }

    func testLaunchChannelRule() {
        let (p, name) = freshPrefs()
        defer { cleanup(name) }
        let offline = Seed.merge(seed: Seed.channels, into: Catalog(channels: []))
        XCTAssertEqual(p.launchChannel(in: offline)?.id, "bloomberg-us")
        let online = Seed.merge(seed: Seed.channels, into: Catalog(channels: [FirstLaunchFixture.channel]))
        XCTAssertEqual(p.launchChannel(in: online)?.id, Seed.firstLaunchChannelID)
        p.noteWatched("bloomberg-us")
        XCTAssertEqual(p.launchChannel(in: online)?.id, "bloomberg-us")
        p.noteWatched("gone.xx@SD")
        XCTAssertEqual(p.launchChannel(in: online)?.id, Seed.firstLaunchChannelID)
    }

    func testLegacyLaunchReferenceMigrationIsOrderedDeduplicatedAndOneTime() {
        let (_, name) = freshPrefs()
        defer { cleanup(name) }
        let defaults = UserDefaults(suiteName: name)!
        defaults.removeObject(forKey: "catalogLaunchReferenceMigrated")
        defaults.set("bloomberg-plus", forKey: "lastChannel")
        defaults.set(["bloomberg-us", "bloomberg-plus", Seed.firstLaunchChannelID], forKey: "favorites")
        defaults.set(["bloomberg-plus", "bloomberg-asia", Seed.firstLaunchChannelID], forKey: "recents")
        let migrated = Preferences(defaults: defaults)
        XCTAssertEqual(migrated.lastChannelID, Seed.firstLaunchChannelID)
        XCTAssertEqual(migrated.favorites, ["bloomberg-us", Seed.firstLaunchChannelID])
        XCTAssertEqual(migrated.recents, [Seed.firstLaunchChannelID, "bloomberg-asia"])
        XCTAssertEqual(migrated.launchChannel(in: Catalog(channels: [FirstLaunchFixture.channel]))?.id,
                       Seed.firstLaunchChannelID)
        defaults.set("bloomberg-us", forKey: "lastChannel")
        let reopened = Preferences(defaults: defaults)
        XCTAssertEqual(reopened.lastChannelID, "bloomberg-us")
        XCTAssertEqual(reopened.favorites, migrated.favorites)
    }

    func testFavoritesOrder() {
        let (p, name) = freshPrefs()
        defer { cleanup(name) }
        XCTAssertEqual(p.favorites, Seed.favoriteIDs)
        p.moveFavorites(from: IndexSet(integer: 5), to: 0) // drag Originals to the top
        XCTAssertEqual(p.favorites, ["bloomberg-originals", Seed.firstLaunchChannelID, "bloomberg-us", "bloomberg-asia", "bloomberg-eu", "bloomberg-aus"])
        p.moveFavorites(from: IndexSet(integer: 0), to: 6) // and to the bottom again
        XCTAssertEqual(p.favorites, Seed.favoriteIDs)
        p.moveFavorites(from: IndexSet([0, 1]), to: 4)
        XCTAssertEqual(p.favorites, ["bloomberg-asia", "bloomberg-eu", Seed.firstLaunchChannelID, "bloomberg-us", "bloomberg-aus", "bloomberg-originals"])
        p.toggleFavorite("CNN.us@SD")
        XCTAssertEqual(p.favorites.last, "CNN.us@SD")
        p.toggleFavorite("bloomberg-eu")
        XCTAssertFalse(p.favorites.contains("bloomberg-eu"))
    }

    // guide-23
    func testSavedNamesAreFilledInOnceTheFullListIsThere() {
        let (p, name) = freshPrefs()
        defer { cleanup(name) }
        func names() -> [String: String]? { p.defaults.dictionary(forKey: "savedChannelNames") as? [String: String] }
        func row(_ id: String, _ name: String) -> Channel { Channel(id: id, name: name, streams: []) }
        p.favorites = ["one", "shared"]
        p.pinned = ["pin"]
        p.noteWatched("seen")
        p.followMovedChannels(in: Catalog(channels: Seed.channels))
        XCTAssertNil(names())
        let list = [row("one", "One"), row("shared", "Same"), row("other", "Same"), row("pin", "Pin"), row("seen", "Seen")]
        p.followMovedChannels(in: Catalog(channels: Seed.channels + list))
        XCTAssertEqual(names(), ["one": "One", "pin": "Pin", "seen": "Seen"])
        p.toggleFavorite("one")
        p.followMovedChannels(in: Catalog(channels: Seed.channels + list))
        XCTAssertEqual(names(), ["pin": "Pin", "seen": "Seen"])
    }

    func testMuteVolumeRecentsPersist() {
        let (p, name) = freshPrefs()
        defer { cleanup(name) }
        XCTAssertFalse(p.muted)
        XCTAssertEqual(p.volume, 1)
        p.muted = true
        p.volume = 0.35
        let again = Preferences(defaults: UserDefaults(suiteName: name)!)
        XCTAssertTrue(again.muted)
        XCTAssertEqual(again.volume, 0.35, accuracy: 0.001)
        for i in 0..<(Preferences.maxRecents + 5) { again.noteWatched("c\(i)") }
        again.noteWatched("c3")
        XCTAssertEqual(again.recents.count, Preferences.maxRecents)
        XCTAssertEqual(again.recents.first, "c3")
        again.savedFrame = CGRect(x: -766, y: 44, width: 668, height: 376)
        XCTAssertEqual(Preferences(defaults: UserDefaults(suiteName: name)!).savedFrame, CGRect(x: -766, y: 44, width: 668, height: 376))
    }

    // MARK: Retry / fallback state machine

    func testRetriesThenNextStreamThenUnavailable() {
        let p = FakePlayer()
        p.send(.start(streamCount: 2))
        XCTAssertEqual(p.loads, [0])
        XCTAssertEqual(p.timerArmed, 20)
        p.send(.timerFired)                       // did not start within 20 s
        p.send(.failed("boom"))                   // hard error
        p.send(.timerFired)
        XCTAssertEqual(p.loads, [0, 0, 0, 0])     // initial + 3 retries
        p.send(.timerFired)                       // 4th failure -> next stream
        XCTAssertEqual(p.loads, [0, 0, 0, 0, 1])
        XCTAssertEqual(p.machine.phase, .loading(stream: 1, attempt: 0))
        for _ in 0..<4 { p.send(.timerFired) }
        XCTAssertEqual(p.loads, [0, 0, 0, 0, 1, 1, 1, 1])
        XCTAssertEqual(p.machine.phase, .unavailable)
        XCTAssertTrue(p.unavailableShown)
        XCTAssertTrue(p.stopped)
        XCTAssertEqual(p.machine.errors.count, 8)
        p.send(.start(streamCount: 2))            // Reload starts over
        XCTAssertFalse(p.unavailableShown)
        XCTAssertEqual(p.loads.last, 0)
        XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: 0))
    }

    func testStallTimeoutRetriesAndRecovery() {
        let p = FakePlayer()
        p.send(.start(streamCount: 1))
        p.send(.didStartPlaying)
        XCTAssertEqual(p.machine.phase, .playing(stream: 0))
        XCTAssertNil(p.timerArmed)
        p.send(.stallBegan)
        XCTAssertEqual(p.timerArmed, 15)
        p.send(.stallEnded)                       // recovered before 15 s: no retry
        XCTAssertNil(p.timerArmed)
        XCTAssertEqual(p.loads, [0])
        p.send(.stallBegan)
        p.send(.timerFired)                       // stalled 15 s: retry same stream
        XCTAssertEqual(p.loads, [0, 0])
        XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: 1))
        p.send(.didStartPlaying)
        XCTAssertEqual(p.machine.phase, .playing(stream: 0))
    }

    // playback-4
    func testStartAndDieDoesNotLoopForever() {
        let p = FakePlayer()
        p.send(.start(streamCount: 2))
        for _ in 0..<4 {
            p.send(.didStartPlaying)
            p.send(.failed("stream ended"))
        }
        XCTAssertEqual(p.loads, [0, 0, 0, 0, 1], "brief play before failing must still count retries and move on")
        XCTAssertEqual(p.machine.phase, .loading(stream: 1, attempt: 0))

        for _ in 0..<4 {
            p.send(.didStartPlaying)
            p.send(.stallBegan)
            p.send(.timerFired)
        }
        XCTAssertEqual(p.loads, [0, 0, 0, 0, 1, 1, 1, 1])
        XCTAssertEqual(p.machine.phase, .unavailable)
    }

    func testHealthyPlaybackClearsRetryCount() {
        let p = FakePlayer()
        p.send(.start(streamCount: 2))
        for _ in 0..<6 {
            p.send(.didStartPlaying)
            p.send(.playedWell)
            p.send(.failed("hiccup"))
        }
        XCTAssertEqual(p.loads, [0, 0, 0, 0, 0, 0, 0], "healthy playback earns retries back and stays on stream 0")
        XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: 1))
    }

    func testUnplayableSkipsRetries() {
        let p = FakePlayer()
        p.send(.start(streamCount: 3))
        p.send(.didStartPlaying)
        p.send(.unplayable("no decodable video track"))
        XCTAssertEqual(p.loads, [0, 1])           // straight to the next stream, no retries
        p.send(.unplayable("no decodable video track"))
        p.send(.unplayable("no decodable video track"))
        XCTAssertEqual(p.machine.phase, .unavailable)
    }

    // playback-17
    func testChangeOfPlayerLoadsAgainAndKeepsTheRetryCount() {
        let p = FakePlayer()
        p.send(.playerChanged)
        XCTAssertEqual(p.machine.phase, .idle)
        p.send(.start(streamCount: 1))
        p.send(.didStartPlaying)
        XCTAssertNil(p.timerArmed)
        p.send(.playerChanged)
        XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: 0))
        XCTAssertEqual(p.timerArmed, PlaybackStateMachine.startTimeout)
        XCTAssertEqual(p.loads, [0], "the second player opens the link itself")

        // A link that fails in both players still ends.
        for attempt in 1...PlaybackStateMachine.maxRetries {
            p.send(.failed("no picture"))
            p.send(.didStartPlaying)
            if attempt == 2 { p.send(.stallBegan) }
            p.send(.playerChanged)
            XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: attempt))
        }
        p.send(.playerChanged)
        XCTAssertEqual(p.machine.phase, .loading(stream: 0, attempt: PlaybackStateMachine.maxRetries))
        p.send(.failed("no picture"))
        XCTAssertEqual(p.machine.phase, .unavailable)
        p.send(.playerChanged)
        XCTAssertEqual(p.machine.phase, .unavailable)
    }

    func testEmptyChannelIsUnavailable() {
        let p = FakePlayer()
        p.send(.start(streamCount: 0))
        XCTAssertEqual(p.machine.phase, .unavailable)
        XCTAssertTrue(p.loads.isEmpty)
    }

    func testStaleEventsIgnored() {
        let p = FakePlayer()
        p.send(.timerFired)
        p.send(.stallBegan)
        XCTAssertEqual(p.machine.phase, .idle)
        p.send(.start(streamCount: 1))
        p.send(.stop)
        p.send(.timerFired)
        XCTAssertEqual(p.machine.phase, .idle)
        XCTAssertEqual(p.loads, [0])
    }

    // MARK: Schedule parsing

    func testXMLTVParsing() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="a"><display-name>A</display-name></channel>
          <programme start="20261202140000 +0000" stop="20261202150000 +0000" channel="a"><title lang="en">Bloomberg Surveillance</title></programme>
          <programme start="20261202100000 -0500" stop="20261202110000 -0500" channel="a"><title>The Close &amp; More</title><sub-title>x</sub-title></programme>
          <programme start="20261202160000 +0000" stop="20261202170000 +0000" channel="b"><title>Other</title></programme>
          <programme start="bad" stop="20261202170000 +0000" channel="a"><title>Broken</title></programme>
        </tv>
        """
        let all = XMLTVParser.parse(Data(xml.utf8))
        XCTAssertEqual(all["a"]?.count, 2)
        XCTAssertEqual(all["b"]?.count, 1)
        let onlyA = XMLTVParser.parse(Data(xml.utf8), channels: ["a"])
        XCTAssertNil(onlyA["b"])
        let a = onlyA["a"]!.sorted { $0.start < $1.start }
        XCTAssertEqual(a[0].title, "Bloomberg Surveillance")
        XCTAssertEqual(a[1].title, "The Close & More")
        XCTAssertEqual(a[1].start, XMLTVParser.parseDate("20261202150000 +0000")) // 10:00 -0500 == 15:00 UTC
        XCTAssertEqual(XMLTVParser.parseDate("20261202140000 +0000")?.timeIntervalSince1970, 1_796_220_000)
        XCTAssertEqual(XMLTVParser.parseDate("20261202140000"), XMLTVParser.parseDate("20261202140000 +0000"))
    }

    func testNowNextAndWindow() {
        func d(_ s: String) -> Date { XMLTVParser.parseDate(s)! }
        let programs = [
            Program(title: "B", start: d("20261202150000"), stop: d("20261202160000")),
            Program(title: "A", start: d("20261202140000"), stop: d("20261202150000")),
            Program(title: "C", start: d("20261202160000"), stop: d("20261202230000")),
        ]
        let nn = ScheduleService.nowNext(in: programs, at: d("20261202143000"))
        XCTAssertEqual(nn.now?.title, "A")
        XCTAssertEqual(nn.next?.title, "B")
        let gap = ScheduleService.nowNext(in: programs, at: d("20261202235900"))
        XCTAssertNil(gap.now)
        XCTAssertEqual(ScheduleService.window(programs, from: d("20261202143000"), hours: 6).map(\.title), ["A", "B", "C"])
        XCTAssertEqual(ScheduleService.window(programs, from: d("20261202153000"), hours: 0.25).map(\.title), ["B"])
    }

    func testScheduleServiceCachesThirtyMinutes() async {
        final class Counting: ScheduleProvider, @unchecked Sendable {
            var calls = 0
            func covers(_ channel: Channel) -> Bool { channel.id == "covered" }
            func programs(for channel: Channel) async throws -> [Program] {
                calls += 1
                return [Program(title: "P", start: Date(timeIntervalSince1970: 0), stop: Date(timeIntervalSince1970: 1e10))]
            }
        }
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_796_220_000) }
        let provider = Counting()
        let clock = Clock()
        let service = ScheduleService(providers: [provider], now: { clock.now })
        let covered = Channel(id: "covered", name: "C", streams: [])
        let uncovered = Channel(id: "other", name: "O", streams: [])
        _ = await service.nowNext(for: covered)
        _ = await service.nowNext(for: covered)
        XCTAssertEqual(provider.calls, 1)
        clock.now.addTimeInterval(29 * 60)
        _ = await service.nowNext(for: covered)
        XCTAssertEqual(provider.calls, 1)
        clock.now.addTimeInterval(2 * 60)
        _ = await service.nowNext(for: covered)
        XCTAssertEqual(provider.calls, 2)
        let none = await service.nowNext(for: uncovered)
        XCTAssertNil(none.now)
        XCTAssertFalse(service.isCovered(uncovered))
    }

    // RA-3
    func testScheduleServiceAsksAgainAMinuteAfterAnEmptyAnswer() async {
        final class Returning: ScheduleProvider, @unchecked Sendable {
            var calls = 0
            var online = false
            func covers(_ channel: Channel) -> Bool { true }
            func programs(for channel: Channel) async throws -> [Program] {
                calls += 1
                return online ? [Program(title: "P", start: Date(timeIntervalSince1970: 0), stop: Date(timeIntervalSince1970: 1e10))] : []
            }
        }
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_796_220_000) }
        let provider = Returning(), clock = Clock()
        let service = ScheduleService(providers: [provider], now: { clock.now })
        let channel = Channel(id: "c", name: "C", streams: [])
        _ = await service.nowNext(for: channel)
        provider.online = true
        clock.now.addTimeInterval(59)
        _ = await service.nowNext(for: channel)
        XCTAssertEqual(provider.calls, 1)
        clock.now.addTimeInterval(1)
        let back = await service.nowNext(for: channel)
        XCTAssertEqual(back.now?.title, "P", "an empty answer was kept for longer than a minute")
        clock.now.addTimeInterval(29 * 60)
        _ = await service.nowNext(for: channel)
        XCTAssertEqual(provider.calls, 2, "a full answer is still kept for 30 minutes")
    }
}
