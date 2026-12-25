import XCTest
@testable import AntennaCore

final class RegionRoutePoolTests: XCTestCase {
    private let stream = StreamSource(url: URL(string: "https://example.test/live.m3u8")!)
    private let us = Channel(id: "us", name: "US", country: "US", streams: [])
    private let uk = Channel(id: "uk", name: "UK", country: "UK", streams: [])
    private let settings = RegionRoutingSettings(activeProviderID: "nord", defaultMode: .always)

    private func directory(rec: RegionRoutingTests.Recorder, cache: URL?) -> NordProxyDirectory {
        NordProxyDirectory(cacheFile: cache, fetcher: { url in
            rec.add(url.absoluteString)
            if url.path.hasSuffix("/countries") { return RegionRoutingTests.countriesJSON }
            let host = url.absoluteString.contains("228") ? "us" : "gb"
            return RegionRoutingTests.serversJSON([(host, 1, "online")])
        }, credentials: { ProxyCredentials(username: "fixture", password: "fixture") },
        connectCheck: { cfg in rec.check(cfg.host); return true })
    }
    private final class Relays: @unchecked Sendable {
        let lock = NSLock()
        var values: [ProxyRelay] = []
        func make(_ config: ProxyConfig?, _ headers: [String: String]) throws -> ProxyRelay {
            let relay = try ProxyRelay(config: config, headers: headers)
            lock.withLock { values.append(relay) }
            return relay
        }
        func isUS(_ port: Int?) -> Bool {
            lock.withLock { values.first { Int($0.port) == port }?.config?.host == "us.proxy.example.test" }
        }
    }
    // Both the old-router RED and pooled GREEN use exactly this independence gate.
    private func routesIndependent(_ portA: Int?, _ portB: Int?, _ aStillUS: Bool) -> Bool {
        portA != nil && portB != nil && portA != portB && aStillUS
    }

    func testTwoConcurrentRoutesStayAlive() async throws {
        let relays = Relays(), counter = RegionRoutingTests.Counter()
        let pool = RegionRoutePool(provider: NordProxyProvider(directory: directory(rec: .init(), cache: nil)),
            settings: settings, country: CurrentCountryProvider(fetcher: { counter.inc(); return "VN" }), makeRelay: relays.make)
        defer { pool.releaseAll() }
        let stream = self.stream, us = self.us, uk = self.uk
        async let a = pool.playableURL(key: "a", for: stream, channel: us)
        async let b = pool.playableURL(key: "b", for: stream, channel: uk)
        let (ra, rb) = await (a, b)
        XCTAssertEqual(ra.route.route, .viaProxy("US")); XCTAssertEqual(rb.route.route, .viaProxy("GB"))
        XCTAssertNil(ra.route.failure); XCTAssertNil(rb.route.failure)
        XCTAssertEqual(ra.url.host, "127.0.0.1"); XCTAssertEqual(rb.url.host, "127.0.0.1")
        XCTAssertTrue(routesIndependent(ra.url.port, rb.url.port, relays.isUS(ra.url.port)))
        XCTAssertTrue(pool.isRunning("a")); XCTAssertTrue(pool.isRunning("b"))
        XCTAssertEqual(pool.runningKeys, ["a", "b"]); XCTAssertEqual(counter.v, 1)
        XCTAssertNotNil(pool.relayStats("a"))
        pool.release("b")
        XCTAssertTrue(pool.isRunning("a")); XCTAssertFalse(pool.isRunning("b"))
        pool.releaseAll()
        XCTAssertFalse(pool.isRunning("a")); XCTAssertFalse(pool.isRunning("b"))
        XCTAssertEqual(pool.runningKeys, [])
    }

    func testSingleRouterCannotHoldTwoRoutes() async {
        let relays = Relays()
        let router = RegionRouter(provider: NordProxyProvider(directory: directory(rec: .init(), cache: nil)),
            country: CurrentCountryProvider(fetcher: { "VN" }), settings: settings, makeRelay: relays.make)
        defer { router.stop() }
        let a = await router.playableURL(for: stream, channel: us)
        let b = await router.playableURL(for: stream, channel: uk)
        XCTAssertNil(a.route.failure); XCTAssertNil(b.route.failure)
        XCTAssertEqual(a.url.port, b.url.port)
        XCTAssertFalse(relays.isUS(a.url.port))
        XCTAssertFalse(routesIndependent(a.url.port, b.url.port, relays.isUS(a.url.port)))
    }

