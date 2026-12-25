import Foundation
import Network
import Testing
@testable import AntennaCore

@Suite struct CastRelayTests {
    /// Loopback-only HTTP fixture serving a tiny HLS playlist and segments.
    /// Listeners start only when a test executes.
    private final class LoopbackHLSFixture: @unchecked Sendable {
        struct Response: Sendable {
            let contentType: String
            let body: Data
        }

        private final class StartBox: @unchecked Sendable {
            private let signal = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var result: Result<Void, Error>?

            func resolve(_ result: Result<Void, Error>) {
                lock.withLock {
                    guard self.result == nil else { return }
                    self.result = result
                    signal.signal()
                }
            }

            func wait() throws {
                guard signal.wait(timeout: .now() + 5) == .success,
                      let result = lock.withLock({ result }) else { throw URLError(.timedOut) }
                try result.get()
            }
        }

        let listener: NWListener
        let queue = DispatchQueue(label: "antenna.fixture.hls")
        private let routes: [String: Response]
        private let lock = NSLock()
        private var clients: [NWConnection] = []
        private var requests: [String] = []
        private var heads: [String] = []
        private var boundPort: UInt16 = 0

        var port: UInt16 { boundPort }
        var requestedPaths: [String] { lock.withLock { requests } }
        var receivedHeads: [String] { lock.withLock { heads } }

        init(routes: [String: Response]) throws {
            self.routes = routes
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters, on: .any)

