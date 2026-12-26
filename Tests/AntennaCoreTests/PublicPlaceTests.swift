import Foundation
import XCTest

/// The public pages must not say where the Mac was when something was measured.
final class PublicPlaceTests: XCTestCase {
    func testPublicPagesHoldNoMeasuredCountry() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var pages = [root.appendingPathComponent("README.md")]
        for folder in ["docs", "android/docs"] {
            let found = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            pages += (found?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "md" }
        }
        // A heading of a "public country" table, or a row that pairs a run with two-letter country codes.
        let measured = try NSRegularExpression(pattern: #"(?im)public-country control|^\|[^|\n]*\|\s*(Before\s*\|\s*During|[A-Z]{2}\s*\|\s*[A-Z]{2}\b)"#)
        for page in pages {
            let text = try String(contentsOf: page, encoding: .utf8)
            XCTAssertNil(measured.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                         "\(page.lastPathComponent) says which country a run was made from")
        }
    }
}
