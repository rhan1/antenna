import AntennaCore
import AppKit
import CryptoKit
import XCTest
@testable import Antenna

/// White and black logos on the real guide grid and the real Quick Switch rows.
@MainActor
final class LogoSquareAppTests: XCTestCase {
    private var sandbox: AppSandbox!

    override func setUp() async throws { sandbox = try AppSandbox() }

    override func tearDown() async throws {
        sandbox?.close()
        sandbox = nil
    }

    /// A wide mark of one color on a transparent ground, put where the app's logo cache looks first.
    private func logo(_ name: String, _ color: NSColor) throws -> URL {
        let url = URL(string: "http://127.0.0.1:1/\(name).png")!
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 52, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        color.setFill()
        NSRect(x: 8, y: 16, width: 64, height: 20).fill()
        NSGraphicsContext.restoreGraphicsState()
        let folder = sandbox.folder.appendingPathComponent("Logos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(key))
        return url
    }

    private func channels() throws -> [Channel] {
        try [("white", NSColor.white), ("black", .black), ("blue", .systemBlue)].map { name, color in
            Channel(id: name, name: name, country: "US", logoURL: try logo(name, color), streams: [StreamSource(url: deadURL)])
        }
    }

    func testTheGuideGivesAWhiteLogoADarkSquare() async throws {
        let channels = try channels()
        let app = try sandbox.launchApp(channels: channels, start: "blue")
        defer { app.popOutPlayer() }
        XCTAssertTrue(try pressCommand("g"))
        let controller = try XCTUnwrap(app.guideController)
        let loaded = await waitUntil(10) {
            controller.grid.needsDisplay = true
            controller.grid.display()
            return channels.allSatisfy { app.model.logos.cached($0.logoURL!) != nil }
        }
        XCTAssertTrue(loaded)

        let grid = controller.grid
        let bitmap = try XCTUnwrap(grid.bitmapImageRepForCachingDisplay(in: grid.bounds))
        grid.cacheDisplay(in: grid.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / grid.bounds.width
        // The square's top edge, which the picture inside it (inset 3 pt) never covers.
        func square(_ id: String) throws -> CGFloat {
            let row = try XCTUnwrap(controller.guide.rows.firstIndex { $0.id == id })
            let y = GuideGridView.headerHeight + CGFloat(row) * GuideGridView.rowHeight + 11.5
            let color = try XCTUnwrap(bitmap.colorAt(x: Int(54 * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            return color.brightnessComponent
        }
        XCTAssertLessThan(try square("white"), 0.2, "the white logo is on a light square")
        XCTAssertGreaterThan(try square("black"), 0.85)
        XCTAssertGreaterThan(try square("blue"), 0.85)
    }

    func testQuickSwitchGivesABlackLogoALightSquare() async throws {
        let channels = try channels()
        let model = sandbox.makeModel(channels: channels)
        for channel in channels { _ = await model.logos.image(for: channel.logoURL!) }
        let switcher = QuickSwitchController(model: model, nowTitle: { _ in nil }, flag: { _ in "" }, openGuide: {})
        defer { switcher.close() }
        switcher.show(on: nil)
        let scroll = try XCTUnwrap(switcher.panelWindow?.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
        let rows = try XCTUnwrap(scroll.documentView).subviews
        XCTAssertEqual(rows.count, 3)
        // Rows are stacked from the top in the order of the results.
        let squares = rows.sorted { $0.frame.minY > $1.frame.minY }.compactMap { row in
            row.subviews.compactMap { $0 as? NSImageView }.first?.layer?.backgroundColor?.alpha
        }
        let alpha = Dictionary(uniqueKeysWithValues: zip(switcher.resultNames, squares))
        XCTAssertGreaterThan(try XCTUnwrap(alpha["black"]), 0.9, "the black logo is on a dark square")
        XCTAssertEqual(try XCTUnwrap(alpha["white"]), 0.12, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(alpha["blue"]), 0.12, accuracy: 0.01)
    }
}
