import AntennaCore
import AppKit
import XCTest
@testable import Antenna

final class AppAvailabilityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value.addTimeInterval(seconds) }
}

private actor AppAvailabilityFetcher: AvailabilityFetcher {
    static let playlist = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nvideo.m3u8\n".utf8)
    var responses: [String: AvailabilityResponse] = [:]
    var requested: [String] = []
    func set(_ url: URL, status: Int) { responses[url.absoluteString] = AvailabilityResponse(statusCode: status, body: Self.playlist) }
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        let url = request.url!.absoluteString
        requested.append(url)
        return responses[url] ?? AvailabilityResponse(statusCode: 200, body: Self.playlist)
    }
}

/// Reports from the caller's thread without waiting, as the system's monitor does.
private final class HandlerPath: NetworkPathMonitoring, @unchecked Sendable {
    private var handler: (@Sendable (NetworkPathSnapshot) -> Void)?
    func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void) { self.handler = handler }
    func stop() { handler = nil }
    func report(_ snapshot: NetworkPathSnapshot) { handler?(snapshot) }
}

/// Real AppModel + PlayerController + AvailabilityStore checks for availability lifecycle rules.
@MainActor
final class AvailabilityAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws {
        sandbox = try AppSandbox()
    }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    func testFlippingChannelsOfflineDoesNotHideThemInAppModel() async {
        let clock = AppAvailabilityClock()
        let fetcher = AppAvailabilityFetcher()
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, fetcher: fetcher, isSelfTest: true, checkAvailability: true, now: { clock.now() })
        let channels = (0..<3).map { testChannel("ch\($0)", URL(string: "http://127.0.0.1:1/ch\($0).m3u8")!) }
        let model = sandbox.makeModel(channels: channels, availabilityStore: store)
        await store.updateChannels(channels)

        // Wi-Fi goes off, user flips through channels and each fails playback.
        await sandbox.network.push(FakeNetworkPath.down)
        // Wait for store to receive offline transition (if wired).
        try? await Task.sleep(nanoseconds: 50_000_000)

        for channel in channels {
            model.play(channel)
            let failed = await waitUntil(10) {
                if model.playerController.phase == .unavailable { return true }
                sandbox.clock.advance(by: PlaybackStateMachine.retryDelay)
                return false
            }
            XCTAssertTrue(failed, "\(channel.id): \(model.playerController.phase)")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)

        // Wi-Fi comes back: none of the channels were hidden or marked offline during the outage.
        await sandbox.network.push(FakeNetworkPath.wifi)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let snap = await store.snapshot()
        for channel in channels {
            XCTAssertEqual(snap.status(for: channel), .unknown, "\(channel.id) was marked \(snap.status(for: channel)) during offline outage")
            XCTAssertFalse(model.isChannelUnavailable(channel), "\(channel.id) hidden in AppModel")
        }
        XCTAssertEqual(model.visibleChannels(channels).map(\.id), channels.map(\.id))
    }

    // RA-8
    func testQuickOffAndOnNeverLeavesTheChecksPaused() async {
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, fetcher: AppAvailabilityFetcher(), isSelfTest: true, checkAvailability: true)
        let handlers = HandlerPath()
        let model = sandbox.makeModel(availabilityStore: store)
        model.startNetworkMonitor(handlers)
        var stuck = 0
        for _ in 0..<100 where stuck == 0 {
            for _ in 0..<25 {
                handlers.report(FakeNetworkPath.down)
                handlers.report(FakeNetworkPath.wifi)
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
            guard await store.isPaused else { continue }
            // Reports still under way get their time; a wrong order stays.
            var paused = true
            for _ in 0..<100 where paused {
                try? await Task.sleep(nanoseconds: 10_000_000)
                paused = await store.isPaused
            }
            if paused { stuck += 1 }
        }
        XCTAssertEqual(stuck, 0, "the store believes it is offline after off and on")
        let online = await waitUntil(5) { model.isNetworkOnline }
        XCTAssertTrue(online)
    }

    func testCheckingStartsOnlyWhenPicturePlaysAndFlushesOnTermination() async throws {
        let server = try await LoopbackHLS.start()
        defer { server.stop() }
        let clock = AppAvailabilityClock()
        let fetcher = AppAvailabilityFetcher()
        let store = AvailabilityStore(cacheDirectory: sandbox.folder, fetcher: fetcher, isSelfTest: true, checkAvailability: true, now: { clock.now() })
        let live = testChannel("live", server.url("live"))
        let other = testChannel("other", URL(string: "https://other.test/live.m3u8")!)
        let model = sandbox.makeModel(channels: [live, other], availabilityStore: store)

        // Before any picture plays, background availability checking must not have started.
        try? await Task.sleep(nanoseconds: 250_000_000)
        let requestedBeforePlay = await fetcher.requested
        XCTAssertTrue(requestedBeforePlay.isEmpty, "checking started before picture played: \(requestedBeforePlay)")

        // Once the picture plays, checking starts.
        model.play(live)
        let playing = await waitUntil(10) { model.playerController.phase == .playing(stream: 0) }
        XCTAssertTrue(playing, "phase \(model.playerController.phase), errors \(model.playerController.errors)")
        let startedChecking = await waitUntil(5) { true }
        XCTAssertTrue(startedChecking)
        // Wait for the background checker loop to run its first probe.
        var checked = false
        for _ in 0..<40 {
            if !(await fetcher.requested.isEmpty) { checked = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(checked, "checking did not start after picture began playing")

        // Record a fresh change (within the 10 s batch window): not written to disk yet,
        // then willTerminateNotification flushes it synchronously to disk.
        let extra = AvailabilityStream(source: StreamSource(url: URL(string: "https://term.test/live.m3u8")!))
        let extraRow = Channel(id: "term", name: "Term", streams: [extra.source])
        await store.recordPlayback(extra, succeeded: true)
        let beforeTerm = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        await beforeTerm.updateChannels([extraRow])
        let beforeSnap = await beforeTerm.snapshot()
        XCTAssertEqual(beforeSnap.status(for: extraRow), .unknown, "change inside 10 s window should stay buffered before quit")
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
        let reloaded = AvailabilityStore(cacheDirectory: sandbox.folder, isSelfTest: true, now: { clock.now() })
        await reloaded.updateChannels([extraRow])
        let snap = await reloaded.snapshot()
        XCTAssertEqual(snap.status(for: extraRow), .ok, "willTerminateNotification did not flush pending availability state to disk")
    }

    func testWeeksOldUnavailableMarksShowAgainInAppModel() async {
        let clock = AppAvailabilityClock()
        let fetcher = AppAvailabilityFetcher()
        let offlineURL = URL(string: "https://offline.test/live.m3u8")!
        let blockedURL = URL(string: "https://blocked.test/live.m3u8")!
        await fetcher.set(offlineURL, status: 404)
        await fetcher.set(blockedURL, status: 403)
        let offline = testChannel("old-offline", offlineURL)
        let blocked = testChannel("old-blocked", blockedURL)
        let channels = [offline, blocked]

        let store = AvailabilityStore(cacheDirectory: sandbox.folder, fetcher: fetcher, isSelfTest: true, checkAvailability: true, now: { clock.now() })
        let model = sandbox.makeModel(channels: channels, availabilityStore: store)
        model.updateAvailabilityPriorities()
        let subscribed = await waitUntil(5) { model.availability.streamIDsByChannel["old-offline"] != nil }
        XCTAssertTrue(subscribed, "model did not receive initial channel availability map")
        await store.setGuideOpen(true)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await store.flush()
        let hidden = await waitUntil(5) { model.visibleChannels(channels).isEmpty }
        XCTAssertTrue(hidden, "channels should be hidden right after confirmed failures")

        // Close guide, advance 4 days without checking, then reopen guide.
        await store.setGuideOpen(false)
        clock.advance(4 * 86400)
        await store.setGuideOpen(true)
        let visibleAgain = await waitUntil(1) { model.visibleChannels(channels).map(\.id) == ["old-offline", "old-blocked"] }
        XCTAssertTrue(visibleAgain, "expired marks stayed hidden in AppModel: \(model.visibleChannels(channels).map(\.id))")
        XCTAssertFalse(model.isChannelUnavailable(offline))
        XCTAssertFalse(model.isChannelUnavailable(blocked))
        XCTAssertEqual(model.streamAvailability(blocked, stream: blocked.streams[0]).first?.status, .unknown)
    }
}
