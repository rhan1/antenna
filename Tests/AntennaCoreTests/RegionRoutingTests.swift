import XCTest
import Security
@testable import AntennaCore

final class RegionRoutingTests: XCTestCase {
    // MARK: policy

    private func decide(_ cc: String?, _ streams: [StreamAvailability] = [], cur: String? = "VN", mode: RoutingMode = .whenBlocked,
                        creds: Bool = true, fail: Int? = nil) -> RouteDecision {
        RegionRoutingPolicy.decide(RegionRoutingInput(channelCountry: cc, streams: streams, currentCountry: cur, mode: mode, hasProvider: creds, directFailureStatus: fail))
    }

    func testPolicyTable() {
        let blocked = [StreamAvailability(status: .blocked)]
        XCTAssertEqual(decide("US", blocked, mode: .off).route, .direct)
        XCTAssertEqual(decide("US", blocked, creds: false).route, .direct)
        XCTAssertEqual(decide("US", blocked, mode: .always, creds: false).route, .direct)
        XCTAssertEqual(decide("VN", blocked).route, .direct)          // same country
        XCTAssertEqual(decide("vn", blocked, mode: .always).route, .direct)
        XCTAssertEqual(decide("US", blocked).route, .viaProxy("US"))
        XCTAssertEqual(decide("US", blocked).reason, "Blocked here; playing via United States")
        XCTAssertEqual(decide("US", [StreamAvailability(status: .unknown, labels: ["Geo-blocked"])]).route, .viaProxy("US"))
        XCTAssertEqual(decide("US", [StreamAvailability(status: .ok)]).route, .direct)
        XCTAssertEqual(decide("US", [StreamAvailability(status: .offline)]).route, .direct)
        XCTAssertEqual(decide("US", []).route, .direct)
        XCTAssertEqual(decide("US", [StreamAvailability(status: .ok)], fail: 403).route, .viaProxy("US"))
        XCTAssertEqual(decide("US", [], fail: 451).route, .viaProxy("US"))
        XCTAssertEqual(decide("US", [], fail: 401).route, .viaProxy("US"))
        XCTAssertEqual(decide("US", [], fail: 404).route, .direct)
        XCTAssertEqual(decide("US", [StreamAvailability(status: .ok)], mode: .always).route, .viaProxy("US"))
        XCTAssertEqual(decide(nil, blocked, mode: .always).route, .direct)  // no country
        XCTAssertEqual(decide("", blocked, mode: .always).route, .direct)
        XCTAssertEqual(decide("US", blocked, cur: nil).route, .viaProxy("US"))
    }

    func testUKMapsToGB() {
        XCTAssertEqual(nordCountryCode("UK"), "GB")
        XCTAssertEqual(nordCountryCode("uk"), "GB")
        XCTAssertEqual(nordCountryCode("US"), "US")
        XCTAssertEqual(decide("UK", [StreamAvailability(status: .blocked)]).route, .viaProxy("GB"))
        XCTAssertEqual(decide("UK", [StreamAvailability(status: .blocked)]).reason, "Blocked here; playing via United Kingdom")
        XCTAssertEqual(decide("UK", [StreamAvailability(status: .blocked)], cur: "GB").route, .direct)
    }

    func testPerChannelOverride() {
        let s = RegionRoutingSettings(activeProviderID: nil, defaultMode: .off, channelOverrides: ["a": .always])
        XCTAssertEqual(s.mode(forChannel: "a"), .always)
        XCTAssertEqual(s.mode(forChannel: "b"), .off)
    }

    // MARK: directory