    func testSystemVPNProviderNeverRoutesTiles() async {
        let provider: any SystemVPNProvider = CommandVPNProvider(connectTemplate: "never-execute {country}")
        let pool = RegionRoutePool(provider: provider, settings: settings, country: CurrentCountryProvider(fetcher: { "VN" }))
        defer { pool.releaseAll() }
        let result = await pool.playableURL(key: "a", for: stream, channel: us)
        XCTAssertEqual(result.route.route, .viaSystemVPN("US"))
        XCTAssertNotNil(result.route.failure)
        XCTAssertFalse(pool.isRunning("a")); XCTAssertEqual(pool.runningKeys, [])
    }

    /// playback-3, 14 and 18 on the wall.
    func testWallTilesLookUpTheCountryOnlyForADetourAndLeaveABadServer() async {
        final class Provider: RegionProxyProvider, @unchecked Sendable {
            let id = "test", displayName = "Test"
            let failed = RegionRoutingTests.Counter()
            func supportedCountries() async throws -> [String] { ["US"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? { ProxyConfig(host: "us.proxy.example.test", port: 89) }
            func serverFailed(_ server: ProxyConfig, for countryCode: String) { failed.inc() }
        }
        let provider = Provider(), lookups = RegionRoutingTests.Counter()
        let pool = RegionRoutePool(provider: provider, settings: RegionRoutingSettings(activeProviderID: "test", defaultMode: .whenBlocked),
                                   country: CurrentCountryProvider(fetcher: { lookups.inc(); return "VN" }))
        defer { pool.releaseAll() }
        let here = await pool.playableURL(key: "a", for: stream, channel: us, streams: [StreamAvailability(status: .ok)])
        XCTAssertEqual(here.route.route, .direct)
        XCTAssertEqual(lookups.v, 0, "a tile that plays from here must not wait for the country")
        let routed = await pool.playableURL(key: "b", for: stream, channel: us, streams: [StreamAvailability(status: .blocked)])
        XCTAssertEqual(routed.route.route, .viaProxy("US"))
        XCTAssertEqual(lookups.v, 1)
        pool.serverFailed("b")
        XCTAssertEqual(provider.failed.v, 1, "the provider must hear about a bad server")
        pool.networkChanged()
        _ = await pool.playableURL(key: "b", for: stream, channel: us, streams: [StreamAvailability(status: .blocked)])
        XCTAssertEqual(lookups.v, 2, "another network may be in another country")
    }

    private actor CountryGate {
        var started = false
        var startWaiter: CheckedContinuation<Void, Never>?
        var resumeFetch: CheckedContinuation<Void, Never>?
        func fetch() async -> String? {
            started = true; startWaiter?.resume()
            await withCheckedContinuation { resumeFetch = $0 }
            return "VN"
        }
        func waitForStart() async {
            if !started { await withCheckedContinuation { startWaiter = $0 } }
        }
        func finish() { resumeFetch?.resume() }
    }

    func testReleaseDuringResolutionCannotStartOrResurrectRelay() async {
        let gate = CountryGate(), relays = Relays(), stream = self.stream, us = self.us
        let pool = RegionRoutePool(provider: NordProxyProvider(directory: directory(rec: .init(), cache: nil)),
            settings: settings, country: CurrentCountryProvider(fetcher: { await gate.fetch() }), makeRelay: relays.make)
        defer { pool.releaseAll() }
        let pending = Task { await pool.playableURL(key: "a", for: stream, channel: us) }
        await gate.waitForStart()
        pool.release("a")
        await gate.finish()
        _ = await pending.value
        XCTAssertTrue(relays.lock.withLock { relays.values.isEmpty })
        XCTAssertFalse(pool.isRunning("a")); XCTAssertEqual(pool.runningKeys, [])
    }

    func testIdleStopPerKey() async throws {
        let pool = RegionRoutePool(provider: NordProxyProvider(directory: directory(rec: .init(), cache: nil)),
            settings: settings, country: CurrentCountryProvider(fetcher: { "VN" }), idleTimeout: 0.4)
        defer { pool.releaseAll() }
        _ = await pool.playableURL(key: "idle", for: stream, channel: us)
        XCTAssertTrue(pool.isRunning("idle"))
        try await Task.sleep(for: .seconds(0.7))
        XCTAssertFalse(pool.isRunning("idle")); XCTAssertNil(pool.relayStats("idle"))
    }
}
