import Foundation
import Security

public enum RegionSettingsError: Error, LocalizedError {
    case invalid(String), keychain(OSStatus)
    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): return reason
        case .keychain(let status): return "Keychain operation failed (\(status))."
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
    public private(set) var configuration: Configuration
    private let onChange: (RegionSettingsStore) -> Void
    public var routingSettings: RegionRoutingSettings { configuration.routing }

    /// No default directory: callers must pass their runtime or isolated self-test directory explicitly.
    public init(dataDirectory: URL, onChange: @escaping (RegionSettingsStore) -> Void = { _ in }) throws {
        self.dataDirectory = dataDirectory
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
            guard (1...65535).contains(value.customRows[i].port), ["http", "https"].contains(value.customRows[i].scheme) else {
                throw RegionSettingsError.invalid("Use HTTP or HTTPS and a port from 1 to 65535.")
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
    public func makeProvider(credentials: @escaping CustomProxyProvider.CredentialReader = { RegionSettingsKeychain.read(service: $0) },
                             nordFetcher: @escaping NordProxyDirectory.Fetcher = NordProxyDirectory.liveFetcher,
                             nordConnectCheck: @escaping NordProxyDirectory.ConnectCheck = NordProxyDirectory.tlsConnectCheck,
                             nordService: String = NordProxyDirectory.keychainService,
                             customService: @escaping @Sendable (String) -> String = { "antenna-proxy-\($0.lowercased())" }) throws -> (any RegionProxyProvider)? {
        switch configuration.provider {
        case .off: return nil
        case .nord:
            guard credentials(nordService) != nil else { return nil }
            return NordProxyProvider(directory: NordProxyDirectory(cacheFile: dataDirectory.appendingPathComponent("nord-countries.json"),
                fetcher: nordFetcher, credentials: { credentials(nordService) }, connectCheck: nordConnectCheck))
        case .custom:
            guard !configuration.customRows.isEmpty else { return nil }
            struct WireRow: Encodable { var country: String; var host: String; var port: Int; var scheme: String; var keychainService: String? }
            let rows = configuration.customRows.map { WireRow(country: $0.country, host: $0.host, port: $0.port, scheme: $0.scheme,
                keychainService: $0.usesCredentials ? customService($0.country) : nil) }
            return CustomProxyProvider(parsed: try CustomProxyProvider.parse(JSONEncoder().encode(rows)), credentials: credentials)
        case .command:
            return CommandVPNProvider(connectTemplate: configuration.command.connect,
                                      restoreCommand: configuration.command.restore.isEmpty ? nil : configuration.command.restore)
        }
    }
}

/// All Settings reads fail without interaction. Never log returned values or raw provider errors.
public enum RegionSettingsKeychain {
    public static func read(service: String, keychain: SecKeychain? = nil) -> KeychainCredentials? {
        // Legacy macOS Keychain ACL checks must not display a password dialog, including after a rebuild.
        SecKeychainSetUserInteractionAllowed(false)
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecReturnAttributes as String: true,
            kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail]
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let row = result as? [String: Any], let username = row[kSecAttrAccount as String] as? String,
              let bytes = row[kSecValueData as String] as? Data, let password = String(data: bytes, encoding: .utf8) else { return nil }
        return KeychainCredentials(username: username, password: password)
    }
    @discardableResult public static func save(service: String, username: String, password: String, openAccess: Bool = true,
                                              keychain: SecKeychain? = nil) -> Bool {
        SecKeychainSetUserInteractionAllowed(false)
        guard openAccess else { return false }
        var access: SecAccess?
        // SecAccessCreate(nil) alone trusts ONLY the creating application. Open the decrypt ACL explicitly.
        guard SecAccessCreate(service as CFString, nil, &access) == errSecSuccess, let access,
              let acls = SecAccessCopyMatchingACLList(access, kSecACLAuthorizationDecrypt) as? [SecACL], !acls.isEmpty else { return false }
        for acl in acls {
            guard SecACLSetContents(acl, nil, service as CFString, SecKeychainPromptSelector(rawValue: 0)) == errSecSuccess else { return false }
        }
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: username,
            kSecValueData as String: Data(password.utf8), kSecAttrAccess as String: access]
        if let keychain { query[kSecUseKeychain as String] = keychain }
        // Replace only after the new access policy is complete. Deletion never reads the previous secret.
        var deletion: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let keychain { deletion[kSecMatchSearchList as String] = [keychain] }
        let deleted = SecItemDelete(deletion as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else { return false }
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }
    @discardableResult public static func remove(service: String, keychain: SecKeychain? = nil) -> Bool {
        SecKeychainSetUserInteractionAllowed(false)
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        if let keychain { query[kSecMatchSearchList as String] = [keychain] }
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}
