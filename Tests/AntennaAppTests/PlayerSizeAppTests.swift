import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-10
@MainActor
final class PlayerSizeAppTests: XCTestCase {
    func testDoubleSizeStaysOnItsScreenAndIsOffWithTheGuide() throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let usual = Offscreen.size // other tests leave a smaller virtual screen behind
        Offscreen.size = CGSize(width: 1800, height: 1169)
        defer { Offscreen.size = usual }
        let app = try sandbox.launchApp(channels: [testChannel("news", deadURL)], start: "news")
        let window = try XCTUnwrap(NSApp.windows.first { $0 is PlayerWindow && $0.delegate === app })
        let fullScreen = try XCTUnwrap(app.fullScreenController)
        let screen = Offscreen.virtualScreen
        let display = DisplayInfo(name: "outside", frame: ScreenGeometry.topLeftRect(fromAppKit: screen), isMain: true)
        fullScreen.displays = { [display] }
        window.setFrame(NSRect(x: screen.maxX - 753, y: screen.minY + 100, width: 699, height: 393), display: false)

        app.doubleSize(nil)
        XCTAssertEqual(window.frame.size, NSSize(width: 1336, height: 752))
        XCTAssertTrue(screen.contains(window.frame), "part of the doubled player is off its screen: \(window.frame)")

        let view = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" })
        let sizes = view.items.filter { $0.title.hasPrefix("Actual Size") || $0.title == "Double Size" }
        XCTAssertEqual(sizes.count, 2)
        view.update()
        XCTAssertEqual(sizes.map(\.isEnabled), [true, true])
        app.openGuide(nil)
        view.update()
        XCTAssertEqual(sizes.map(\.isEnabled), [false, false], "size items are not greyed out with the guide open")
        app.popOutPlayer()
    }
}
