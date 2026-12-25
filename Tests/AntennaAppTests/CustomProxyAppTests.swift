import AntennaCore
import Network
import XCTest
@testable import Antenna

/// Custom proxies through the app's own model, player, wall and Settings. No NordVPN data exists here.
@MainActor
final class CustomProxyAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var controller: BatmanController?
    private var window: PlayerWindow?
    private var router: RegionRouter?

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
        Offscreen.size = CGSize(width: 1800, height: 1169)
    }

    override func tearDown() async throws {
        controller?.exit("test teardown")
        window?.orderOut(nil)
        sandbox?.close()
        router?.stop()
        server?.stop()
        controller = nil; window = nil; sandbox = nil; server = nil; router = nil
    }

    private func store(scheme: String = "http", country: String = "GB", port: Int) throws -> RegionSettingsStore {
        let store = try RegionSettingsStore(dataDirectory: sandbox.folder.appendingPathComponent("Regions-\(UUID().uuidString)"))
        try store.save(.init(provider: .custom, customRows: [.init(country: country, host: "127.0.0.1", port: port, scheme: scheme)]))
        return store
    }

    private func channel(_ id: String, _ country: String, _ url: URL) -> Channel {
        Channel(id: id, name: "Test \(id)", country: country, streams: [StreamSource(url: url, labels: ["Geo-blocked"])])
    }

    /// A player whose own country is the US, with the rows of `store`.
    private func player(_ store: RegionSettingsStore) throws -> (AppModel, PlayerController) {
        let model = sandbox.makeModel()
        let router = RegionRouter(provider: try store.makeProvider(), country: CurrentCountryProvider(fetcher: { "US" }),
                                  settings: store.routingSettings)
        self.router = router
        model.playerController.regionRouter = router
        return (model, model.playerController)
    }

    func testBlockedChannelCountsAsPlayableOnlyWithARowForItsCountry() async throws {
        let clock = AppAvailabilityClock()
        let availability = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        let british = channel("uk", "UK", server.url("uk")), french = channel("fr", "FR", server.url("fr"))
        let model = sandbox.makeModel(channels: [british, french], availabilityStore: availability)
        for entry in [british, french] {
            let link = AvailabilityStream(source: entry.streams[0], isGeoBlocked: true)
            for _ in 0..<2 {
                await availability.recordPlayback(link, succeeded: false, httpStatus: 403)
                clock.advance(30)
            }
        }
        let known = await waitUntil(10) { [british, french].allSatisfy { model.availability.status(for: $0) == .blocked } }
        XCTAssertTrue(known, "\(model.availability.records)")
        let store = try store(port: 8080)
        model.regionRouter.settings = store.routingSettings
        model.regionRouter.provider = try store.makeProvider()
        XCTAssertFalse(model.isChannelUnavailable(british))
        XCTAssertTrue(model.isChannelUnavailable(french))
        XCTAssertEqual(model.popularityContext().unavailableChannelIDs, ["fr"], "Quick Switch")
    }

    func testRefusedChannelWithoutARowSaysNotAvailableInYourRegion() async throws {
        let (_, player) = try player(store(port: server.asProxy.port))
        server.setRefuse("fr")
        player.play(channel("fr", "FR", server.url("fr")))
        let ended = await waitUntil(20) { player.phase == .unavailable }
        XCTAssertTrue(ended, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.unavailableReason, "Not available in your region")
        XCTAssertEqual(router?.relayIsRunning, false)
    }

    func testBlockedChannelPlaysThroughASOCKS5Row() async throws {
        let (_, player) = try player(store(scheme: "socks5", port: server.asProxy.port))
        server.setRefuse("uk", exceptViaProxy: true)
        player.play(channel("uk", "GB", server.url("uk")))
        let plays = await waitUntil(20) { player.isPlaying && player.route == "proxy" }
        XCTAssertTrue(plays, "phase \(player.phase), reason \(player.unavailableReason ?? "none"), errors \(player.errors)")
    }

    func testWallDoesNotOfferARefusedChannelWithoutARow() async throws {
        let channels = BatmanLineup.defaultEntries.map { entry in
            Channel(id: entry.id, name: entry.id, country: entry.id.hasPrefix("France24") ? "FR" : nil,
                    streams: [StreamSource(url: server.url(entry.id))])
        }
        server.setRefuse("France24.fr@English")
        let model = sandbox.makeModel(channels: channels)
        let store = try store(port: server.asProxy.port)
        model.regionRouter.settings = store.routingSettings
        model.regionRouter.provider = try store.makeProvider()
        let window = PlayerWindow(frame: Offscreen.virtualScreen)
        let root = PlayerRootView(model: model)
        window.contentView = root
        self.window = window
        let quickSwitch = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {})
        var options = LaunchOptions()
        options.offscreen = true
        options.muted = true
        options.selfTestSeconds = 1_000_000
        let wall = BatmanController(model: model, window: window, root: root, options: options,
            prepareEntry: {}, quickSwitch: { quickSwitch }, networkMonitor: nil)
        controller = wall
        wall.enter()
        let ready = await waitUntil(20) { wall.tiles.count == 20 && wall.tiles.allSatisfy { $0.channel != nil } }
        XCTAssertTrue(ready, "\(wall.tiles.map { $0.channel?.id ?? "" })")
        XCTAssertEqual(wall.tiles[4].channel?.id, "France24.fr@French")
    }

    func testTheTestButtonSpeaksSOCKS5ToASOCKS5Row() async throws {
        let store = try store(scheme: "socks5", port: server.asProxy.port)
        let settings = SettingsRegionsModel(store: store, fakeProviderTests: false)
        await settings.testRow(store.configuration.customRows[0])
        XCTAssertEqual(settings.status, "Works — United Kingdom")
        var closed = store.configuration.customRows[0]
        closed.port = 1
        await settings.testRow(closed)
        XCTAssertEqual(settings.status, "Proxy connection failed. Check the hostname, port, and scheme.")
    }
}