    static let countriesJSON = Data(#"[{"id":228,"name":"United States","code":"US"},{"id":227,"name":"United Kingdom","code":"GB"},{"id":1,"name":"Albania","code":"AL"}]"#.utf8)
    static func serversJSON(_ hosts: [(String, Int, String)]) -> Data {
        let items = hosts.map { h in
            #"{"name":"\#(h.0)","load":\#(h.1),"status":"\#(h.2)","technologies":[{"identifier":"wireguard_udp","metadata":[]},{"identifier":"proxy_ssl","metadata":[{"name":"proxy_hostname","value":"\#(h.0).proxy.example.test"}]}]}"#
        }
        return Data("[\(items.joined(separator: ","))]".utf8)
    }

    final class Recorder: @unchecked Sendable {
        let l = NSLock(); var urls: [String] = []; var checks: [String] = []
        func add(_ u: String) { l.lock(); urls.append(u); l.unlock() }
        func check(_ h: String) { l.lock(); checks.append(h); l.unlock() }
    }

    private func directory(rec: Recorder, cache: URL?, failing: Set<String> = [], now: @escaping @Sendable () -> Date = { Date() }) -> NordProxyDirectory {
        NordProxyDirectory(cacheFile: cache, fetcher: { url in
            rec.add(url.absoluteString)
            if url.path.hasSuffix("/countries") { return Self.countriesJSON }
            return Self.serversJSON([("us3", 40, "online"), ("us1", 10, "online"), ("us2", 5, "offline"), ("us4", 20, "online")])
        }, credentials: { KeychainCredentials(username: "u", password: "p") },
        connectCheck: { cfg in rec.check(cfg.host); return !failing.contains(cfg.host) }, now: now)
    }

    func testParseFixture() throws {
        XCTAssertEqual(try NordProxyDirectory.parseCountries(Self.countriesJSON)["GB"], 227)
        let s = try NordProxyDirectory.parseServers(Self.serversJSON([("a", 30, "online"), ("b", 1, "offline"), ("c", 12, "online")]))
        XCTAssertEqual(s.map(\.name), ["c", "a"])  // offline dropped, lowest load first
        XCTAssertEqual(s[0].host, "c.proxy.example.test")
    }

    func testLowestLoadAndConfig() async throws {
        let rec = Recorder()
        let d = directory(rec: rec, cache: nil)
        let cfg = try await d.proxy(for: "US")
        XCTAssertEqual(cfg.host, "us1.proxy.example.test")
        XCTAssertEqual(cfg.port, 89)
        XCTAssertEqual(cfg.scheme, .https)
        XCTAssertEqual(cfg.username, "u")
        XCTAssertFalse("\(cfg)".contains("\"p\"") || "\(cfg)".contains(":p@"))
        XCTAssertFalse(String(reflecting: cfg).contains("password"))
        _ = try await d.proxy(for: "US")  // cached: no second servers fetch
        XCTAssertEqual(rec.urls.filter { $0.contains("recommendations") }.count, 1)
    }

    func testUKRequestsGBCountryID() async throws {
        let rec = Recorder()
        let d = directory(rec: rec, cache: nil)
        _ = try await d.proxy(for: "UK")
        XCTAssertTrue(rec.urls.contains { $0.contains("country_id%5D=227") }, "\(rec.urls)")
    }

    func testFallsBackToSecondServer() async throws {
        let rec = Recorder()
        let d = directory(rec: rec, cache: nil, failing: ["us1.proxy.example.test"])
        let cfg = try await d.proxy(for: "US")
        XCTAssertEqual(cfg.host, "us4.proxy.example.test")  // second lowest load
        XCTAssertEqual(rec.checks, ["us1.proxy.example.test", "us4.proxy.example.test"])
    }

    func testAllUnreachableThrows() async {
        let d = directory(rec: Recorder(), cache: nil, failing: ["us1.proxy.example.test", "us4.proxy.example.test", "us3.proxy.example.test"])
        do { _ = try await d.proxy(for: "US"); XCTFail("expected throw") } catch { XCTAssertTrue("\(error)".contains("accepted a connection")) }
    }

    func testNoCredentialsThrows() async {
        let d = NordProxyDirectory(cacheFile: nil, fetcher: { _ in Data() }, credentials: { nil }, connectCheck: { _ in true })
        do { _ = try await d.proxy(for: "US"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("credentials")) }
    }

    func testCountryDiskCacheSevenDays() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-rr-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("c.json")
        let t0 = Date()
        let rec1 = Recorder()
        _ = try await directory(rec: rec1, cache: file, now: { t0 }).countryID(for: "US")
        XCTAssertEqual(rec1.urls.count, 1)
        let rec2 = Recorder()  // fresh instance (no memory cache) at +6 days: served from disk
        let id = try await directory(rec: rec2, cache: file, now: { t0.addingTimeInterval(6 * 86400) }).countryID(for: "US")
        XCTAssertEqual(id, 228); XCTAssertEqual(rec2.urls.count, 0)
        let rec3 = Recorder()  // +8 days: refetched
        _ = try await directory(rec: rec3, cache: file, now: { t0.addingTimeInterval(8 * 86400) }).countryID(for: "US")
        XCTAssertEqual(rec3.urls.count, 1)
    }

