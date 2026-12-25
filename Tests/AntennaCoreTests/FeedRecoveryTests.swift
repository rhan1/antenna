import XCTest
@testable import AntennaCore

/// Fake path source: tests push snapshots by hand. No network, no VPN.
final class FakePathMonitor: NetworkPathMonitoring {
    var handler: (@Sendable (NetworkPathSnapshot) -> Void)?
    func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void) { self.handler = handler }
    func stop() { handler = nil }
    func push(_ s: NetworkPathSnapshot) { handler?(s) }
}

final class FeedRecoveryTests: XCTestCase {
    let wifi = NetworkPathSnapshot(satisfied: true, interfaces: ["en0"])
    let tunnel = NetworkPathSnapshot(satisfied: true, interfaces: ["en0", "utun4"])
    let down = NetworkPathSnapshot(satisfied: false, interfaces: [])

    func playing(_ p: inout FeedRecoveryPolicy, at t: TimeInterval) {
        _ = p.observe(phase: .playing(stream: 0), advancing: true, at: t)
    }

    func testPathChangeWhilePlayingReloadsOnceAfterSettle() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        XCTAssertEqual(p.pathChanged(wifi, at: 1), [])
        XCTAssertEqual(p.pathChanged(tunnel, at: 2), [.reload(after: 1.5)])
    }

    func testTwoPathChangesWithinFiveSecondsReloadOnce() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(tunnel, at: 2), [.reload(after: 1.5)])
        XCTAssertEqual(p.pathChanged(wifi, at: 5), [.reload(after: 2.0)], "second change inside 5 s is postponed to the end of the window")
        XCTAssertEqual(p.pathChanged(tunnel, at: 13), [.reload(after: 1.5)], "past the 5 s window a new change reloads again")
    }

    // playback-12
    func testSecondPathChangeWithinDebounceIsPostponedNotDropped() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(tunnel, at: 2), [.reload(after: 1.5)])
        p.automaticReloadRan()
        // A second change 3 s later (inside the 5 s debounce) is postponed to t = 7 (2 s later), never forgotten.
        XCTAssertEqual(p.pathChanged(wifi, at: 5), [.reload(after: 2.0)], "second path change must be postponed until the 5 s debounce ends")
        // Another change before the postponed reload fires folds into the same pending reload.
        XCTAssertEqual(p.pathChanged(tunnel, at: 5.5), [.reload(after: 1.5)])
        p.automaticReloadRan()
        XCTAssertEqual(p.pathChanged(wifi, at: 13), [.reload(after: 1.5)], "past the 5 s window a new change reloads after settleDelay")
    }

    func testDownThenUpReloadsOnceOnTheUp() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(down, at: 2), [])
        XCTAssertEqual(p.pathChanged(tunnel, at: 3), [.reload(after: 1.5)])
    }

    func testPathChangeWhileIdleDoesNothing() {
        var p = FeedRecoveryPolicy()
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(tunnel, at: 2), [])
    }

    func testSamePathTwiceDoesNothing() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(wifi, at: 2), [])
    }

    func testStallForEightSecondsReloadsOnce() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 10), [])
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 17), [])
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 18), [.reload(after: 0)])
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 19), [], "one reload, not a loop")
    }

    func testPlayingWithoutAdvancingForEightSecondsReloads() {
        var p = FeedRecoveryPolicy()
        XCTAssertEqual(p.observe(phase: .playing(stream: 0), advancing: false, at: 0), [])
        XCTAssertEqual(p.observe(phase: .playing(stream: 0), advancing: false, at: 8), [.reload(after: 0)])
    }

    func testAutoReloadThenStallAgainShowsButtonWithoutSecondReload() {
        var p = FeedRecoveryPolicy()
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 0)
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 8), [.reload(after: 0)])
        p.automaticReloadRan()
        _ = p.observe(phase: .loading(stream: 0, attempt: 0), advancing: false, at: 8.1)
        _ = p.observe(phase: .playing(stream: 0), advancing: true, at: 9)
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 10)
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 18), [], "no second automatic reload")
        XCTAssertTrue(p.showsButton(at: 18))
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 30), [])
        XCTAssertTrue(p.showsButton(at: 30))
    }

    func testButtonHiddenWhilePlayingAndAfterRecovery() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        XCTAssertFalse(p.showsButton(at: 0))
        playing(&p, at: 100)
        XCTAssertFalse(p.showsButton(at: 100))
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 101)
        XCTAssertFalse(p.showsButton(at: 103.9))
        XCTAssertTrue(p.showsButton(at: 104))
        _ = p.observe(phase: .playing(stream: 0), advancing: true, at: 105)
        XCTAssertFalse(p.showsButton(at: 105))
    }

    func testUnavailableShowsButton() {
        var p = FeedRecoveryPolicy()
        _ = p.observe(phase: .unavailable, advancing: false, at: 0)
        XCTAssertTrue(p.showsButton(at: 0))
    }

    func testUnavailableReloadsOnceWhenNetworkReturns() {
        var p = FeedRecoveryPolicy()
        playing(&p, at: 0)
        _ = p.pathChanged(wifi, at: 1)
        XCTAssertEqual(p.pathChanged(down, at: 2), [])
        _ = p.observe(phase: .unavailable, advancing: false, at: 6)
        XCTAssertEqual(p.pathChanged(wifi, at: 10), [.reload(after: 1.5)], "network return reloads a channel that gave up offline")
        XCTAssertEqual(p.pathChanged(tunnel, at: 20), [], "interface switch while already online and unavailable does not reload")
    }

    func testUnavailableOpenedBeforeNetworkReadyReloadsWhenNetworkArrives() {
        var p = FeedRecoveryPolicy()
        XCTAssertEqual(p.pathChanged(down, at: 1), [])
        _ = p.observe(phase: .unavailable, advancing: false, at: 5)
        XCTAssertEqual(p.pathChanged(wifi, at: 10), [.reload(after: 1.5)])
    }

    func testHealthyPlayTenSecondsEarnsAnotherAutoReload() {
        var p = FeedRecoveryPolicy()
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 0)
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 8)
        p.automaticReloadRan()
        for t in stride(from: 9.0, through: 20.0, by: 1.0) { playing(&p, at: t) }
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 30)
        XCTAssertEqual(p.observe(phase: .stalled(stream: 0), advancing: false, at: 38), [.reload(after: 0)])
    }

    func testFakeMonitorDeliversInjectedEvents() {
        let monitor = FakePathMonitor()
        let box = Box()
        monitor.start { box.values.append($0) }
        monitor.push(wifi); monitor.push(tunnel)
        XCTAssertEqual(box.values, [wifi, tunnel])
    }
    final class Box: @unchecked Sendable { var values: [NetworkPathSnapshot] = [] }

    // playback-16
    func testLoadingShowsAfterThreeSecondsWithoutAPicture() {
        var p = FeedRecoveryPolicy()
        _ = p.observe(phase: .loading(stream: 0, attempt: 0), advancing: false, at: 10)
        XCTAssertFalse(p.showsLoading(at: 12.9))
        XCTAssertTrue(p.showsLoading(at: 13))
        // Retries and the next link keep counting; the reload a network change causes does too.
        _ = p.observe(phase: .loading(stream: 1, attempt: 0), advancing: false, at: 14)
        p.automaticReloadRan()
        XCTAssertTrue(p.showsLoading(at: 14))
        XCTAssertFalse(p.showsButton(at: 14))
        // A new channel, or the user's own reload, starts over.
        p.channelStarted()
        _ = p.observe(phase: .loading(stream: 0, attempt: 0), advancing: false, at: 15)
        XCTAssertFalse(p.showsLoading(at: 17.9))
        XCTAssertTrue(p.showsLoading(at: 18))
        playing(&p, at: 19)
        XCTAssertFalse(p.showsLoading(at: 100))
        _ = p.observe(phase: .unavailable, advancing: false, at: 101)
        XCTAssertFalse(p.showsLoading(at: 200))
        XCTAssertTrue(p.showsButton(at: 200))
    }

    func testStoppedFeedKeepsItsWordsWhileItRetries() {
        var p = FeedRecoveryPolicy()
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 0)
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 8)
        p.automaticReloadRan()
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 10)
        _ = p.observe(phase: .stalled(stream: 0), advancing: false, at: 18)
        _ = p.observe(phase: .loading(stream: 0, attempt: 1), advancing: false, at: 25)
        XCTAssertTrue(p.showsButton(at: 30))
        XCTAssertFalse(p.showsLoading(at: 30))
    }
}
