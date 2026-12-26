import Foundation
import XCTest

/// Runs the real build script with stand-ins for the compiler and the signer, then reads the app it wrote.
final class BuildVersionTests: XCTestCase {
    func testBuiltAppCarriesTheDateAndTheChange() throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let scratch = files.temporaryDirectory.appendingPathComponent("antenna-version-\(UUID().uuidString)")
        defer { try? files.removeItem(at: scratch) }
        let tools = scratch.appendingPathComponent("tools")
        try files.createDirectory(at: tools, withIntermediateDirectories: true)
        try Data().write(to: tools.appendingPathComponent("Antenna"))
        for (name, body) in [("swift", "case \"$*\" in *--show-bin-path*) echo '\(tools.path)';; esac"), ("codesign", "exit 0")] {
            let tool = tools.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: tool, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        func output(_ tool: String, _ arguments: [String], _ environment: [String: String]) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.environment = environment
            process.standardOutput = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(tool) \(arguments)")
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let environment = ["PATH": tools.path + ":/usr/bin:/bin", "HOME": scratch.path, "ZDOTDIR": scratch.path,
                           "ANTENNA_NO_MPV": "1", "ANTENNA_BUILD_DIR": scratch.path]
        _ = try output("/bin/zsh", [root.appendingPathComponent("scripts/build.sh").path], environment)
        let change = try output("/usr/bin/git", ["-C", root.path, "log", "-1", "--format=%cs.%h"], environment)

        let plist = try Data(contentsOf: scratch.appendingPathComponent("Antenna.app/Contents/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any])
        let base = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, base)
        XCTAssertEqual(info["CFBundleVersion"] as? String, change)
    }
}
