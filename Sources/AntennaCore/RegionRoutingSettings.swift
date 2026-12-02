import Foundation

/// User settings for region routing. Default: off, no provider.
public struct RegionRoutingSettings: Codable, Equatable, Sendable {
    /// `RegionProxyProvider.id` of the active provider ("nord", "custom", "command"); nil = none.
    public var activeProviderID: String?
    public var defaultMode: RoutingMode
    public var channelOverrides: [String: RoutingMode]
    public init(activeProviderID: String? = nil, defaultMode: RoutingMode = .off, channelOverrides: [String: RoutingMode] = [:]) {
        self.activeProviderID = activeProviderID; self.defaultMode = defaultMode; self.channelOverrides = channelOverrides
    }
    public func mode(forChannel id: String) -> RoutingMode { channelOverrides[id] ?? defaultMode }
}
