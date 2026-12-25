import Foundation
import Network
import XCTest
@testable import AntennaCore

/// cast-2 at the client: the Mac slept, or the TV does not come back. The TV is scripts/dev/fake-cast-receiver.py.
@MainActor
final class CastReconnectTests: XCTestCase {
    private var folder: URL!
    private var process: Process!
    private var commands: Pipe!
    private var device: CastDevice!
    private var web: NWListener!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-cast-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/dev/fake-cast-receiver.py")
        let ready = folder.appendingPathComponent("tv.json")
        process = Process()
        commands = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "--port", "0", "--log", folder.appendingPathComponent("tv.log").path,
                             "--ready-file", ready.path, "--control"]
        process.standardInput = commands
        try process.run()
        let started = await wait(20) { FileManager.default.fileExists(atPath: ready.path) }
        XCTAssertTrue(started)
        let info = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: ready)) as? [String: Any])
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: UInt16(try XCTUnwrap(info["port"] as? Int))))
        device = CastDevice(id: "tv", name: "Antenna Test TV", model: "", endpoint: .hostPort(host: "127.0.0.1", port: port))
        web = try await Self.startWeb()
    }

    override func tearDown() async throws {
        process?.terminate()
        web?.cancel()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func wait(_ seconds: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= end { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    /// Answers every request with a playlist of two segments, which is all the pretend TV checks.
    private static func startWeb() async throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "antenna.cast-test-web")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\na.ts\n#EXTINF:2,\nb.ts\n#EXT-X-ENDLIST\n"
                let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        for _ in 0..<250 where (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        return listener
    }

    private var media: CastMedia {
        CastMedia(url: URL(string: "http://127.0.0.1:\(web.port!.rawValue)/live.m3u8")!, title: "One")
    }
    private func tell(_ command: String) { commands.fileHandleForWriting.write(Data((command + "\n").utf8)) }
    private func logged(_ text: String) -> Int {
        ((try? String(contentsOf: folder.appendingPathComponent("tv.log"), encoding: .utf8)) ?? "").components(separatedBy: text).count - 1
    }

    func testMacThatSleptPicksTheCastUpAgain() async throws {
        let client = CastClient()
        var (states, errors): ([String], [String]) = ([], [])
        client.onState = { states.append($0) }
        client.onError = { errors.append($0) }
        var asleep: Duration = .zero
        client.now = { ContinuousClock.now.advanced(by: asleep) }
        try await client.cast(to: device, media: media)

        // The Mac sleeps for a minute: the first look at the clock comes 60 s late.
        asleep = .seconds(60)
        let back = await wait(15) { logged("\"client_connected\"") == 2 || !errors.isEmpty }
        XCTAssertTrue(back)
        _ = await wait(1) { false }
        XCTAssertEqual(errors, [])
        XCTAssertEqual(states, ["connecting", "playing"], "the cast goes on")
        XCTAssertEqual(logged("\"load_succeeded\""), 1, "the TV's picture is not started over")
        client.stop()
        let stopped = await wait(5) { logged("\"type\":\"STOP\"") >= 2 }
        XCTAssertTrue(stopped, "Stop reaches the TV through the new connection")
    }

    func testTVThatStaysAwayIsGivenUp() async throws {
        let client = CastClient()
        client.reconnectWindow = .seconds(3)
        var states: [String] = []
        client.onState = { states.append($0) }
        try await client.cast(to: device, media: media)
        tell("refuse on")
        tell("vanish")
        let tried = await wait(10) { logged("\"connection_refused\"") >= 2 }
        XCTAssertTrue(tried, "one refused try is not the end: \(states)")
        let ended = await wait(10) { states.last == "stopped" }
        XCTAssertTrue(ended, "\(states)")
    }

    // cast-17: the TV's player opens between the canceled channel and the next one.
    func testCanceledChannelIsNotSentToTheTV() async throws {
        let client = CastClient()
        tell("hold-launch on")
        let (first, target) = (media, device!)
        let canceled = Task { try await client.cast(to: target, media: first) }
        let opening = await wait(10) { logged("\"type\":\"LAUNCH\"") == 1 }
        XCTAssertTrue(opening)
        canceled.cancel()
        _ = await canceled.result
        tell("hold-launch off")
        _ = await wait(1) { false }
        XCTAssertEqual(logged("\"type\":\"LOAD\""), 0)
        try await client.cast(to: device, media: media)
        XCTAssertEqual(logged("\"client_connected\""), 1)
        XCTAssertEqual(logged("\"type\":\"LOAD\""), 1)
        client.stop()
    }
}