            let box = StartBox()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: box.resolve(.success(()))
                case .failed(let error), .waiting(let error): box.resolve(.failure(error))
                case .cancelled: box.resolve(.failure(URLError(.cancelled)))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                self.lock.withLock { self.clients.append(connection) }
                connection.start(queue: self.queue)
                self.read(connection, buffer: Data())
            }
            listener.start(queue: queue)
            do {
                try box.wait()
                guard let port = listener.port?.rawValue, port != 0 else {
                    throw URLError(.cannotConnectToHost)
                }
                boundPort = port
            } catch {
                listener.cancel()
                throw error
            }
        }

        func url(for path: String) -> URL {
            URL(string: "http://127.0.0.1:\(boundPort)\(path)")!
        }

        private func read(_ connection: NWConnection, buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
                guard let self else { connection.cancel(); return }
                var bytes = buffer
                if let data { bytes.append(data) }
                guard let range = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                    if !isComplete && error == nil && bytes.count <= 65_536 {
                        self.read(connection, buffer: bytes)
                    } else {
                        connection.cancel()
                    }
                    return
                }
                let head = String(decoding: bytes[..<range.lowerBound], as: UTF8.self)
                let requestLine = head.components(separatedBy: "\r\n").first ?? ""
                let parts = requestLine.split(separator: " ")
                let method = parts.count >= 1 ? String(parts[0]).uppercased() : "GET"
                let target = parts.count >= 2 ? String(parts[1]) : "/"
                let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
                self.lock.withLock { self.requests.append(path); self.heads.append(head) }

                let payload: Data
                if let route = self.routes[path] {
                    let headers = "HTTP/1.1 200 OK\r\nContent-Type: \(route.contentType)\r\nContent-Length: \(route.body.count)\r\nConnection: close\r\n\r\n"
                    payload = method == "HEAD" ? Data(headers.utf8) : Data(headers.utf8) + route.body
                } else {
                    let body = Data("not found".utf8)
                    let headers = "HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    payload = method == "HEAD" ? Data(headers.utf8) : Data(headers.utf8) + body
                }
                connection.send(content: payload, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        func stop() {
            listener.cancel()
            let active = lock.withLock { () -> [NWConnection] in
                let copy = clients
                clients.removeAll()
                return copy
            }
            for client in active { client.cancel() }
        }
    }

    private func makeBoundedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }

    private func statusAndBody(from url: URL, using session: URLSession) async throws -> (Int, Data) {
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        let (data, response) = try await session.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        return (http.statusCode, data)
    }

    private func statusCode(from url: URL, using session: URLSession) async throws -> Int {
        try await statusAndBody(from: url, using: session).0
    }

    private func flipFirstChar(_ value: String) -> String {
        guard let first = value.first else { return "a" }
        let replacement = first == "a" ? "b" : "a"
        return replacement + String(value.dropFirst())
    }

    private func makeDefaultRoutes() -> [String: LoopbackHLSFixture.Response] {
        let playlist = """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-TARGETDURATION:2
        #EXTINF:2.0,
        seg0.ts
        #EXTINF:2.0,
        seg1.ts
        #EXT-X-ENDLIST
        """
        return [
            "/live/playlist.m3u8": .init(contentType: "application/vnd.apple.mpegurl", body: Data(playlist.utf8)),
            "/live/seg0.ts": .init(contentType: "video/mp2t", body: Data("segment-0-payload".utf8)),
            "/live/seg1.ts": .init(contentType: "video/mp2t", body: Data("segment-1-payload".utf8)),
            "/live/unlisted.ts": .init(contentType: "video/mp2t", body: Data("unlisted-payload!".utf8)),
        ]
    }

    @Test func pureLANTokenCheckerRequiresExactFirstSegment() {
        let token = String(repeating: "0123456789abcdef", count: 2)

        // Green: exact first path segment followed by a slash.
        #expect(ProxyRelay.hasValidLANToken(in: "/\(token)/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(ProxyRelay.hasValidLANToken(in: "/\(token)/", expectedToken: token))

        // Red: missing token, missing slashes, empty inputs, or wrong segment position.
        #expect(!ProxyRelay.hasValidLANToken(in: "", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "\(token)/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(token)", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "//\(token)/sig", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/other/\(token)/sig", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "//sig", expectedToken: ""))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(token)/sig", expectedToken: ""))

        // Red: prefix/extension and truncation attacks must never match.
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(token)0/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/0\(token)/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(String(token.dropLast()))/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(String(token.dropFirst()))/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(String(token.prefix(16)))/sig/r/encoded/s.m3u8", expectedToken: token))

        // Red: same-length mismatches (start, middle, end) and case differences.
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(flipFirstChar(token))/sig/r/encoded/s.m3u8", expectedToken: token))
        var midChars = Array(token)
        midChars[15] = "0"
        let midMismatch = String(midChars)
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(midMismatch)/sig/r/encoded/s.m3u8", expectedToken: token))
        let endMismatch = String(token.dropLast()) + "0"
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(endMismatch)/sig/r/encoded/s.m3u8", expectedToken: token))
        #expect(!ProxyRelay.hasValidLANToken(in: "/\(token.uppercased())/sig/r/encoded/s.m3u8", expectedToken: token))
    }

    @Test func lanCastURLRequiresValidTokenAndSignatureAndRewritesHLSChildren() async throws {
        let fixture = try LoopbackHLSFixture(routes: makeDefaultRoutes())
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        defer { relay.endCasting() }
        let session = makeBoundedSession()
        defer { session.invalidateAndCancel() }

        let fixtureURL = fixture.url(for: "/live/playlist.m3u8")
        let castURL = try relay.startCasting(for: fixtureURL, ipv4: "127.0.0.1")
        #expect(relay.isCasting)
        #expect(castURL.host == "127.0.0.1")

        let castPort = try #require(castURL.port)
        let parts = castURL.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        #expect(parts.count == 5)
        let token = parts[0]
        let signature = parts[1]
        #expect(parts[2] == "r")
        let relaySuffix = "/" + parts.dropFirst(2).joined(separator: "/")

        // Red: missing token returns 404.
        let noTokenURL = URL(string: "http://127.0.0.1:\(castPort)\(relaySuffix)")!
        let noTokenStatus = try await statusCode(from: noTokenURL, using: session)
        #expect(noTokenStatus == 404)
        print("RED LAN relay: GET \(noTokenURL.absoluteString) -> \(noTokenStatus)")
        let rootURL = URL(string: "http://127.0.0.1:\(castPort)/")!
        let rootStatus = try await statusCode(from: rootURL, using: session)
        #expect(rootStatus == 404)
        let sigWithoutTokenURL = URL(string: "http://127.0.0.1:\(castPort)/\(signature)\(relaySuffix)")!
        let sigWithoutTokenStatus = try await statusCode(from: sigWithoutTokenURL, using: session)
        #expect(sigWithoutTokenStatus == 404)

        // Red: wrong, truncated, or extended token returns 404.
        let wrongTokenURL = URL(string: "http://127.0.0.1:\(castPort)/\(flipFirstChar(token))/\(signature)\(relaySuffix)")!
        let wrongTokenStatus = try await statusCode(from: wrongTokenURL, using: session)
        #expect(wrongTokenStatus == 404)
        let truncatedTokenURL = URL(string: "http://127.0.0.1:\(castPort)/\(String(token.dropLast()))/\(signature)\(relaySuffix)")!
        let truncatedTokenStatus = try await statusCode(from: truncatedTokenURL, using: session)
        #expect(truncatedTokenStatus == 404)
        let extendedTokenURL = URL(string: "http://127.0.0.1:\(castPort)/\(token)0/\(signature)\(relaySuffix)")!
        let extendedTokenStatus = try await statusCode(from: extendedTokenURL, using: session)
        #expect(extendedTokenStatus == 404)

        // Red: bad signature or signature reused for a different URL returns 404.
        let badSigURL = URL(string: "http://127.0.0.1:\(castPort)/\(token)/\(flipFirstChar(signature))\(relaySuffix)")!
        let badSigStatus = try await statusCode(from: badSigURL, using: session)
        #expect(badSigStatus == 404)
        let unlistedPath = ProxyRelay.relayPath(for: fixture.url(for: "/live/unlisted.ts"))
        let forgedTargetURL = URL(string: "http://127.0.0.1:\(castPort)/\(token)/\(signature)\(unlistedPath)")!
        let forgedTargetStatus = try await statusCode(from: forgedTargetURL, using: session)
        #expect(forgedTargetStatus == 404)
        #expect(fixture.requestedPaths.isEmpty)

        // Green: generated cast URL returns 200 and rewritten HLS children preserve token and valid signatures.
        let (playlistStatus, playlistData) = try await statusAndBody(from: castURL, using: session)
        #expect(playlistStatus == 200)
        print("GREEN LAN relay: GET \(castURL.absoluteString) -> \(playlistStatus)")
        let playlistText = String(decoding: playlistData, as: UTF8.self)
        #expect(playlistText.hasPrefix("#EXTM3U"))

        let childLines = playlistText
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        #expect(childLines.count == 2)

        let expectedSegments = [
            Data("segment-0-payload".utf8),
            Data("segment-1-payload".utf8),
        ]
        for (line, expectedBody) in zip(childLines, expectedSegments) {
            let childURL = try #require(URL(string: line))
            #expect(childURL.host == "127.0.0.1")
            #expect(childURL.port == castPort)
            let childParts = childURL.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            #expect(childParts.count == 5)
            #expect(childParts[0] == token)
            #expect(!childParts[1].isEmpty)
            #expect(childParts[1] != signature)
            #expect(childParts[2] == "r")
            #expect(childParts[4] == "s.ts")

            let (segStatus, segBody) = try await statusAndBody(from: childURL, using: session)
            #expect(segStatus == 200)
            #expect(segBody == expectedBody)
            print("GREEN LAN segment: GET \(childURL.absoluteString) -> \(segStatus); body matches fixture")

            let badChildSuffix = "/" + childParts.dropFirst(2).joined(separator: "/")
            let badChildURL = URL(string: "http://127.0.0.1:\(castPort)/\(token)/\(flipFirstChar(childParts[1]))\(badChildSuffix)")!
            let badChildStatus = try await statusCode(from: badChildURL, using: session)
            #expect(badChildStatus == 404)
        }
    }

    @Test func endCastingClosesListenerAndClearsIsCasting() async throws {
        let fixture = try LoopbackHLSFixture(routes: makeDefaultRoutes())
        defer { fixture.stop() }
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        defer { relay.endCasting() }
        let session = makeBoundedSession()
        defer { session.invalidateAndCancel() }

        #expect(!relay.isCasting)
        let castURL = try relay.startCasting(for: fixture.url(for: "/live/playlist.m3u8"), ipv4: "127.0.0.1")
        #expect(relay.isCasting)

        let (activeStatus, _) = try await statusAndBody(from: castURL, using: session)
        #expect(activeStatus == 200)

        #expect(relay.endCasting())
        #expect(!relay.isCasting)
        #expect(!relay.endCasting())
        #expect(!relay.isCasting)

        let postCloseSession = makeBoundedSession()
        defer { postCloseSession.invalidateAndCancel() }
        var closedRequest = URLRequest(url: castURL)
        closedRequest.timeoutInterval = 3
        do {
            _ = try await postCloseSession.data(for: closedRequest)
            Issue.record("Expected cast listener to reject connections after endCasting()")
        } catch {
            // Connection refused / network failure expected after listener closes.
        }
    }

    // cast-5
    @Test func regionRouterCastViaMacRelaysWithoutProxyAndForwardsHeaders() async throws {
        let fixture = try LoopbackHLSFixture(routes: makeDefaultRoutes())
        defer { fixture.stop() }
        let router = RegionRouter(provider: nil, lanIPv4: "127.0.0.1")
        defer { router.stop() }
        let session = makeBoundedSession()
        defer { session.invalidateAndCancel() }

        let stream = StreamSource(url: fixture.url(for: "/live/playlist.m3u8"),
                                  userAgent: "MacRelayTest/1.0", referrer: "https://ref.example/")
        let result = await router.castViaMac(for: stream)
        #expect(result.route.failure == nil)
        #expect(result.route.route == .direct)
        #expect(result.url.host == "127.0.0.1")
        #expect(result.url != stream.url)

        var req = URLRequest(url: result.url)
        req.timeoutInterval = 5
        let (data, response) = try await session.data(for: req)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)
        #expect(http.value(forHTTPHeaderField: "Access-Control-Allow-Origin") == "*")
        #expect(String(decoding: data, as: UTF8.self).hasPrefix("#EXTM3U"))
        let head = try #require(fixture.receivedHeads.first)
        #expect(head.contains("User-Agent: MacRelayTest/1.0"))
        #expect(head.contains("Referer: https://ref.example/"))

        router.endCasting()
        var closedReq = URLRequest(url: result.url)
        closedReq.timeoutInterval = 3
        do {
            _ = try await session.data(for: closedReq)
            Issue.record("Expected LAN relay to close after endCasting()")
        } catch {}
    }
}
