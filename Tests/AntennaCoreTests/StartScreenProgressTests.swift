import XCTest
@testable import AntennaCore

final class StartScreenProgressTests: XCTestCase {
    func testTheBarFollowsTheRealStepsAndNeverGoesBack() {
        var p = StartScreenProgress()
        p.observe(channel: nil, reached: .opening, over: false)
        XCTAssertEqual(p.fraction, 0)
        p.observe(channel: "news", reached: .opening, over: false)
        XCTAssertEqual(p.fraction, 0.25)
        p.observe(channel: "news", reached: .dataArrived, over: false)
        XCTAssertEqual(p.fraction, 0.75)
        // The first address failed, the next one starts from the beginning.
        p.observe(channel: "news", reached: .addressFound, over: false)
        XCTAssertEqual(p.fraction, 0.75)
        XCTAssertFalse(p.ended)
        p.observe(channel: "news", reached: .picture, seenLongEnough: false, over: false)
        XCTAssertEqual(p.fraction, 1)
        XCTAssertFalse(p.ended, "the picture came before anyone could see the start screen")
        p.observe(channel: "news", reached: .picture, over: false)
        XCTAssertEqual(p.fraction, 1)
        XCTAssertTrue(p.ended)
    }

    func testAnotherChannelAFailureOrASkipEndsItForGood() {
        var other = StartScreenProgress()
        other.observe(channel: "news", reached: .addressFound, over: false)
        other.observe(channel: "music", reached: .opening, over: false)
        XCTAssertTrue(other.ended)
        var failed = StartScreenProgress()
        failed.observe(channel: "news", reached: .addressFound, over: true)
        XCTAssertTrue(failed.ended)
        XCTAssertEqual(failed.fraction, 0, "a failure is not progress")
        var skipped = StartScreenProgress()
        skipped.skip()
        skipped.observe(channel: "news", reached: .dataArrived, over: false)
        XCTAssertTrue(skipped.ended)
        XCTAssertEqual(skipped.step, .opening)
    }
}