    func testServerListExpiresAfter30Min() async throws {
        let rec = Recorder()
        let clock = Clock()
        let d = directory(rec: rec, cache: nil, now: { clock.now })
        _ = try await d.proxy(for: "US")
        clock.advance(29 * 60); _ = try await d.proxy(for: "US")
        XCTAssertEqual(rec.urls.filter { $0.contains("recommendations") }.count, 1)
        clock.advance(2 * 60); _ = try await d.proxy(for: "US")
        XCTAssertEqual(rec.urls.filter { $0.contains("recommendations") }.count, 2)
    }
    final class Clock: @unchecked Sendable { let l = NSLock(); var t = Date(); var now: Date { l.lock(); defer { l.unlock() }; return t }
        func advance(_ s: TimeInterval) { l.lock(); t = t.addingTimeInterval(s); l.unlock() } }

    func testCredentialsNeverPrint() {
        let c = KeychainCredentials(username: "alice", password: "s3cret")
        for s in ["\(c)", String(reflecting: c), String(describing: c)] { XCTAssertFalse(s.contains("alice") || s.contains("s3cret")) }
        var dump = ""; Swift.dump(c, to: &dump)
        XCTAssertFalse(dump.contains("s3cret"))
    }

    // MARK: router

    func testRouterDirectAndProxyAndIdleStop() async throws {
        let rec = Recorder()
        let router = RegionRouter(provider: NordProxyProvider(directory: directory(rec: rec, cache: nil)),
                                  country: CurrentCountryProvider(fetcher: { "VN" }),
                                  settings: RegionRoutingSettings(activeProviderID: "nord", defaultMode: .always), idleTimeout: 0.4)
        let ch = Channel(id: "x", name: "X", country: "VN", streams: [])
        let us = Channel(id: "y", name: "Y", country: "US", streams: [])
        let st = StreamSource(url: URL(string: "https://example.test/a.m3u8")!)
        let d = await router.playableURL(for: st, channel: ch)
        XCTAssertEqual(d.url, st.url); XCTAssertEqual(d.route.route, .direct); XCTAssertFalse(router.relayIsRunning)
        let p = await router.playableURL(for: st, channel: us)
        XCTAssertEqual(p.route.route, .viaProxy("US")); XCTAssertEqual(p.url.host, "127.0.0.1"); XCTAssertTrue(router.relayIsRunning)
        let gb = Channel(id: "z", name: "Z", country: "UK", streams: [])
        let p2 = await router.playableURL(for: st, channel: gb)
        XCTAssertEqual(p2.route.route, .viaProxy("GB")); XCTAssertEqual(p2.url.port, p.url.port)  // same relay reused
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertFalse(router.relayIsRunning)
    }

    // MARK: providers

    struct FakeProvider: RegionProxyProvider {
        let id = "fake"; let displayName = "Fake"
        var countries: [String]
        func proxy(for countryCode: String) async throws -> ProxyConfig? {
            countries.contains(normalizedCountryCode(countryCode)) ? ProxyConfig(host: "p.example.com", port: 8080) : nil
        }
        func supportedCountries() async throws -> [String] { countries }
    }

