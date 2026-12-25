import Foundation
import XCTest
@testable import AntennaCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class MutableAvailabilityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    func advance(by seconds: TimeInterval) { lock.lock(); current.addTimeInterval(seconds); lock.unlock() }
}

private actor InjectedAvailabilityFetcher: AvailabilityFetcher {
    static let validHLS = Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nchunklist.m3u8\n".utf8)
    var responses: [String: Result<AvailabilityResponse, Error>] = [:]
    var requestOrder: [String] = []
    var inFlight = 0
    var peakInFlight = 0
    var inFlightByHost: [String: Int] = [:]
    var peakByHost = 0
    var delayNanos: UInt64 = 0

    func setDelay(_ nanos: UInt64) { delayNanos = nanos }

    func stub(_ stream: AvailabilityStream, result: Result<AvailabilityResponse, Error>) {
        responses[stream.source.url.absoluteString] = result
    }

    func fetch(_ request: URLRequest) async throws -> AvailabilityResponse {
        let urlString = request.url?.absoluteString ?? ""
        let host = request.url?.host?.lowercased() ?? ""
        requestOrder.append(urlString)
        inFlight += 1
        inFlightByHost[host, default: 0] += 1
        peakInFlight = max(peakInFlight, inFlight)
        peakByHost = max(peakByHost, inFlightByHost[host] ?? 0)
        defer {
            inFlight -= 1
            inFlightByHost[host, default: 0] -= 1
        }
        if delayNanos > 0 { try await Task.sleep(nanoseconds: delayNanos) }
        if let result = responses[urlString] { return try result.get() }
        return AvailabilityResponse(statusCode: 200, body: Self.validHLS)
    }
}

