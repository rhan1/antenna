import Foundation
import Network

public enum NordProxyError: Error, CustomStringConvertible {
    case unknownCountry(String), noServers(String), noCredentials, noReachableServer(String)
    public var description: String {
        switch self {
        case .unknownCountry(let c): return "no NordVPN country for \(c)"
        case .noServers(let c): return "no online NordVPN proxy server for \(c)"
        case .noCredentials: return "no proxy credentials available"
        case .noReachableServer(let c): return "no NordVPN proxy server for \(c) accepted a connection"
        }
    }
}

/// Kept for callers of the Nord-era name; see `normalizedCountryCode`.
public func nordCountryCode(_ code: String) -> String { normalizedCountryCode(code) }

public struct NordServer: Equatable, Sendable {
    public var name: String
    public var load: Int
    public var host: String
}

/// Looks up NordVPN HTTPS proxy hosts by country using Nord's public API.
public final class NordProxyDirectory: @unchecked Sendable {
    public typealias Fetcher = @Sendable (URL) async throws -> Data
    public typealias Credentials = @Sendable () -> ProxyCredentials?
    /// Returns true when a TCP/TLS connection to the proxy can be opened.
    public typealias ConnectCheck = @Sendable (ProxyConfig) async -> Bool

    public static let proxyPort = 89
    static let countriesTTL: TimeInterval = 7 * 24 * 3600
    static let serversTTL: TimeInterval = 30 * 60

    private let fetch: Fetcher
    private let credentials: Credentials
    private let connectCheck: ConnectCheck
    private let cacheFile: URL?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var countries: [String: Int]?
    private var servers: [String: (at: Date, list: [NordServer])] = [:]

    public init(cacheFile: URL? = NordProxyDirectory.defaultCacheFile,
                fetcher: @escaping Fetcher = NordProxyDirectory.liveFetcher,
                credentials: @escaping Credentials = { nil },
                connectCheck: @escaping ConnectCheck = NordProxyDirectory.tlsConnectCheck,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.cacheFile = cacheFile; self.fetch = fetcher; self.credentials = credentials
        self.connectCheck = connectCheck; self.now = now
    }

