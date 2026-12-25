import Foundation

public enum RegionSettingsError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): return reason
        }
    }
}

/// The only disk-backed configuration for Regions. Credentials have no Codable representation here.
@MainActor public final class RegionSettingsStore {
    public enum Provider: String, Codable, CaseIterable, Sendable {
        case off, nord, custom, command
        public var title: String {
            switch self { case .off: return "Off"; case .nord: return "NordVPN"
            case .custom: return "Custom proxies"; case .command: return "Run a command" }
        }
    }
    public struct CustomRow: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var country: String
        public var host: String
        public var port: Int
        public var scheme: String
        public var usesCredentials: Bool
        public init(id: UUID = UUID(), country: String = "US", host: String = "", port: Int = 443,
                    scheme: String = "https", usesCredentials: Bool = false) {
            self.id = id; self.country = country; self.host = host; self.port = port
            self.scheme = scheme; self.usesCredentials = usesCredentials
        }
    }
    public struct Command: Codable, Equatable, Sendable {
        public var connect: String
        public var restore: String
        public var timeout: TimeInterval
        public init(connect: String = "", restore: String = "", timeout: TimeInterval = 20) {
            self.connect = connect; self.restore = restore; self.timeout = timeout
        }
    }
    public struct Configuration: Codable, Equatable, Sendable {
        public var provider: Provider
        public var routing: RegionRoutingSettings
        public var customRows: [CustomRow]
        public var command: Command
        public init(provider: Provider = .off, routing: RegionRoutingSettings = .init(),
                    customRows: [CustomRow] = [], command: Command = .init()) {
            self.provider = provider; self.routing = routing; self.customRows = customRows; self.command = command
        }
    }

    public let dataDirectory: URL
    public let file: URL
    public let credentialStore: ProxyCredentialStore
    public private(set) var configuration: Configuration
    private let onChange: (RegionSettingsStore) -> Void
    public var routingSettings: RegionRoutingSettings { configuration.routing }

    /// No default directory: callers must pass their runtime or isolated self-test directory explicitly.
    public init(dataDirectory: URL, credentialsFile: URL? = nil, onChange: @escaping (RegionSettingsStore) -> Void = { _ in }) throws {
        self.dataDirectory = dataDirectory
        credentialStore = ProxyCredentialStore(file: credentialsFile ?? dataDirectory.appendingPathComponent("credentials.json"))
        file = dataDirectory.appendingPathComponent("region-settings.json")
        self.onChange = onChange
        if FileManager.default.fileExists(atPath: file.path) {
            configuration = try Self.validated(JSONDecoder().decode(Configuration.self, from: Data(contentsOf: file)))
        } else { configuration = Configuration() }
    }

    public static func validated(_ input: Configuration) throws -> Configuration {
        var value = input
        value.routing.activeProviderID = value.provider == .off ? nil : value.provider.rawValue
        if value.provider != .off && value.routing.defaultMode == .off { value.routing.defaultMode = .whenBlocked }
        var countries = Set<String>()
        var ids = Set<UUID>()
        for i in value.customRows.indices {
            let country = normalizedCountryCode(value.customRows[i].country)
            let host = value.customRows[i].host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validCountry(country), countries.insert(country).inserted else {
                throw RegionSettingsError.invalid("Use a unique two-letter country for each proxy.")
            }
            guard ids.insert(value.customRows[i].id).inserted else { throw RegionSettingsError.invalid("Duplicate proxy row.") }
            guard !host.isEmpty, !host.contains(where: { $0.isWhitespace }),
                  !host.contains("@"), !host.contains("/"), !host.contains(":"),
                  host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" }) else {
                throw RegionSettingsError.invalid("Enter a proxy hostname without a URL or credentials.")
            }
            guard (1...65535).contains(value.customRows[i].port), ProxyConfig.Scheme(rawValue: value.customRows[i].scheme) != nil else {
                throw RegionSettingsError.invalid("Use HTTP, HTTPS or SOCKS5 and a port from 1 to 65535.")
            }
            value.customRows[i].country = country; value.customRows[i].host = host
        }
        guard value.command.timeout.isFinite, (1...300).contains(value.command.timeout) else {
            throw RegionSettingsError.invalid("Command timeout must be from 1 to 300 seconds.")
        }
        if value.provider == .command {
            guard !value.command.connect.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  value.command.connect.contains("{country}") else {
                throw RegionSettingsError.invalid("The connect command must include {country}.")
            }
        }
        return value
    }
    public static func validCountry(_ code: String) -> Bool {
        code.utf8.count == 2 && code.utf8.allSatisfy { (65...90).contains($0) }
    }
    public func save(_ value: Configuration) throws {
        let checked = try Self.validated(value)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(checked)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic])
        configuration = checked
        onChange(self)
    }
    /// nil = Automatic; .always = Always via the channel's country; .off = Never.
    public func updateOverride(channelID: String, mode: RoutingMode?) throws {
        var next = configuration
        next.routing.channelOverrides[channelID] = mode
        try save(next)
    }

    /// Factory never consults default paths, including Nord's country cache.
    /// The command model and timeout are exposed separately for the command execution lane.
    public func makeProvider(credentials injectedCredentials: CustomProxyProvider.CredentialReader? = nil,
                             nordFetcher: @escaping NordProxyDirectory.Fetcher = NordProxyDirectory.liveFetcher,
                             nordConnectCheck: @escaping NordProxyDirectory.ConnectCheck = NordProxyDirectory.tlsConnectCheck) throws -> (any RegionProxyProvider)? {
        let store = credentialStore
        let credentials: CustomProxyProvider.CredentialReader = injectedCredentials ?? { store.read(key: $0) }
        switch configuration.provider {
        case .off: return nil
        case .nord:
            guard credentials("nord") != nil else { return nil }
            return NordProxyProvider(directory: NordProxyDirectory(cacheFile: dataDirectory.appendingPathComponent("nord-countries.json"),
                fetcher: nordFetcher, credentials: { credentials("nord") }, connectCheck: nordConnectCheck))
        case .custom:
            guard !configuration.customRows.isEmpty else { return nil }
            struct WireRow: Encodable { var country: String; var host: String; var port: Int; var scheme: String; var credentialKey: String? }
            let rows = configuration.customRows.map { WireRow(country: $0.country, host: $0.host, port: $0.port, scheme: $0.scheme,
                credentialKey: $0.usesCredentials ? $0.country : nil) }
            return CustomProxyProvider(parsed: try CustomProxyProvider.parse(JSONEncoder().encode(rows)), credentials: credentials)
        case .command:
            return CommandVPNProvider(connectTemplate: configuration.command.connect,
                                      restoreCommand: configuration.command.restore.isEmpty ? nil : configuration.command.restore)
        }
    }
}
