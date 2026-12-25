import AVFoundation
import AntennaCore
import XCTest
@testable import Antenna

/// Region routing through the app's own model and player: fake country, fake server directory, a relay without a proxy.
@MainActor
final class RegionAppTests: XCTestCase {
    private final class Country: @unchecked Sendable {
        private let lock = NSLock()
        private var code: String
        private var date = Date(timeIntervalSince1970: 1_800_000_000)
        private var count = 0
        init(_ code: String) { self.code = code }
        func move(to code: String) { lock.withLock { self.code = code; date += 60 } }
        func now() -> Date { lock.withLock { date } }
        func lookUp() -> String { lock.withLock { count += 1; return code } }
        var lookups: Int { lock.withLock { count } }
    }
    private struct Provider: RegionProxyProvider {
        let id = "test"; let displayName = "Test"
        func supportedCountries() async throws -> [String] { ["GB"] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? { ProxyConfig(host: "127.0.0.1", port: 1) }
    }

    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var router: RegionRouter!

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
    }

    override func tearDown() async throws {
        sandbox?.close()
        router?.stop()
        server?.stop()
        sandbox = nil; server = nil; router = nil
    }

    private func makeModel(_ country: Country, mode: RoutingMode = .whenBlocked, availabilityStore: AvailabilityStore? = nil,
                           lookUp: (@Sendable () async -> String?)? = nil) -> AppModel {
        let model = sandbox.makeModel(availabilityStore: availabilityStore)
        router = RegionRouter(provider: Provider(),
            country: CurrentCountryProvider(now: { country.now() }, fetcher: lookUp ?? { country.lookUp() }),
            settings: RegionRoutingSettings(activeProviderID: "test", defaultMode: mode),
            makeRelay: { _, headers in try ProxyRelay(config: nil, headers: headers) })
        model.playerController.regionRouter = router
        return model
    }

    private func british(_ id: String, labels: [String]? = nil, _ url: URL? = nil) -> Channel {
        Channel(id: id, name: "Test \(id)", country: "GB", streams: [StreamSource(url: url ?? server.url(id), labels: labels)])
    }

    /// Lets the next retry come due on the fake clock.
    private func runRetries(_ player: PlayerController) {
        if case .loading(_, let attempt) = player.phase, attempt > 0 { sandbox.clock.advance(by: PlaybackStateMachine.retryDelay) }
    }

    private func waitForPlay(_ player: PlayerController, route: String, file: StaticString = #filePath, line: UInt = #line) async {
        func plays() -> Bool { player.phase == .playing(stream: 0) && player.isPlaying && player.route == route }
        _ = await waitUntil(15) {
            if plays() || player.phase == .unavailable { return true }
            runRetries(player)
            return false
        }
        XCTAssertTrue(plays(), "phase \(player.phase), route \(player.route), reason \(player.unavailableReason ?? "none"), errors \(player.errors)",
                      file: file, line: line)
    }

    private func waitForEnd(_ player: PlayerController, file: StaticString = #filePath, line: UInt = #line) async {
        let ended = await waitUntil(20) {
            if player.phase == .unavailable { return true }
            runRetries(player)
            return false
        }
        XCTAssertTrue(ended, "phase \(player.phase), errors \(player.errors)", file: file, line: line)
    }

    /// The report AVPlayer sends when a playing item breaks off.
    private func breakOff(_ player: PlayerController, _ domain: String = NSURLErrorDomain, _ code: Int = NSURLErrorTimedOut) async throws {
        let item = try XCTUnwrap(player.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: domain, code: code)])
        let seen = await waitUntil(5) { player.player.currentItem !== item }
        XCTAssertTrue(seen, "the player did not react to the failure")
    }

    // MARK: playback-3

    func testVPNOffReachesABlockedChannelAtOnce() async {
        let country = Country("GB")
        let player = makeModel(country).playerController
        await sandbox.network.push(FakeNetworkPath.vpn)
        player.play(british("bbc", labels: ["Geo-blocked"]))
        await waitForPlay(player, route: "direct")

        country.move(to: "US")
        await sandbox.network.push(FakeNetworkPath.wifi)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(country.lookups, 2)
    }

    func testLookupThatStartedBeforeTheNetworkChangeIsNotRemembered() async {
        let country = Country("GB")
        let network = sandbox.network
        let player = makeModel(country, lookUp: {
            let code = country.lookUp()
            if country.lookups == 1 {
                country.move(to: "US")
                await network.push(FakeNetworkPath.wifi)
            }
            return code
        }).playerController
        await network.push(FakeNetworkPath.vpn)
        player.play(british("bbc", labels: ["Geo-blocked"]))
        let changed = await waitUntil(5) { country.lookups == 1 && sandbox.clock.pending == 1 }
        XCTAssertTrue(changed)
        // The old lookup has answered once its channel starts.
        await waitForPlay(player, route: "direct")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        await waitForPlay(player, route: "proxy")
    }

    func testRefusalInTheOwnCountryLooksTheCountryUpAgain() async {
        let country = Country("GB")
        let player = makeModel(country).playerController
        player.play(british("news"))
        await waitForPlay(player, route: "direct")

        // The network says nothing about this change.
        country.move(to: "US")
        server.setRefuse("bbc") { [router] in router?.relayIsRunning != true }
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(country.lookups, 2)
    }
}
