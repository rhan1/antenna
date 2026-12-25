import Foundation
import Network
import Testing
@testable import AntennaCore

/// A SOCKS5 proxy on 127.0.0.1 that answers the tunnelled HTTP requests itself; nothing else is contacted.
final class FakeSOCKS: @unchecked Sendable {
    enum Behavior { case works, refuses, silent }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "antenna.fixture.socks")
    private let lock = NSLock()
    private let login: (String, String)?
    private let behavior: Behavior
    private var clients: [NWConnection] = []
    private var _targets: [String] = [], _paths: [String] = [], _users: [String] = [], _greetings = 0, _tls = 0
    var port: Int { Int(listener.port!.rawValue) }
    /// "name:port" of each CONNECT that named a host, "address-type-N" otherwise.
    var targets: [String] { lock.withLock { _targets } }
    var paths: [String] { lock.withLock { _paths } }
    var users: [String] { lock.withLock { _users } }
    var greetings: Int { lock.withLock { _greetings } }
    /// Tunnels in which the client went on with TLS.
    var tlsHellos: Int { lock.withLock { _tls } }

    init(login: (String, String)? = nil, behavior: Behavior = .works) throws {
        self.login = login; self.behavior = behavior
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters, on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in if case .ready = state { ready.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            lock.withLock { clients.append(connection) }
            connection.start(queue: queue); greet(connection)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.timedOut) }
    }
    func stop() { listener.cancel(); lock.withLock { clients.forEach { $0.cancel() }; clients.removeAll() } }

    private func read(_ c: NWConnection, _ count: Int, _ then: @escaping @Sendable ([UInt8]) -> Void) {
        guard count > 0 else { return then([]) }
        c.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
            guard let data, data.count == count else { c.cancel(); return }
            then([UInt8](data))
        }
    }
    private func send(_ c: NWConnection, _ bytes: [UInt8], close: Bool = false) {
        c.send(content: Data(bytes), completion: .contentProcessed { _ in if close { c.cancel() } })
    }
    private func greet(_ c: NWConnection) {
        read(c, 2) { [self] head in
            guard head[0] == 5 else { c.cancel(); return }
            read(c, Int(head[1])) { [self] methods in
                lock.withLock { _greetings += 1 }
                if behavior == .silent { return }
                if login != nil {
                    guard methods.contains(2) else { send(c, [5, 0xFF], close: true); return }
                    send(c, [5, 2]); authenticate(c)
                } else { send(c, [5, 0]); connect(c) }
            }
        }
    }
    private func authenticate(_ c: NWConnection) {
        read(c, 2) { [self] head in
            read(c, Int(head[1])) { [self] user in
                read(c, 1) { [self] length in
                    read(c, Int(length[0])) { [self] password in
                        let name = String(decoding: user, as: UTF8.self)
                        guard name == login!.0, String(decoding: password, as: UTF8.self) == login!.1 else { send(c, [1, 1], close: true); return }
                        lock.withLock { _users.append(name) }
                        send(c, [1, 0]); connect(c)
                    }
                }
            }
        }
    }
    private func connect(_ c: NWConnection) {
        read(c, 4) { [self] head in
            guard head[3] == 3 else { lock.withLock { _targets.append("address-type-\(head[3])") }; c.cancel(); return }
            read(c, 1) { [self] length in
                read(c, Int(length[0]) + 2) { [self] rest in
                    let port = Int(rest[rest.count - 2]) << 8 | Int(rest[rest.count - 1])
                    lock.withLock { _targets.append("\(String(decoding: rest.dropLast(2), as: UTF8.self)):\(port)") }
                    if behavior == .refuses { send(c, [5, 5, 0, 1, 0, 0, 0, 0, 0, 0], close: true); return }
                    send(c, [5, 0, 0, 1, 0, 0, 0, 0, 0, 0]); serve(c, Data())
                }
            }
        }
    }
    private func serve(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, eof, error in
            guard let self else { return }
            let bytes = buffer + (data ?? Data())
            if bytes.first == 0x16 { lock.withLock { _tls += 1 }; c.cancel(); return }
            guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else {
                if !eof && error == nil { serve(c, bytes) }; return
            }
            let path = String(decoding: bytes[..<end.lowerBound], as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            lock.withLock { _paths.append(path) }
            let body = path.hasSuffix(".m3u8") ? "#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin\"\n#EXTINF:2,\nsegment.ts\n" : "data:" + path
            let type = path.hasSuffix(".m3u8") ? "application/vnd.apple.mpegurl" : "video/mp2t"
            send(c, [UInt8]("HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8), close: true)
        }
    }
}

/// Custom proxy rows through the app's own settings store, provider, router and relay. No NordVPN data exists here.
@MainActor @Suite struct ProxyRelaySOCKSTests {
    private final class Lookups: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func ask() -> String { lock.withLock { count += 1; return "US" } }
        var asked: Int { lock.withLock { count } }
    }
    private let lookups = Lookups()
    private let channel = Channel(id: "bbc", name: "Test bbc", country: "GB", streams: [])
    private let playlist = StreamSource(url: URL(string: "http://stream.invalid/live/index.m3u8")!)

    private func router(_ port: Int, scheme: String = "socks5", country: String = "GB",
                        login: (String, String)? = nil, lan: String? = nil) throws -> RegionRouter {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-socks-\(UUID().uuidString)")
        let store = try RegionSettingsStore(dataDirectory: folder)
        if let login { try store.credentialStore.save(key: country, username: login.0, password: login.1) }
        try store.save(.init(provider: .custom, routing: .init(defaultMode: .always),
            customRows: [.init(country: country, host: "127.0.0.1", port: port, scheme: scheme, usesCredentials: login != nil)]))
        let lookups = lookups
        return RegionRouter(provider: try store.makeProvider(), country: CurrentCountryProvider(fetcher: { lookups.ask() }),
                            settings: store.routingSettings, lanIPv4: lan)
    }

    private func get(_ url: URL, timeout: TimeInterval = 20) async throws -> (Int, String) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: timeout))
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    private func playlistSegmentAndKeyGoThrough(_ login: (String, String)?) async throws {
        let proxy = try FakeSOCKS(login: login)
        defer { proxy.stop() }
        let router = try router(proxy.port, login: login)
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        #expect(result.route.failure == nil)
        #expect(result.url.host == "127.0.0.1")
        let (status, text) = try await get(result.url)
        #expect(status == 200)
        let lines = text.split(separator: "\n")
        let segment = try #require(lines.last.flatMap { URL(string: String($0)) })
        let key = try #require(text.split(separator: "\"").dropFirst().first.flatMap { URL(string: String($0)) })
        #expect(try await get(segment).1 == "data:/live/segment.ts")
        #expect(try await get(key).1 == "data:/live/key.bin")
        #expect(proxy.paths == ["/live/index.m3u8", "/live/segment.ts", "/live/key.bin"])
        #expect(proxy.targets == Array(repeating: "stream.invalid:80", count: 3))
        #expect(proxy.users == Array(repeating: "user-example", count: login == nil ? 0 : 3))
        #expect(router.relayStats?.authenticationFailed == false)
    }

    @Test func socksWithoutLogin() async throws { try await playlistSegmentAndKeyGoThrough(nil) }
    @Test func socksWithLogin() async throws { try await playlistSegmentAndKeyGoThrough(("user-example", "pass-example")) }

    @Test func socksWrongLogin() async throws {
        let proxy = try FakeSOCKS(login: ("user-example", "pass-example"))
        defer { proxy.stop() }
        let router = try router(proxy.port, login: ("user-example", "wrong"))
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        #expect(result.route.failure == nil)
        #expect(try await get(result.url).0 == 502)
        #expect(router.relayStats?.authenticationFailed == true)
        #expect(proxy.targets.isEmpty)
    }

    @Test func socksLoginWantedButNoneSaved() async throws {
        let proxy = try FakeSOCKS(login: ("user-example", "pass-example"))
        defer { proxy.stop() }
        let router = try router(proxy.port)
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        #expect(try await get(result.url).0 == 502)
        #expect(router.relayStats?.authenticationFailed == true)
    }

    @Test func socksRefused() async throws {
        let proxy = try FakeSOCKS(behavior: .refuses)
        defer { proxy.stop() }
        let router = try router(proxy.port)
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        #expect(try await get(result.url).0 == 502)
        #expect(router.relayStats?.authenticationFailed == false)
        #expect(router.relayStats?.lastStatus == nil, "no answer from the channel's server")
    }

    @Test func socksSilent() async throws {
        let proxy = try FakeSOCKS(behavior: .silent)
        defer { proxy.stop() }
        let router = try router(proxy.port)
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        await #expect(throws: URLError.self) { _ = try await self.get(result.url, timeout: 2) }
        #expect(proxy.greetings == 1)
        #expect(proxy.paths.isEmpty)
    }

    private func secureStreamGoesThrough(_ login: (String, String)?) async throws {
        let proxy = try FakeSOCKS(login: login)
        defer { proxy.stop() }
        let router = try router(proxy.port, login: login)
        defer { router.stop() }
        let stream = StreamSource(url: URL(string: "https://secure.invalid/live/index.m3u8")!)
        let result = await router.playableURL(for: stream, channel: channel)
        #expect(try await get(result.url).0 == 502)   // the fake speaks no TLS
        #expect(proxy.targets.first == "secure.invalid:443")
        #expect(proxy.tlsHellos >= 1)
        #expect(proxy.users.first == login?.0)
    }

    @Test func httpsStreamThroughSOCKSWithoutLogin() async throws { try await secureStreamGoesThrough(nil) }
    @Test func httpsStreamThroughSOCKSWithLogin() async throws { try await secureStreamGoesThrough(("user-example", "pass-example")) }

    @Test func httpsStreamThroughSOCKSWrongLogin() async throws {
        let proxy = try FakeSOCKS(login: ("user-example", "pass-example"))
        defer { proxy.stop() }
        let router = try router(proxy.port, login: ("user-example", "wrong"))
        defer { router.stop() }
        let stream = StreamSource(url: URL(string: "https://secure.invalid/live/index.m3u8")!)
        let result = await router.playableURL(for: stream, channel: channel)
        #expect(try await get(result.url).0 == 502)
        #expect(router.relayStats?.authenticationFailed == true)
        #expect(proxy.targets.isEmpty)
    }

    @Test func theTestOfASOCKSRowTellsTheTruth() async throws {
        let open = try FakeSOCKS(), locked = try FakeSOCKS(login: ("user-example", "pass-example")), silent = try FakeSOCKS(behavior: .silent)
        defer { open.stop(); locked.stop(); silent.stop() }
        func works(_ port: Int, _ password: String? = nil) async -> Bool {
            await ProxyConfig(host: "127.0.0.1", port: port, username: password.map { _ in "user-example" }, password: password, scheme: .socks5)
                .acceptsSOCKS5Client(timeout: 1)
        }
        #expect(await works(open.port))
        #expect(await works(locked.port, "pass-example"))
        #expect(await works(locked.port, "wrong") == false)
        #expect(await works(locked.port) == false)
        #expect(await works(silent.port) == false)
        #expect(await works(1) == false)
    }

    private func httpProxyRow(_ login: (String, String)?) async throws {
        let proxy = try ProxyHTTPTransportTests.Fixture(reply: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npass")
        defer { proxy.stop() }
        let router = try router(proxy.port, scheme: "http", login: login)
        defer { router.stop() }
        let result = await router.playableURL(for: StreamSource(url: URL(string: "http://stream.invalid/s.ts")!), channel: channel)
        #expect(try await get(result.url).1 == "pass")
        #expect(proxy.calls.first?.hasPrefix("CONNECT stream.invalid:80 ") == true)
        #expect(proxy.calls.first?.contains("Proxy-Authorization") == (login != nil))
    }

    @Test func httpRowWithoutLogin() async throws { try await httpProxyRow(nil) }
    @Test func httpRowWithLogin() async throws { try await httpProxyRow(("user-example", "pass-example")) }

    /// Only up to the TLS greeting: the Mac has no way to trust a test certificate here.
    private func httpsProxyRow(_ login: (String, String)?) async throws {
        let proxy = try FakeSOCKS()   // any server that records what the client says first
        defer { proxy.stop() }
        let router = try router(proxy.port, scheme: "https", login: login)
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel)
        #expect(result.route.failure == nil)
        await #expect(throws: Never.self) { _ = try? await self.get(result.url, timeout: 2) }
        #expect(proxy.greetings == 0, "TLS to the proxy comes first, not SOCKS or plain HTTP")
    }

    @Test func httpsRowWithoutLogin() async throws { try await httpsProxyRow(nil) }
    @Test func httpsRowWithLogin() async throws { try await httpsProxyRow(("user-example", "pass-example")) }

    @Test func countryWithoutARowIsTriedFromHere() async throws {
        let router = try router(1, scheme: "http", country: "FR")
        defer { router.stop() }
        let result = await router.playableURL(for: playlist, channel: channel, directFailureStatus: 403)
        #expect(result.route.route == .direct)
        #expect(result.route.failure == nil)
        #expect(result.url == playlist.url)
        #expect(!router.relayIsRunning)
        #expect(lookups.asked == 0)
    }

    private func castGoesThrough(_ scheme: String) async throws {
        let socks = try FakeSOCKS()
        let http = try ProxyHTTPTransportTests.Fixture(reply: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\npass")
        defer { socks.stop(); http.stop() }
        let router = try router(scheme == "socks5" ? socks.port : http.port, scheme: scheme, lan: "127.0.0.1")
        defer { router.stop() }
        let result = await router.playableURL(for: StreamSource(url: URL(string: "http://stream.invalid/s.ts")!),
                                              channel: channel, forCasting: true)
        #expect(result.route.failure == nil)
        #expect(result.url.port != nil)
        #expect(try await get(result.url).1 == (scheme == "socks5" ? "data:/s.ts" : "pass"))
    }

    @Test func castingThroughAnHTTPRow() async throws { try await castGoesThrough("http") }
    @Test func castingThroughASOCKSRow() async throws { try await castGoesThrough("socks5") }

    @Test func savedSettingsFromBeforeStillLoad() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("antenna-socks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = #"{"command":{"connect":"","restore":"","timeout":20},"customRows":[{"country":"GB","host":"uk.proxy.example.com","id":"6F1C9C3A-0000-4000-8000-000000000001","port":8443,"scheme":"https","usesCredentials":false},{"country":"US","host":"proxy.example.com","id":"6F1C9C3A-0000-4000-8000-000000000002","port":8080,"scheme":"http","usesCredentials":true}],"provider":"custom","routing":{"activeProviderID":"custom","channelOverrides":{},"defaultMode":"whenBlocked"}}"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("region-settings.json"))
        let store = try RegionSettingsStore(dataDirectory: folder)
        #expect(store.configuration.customRows.map(\.scheme) == ["https", "http"])
        #expect(try store.makeProvider() != nil)
    }
}
