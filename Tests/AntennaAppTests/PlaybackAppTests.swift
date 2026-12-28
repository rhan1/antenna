import AntennaCore
import AppKit
import AVFoundation
import Combine
import IOKit.pwr_mgt
import XCTest
@testable import Antenna

/// The first checks of the app itself: switching, network changes, pins and recents through its own objects.
@MainActor
final class PlaybackAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: LoopbackHLS!
    private var window: PlayerWindow?

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = try await LoopbackHLS.start()
    }

    override func tearDown() async throws {
        sandbox?.close()
        window = nil
        server?.stop()
        sandbox = nil
        server = nil
    }

    func testDeadAddressMovesToTheNext() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("news", deadURL, server.url("second")))
        let moved = await waitUntil {
            if player.phase == .playing(stream: 1) { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(moved, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.errors.filter { $0.hasPrefix("stream 0 ") }.count, PlaybackStateMachine.maxRetries + 1,
                       "the dead address gets its retries first: \(player.errors)")
        XCTAssertFalse(player.errors.contains { $0.hasPrefix("stream 1") }, "the next address plays at the first try: \(player.errors)")
        XCTAssertGreaterThan(server.playlistRequests("second"), 0)
        XCTAssertFalse(player.everUnavailable)
    }

    func testNetworkChangeReloadsOnce() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("news", server.url("news")))
        let started = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(sandbox.clock.pending, 0, "the first report is only the starting point")

        // A VPN switch reports several changes in a row.
        for change in [FakeNetworkPath.down, FakeNetworkPath.vpn, FakeNetworkPath.wifi, FakeNetworkPath.vpn] {
            await sandbox.network.push(change)
        }
        XCTAssertEqual(sandbox.clock.pending, 1)
        XCTAssertEqual(player.playSessionCount, 1, "nothing reloads before the network has settled")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)

        let again = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(again, "phase \(player.phase), errors \(player.errors)")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)
        XCTAssertEqual(sandbox.clock.pending, 0)
        XCTAssertEqual(model.current?.id, "news")
    }

    func testCommandOneToFourPlayThePins() async throws {
        let pins = ["p1", "p2", "p3", "p4"]
        let channels = (["start"] + pins).map { testChannel($0, server.url($0)) }
        let app = try sandbox.launchApp(channels: channels, start: "start", pins: pins)
        let model = try XCTUnwrap(app.model)
        XCTAssertEqual(model.current?.id, "start")
        XCTAssertTrue(model.playerController.player.isMuted)
        let shown = NSApp.windows.filter(\.isVisible).map(\.frame)
        XCTAssertFalse(shown.contains { OffscreenGeometry.intersectsAny($0, screens: NSScreen.screens.map(\.frame)) })

        for number in [3, 1, 4, 2] {
            XCTAssertTrue(try pressCommand("\(number)"), "Cmd-\(number) is not in the menu")
            XCTAssertEqual(model.current?.id, "p\(number)")
            let plays = await waitUntil { model.playerController.phase == .playing(stream: 0) }
            XCTAssertTrue(plays, "Cmd-\(number): \(model.playerController.phase), \(model.playerController.errors)")
            XCTAssertGreaterThan(server.playlistRequests("p\(number)"), 0)
        }
        XCTAssertEqual(model.pinned, pins)
    }

    func testPlayedChannelLandsInRecentsOnce() async throws {
        let channels = [testChannel("dead", deadURL), testChannel("news", server.url("news")), testChannel("music", server.url("music"))]
        let app = try sandbox.launchApp(channels: channels, start: "dead")
        let model = try XCTUnwrap(app.model)
        // The app's own window pulls the pictures: a channel counts as played with its first picture.
        func watch(_ id: String) async {
            model.play(id: id)
            let seen = await waitUntil { model.recents.first == id }
            XCTAssertTrue(seen, "\(id): \(model.playerController.phase), \(model.playerController.errors)")
        }
        await watch("news")
        XCTAssertEqual(model.recents, ["news"], "a channel that never played does not count")

        model.playerController.lastFrameSize = .zero
        app.reloadChannel(nil)
        let reloaded = await waitUntil { model.playerController.playSessionCount == 3 && model.playerController.lastFrameSize != .zero }
        XCTAssertTrue(reloaded, "phase \(model.playerController.phase), errors \(model.playerController.errors)")
        XCTAssertEqual(model.recents, ["news"])
        XCTAssertEqual(try XCTUnwrap(model.popularityHistory.snapshot()["news"]).count, 1, accuracy: 0.01, "a reload is not a second watch")

        await watch("music")
        await watch("news")
        XCTAssertEqual(model.recents, ["news", "music"])
        XCTAssertEqual(model.prefs.recents, ["news", "music"])
        XCTAssertEqual(model.prefs.lastChannelID, "news")
    }

    // playback-2 / tablet-10 (Mac)
    func testUnavailableChannelReloadsWhenInternetReturnsWithoutMarkingOffline() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        let channel = testChannel("solo", server.url("solo"))

        server.setDrop("solo", true)
        await sandbox.network.push(FakeNetworkPath.down)
        model.play(channel)
        let gaveUp = await waitUntil {
            if player.phase == .unavailable { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(gaveUp, "phase \(player.phase), errors \(player.errors)")
        XCTAssertTrue(player.showsReloadButton)

        // Wait a tick for any observation task; losing internet must never mark the channel offline.
        try? await Task.sleep(nanoseconds: 100_000_000)
        let statusWhileOffline = await model.availabilityStore.snapshot().status(for: channel)
        XCTAssertEqual(statusWhileOffline, .unknown, "losing internet must not mark a channel offline")

        // Stays quiet while still offline.
        sandbox.clock.advance(by: 30)
        XCTAssertEqual(player.playSessionCount, 1)

        // Internet returns: reloads once after settle and plays.
        server.setDrop("solo", false)
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(sandbox.clock.pending, 1, "network return should schedule one reload from unavailable")
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)

        let playing = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertFalse(player.showsReloadButton)
    }

    // playback-2: playing -> Wi-Fi drops until Channel unavailable -> Wi-Fi returns
    func testPlayingChannelRecoversAfterWifiDropToUnavailable() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        let channel = testChannel("solo", server.url("solo"))

        server.setShort("solo", true)
        model.play(channel)
        let started = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")
        await sandbox.network.push(FakeNetworkPath.wifi)

        // Wi-Fi drops; the buffered 2 s clip ends and all retries fail with no network.
        server.setDrop("solo", true)
        await sandbox.network.push(FakeNetworkPath.down)
        let gaveUp = await waitUntil {
            if player.phase == .unavailable { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(gaveUp, "phase \(player.phase), errors \(player.errors)")

        // Wi-Fi returns: reloads once after settle and plays.
        server.setDrop("solo", false)
        server.setShort("solo", false)
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(sandbox.clock.pending, 1)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)
        let recovered = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(recovered, "phase \(player.phase), errors \(player.errors)")
    }

    // playback-4
    func testLinkThatStartsAndDiesMovesToNextLink() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        server.setShort("flaky", true)
        model.play(testChannel("tv", server.url("flaky"), server.url("steady")))

        let moved = await waitUntil(20) {
            if player.phase == .playing(stream: 1) { return true }
            if case .loading = player.phase, sandbox.clock.pending > 0 {
                sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            }
            return false
        }
        XCTAssertTrue(moved, "flaky link should step down to stream 1 (phase \(player.phase), flaky requests \(server.playlistRequests("flaky")), errors \(player.errors))")
        XCTAssertGreaterThan(server.playlistRequests("steady"), 0)
        XCTAssertEqual(player.errors.filter { $0.hasPrefix("stream 0") }.count, PlaybackStateMachine.maxRetries + 1)
    }

    func testHealthyPlaybackEarnsRetriesBack() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        server.setShort("steady", true)
        model.play(testChannel("tv", server.url("steady"), server.url("backup")))

        // Five failures separated by a minute of healthy play never exhaust retries or leave stream 0.
        var recovered = 0
        var earnedForPlay = false
        let done = await waitUntil(25) {
            if player.phase == .playing(stream: 0) {
                if !earnedForPlay {
                    earnedForPlay = true
                    sandbox.clock.advance(by: PlaybackStateMachine.healthyPlayDuration + 1)
                    recovered += 1
                    if recovered == 5 { return true }
                }
            } else {
                earnedForPlay = false
                if case .loading = player.phase, sandbox.clock.pending > 0 {
                    sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
                }
            }
            return false
        }
        XCTAssertTrue(done, "phase \(player.phase), recovered \(recovered), errors \(player.errors)")
        XCTAssertEqual(server.playlistRequests("backup"), 0, "healthy playback should stay on stream 0")
    }

    // RA-6
    func testFrozenPictureAfterHealthyPlayDoesNotUseUpTheRetries() async throws {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("tv", server.url("steady"), server.url("backup")))
        for freeze in 1...2 {
            let playing = await waitUntil(15) { player.phase == .playing(stream: 0) && player.secondsAdvanced > 1 }
            XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
            sandbox.clock.advance(by: PlaybackStateMachine.healthyPlayDuration + 1)
            // The once-a-second check has to see the picture move.
            try await Task.sleep(nanoseconds: 1_500_000_000)
            player.player.pause()
            try await Task.sleep(nanoseconds: 2_200_000_000)
            sandbox.clock.advance(by: FeedRecoveryPolicy.buttonAfter + 1)
            let shown = await waitUntil(5) { player.showsReloadButton }
            XCTAssertTrue(shown, "phase \(player.phase)")
            sandbox.clock.advance(by: FeedRecoveryPolicy.stallReloadAfter - FeedRecoveryPolicy.buttonAfter)
            let left = await waitUntil(5) {
                sandbox.clock.advance(by: 0)
                return player.phase != .playing(stream: 0)
            }
            XCTAssertTrue(left, "phase \(player.phase)")
            XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 1), "freeze \(freeze): \(player.errors)")
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
        }
    }

    // playback-5
    func testWorkingLinkPlayedBeforeRecordedDeadOrBlockedLinks() async {
        let dead = StreamSource(url: server.url("dead"))
        let blocked = StreamSource(url: server.url("blocked"), labels: ["Geo-blocked"])
        let working = StreamSource(url: server.url("working"))
        let channel = Channel(id: "bbc.eu@SD", name: "BBC News Europe", country: "GB", streams: [dead, blocked, working])
        let clock = AppAvailabilityClock()
        let model = sandbox.makeModel(channels: [channel], availabilityStore: AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() }))
        let player = model.playerController

        let deadEntry = AvailabilityStream(source: dead)
        let blockedEntry = AvailabilityStream(source: blocked, isGeoBlocked: true)
        let workingEntry = AvailabilityStream(source: working)
        // A mark needs a second failure 30 seconds later.
        for _ in 0..<2 {
            await model.availabilityStore.recordPlayback(deadEntry, succeeded: false, httpStatus: 404)
            await model.availabilityStore.recordPlayback(blockedEntry, succeeded: false, httpStatus: 403)
            clock.advance(30)
        }
        await model.availabilityStore.recordPlayback(workingEntry, succeeded: true)
        let synced = await waitUntil(5) {
            model.availability.records[deadEntry.id]?.status == .offline &&
            model.availability.records[blockedEntry.id]?.status == .blocked &&
            model.availability.records[workingEntry.id]?.status == .ok
        }
        XCTAssertTrue(synced)

        model.play(channel)
        let played = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(played, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.channel?.streams.map(\.url), [working.url, blocked.url, dead.url],
                       "working/unchecked links must come first, then blocked, then offline")
        XCTAssertGreaterThan(server.playlistRequests("working"), 0)
        XCTAssertEqual(server.playlistRequests("dead"), 0, "known offline link should not be tried first")
        XCTAssertEqual(server.playlistRequests("blocked"), 0, "known blocked link should not be tried first")
    }

    func testWorkingLinkPlaysDirectlyWithoutConnectingViaProxyForBlockedFirstLink() async {
        final class CountingProvider: RegionProxyProvider, @unchecked Sendable {
            let id = "test"; let displayName = "Test"
            private let lock = NSLock()
            private var calls = 0
            var proxyCalls: Int { lock.withLock { calls } }
            func supportedCountries() async throws -> [String] { ["GB"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? {
                lock.withLock { calls += 1 }
                return nil
            }
        }
        let blocked = StreamSource(url: server.url("bbc-blocked"), labels: ["Geo-blocked"])
        let direct = StreamSource(url: server.url("bbc-direct"))
        let channel = Channel(id: "bbc.eu@SD", name: "BBC News Europe", country: "GB", streams: [blocked, direct])
        let clock = AppAvailabilityClock()
        let model = sandbox.makeModel(channels: [channel], availabilityStore: AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() }))
        let provider = CountingProvider()
        model.regionRouter.provider = provider
        model.regionRouter.settings = RegionRoutingSettings(activeProviderID: provider.id, defaultMode: .whenBlocked)
        let player = model.playerController

        let blockedEntry = AvailabilityStream(source: blocked, isGeoBlocked: true)
        let directEntry = AvailabilityStream(source: direct)
        for _ in 0..<2 {
            await model.availabilityStore.recordPlayback(blockedEntry, succeeded: false, httpStatus: 403)
            clock.advance(30)
        }
        await model.availabilityStore.recordPlayback(directEntry, succeeded: true)
        let synced = await waitUntil(5) {
            model.availability.records[blockedEntry.id]?.status == .blocked &&
            model.availability.records[directEntry.id]?.status == .ok
        }
        XCTAssertTrue(synced)

        model.play(channel)
        let played = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(played, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.route, "direct")
        XCTAssertEqual(provider.proxyCalls, 0, "working direct link must play without triggering proxy lookup")
        XCTAssertGreaterThan(server.playlistRequests("bbc-direct"), 0)
        XCTAssertEqual(server.playlistRequests("bbc-blocked"), 0)
    }

    // playback-12: quick VPN switch (down then up 3 s later) must not drop the second change and leave a hung socket
    func testQuickVPNSwitchReloadsAgainAfterDebounceAndRecoversHungConnection() async {
        let model = sandbox.makeModel()
        let player = model.playerController
        model.play(testChannel("vpn", server.url("vpn")))
        let started = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")
        await sandbox.network.push(FakeNetworkPath.vpn)

        // VPN server 1 drops to Wi-Fi; reload #1 fires after 1.5 s and opens a connection that hangs on the cutover.
        server.setHang("vpn", true)
        await sandbox.network.push(FakeNetworkPath.wifi)
        XCTAssertEqual(sandbox.clock.pending, 1)
        sandbox.clock.advance(by: FeedRecoveryPolicy.settleDelay)
        XCTAssertEqual(player.playSessionCount, 2)
        let hungRequestSent = await waitUntil(5) { server.playlistRequests("vpn") >= 2 }
        XCTAssertTrue(hungRequestSent)

        // 3 s after the first change (inside the 5 s debounce), VPN server 2 comes up; fresh connections now work.
        sandbox.clock.advance(by: 1.5)
        server.setHang("vpn", false)
        await sandbox.network.push(FakeNetworkPath.vpn)
        XCTAssertEqual(sandbox.clock.pending, 1, "second network change inside debounce must be postponed, not forgotten")

        // Before the 5 s debounce finishes, reload #2 has not fired yet.
        sandbox.clock.advance(by: 1.9)
        XCTAssertEqual(player.playSessionCount, 2)

        // Once the 5 s window is over, reload #2 fires and recovers from the hung connection.
        sandbox.clock.advance(by: 0.2)
        XCTAssertEqual(player.playSessionCount, 3, "postponed reload must run when the 5 s debounce expires")
        guard player.playSessionCount == 3 else { return }
        let recovered = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(recovered, "phase \(player.phase), errors \(player.errors)")
    }

    // playback-16: the real player view in an off-screen window, as the app builds it.
    private func showPlayer(_ model: AppModel) -> PlayerRootView {
        let root = PlayerRootView(model: model)
        let screens = NSScreen.screens.map(\.frame)
        let window = PlayerWindow(frame: NSRect(x: (screens.map(\.maxX).max() ?? 0) + 5000, y: 0, width: 668, height: 376))
        window.contentView = root
        self.window = window
        root.layoutSubtreeIfNeeded()
        return root
    }

    /// Darkness of the overlay's own background just above its caption (the picture itself is not part of it).
    private func panelAlpha(_ root: PlayerRootView) throws -> CGFloat {
        let host = try XCTUnwrap(root.subviews.first { $0 is PassThroughHostingView<RegionStatusView> })
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        return try XCTUnwrap(bitmap.colorAt(x: Int(host.bounds.midX * scale), y: Int((host.bounds.midY - 29) * scale))).alphaComponent
    }

    func testChannelThatNeverAnswersShowsLoadingAfterThreeSeconds() async throws {
        let model = sandbox.makeModel()
        let player = model.playerController
        let root = showPlayer(model)
        model.play(testChannel("news", server.url("news")))
        let started = await waitUntil(10) { player.phase == .playing(stream: 0) && player.lastPixelBuffer != nil }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")

        server.setHang("silent", true)
        model.play(testChannel("silent", server.url("silent")))
        sandbox.clock.advance(by: 2.9)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertFalse(root.unavailableVisible, "nothing shows before three seconds")

        sandbox.clock.advance(by: 0.1)
        let shown = await waitUntil(5) { root.unavailableVisible }
        XCTAssertTrue(shown, "a channel that loads for three seconds must say so (phase \(player.phase))")

        // Another click starts the three seconds again; the overlay goes away at once and when the picture comes.
        model.play(testChannel("news", server.url("news")))
        let hidden = await waitUntil(0.5) { !root.unavailableVisible }
        XCTAssertTrue(hidden, "a new channel gets its own three seconds")
        let playing = await waitUntil { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        sandbox.clock.advance(by: 0.5)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertFalse(root.unavailableVisible, "no overlay during normal playback")
    }

    func testStoppedPictureGetsADarkPanelBehindTheWords() async throws {
        let model = sandbox.makeModel()
        let player = model.playerController
        let root = showPlayer(model)
        model.play(testChannel("news", server.url("news")))
        let started = await waitUntil(10) { player.phase == .playing(stream: 0) && player.lastPixelBuffer != nil }
        XCTAssertTrue(started, "phase \(player.phase), errors \(player.errors)")

        // Freeze the picture: the position no longer moves, the last frame stays on screen.
        player.player.pause()
        let stopped = await waitUntil(15) {
            if root.unavailableVisible { return true }
            sandbox.clock.advance(by: 0.05)
            return false
        }
        XCTAssertTrue(stopped, "phase \(player.phase)")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(try panelAlpha(root), MuteButtonGeometry.backgroundOpacity, accuracy: 0.03, "words over a picture need the panel")

        // Once the picture is gone, so is the panel.
        model.stopPlayback()
        model.play(testChannel("dead", deadURL))
        let gaveUp = await waitUntil {
            if player.phase == .unavailable { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(gaveUp)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(root.unavailableVisible)
        XCTAssertEqual(try panelAlpha(root), 0, accuracy: 0.01, "no panel on black")
    }

    // playback-20
    func testLeftoverStartTimerDoesNotStopARecoveredRoutedChannel() async throws {
        struct Provider: RegionProxyProvider {
            let id = "test"; let displayName = "Test"
            func supportedCountries() async throws -> [String] { ["GB"] }
            func proxy(for countryCode: String) async throws -> ProxyConfig? { ProxyConfig(host: "127.0.0.1", port: 1) }
        }
        let model = sandbox.makeModel()
        let player = model.playerController
        player.makeTimer = { [clock = sandbox.clock] in clock.makeTimer($0, $1) }
        let router = RegionRouter(provider: Provider(), country: CurrentCountryProvider(fetcher: { "US" }),
            settings: RegionRoutingSettings(activeProviderID: "test", defaultMode: .always),
            makeRelay: { _, headers in try ProxyRelay(config: nil, headers: headers) })
        player.regionRouter = router
        var channel = testChannel("solo", server.url("solo"))
        channel.country = "GB"

        // The first try fails, the relay's repair makes the second one play.
        server.setTruncate("solo") { router.relayStats?.playbackRecoveries == 0 }
        model.play(channel)
        let playing = await waitUntil(15) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.route, "proxy")
        XCTAssertEqual(router.relayStats?.playbackRecoveries, 1, "errors \(player.errors)")

        // The first start's timer would be due now.
        sandbox.clock.advance(by: PlaybackStateMachine.startTimeout + 1)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(player.phase, .playing(stream: 0), "a leftover timer must not stop a playing channel: \(player.errors)")
        XCTAssertFalse(player.everUnavailable)
        router.stop()
    }

    // MARK: Two players: AVPlayer first, mpv for what it declines (the rules themselves are in K1EngineV3Tests)

    private func twoQualities(_ id: String) -> Channel {
        Channel(id: id, name: "Test \(id)", streams: [StreamSource(url: server.fourKURL("\(id)-4k"), quality: "2160p"),
                                                      StreamSource(url: server.url("\(id)-1080"), quality: "1080p")])
    }

    func testPlayableStreamStaysOnAVPlayer() async {
        let player = sandbox.makeModel().playerController
        var engines: [String] = []
        let watch = player.$engineName.sink { engines.append($0) }
        player.play(testChannel("hls", server.url("hls")))
        let playing = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(Set(engines), ["av"])
        watch.cancel()
    }

    func test4KStreamAVPlayerDeclinesPlaysInMPV() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        player.play(twoQualities("tv"))
        let playing = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.engineName, "mpv")
        XCTAssertEqual(player.errors, [])
        XCTAssertEqual(server.playlistRequests("tv-1080"), 0)
    }

    /// Whether this process asks macOS to keep the screen on, as `pmset -g assertions` lists it.
    private func keepsScreenOn() -> Bool {
        var list: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&list) == kIOReturnSuccess,
              let all = list?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return (all[NSNumber(value: getpid())] ?? []).contains {
            ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains($0[kIOPMAssertionTypeKey] as? String)
                && ($0[kIOPMAssertionLevelKey] as? Int) != 0
        }
    }

    // playback-8
    func test4KChannelKeepsTheScreenOnUntilItStops() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let idle = await waitUntil(5) { !keepsScreenOn() }
        XCTAssertTrue(idle, "nothing plays yet")
        player.play(twoQualities("tv"))
        let playing = await waitUntil(10) { player.phase == .playing(stream: 0) && player.engineName == "mpv" }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        let on = await waitUntil(5) { keepsScreenOn() }
        XCTAssertTrue(on, "the screen may go dark during a 4K channel")
        player.stop()
        let released = await waitUntil(5) { !keepsScreenOn() }
        XCTAssertTrue(released, "a stopped channel must let the screen sleep")
    }

    // playback-22
    func testSecondPlayerIsAsLoudAsAVPlayer() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        // Muted, and the test video has no sound; only the number mpv works with counts.
        let engine = try MPVEngine(muted: true, volume: 0.5, selfTest: false)
        defer { engine.shutdown() }
        /// mpv's own gain is (volume / 100)³, AVPlayer's is the volume itself.
        func gain() -> Double? { engine.snapshot.numericStats["volume"].map { pow($0 / 100, 3) } }
        engine.load(StreamSource(url: server.fourKURL("tv"), quality: "2160p"))
        let playing = await waitUntil(10) { gain() != nil }
        XCTAssertTrue(playing, "\(engine.snapshot)")
        XCTAssertEqual(try XCTUnwrap(gain()), 0.5, accuracy: 0.001)
        for volume: Float in [0.1, 0, 1] {
            engine.setAudio(muted: true, volume: volume)
            let set = await waitUntil(3) { abs((gain() ?? -1) - Double(volume)) < 0.001 }
            XCTAssertTrue(set, "volume \(volume) sounds like \(gain() ?? -1)")
        }
        XCTAssertEqual(engine.snapshot.volume, 1)
    }

    // playback-23
    private func watch(_ channel: Channel, stream: Int = 0, on player: PlayerController) async {
        player.play(channel)
        let playing = await waitUntil(15) {
            if player.phase == .playing(stream: stream) { return true }
            if case .loading(_, let attempt) = player.phase, attempt > 0 { sandbox.clock.advance(by: PlaybackStateMachine.retryDelay) }
            return false
        }
        XCTAssertTrue(playing, "\(channel.id): phase \(player.phase), errors \(player.errors)")
    }

    func testReturnTo4KChannelSkipsTheCheck() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let fourK = twoQualities("tv"), other = testChannel("news", server.url("news"))
        await watch(fourK, on: player)
        XCTAssertEqual(server.playlistRequests("tv-4k"), 1)
        await watch(other, on: player)
        await watch(fourK, on: player)
        XCTAssertEqual(player.engineName, "mpv")
        XCTAssertEqual(player.errors, [])
        XCTAssertEqual(server.playlistRequests("tv-4k"), 1, "the second visit must not check the link again")
    }

    func testReturnTo4KChannelAVPlayerPlaysSkipsTheCheck() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let fourK = Channel(id: "plain", name: "Test plain", streams: [StreamSource(url: server.url("plain"), quality: "2160p")])
        await watch(fourK, on: player)
        let first = server.playlistRequests("plain")
        await watch(testChannel("news", server.url("news")), on: player)
        await watch(fourK, on: player)
        XCTAssertEqual(player.engineName, "av")
        XCTAssertEqual(server.playlistRequests("plain") - first, first - 1, "only the first visit has the check")
    }

    func testReturnToChannelNoPlayerShowsLeavesAVPlayerOut() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        server.setUndecodable("odd")
        var opened = 0
        let items = player.player.publisher(for: \.currentItem).sink { if $0 != nil { opened += 1 } }
        defer { items.cancel() }
        for visit in 1...2 {
            player.play(testChannel("odd", server.url("odd")))
            let gaveUp = await waitUntil(10) { player.phase == .unavailable }
            XCTAssertTrue(gaveUp, "visit \(visit): phase \(player.phase), errors \(player.errors)")
            XCTAssertEqual(opened, 1, "AVPlayer must not try again what it could not show (visit \(visit))")
        }
    }

    func testReturnTo4KChannelWhoseRenditionMovedStillPlays() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let fourK = twoQualities("tv"), other = testChannel("news", server.url("news"))
        await watch(fourK, on: player)
        await watch(other, on: player)
        server.moveRendition("tv-4k")
        await watch(fourK, on: player)
        XCTAssertEqual(player.engineName, "mpv")
        XCTAssertEqual(player.errors.count, 1, "one failed try, then the new address: \(player.errors)")
        // The old address is forgotten, so the next visit has no failed try.
        await watch(other, on: player)
        await watch(fourK, on: player)
        XCTAssertEqual(player.errors, [])
    }

    func testNormalLinkOnlyTheSecondPlayerShowsPlaysThereAndIsRemembered() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let odd = testChannel("odd", server.url("odd"))
        server.setCodec("odd", "avc2")
        var engines: [String] = []
        let changes = player.$engineName.removeDuplicates().sink { engines.append($0) }
        defer { changes.cancel() }
        var opened = 0
        let items = player.player.publisher(for: \.currentItem).sink { if $0 != nil { opened += 1 } }
        defer { items.cancel() }
        await watch(odd, on: player)
        XCTAssertEqual(player.engineName, "mpv", "\(player.errors)")
        XCTAssertEqual(opened, 1)
        player.stop()
        await watch(odd, on: player)
        XCTAssertEqual(player.engineName, "mpv", "\(player.errors)")
        XCTAssertEqual(opened, 1, "AVPlayer must not try again what it could not show")
    }

    // playback-17
    func testSlowChangeOfPlayerGetsTheNormalStartTime() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        player.makeTimer = sandbox.clock.makeTimer
        server.setSoundOnly("odd", true)
        var phases: [PlaybackStateMachine.Phase] = []
        let seen = player.$phase.sink { phases.append($0) }
        defer { seen.cancel() }
        var phasesBefore: [PlaybackStateMachine.Phase]?
        let changes = player.$engineName.sink { [server] in
            if $0 == "mpv", phasesBefore == nil { phasesBefore = phases; server?.setHang("odd", true) }
        }
        defer { changes.cancel() }
        player.play(testChannel("odd", server.url("odd")))
        let changed = await waitUntil(15) { player.engineName == "mpv" }
        // kAudioQueueErr_CannotStart: the first player needs a sound output for a stream without video.
        try XCTSkipIf(!changed && player.errors.contains { $0.contains("-66681") }, "the Mac's sound output cannot start now")
        XCTAssertTrue(changed, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(phasesBefore?.contains(.playing(stream: 0)), true, "the first player must have played the sound: \(phasesBefore ?? [])")

        // The recovery check looks once a second; the first look only sees the position jump to the second player's.
        try await Task.sleep(nanoseconds: 2_300_000_000)
        sandbox.clock.advance(by: 3)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertFalse(player.showsReloadButton, "the stream has not stopped, the second player is loading it")
        XCTAssertTrue(player.showsLoading)
        sandbox.clock.advance(by: 5)
        try await Task.sleep(nanoseconds: 1_300_000_000)
        sandbox.clock.advance(by: 0) // a repair would run now
        XCTAssertEqual(player.phase, .loading(stream: 0, attempt: 0), "eight seconds must not cut off the second player")
        XCTAssertEqual(player.errors, [])

        // After the normal 20 seconds it counts as one failed try, and the next one plays.
        sandbox.clock.advance(by: PlaybackStateMachine.startTimeout - 8)
        let timedOut = await waitUntil(5) { player.phase == .loading(stream: 0, attempt: 1) }
        XCTAssertTrue(timedOut, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.errors, ["stream 0 attempt 0: did not start within 20 s"])
        server.setHang("odd", false)
        server.setSoundOnly("odd", false)
        sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
        let playing = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.engineName, "mpv")
        XCTAssertEqual(player.errors.count, 1, "\(player.errors)")
    }

    func testLinkTheSecondPlayerNeverOpenedIsNotRemembered() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let odd = testChannel("odd", server.url("odd"), server.url("spare"))
        server.setUndecodable("odd")
        var engines: [String] = []
        let changes = player.$engineName.sink { [server] in
            engines.append($0)
            if $0 == "mpv" { server?.setDrop("odd", true) }
        }
        defer { changes.cancel() }
        await watch(odd, stream: 1, on: player)
        XCTAssertTrue(engines.contains("mpv"), "\(player.errors)")
        server.setDrop("odd", false)
        server.setCodec("odd", "avc1")
        player.stop()
        engines = []
        await watch(odd, on: player)
        XCTAssertEqual(Set(engines), ["av"], "a lost connection says nothing about the right player")
    }

    // playback-24
    func testSecondPlayerRestsWhileANormalChannelPlays() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let fourK = twoQualities("tv")
        await watch(fourK, on: player)
        await watch(testChannel("news", server.url("news")), on: player)
        let engine = try XCTUnwrap(player.mpvEngine)
        try await Task.sleep(nanoseconds: 500_000_000)
        var ticks = 0
        engine.onUpdate = { _ in ticks += 1 }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(ticks, 0, "the 4K player must not wake the app while it is stopped")
        XCTAssertEqual(engine.snapshot.state, .stopped)

        // The next 4K channel ticks again, also right after a stop.
        await watch(fourK, on: player)
        player.stop()
        await watch(fourK, on: player)
        XCTAssertTrue(player.mpvEngine === engine)
        let before = player.secondsAdvanced
        let advanced = await waitUntil(5) { player.secondsAdvanced > before + 0.5 }
        XCTAssertTrue(advanced, "\(engine.snapshot)")
    }

    func testSecondPlayerReadsTestStatisticsOnlyInSelfTests() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        for selfTest in [true, false] {
            let engine = try MPVEngine(muted: true, volume: 0, selfTest: selfTest)
            defer { engine.shutdown() }
            engine.load(StreamSource(url: server.fourKURL("tv"), quality: "2160p"))
            let playing = await waitUntil(10) { engine.snapshot.secondsAdvanced > 0.5 }
            XCTAssertTrue(playing, "\(engine.snapshot)")
            XCTAssertEqual(engine.snapshot.numericStats["droppedFrames"] != nil, selfTest)
        }
    }

    // tests-5
    func test4KStreamNoPlayerDecodesMovesOnAtOnce() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let channel = twoQualities("tv")
        server.setUndecodable("tv-4k")
        player.play(channel)
        let moved = await waitUntil(10) {
            if player.phase == .playing(stream: 1) { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(moved, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.engineName, "av")
        XCTAssertEqual(player.errors.count, 1, "a stream that cannot be decoded is tried once: \(player.errors)")
        XCTAssertFalse(player.everUnavailable)
    }

    func test4KStreamWithConnectionErrorsKeepsItsRetries() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        let channel = twoQualities("tv")
        server.setUnreachableSegments("tv-4k")
        player.play(channel)
        let moved = await waitUntil(15) {
            if player.phase == .playing(stream: 1) { return true }
            sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
            return false
        }
        XCTAssertTrue(moved, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.errors.count, PlaybackStateMachine.maxRetries + 1, "\(player.errors)")
    }

    func testNetworkErrorStaysOnAVPlayer() async {
        let player = sandbox.makeModel().playerController
        var engines: [String] = []
        let watch = player.$engineName.sink { engines.append($0) }
        player.play(testChannel("dead", deadURL))
        let failed = await waitUntil(10) { player.phase == .loading(stream: 0, attempt: 1) }
        XCTAssertTrue(failed, "phase \(player.phase), errors \(player.errors)")
        sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
        let again = await waitUntil(10) { player.phase == .loading(stream: 0, attempt: 2) }
        XCTAssertTrue(again, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(Set(engines), ["av"])
        watch.cancel()
    }

    func testNonHLSStreamStartsInMPV() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        var engines: [String] = []
        let watch = player.$engineName.removeDuplicates().sink { engines.append($0) }
        player.play(testChannel("dash", URL(string: "http://localhost:1/live/stream.mpd")!))
        let opened = await waitUntil(10) { engines.contains("mpv") }
        XCTAssertTrue(opened, "engines \(engines), errors \(player.errors)")
        watch.cancel()
    }

    func testAPlainFilePlaysInMPV() async throws {
        try XCTSkipUnless(MPVEngine.isAvailable, "this build has no second player")
        let player = sandbox.makeModel().playerController
        player.play(testChannel("file", server.fileURL("file")))
        let playing = await waitUntil(10) { player.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(player.phase), errors \(player.errors)")
        XCTAssertEqual(player.engineName, "mpv")
    }
}
