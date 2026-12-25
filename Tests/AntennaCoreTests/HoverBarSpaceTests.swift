import XCTest
@testable import AntennaCore

final class HoverBarSpaceTests: XCTestCase {
    let pills: [CGFloat] = [90, 110, 80, 120, 100, 95, 105, 90]

    func testFloatingWindowShowsPillsBeforeNowNext() {
        // ~668 pt window: the middle gets ~330 pt; a 420 pt Now/Next must not crowd out the pills.
        let r = HoverBarSpace.plan(width: 330, pillWidths: pills, textIdeal: 420, nowNextFirst: false, spacing: 4, gap: 10)
        XCTAssertEqual(r.pillCount, 3)
        XCTAssertEqual(r.textWidth, 0)   // 330 - 288 - 10 = 32 < 90 → hidden
    }

    func testFloatingWindowUsesLeftoverForNowNext() {
        let r = HoverBarSpace.plan(width: 330, pillWidths: [90], textIdeal: 420, nowNextFirst: false, spacing: 4, gap: 10)
        XCTAssertEqual(r.pillCount, 1)
        XCTAssertEqual(r.textWidth, 230)
    }

    func testFullScreenShowsNowNextAndAsManyPillsAsFit() {
        let r = HoverBarSpace.plan(width: 1400, pillWidths: pills, textIdeal: 420, nowNextFirst: true, spacing: 4, gap: 10)
        XCTAssertEqual(r.textWidth, 420)
        XCTAssertEqual(r.pillCount, 8)
        let narrow = HoverBarSpace.plan(width: 800, pillWidths: pills, textIdeal: 420, nowNextFirst: true, spacing: 4, gap: 10)
        XCTAssertEqual(narrow.textWidth, 378)   // 40 % reserved first, then grows into the leftover
        XCTAssertEqual(narrow.pillCount, 4)     // 330 + 90+110+80+120 + 3*4 = 742 ≤ 800; +100 > 800
    }

    func testNoNowNextGivesAllSpaceToPills() {
        let r = HoverBarSpace.plan(width: 330, pillWidths: pills, textIdeal: 0, nowNextFirst: true, spacing: 4, gap: 10)
        XCTAssertEqual(r.pillCount, 3)
        XCTAssertEqual(r.textWidth, 0)
    }

    // bar-19
    func testAShortProgramNameShowsWhenItFits() {
        for nowNextFirst in [false, true] {
            let r = HoverBarSpace.plan(width: 330, pillWidths: [90], textIdeal: 60, nowNextFirst: nowNextFirst, spacing: 4, gap: 10)
            XCTAssertEqual(r.textWidth, 60)
        }
        let tight = HoverBarSpace.plan(width: 140, pillWidths: [90], textIdeal: 60, nowNextFirst: false, spacing: 4, gap: 10)
        XCTAssertEqual(tight.textWidth, 0)   // 140 - 90 - 10 = 40: does not fit
    }
}
