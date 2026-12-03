import XCTest
@testable import AntennaCore

final class RegionAppRoutingTests: XCTestCase {
    struct Provider: RegionProxyProvider {
        let id = "fixture"
        let displayName = "Fixture"
        func supportedCountries() async throws -> [String] { [] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? { nil }
    }
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
    private let stream = StreamSource(url: URL(string: "https://example.com/live.m3u8")!)

    func testOffDoesNotLookUpCountryOrStartRelay() async {
        let counter = Counter()
        let router = RegionRouter(provider: Provider(), country: CurrentCountryProvider(fetcher: {
            counter.increment(); return "VN"
        }))
        let result = await router.playableURL(for: stream,
            channel: Channel(id: "a", name: "Fixture", country: "US", streams: [stream]), directFailureStatus: 403)
        XCTAssertEqual(result.route.route, .direct)
        XCTAssertNil(result.route.failure)
        XCTAssertEqual(counter.value, 0)
        XCTAssertFalse(router.relayIsRunning)
    }
    func testSameCountryAndMissingCountryNeverRoute() async {
        let router = RegionRouter(provider: Provider(), country: CurrentCountryProvider(fetcher: { "GB" }),
            settings: .init(activeProviderID: "fixture", defaultMode: .always))
        for country: String? in ["UK", nil, "U;"] {
            let result = await router.playableURL(for: stream,
                channel: Channel(id: "a", name: "Fixture", country: country, streams: [stream]), directFailureStatus: 403)
            XCTAssertEqual(result.route.route, .direct)
            XCTAssertFalse(router.relayIsRunning)
        }
    }
    func testUnknownPlaysDirectThenBlockedFailureRequestsRoute() async {
        let router = RegionRouter(provider: Provider(), country: CurrentCountryProvider(fetcher: { "VN" }),
            settings: .init(activeProviderID: "fixture", defaultMode: .whenBlocked))
        let channel = Channel(id: "a", name: "Fixture", country: "US", streams: [stream])
        let direct = await router.playableURL(for: stream, channel: channel)
        XCTAssertEqual(direct.route.route, .direct)
        let blocked = await router.playableURL(for: stream, channel: channel, directFailureStatus: 403)
        XCTAssertEqual(blocked.route.route, .viaProxy("US"))
        XCTAssertEqual(blocked.route.failure, "No server for United States from Fixture")
        XCTAssertFalse(router.relayIsRunning)
    }
    func testCatalogGeoLabelSurvivesCatalogAndCacheCoding() throws {
        let catalog = try CatalogBuilder.build(channels: Data(#"[{"id":"Fixture.us","name":"Fixture","country":"US"}]"#.utf8),
            feeds: Data("[]".utf8), streams: Data(#"[{"channel":"Fixture.us","url":"https://example.com/live.m3u8","labels":["Geo-blocked"]}]"#.utf8),
            logos: Data("[]".utf8), categories: Data("[]".utf8), countries: Data("[]".utf8), fetchedAt: nil)
        let saved = try JSONDecoder().decode(Catalog.self, from: JSONEncoder().encode(catalog))
        let channel = try XCTUnwrap(saved.channels.first)
        XCTAssertTrue(AvailabilityStream.streams(for: channel)[0].isGeoBlocked)
        let legacy = try JSONDecoder().decode(StreamSource.self, from: Data(#"{"url":"https://example.com/live.m3u8"}"#.utf8))
        XCTAssertNil(legacy.labels)
    }
}
