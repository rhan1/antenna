import Foundation
import XCTest
@testable import AntennaCore

/// The public pages against what is really in the app.
final class PublicDocsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String {
        try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
    }

    func testReadmeMatchesTheApp() throws {
        let readme = try text("README.md")
        for stale in ["is pending", "Always overrides", "when built with `ANTENNA_MPV=1`", "nightly grabber",
                      "placeholder (`", "icon-source.svg`", "Retry button", "SOCKS proxies are not supported",
                      "or any proxy service", "CORS"] {
            XCTAssertFalse(readme.contains(stale), "README still says: \(stale)")
        }
        for true_ in ["Reload button", "icon-source.png", "nord-countries.json", "HTTP, HTTPS or SOCKS5",
                      "does not allow web players"] {
            XCTAssertTrue(readme.contains(true_), "README does not say: \(true_)")
        }
    }

    func testReadmeLinksLeadToFiles() throws {
        let readme = try text("README.md")
        let link = try NSRegularExpression(pattern: #"\]\(([^)#:]+)(#[^)]*)?\)"#)
        for match in link.matches(in: readme, range: NSRange(readme.startIndex..., in: readme)) {
            let path = String(readme[Range(match.range(at: 1), in: readme)!])
            XCTAssertTrue(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(path).path), "dead link \(path)")
        }
    }

    func testWorkLogsAreGoneAndTheApiPinReasonIsKept() throws {
        for log in ["docs/region-routing-report.md", "docs/guide-roadmap.md", "android/VERSIONS.md", "android/docs/DATA_API.md"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(log).path), "\(log) is still public")
        }
        XCTAssertTrue(try text("android/gradle/libs.versions.toml").contains("API 37"), "why API 36 is pinned")
    }
}
