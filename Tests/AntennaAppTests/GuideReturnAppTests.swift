import AntennaCore
import XCTest
@testable import Antenna

/// A program guide server that can be switched off; `asked` counts the downloads.
private final class SwitchableGuide: GuideFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var offline = true
    private var count = 0
    var asked: Int { lock.withLock { count } }
    func setOffline(_ value: Bool) { lock.withLock { offline = value } }
    func fetch(_ url: URL) async throws -> Data {
        if lock.withLock({ count += 1; return offline }) { throw URLError(.notConnectedToInternet) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMddHHmmss"
        let start = format.string(from: Date().addingTimeInterval(-3600)), stop = format.string(from: Date().addingTimeInterval(3600))
        return Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <tv><programme start="\(start) +0000" stop="\(stop) +0000" channel="CH"><title>Evening News</title></programme></tv>
        """.utf8)
    }
}

/// The real time plus what a test adds, because the guide draws programs at the real time.
private final class ShiftedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var shift: TimeInterval = 0
    func now() -> Date { Date().addingTimeInterval(lock.withLock { shift }) }
    func advance(_ seconds: TimeInterval) { lock.withLock { shift += seconds } }
}

/// RA-3: the guide and Now/Next after the internet was gone, through the app's own objects.
@MainActor
final class GuideReturnAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var server: SwitchableGuide!
    private let clock = ShiftedClock()
    private let channel = Channel(id: "Chan.us@SD", name: "Chan", streams: [StreamSource(url: deadURL)], iptvChannelID: "Chan.us")

    override func setUp() async throws {
        sandbox = try AppSandbox()
        server = SwitchableGuide()
    }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func makeStore() -> GuideSourcesStore {
        let clock = clock
        return GuideSourcesStore(cacheDirectory: sandbox.folder,
            map: GuideSourceMap(rows: [.init(iptvChannel: "Chan.us", feed: nil, source: "SG", sourceChannel: "CH", method: .verified)]),
            fetcher: server, now: { clock.now() })
    }

    /// The open guide after a failed download: its row is blank.
    private func openOffline() async -> GuideModel {
        let model = sandbox.makeModel(channels: [channel])
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()),
                               guideStore: makeStore())
        guide.runLater = { [clock = sandbox.clock] in clock.schedule(after: $0, $1) }
        await sandbox.network.push(FakeNetworkPath.down)
        guide.loadVisibleGuide([channel])
        let failed = await waitUntil(5) { guide.snapshot != nil }
        XCTAssertTrue(failed)
        XCTAssertEqual(server.asked, 1)
        XCTAssertNil(guide.current(for: channel))
        return guide
    }

    private func showsProgram(_ guide: GuideModel) async -> Bool {
        await waitUntil(5) { guide.current(for: channel)?.title == "Evening News" }
    }

    func testBlankRowsFillWhenTheInternetReturns() async {
        let guide = await openOffline()
        server.setOffline(false)
        clock.advance(GuideSourcesStore.connectionFailureRetryInterval)
        await sandbox.network.push(FakeNetworkPath.wifi)
        let filled = await showsProgram(guide)
        XCTAssertTrue(filled, "the rows stay blank although the internet is back")
        try? await Task.sleep(nanoseconds: 100_000_000)
        clock.advance(120)
        sandbox.clock.advance(by: 120)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(server.asked, 2, "nobody keeps asking")
    }

    func testRowsThatFailedAMomentAgoFillOnceTheirMinuteIsOver() async {
        let guide = await openOffline()
        server.setOffline(false)
        clock.advance(20)
        await sandbox.network.push(FakeNetworkPath.wifi)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(server.asked, 1, "a failure from 20 s ago is not repeated at once")
        clock.advance(41)
        sandbox.clock.advance(by: 41)
        let filled = await showsProgram(guide)
        XCTAssertTrue(filled, "nobody asks again after the minute")
        XCTAssertEqual(server.asked, 2)
    }

    func testBlankRowsFillWhenTheGuideOpensAgain() async {
        let guide = await openOffline()
        guide.close()
        server.setOffline(false)
        clock.advance(GuideSourcesStore.connectionFailureRetryInterval)
        guide.open()
        let filled = await showsProgram(guide)
        XCTAssertTrue(filled, "the same rows stay blank after opening the guide again")
        XCTAssertEqual(server.asked, 2)
    }

    func testNowAndNextAppearWhenTheInternetReturns() async {
        let clock = clock
        let schedule = ScheduleService(providers: [GuideSourcesScheduleProvider(store: makeStore())], now: { clock.now() })
        let model = sandbox.makeModel(channels: [channel], schedule: schedule)
        await sandbox.network.push(FakeNetworkPath.down)
        model.play(channel)
        let asked = await waitUntil(5) { server.asked == 1 }
        XCTAssertTrue(asked)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(model.nowNextText)
        server.setOffline(false)
        clock.advance(GuideSourcesStore.connectionFailureRetryInterval)
        await sandbox.network.push(FakeNetworkPath.wifi)
        let shown = await waitUntil(5) { model.nowNextText != nil }
        XCTAssertTrue(shown, "Now/Next stays empty although the internet is back")
    }
}
