import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-4
@MainActor
final class GuidePictureClickAppTests: XCTestCase {
    func testNoBarButtonCanBeClickedInTheGuidePicture() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        app.openGuide(nil)
        let guide = try XCTUnwrap(app.guideController)
        defer { app.popOutPlayer() }
        let root = try XCTUnwrap(guide.dockedView as? PlayerRootView)
        guide.window.layoutIfNeeded()
        guide.window.contentView?.layoutSubtreeIfNeeded()
        root.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(root.barRectForProof.width, 0, "the docked picture is not laid out")
        let bar = try XCTUnwrap(root.subviews.first { $0 is PassThroughHostingView<HoverBarView> })

        func clickLandsOnBar() -> Bool {
            let point = NSPoint(x: root.barRectForProof.maxX - 12, y: root.barRectForProof.midY)
            return root.hitTest(root.convert(point, to: root.superview))?.isDescendant(of: bar) == true
        }
        XCTAssertFalse(clickLandsOnBar(), "a button nobody can see takes the click")

        app.popOutPlayer()
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(clickLandsOnBar(), "the small player keeps its bar")
    }
}
