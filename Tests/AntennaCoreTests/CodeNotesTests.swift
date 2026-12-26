import Foundation
import XCTest

/// The notes in the public code say what the code does, not who asked for it.
final class CodeNotesTests: XCTestCase {
    func testNoNoteIsWrongOrInternal() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let banned = ["owner request", "owner's pick", "speech lane", "execution lane", "the manager can",
                      "XMLTV provider stays", "MODEL ONLY", "come from the Keychain", "NoRouting until"]
        var found: [String] = []
        for folder in ["Sources", "android/app/src/main", "android/app/src/test/java/io/github/rhan1/antenna/core"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where ["swift", "kt"].contains(file.pathExtension) {
                let text = try String(contentsOf: file, encoding: .utf8)
                found += banned.filter { text.contains($0) }.map { "\(file.lastPathComponent): \($0)" }
            }
        }
        XCTAssertEqual(found.sorted(), [])
    }

    func testTheTealIsWrittenOnceAndTheUnreadCountTextIsGone() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let teal = try NSRegularExpression(pattern: "(0x2E|46) ?/ ?255")
        var written: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let count = teal.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            written += Array(repeating: file.lastPathComponent, count: count)
        }
        XCTAssertEqual(written.sorted(), ["ButtonChrome.swift"])
        let guide = try String(contentsOf: sources.appendingPathComponent("Antenna/GuideModel.swift"), encoding: .utf8)
        XCTAssertFalse(guide.contains("var countText"), "nothing reads GuideModel.countText")
    }
}
