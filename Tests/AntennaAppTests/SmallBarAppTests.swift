import AntennaCore
import AppKit
import XCTest
@testable import Antenna

// bar-16
@MainActor
final class SmallBarAppTests: XCTestCase {
    func testALongNameDoesNotPushTheButtonsOutOfTheSmallestWindow() async throws {
        let sandbox = try AppSandbox()
        defer { sandbox.close() }
        let long = Channel(id: "long", name: "Coast International News and Weather", streams: [StreamSource(url: deadURL)])
        let model = sandbox.makeModel(channels: [testChannel("a", deadURL), long])
        let root = PlayerRootView(model: model)
        let window = NSWindow(contentRect: NSRect(origin: Offscreen.virtualScreen.origin, size: FrameRules.minSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        window.orderFrontRegardless()
        defer { window.close() }

        func castButtonRight() async throws -> CGFloat {
            root.simulatedPointer = CGPoint(x: 20, y: 12)
            for _ in 0..<10 {
                try await Task.sleep(nanoseconds: 20_000_000)
                root.layoutSubtreeIfNeeded()
            }
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.toolTip == "Cast to a TV" { return button }
                return view.subviews.lazy.compactMap(find).first
            }
            let button = try XCTUnwrap(find(root))
            return button.convert(button.bounds, to: root).maxX
        }
        model.play(id: "a")
        let short = try await castButtonRight()
        model.play(long)
        let withLong = try await castButtonRight()
        XCTAssertEqual(withLong, short, accuracy: 0.5, "the long name moved the buttons")
        XCTAssertLessThan(short, FrameRules.minSize.width)
    }
}
