@testable import AntennaCore
import XCTest

/// Runs a small program that carries the app's own Info.plist, because macOS decides from it which addresses may open.
@MainActor
final class NetworkPermissionTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-permission-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func run(_ tool: String, _ arguments: [String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = folder.appendingPathComponent("output-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        process.standardOutput = try FileHandle(forWritingTo: output)
        try process.run()
        let ended = await waitUntil(90) { !process.isRunning }
        if !ended { process.terminate() }
        XCTAssertTrue(ended && process.terminationStatus == 0, "\(tool) did not finish")
        return try String(contentsOf: output, encoding: .utf8)
    }

    /// The answer to a GET of each address: an HTTP status, or a URL error code.
    private func answers(_ urls: [URL]) async throws -> [String] {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../scripts/build.sh").standardizedFileURL
        let text = try String(contentsOf: script, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "<<PLIST\n")), end = try XCTUnwrap(text.range(of: "\nPLIST\n"))
        let contents = folder.appendingPathComponent("Antenna.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try text[start.upperBound..<end.lowerBound].replacingOccurrences(of: "$version", with: "1.0")
            .replacingOccurrences(of: "io.github.rhan1.antenna", with: "io.github.rhan1.antenna.permission-test")
            .write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        let source = folder.appendingPathComponent("main.swift")
        try """
        import Foundation
        let session = URLSession(configuration: .ephemeral)
        for address in CommandLine.arguments.dropFirst() {
            let done = DispatchSemaphore(value: 0)
            session.dataTask(with: URLRequest(url: URL(string: address)!, timeoutInterval: 10)) { _, response, error in
                print((response as? HTTPURLResponse)?.statusCode ?? (error as NSError?)?.code ?? 0)
                done.signal()
            }.resume()
            done.wait()
        }
        """.write(to: source, atomically: true, encoding: .utf8)
        let program = contents.appendingPathComponent("MacOS/Antenna")
        _ = try await run("/usr/bin/xcrun", ["swiftc", source.path, "-o", program.path])
        return try await run(program.path, urls.map(\.absoluteString)).split(separator: "\n").map(String.init)
    }

    // playback-1
    func testPlainWebAddressesAndTheCastRelayMayOpen() async throws {
        let server = try await LoopbackHLS.start()
        defer { server.stop() }
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        let cast = try relay.startCasting(for: server.url("news"), ipv4: "127.0.0.1")
        // The first host does not exist: macOS either refuses the address (-1022) or looks for the host.
        let result = try await answers([URL(string: "http://antenna-test.invalid/live.m3u8")!, cast])
        XCTAssertEqual(result.count, 2)
        XCTAssertNotEqual(result.first, "\(URLError.Code.appTransportSecurityRequiresSecureConnection.rawValue)",
                          "macOS refuses plain http:// channels")
        XCTAssertEqual(result.last, "200", "the cast relay must stay reachable")
    }
}
