import Foundation

/// Normalizes a country code for comparison: uppercase, iptv-org "UK" -> ISO "GB", "EL" -> "GR".
public func normalizedCountryCode(_ code: String) -> String {
    let c = code.trimmingCharacters(in: .whitespaces).uppercased()
    switch c {
    case "UK": return "GB"
    case "EL": return "GR"
    default: return c
    }
}

/// A source of per-country exit points. Routing depends only on this protocol; providers are interchangeable.
public protocol RegionProxyProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    /// A proxy exiting in `countryCode`; nil when this provider has no exit for it (or does not use proxies at all).
    func proxy(for countryCode: String) async throws -> ProxyConfig?
    /// ISO alpha-2 codes this provider can exit in. An empty list means "unknown" (e.g. CLI-driven VPNs).
    func supportedCountries() async throws -> [String]
    /// False when this provider can never have an exit in `countryCode`: a channel from there is tried from here.
    func covers(_ countryCode: String) -> Bool
    /// A channel failed or was reloaded on this server: offer the country's other servers first from now on.
    func serverFailed(_ server: ProxyConfig, for countryCode: String)
}

public extension RegionProxyProvider {
    func covers(_ countryCode: String) -> Bool { true }
    func serverFailed(_ server: ProxyConfig, for countryCode: String) {}
}

/// A provider that switches the whole machine's tunnel with its own CLI instead of supplying a proxy.
public protocol SystemVPNProvider: RegionProxyProvider {
    /// The shell command that connects to `countryCode`, or nil when the code is not a plain two-letter code.
    func connectCommand(for countryCode: String) -> String?
    var restoreCommand: String? { get }
}

public enum RegionProviderError: Error, CustomStringConvertible {
    case missingCredentials
    case rejectedRoute(country: String, reason: String)
    public var description: String {
        switch self { case .missingCredentials: return "No saved proxy login"
        case .rejectedRoute(let c, let r): return "custom route for \(c) rejected: \(r)" }
    }
}
