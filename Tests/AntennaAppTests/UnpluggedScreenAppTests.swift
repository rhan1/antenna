import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-9
@MainActor
final class UnpluggedScreenAppTests: XCTestCase {
    func testUnpluggedScreenKeepsTheSizeAndTheRememberedPlace() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let usual = Offscreen.size // other tests leave a smaller virtual screen behind
        Offscreen.size = CGSize(width: 1800, height: 1169)
        defer { Offscreen.size = usual }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })
        let fullScreen = try XCTUnwrap(app.fullScreenController)
        // The screen that is left stands off every real one, like the window itself.
        let laptop = ScreenGeometry.topLeftRect(fromAppKit: Offscreen.virtualScreen)
        fullScreen.displays = { [DisplayInfo(name: "laptop", frame: laptop, isMain: true)] }
        fullScreen.savesFrame = { true }
        let own = NSRect(x: Offscreen.virtualScreen.minX - 753, y: 300, width: 704, height: 396)
        let remembered = ScreenGeometry.topLeftRect(fromAppKit: own)

        func check(_ path: String) {
            XCTAssertEqual(window.frame.size, own.size, "\(path): the size was lost")
            XCTAssertTrue(Offscreen.virtualScreen.contains(window.frame), "\(path): not on the screen that is left")
            XCTAssertEqual(app.model.prefs.savedFrame, remembered, "\(path): the remembered place was overwritten")
        }

        window.setFrame(own, display: false)
        fullScreen.isAttached = { _ in true }
        app.togglePlayerFullScreen(nil)
        fullScreen.isAttached = { _ in false }
        app.togglePlayerFullScreen(nil)
        check("full screen")

        // Full screen again without having moved the stand-in.
        fullScreen.isAttached = { _ in true }
        app.togglePlayerFullScreen(nil)
        app.togglePlayerFullScreen(nil)
        check("full screen again")

        window.setFrame(own, display: false)
        app.openGuide(nil)
        fullScreen.isAttached = { _ in false }
        app.popOutPlayer()
        check("guide")
    }
}
