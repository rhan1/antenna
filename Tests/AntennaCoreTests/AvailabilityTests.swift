import Foundation
import XCTest
@testable import AntennaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class AvailabilityTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value.addTimeInterval(seconds) }
}

private actor AvailabilityTestFetcher: AvailabilityFetcher {
    static let playlist = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nvideo.m3u8\n".utf8)
    var responses: [String: AvailabilityResponse] = [:]
    var requested: [URLRequest] = []
    var active = 0
    var peak = 0
    var byHost: [String: Int] = [:]
    var hostPeak = 0
    var delay: UInt64
    var throwError = false
    private var held = false
    func hold() { held = true }
    func release() { held = false }
    init(delay: UInt64 = 0) { self.delay = delay }
    func set(_ stream: AvailabilityStream, status: Int, body: Data = playlist) {
        responses[stream.source.url.absoluteString] = AvailabilityResponse(statusCode: status, body: body)
    }
    func fail() { throwError = true }
    func succeed() { throwError = false }
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        requested.append(request)
        let host = request.url!.host!
        active += 1; byHost[host, default: 0] += 1
        peak = max(peak, active); hostPeak = max(hostPeak, byHost[host]!)
        defer { active -= 1; byHost[host, default: 0] -= 1 }
        while held { try await Task.sleep(nanoseconds: 1_000_000) }
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if throwError { throw URLError(.timedOut) }
        return responses[request.url!.absoluteString] ?? AvailabilityResponse(statusCode: 200, body: Self.playlist)
    }
}

private actor AvailabilityAdvancingFetcher: AvailabilityFetcher {
    let clock: AvailabilityTestClock
    var paths: [String] = []
    init(clock: AvailabilityTestClock) { self.clock = clock }
    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        let path = request.url!.lastPathComponent
        paths.append(path)
        if path == "rest.m3u8" { clock.advance(30) }
        return AvailabilityResponse(statusCode: path == "favorite.m3u8" ? 404 : 200,
                                    body: AvailabilityTestFetcher.playlist)
    }
}

final class AvailabilityTests: XCTestCase, @unchecked Sendable {
    private func stream(_ path: String = "live", host: String = "example.test", geo: Bool = false) -> AvailabilityStream {
        AvailabilityStream(source: StreamSource(url: URL(string: "https://\(host)/\(path).m3u8")!), isGeoBlocked: geo)
    }
    private func channel(_ id: String, _ streams: [AvailabilityStream]) -> Channel {
        Channel(id: id, name: id, streams: streams.map(\.source))
    }
    private func directory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("antenna-availability-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func store(_ fetcher: AvailabilityTestFetcher, _ clock: AvailabilityTestClock,
                       directory: URL? = nil, isSelfTest: Bool = false, optIn: Bool = false) -> AvailabilityStore {
        AvailabilityStore(cacheDirectory: directory ?? self.directory(), fetcher: fetcher,
                          isSelfTest: isSelfTest, checkAvailability: optIn, now: { clock.now() })
    }

