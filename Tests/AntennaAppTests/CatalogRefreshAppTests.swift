import AntennaCore
import AppKit
import XCTest
@testable import Antenna

/// A channel list server that can be switched off; `lists` counts how often the list was asked for.
private final class SwitchableCatalog: CatalogFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var offline = false
    private var asked = 0
    var lists: Int { lock.withLock { asked } }
    func setOffline(_ value: Bool) { lock.withLock { offline = value } }
    func fetch(_ name: String) async throws -> Data {
        let down = lock.withLock { () -> Bool in
            if name == "channels" { asked += 1 }
            return offline
        }
        if down { throw URLError(.notConnectedToInternet) }
        switch name {
        case "channels": return Data(#"[{"id":"good"}]"#.utf8)
        case "streams": return Data(#"[{"channel":"good","url":"https://a.test/x.m3u8"}]"#.utf8)
        default: return Data("[]".utf8)
        }
    }
}

/// Who asks for a new channel list while the app stays open.
@MainActor
final class CatalogRefreshAppTests: XCTestCase {
    private var sandbox: AppSandbox!
    private var fetcher: SwitchableCatalog!
    private let clock = AppAvailabilityClock()

    override func setUp() async throws {
        sandbox = try AppSandbox()
        fetcher = SwitchableCatalog()
    }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    private func makeModel() -> AppModel {
        let clock = clock
        return sandbox.makeModel(store: CatalogStore(cacheDirectory: sandbox.folder, fetcher: fetcher, now: { clock.now() }))
    }

    func testListStartedOfflineArrivesWhenTheInternetReturns() async {
        let model = makeModel()
        await sandbox.network.push(FakeNetworkPath.down)
        fetcher.setOffline(true)
        model.refreshCatalogIfNeeded()
        await model.catalogRefreshTask?.value
        XCTAssertNil(model.channel(id: "good@main"))

        fetcher.setOffline(false)
        await sandbox.network.push(FakeNetworkPath.wifi)
        // On a busy Mac the app's own task may start after push() has returned.
        let asked = await waitUntil(10) { self.fetcher.lists == 2 }
        XCTAssertTrue(asked)
        await model.catalogRefreshTask?.value
        XCTAssertNotNil(model.channel(id: "good@main"), "the list must arrive without a restart")
        XCTAssertEqual(model.catalogStatus, "")

        await sandbox.network.push(FakeNetworkPath.vpn)
        XCTAssertNil(model.catalogRefreshTask, "a list under a day old is not asked for again")
        XCTAssertEqual(fetcher.lists, 2)
    }

    func testOpenAppAsksEveryHalfHourAndAfterWakingOnceTheListIsADayOld() async throws {
        let model = makeModel()
        model.refreshCatalogIfNeeded()
        await model.catalogRefreshTask?.value
        XCTAssertEqual(fetcher.lists, 1)
        model.startCatalogRefreshes()
        let timer = try XCTUnwrap(model.catalogTimer)
        defer { timer.invalidate() }
        XCTAssertEqual(timer.timeInterval, 30 * 60)

        timer.fire()
        await Task { @MainActor in }.value
        XCTAssertNil(model.catalogRefreshTask, "a list under a day old is not asked for again")

        clock.advance(25 * 3600)
        timer.fire()
        let byTimer = await waitUntil(10) { self.fetcher.lists == 2 && model.catalogRefreshTask == nil }
        XCTAssertTrue(byTimer, "the timer must ask for a day-old list")

        clock.advance(25 * 3600)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        let byWake = await waitUntil(10) { self.fetcher.lists == 3 && model.catalogRefreshTask == nil }
        XCTAssertTrue(byWake, "waking must ask for a day-old list")
    }

    func testTheGuideSaysThatItShowsTheSavedListWhileTheListCannotBeFetched() async throws {
        let model = makeModel()
        let guide = GuideModel(app: model, directoryStore: DirectoryStore(cacheDirectory: sandbox.folder, fetcher: FailingFetcher()), guideStore: nil)
        let controller = GuideWindowController(guide: guide)
        controller.show(activate: false)
        defer { controller.hideSilently() }
        func corner() -> String { Mirror(reflecting: controller.grid).descendant("headerTitle") as? String ?? "" }

        fetcher.setOffline(true)
        model.refreshCatalogIfNeeded()
        await model.catalogRefreshTask?.value
        let said = await waitUntil(5) { corner().hasPrefix("Offline · saved list · ") && corner().hasSuffix(" channels") }
        XCTAssertTrue(said, corner())

        fetcher.setOffline(false)
        model.refreshCatalogIfNeeded()
        await model.catalogRefreshTask?.value
        let cleared = await waitUntil(5) { corner().hasPrefix("Today · ") }
        XCTAssertTrue(cleared, corner())
    }

    func testOpeningTheGuideAsksForTheList() async throws {
        let app = try sandbox.launchApp(channels: [testChannel("start", deadURL)], start: "start")
        XCTAssertEqual(app.model.catalogStatus, "")
        app.openGuide(nil)
        XCTAssertNotNil(app.model.catalogRefreshTask, "opening the guide must ask for a missing list")
        await app.model.catalogRefreshTask?.value
        app.popOutPlayer()
    }
}
