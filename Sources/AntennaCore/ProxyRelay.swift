import Foundation
import Network

/// An upstream HTTP, HTTPS or SOCKS5 proxy that the relay sends its downloads through.
public struct ProxyConfig: Sendable, Equatable {
    public enum Scheme: String, Sendable { case http, https, socks5 }
    public var host: String
    public var port: Int
    public var username: String?
    public var password: String?
    /// `https` means the connection TO the proxy is TLS-wrapped; `http` means plain.
    public var scheme: Scheme

    public init(host: String, port: Int, username: String? = nil, password: String? = nil, scheme: Scheme = .http) {
        self.host = host; self.port = port; self.username = username; self.password = password; self.scheme = scheme
    }

    /// Parses `http://host:port` or `https://host:port`.
    public init?(urlString: String, username: String? = nil, password: String? = nil) {
        guard let u = URL(string: urlString), let h = u.host, let s = Scheme(rawValue: (u.scheme ?? "http").lowercased()) else { return nil }
        self.init(host: h, port: u.port ?? (s == .https ? 443 : 8080), username: username, password: password, scheme: s)
    }
}

public struct ProxyRelayStats: Sendable, Equatable {
    public var requests = 0
    public var bytesRelayed = 0
    public var playbackRecoveries = 0
    public var authenticationFailed = false
    /// The latest answer of a stream server on the current route.
    public var lastStatus: Int?
    public var upstreamHosts: [String] = []
    public var errors: [String] = []
}

/// A loopback HTTP relay with an additional token-protected listener during routed casts.
public final class ProxyRelay: @unchecked Sendable {
    public var config: ProxyConfig? { lock.lock(); defer { lock.unlock() }; return _config }
    public var headers: [String: String] { lock.lock(); defer { lock.unlock() }; return _headers }
    public private(set) var port: UInt16 = 0

    private let listener: NWListener
    private let queue = DispatchQueue(label: "antenna.proxyrelay")
    // Listener and client state use the relay queue so closing a cast serializes with request handling.
    private var lan: ProxyRelayLAN?
    private var clients: [ObjectIdentifier: (connection: NWConnection, isLAN: Bool)] = [:]
    private var stopped = false
    private let lock = NSLock()
    private var _stats = ProxyRelayStats()
    private var hostSet = Set<String>()
    private var _config: ProxyConfig?
    private var _headers: [String: String]
    private var _session: URLSession
    private var recoveryUsed = false
    var session: URLSession { lock.lock(); defer { lock.unlock() }; return _session }
    let delegateQueue: OperationQueue

    public var stats: ProxyRelayStats { lock.lock(); defer { lock.unlock() }; return _stats }

