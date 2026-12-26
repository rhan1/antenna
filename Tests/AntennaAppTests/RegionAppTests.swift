import AVFoundation
import AntennaCore
import XCTest
@testable import Antenna

/// Region routing through the app's own model and player: fake country, a local server as the region server.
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
        let server: ProxyConfig
        func supportedCountries() async throws -> [String] { ["GB"] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? { server }
    }

    /// The app's real NordVPN directory with a fake service; its servers "one" and "two" are both the local server.
    private final class NordService: RegionProxyProvider, @unchecked Sendable {
        let id = "test"; let displayName = "Test"
        private let lock = NSLock()
        private let port: Int
        private var asked = 0
        private var tried: [String] = []
        private var list = ["one", "two"]
        private var failLookups = 0
        private var refuseConnections = 0
        private var login: ProxyCredentials? = ProxyCredentials(username: "user-example", password: "pass-example")
        private var directory: NordProxyDirectory!

        init(port: Int) {
            self.port = port
            directory = NordProxyDirectory(cacheFile: nil, fetcher: { [unowned self] in try answer($0) },
                credentials: { [unowned self] in lock.withLock { login } }, connectCheck: { [unowned self] in connects($0.host) })
        }
        /// The service gives no answer to the next `count` questions.
        func failLookups(_ count: Int) { lock.withLock { failLookups = count } }
        /// The next `count` connections to a server fail.
        func refuseConnections(_ count: Int) { lock.withLock { refuseConnections = count } }
        func setServers(_ names: [String]) { lock.withLock { list = names } }
        func removeLogin() { lock.withLock { login = nil } }
        /// The servers connected to, in order.
        var used: [String] { lock.withLock { tried } }
        var questions: Int { lock.withLock { asked } }

        private func answer(_ url: URL) throws -> Data {
            try lock.withLock {
                asked += 1
                if failLookups > 0 { failLookups -= 1; throw URLError(.timedOut) }
                if url.path.hasSuffix("/countries") { return Data(#"[{"id":227,"code":"GB"}]"#.utf8) }
                return try JSONSerialization.data(withJSONObject: list.enumerated().map { load, name in
                    ["name": name, "load": load, "technologies": [["identifier": "proxy_ssl",
                        "metadata": [["name": "proxy_hostname", "value": name]]]]]
                })
            }
        }
        private func connects(_ host: String) -> Bool {
            lock.withLock {
                tried.append(host)
                if refuseConnections > 0 { refuseConnections -= 1; return false }
                return true
            }
        }
        func supportedCountries() async throws -> [String] { ["GB"] }
        func proxy(for countryCode: String) async throws -> ProxyConfig? {
            let server = try await NordProxyProvider(directory: directory).proxy(for: countryCode)
            return server.map { ProxyConfig(host: $0.host == "one" ? "127.0.0.1" : "localhost", port: port) }
        }
        func serverFailed(_ server: ProxyConfig, for countryCode: String) {
            NordProxyProvider(directory: directory)
                .serverFailed(ProxyConfig(host: server.host == "localhost" ? "two" : "one", port: port), for: countryCode)
        }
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
        router = RegionRouter(provider: Provider(server: server.asProxy),
            country: CurrentCountryProvider(now: { country.now() }, fetcher: lookUp ?? { country.lookUp() }),
            settings: RegionRoutingSettings(activeProviderID: "test", defaultMode: mode))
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
        _ = await waitUntil(40) {
            if plays() || player.phase == .unavailable { return true }
            runRetries(player)
            return false
        }
        XCTAssertTrue(plays(), "phase \(player.phase), route \(player.route), reason \(player.unavailableReason ?? "none"), errors \(player.errors), "
                      + "relay \(router.relayStats.map { "\($0)" } ?? "none"), server asked for \(server.requests)",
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
        player.play(british("news", labels: ["Geo-blocked"]))
        await waitForPlay(player, route: "direct")

        // The network says nothing about this change.
        country.move(to: "US")
        server.setRefuse("bbc", exceptViaProxy: true)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(country.lookups, 2)
    }

    // MARK: playback-6

    func testRoutedChannelGetsTheNormalRetries() async {
        let player = makeModel(Country("US"), mode: .always).playerController
        server.setDrop("bbc", true)
        player.play(british("bbc"))
        _ = await waitUntil(20) {
            if player.phase == .loading(stream: 0, attempt: 3) || player.phase == .unavailable { return true }
            runRetries(player)
            return false
        }
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 3), "reason \(player.unavailableReason ?? "none"), errors \(player.errors)")
        server.setDrop("bbc", false)
        await waitForPlay(player, route: "proxy")
    }

    func testRoutedChannelThatOnlyLostItsLineIsNotCalledRegionBlocked() async {
        let player = makeModel(Country("US"), mode: .always).playerController
        server.setDrop("bbc", true)
        player.play(british("bbc"))
        await waitForEnd(player)
        XCTAssertEqual(player.errors.count, PlaybackStateMachine.maxRetries + 1, "\(player.errors)")
        XCTAssertNil(player.unavailableReason)
    }

    func testRefusalThroughTheRegionServerGivesUpAtOnce() async {
        let player = makeModel(Country("US"), mode: .always).playerController
        server.setRefuse("bbc")
        player.play(british("bbc"))
        await waitForEnd(player)
        XCTAssertEqual(player.errors.count, 1, "\(player.errors)")
        XCTAssertEqual(player.unavailableReason, "Not available in your region")
    }

    func testRefusalThroughTheRegionServerEndsTheSecondPlayerAtOnce() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = makeModel(Country("US"), mode: .always).playerController
        server.setRefuse("file")
        player.play(british("file", labels: nil, server.fileURL("file")))
        await waitForEnd(player)
        XCTAssertEqual(player.errors.count, 1, "\(player.errors)")
        XCTAssertEqual(player.unavailableReason, "Not available in your region")
    }

    func testRetryStaysOnTheRegionServerAfterADirectRefusal() async throws {
        let player = makeModel(Country("US")).playerController
        server.setRefuse("bbc", exceptViaProxy: true)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        try await breakOff(player, "CoreMediaErrorDomain", -12888)
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 1))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(player.errors.count, 1, "\(player.errors)")
    }

    func testGoodPlayGivesTheRepairBack() async throws {
        let player = makeModel(Country("US"), mode: .always).playerController
        player.play(british("bbc"))
        for repair in 1...3 {
            let playing = await waitUntil(15) { player.isPlaying && player.secondsAdvanced > 2.5 }
            XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
            sandbox.clock.advance(by: PlaybackStateMachine.healthyPlayDuration + 1)
            try await breakOff(player)
            XCTAssertEqual(router.relayStats?.playbackRecoveries, repair, "phase \(player.phase), errors \(player.errors)")
        }
        await waitForPlay(player, route: "proxy")
        XCTAssertFalse(player.everUnavailable)
    }

    func testRepairThatNeverStartsGoesOnWithTheRetries() async throws {
        let player = makeModel(Country("US"), mode: .always).playerController
        player.makeTimer = { [clock = sandbox.clock] in clock.makeTimer($0, $1) }
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        server.setHang("bbc", true)
        // Only the start timeout may act here, not the check for a frozen picture.
        player.uptime = { 1000 }
        try await breakOff(player)
        sandbox.clock.advance(by: PlaybackStateMachine.startTimeout + 1)
        let retries = await waitUntil(5) { player.phase == .loading(stream: 0, attempt: 1) }
        XCTAssertTrue(retries, "phase \(player.phase), errors \(player.errors)")
    }

    func testRetryKeepsTheTunnelOfAVPNCommand() async throws {
        let player = makeModel(Country("US"), mode: .always).playerController
        let connects = Country("GB")
        router.provider = CommandVPNProvider(connectTemplate: "never-run {country}", restoreCommand: nil)
        router.connectSystemRoute = { _ in _ = connects.lookUp() }
        player.play(british("bbc"))
        await waitForPlay(player, route: "command")
        try await breakOff(player)
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 1))
        await waitForPlay(player, route: "command")
        XCTAssertEqual(connects.lookups, 1, "a retry must not switch the VPN again")
    }

    // MARK: RA-1

    /// Lets everything that is due run, for `seconds` on the fake clock.
    private func pass(_ seconds: Int) async throws {
        for _ in 0..<seconds {
            sandbox.clock.advance(by: 1)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testNetworkChangesOfTheVPNCommandStartNoReload() async throws {
        let player = makeModel(Country("US"), mode: .always).playerController
        let connects = Country("GB"), network = sandbox.network
        router.provider = CommandVPNProvider(connectTemplate: "never-run {country}", restoreCommand: nil)
        router.connectSystemRoute = { _ in
            _ = connects.lookUp()
            await network.push(FakeNetworkPath.vpn)
        }
        await network.push(FakeNetworkPath.wifi)
        player.play(british("bbc"))
        await waitForPlay(player, route: "command")
        // The system reports the tunnel's other changes late.
        await network.push(FakeNetworkPath.wifi)
        await network.push(FakeNetworkPath.vpn)
        try await pass(20)
        await waitForPlay(player, route: "command")
        XCTAssertEqual(connects.lookups, 1, "the command's own network change ran it again")
        XCTAssertEqual(player.playSessionCount, 1)
    }

    func testReloadPlannedBeforeTheVPNCommandDoesNotInterruptIt() async throws {
        let player = makeModel(Country("US")).playerController
        let connects = Country("GB"), clock = sandbox.clock
        router.provider = CommandVPNProvider(connectTemplate: "never-run {country}", restoreCommand: nil)
        router.connectSystemRoute = { _ in
            _ = connects.lookUp()
            await MainActor.run { clock.advance(by: FeedRecoveryPolicy.debounce) }
        }
        await sandbox.network.push(FakeNetworkPath.vpn)
        player.play(british("bbc"))
        await waitForPlay(player, route: "direct")
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(clock.pending, 1, "the change came before the command")
        try await breakOff(player, "CoreMediaErrorDomain", 403)
        await waitForPlay(player, route: "command")
        try await pass(10)
        await waitForPlay(player, route: "command")
        XCTAssertEqual(connects.lookups, 1)
        XCTAssertEqual(player.playSessionCount, 1)
    }

    func testReturningInternetStillReloadsAVPNCommandChannelThatGaveUp() async throws {
        let player = makeModel(Country("US"), mode: .always).playerController
        router.provider = CommandVPNProvider(connectTemplate: "never-run {country}", restoreCommand: nil)
        router.connectSystemRoute = { _ in }
        await sandbox.network.push(FakeNetworkPath.vpn)
        player.play(british("bbc"))
        await waitForPlay(player, route: "command")
        server.setDrop("bbc", true)
        await sandbox.network.push(FakeNetworkPath.down)
        try await breakOff(player)
        await waitForEnd(player)
        server.setDrop("bbc", false)
        await sandbox.network.push(FakeNetworkPath.vpn)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        await waitForPlay(player, route: "command")
        XCTAssertEqual(player.playSessionCount, 2)
    }

    // MARK: playback-10

    func testHiccupOfALabeledChannelThatWorksHereStaysDirect() async throws {
        let clock = AppAvailabilityClock()
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        let model = makeModel(Country("US"), availabilityStore: store)
        let player = model.playerController
        let channel = british("bbc", labels: ["Geo-blocked"])
        let link = AvailabilityStream(source: channel.streams[0], isGeoBlocked: true)
        await store.recordPlayback(link, succeeded: true)
        let known = await waitUntil(5) { model.availability.records[link.id]?.status == .ok }
        XCTAssertTrue(known)
        model.play(channel)
        await waitForPlay(player, route: "direct")
        try await breakOff(player)
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 1), "route \(player.route), reason \(player.unavailableReason ?? "none")")
        await waitForPlay(player, route: "direct")
        XCTAssertNil(player.unavailableReason)
        XCTAssertFalse(router.relayIsRunning)
    }

    func testLabeledChannelThatShowedAPictureKeepsItsRetries() async throws {
        let player = makeModel(Country("US")).playerController
        router.provider = nil
        player.routingAvailability = { _, _ in [StreamAvailability(status: .unknown, labels: ["Geo-blocked"])] }
        player.play(british("bbc", labels: ["Geo-blocked"]))
        await waitForPlay(player, route: "direct")
        player.recordDecodedFrame()
        // The retry has shown no picture yet; the link has.
        for attempt in 1...2 {
            try await breakOff(player)
            XCTAssertEqual(player.phase, .loading(stream: 0, attempt: attempt), "reason \(player.unavailableReason ?? "none")")
            await waitForPlay(player, route: "direct")
        }
    }

    func testOldRefusalInTheLogIsNotTheReasonForALaterTimeout() async throws {
        let player = makeModel(Country("US")).playerController
        server.setVariants("bbc", ["refused", "good"])
        server.setRefuse("refused")
        player.play(british("bbc"))
        await waitForPlay(player, route: "direct")
        let logged = player.player.currentItem?.errorLog()?.events.map(\.errorStatusCode) ?? []
        XCTAssertFalse(logged.isEmpty, "the refused rendition must be in the log")
        try await breakOff(player)
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 1), "route \(player.route), log \(logged)")
        await waitForPlay(player, route: "direct")
    }

    func testRealRefusalOfAWorkingChannelStillSwitches() async {
        let player = makeModel(Country("US")).playerController
        player.routingAvailability = { _, _ in [StreamAvailability(status: .ok, labels: ["Geo-blocked"])] }
        server.setRefuse("bbc", exceptViaProxy: true)
        player.play(british("bbc", labels: ["Geo-blocked"]))
        await waitForPlay(player, route: "proxy")
    }

    func testOnlyAnAnswerFromTheServerIsSavedAsBlocked() async throws {
        let clock = AppAvailabilityClock()
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        let model = makeModel(Country("US"), mode: .always, availabilityStore: store)
        let player = model.playerController
        // Played through the region server, which says nothing about here.
        let routed = british("bbc")
        for _ in 0..<2 {
            model.play(routed)
            await waitForPlay(player, route: "proxy")
            player.recordDecodedFrame()
            try await Task.sleep(nanoseconds: 100_000_000)
            clock.advance(30)
        }
        // Never answered, only labeled.
        router.provider = nil
        let silent = british("silent", labels: ["Geo-blocked"], deadURL)
        for _ in 0..<2 {
            model.play(silent)
            await waitForEnd(player)
            try await Task.sleep(nanoseconds: 100_000_000)
            clock.advance(30)
        }
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: routed), .unknown, "played through the region server")
        XCTAssertEqual(snapshot.status(for: silent), .unknown, "a dead line is no answer")
    }

    // MARK: playback-11

    func testRegionOfAnotherChannelLeavesThePlayingOneAlone() async throws {
        let model = sandbox.makeModel()
        let settings = RegionSettingsIntegration(model: model, dataDirectory: sandbox.folder.appendingPathComponent("Regions"))
        let store = try XCTUnwrap(settings.store)
        try store.save(.init(provider: .custom, customRows: [.init(country: "GB", host: "proxy.example.com")]))
        let installed = await waitUntil(5) { model.regionRouter.provider != nil }
        XCTAssertTrue(installed)
        let player = model.playerController
        model.play(testChannel("a", server.url("a")))
        await waitForPlay(player, route: "direct")
        let item = player.player.currentItem

        model.setRoutingOverride(.off, channelID: "b")
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(player.playSessionCount, 1, "the playing channel must not start again")
        XCTAssertTrue(player.player.currentItem === item)
        XCTAssertNotNil(model.regionRouter.provider)
        XCTAssertEqual(model.regionRouter.settings.mode(forChannel: "b"), .off)
        XCTAssertEqual(store.routingSettings.channelOverrides["b"], .off)

        let before = player.playSessionCount
        model.setRoutingOverride(.off, channelID: "a")
        let restarted = await waitUntil(5) { player.playSessionCount == before + 1 }
        XCTAssertTrue(restarted, "the playing channel follows its own setting")
        await waitForPlay(player, route: "direct")
        model.setRoutingOverride(.off, channelID: "a")
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(player.playSessionCount, before + 1, "the same choice again changes nothing")
    }

    // MARK: playback-14

    func testChannelThatPlaysFromHereNeverAsksForTheCountry() async {
        let country = Country("US")
        let player = makeModel(country, lookUp: {
            _ = country.lookUp()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return nil
        }).playerController
        for id in ["news", "sport"] {
            player.play(british(id))
            await waitForPlay(player, route: "direct")
            XCTAssertLessThan(player.routeSetupSeconds, 1)
        }
        XCTAssertEqual(country.lookups, 0)
    }

    func testFailedCountryLookupIsRememberedForAMinute() async {
        let country = Country("US")
        let player = makeModel(country, mode: .always, lookUp: { _ = country.lookUp(); return nil }).playerController
        for id in ["news", "sport"] {
            player.play(british(id))
            await waitForPlay(player, route: "proxy")
        }
        XCTAssertEqual(country.lookups, 1, "the second change must not wait again")
        country.move(to: "US") // a minute later
        player.play(british("news"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(country.lookups, 2)
        await sandbox.network.push(FakeNetworkPath.vpn)
        player.play(british("sport"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(country.lookups, 3, "another network may answer")
    }

    func testLookupCutShortByAChannelChangeIsNotAFailedOne() async {
        let country = Country("GB")
        let player = makeModel(country, mode: .always, lookUp: {
            let code = country.lookUp()
            if country.lookups == 1 { do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return nil } }
            return code
        }).playerController
        player.play(british("news"))
        let asked = await waitUntil(5) { country.lookups == 1 }
        XCTAssertTrue(asked)
        player.play(british("sport"))
        await waitForPlay(player, route: "direct")
        XCTAssertEqual(country.lookups, 2)
    }

    // MARK: playback-18

    private func makeNord(_ model: AppModel) -> NordService {
        let service = NordService(port: server.asProxy.port)
        router.provider = service
        return service
    }

    func testReloadTakesAnotherServer() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        player.reload()
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(nord.used, ["one", "two"])
        player.reload()
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(nord.used, ["one", "two", "one"])
        XCTAssertEqual(nord.questions, 2, "the list itself is kept")
    }

    func testRetryAfterAFailureTakesAnotherServer() async throws {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        try await breakOff(player, "CoreMediaErrorDomain", -12888)
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(nord.used, ["one", "two"])
        // The next channel starts on the good server too.
        player.play(british("news"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(nord.used, ["one", "two", "two"])
    }

    func testFrozenPictureTakesAnotherServer() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        player.player.pause()
        let left = await waitUntil(15) {
            sandbox.clock.advance(by: 0.1)
            return nord.used.count == 2
        }
        XCTAssertTrue(left, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(nord.used, ["one", "two"])
    }

    func testNetworkChangeKeepsTheServer() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        await sandbox.network.push(FakeNetworkPath.wifi)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        await sandbox.network.push(FakeNetworkPath.vpn)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(nord.used, ["one", "one"])
    }

    // MARK: playback-19

    func testFailedServerLookupIsTriedAgain() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        nord.failLookups(2)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(player.errors.count, 2, "\(player.errors)")
        XCTAssertFalse(player.everUnavailable)
    }

    func testServersThatDoNotConnectForAMomentAreTriedAgain() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        nord.refuseConnections(2)
        player.play(british("bbc"))
        await waitForPlay(player, route: "proxy")
        XCTAssertEqual(player.errors.count, 1, "\(player.errors)")
    }

    func testServerLookupThatKeepsFailingEndsAfterTheNormalRetries() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        nord.failLookups(100)
        player.play(british("bbc"))
        await waitForEnd(player)
        XCTAssertEqual(player.errors.count, PlaybackStateMachine.maxRetries + 1, "\(player.errors)")
        XCTAssertEqual(player.unavailableReason, "Not available in your region")
    }

    func testCountryWithoutAServerOrMissingLoginEndsAtOnce() async {
        let model = makeModel(Country("US"), mode: .always)
        let player = model.playerController, nord = makeNord(model)
        nord.setServers([])
        player.play(british("bbc"))
        await waitForEnd(player)
        XCTAssertEqual(player.errors, ["stream 0: No server for United Kingdom from Test"])
        nord.removeLogin()
        player.play(british("bbc"))
        await waitForEnd(player)
        XCTAssertEqual(player.errors, ["stream 0: Not available in your region"])
    }
}