    func testClassificationRedGreen() {
        let good = AvailabilityTestFetcher.playlist
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: good), isGeoBlocked: false), .ok)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: good), isGeoBlocked: true), .ok)
        for code in [401, 403, 451] {
            XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: code, body: good), isGeoBlocked: false), .blocked)
        }
        for code in [404, 410, 500, 503] {
            XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: code, body: good), isGeoBlocked: false), .offline)
            XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: code, body: good), isGeoBlocked: true), .blocked)
        }
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: false), .unknown)
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: true), .unknown)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: Data("<html>error</html>".utf8)), isGeoBlocked: false), .offline)
        XCTAssertEqual(AvailabilitySnapshot().status(for: "unseen"), .unknown)
        XCTAssertFalse(AvailabilityStatus.unknown.isUnavailable)
        XCTAssertFalse(AvailabilityStatus.ok.isUnavailable)
        XCTAssertTrue(AvailabilityStatus.offline.isUnavailable)
        XCTAssertTrue(AvailabilityStatus.blocked.isUnavailable)
    }

    func testPlaylistValidationRedGreen() {
        for valid in ["#EXTM3U\n#EXTINF:10,\nsegment.ts\n", "\u{feff}#EXTM3U\r\n#EXT-X-STREAM-INF:BANDWIDTH=1\r\nhttps://example.test/v.m3u8\r\n",
                      "#EXTM3U\n#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI=\"i.m3u8\"\n"] {
            XCTAssertTrue(AvailabilityPolicy.isValidPlaylist(Data(valid.utf8)), valid)
        }
        for invalid in ["", "#EXTM3U", "<html>#EXTM3U</html>", "#EXTM3U-nope\n#EXTINF:1,\na.ts", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1", "#EXTM3U\nplain.m3u8", " #EXTM3U\n#EXTINF:1,\na.ts"] {
            XCTAssertFalse(AvailabilityPolicy.isValidPlaylist(Data(invalid.utf8)), invalid)
        }
        XCTAssertFalse(AvailabilityPolicy.isValidPlaylist(Data([0xff, 0xfe])))
    }

    func testTwoFailuresMustBeThirtySecondsApartAndSuccessClearsConfirmation() {
        let date = Date(timeIntervalSince1970: 100)
        for failure in [AvailabilityStatus.offline, .blocked] {
            let first = AvailabilityPolicy.recordingProbe(failure, in: .init(), at: date)
            XCTAssertEqual(first.status, .unknown)
            XCTAssertEqual(first.firstFailureAt, date)
            XCTAssertEqual(first.checkedAt, date)
            let early = AvailabilityPolicy.recordingProbe(failure, in: first, at: date.addingTimeInterval(29))
            XCTAssertEqual(early.status, .unknown)
            XCTAssertEqual(early.firstFailureAt, date)
            let confirmed = AvailabilityPolicy.recordingProbe(failure, in: early, at: date.addingTimeInterval(30))
            XCTAssertEqual(confirmed.status, failure)
            XCTAssertNil(confirmed.firstFailureAt)
            let recovered = AvailabilityPolicy.recordingProbe(.ok, in: first, at: date.addingTimeInterval(31))
            XCTAssertEqual(recovered.status, .ok)
            XCTAssertNil(recovered.firstFailureAt)
            let afterRecovery = AvailabilityPolicy.recordingProbe(failure, in: recovered, at: date.addingTimeInterval(32))
            XCTAssertEqual(afterRecovery.status, .ok)
            XCTAssertEqual(afterRecovery.firstFailureAt, date.addingTimeInterval(32))
        }
    }

    func testRefreshDeadlinesRedGreen() {
        let date = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(AvailabilityPolicy.nextCheck(for: .init()), .distantPast)
        for status in AvailabilityStatus.allCases {
            let expected: TimeInterval = status == .ok ? 86400 : 21600
            XCTAssertEqual(AvailabilityPolicy.nextCheck(for: .init(status: status, checkedAt: date)), date.addingTimeInterval(expected))
            XCTAssertEqual(AvailabilityPolicy.nextCheck(for: .init(status: status, checkedAt: date, firstFailureAt: date)), date.addingTimeInterval(30))
        }
    }

    func testChannelRequiresAllStreamsUnavailableAndCountsAddUp() {
        let a = stream("a"), b = stream("b"), c = stream("c")
        let channels = [channel("one", [a, b]), channel("two", [b]), channel("three", [c]), channel("empty", [])]
        let snapshot = AvailabilitySnapshot(records: [a.id: .init(status: .offline), b.id: .init(status: .blocked)])
        XCTAssertEqual(snapshot.status(for: channels[0]), .blocked)
        XCTAssertEqual(snapshot.status(for: channels[1]), .blocked)
        XCTAssertEqual(snapshot.status(for: channels[2]), .unknown)
        XCTAssertEqual(snapshot.status(for: channels[3]), .unknown)
        let counts = snapshot.counts(for: channels)
        XCTAssertEqual(counts.blocked, 2)
        XCTAssertEqual(counts.unknown, 2)
        XCTAssertEqual(counts.total, 4)
        XCTAssertEqual(snapshot.countText(for: channels), "2 channels · 2 hidden")
        let unknownFallback = AvailabilitySnapshot(records: [a.id: .init(status: .offline)])
        XCTAssertEqual(unknownFallback.status(for: channels[0]), .unknown)
        let okFallback = AvailabilitySnapshot(records: [a.id: .init(status: .offline), b.id: .init(status: .ok)])
        XCTAssertEqual(okFallback.status(for: channels[0]), .ok)
        let offlineOnly = AvailabilitySnapshot(records: [a.id: .init(status: .offline), b.id: .init(status: .offline)])
        XCTAssertEqual(offlineOnly.status(for: channels[0]), .offline)
        let off = AvailabilitySnapshot(records: snapshot.records, hideUnavailable: false)
        XCTAssertEqual(off.countText(for: channels), "4 channels · 0 hidden")
        XCTAssertEqual(AvailabilityStatus.offline.label, "Offline")
        XCTAssertEqual(AvailabilityStatus.blocked.label, "Not available in your region")
        XCTAssertNil(AvailabilityStatus.unknown.label)
    }

    func testHeadersRequestIdentityAndDirectoryGeoLabel() {
        let url = URL(string: "https://example.test/one.m3u8")!
        let plain = StreamSource(url: url)
        let withHeaders = StreamSource(url: url, userAgent: "CatalogAgent", referrer: "https://example.test/")
        let a = AvailabilityStream(source: plain), b = AvailabilityStream(source: withHeaders)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(b.id, AvailabilityStream(source: withHeaders, isGeoBlocked: true).id)
        XCTAssertEqual(b.id.count, 64)
        XCTAssertEqual(b.request.httpMethod, "GET")
        XCTAssertEqual(b.request.timeoutInterval, 8)
        XCTAssertEqual(b.request.value(forHTTPHeaderField: "User-Agent"), "CatalogAgent")
        XCTAssertEqual(b.request.value(forHTTPHeaderField: "Referer"), "https://example.test/")
        var details = ChannelDetails()
        details.streams = [StreamDetails(url: url, labels: ["Not 24/7", "Geo-blocked"], userAgent: "CatalogAgent", referrer: "https://example.test/")]
        let projected = AvailabilityStream.streams(for: channel("row", [a]), details: details)
        XCTAssertEqual(projected.count, 1)
        XCTAssertTrue(projected[0].isGeoBlocked)
        XCTAssertEqual(projected[0].id, b.id)
        details.streams[0].labels = ["Not 24/7"]
        XCTAssertFalse(AvailabilityStream.streams(for: channel("row", [a]), details: details)[0].isGeoBlocked)
    }

    func testInjectedFetcherConfirmsFailureAtThirtySecondsThenRecovers() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let s = stream(), row = channel("row", [stream()])
        await fetcher.set(s, status: 404)
        let store = store(fetcher, clock)
        await store.updateChannels([row])
        await store.setGuideOpen(true)
        let firstCount = await store.runDueChecks()
        XCTAssertEqual(firstCount, 1)
        var snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .unknown)
        clock.advance(29)
        let earlyCount = await store.runDueChecks()
        XCTAssertEqual(earlyCount, 0)
        clock.advance(1)
        let secondCount = await store.runDueChecks()
        XCTAssertEqual(secondCount, 1)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .offline)
        clock.advance(21599)
        let beforeRefresh = await store.runDueChecks()
        XCTAssertEqual(beforeRefresh, 0)
        clock.advance(1)
        await fetcher.set(s, status: 200)
        _ = await store.runDueChecks()
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
        clock.advance(86399)
        let beforeOKRefresh = await store.runDueChecks()
        XCTAssertEqual(beforeOKRefresh, 0)
        clock.advance(1)
        let afterOKRefresh = await store.runDueChecks()
        XCTAssertEqual(afterOKRefresh, 1)
    }

    func testGeoLabeledTransportFailureAndHTTPBlockedAreConfirmed() async {
        for geo in [false, true] {
            let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
            let s = stream(geo: geo), row = channel("row", [s])
            var details = ChannelDetails()
            details.streams = [StreamDetails(url: s.source.url, labels: geo ? ["Geo-blocked"] : [])]
            if geo { await fetcher.set(s, status: 404) } else { await fetcher.set(s, status: 451) }
            let store = store(fetcher, clock)
            await store.updateChannels([row], directory: DirectoryData(details: [row.id: details]))
            await store.setGuideOpen(true)
            _ = await store.runDueChecks()
            let first = await store.snapshot()
            XCTAssertEqual(first.status(for: row), .unknown)
            clock.advance(30)
            _ = await store.runDueChecks()
            let confirmed = await store.snapshot()
            XCTAssertEqual(confirmed.status(for: row), .blocked)
        }
        // Transport failure (no HTTP answer) never marks a geo-labeled stream blocked.
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let s = stream(geo: true), row = channel("row", [s])
        await fetcher.fail()
        let store = store(fetcher, clock)
        await store.updateChannels([row])
        await store.setGuideOpen(true)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        let transportSnap = await store.snapshot()
        XCTAssertEqual(transportSnap.status(for: row), .unknown)
    }

    func testTwoAddressesFailingDifferentlyMarkTheChannelBlockedUntilOnePlays() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let gone = stream("gone", host: "a.test"), refused = stream("refused", host: "b.test")
        let row = channel("multi", [gone, refused])
        await fetcher.set(gone, status: 404)
        await fetcher.set(refused, status: 403)
        let store = store(fetcher, clock)
        await store.setGuideOpen(true)
        await store.updateChannels([row])
        _ = await store.runDueChecks()
        var snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .unknown)
        clock.advance(31)
        _ = await store.runDueChecks()
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .blocked)
        XCTAssertEqual(snapshot.status(for: row).label, "Not available in your region")
        XCTAssertEqual(snapshot.countText(for: [row]), "0 channels · 1 hidden")
        await store.recordPlayback(gone, succeeded: true)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
    }

    func testSelfTestRequiresExplicitOptInEvenForDirectChecks() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let disabled = store(fetcher, clock, isSelfTest: true)
        await disabled.updateChannels([channel("one", [stream()])])
        await disabled.setGuideOpen(true)
        await disabled.start()
        let count = await disabled.runDueChecks()
        XCTAssertFalse(disabled.checksEnabled)
        XCTAssertEqual(count, 0)
        let requests = await fetcher.requested
        XCTAssertTrue(requests.isEmpty)
        let enabled = store(fetcher, clock, isSelfTest: true, optIn: true)
        await enabled.updateChannels([channel("one", [stream()])])
        let enabledCount = await enabled.runDueChecks()
        XCTAssertTrue(enabled.checksEnabled)
        XCTAssertEqual(enabledCount, 1)
    }

    func testGuideClosedGracePeriodAndReopen() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let store = store(fetcher, clock)
        await store.updateChannels([channel("one", [stream()])])
        clock.advance(600)
        let atBoundary = await store.isPaused
        XCTAssertFalse(atBoundary)
        clock.advance(0.01)
        let paused = await store.isPaused
        XCTAssertTrue(paused)
        let pausedCount = await store.runDueChecks()
        XCTAssertEqual(pausedCount, 0)
        await store.setGuideOpen(true)
        let resumedCount = await store.runDueChecks()
        XCTAssertEqual(resumedCount, 1)
        await store.setGuideOpen(false)
        clock.advance(599)
        let inGrace = await store.isPaused
        XCTAssertFalse(inGrace)
        // Repeated "closed" notifications must not reset the clock.
        await store.setGuideOpen(false)
        clock.advance(2)
        let pausedAgain = await store.isPaused
        XCTAssertTrue(pausedAgain)
    }

    func testPriorityAndDeduplicationWithOneHost() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let a = stream("a"), b = stream("b"), c = stream("c"), d = stream("d")
        let rows = [channel("rest", [a]), channel("filter", [b]), channel("visible", [c]), channel("favorite", [d]), channel("duplicate", [d])]
        let store = store(fetcher, clock)
        await store.updateChannels(rows, favorites: ["favorite"], onScreen: ["visible"], activeFilter: ["filter"])
        let count = await store.runDueChecks()
        let requests = await fetcher.requested
        XCTAssertEqual(count, 4)
        XCTAssertEqual(requests.compactMap { $0.url?.lastPathComponent }, ["d.m3u8", "c.m3u8", "b.m3u8", "a.m3u8"])
    }

    func testEightGlobalRequestsAndOnePerHostAcrossConcurrentPasses() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        await fetcher.hold()
        let rows = (0..<32).map { i in channel("row\(i)", [stream("s\(i)", host: "host\(i % 12).test")]) }
        let store = store(fetcher, clock)
        await store.updateChannels(rows)
        async let first = store.runDueChecks()
        async let duplicate = store.runDueChecks()
        while await fetcher.requested.count < 8 { await Task.yield() }
        await fetcher.release()
        let counts = await [first, duplicate]
        let peak = await fetcher.peak, hostPeak = await fetcher.hostPeak
        let measuredPeak = await store.peakConcurrentRequests
        let requests = await fetcher.requested
        XCTAssertEqual(counts.reduce(0, +), 32)
        XCTAssertEqual(requests.count, 32)
        XCTAssertEqual(peak, 8)
        XCTAssertEqual(measuredPeak, 8)
        XCTAssertEqual(hostPeak, 1)
    }

    func testConfirmationKeepsPriorityDuringLongPass() async {
        let clock = AvailabilityTestClock()
        let fetcher = AvailabilityAdvancingFetcher(clock: clock)
        let rows = [channel("favorite", [stream("favorite")]), channel("rest", [stream("rest")]),
                    channel("tail", [stream("tail")])]
        let store = AvailabilityStore(cacheDirectory: directory(), fetcher: fetcher, now: { clock.now() })
        await store.updateChannels(rows, favorites: ["favorite"])
        let completed = await store.runDueChecks()
        let paths = await fetcher.paths
        let snapshot = await store.snapshot()
        XCTAssertEqual(paths, ["favorite.m3u8", "rest.m3u8", "favorite.m3u8", "tail.m3u8"])
        XCTAssertEqual(completed, 4)
        XCTAssertEqual(snapshot.status(for: "favorite"), .offline)
    }

    func testChangedPrioritiesAndPauseTakeEffectDuringPass() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        await fetcher.hold()
        let rows = [channel("first", [stream("first")]), channel("second", [stream("second")]),
                    channel("third", [stream("third")])]
        let store = store(fetcher, clock)
        await store.updateChannels(rows)
        let pass = Task { await store.runDueChecks() }
        while await fetcher.requested.isEmpty { await Task.yield() }
        await store.updateChannels(rows, onScreen: ["third"])
        await fetcher.release()
        _ = await pass.value
        let requests = await fetcher.requested
        XCTAssertEqual(requests.compactMap { $0.url?.lastPathComponent }, ["first.m3u8", "third.m3u8", "second.m3u8"])

        let slow = AvailabilityTestFetcher()
        await slow.hold()
        let pausedStore = self.store(slow, clock)
        let moreRows = (0..<24).map { channel("row\($0)", [stream("live", host: "host\($0).test")]) }
        await pausedStore.updateChannels(moreRows)
        await pausedStore.setGuideOpen(true)
        let pausedPass = Task { await pausedStore.runDueChecks() }
        while await slow.requested.isEmpty { await Task.yield() }
        await pausedStore.setGuideOpen(false)
        clock.advance(601)
        await slow.release()
        _ = await pausedPass.value
        let issued = await slow.requested
        XCTAssertLessThanOrEqual(issued.count, 8)
        let paused = await pausedStore.isPaused
        XCTAssertTrue(paused)
    }

    func testPlaybackImmediateAndWinsOverInflightProbe() async throws {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        await fetcher.hold()
        let s = stream(), row = channel("row", [stream()])
        await fetcher.set(s, status: 403)
        let store = store(fetcher, clock)
        await store.updateChannels([row])
        let task = Task { await store.runDueChecks() }
        while await fetcher.requested.isEmpty { await Task.yield() }
        await store.recordPlayback(s, succeeded: true)
        await fetcher.release()
        _ = await task.value
        var snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
        XCTAssertNil(snapshot.records[s.id]?.firstFailureAt)
        await store.recordPlayback(s, succeeded: false, httpStatus: 403)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
        XCTAssertNotNil(snapshot.records[s.id]?.firstFailureAt)
        clock.advance(30)
        await store.recordPlayback(s, succeeded: false, httpStatus: 403)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .blocked)
        await store.recordPlayback(s, succeeded: true)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
        // Without an HTTP answer, playback failures do not mark a channel offline or blocked.
        await store.recordPlayback(s, succeeded: false)
        clock.advance(30)
        await store.recordPlayback(s, succeeded: false)
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .ok)
    }

    func testPersistenceIncludesPendingFailureAndSettingWithoutURLsOrHeaders() async throws {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(), dir = directory()
        let s = AvailabilityStream(source: StreamSource(url: URL(string: "https://private.test/live.m3u8?token=sensitive")!, userAgent: "PrivateAgent", referrer: "https://private.test/"))
        let row = channel("row", [s])
        let first = store(fetcher, clock, directory: dir)
        await fetcher.set(s, status: 404)
        await first.updateChannels([row])
        _ = await first.runDueChecks()
        await first.setHideUnavailable(false)
        await first.flush()
        let bytes = try Data(contentsOf: dir.appendingPathComponent("availability.json"))
        let text = String(decoding: bytes, as: UTF8.self)
        for secret in ["private.test", "sensitive", "PrivateAgent", "token"] { XCTAssertFalse(text.contains(secret)) }
        let restored = store(fetcher, clock, directory: dir)
        await restored.updateChannels([row])
        var snapshot = await restored.snapshot()
        XCTAssertFalse(snapshot.hideUnavailable)
        XCTAssertEqual(snapshot.status(for: row), .unknown)
        XCTAssertEqual(snapshot.records[s.id]?.firstFailureAt, clock.now())
        clock.advance(30)
        _ = await restored.runDueChecks()
        await restored.flush()
        snapshot = await restored.snapshot()
        XCTAssertEqual(snapshot.status(for: row), .offline)
        let third = store(fetcher, clock, directory: dir)
        await third.updateChannels([row])
        let persisted = await third.snapshot()
        XCTAssertEqual(persisted.status(for: row), .offline)
        XCTAssertEqual(persisted.records[s.id]?.checkedAt, clock.now())
    }

    func testCorruptCacheDefaultsToUnknownAndHideOn() async throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("availability.json"))
        let store = store(AvailabilityTestFetcher(), AvailabilityTestClock(), directory: dir)
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.hideUnavailable)
        XCTAssertEqual(snapshot.status(for: "missing"), .unknown)
    }

    func testUpdatesPublishInitialSettingAndPlaybackSnapshots() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(), s = stream()
        let store = store(fetcher, clock)
        await store.updateChannels([channel("row", [s])])
        let updates = await store.updates()
        var iterator = updates.makeAsyncIterator()
        let initial = await iterator.next()
        XCTAssertEqual(initial?.status(for: "row"), .unknown)
        XCTAssertEqual(initial?.hideUnavailable, true)
        await store.setHideUnavailable(false)
        let changedSetting = await iterator.next()
        XCTAssertEqual(changedSetting?.hideUnavailable, false)
        await store.recordPlayback(s, succeeded: true)
        let played = await iterator.next()
        XCTAssertEqual(played?.status(for: "row"), .ok)
    }

    func testCancellationDoesNotRecordFailure() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(delay: 1_000_000_000)
        let store = store(fetcher, clock)
        await store.updateChannels([channel("row", [stream()])])
        let task = Task { await store.runDueChecks() }
        while await fetcher.requested.isEmpty { await Task.yield() }
        task.cancel()
        _ = await task.value
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.status(for: "row"), .unknown)
        XCTAssertTrue(snapshot.records.isEmpty)
    }

    // RA-7
    func testServerThatStaysSilentIsAskedLessAndLessOften() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let silent = stream("silent"), row = channel("silent", [silent])
        let store = store(fetcher, clock)
        await store.updateChannels([row])
        await store.setGuideOpen(true)
        await fetcher.fail()
        func ask(after seconds: TimeInterval) async -> Int {
            clock.advance(seconds)
            return await store.runDueChecks()
        }
        var asked: [Int] = []
        // First silence: 10 minutes. Second: an hour. From the third on: 6 hours.
        for wait: TimeInterval in [0, 599, 1, 3599, 1, 6 * 3600 - 1, 1, 6 * 3600 - 1, 1] { asked.append(await ask(after: wait)) }
        XCTAssertEqual(asked, [1, 0, 1, 0, 1, 0, 1, 0, 1])
        var snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: row), .unknown, "silence never counts against the channel")
        XCTAssertNil(snap.records[silent.id])

        // An answer, here a refusal, starts over: its second look comes after 30 seconds, the next silence waits 10 minutes.
        await fetcher.succeed()
        await fetcher.set(silent, status: 403)
        let answered = await ask(after: 6 * 3600)
        XCTAssertEqual(answered, 1)
        await fetcher.fail()
        let secondLook = await ask(after: 30)
        XCTAssertEqual(secondLook, 1)
        let early = await ask(after: 599), due = await ask(after: 1)
        XCTAssertEqual([early, due], [0, 1])
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: row), .unknown)
    }

    func testOfflinePausesChecksIgnoresNoConnectionAndRechecksWronglyMarkedFirst() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let okBefore = stream("good"), wronglyMarked = stream("marked"), fresh = stream("fresh"), geo = stream("geo", geo: true)
        let rows = [channel("good", [okBefore]), channel("fresh", [fresh]), channel("marked", [wronglyMarked]), channel("geo", [geo])]
        let store = store(fetcher, clock)
        await store.updateChannels(rows)
        await store.setGuideOpen(true)

        // No HTTP answer from a server never counts as proof against a channel.
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: false), .unknown)
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: true), .unknown)

        // Pre-mark "good" as ok and "marked" as offline (from a bad answer right before an outage).
        await store.recordPlayback(okBefore, succeeded: true)
        await fetcher.set(wronglyMarked, status: 503)
        await store.recordPlayback(wronglyMarked, succeeded: false, httpStatus: 503)
        // One failed playback is only a first sign, not an immediate offline mark.
        var snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: rows[2]), .unknown)
        XCTAssertNotNil(snap.records[wronglyMarked.id]?.firstFailureAt)
        clock.advance(30)
        await store.recordPlayback(wronglyMarked, succeeded: false, httpStatus: 503)
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: rows[2]), .offline)

        // Connection errors (no HTTP answer) while online do not mark channels offline or blocked.
        await fetcher.fail()
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: rows[0]), .ok)
        XCTAssertEqual(snap.status(for: rows[1]), .unknown)
        XCTAssertEqual(snap.status(for: rows[3]), .unknown)

        // While the Mac has no internet, checking pauses and playback failures are ignored.
        await store.setOnline(false)
        let pausedOffline = await store.isPaused
        XCTAssertTrue(pausedOffline)
        let requestsBeforeOffline = await fetcher.requested.count
        let offlineRan = await store.runDueChecks()
        XCTAssertEqual(offlineRan, 0)
        let requestsAfterOffline = await fetcher.requested.count
        XCTAssertEqual(requestsAfterOffline, requestsBeforeOffline)
        await store.recordPlayback(fresh, succeeded: false, httpStatus: 503)
        await store.recordPlayback(fresh, succeeded: false)
        snap = await store.snapshot()
        XCTAssertNil(snap.records[fresh.id])
        XCTAssertEqual(snap.status(for: rows[1]), .unknown)

        // Internet returns: server is healthy again; the wrongly marked channel is rechecked before fresh ones
        // without waiting 6 hours.
        await fetcher.succeed()
        await fetcher.set(wronglyMarked, status: 200)
        await fetcher.set(fresh, status: 200)
        await fetcher.set(geo, status: 200)
        let beforeReconnect = await fetcher.requested.count
        await store.setOnline(true)
        let resumed = await store.runDueChecks()
        XCTAssertGreaterThan(resumed, 0)
        let reconnectPaths = await fetcher.requested.dropFirst(beforeReconnect).compactMap { $0.url?.lastPathComponent }
        XCTAssertEqual(reconnectPaths.first, "marked.m3u8", "wrongly marked channel must be rechecked first on reconnect: \(reconnectPaths)")
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: rows[2]), .ok)

        // An in-flight failure that returns after the Mac goes offline does not record a failure.
        let inflight = stream("inflight", host: "inflight.test")
        let inflightRow = channel("inflight", [inflight])
        let slowFetcher = AvailabilityTestFetcher()
        await slowFetcher.hold()
        await slowFetcher.set(inflight, status: 503)
        let inflightStore = self.store(slowFetcher, clock)
        await inflightStore.updateChannels([inflightRow])
        await inflightStore.setGuideOpen(true)
        let pass = Task { await inflightStore.runDueChecks() }
        while await slowFetcher.requested.isEmpty { await Task.yield() }
        await inflightStore.setOnline(false)
        await slowFetcher.release()
        _ = await pass.value
        let inflightSnap = await inflightStore.snapshot()
        XCTAssertNil(inflightSnap.records[inflight.id], "in-flight failure during offline must not be recorded")
    }

    func testTenMinutesSimulatedCheckingBatchesWritesAndPublishes() async throws {
        // Generate a synthetic availability.json matching the owner's file size (~2,693,216 bytes).
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)
        var fixtureRecords: [String: AvailabilityRecord] = [:]
        var fixtureResolutions: [String: VerifiedResolution] = [:]
        fixtureRecords.reserveCapacity(18_150)
        fixtureResolutions.reserveCapacity(6_100)
        for i in 0..<18_150 {
            let id = String(format: "%064x", i)
            let status: AvailabilityStatus = i % 5 == 0 ? .offline : .ok
            fixtureRecords[id] = AvailabilityRecord(status: status, checkedAt: baseDate.addingTimeInterval(-Double(i)))
            if i < 6_100 {
                fixtureResolutions[id] = VerifiedResolution(height: 1080, width: 1920, checkedAt: baseDate.addingTimeInterval(-Double(i)))
            }
        }
        struct FixtureDisk: Encodable {
            var version = 1
            var records: [String: AvailabilityRecord]
            var hideUnavailable = true
            var verifiedResolutions: [String: VerifiedResolution]
        }
        let fixtureBytes = try JSONEncoder().encode(FixtureDisk(records: fixtureRecords, verifiedResolutions: fixtureResolutions))
        XCTAssertGreaterThanOrEqual(fixtureBytes.count, 2_600_000, "fixture should match owner's ~2.69 MB file size")
        try fixtureBytes.write(to: dir.appendingPathComponent("availability.json"), options: .atomic)

        // 600 checks across 10 simulated minutes: 60 bursts of 10 checks 0.1 s apart, one burst every 10 s.
        let clock = AvailabilityTestClock()
        actor BurstClockFetcher: AvailabilityFetcher {
            let clock: AvailabilityTestClock
            var count = 0
            init(clock: AvailabilityTestClock) { self.clock = clock }
            func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
                let index = count
                count += 1
                if index > 0 {
                    clock.advance(index % 10 == 0 ? 9.25 : 0.1)
                }
                return AvailabilityResponse(statusCode: 200, body: AvailabilityTestFetcher.playlist)
            }
        }
        let fetcher = BurstClockFetcher(clock: clock)
        let store = AvailabilityStore(cacheDirectory: dir, fetcher: fetcher, now: { clock.now() })
        let rows = (0..<600).map { i in channel("c\(i)", [stream("s\(i)", host: "single.test")]) }
        await store.updateChannels(rows)
        await store.setGuideOpen(true)

        let updates = await store.updates()
        let publishConsumer = Task {
            for await _ in updates {}
        }
        defer { publishConsumer.cancel() }

        let ran = await store.runDueChecks()
        XCTAssertEqual(ran, 600)
        let writesDuringPass = await store.writeCount
        let bytesDuringPass = await store.bytesWritten
        await store.stop()
        let writesAfterStop = await store.writeCount
        let bytesAfterStop = await store.bytesWritten
        let publishedCount = await store.publishCount
        print("BYTES ten minutes, 600 checks, fixture \(fixtureBytes.count) bytes: \(bytesAfterStop) (\(writesAfterStop) writes, \(publishedCount) publishes)")

        // At most one write per 10 s during 600 s (<= 60) plus at most 1 final write on stop (<= 61).
        XCTAssertLessThanOrEqual(writesDuringPass, 60, "expected <= 60 writes during 10 min, got \(writesDuringPass)")
        XCTAssertLessThanOrEqual(writesAfterStop, 61, "expected <= 61 writes including stop, got \(writesAfterStop)")
        XCTAssertLessThan(bytesDuringPass, Int64(fixtureBytes.count) * 65, "bytes written during pass \(bytesDuringPass) exceeded 10s batch cap")
        XCTAssertLessThan(bytesAfterStop, Int64(fixtureBytes.count) * 65, "bytes written \(bytesAfterStop) exceeded 10s batch cap")
        // Updates published at most once per second during the 60 one-second bursts (plus at most 1 final).
        XCTAssertLessThanOrEqual(publishedCount, 65, "expected <= 65 throttled publishes, got \(publishedCount)")

        // Verify final state was saved on stop().
        let reloaded = AvailabilityStore(cacheDirectory: dir, fetcher: fetcher, now: { clock.now() })
        await reloaded.updateChannels(rows)
        let snap = await reloaded.snapshot()
        XCTAssertEqual(snap.status(for: rows.last!), .ok)

        // Dropping removed channels also drops their availability records.
        await reloaded.pruneResolutions(channels: Array(rows.prefix(5)))
        let prunedSnap = await reloaded.snapshot()
        XCTAssertEqual(prunedSnap.records.count, 5, "records for gone channels should be dropped, left \(prunedSnap.records.count)")
    }

    func testUnavailableMarksOlderThanThreeDaysExpireToUnknown() async throws {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(), dir = directory()
        let deadStream = stream("dead", host: "a.test")
        let blockedStream = stream("blocked", host: "b.test")
        let okStream = stream("ok", host: "c.test")
        let dead = channel("dead", [deadStream])
        let blocked = channel("blocked", [blockedStream])
        let ok = channel("ok", [okStream])
        let rows = [dead, blocked, ok]
        await fetcher.set(deadStream, status: 404)
        await fetcher.set(blockedStream, status: 403)
        await fetcher.set(okStream, status: 200)

        let store = store(fetcher, clock, directory: dir)
        await store.updateChannels(rows)
        await store.setGuideOpen(true)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await store.setGuideOpen(false)
        await store.flush()

        var snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: dead), .offline)
        XCTAssertEqual(snap.status(for: blocked), .blocked)
        XCTAssertEqual(snap.status(for: ok), .ok)
        XCTAssertEqual(snap.countText(for: rows), "1 channels · 2 hidden")

        // Guide stays closed past grace period so no checks run; just under 3 days the addresses are still known as dead, but the list hides nothing after an hour.
        clock.advance(3 * 86400 - 60)
        let paused = await store.isPaused
        XCTAssertTrue(paused)
        let ranWhilePaused = await store.runDueChecks()
        XCTAssertEqual(ranWhilePaused, 0)
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: dead), .offline)
        XCTAssertEqual(snap.status(for: blocked), .blocked)
        XCTAssertEqual(snap.countText(for: rows), "3 channels · 0 hidden")

        // At 3 days and weeks later (without reaching these channels in the check queue),
        // offline and blocked marks expire to unknown so channels show again, while ok stays ok.
        clock.advance(60)
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: dead), .unknown, "3-day-old offline mark should expire to unknown")
        XCTAssertEqual(snap.status(for: blocked), .unknown, "3-day-old blocked mark should expire to unknown")
        XCTAssertEqual(snap.status(for: ok), .ok)
        XCTAssertEqual(snap.countText(for: rows), "3 channels · 0 hidden")

        // Same after 14 days and a cold reload from disk.
        clock.advance(11 * 86400)
        let reloaded = self.store(fetcher, clock, directory: dir)
        await reloaded.updateChannels(rows)
        let reloadedSnap = await reloaded.snapshot()
        XCTAssertEqual(reloadedSnap.status(for: dead), .unknown, "weeks-old offline mark should not hide channel")
        XCTAssertEqual(reloadedSnap.status(for: blocked), .unknown, "weeks-old blocked mark should not hide channel")
        XCTAssertEqual(reloadedSnap.status(for: ok), .ok)
        XCTAssertEqual(reloadedSnap.countText(for: rows), "3 channels · 0 hidden")

        // A single new failure after expiry must not immediately resurrect the old offline mark without confirmation.
        let oneFailure = AvailabilityPolicy.recordingProbe(.offline, in: reloadedSnap.records[deadStream.id]!, at: clock.now())
        XCTAssertEqual(oneFailure.status, .unknown, "first failure after expiry must stay unknown pending confirmation")
        XCTAssertNotNil(oneFailure.firstFailureAt)
    }

    /// How long after the last failure each of the next requests came, on the fake clock.
    private func waits(_ count: Int, _ store: AvailabilityStore, _ clock: AvailabilityTestClock) async -> [TimeInterval] {
        var found: [TimeInterval] = [], waited: TimeInterval = 0
        while found.count < count, waited < 7 * 3600 {
            clock.advance(10)
            waited += 10
            if await store.runDueChecks() > 0 { found.append(waited); waited = 0 }
        }
        return found
    }

    // avail-1
    func testDeadChannelInViewIsAskedAfterFiveFifteenThenEveryFiftyFiveMinutes() async {
        for status in [503, 403] {
            let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
            let dead = stream("dead"), row = channel("dead", [dead])
            await fetcher.set(dead, status: status)
            let store = store(fetcher, clock)
            await store.updateChannels([row], onScreen: ["dead"])
            await store.setGuideOpen(true)
            _ = await store.runDueChecks()
            let found = await waits(5, store, clock)
            XCTAssertEqual(found, [30, 300, 900, 3300, 3300])
            // Every renewal came before the mark could lapse, and one good answer ends the streak.
            var snapshot = await store.snapshot()
            XCTAssertEqual(snapshot.countText(for: [row]), "0 channels · 1 hidden")
            await fetcher.set(dead, status: 200)
            clock.advance(3300)
            _ = await store.runDueChecks()
            snapshot = await store.snapshot()
            XCTAssertEqual(snapshot.status(for: row), .ok)
            await fetcher.set(dead, status: status)
            clock.advance(86400)
            _ = await store.runDueChecks()
            let again = await waits(2, store, clock)
            XCTAssertEqual(again, [30, 300], "a new streak starts at five minutes")
        }
    }

    // avail-1
    func testTheStepIsSavedAndAClosedGuideAsksNoSooner() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(), dir = directory()
        let dead = stream("dead"), row = channel("dead", [dead])
        await fetcher.set(dead, status: 503)
        let first = store(fetcher, clock, directory: dir)
        await first.updateChannels([row], onScreen: ["dead"])
        await first.setGuideOpen(true)
        _ = await first.runDueChecks()
        let before = await waits(2, first, clock)
        XCTAssertEqual(before, [30, 300])
        await first.stop()
        let second = store(fetcher, clock, directory: dir)
        await second.updateChannels([row], onScreen: ["dead"])
        await second.setGuideOpen(false)
        clock.advance(599)
        let closed = await second.runDueChecks()
        XCTAssertEqual(closed, 0)
        clock.advance(300)
        await second.setGuideOpen(true)
        let early = await second.runDueChecks()
        clock.advance(1)
        let due = await second.runDueChecks()
        XCTAssertEqual([early, due], [0, 1])
    }

    // avail-1
    func testMarkOlderThanAnHourHidesNothingUntilTwoNewFailures() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let dead = stream("dead"), row = channel("dead", [dead])
        await fetcher.set(dead, status: 403)
        let store = store(fetcher, clock)
        await store.updateChannels([row], onScreen: ["dead"])
        await store.setGuideOpen(true)
        func hidden() async -> Int { await store.snapshot().counts(for: [row]).unavailable }
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        clock.advance(59 * 60)
        let fresh = await hidden()
        XCTAssertEqual(fresh, 1)
        clock.advance(2 * 60)
        let lapsed = await hidden()
        XCTAssertEqual(lapsed, 0, "a mark of 61 minutes still hides the channel")
        let address = await store.snapshot().status(forStreamID: dead.id)
        XCTAssertEqual(address, .blocked, "routing and the player keep today's times")

        // A play without an answer and then one refusal are not two failures.
        await store.recordPlayback(dead, succeeded: false)
        clock.advance(30)
        _ = await store.runDueChecks()
        let once = await hidden()
        XCTAssertEqual(once, 0, "a single failure brought the mark back")
        let pending = await store.snapshot().status(forStreamID: dead.id)
        XCTAssertEqual(pending, .blocked)
        clock.advance(30)
        _ = await store.runDueChecks()
        let twice = await hidden()
        XCTAssertEqual(twice, 1, "two failures 30 seconds apart did not mark it again")
        let next = await waits(1, store, clock)
        XCTAssertEqual(next, [300], "a new streak starts at five minutes")
    }

    // avail-1
    func testNoAnswerNeitherMarksNorRenews() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let dead = stream("dead", host: "a.test"), silent = stream("silent", host: "b.test")
        let deadRow = channel("dead", [dead]), silentRow = channel("silent", [silent])
        await fetcher.set(dead, status: 503)
        let store = store(fetcher, clock)
        await store.updateChannels([deadRow], onScreen: ["dead"])
        await store.setGuideOpen(true)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await fetcher.fail()
        await store.updateChannels([deadRow, silentRow], onScreen: ["dead", "silent"])
        let asked = await fetcher.requested.count
        await store.recordPlayback(dead, succeeded: false)
        for minute in 1...61 {
            clock.advance(60)
            _ = await store.runDueChecks()
            let counts = await store.snapshot().counts(for: [deadRow, silentRow])
            XCTAssertEqual(counts.unavailable, minute < 60 ? 1 : 0, "minute \(minute)")
        }
        let requests = await fetcher.requested.dropFirst(asked).filter { $0.url?.host == "a.test" }.count
        XCTAssertEqual(requests, 2, "silence keeps its waits of 10 minutes and an hour")
    }

    // avail-1
    func testSavedFileOfTodayOpensWithItsMarks() async throws {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher(), dir = directory()
        let dead = stream("dead", host: "a.test"), old = stream("old", host: "b.test"), good = stream("good", host: "c.test")
        let rows = [channel("dead", [dead]), channel("old", [old]), channel("good", [good])]
        for each in [dead, old] { await fetcher.set(each, status: 503) }
        let saved = clock.now().timeIntervalSinceReferenceDate
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let text = """
        {"version":1,"hideUnavailable":true,"records":{"\(dead.id)":{"status":"offline","checkedAt":\(saved - 240)},\
        "\(old.id)":{"status":"offline","checkedAt":\(saved - 7200)},"\(good.id)":{"status":"ok","checkedAt":\(saved - 240)}}}
        """
        try Data(text.utf8).write(to: dir.appendingPathComponent("availability.json"))
        let store = store(fetcher, clock, directory: dir)
        await store.updateChannels(rows, onScreen: ["dead"])
        await store.setGuideOpen(true)
        let snapshot = await store.snapshot()
        XCTAssertEqual(rows.map { snapshot.status(for: $0) }, [.offline, .offline, .ok])
        XCTAssertEqual(snapshot.countText(for: rows), "2 channels · 1 hidden", "only the mark of the last hour hides")
        let early = await store.runDueChecks()
        clock.advance(60)
        let due = await store.runDueChecks()
        XCTAssertEqual([early, due], [0, 1], "asked five minutes after the saved failure")
    }

    // avail-1
    func testAnAppNobodySeesAsksNoSooner() async {
        let clock = AvailabilityTestClock(), fetcher = AvailabilityTestFetcher()
        let dead = stream("dead"), row = channel("dead", [dead])
        await fetcher.set(dead, status: 503)
        let store = store(fetcher, clock)
        await store.updateChannels([row], onScreen: ["dead"])
        await store.setGuideOpen(true)
        _ = await store.runDueChecks()
        clock.advance(30)
        _ = await store.runDueChecks()
        await store.setAppVisible(false)
        clock.advance(3600)
        let covered = await store.runDueChecks()
        await store.setAppVisible(true)
        let seen = await store.runDueChecks()
        XCTAssertEqual([covered, seen], [0, 1])
    }
}

final class CheckOrderPublishTests: XCTestCase {
    func testChangingOnlyTheCheckOrderAnnouncesNothing() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-order-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let rows = ["a", "b"].map { Channel(id: $0, name: $0, streams: [StreamSource(url: URL(string: "https://\($0).test/live.m3u8")!)]) }
        let store = AvailabilityStore(cacheDirectory: folder, isSelfTest: true)
        let updates = await store.updates()
        await store.updateChannels(rows)
        let listed = await store.publishCount
        XCTAssertEqual(listed, 1)
        await store.updateChannels(rows, onScreen: ["b"])
        await store.updateChannels(rows, favorites: ["a"], activeFilter: ["b"])
        let reordered = await store.publishCount
        XCTAssertEqual(reordered, listed, "a new checking order was announced as a change")
        await store.updateChannels(Array(rows.prefix(1)))
        let shrunk = await store.publishCount
        XCTAssertEqual(shrunk, listed + 1)
        _ = updates
    }
}