final class K5AvailabilityV3Tests: XCTestCase {
    private func makeStream(_ slug: String, host: String = "host.test", geoBlocked: Bool = false) -> AvailabilityStream {
        AvailabilityStream(source: StreamSource(url: URL(string: "https://\(host)/\(slug).m3u8")!), isGeoBlocked: geoBlocked)
    }

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("avail-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testClassificationRedGreenForEveryStatus() {
        let goodBody = InjectedAvailabilityFetcher.validHLS
        // GREEN: 200 + valid #EXTM3U -> ok
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: goodBody), isGeoBlocked: false), .ok)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: goodBody), isGeoBlocked: true), .ok)

        // RED -> blocked: 401, 403, 451
        for code in [401, 403, 451] {
            XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: code, body: goodBody), isGeoBlocked: false), .blocked)
        }
        // RED -> blocked: failure on Geo-blocked labeled stream (server answer)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 404, body: Data()), isGeoBlocked: true), .blocked)
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: true), .unknown)

        // RED -> offline: 404/500/non-HLS body on non-geo stream; nil (no server answer) -> unknown
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 404, body: Data()), isGeoBlocked: false), .offline)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 500, body: Data()), isGeoBlocked: false), .offline)
        XCTAssertEqual(AvailabilityPolicy.classify(nil, isGeoBlocked: false), .unknown)
        XCTAssertEqual(AvailabilityPolicy.classify(.init(statusCode: 200, body: Data("<html>Not HLS</html>".utf8)), isGeoBlocked: false), .offline)

        // Unknown remains visible (not unavailable)
        XCTAssertEqual(AvailabilitySnapshot().status(for: "missing"), .unknown)
        XCTAssertFalse(AvailabilityStatus.unknown.isUnavailable)
    }

    func testTwoFailuresThirtySecondsApartAndChannelAggregation() async {
        let clock = MutableAvailabilityClock()
        let fetcher = InjectedAvailabilityFetcher()
        let s1 = makeStream("s1", host: "a.test")
        let s2 = makeStream("s2", host: "b.test", geoBlocked: true)
        await fetcher.stub(s1, result: .success(.init(statusCode: 404, body: Data())))
        await fetcher.stub(s2, result: .success(.init(statusCode: 403, body: Data())))

        let ch = Channel(id: "multi@SD", name: "Multi", streams: [s1.source, s2.source])
        let store = AvailabilityStore(cacheDirectory: tempDir(), fetcher: fetcher, now: { clock.now() })
        await store.setGuideOpen(true)
        await store.updateChannels([ch])

        // Pass 1: first failure only records confirmation timestamp, channel stays unknown.
        await store.runDueChecks()
        var snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: ch), .unknown)
        XCTAssertEqual(snap.visibleChannels([ch]).count, 1)

        // At +20 s (< 30 s): not due yet, still unknown.
        clock.advance(by: 20)
        await store.runDueChecks()
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: ch), .unknown)

        // At +31 s: second failure confirms both streams; mixed offline + blocked -> blocked.
        clock.advance(by: 11)
        await store.runDueChecks()
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: ch), .blocked)
        XCTAssertEqual(snap.status(for: ch).label, "Not available in your region")
        XCTAssertEqual(snap.visibleChannels([ch]).count, 0)
        XCTAssertEqual(snap.countText(for: [ch]), "0 channels · 1 hidden")

        // Real playback success overrides immediately to ok.
        await store.recordPlayback(s1, succeeded: true)
        snap = await store.snapshot()
        XCTAssertEqual(snap.status(for: ch), .ok)
        XCTAssertEqual(snap.visibleChannels([ch]).count, 1)
    }

    func testConcurrencyLimitsPrioritySelfTestGuardAndGuidePause() async {
        let clock = MutableAvailabilityClock()
        let fetcher = InjectedAvailabilityFetcher()
        await fetcher.setDelay(35_000_000)

        // 16 streams across 10 hosts (some sharing a host to prove <= 1 per host and <= 8 total).
        var channels: [Channel] = []
        for i in 0..<16 {
            let host = "h\(i % 10).test"
            let stream = makeStream("p\(i)", host: host)
            channels.append(Channel(id: "ch-\(i)", name: "Ch \(i)", streams: [stream.source]))
        }

        // RED: self-test without --check-availability never runs checks.
        let blockedSelfTest = AvailabilityStore(cacheDirectory: tempDir(), fetcher: fetcher, isSelfTest: true, checkAvailability: false, now: { clock.now() })
        await blockedSelfTest.setGuideOpen(true)
        await blockedSelfTest.updateChannels(channels)
        let skipped = await blockedSelfTest.runDueChecks()
        XCTAssertEqual(skipped, 0)

        // GREEN: self-test WITH --check-availability runs within concurrency caps and priority order.
        let store = AvailabilityStore(cacheDirectory: tempDir(), fetcher: fetcher, isSelfTest: true, checkAvailability: true, now: { clock.now() })
        await store.setGuideOpen(true)
        await store.updateChannels(channels, favorites: ["ch-15"], onScreen: ["ch-14"], activeFilter: ["ch-13"])
        let completed = await store.runDueChecks()
        XCTAssertEqual(completed, 16)

        let peak = await fetcher.peakInFlight
        let peakHost = await fetcher.peakByHost
        let storePeak = await store.peakConcurrentRequests
        XCTAssertGreaterThan(peak, 1)
        XCTAssertLessThanOrEqual(peak, 8)
        XCTAssertLessThanOrEqual(storePeak, 8)
        XCTAssertEqual(peakHost, 1)
        // Requests on different hosts run concurrently. Serialize this independent
        // priority fixture on a single host so task scheduling cannot reorder starts.
        let serialFetcher = InjectedAvailabilityFetcher()
        let serialStore = AvailabilityStore(cacheDirectory: tempDir(), fetcher: serialFetcher)
        let serialRows = (0..<4).map { index in
            Channel(id: "row-\(index)", name: "Row \(index)", streams: [makeStream("row-\(index)").source])
        }
        await serialStore.updateChannels(serialRows, favorites: ["row-3"], onScreen: ["row-2"], activeFilter: ["row-1"])
        await serialStore.runDueChecks()
        let order = await serialFetcher.requestOrder
        XCTAssertEqual(order, serialRows.reversed().map { $0.streams[0].url.absoluteString })


        // Pause after guide closed > 10 minutes.
        await store.setGuideOpen(false)
        clock.advance(by: 11 * 60)
        let paused = await store.isPaused
        XCTAssertTrue(paused)
    }

    func testQuickSwitchRankingPlacesUnavailableLast() {
        let sOK = makeStream("ok")
        let sDead = makeStream("dead")
        let c1 = Channel(id: "c1", name: "CNN", streams: [sDead.source])
        let c2 = Channel(id: "c2", name: "CNBC", streams: [sOK.source])
        let c3 = Channel(id: "c3", name: "CNN International", streams: [makeStream("unk").source])

        let snap = AvailabilitySnapshot(
            records: [
                sDead.id: AvailabilityRecord(status: .offline, checkedAt: Date()),
                sOK.id: AvailabilityRecord(status: .ok, checkedAt: Date()),
            ],
            streamIDsByChannel: [c1.id: [sDead.id], c2.id: [sOK.id], c3.id: []],
            hideUnavailable: true
        )
        XCTAssertEqual(snap.rankingUnavailableLast([c1, c2, c3]).map(\.id), [c2.id, c3.id, c1.id])
    }
}
