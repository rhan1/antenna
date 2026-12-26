import Foundation
import Network
import Testing
@testable import AntennaCore

@Suite struct ProxyHTTPTransportTests {
    /// Only loopback is contacted. The fake proxy terminates CONNECT itself and serves fixture HTTP bytes.
    final class Fixture: @unchecked Sendable {
        let listener: NWListener
        let queue = DispatchQueue(label: "antenna.fixture.http")
        private let lock = NSLock()
        private var requests: [String] = []
        private var clients: [NWConnection] = []
        let reply: String
        let reject: Bool
        let redirectOnce: Bool
        var port: Int { Int(listener.port!.rawValue) }
        var calls: [String] { lock.withLock { requests } }
        init(reply: String, reject: Bool = false, redirectOnce: Bool = false) throws {
            self.reply = reply; self.reject = reject; self.redirectOnce = redirectOnce
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters, on: .any)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                lock.withLock { clients.append(connection) }
                connection.start(queue: queue); read(connection, tunnel: false)
            }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
        }
        func read(_ connection: NWConnection, tunnel: Bool, buffer: Data = Data()) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, eof, error in
                guard let self else { return }
                var bytes = buffer; if let data { bytes.append(data) }
                guard let range = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                    if !eof && error == nil { read(connection, tunnel: tunnel, buffer: bytes) }; return
                }
                let text = String(decoding: bytes[..<range.lowerBound], as: UTF8.self)
                lock.withLock { requests.append(text) }
                if !tunnel {
                    let response = reject ? "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n" : "HTTP/1.1 200 Connection Established\r\n\r\n"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                        if self.reject { connection.cancel() } else { self.read(connection, tunnel: true) }
                    })
                } else {
                    let body = redirectOnce && text.hasPrefix("GET /first")
                        ? "HTTP/1.1 302 Found\r\nLocation: http://example.com/final.ts\r\nContent-Length: 0\r\n\r\n" : reply
                    connection.send(content: Data(body.utf8), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        func stop() { listener.cancel(); lock.withLock { clients.forEach { $0.cancel() }; clients.removeAll() } }
    }
    @Test func authenticatedLoopbackHTTPIsTunneledAndChunkedPlaylistRewritten() async throws {
        let body = "#EXTM3U\n#EXTINF:2,\nsegment.ts\n"
        let chunked = "\(String(body.utf8.count, radix: 16))\r\n\(body)\r\n0\r\n\r\n"
        let fixture = try Fixture(reply: "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Type: application/vnd.apple.mpegurl\r\n\r\n" + chunked)
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: .init(host: "127.0.0.1", port: fixture.port, username: "fake-user", password: "fake-password"))
        defer { relay.stop() }
        let remote = URL(string: "http://127.0.0.1:1/blocked/playlist.m3u8")!
        let (bytes, response) = try await URLSession.shared.data(from: relay.localURL(for: remote))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: bytes, as: UTF8.self).contains(relay.localURL(for: URL(string: "http://127.0.0.1:1/blocked/segment.ts")!).absoluteString))
        #expect(fixture.calls.count == 2)
        #expect(fixture.calls.first?.hasPrefix("CONNECT 127.0.0.1:1 HTTP/1.1") == true)
        let token = Data("fake-user:fake-password".utf8).base64EncodedString()
        #expect(fixture.calls.first?.contains("Proxy-Authorization: Basic " + token) == true)
        #expect(fixture.calls.last?.contains("Proxy-Authorization") == false)
        #expect(relay.stats.bytesRelayed == body.utf8.count)
    }
    /// How one request through `port` ends, or nil when it is still open after five seconds.
    private func outcome(port: Int, from localPort: NWEndpoint.Port? = nil) async -> String? {
        await withCheckedContinuation { result in
            let queue = DispatchQueue(label: "antenna.test-transport")
            nonisolated(unsafe) var body = Data(), ended = false
            func end(_ text: String?) { if !ended { ended = true; result.resume(returning: text) } }
            let transport = ProxyHTTPTransport(config: .init(host: "127.0.0.1", port: port),
                request: URLRequest(url: URL(string: "http://example.com/a.ts")!), queue: queue, response: { _ in }, data: { body += $0 },
                authenticationFailure: {}, completion: { end($0.map { _ in "failed" } ?? String(decoding: body, as: UTF8.self)) })
            transport.localPort = localPort
            transport.start()
            queue.asyncAfter(deadline: .now() + 5) { end(nil); transport.cancel() }
        }
    }
    @Test func aLocalPortThatIsTakenDoesNotHoldUpTheStream() async throws {
        let fixture = try Fixture(reply: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npass"), other = try Fixture(reply: "")
        defer { fixture.stop(); other.stop() }
        let taken = try #require(other.listener.port)
        #expect(await outcome(port: fixture.port, from: taken) == "pass")
    }
    @Test func aRegionServerThatRefusesTheConnectionFailsAtOnce() async throws {
        let fixture = try Fixture(reply: "")
        let port = fixture.port
        fixture.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await outcome(port: port) == "failed")
    }
    @Test func rejectedAuthenticationFailsWithoutDirectFallbackOrRecovery() async throws {
        let fixture = try Fixture(reply: "", reject: true)
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: .init(host: "127.0.0.1", port: fixture.port, username: "fake-user", password: "fake-wrong"))
        defer { relay.stop() }
        let (_, response) = try await URLSession.shared.data(from: relay.localURL(for: URL(string: "http://example.com/blocked.m3u8")!))
        #expect((response as? HTTPURLResponse)?.statusCode == 502)
        #expect(relay.stats.authenticationFailed)
        #expect(fixture.calls.count == 1)
        #expect(!relay.recoverPlayback(after: NSError(domain: "CoreMediaErrorDomain", code: -12865)))
    }
    @Test func redirectsStayInTheProxyAndUseTheFinalURL() async throws {
        let fixture = try Fixture(reply: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npass", redirectOnce: true)
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: .init(host: "127.0.0.1", port: fixture.port))
        defer { relay.stop() }
        let (bytes, response) = try await URLSession.shared.data(from: relay.localURL(for: URL(string: "http://example.com/first.ts")!))
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(bytes == Data("pass".utf8))
        #expect(fixture.calls.count == 4)
        #expect(fixture.calls.last?.hasPrefix("GET /final.ts") == true)
        #expect(relay.stats.requests == 2)
    }
    @Test func contentLengthRangeAndHeadRemainIntact() async throws {
        let fixture = try Fixture(reply: "HTTP/1.1 206 Partial Content\r\nContent-Length: 4\r\nContent-Range: bytes 2-5/8\r\n\r\ncdef")
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: .init(host: "127.0.0.1", port: fixture.port))
        defer { relay.stop() }
        let url = relay.localURL(for: URL(string: "http://example.com/segment.ts")!)
        var request = URLRequest(url: url); request.setValue("bytes=2-5", forHTTPHeaderField: "Range")
        let (bytes, response) = try await URLSession.shared.data(for: request)
        #expect(bytes == Data("cdef".utf8))
        #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") == "bytes 2-5/8")
        #expect(fixture.calls.last?.contains("Range: bytes=2-5") == true)
        request.httpMethod = "HEAD"
        let (head, _) = try await URLSession.shared.data(for: request)
        #expect(head.isEmpty)
        #expect(fixture.calls.last?.hasPrefix("HEAD /segment.ts") == true)
    }
}
