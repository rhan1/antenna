// The built app's own self-check: its exit code is the verdict. Muted, every window outside every display,
// a fixture catalog and a video server on 127.0.0.1 only.

import AntennaCore
import Foundation
import XCTest
@testable import Antenna

final class SelfCheckExitAppTests: XCTestCase {
    private var server: LoopbackHLS!
    private var folder: URL!

    override func setUp() async throws {
        server = try await LoopbackHLS.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-selfcheck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func selfCheck(_ channel: String, _ extra: [String] = []) async throws -> Int32 {
        let run = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let catalog = run.appendingPathComponent("fixture-catalog.json")
        try encoder.encode(Catalog(channels: [testChannel("live", server.url("live")), testChannel("dead", deadURL)])).write(to: catalog)
        let app = Process()
        app.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Antenna")
        app.arguments = ["--self-test", "8", "--offscreen", "--muted", "--offline-catalog",
            "--region-fixture-catalog", catalog.path, "--data-dir", run.path,
            "--defaults-suite", run.appendingPathComponent("defaults").path,
            "--out", run.appendingPathComponent("result.json").path, "--channel", channel] + extra
        app.standardOutput = FileHandle.nullDevice
        app.standardError = FileHandle.nullDevice
        try app.run()
        let ended = await waitUntil(90) { !app.isRunning }
        if !ended { app.terminate() }
        XCTAssertTrue(ended, "the self-check did not end")
        return app.terminationStatus
    }

    @MainActor func testAPlayingChannelPasses() async throws {
        let status = try await selfCheck("live")
        XCTAssertEqual(status, 0)
    }

    @MainActor func testADeadChannelFails() async throws {
        let status = try await selfCheck("dead")
        XCTAssertEqual(status, 1)
    }

    @MainActor func testADeadChannelPassesWhereNoPictureIsExpected() async throws {
        let status = try await selfCheck("dead", ["--expect-no-picture"])
        XCTAssertEqual(status, 0)
    }

    @MainActor func testAFailedFullScreenCheckFails() async throws {
        let status = try await selfCheck("live", ["--fullscreen-cycle", "0"])
        XCTAssertEqual(status, 1)
    }

    @MainActor func testAFailedGuideCycleCheckFails() async throws {
        let status = try await selfCheck("live", ["--guide-cycles", "1", "--guide-close-route", "no-such-route"])
        XCTAssertEqual(status, 1)
    }

    @MainActor func testAScreenshotThatWasNotWrittenFails() async throws {
        let status = try await selfCheck("live", ["--shot", folder.appendingPathComponent("no-folder/shot.png").path, "--shot-at", "5"])
        XCTAssertEqual(status, 1)
    }

    /// The region gate script, run for real against a stand-in that only writes down how it was started.
    func testTheGateScriptKeepsItsWindowsOffEveryScreen() throws {
        let app = folder.appendingPathComponent("stand-in")
        let log = folder.appendingPathComponent("starts.txt")
        try "#!/bin/sh\necho \"$*\" >> '\(log.path)'\n".write(to: app, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = Process()
        script.executableURL = URL(fileURLWithPath: "/bin/sh")
        script.arguments = [root.appendingPathComponent("scripts/dev/live-region-gates.sh").path, app.path, "quick"]
        // The script asks a public service for the country; this test stays on this Mac.
        script.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.path, "https_proxy": "http://127.0.0.1:1"]
        script.standardOutput = FileHandle.nullDevice
        script.standardError = FileHandle.nullDevice
        try script.run()
        script.waitUntilExit()
        let starts = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        XCTAssertEqual(starts.count, 5)
        for words in starts { XCTAssertTrue(words.contains("--offscreen") && words.contains("--muted"), words.joined(separator: " ")) }
        XCTAssertEqual(starts.filter { $0.contains("--expect-no-picture") }.count, 1, "only the provider-off gate expects no picture")
    }
}
