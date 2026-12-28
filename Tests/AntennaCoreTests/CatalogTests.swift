import XCTest
@testable import AntennaCore

final class CatalogTests: XCTestCase {
    private func build(_ channels: String, _ streams: String, feeds: String = "[]", logos: String = "[]") throws -> Catalog {
        try CatalogBuilder.build(channels: Data(channels.utf8), feeds: Data(feeds.utf8), streams: Data(streams.utf8), logos: Data(logos.utf8), categories: Data("[]".utf8), countries: Data("[]".utf8), fetchedAt: nil)
    }
    /// Adult channels are listed like any other: an is_nsfw row is KEPT, next to a normal row.
    func testNSFWKept() throws {
        let c = try build(#"[{"id":"adult","is_nsfw":true},{"id":"good"}]"#, #"[{"channel":"adult","url":"https://a.test/a.m3u8"},{"channel":"good","url":"https://a.test/b.m3u8"}]"#)
        XCTAssertNotNil(c.channel(id: "adult@main")); XCTAssertNotNil(c.channel(id: "good@main"))
        print("FILTER nsfw: kept adult@main=\(c.channel(id: "adult@main") != nil) kept good@main=\(c.channel(id: "good@main") != nil)")
    }
    func testClosed() throws {
        let c = try build(#"[{"id":"bad","closed":"2020-01-01"},{"id":"good"}]"#, #"[{"channel":"bad","url":"https://a.test/a.m3u8"},{"channel":"good","url":"https://a.test/b.m3u8"}]"#)
        XCTAssertNil(c.channel(id: "bad@main")); XCTAssertNotNil(c.channel(id: "good@main"))
        print("FILTER closed: RED dropped bad@main=\(c.channel(id: "bad@main") == nil) GREEN kept good@main=\(c.channel(id: "good@main") != nil)")
    }
    func testURLPaths() throws {
        let c = try build(#"[{"id":"mpd"},{"id":"index"},{"id":"query"},{"id":"good"},{"id":"upper"}]"#, #"[{"channel":"mpd","url":"https://a.test/x.mpd"},{"channel":"index","url":"https://a.test/index"},{"channel":"query","url":"https://a.test/x?u=.m3u8"},{"channel":"good","url":"https://a.test/x.m3u8"},{"channel":"upper","url":"https://a.test/x.M3U8?token=x"}]"#)
        for id in ["mpd", "index", "query"] { XCTAssertNil(c.channel(id: id + "@main")) }
        for id in ["good", "upper"] { XCTAssertNotNil(c.channel(id: id + "@main")) }
        print("FILTER non-m3u8: RED dropped " + ["mpd", "index", "query"].map { "\($0)@main=\(c.channel(id: $0 + "@main") == nil)" }.joined(separator: " ") + " GREEN kept " + ["good", "upper"].map { "\($0)@main=\(c.channel(id: $0 + "@main") != nil)" }.joined(separator: " "))
    }
    // playback-7
    func testDASHLinksStayOutOfTheListWithTheSecondPlayer() throws {
        let channels = #"[{"id":"dash"},{"id":"both"},{"id":"video"}]"#
        let streams = #"[{"channel":"dash","url":"https://a.test/x.mpd"},{"channel":"dash","url":"https://a.test/y.MPD?token=x"},{"channel":"both","url":"https://a.test/z.mpd","quality":"1080p"},{"channel":"both","url":"https://a.test/z.m3u8","quality":"720p"},{"channel":"video","url":"https://a.test/live.ts"}]"#
        let c = try CatalogBuilder.build(channels: Data(channels.utf8), feeds: Data("[]".utf8), streams: Data(streams.utf8), logos: Data("[]".utf8), categories: Data("[]".utf8), countries: Data("[]".utf8), fetchedAt: nil, includeNonHLS: true)
        XCTAssertNil(c.channel(id: "dash@main"), "no player here opens DASH")
        XCTAssertEqual(c.channel(id: "both@main")?.streams.map(\.url.absoluteString), ["https://a.test/z.m3u8"])
        XCTAssertNotNil(c.channel(id: "video@main"), "other formats stay listed")
    }
    // guide-23
    func testSuccessorsLeadToAListedRow() throws {
        let stations = #"[{"id":"old","closed":"2026-01-01","replaced_by":"new"},{"id":"exact","closed":"2026-01-01","replaced_by":"new@Asia"},{"id":"one","closed":"2026-01-01","replaced_by":"single"},{"id":"bb","closed":"2026-01-01","replaced_by":"BloombergTV.us@US"},{"id":"lost","closed":"2026-01-01","replaced_by":"nowhere"},{"id":"new"},{"id":"single"},{"id":"BloombergTV.us"}]"#
        let feeds = #"[{"channel":"old","id":"SD","is_main":true},{"channel":"old","id":"Asia"},{"channel":"new","id":"HD","is_main":true},{"channel":"new","id":"Asia"},{"channel":"single","id":"SD","is_main":true},{"channel":"single","id":"HD"}]"#
        let streams = #"[{"channel":"new","url":"https://a.test/a.m3u8"},{"channel":"new","feed":"Asia","url":"https://a.test/b.m3u8"},{"channel":"single","feed":"HD","url":"https://a.test/c.m3u8"},{"channel":"BloombergTV.us","feed":"US","url":"https://a.test/d.m3u8"}]"#
        let built = Seed.merge(seed: Seed.channels, into: try build(stations, streams, feeds: feeds))
        let reopened = try JSONDecoder().decode(Catalog.self, from: JSONEncoder().encode(built))
        for c in [built, reopened] {
            XCTAssertEqual(c.successor(of: "old@SD"), "new@HD")
            XCTAssertEqual(c.successor(of: "old@Asia"), "new@Asia")
            XCTAssertEqual(c.successor(of: "exact@SD"), "new@Asia")
            XCTAssertEqual(c.successor(of: "one@SD"), "single@HD")
            XCTAssertEqual(c.successor(of: "bb@SD"), "bloomberg-us")
            XCTAssertNil(c.successor(of: "lost@SD"))
            XCTAssertNil(c.successor(of: "new@HD"))
        }
    }
    func testAListSavedWithoutSuccessorsOpens() throws {
        let old = try JSONDecoder().decode(Catalog.self, from: Data(#"{"channels":[],"categories":[],"countries":[]}"#.utf8))
        XCTAssertNil(old.replacedBy)
        XCTAssertNil(old.successor(of: "old@SD"))
    }
    func testIPHosts() throws {
        let c = try build(#"[{"id":"v4"},{"id":"v6"},{"id":"host"},{"id":"nip"}]"#, #"[{"channel":"v4","url":"http://23.237.104.106:8080/x.m3u8"},{"channel":"v6","url":"http://[2001:db8::1]/x.m3u8"},{"channel":"host","url":"https://example.com/x.m3u8"},{"channel":"nip","url":"https://1.2.3.4.nip.io/x.m3u8"}]"#)
        XCTAssertNil(c.channel(id: "v4@main")); XCTAssertNil(c.channel(id: "v6@main")); XCTAssertNotNil(c.channel(id: "host@main")); XCTAssertNotNil(c.channel(id: "nip@main"))
        print("FILTER bare-IP: RED dropped v4@main=\(c.channel(id: "v4@main") == nil) v6@main=\(c.channel(id: "v6@main") == nil) GREEN kept host@main=\(c.channel(id: "host@main") != nil) nip@main=\(c.channel(id: "nip@main") != nil)")
    }
    func testUnknownAndAnonymous() throws {
        let c = try build("[]", #"[{"channel":"unknown","url":"https://a.test/x.m3u8"},{"title":"Loose","url":"https://a.test/y.m3u8"}]"#)
        XCTAssertNil(c.channel(id: "unknown@main")); XCTAssertEqual(c.channels.count, 1); XCTAssertTrue(c.channels[0].id.hasPrefix("stream:")); XCTAssertEqual(c.channels[0].name, "Loose")
    }
    func testFeedsAndLogos() throws {
        let c = try build(#"[{"id":"a","name":"Station","alt_names":["Alias"]}]"#, #"[{"channel":"a","url":"https://a.test/a.m3u8","quality":"720p"},{"channel":"a","feed":"Extra","title":"Special","url":"https://a.test/b.m3u8","quality":"720p"},{"channel":"a","feed":"Extra","title":"Special","url":"https://a.test/c.m3u8","quality":"1080p"},{"channel":"a","feed":"Extra","title":"Special","url":"https://a.test/c.m3u8","quality":"2160p"}]"#, feeds: #"[{"channel":"a","id":"Main","is_main":true},{"channel":"a","id":"Extra","name":"Extra"}]"#, logos: #"[{"channel":"a","url":"https://a.test/generic.png","in_use":true,"width":999},{"channel":"a","feed":"Extra","url":"https://a.test/small.png","width":10},{"channel":"a","feed":"Extra","url":"https://a.test/large.png","in_use":true,"width":20},{"channel":"a","feed":"Extra","url":"file:///bad.png","in_use":true,"width":1000}]"#)
        XCTAssertEqual(c.channel(id: "a@Main")?.name, "Station")
        let row = try XCTUnwrap(c.channel(id: "a@Extra")); XCTAssertEqual(row.name, "Special"); XCTAssertEqual(row.streams.map(\.quality), ["1080p", "720p"]); XCTAssertEqual(row.logoURL?.absoluteString, "https://a.test/large.png"); XCTAssertFalse(row.altNames.contains("Special"))
    }
    func testSeedMerge() {
        let seeds = [Channel(id: "bloomberg-us", name: "US", streams: [
            StreamSource(url: URL(string: "https://example.com/us.m3u8")!)], isSeed: true)]
        let fallback = StreamSource(url: URL(string: "https://example.com/fallback.m3u8")!)
        let match = Channel(id: "BloombergTV.us@US", name: "US catalog", logoURL: URL(string: "https://example.com/logo.png"), streams: seeds[0].streams + [fallback])
        let duplicate = Channel(id: "duplicate", name: "Duplicate", streams: seeds[0].streams)
        let first = FirstLaunchFixture.channel
        let merged = Seed.merge(seed: seeds, into: Catalog(channels: [match, first, duplicate]))
        XCTAssertEqual(merged.channels.map(\.id), [Seed.firstLaunchChannelID, "bloomberg-us"])
        XCTAssertEqual(merged.channels[0], first)
        XCTAssertEqual(merged.channels[1].streams, seeds[0].streams + [fallback])
        XCTAssertNotNil(merged.channels[1].logoURL)
    }
    struct Fake: CatalogFetcher {
        let offline: Bool
        func fetch(_ name: String) async throws -> Data {
            if offline { throw URLError(.notConnectedToInternet) }
            switch name {
            case "channels": return Data(#"[{"id":"good"}]"#.utf8)
            case "streams": return Data(#"[{"channel":"good","url":"https://a.test/x.m3u8"}]"#.utf8)
            default: return Data("[]".utf8)
            }
        }
    }
    func testStore() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let offline = CatalogStore(cacheDirectory: dir, fetcher: Fake(offline: true), now: { time })
        XCTAssertEqual(offline.loadCached().channels.map(\.id), Seed.channels.map(\.id))
        do { _ = try await offline.refresh(); XCTFail("Expected failure") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("catalog.json").path))
        let online = CatalogStore(cacheDirectory: dir, fetcher: Fake(offline: false), now: { time })
        let catalog = try await online.refresh(); XCTAssertNotNil(catalog.channel(id: "good@main")); XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("catalog.json").path)); XCTAssertFalse(online.needsRefresh())
        let before = try Data(contentsOf: dir.appendingPathComponent("catalog.json"))
        do { _ = try await offline.refresh(force: true); XCTFail("Expected failure") } catch {}
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("catalog.json")), before)
        let later = CatalogStore(cacheDirectory: dir, fetcher: Fake(offline: false), now: { time.addingTimeInterval(25 * 3600) }); XCTAssertTrue(later.needsRefresh())
    }
    func testSearch() {
        func row(_ id: String, _ name: String, _ country: String?, _ cats: [String]) -> Channel { Channel(id: id, name: name, country: country, categories: cats, streams: []) }
        let rows = [row("rest", "Other", "US", ["business", "news"]), row("contains", "My News", nil, []), row("prefix", "News Now", nil, []), row("tele", "Tele One", nil, [])]
        let categories = [CatalogCategory(id: "news", name: "News"), CatalogCategory(id: "business", name: "Business")]
        XCTAssertEqual(ChannelSearch.filter(rows, query: "news", categories: categories).map(\.id), ["prefix", "contains", "rest"])
        XCTAssertEqual(ChannelSearch.filter(rows, query: "us business", categories: categories).map(\.id), ["rest"])
        XCTAssertEqual(ChannelSearch.filter(rows, query: "telé").map(\.id), ["tele"])
        XCTAssertEqual(ChannelSearch.filter(rows, query: " ").count, 4)
    }
}
