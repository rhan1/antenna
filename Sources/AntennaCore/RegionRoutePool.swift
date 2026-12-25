import Foundation

/// One independent router (loopback relay and idle timer) per key.
public final class RegionRoutePool: @unchecked Sendable {
    private typealias Result = (url: URL, route: RouteDecision)
    private struct Entry {
        let router: RegionRouter
        var task: Task<Result, Never>?
    }
    private let lock = NSLock()
    private let provider: RegionProxyProvider?
    private let settings: RegionRoutingSettings
    private let country: CurrentCountryProvider
    private let idleTimeout: TimeInterval
    private let makeRelay: @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay
    private var entries: [String: Entry] = [:]
    private var countryLookup: Task<String?, Never>?

    public init(provider: RegionProxyProvider?, settings: RegionRoutingSettings,
                country: CurrentCountryProvider = CurrentCountryProvider(), idleTimeout: TimeInterval = 300,
                makeRelay: @escaping @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay = { try ProxyRelay(config: $0, headers: $1) }) {
        self.provider = provider; self.settings = settings; self.country = country
        self.idleTimeout = idleTimeout; self.makeRelay = makeRelay
    }

    public func playableURL(key: String, for stream: StreamSource, channel: Channel,
                            streams: [StreamAvailability] = [], directFailureStatus: Int? = nil) async -> (url: URL, route: RouteDecision) {
        let task = lock.withLock {
            var entry = entries[key] ?? Entry(router: RegionRouter(provider: provider, country: country,
                settings: settings, idleTimeout: idleTimeout, makeRelay: makeRelay))
            entry.task?.cancel()
            // Coalesce the initial public-country lookup across simultaneously starting tiles; a tile that
            // plays from here anyway neither starts it nor waits for it.
            let detour = entry.router.canRoute(channel) && RegionRoutingPolicy.decide(RegionRoutingInput(
                channelCountry: channel.country, streams: streams, currentCountry: nil,
                mode: settings.mode(forChannel: channel.id), hasProvider: true,
                directFailureStatus: directFailureStatus)).route != .direct
            if detour, countryLookup == nil { countryLookup = Task { [country] in await country.current() } }
            let lookup = detour ? countryLookup : nil, router = entry.router
            let task = Task {
                _ = await lookup?.value
                return await router.playableURL(for: stream, channel: channel, streams: streams,
                                                directFailureStatus: directFailureStatus)
            }
            entry.task = task
            entries[key] = entry
            return task
        }
        return await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
    }

    public func release(_ key: String) {
        lock.withLock {
            let entry = entries.removeValue(forKey: key)
            entry?.task?.cancel()
            entry?.router.stop()
        }
    }

    public func releaseAll() {
        lock.withLock {
            for entry in entries.values { entry.task?.cancel(); entry.router.stop() }
            entries.removeAll()
        }
    }

    public func isRunning(_ key: String) -> Bool { lock.withLock { entries[key]?.router.relayIsRunning ?? false } }
    public var runningKeys: [String] { lock.withLock { entries.keys.filter { entries[$0]!.router.relayIsRunning }.sorted() } }
    public func relayStats(_ key: String) -> ProxyRelayStats? { lock.withLock { entries[key]?.router.relayStats } }
    public func recoverPlayback(_ key: String, after error: NSError) -> Bool {
        lock.withLock { entries[key]?.router.recoverPlayback(after: error) ?? false }
    }
    /// The tile's channel failed on its region server: every tile's next route tries the others first.
    public func serverFailed(_ key: String) { lock.withLock { entries[key]?.router }?.serverFailed() }
    /// Another network may be in another country.
    public func networkChanged() {
        country.forget()
        lock.withLock { countryLookup = nil }
    }
    deinit { releaseAll(); countryLookup?.cancel() }
}