    public static var defaultCacheFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Antenna", isDirectory: true).appendingPathComponent("nord-countries.json")
    }

    public static let liveFetcher: Fetcher = { url in
        var r = URLRequest(url: url); r.timeoutInterval = 15
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw URLError(.badServerResponse) }
        return d
    }

    public static let tlsConnectCheck: ConnectCheck = { cfg in
        await withCheckedContinuation { (k: CheckedContinuation<Bool, Never>) in
            guard let port = NWEndpoint.Port(rawValue: UInt16(cfg.port)) else { return k.resume(returning: false) }
            let params = cfg.scheme == .https ? NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options()) : NWParameters.tcp
            let c = NWConnection(host: NWEndpoint.Host(cfg.host), port: port, using: params)
            final class Once: @unchecked Sendable { var done = false; let l = NSLock()
                func fire() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true } }
            let once = Once()
            let q = DispatchQueue(label: "antenna.nord.check")
            c.stateUpdateHandler = { st in
                switch st {
                case .ready: if once.fire() { c.cancel(); k.resume(returning: true) }
                case .failed, .cancelled: if once.fire() { c.cancel(); k.resume(returning: false) }
                default: break
                }
            }
            c.start(queue: q)
            q.asyncAfter(deadline: .now() + 6) { if once.fire() { c.cancel(); k.resume(returning: false) } }
        }
    }

    // MARK: parsing (static for tests)

    public static func parseCountries(_ data: Data) throws -> [String: Int] {
        struct C: Decodable { var id: Int; var code: String }
        let list = try JSONDecoder().decode([C].self, from: data)
        var m: [String: Int] = [:]
        for c in list { m[c.code.uppercased()] = c.id }
        return m
    }

    /// Online servers carrying `proxy_ssl`, lowest load first.
    public static func parseServers(_ data: Data) throws -> [NordServer] {
        struct M: Decodable { var name: String; var value: String? }
        struct T: Decodable { var identifier: String; var metadata: [M]? }
        struct S: Decodable { var name: String; var load: Int?; var status: String?; var technologies: [T]? }
        let list = try JSONDecoder().decode([S].self, from: data)
        var out: [NordServer] = []
        for s in list where (s.status ?? "online") == "online" {
            guard let t = s.technologies?.first(where: { $0.identifier == "proxy_ssl" }),
                  let host = t.metadata?.first(where: { $0.name == "proxy_hostname" })?.value, !host.isEmpty else { continue }
            out.append(NordServer(name: s.name, load: s.load ?? 100, host: host))
        }
        return out.sorted { $0.load < $1.load }
    }

    // MARK: country list (disk cache, 7 days)

    private struct DiskCache: Codable { var fetchedAt: Date; var countries: [String: Int] }

    public func countryID(for code: String) async throws -> Int {
        let c = nordCountryCode(code)
        let map = try await countryMap()
        guard let id = map[c] else { throw NordProxyError.unknownCountry(c) }
        return id
    }

    func countryMap() async throws -> [String: Int] {
        let mem = lock.withLock { countries }
        if let mem { return mem }
        if let f = cacheFile, let d = try? Data(contentsOf: f) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
            if let dc = try? dec.decode(DiskCache.self, from: d), now().timeIntervalSince(dc.fetchedAt) < Self.countriesTTL, !dc.countries.isEmpty {
                lock.withLock { countries = dc.countries }
                return dc.countries
            }
        }
        let data = try await fetch(URL(string: "https://api.nordvpn.com/v1/servers/countries")!)
        let map = try Self.parseCountries(data)
        lock.withLock { countries = map }
        if let f = cacheFile {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
            if let d = try? enc.encode(DiskCache(fetchedAt: now(), countries: map)) { try? d.write(to: f, options: .atomic) }
        }
        return map
    }

    // MARK: servers (memory cache, 30 min)

    public func servers(for countryCode: String) async throws -> [NordServer] {
        let code = nordCountryCode(countryCode)
        let hit = lock.withLock { servers[code] }
        if let hit, now().timeIntervalSince(hit.at) < Self.serversTTL { return hit.list }
        let id = try await countryID(for: code)
        let url = URL(string: "https://api.nordvpn.com/v1/servers/recommendations?filters%5Bservers_technologies%5D%5Bidentifier%5D=proxy_ssl&filters%5Bcountry_id%5D=\(id)&limit=5")!
        let list = try Self.parseServers(try await fetch(url))
        guard !list.isEmpty else { throw NordProxyError.noServers(code) }
        lock.withLock { servers[code] = (now(), list) }
        return list
    }

    /// Moves a server to the end of its country's list (call when a channel failed or was reloaded on it).
    func moveToEnd(_ host: String, for countryCode: String) {
        let code = nordCountryCode(countryCode)
        lock.withLock {
            guard var list = servers[code]?.list, let index = list.firstIndex(where: { $0.host == host }) else { return }
            list.append(list.remove(at: index))
            servers[code]?.list = list
        }
    }

    /// Drops the cached server list for a country.
    public func invalidate(_ countryCode: String) {
        lock.withLock { servers[nordCountryCode(countryCode)] = nil }
    }

    /// The lowest-load online server whose proxy accepts a connection; falls back to the next-best (second choice, then the rest).
    public func proxy(for countryCode: String) async throws -> ProxyConfig {
        guard let cred = credentials() else { throw NordProxyError.noCredentials }
        let code = nordCountryCode(countryCode)
        for s in try await servers(for: code) {
            let cfg = ProxyConfig(host: s.host, port: Self.proxyPort, username: cred.username, password: cred.password, scheme: .https)
            if await connectCheck(cfg) { return cfg }
        }
        invalidate(code)
        throw NordProxyError.noReachableServer(code)
    }
}

/// NordVPN HTTPS proxies; the directory's `credentials` reads them from the private 0600 credentials file.
public struct NordProxyProvider: RegionProxyProvider {
    public let id = "nord"
    public let displayName = "NordVPN"
    private let directory: NordProxyDirectory
    public init(directory: NordProxyDirectory = NordProxyDirectory()) { self.directory = directory }
    public func proxy(for countryCode: String) async throws -> ProxyConfig? {
        do { return try await directory.proxy(for: countryCode) }
        catch NordProxyError.unknownCountry { return nil }
    }
    public func supportedCountries() async throws -> [String] { try await directory.countryMap().keys.sorted() }
    public func serverFailed(_ server: ProxyConfig, for countryCode: String) { directory.moveToEnd(server.host, for: countryCode) }
}
