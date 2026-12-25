import AntennaCore
import AppKit
import XCTest
@testable import Antenna

private final class AppAvailabilityClock: @unchecked Sendable {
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
}