    func testPolicyWithFakeProviderSupportedCountries() async throws {
        let p = FakeProvider(countries: ["US"])
        let sup = try await p.supportedCountries()
        let blocked = [StreamAvailability(status: .blocked)]
        func d(_ cc: String) -> RouteDecision {
            RegionRoutingPolicy.decide(RegionRoutingInput(channelCountry: cc, streams: blocked, currentCountry: "VN", mode: .whenBlocked, hasProvider: true, supportedCountries: sup))
        }
        XCTAssertEqual(d("US").route, .viaProxy("US"))
        XCTAssertEqual(d("FR").route, .viaProxy("FR")) // Router reports an unavailable route, never silently bypasses it.
    }

    func testSystemVPNRoute() {
        let r = RegionRoutingPolicy.decide(RegionRoutingInput(channelCountry: "UK", streams: [StreamAvailability(status: .blocked)], currentCountry: "VN",
                                                              mode: .whenBlocked, hasProvider: true, systemVPN: true))
        XCTAssertEqual(r.route, .viaSystemVPN("GB"))
        let c = CommandVPNProvider(connectTemplate: "vpn-cli connect {country}", restoreCommand: "vpn-cli disconnect")
        XCTAssertEqual(c.connectCommand(for: "UK"), "vpn-cli connect GB")
        XCTAssertNil(c.connectCommand(for: "US; rm -rf /"))
    }

    func testSettingsDefaultsAndCodable() throws {
        let s = RegionRoutingSettings()
        XCTAssertNil(s.activeProviderID); XCTAssertEqual(s.defaultMode, .off)
        let t = RegionRoutingSettings(activeProviderID: "custom", defaultMode: .whenBlocked, channelOverrides: ["a": .always])
        XCTAssertEqual(try JSONDecoder().decode(RegionRoutingSettings.self, from: JSONEncoder().encode(t)), t)
    }

