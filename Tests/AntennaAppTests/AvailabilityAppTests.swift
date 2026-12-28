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
    private var silent = false
    private var fallback = 200
    func goSilent() { silent = true }
    func answerEverything(status: Int) { fallback = status }
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        let url = request.url!.absoluteString
        requested.append(url)
        if silent { throw URLError(.timedOut) }
        return responses[url] ?? AvailabilityResponse(statusCode: fallback, body: Self.playlist)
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

    /// The real guide without a window, over a store whose server and clock the test moves.
    private func makeGuide(_ channels: [Channel], _ fetcher: AppAvailabilityFetcher,
                           _ clock: AppAvailabilityClock) async -> (AvailabilityStore, AppModel, GuideModel) {
        let store = AvailabilityStore(cacheDirectory: sandbox.folder.appendingPathComponent(UUID().uuidString), fetcher: fetcher, isSelfTest: true, checkAvailability: true, now: { clock.now() })
        let model = sandbox.makeModel(channels: channels, availabilityStore: store)
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        guide.uptime = { clock.now().timeIntervalSinceReferenceDate }
        guide.runLater = { DispatchQueue.main.async(execute: $1) }
        guide.showAllCountries()
        let mapped = await waitUntil(10) { model.availability.streamIDsByChannel.count == channels.count }
        XCTAssertTrue(mapped)
        await store.setGuideOpen(true)
        return (store, model, guide)
    }

    private func settle() async { try? await Task.sleep(nanoseconds: 300_000_000) }

    // avail-1
    func testChannelThatWorksAgainComesBackAfterFiveMinutes() async {
        for hide in [false, true] {
            let clock = AppAvailabilityClock(), fetcher = AppAvailabilityFetcher()
            let channels = ["cuba", "other"].map { testChannel($0, URL(string: "https://\($0).test/live.m3u8")!) }
            let cuba = channels[0], url = cuba.streams[0].url
            await fetcher.set(url, status: 503)
            let (store, model, guide) = await makeGuide(channels, fetcher, clock)
            await store.setHideUnavailable(hide)
            // Hidden: the row is not in view. Shown: it is.
            model.updateAvailabilityPriorities(onScreen: hide ? ["other"] : ["cuba", "other"])
            await settle()
            _ = await store.runDueChecks()
            clock.advance(30)
            _ = await store.runDueChecks()
            await store.flush()
            let marked = await waitUntil(5) { model.isChannelUnavailable(cuba) && guide.rows.count == (hide ? 1 : 2) }
            XCTAssertTrue(marked, "\(guide.rows.map(\.id))")
            await settle()

            await fetcher.set(url, status: 200)
            clock.advance(299)
            let early = await store.runDueChecks()
            XCTAssertEqual(early, 0)
            clock.advance(1)
            let due = await store.runDueChecks()
            XCTAssertEqual(due, 1, "hide \(hide): not asked again after five minutes")
            await store.flush()
            let back = await waitUntil(5) { !model.isChannelUnavailable(cuba) && guide.rows.count == 2 }
            XCTAssertTrue(back, "hide \(hide): \(guide.rows.map(\.id))")
            await store.stop()
        }
    }

    // avail-1
    func testOnlyHiddenRowsOfThisListAreAskedAndNoneWithTheSwitchOff() async {
        let clock = AppAvailabilityClock(), fetcher = AppAvailabilityFetcher()
        let channels = (0..<130).map { i in
            Channel(id: "c\(i)", name: "Test \(i)", country: i < 60 ? "CU" : "US",
                    streams: [StreamSource(url: URL(string: "https://h\(i).test/live.m3u8")!)])
        }
        for channel in channels.dropLast(10) { await fetcher.set(channel.streams[0].url, status: 503) }
        let (store, model, guide) = await makeGuide(channels, fetcher, clock)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await store.flush()
        let marked = await waitUntil(5) { guide.hiddenCount == 120 && guide.rows.count == 10 }
        XCTAssertTrue(marked, "\(guide.hiddenCount) \(guide.rows.count)")
        guide.filter.country = "CU"
        XCTAssertEqual(guide.hiddenCount, 60)
        await settle()
        func asked(after seconds: TimeInterval) async -> [String] {
            let before = await fetcher.requested.count
            clock.advance(seconds)
            _ = await store.runDueChecks()
            return await fetcher.requested.dropFirst(before).compactMap { URL(string: $0)?.host }
        }
        let first = await asked(after: 300)
        XCTAssertEqual(Set(first), Set(guide.filteredRows.prefix(50).map { "h\($0.id.dropFirst()).test" }))
        XCTAssertEqual(first.count, 50)

        guide.setHideUnavailable(false)
        let shown = await waitUntil(5) { guide.rows.count == 60 }
        XCTAssertTrue(shown)
        model.updateAvailabilityPriorities(onScreen: [guide.filteredRows[55].id])
        await settle()
        let off = await asked(after: 900)
        XCTAssertEqual(off, ["h\(guide.filteredRows[55].id.dropFirst()).test"], "only the row in view with the switch off")
        await store.stop()
    }

    // avail-1
    func testAMarkThatLapsesChangesTheOpenListByItself() async {
        let clock = AppAvailabilityClock(), fetcher = AppAvailabilityFetcher()
        let channels = ["cuba", "other"].map { testChannel($0, URL(string: "https://\($0).test/live.m3u8")!) }
        let cuba = AvailabilityStream(source: channels[0].streams[0])
        let (store, model, guide) = await makeGuide(channels, fetcher, clock)
        for _ in 0..<2 {
            await store.recordPlayback(cuba, succeeded: false, httpStatus: 503)
            clock.advance(30)
        }
        await store.flush()
        let marked = await waitUntil(5) { model.isChannelUnavailable(channels[0]) && guide.rows.count == 1 }
        XCTAssertTrue(marked)
        // The server stays silent from here: nothing but the time passes.
        await fetcher.goSilent()
        await store.start()
        clock.advance(61 * 60)
        await settle()
        XCTAssertEqual(guide.rows.count, 1, "nobody could ask it: not back by itself after an hour")
        clock.advance(3 * 86400)
        let back = await waitUntil(6) { guide.rows.count == 2 }
        XCTAssertTrue(back, "the lapsed mark still hides the channel")
        XCTAssertFalse(model.isChannelUnavailable(channels[0]))
        await store.stop()
    }

    // avail-1
    func testTwoHoursWithManyDeadChannelsStayWithinALimitedNumberOfRequests() async {
        let clock = AppAvailabilityClock(), fetcher = AppAvailabilityFetcher()
        let channels = (0..<2_300).map { testChannel("dead\($0)", URL(string: "https://h\($0).test/live.m3u8")!) }
        await fetcher.answerEverything(status: 503)
        let (store, model, guide) = await makeGuide(channels, fetcher, clock)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await store.flush()
        let marked = await waitUntil(10) { guide.hiddenCount == 2_300 }
        XCTAssertTrue(marked)
        model.updateAvailabilityPriorities(onScreen: guide.filteredRows.suffix(12).map(\.id))
        await settle()
        var perMinute: [Int] = []
        for _ in 0..<120 {
            var requests = 0
            for _ in 0..<4 {
                clock.advance(15)
                requests += await store.runDueChecks()
            }
            perMinute.append(requests)
        }
        let total = perMinute.reduce(0, +), peak = perMinute.max() ?? 0
        print("REQUESTS 2300 dead channels, 12 in view, two hours: highest minute \(peak), total \(total)")
        XCTAssertLessThanOrEqual(peak, 62)
        XCTAssertLessThanOrEqual(total, 62 * 4)
        XCTAssertGreaterThanOrEqual(total, 12 * 3)
        XCTAssertEqual(guide.hiddenCount, 2_300, "dead channels came back into the list unasked")
        XCTAssertEqual(guide.rows.count, 0)
        await store.stop()
    }
}
