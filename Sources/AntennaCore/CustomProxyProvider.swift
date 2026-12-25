import Foundation

/// A user-supplied table of proxies, one or more per country.
///
/// File: `~/Library/Application Support/Antenna/region-proxies.json` (path injectable). A JSON array of rows:
///
///     [
///       { "country": "US", "host": "proxy.example.com", "port": 8080, "scheme": "http" },
///       { "country": "UK", "host": "uk.proxy.example.com", "port": 443, "scheme": "https",
///         "credentialKey": "GB" }
///     ]
///
/// - `country`: ISO alpha-2 (iptv-org "UK" is accepted and means GB).
/// - `scheme`: `http` (plain connection to the proxy), `https` (TLS to the proxy) or `socks5` (host names are
///   looked up by the proxy).
/// - `credentialKey` (optional): a country key in the separate private credentials file.
///   Credentials are never read from this proxy table.
/// The first valid row for a country wins. A country with no row yields nil and is not covered (the app plays direct).
public struct CustomProxyProvider: RegionProxyProvider {
    public let id = "custom"
    public let displayName = "Custom proxies"

    public struct Row: Equatable, Sendable {
        public var country: String
        public var host: String
        public var port: Int
        public var scheme: ProxyConfig.Scheme
        public var credentialKey: String?
    }
    public struct Parsed: Equatable, Sendable {
        public var rows: [Row]
        /// Country (normalized, "?" if absent) -> reason, for rows that were rejected.
        public var rejected: [String: String]
    }

    public typealias CredentialReader = @Sendable (String) -> ProxyCredentials?
    private let parsed: Parsed
    private let readCredentials: CredentialReader

    public static var defaultFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Antenna", isDirectory: true).appendingPathComponent("region-proxies.json")
    }

    public init(parsed: Parsed, credentials: @escaping CredentialReader = { _ in nil }) {
        self.parsed = parsed; self.readCredentials = credentials
    }

    /// Loads the file; a missing or unreadable file is an empty table.
    public init(file: URL? = CustomProxyProvider.defaultFile, credentials: @escaping CredentialReader = { _ in nil }) {
        let p = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? Self.parse($0) } ?? Parsed(rows: [], rejected: [:])
        self.init(parsed: p, credentials: credentials)
    }

    public static func parse(_ data: Data) throws -> Parsed {
        struct R: Decodable { var country: String?; var host: String?; var port: Int?; var scheme: String?; var credentialKey: String? }
        let raw = try JSONDecoder().decode([R].self, from: data)
        var out = Parsed(rows: [], rejected: [:])
        for r in raw {
            let cc = r.country.map(normalizedCountryCode) ?? ""
            let key = cc.isEmpty ? "?" : cc
            guard cc.count == 2 else { out.rejected[key] = "missing or invalid country"; continue }
            guard let host = r.host, !host.isEmpty, !host.contains("@"), !host.contains("/") else { out.rejected[cc] = "missing or invalid host"; continue }
            var sch = (r.scheme ?? "http").lowercased()
            if sch == "socks" { sch = "socks5" }
            guard let scheme = ProxyConfig.Scheme(rawValue: sch) else { out.rejected[cc] = "unknown scheme '\(sch)' (use http, https or socks5)"; continue }
            let port = r.port ?? (scheme == .https ? 443 : scheme == .socks5 ? 1080 : 8080)
            guard (1...65535).contains(port) else { out.rejected[cc] = "invalid port"; continue }
            out.rows.append(Row(country: cc, host: host, port: port, scheme: scheme, credentialKey: r.credentialKey))
        }
        return out
    }

    public func covers(_ countryCode: String) -> Bool {
        let cc = normalizedCountryCode(countryCode)
        return parsed.rows.contains { $0.country == cc } || parsed.rejected[cc] != nil
    }

    public func proxy(for countryCode: String) async throws -> ProxyConfig? {
        let cc = normalizedCountryCode(countryCode)
        guard let row = parsed.rows.first(where: { $0.country == cc }) else {
            if let why = parsed.rejected[cc] { throw RegionProviderError.rejectedRoute(country: cc, reason: why) }
            return nil
        }
        var cfg = ProxyConfig(host: row.host, port: row.port, scheme: row.scheme)
        if let key = row.credentialKey {
            guard let c = readCredentials(key) else { throw RegionProviderError.missingCredentials }
            cfg.username = c.username; cfg.password = c.password
        }
        return cfg
    }

    public func supportedCountries() async throws -> [String] { Array(Set(parsed.rows.map(\.country))).sorted() }
}

/// A full-tunnel VPN driven by its own CLI; `CommandVPNRuntime` runs the commands.
/// `connectTemplate` contains `{country}`, e.g. `vpn-cli connect {country}`.
public struct CommandVPNProvider: SystemVPNProvider {
    public let id = "command"
    public let displayName = "VPN command"
    public var connectTemplate: String
    public var restoreCommand: String?
    public init(connectTemplate: String, restoreCommand: String? = nil) { self.connectTemplate = connectTemplate; self.restoreCommand = restoreCommand }

    public func connectCommand(for countryCode: String) -> String? {
        let cc = normalizedCountryCode(countryCode)
        guard cc.count == 2, cc.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }  // never splice arbitrary text into a shell line
        return connectTemplate.replacingOccurrences(of: "{country}", with: cc)
    }
    public func proxy(for countryCode: String) async throws -> ProxyConfig? { nil }
    public func supportedCountries() async throws -> [String] { [] }
}
