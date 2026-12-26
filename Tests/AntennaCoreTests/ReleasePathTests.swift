import Foundation
import XCTest

/// `#filePath` writes the builder's folder, and so the user name, into the program; only developer builds may use it.
final class ReleasePathTests: XCTestCase {
    func testSourcePathsAreOnlyInDeveloperBuilds() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            var debug: [Bool] = []
            for (index, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                if code.hasPrefix("#if") { debug.append(code == "#if DEBUG") }
                else if code.hasPrefix("#else") || code.hasPrefix("#elseif"), !debug.isEmpty { debug[debug.count - 1] = false }
                else if code.hasPrefix("#endif") { _ = debug.popLast() }
                else if code.contains("#filePath"), !debug.contains(true) { found.append("\(file.lastPathComponent):\(index + 1)") }
            }
        }
        XCTAssertEqual(found.sorted(), [])
    }
}
