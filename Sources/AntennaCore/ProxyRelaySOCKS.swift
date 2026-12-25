import Foundation
import Network

/// The client's side of a SOCKS5 connection (RFC 1928, login as in RFC 1929). Host names are left to the proxy.
struct ProxySOCKS5 {
    enum Step { case send(Data), wait, connected, failed(URLError.Code) }
    private enum State { case method, login, reply }
    private var state = State.method
    private let login: (user: [UInt8], password: [UInt8])?
    private let target: (host: String, port: Int)?

    /// - Parameter target: nil stops after the login.
    init(config: ProxyConfig, target: (host: String, port: Int)? = nil) {
        if let u = config.username, let p = config.password { login = (Array(u.utf8), Array(p.utf8)) } else { login = nil }
        self.target = target
    }

    var greeting: Data { Data(login == nil ? [5, 1, 0] : [5, 2, 0, 2]) }

    /// Takes what it understands from the front of `buffer`.
    mutating func step(_ buffer: inout Data) -> Step {
        let bytes = [UInt8](buffer.prefix(262))
        switch state {
        case .method:
            guard bytes.count >= 2 else { return .wait }
            buffer.removeFirst(2)
            guard bytes[0] == 5 else { return .failed(.badServerResponse) }
            switch bytes[1] {
            case 0: return request()
            case 2:
                guard let login, (1...255).contains(login.user.count), login.password.count <= 255 else { return .failed(.userAuthenticationRequired) }
                state = .login
                return .send(Data([1, UInt8(login.user.count)] + login.user + [UInt8(login.password.count)] + login.password))
            default: return .failed(.userAuthenticationRequired)
            }
        case .login:
            guard bytes.count >= 2 else { return .wait }
            buffer.removeFirst(2)
            return bytes[1] == 0 ? request() : .failed(.userAuthenticationRequired)
        case .reply:
            guard bytes.count >= 2 else { return .wait }
            guard bytes[0] == 5, bytes[1] == 0 else { return .failed(.cannotConnectToHost) }
            guard bytes.count >= 5 else { return .wait }
            let length: Int
            switch bytes[3] {
            case 1: length = 10
            case 3: length = 7 + Int(bytes[4])
            case 4: length = 22
            default: return .failed(.badServerResponse)
            }
            guard bytes.count >= length else { return .wait }
            buffer.removeFirst(length)
            return .connected
        }
    }

    private mutating func request() -> Step {
        guard let target else { return .connected }
        let address: [UInt8]
        if let ip = IPv4Address(target.host) { address = [1] + ip.rawValue }
        else if let ip = IPv6Address(target.host) { address = [4] + ip.rawValue }
        else if (1...255).contains(target.host.utf8.count) { address = [3, UInt8(target.host.utf8.count)] + Array(target.host.utf8) }
        else { return .failed(.badURL) }
        guard let port = UInt16(exactly: target.port) else { return .failed(.badURL) }
        state = .reply
        return .send(Data([5, 1, 0] + address + [UInt8(port >> 8), UInt8(port & 0xFF)]))
    }
}

public extension ProxyConfig {
    /// True when a SOCKS5 proxy answers and takes the login.
    func acceptsSOCKS5Client(timeout: TimeInterval = 6) async -> Bool {
        guard let port = UInt16(exactly: port).flatMap(NWEndpoint.Port.init(rawValue:)) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "antenna.proxyrelay.socks-check")
        let config = self
        return await withCheckedContinuation { continuation in
            final class Check: @unchecked Sendable {   // only touched on `queue`
                var handshake: ProxySOCKS5
                var buffer = Data()
                var done: CheckedContinuation<Bool, Never>?
                init(_ handshake: ProxySOCKS5, _ done: CheckedContinuation<Bool, Never>) { self.handshake = handshake; self.done = done }
                func finish(_ works: Bool, _ connection: NWConnection) {
                    guard let done else { return }
                    self.done = nil; connection.stateUpdateHandler = nil; connection.cancel()
                    done.resume(returning: works)
                }
                func read(_ connection: NWConnection) {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, eof, error in
                        guard self.done != nil else { return }
                        if let data { self.buffer.append(data) }
                        switch self.handshake.step(&self.buffer) {
                        case .send(let next): connection.send(content: next, completion: .contentProcessed { _ in })
                        case .wait: break
                        case .connected: return self.finish(true, connection)
                        case .failed: return self.finish(false, connection)
                        }
                        if eof || error != nil { self.finish(false, connection) } else { self.read(connection) }
                    }
                }
            }
            let check = Check(ProxySOCKS5(config: config), continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: check.handshake.greeting, completion: .contentProcessed { _ in })
                    check.read(connection)
                case .failed, .waiting, .cancelled: check.finish(false, connection)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { check.finish(false, connection) }
        }
    }
}
