import Foundation
import Network

/// HTTP origins need an explicit tunnel (CONNECT or SOCKS5): URLSession's modern proxy API only routes HTTPS origins.
/// The proxy login is sent only to the configured proxy, including when the origin is loopback.
final class ProxyHTTPTransport: @unchecked Sendable {
    private let config: ProxyConfig
    private let request: URLRequest
    private let queue: DispatchQueue
    private var connection: NWConnection?
    private var reconnects = 0
    /// The local port of the first try; only a test sets it.
    var localPort: NWEndpoint.Port?
    private var buffer = Data()
    private var socks: ProxySOCKS5?
    private enum Phase { case socks, connect, headers, body }
    private var phase = Phase.connect
    private var remaining: Int?
    private var chunked = false
    private var chunkRemaining: Int?
    private var needsChunkCRLF = false
    private var paused = false
    private var receiving = false
    private var completed = false
    private var timeout: DispatchWorkItem?
    private var onResponse: ((HTTPURLResponse) -> Void)?
    private var onData: ((Data) -> Void)?
    private var onComplete: ((Error?) -> Void)?
    private var onAuthenticationFailure: (() -> Void)?

    init(config: ProxyConfig, request: URLRequest, queue: DispatchQueue,
         response: @escaping (HTTPURLResponse) -> Void, data: @escaping (Data) -> Void,
         authenticationFailure: @escaping () -> Void, completion: @escaping (Error?) -> Void) {
        self.config = config; self.request = request; self.queue = queue
        onResponse = response; onData = data; onComplete = completion; onAuthenticationFailure = authenticationFailure
    }
    func start() {
        queue.async { self.connect() }
    }
    func cancel() { queue.async { self.complete(URLError(.cancelled)) } }
    func suspend() { queue.async { self.paused = true } }
    func resume() { queue.async { self.paused = false; self.receive() } }
    private func connect() {
        guard let url = request.url, let host = url.host, url.scheme == "http", url.user == nil, url.password == nil,
              let port = NWEndpoint.Port(rawValue: UInt16(config.port)) else { complete(URLError(.badURL)); return }
        let tcp = NWProtocolTCP.Options()
        // The system keeps a failed connection's state for this server and these settings; other settings start afresh.
        tcp.noDelay = reconnects > 0
        let params = NWParameters(tls: config.scheme == .https ? NWProtocolTLS.Options() : nil, tcp: tcp)
        if reconnects > 1 { params.serviceClass = .responsiveData }
        if let localPort { params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: localPort) }
        let c = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: params)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if self.config.scheme == .socks5 {
                    let handshake = ProxySOCKS5(config: self.config, target: (host, url.port ?? 80))
                    self.socks = handshake; self.phase = .socks
                    self.send(handshake.greeting); self.receive()
                    return
                }
                let target = host.contains(":") ? "[\(host)]:\(url.port ?? 80)" : "\(host):\(url.port ?? 80)"
                var text = "CONNECT \(target) HTTP/1.1\r\nHost: \(target)\r\n"
                if let username = self.config.username, let password = self.config.password {
                    let token = Data((username + ":" + password).utf8).base64EncodedString()
                    text += "Proxy-Authorization: Basic \(token)\r\n"
                }
                self.send(Data((text + "\r\n").utf8)); self.receive()
            case .waiting(let error): self.wait(after: error)
            case .failed(let error): self.complete(error)
            default: break
            }
        }
        armTimeout(); c.start(queue: queue)
    }
    /// A waiting connection tries again only when the network changes. That helps a lost line, but not a local port
    /// that is taken (now and then the system picks one, and then again for every connection to this server for ten
    /// seconds or more), nor a server that refuses.
    private func wait(after error: NWError) {
        if error == .posix(.ECONNREFUSED) { complete(error); return }
        guard error == .posix(.EADDRINUSE) || error == .posix(.EADDRNOTAVAIL), reconnects < 2 else { return }
        reconnects += 1
        localPort = nil
        connection?.stateUpdateHandler = nil; connection?.cancel()
        connect()
    }
    private func armTimeout() {
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.complete(URLError(.timedOut)) }
        timeout = work; queue.asyncAfter(deadline: .now() + 30, execute: work)
    }
    private func send(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            if let error { self?.complete(error) }
        })
    }
    private func receive() {
        guard !completed, !paused, !receiving else { return }
        receiving = true
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, eof, error in
            guard let self, !self.completed else { return }
            self.receiving = false; self.armTimeout()
            if let data { self.buffer.append(data) }
            self.consume()
            if self.completed { return }
            if let error { self.complete(error); return }
            if eof {
                let valid = self.phase == .body && !self.chunked && (self.remaining == nil || self.remaining == 0)
                self.complete(valid ? nil : URLError(.networkConnectionLost)); return
            }
            self.receive()
        }
    }
    private func parseHeader(_ data: Data) -> (Int, [String: String])? {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        guard let first = lines.first?.split(separator: " "), first.count >= 2,
              first[0].hasPrefix("HTTP/1."), let status = Int(first[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return (status, headers)
    }
    private func sendRequest() {
        let url = request.url!
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let target = path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
        var text = "\(request.httpMethod ?? "GET") \(target) HTTP/1.1\r\nHost: \(url.host!)\(url.port.map { ":\($0)" } ?? "")\r\nConnection: close\r\n"
        for (key, value) in request.allHTTPHeaderFields ?? [:] where !["host", "connection", "proxy-authorization"].contains(key.lowercased()) {
            guard !key.contains("\r"), !key.contains("\n"), !value.contains("\r"), !value.contains("\n") else { continue }
            text += "\(key): \(value)\r\n"
        }
        send(Data((text + "\r\n").utf8))
    }
    private func consume() {
        while !completed {
            if phase == .socks {
                switch socks!.step(&buffer) {
                case .send(let data): send(data)
                case .wait: return
                case .connected: phase = .headers; sendRequest()
                case .failed(let code):
                    if code == .userAuthenticationRequired { onAuthenticationFailure?() }
                    complete(URLError(code))
                }
            } else if phase != .body {
                guard let range = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > 65_536 { complete(URLError(.badServerResponse)) }; return
                }
                guard let (status, fields) = parseHeader(Data(buffer[..<range.lowerBound])) else { complete(URLError(.badServerResponse)); return }
                buffer.removeSubrange(..<range.upperBound)
                if phase == .connect {
                    if status == 407 { onAuthenticationFailure?(); complete(URLError(.userAuthenticationRequired)); return }
                    guard status == 200 else { complete(URLError(.cannotConnectToHost)); return }
                    phase = .headers
                    sendRequest()
                } else {
                    if (100..<200).contains(status) { continue }
                    chunked = fields["transfer-encoding"]?.lowercased().contains("chunked") == true
                    var responseFields = fields
                    if chunked { responseFields.removeValue(forKey: "content-length") }
                    guard let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: responseFields) else { complete(URLError(.badServerResponse)); return }
                    phase = .body
                    chunked = fields["transfer-encoding"]?.lowercased().contains("chunked") == true
                    if !chunked, let text = fields["content-length"] {
                        guard let length = Int(text), length >= 0 else { complete(URLError(.badServerResponse)); return }
                        remaining = length
                    }
                    onResponse?(response)
                    if request.httpMethod == "HEAD" || status == 204 || status == 304 { complete(nil); return }
                }
            } else if chunked {
                if needsChunkCRLF {
                    guard buffer.count >= 2 else { return }
                    guard buffer.starts(with: [13, 10]) else { complete(URLError(.badServerResponse)); return }
                    buffer.removeFirst(2); needsChunkCRLF = false
                }
                if chunkRemaining == nil {
                    guard let range = buffer.range(of: Data("\r\n".utf8)) else {
                        if buffer.count > 1024 { complete(URLError(.badServerResponse)) }; return
                    }
                    let text = String(decoding: buffer[..<range.lowerBound], as: UTF8.self).split(separator: ";", maxSplits: 1).first ?? ""
                    guard let count = Int(text.trimmingCharacters(in: .whitespaces), radix: 16), count >= 0 else { complete(URLError(.badServerResponse)); return }
                    buffer.removeSubrange(..<range.upperBound)
                    if count == 0 { complete(nil); return }
                    chunkRemaining = count
                }
                guard !buffer.isEmpty else { return }
                let count = min(buffer.count, chunkRemaining!)
                let data = Data(buffer.prefix(count)); buffer.removeFirst(count)
                chunkRemaining! -= count; onData?(data)
                if chunkRemaining == 0 { chunkRemaining = nil; needsChunkCRLF = true }
            } else {
                let count = min(buffer.count, remaining ?? buffer.count)
                if count > 0 {
                    let data = Data(buffer.prefix(count)); buffer.removeFirst(count)
                    if remaining != nil { remaining! -= count }; onData?(data)
                }
                if remaining == 0 { complete(nil) }
                return
            }
        }
    }
    private func complete(_ error: Error?) {
        guard !completed else { return }; completed = true
        timeout?.cancel(); timeout = nil
        connection?.stateUpdateHandler = nil; connection?.cancel(); connection = nil
        let callback = onComplete
        onComplete = nil; onResponse = nil; onData = nil; onAuthenticationFailure = nil
        callback?(error)
    }
}
