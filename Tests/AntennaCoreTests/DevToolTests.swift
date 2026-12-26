import Foundation
import XCTest

final class DevToolTests: XCTestCase {
    func testToolsNobodyUsesAreGoneWithTheirMentions() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for path in ["Sources/relay-probe/main.swift", "scripts/probe-channels.sh",
                     "scripts/dev/transcribe-probe.sh", "scripts/dev/transcribe-probe-main.swift"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "\(path) is still there")
        }
        for path in ["Package.swift", "README.md"] {
            let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            for name in ["relay-probe", "probe-channels", "transcribe-probe"] {
                XCTAssertFalse(text.contains(name), "\(path) still names \(name)")
            }
        }
    }
}
