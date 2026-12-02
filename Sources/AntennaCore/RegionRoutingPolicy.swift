import Foundation

public enum StreamStatus: String, Codable, Sendable { case ok, offline, blocked, unknown }
public enum RoutingMode: String, Codable, Sendable { case off, whenBlocked, always }

public struct StreamAvailability: Equatable, Sendable {
    public var status: StreamStatus
    /// Catalog labels, e.g. "Geo-blocked".
    public var labels: [String]
    public init(status: StreamStatus, labels: [String] = []) { self.status = status; self.labels = labels }
}

public enum Route: Equatable, Sendable {
    case direct
    case viaProxy(String)
    /// The whole machine's tunnel must be switched (command-driven VPN); not executed yet.
    case viaSystemVPN(String)
}

public struct RouteDecision: Equatable, Sendable {
    public var route: Route
    public var reason: String
    public init(route: Route, reason: String) { self.route = route; self.reason = reason }
}

public struct RegionRoutingInput: Sendable {
    public var channelCountry: String?
    public var streams: [StreamAvailability]
    public var currentCountry: String?
    public var mode: RoutingMode
    /// A provider is configured and ready (credentials/table present).
    public var hasProvider: Bool
    /// Countries the provider can exit in; nil/empty = unknown, do not filter.
    public var supportedCountries: [String]?
    /// True when the provider switches a system tunnel instead of supplying a proxy.
    public var systemVPN: Bool
    /// HTTP status of a direct attempt that just failed (401/403/451 count as geo-blocks).
    public var directFailureStatus: Int?
    public init(channelCountry: String?, streams: [StreamAvailability], currentCountry: String?, mode: RoutingMode,
                hasProvider: Bool, supportedCountries: [String]? = nil, systemVPN: Bool = false, directFailureStatus: Int? = nil) {
        self.channelCountry = channelCountry; self.streams = streams; self.currentCountry = currentCountry
        self.mode = mode; self.hasProvider = hasProvider; self.supportedCountries = supportedCountries
        self.systemVPN = systemVPN; self.directFailureStatus = directFailureStatus
    }
}

public enum RegionRoutingPolicy {
    public static func countryName(_ code: String) -> String {
        Locale(identifier: "en_US").localizedString(forRegionCode: normalizedCountryCode(code)) ?? code.uppercased()
    }

    public static func decide(_ i: RegionRoutingInput) -> RouteDecision {
        let direct = { (r: String) in RouteDecision(route: .direct, reason: r) }
        if i.mode == .off { return direct("Region routing is off") }
        guard i.hasProvider else { return direct("No region provider configured") }
        guard let raw = i.channelCountry?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return direct("Channel has no country") }
        let target = normalizedCountryCode(raw)
        if let cur = i.currentCountry, normalizedCountryCode(cur) == target { return direct("Already in \(countryName(target))") }
        if let sup = i.supportedCountries, !sup.isEmpty, !sup.map(normalizedCountryCode).contains(target) {
            return direct("No route for \(countryName(target))")
        }
        let via = { (why: String) -> RouteDecision in
            i.systemVPN ? RouteDecision(route: .viaSystemVPN(target), reason: "\(why); switching VPN to \(countryName(target))")
                        : RouteDecision(route: .viaProxy(target), reason: "\(why); playing via \(countryName(target))")
        }
        if i.mode == .always { return via("Routing always on") }
        if let s = i.directFailureStatus, [401, 403, 451].contains(s) { return via("Blocked here (HTTP \(s))") }
        // A stream that checked OK from here wins over stale labels.
        if i.streams.contains(where: { $0.status == .ok }) { return direct("Plays from here") }
        if i.streams.contains(where: { $0.status == .blocked }) { return via("Blocked here") }
        if i.streams.contains(where: { $0.labels.contains { $0.lowercased().contains("geo-blocked") || $0.lowercased().contains("geo blocked") } }) {
            return via("Geo-blocked")
        }
        return direct("Not blocked")
    }
}