    /// - Parameter headers: sent upstream on every request (e.g. `User-Agent`, `Referer` from `Stream.httpHeaders`).
    public init(config: ProxyConfig?, headers: [String: String] = [:]) throws {
        self._config = config
        self._headers = headers
        let dq = OperationQueue()
        dq.maxConcurrentOperationCount = 1
        dq.name = "antenna.proxyrelay.delegate"
        delegateQueue = dq
        // The delegate is per task (RelayExchange); the session itself needs none.
        _session = URLSession(configuration: Self.sessionConfiguration(config), delegate: nil, delegateQueue: dq)

        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params, on: .any)
        let box = StartBox()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: box.resolve(.success(()))
            case .failed(let error): box.resolve(.failure(error))
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { conn.cancel(); return }
            self.accept(conn)
        }
        listener.start(queue: queue)
        do {
            try box.wait()
            guard let p = listener.port?.rawValue else { throw URLError(.cannotConnectToHost) }
            port = p
        } catch {
            listener.cancel()
            _session.invalidateAndCancel()
            throw error
        }
    }

    static func sessionConfiguration(_ config: ProxyConfig?) -> URLSessionConfiguration {
        let sc = URLSessionConfiguration.ephemeral
        sc.timeoutIntervalForRequest = 30
        sc.requestCachePolicy = .reloadIgnoringLocalCacheData
        sc.httpShouldSetCookies = false
        if let c = config {
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(c.host), port: NWEndpoint.Port(rawValue: UInt16(c.port)) ?? 8080)
            var pc = c.scheme == .socks5 ? ProxyConfiguration(socksv5Proxy: endpoint)
                : ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: c.scheme == .https ? NWProtocolTLS.Options() : nil)
            if let u = c.username, let p = c.password { pc.applyCredential(username: u, password: p) }
            pc.allowFailover = false
            sc.proxyConfigurations = [pc]
        }
        return sc
    }

    /// Switches the upstream proxy (and forwarded headers) for all subsequent requests; in-flight requests finish on the old session.
    public func reconfigure(config: ProxyConfig?, headers: [String: String]) {
        let fresh = URLSession(configuration: Self.sessionConfiguration(config), delegate: nil, delegateQueue: delegateQueue)
        lock.lock()
        let old = _session
        _session = fresh; _config = config; _headers = headers; recoveryUsed = false
        _stats.authenticationFailed = false; _stats.lastStatus = nil
        lock.unlock()
        old.finishTasksAndInvalidate()
    }

    /// Good play earns the one repair back.
    func playedWell() { lock.withLock { recoveryUsed = false } }

    /// Replaces stale upstream connections once per configured route after a transient player failure.
    /// The player must then replace its failed item with the same local URL and resume playback.
    /// Calling this again before the next explicit route configuration or good play never starts a retry loop.
    @discardableResult
    public func recoverPlayback(after error: NSError) -> Bool {
        guard Self.isRecoverablePlaybackError(error) else { return false }
        lock.lock()
        guard !recoveryUsed, !_stats.authenticationFailed else { lock.unlock(); return false }
        recoveryUsed = true
        let old = _session
        _session = URLSession(configuration: Self.sessionConfiguration(_config), delegate: nil, delegateQueue: delegateQueue)
        _stats.playbackRecoveries += 1
        lock.unlock()
        old.invalidateAndCancel()
        return true
    }

    static func isRecoverablePlaybackError(_ error: NSError, depth: Int = 0) -> Bool {
        guard depth < 8 else { return false }
        if error.domain == "CoreMediaErrorDomain", error.code == -12865 { return true }
        if error.domain == NSURLErrorDomain,
           [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isRecoverablePlaybackError(underlying, depth: depth + 1)
        }
        return false
    }

    // MARK: Listener lifecycle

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
                  let result = lock.withLock({ result }) else { throw URLError(.cannotConnectToHost) }
            try result.get()
        }
    }

    var isCasting: Bool { queue.sync { lan?.isActive == true } }

    func startCasting(for remote: URL, ipv4: String?) throws -> URL {
        guard let scheme = remote.scheme?.lowercased(), ["http", "https"].contains(scheme), remote.host != nil else {
            throw URLError(.unsupportedURL)
        }
        let cast = try ProxyRelayLAN(ipv4: ipv4)
        let box = StartBox()
        try queue.sync {
            guard !stopped, lan == nil else { throw URLError(.cancelled) }
            lan = cast
            cast.listener.newConnectionHandler = { [weak self, weak cast] conn in
                guard let self, let cast else { conn.cancel(); return }
                self.accept(conn, lan: cast)
            }
            cast.listener.stateUpdateHandler = { [weak self, weak cast] state in
                switch state {
                case .ready:
                    box.resolve(.success(()))
                    return
                case .failed(let error), .waiting(let error): box.resolve(.failure(error))
                case .cancelled: box.resolve(.failure(URLError(.cancelled)))
                default: return
                }
                if let self, let cast, self.lan === cast { self.closeLAN() }
            }
            cast.listener.start(queue: queue)
        }
        do {
            try box.wait()
            return try queue.sync {
                guard lan === cast, let port = cast.listener.port?.rawValue, port != 0 else {
                    throw URLError(.cannotConnectToHost)
                }
                try cast.preventIdleSleep()
                return cast.url(for: remote, port: port)
            }
        } catch {
            queue.sync { if lan === cast { closeLAN() } }
            throw error
        }
    }

    @discardableResult
    func endCasting() -> Bool { queue.sync { closeLAN() } }

    @discardableResult
    private func closeLAN() -> Bool {
        guard let lan else { return false }
        self.lan = nil
        lan.stop()
        for (id, client) in clients where client.isLAN {
            clients.removeValue(forKey: id)
            client.connection.forceCancel()
        }
        return true
    }

    public func stop() {
        queue.sync {
            stopped = true
            closeLAN()
            listener.cancel()
            for client in clients.values { client.connection.cancel() }
            clients.removeAll()
        }
        session.invalidateAndCancel()
    }

    // MARK: URL mapping

    public func localURL(for remote: URL) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(Self.relayPath(for: remote))")!
    }

    /// Checks the exact first path segment of an HTTP request without starting a listener.
    public static func hasValidLANToken(in requestPath: String, expectedToken: String) -> Bool {
        guard requestPath.hasPrefix("/"), !expectedToken.isEmpty else { return false }
        let path = requestPath.utf8.dropFirst()
        guard let slash = path.firstIndex(of: UInt8(ascii: "/")),
              path.distance(from: path.startIndex, to: slash) == expectedToken.utf8.count else {
            return false
        }
        var difference: UInt8 = 0
        for (actual, expected) in zip(path[..<slash], expectedToken.utf8) { difference |= actual ^ expected }
        return difference == 0
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ value: Substring) -> Data? {
        var s = String(value).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s)
    }

    static func relayPath(for remote: URL) -> String {
        let b64 = base64URL(Data(remote.absoluteString.utf8))
        let ext = remote.pathExtension.lowercased()
        let safeExt = ext.allSatisfy { $0.isLetter || $0.isNumber } && ext.count <= 8 ? ext : ""
        let name = safeExt.isEmpty ? "s" : "s." + safeExt
        return "/r/\(b64)/\(name)"
    }

    static func remoteURL(fromPath path: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "r" else { return nil }
        guard let d = decodeBase64URL(parts[1]), let str = String(data: d, encoding: .utf8), let u = URL(string: str),
              let sch = u.scheme?.lowercased(), sch == "http" || sch == "https" else { return nil }
        return u
    }

    // MARK: stats

    func record(request host: String?) {
        lock.lock(); defer { lock.unlock() }
        _stats.requests += 1
        if let h = host, hostSet.insert(h).inserted { _stats.upstreamHosts.append(h) }
    }
    func record(status: Int) { lock.withLock { _stats.lastStatus = status } }
    func record(bytes: Int) { lock.lock(); _stats.bytesRelayed += bytes; lock.unlock() }
    static let debug = ProcessInfo.processInfo.environment["RELAY_DEBUG"] != nil
    func log(_ s: String) { if Self.debug { FileHandle.standardError.write(Data((s + "\n").utf8)) } }
    func recordAuthenticationFailure() { lock.withLock { _stats.authenticationFailed = true } }

    func record(error: String) { lock.lock(); if _stats.errors.count < 50 { _stats.errors.append(error) }; lock.unlock() }

    // MARK: connections

    private func accept(_ conn: NWConnection, lan: ProxyRelayLAN? = nil) {
        guard !stopped, lan == nil || (self.lan === lan && lan?.isActive == true) else { conn.cancel(); return }
        clients[ObjectIdentifier(conn)] = (conn, lan != nil)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let conn else { return }
            switch state {
            case .failed, .cancelled: self?.clients.removeValue(forKey: ObjectIdentifier(conn))
            default: break
            }
        }
        conn.start(queue: queue)
        readRequest(conn, buffer: Data(), lan: lan)
    }

    private func readRequest(_ conn: NWConnection, buffer: Data, lan: ProxyRelayLAN?) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, self.clients[ObjectIdentifier(conn)] != nil else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                self.handle(conn, head: buf[buf.startIndex..<r.lowerBound], lan: lan)
            } else if error != nil || isComplete || buf.count > 65536 {
                conn.cancel()
            } else {
                self.readRequest(conn, buffer: buf, lan: lan)
            }
        }
    }

    private func handle(_ conn: NWConnection, head: Data, lan: ProxyRelayLAN?) {
        let text = String(decoding: head, as: UTF8.self)
        var lines = text.components(separatedBy: "\r\n")
        let reqLine = lines.removeFirst().split(separator: " ")
        guard reqLine.count >= 2 else {
            if lan != nil { return RelayExchange.respond(conn, 404, "not a relay URL") }
            return RelayExchange.respond(conn, 400, "bad request")
        }
        let method = String(reqLine[0]).uppercased()
        let path = String(reqLine[1])
        let remote: URL?
        var rewriteURL: (URL) -> URL = localURL(for:)
        if let lan {
            guard let signed = lan.remoteURL(fromPath: path), let port = lan.listener.port?.rawValue else {
                return RelayExchange.respond(conn, 404, "not a relay URL")
            }
            if method == "OPTIONS" {
                return RelayExchange.respond(conn, 200, "", extraHeaders: ProxyRelayLAN.preflightHeaders)
            }
            remote = signed
            rewriteURL = { lan.url(for: $0, port: port) }
        } else {
            remote = Self.remoteURL(fromPath: path)
        }
        guard method == "GET" || method == "HEAD" else { return RelayExchange.respond(conn, 405, "method not allowed") }
        guard let remote else { return RelayExchange.respond(conn, 404, "not a relay URL") }
        var range: String?
        for l in lines {
            if let c = l.firstIndex(of: ":"), l[..<c].lowercased() == "range" {
                range = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let context = lock.withLock { (_session, _config, _headers) }
        var req = URLRequest(url: remote)
        req.httpMethod = method
        for (k, v) in context.2 { req.setValue(v, forHTTPHeaderField: k) }
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        record(request: remote.host)
        let ex = RelayExchange(relay: self, conn: conn, head: method == "HEAD", config: context.1, headers: context.2,
                               rewriteURL: rewriteURL, responseHeaders: lan == nil ? "" : ProxyRelayLAN.corsHeaders)
        let task = context.0.dataTask(with: req)
        task.delegate = ex
        ex.task = task
        conn.stateUpdateHandler = { [weak self, weak ex, weak conn] st in
            switch st {
            case .failed, .cancelled:
                ex?.clientGone()
                if let conn { self?.clients.removeValue(forKey: ObjectIdentifier(conn)) }
            default: break
            }
        }
        if remote.scheme == "http", let config = context.1 {
            ex.startHTTP(config: config, request: req)
        } else { task.resume() }
    }
}

/// One proxied request: streams the body, or buffers and rewrites it when it is an HLS playlist.
final class RelayExchange: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let relay: ProxyRelay
    let conn: NWConnection
    let isHead: Bool
    let config: ProxyConfig?
    let headers: [String: String]
    private let rewriteURL: (URL) -> URL
    private let responseHeaders: String
    var task: URLSessionTask?
    private var httpTransport: ProxyHTTPTransport?
    private var usesHTTPTransport = false
    private var httpGeneration = 0
    private var redirects = 0
    private var divertedTasks = Set<Int>()

    private enum Mode { case undecided, playlist, stream }
    private var mode = Mode.undecided
    private var response: HTTPURLResponse?
    private var buffer = Data()
    private let lock = NSLock()
    private var inflight = 0
    private var suspended = false
    private var gone = false
    private var finished = false
    private var triedCreds = false
    private static let highWater = 1_000_000
    private static let lowWater = 250_000

    init(relay: ProxyRelay, conn: NWConnection, head: Bool, config: ProxyConfig?, headers: [String: String],
         rewriteURL: ((URL) -> URL)? = nil, responseHeaders: String = "") {
        self.relay = relay; self.conn = conn; self.isHead = head
        self.config = config; self.headers = headers
        self.rewriteURL = rewriteURL ?? relay.localURL(for:)
        self.responseHeaders = responseHeaders
    }

    func clientGone() {
        lock.lock(); gone = true; lock.unlock()
        task?.cancel()
        httpTransport?.cancel()
    }

    private func fail(_ code: Int, _ msg: String) {
        Self.respond(conn, code, msg, extraHeaders: responseHeaders)
    }

    static func respond(_ conn: NWConnection, _ code: Int, _ msg: String, extraHeaders: String = "") {
        let body = Data(msg.utf8)
        let head = "HTTP/1.1 \(code) \(HTTPURLResponse.localizedString(forStatusCode: code))\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\n\(extraHeaders)Connection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in conn.cancel() })
    }

    func startHTTP(config: ProxyConfig, request: URLRequest) {
        usesHTTPTransport = true
        httpGeneration += 1
        let generation = httpGeneration
        let session = relay.session
        let task = self.task as! URLSessionDataTask
        task.delegate = nil
        task.cancel()
        self.task = nil
        let queue = DispatchQueue(label: "antenna.proxyrelay.http")
        httpTransport = ProxyHTTPTransport(config: config, request: request, queue: queue,
            response: { [self] response in
                guard httpGeneration == generation else { return }
                if (300..<400).contains(response.statusCode), let location = response.value(forHTTPHeaderField: "Location"),
                   let target = URL(string: location, relativeTo: response.url)?.absoluteURL {
                    redirectHTTP(request: request, to: target)
                    return
                }
                self.urlSession(session, dataTask: task, didReceive: response) { _ in }
            }, data: { [self] data in
                guard httpGeneration == generation else { return }
                self.urlSession(session, dataTask: task, didReceive: data)
            },
            authenticationFailure: { [relay] in relay.recordAuthenticationFailure() },
            completion: { [self] error in
                guard httpGeneration == generation else { return }
                self.httpTransport = nil
                self.urlSession(session, task: task, didCompleteWithError: error)
            })
        httpTransport?.start()
    }

    private func redirectHTTP(request: URLRequest, to target: URL) {
        guard redirects < 5, ["http", "https"].contains(target.scheme), target.user == nil, target.password == nil else {
            httpTransport?.cancel()
            fail(502, "Unsupported stream redirect")
            return
        }
        redirects += 1
        var redirected = request
        redirected.url = target
        relay.record(request: target.host)
        let old = httpTransport
        let next = relay.session.dataTask(with: redirected)
        next.delegate = self; task = next
        if target.scheme == "http", let config {
            startHTTP(config: config, request: redirected)
        } else {
            httpGeneration += 1; usesHTTPTransport = false; httpTransport = nil
            next.resume()
        }
        old?.cancel()
    }

    // Proxy credentials when the proxy answers 407 with a challenge instead of using the configured credential.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.isProxy(), !triedCreds, let u = config?.username, let p = config?.password {
            triedCreds = true
            completionHandler(.useCredential, URLCredential(user: u, password: p, persistence: .none))
        } else if challenge.protectionSpace.isProxy() {
            relay.recordAuthenticationFailure()
            relay.record(error: "proxy authentication required (407): credentials missing or rejected")
            completionHandler(.cancelAuthenticationChallenge, nil)  // wrong/missing proxy credentials: fail with the 407
        } else {
            completionHandler(.performDefaultHandling, nil)  // server trust etc.
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var r = request
        // Keep forwarded headers across redirects (URLSession drops some).
        for (k, v) in headers where r.value(forHTTPHeaderField: k) == nil { r.setValue(v, forHTTPHeaderField: k) }
        if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") { r.setValue(range, forHTTPHeaderField: "Range") }
        if let h = r.url?.host { relay.record(request: h) }
        if r.url?.scheme == "http", let config {
            divertedTasks.insert(task.taskIdentifier)
            task.delegate = nil
            completionHandler(nil)
            let next = session.dataTask(with: r)
            self.task = next
            startHTTP(config: config, request: r)
        } else { completionHandler(r) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        if http.statusCode == 407 { relay.recordAuthenticationFailure() }
        relay.record(status: http.statusCode)
        self.response = http
        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let path = (http.url?.path ?? "").lowercased()
        let byName = ct.contains("mpegurl") || path.hasSuffix(".m3u8") || path.hasSuffix(".m3u")
        if isHead || http.statusCode == 206 || !(200..<300).contains(http.statusCode) {
            mode = .stream
            sendHead(http, length: nil)
            if isHead { finish() }
        } else if byName {
            mode = .undecided  // confirm by sniffing the body
        } else {
            mode = .undecided
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        relay.record(bytes: data.count)
        switch mode {
        case .stream:
            if !isHead { sendBody(data) }
        case .playlist:
            buffer.append(data)
        case .undecided:
            buffer.append(data)
            guard buffer.count >= 7 || response == nil else { return }
            if HLSPlaylistRewriter.looksLikePlaylist(buffer.prefix(64)) {
                mode = .playlist
            } else if buffer.count >= 16 || !buffer.isEmpty {
                mode = .stream
                if let http = response { sendHead(http, length: nil) }
                let b = buffer; buffer = Data()
                sendBody(b)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if divertedTasks.remove(task.taskIdentifier) != nil { return }
        if let error {
            let ns = error as NSError
            relay.log("complete error \(ns.domain) \(ns.code) gone=\(gone) resp=\(response != nil)")
            if ns.code == NSURLErrorCancelled && gone { return }
            let host = task.originalRequest?.url?.host ?? "?"
            var msg = "\(host): \(ns.domain) \(ns.code)"
            if (ns.domain == NSPOSIXErrorDomain && ns.code == 80) || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorUserAuthenticationRequired) { relay.recordAuthenticationFailure() }
            if ns.domain == NSPOSIXErrorDomain && ns.code == 80 { msg = "\(host): proxy authentication failed (credentials rejected by proxy): \(msg)" }
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled && relay.stats.errors.contains(where: { $0.hasPrefix("proxy authentication required") }) { return fail(502, "proxy authentication required (407)") }
            relay.record(error: msg)
            if response == nil { fail(502, msg) } else { conn.cancel() }
            return
        }
        guard let http = response else { fail(502, "no response"); return }
        switch mode {
        case .playlist,
             .undecided where HLSPlaylistRewriter.looksLikePlaylist(buffer):
            let text = String(data: buffer, encoding: .utf8) ?? String(decoding: buffer, as: UTF8.self)
            let base = http.url ?? task.originalRequest?.url ?? URL(string: "http://invalid/")!
            let out = HLSPlaylistRewriter.rewrite(text, base: base, map: rewriteURL)
            let body = Data(out.utf8)
            sendHead(http, length: body.count, contentType: "application/vnd.apple.mpegurl")
            sendBody(body)
        case .undecided:
            sendHead(http, length: buffer.count)
            sendBody(buffer)
        case .stream:
            break
        }
        finish()
    }

    // MARK: sending

    private static let passHeaders = ["Content-Type", "Content-Range", "Accept-Ranges", "Cache-Control", "ETag", "Last-Modified", "Expires"]

    private func sendHead(_ http: HTTPURLResponse, length: Int?, contentType: String? = nil) {
        var s = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))\r\n"
        for h in Self.passHeaders {
            if h == "Content-Type", let contentType { s += "Content-Type: \(contentType)\r\n"; continue }
            if let v = http.value(forHTTPHeaderField: h) { s += "\(h): \(v)\r\n" }
        }
        if let length {
            s += "Content-Length: \(length)\r\n"
        } else if http.value(forHTTPHeaderField: "Content-Encoding") == nil, let cl = http.value(forHTTPHeaderField: "Content-Length") {
            s += "Content-Length: \(cl)\r\n"
        }
        s += responseHeaders + "Connection: close\r\n\r\n"
        conn.send(content: Data(s.utf8), completion: .contentProcessed { _ in })
    }

    private func sendBody(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock(); inflight += data.count
        let shouldSuspend = inflight > Self.highWater && !suspended
        if shouldSuspend { suspended = true }
        lock.unlock()
        if shouldSuspend {
            if usesHTTPTransport { httpTransport?.suspend() } else { task?.suspend() }
        }
        conn.send(content: data, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self.inflight -= data.count
            let resume = self.suspended && self.inflight < Self.lowWater
            if resume { self.suspended = false }
            self.lock.unlock()
            if resume {
                if self.usesHTTPTransport { self.httpTransport?.resume() } else { self.task?.resume() }
            }
        })
    }

    private func finish() {
        lock.lock(); if finished { lock.unlock(); return }; finished = true; lock.unlock()
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [conn] _ in conn.cancel() })
    }
}