    static let customJSON = Data(#"""
    [{"country":"US","host":"us.proxy.example.com","port":8080,"scheme":"http"},
     {"country":"UK","host":"uk.proxy.example.com","port":443,"scheme":"https","keychainService":"example-service"},
     {"country":"DE","host":"de.proxy.example.com","port":1080,"scheme":"socks5"},
     {"country":"FR","host":"fr.proxy.example.com","port":1,"scheme":"gopher"}]
    """#.utf8)

    func testCustomTableParsing() async throws {
        let parsed = try CustomProxyProvider.parse(Self.customJSON)
        XCTAssertEqual(parsed.rows.map(\.country), ["US", "GB"])
        XCTAssertTrue(parsed.rejected["DE"]!.contains("socks5"))
        XCTAssertTrue(parsed.rejected["FR"]!.contains("unknown scheme"))
        let p = CustomProxyProvider(parsed: parsed, credentials: { svc in svc == "example-service" ? KeychainCredentials(username: "fake-user", password: "fake-pass") : nil })
        let us = try await p.proxy(for: "US")
        XCTAssertEqual(us?.host, "us.proxy.example.com"); XCTAssertNil(us?.username)
        let gb = try await p.proxy(for: "UK")  // iptv-org code
        XCTAssertEqual(gb?.scheme, .https); XCTAssertEqual(gb?.username, "fake-user"); XCTAssertEqual(gb?.password, "fake-pass")
        let none = try await p.proxy(for: "JP")
        XCTAssertNil(none)  // missing country -> nil -> direct
        do { _ = try await p.proxy(for: "DE"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("socks5")) }
        let sup = try await p.supportedCountries()
        XCTAssertEqual(sup, ["GB", "US"])
    }

    func testCustomFileMissingIsEmpty() async throws {
        let p = CustomProxyProvider(file: URL(fileURLWithPath: "/nonexistent/region-proxies.json"))
        let r = try await p.proxy(for: "US")
        XCTAssertNil(r)
    }

    func testRouterMissingServerFailsWithoutDirectBypass() async throws {
        let parsed = try CustomProxyProvider.parse(Self.customJSON)
        let router = RegionRouter(provider: CustomProxyProvider(parsed: parsed), country: CurrentCountryProvider(fetcher: { "VN" }),
                                  settings: RegionRoutingSettings(activeProviderID: "custom", defaultMode: .always), idleTimeout: 5)
        let st = StreamSource(url: URL(string: "https://example.com/a.m3u8")!)
        let r = await router.playableURL(for: st, channel: Channel(id: "j", name: "J", country: "JP", streams: []))
        XCTAssertEqual(r.url, st.url); XCTAssertEqual(r.route.route, .viaProxy("JP")); XCTAssertFalse(router.relayIsRunning)
        XCTAssertEqual(r.route.failure, "No server for Japan from Custom proxies")
        let us = await router.playableURL(for: st, channel: Channel(id: "u", name: "U", country: "US", streams: []))
        XCTAssertEqual(us.route.route, .viaProxy("US")); XCTAssertTrue(router.relayIsRunning)
        router.stop()
    }

    func testNoProviderAlwaysDirect() async {
        let router = RegionRouter(provider: nil, country: CurrentCountryProvider(fetcher: { "VN" }),
                                  settings: RegionRoutingSettings(activeProviderID: nil, defaultMode: .always))
        let st = StreamSource(url: URL(string: "https://example.com/a.m3u8")!)
        let r = await router.playableURL(for: st, channel: Channel(id: "u", name: "U", country: "US", streams: []), streams: [StreamAvailability(status: .blocked)], directFailureStatus: 403)
        XCTAssertEqual(r.url, st.url); XCTAssertEqual(r.route.route, .direct); XCTAssertFalse(router.relayIsRunning)
    }

    func testKeychainSaveOpenAccessRoundTrip() throws {
        SecKeychainSetUserInteractionAllowed(false)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-keychain-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var privateKeychain: SecKeychain?
        let fakeUnlock = "fake-test-keychain-password"
        let status = fakeUnlock.withCString { bytes in
            SecKeychainCreate(directory.appendingPathComponent("test.keychain").path, UInt32(fakeUnlock.utf8.count), bytes, false, nil, &privateKeychain)
        }
        XCTAssertEqual(status, errSecSuccess)
        let keychain = try XCTUnwrap(privateKeychain)
        defer { SecKeychainDelete(keychain) }
        let svc = "antenna-test-throwaway-\(UUID().uuidString)"
        defer { KeychainCredentials.delete(service: svc, keychain: keychain) }
        XCTAssertTrue(KeychainCredentials.save(service: svc, username: "fake-user", password: "fake-pass", openAccess: true, keychain: keychain))
        XCTAssertTrue(KeychainCredentials.exists(service: svc, keychain: keychain))
        let c = KeychainCredentials.read(service: svc, keychain: keychain)
        XCTAssertTrue(c?.username == "fake-user" && c?.password == "fake-pass")
        XCTAssertTrue(KeychainCredentials.save(service: svc, username: "fake-user2", password: "p2", keychain: keychain))
        XCTAssertTrue(KeychainCredentials.read(service: svc, keychain: keychain)?.username == "fake-user2")
        KeychainCredentials.delete(service: svc, keychain: keychain)
        XCTAssertFalse(KeychainCredentials.exists(service: svc, keychain: keychain))
    }

    func testCurrentCountryCache() async {
        let clock = Clock()
        let n = Counter()
        let p = CurrentCountryProvider(ttl: 600, now: { clock.now }, fetcher: { n.inc(); return "VN" })
        _ = await p.current(); _ = await p.current()
        XCTAssertEqual(n.v, 1)
        clock.advance(601); _ = await p.current()
        XCTAssertEqual(n.v, 2)
    }
    final class Counter: @unchecked Sendable { let l = NSLock(); var v = 0; func inc() { l.lock(); v += 1; l.unlock() } }
}
