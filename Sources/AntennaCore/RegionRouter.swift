import Foundation

/// Caches the Mac's public country (ipinfo.io/country) for 10 minutes.
public final class CurrentCountryProvider: @unchecked Sendable {
    public typealias Fetcher = @Sendable () async -> String?
    private let fetch: Fetcher
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var cached: (at: Date, code: String)?

    public static let live: Fetcher = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: URL(string: "https://ipinfo.io/country")!),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let code = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              code.count == 2, code.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else { return nil }
        return normalizedCountryCode(code)
    }

    public init(ttl: TimeInterval = 600, now: @escaping @Sendable () -> Date = { Date() }, fetcher: @escaping Fetcher = CurrentCountryProvider.live) {
        self.ttl = ttl; self.now = now; self.fetch = fetcher
    }

    public func current() async -> String? {
        let c = lock.withLock { cached }
        if let c, now().timeIntervalSince(c.at) < ttl { return c.code }
        guard let code = await fetch() else { return c?.code }
        lock.withLock { cached = (now(), code) }
        return code
    }
}

/// Ties policy + directory + relay: hands the player either the original URL or a relay URL through the right country's proxy.
public final class RegionRouter: @unchecked Sendable {
    public var provider: RegionProxyProvider?
    private let country: CurrentCountryProvider
    private let idleTimeout: TimeInterval
    private let makeRelay: @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay
    private let lock = NSLock()
    private var relay: ProxyRelay?
    private var activeCountry: String?
    private var idleTask: Task<Void, Never>?
    public var settings: RegionRoutingSettings

    public init(provider: RegionProxyProvider?,
                country: CurrentCountryProvider = CurrentCountryProvider(),
                settings: RegionRoutingSettings = RegionRoutingSettings(),
                idleTimeout: TimeInterval = 300,
                makeRelay: @escaping @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay = { try ProxyRelay(config: $0, headers: $1) }) {
        self.provider = provider; self.country = country; self.settings = settings
        self.idleTimeout = idleTimeout; self.makeRelay = makeRelay
    }

    public var relayIsRunning: Bool { lock.lock(); defer { lock.unlock() }; return relay != nil }

    /// - Parameters:
    ///   - streams: availability of all the channel's streams (for the policy); defaults to unknown.
    ///   - directFailureStatus: HTTP status of a direct attempt that just failed, if any.
    public func playableURL(for stream: StreamSource, channel: Channel, streams: [StreamAvailability] = [],
                            directFailureStatus: Int? = nil) async -> (url: URL, route: RouteDecision) {
        guard !Task.isCancelled else { return (stream.url, RouteDecision(route: .direct, reason: "Route canceled")) }
        let prov = provider
        let mode = settings.mode(forChannel: channel.id)
        // The Off path performs no country lookup, directory lookup, or relay work.
        guard mode != .off, let prov, let rawCountry = channel.country,
              rawCountry.count == 2, normalizedCountryCode(rawCountry).utf8.allSatisfy({ (65...90).contains($0) }) else {
            stop()
            if let leaveSystemRoute { await leaveSystemRoute() }
            return (stream.url, RouteDecision(route: .direct, reason: "Region routing is off"))
        }
        let input = RegionRoutingInput(channelCountry: rawCountry, streams: streams,
            currentCountry: await country.current(), mode: mode, hasProvider: true,
            systemVPN: prov is SystemVPNProvider, directFailureStatus: directFailureStatus)
        guard !Task.isCancelled else { return (stream.url, RouteDecision(route: .direct, reason: "Route canceled")) }
        let decision = RegionRoutingPolicy.decide(input)
        guard decision.route != .direct else {
            stop()
            if let leaveSystemRoute { await leaveSystemRoute() }
            return (stream.url, decision)
        }
        let cc = normalizedCountryCode(rawCountry)
        onRouteSetup?(cc)
        if case .viaSystemVPN = decision.route {
            do {
                guard let connectSystemRoute else { throw RoutingError.commandUnavailable }
                try await connectSystemRoute(cc)
                return (stream.url, decision)
            } catch {
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "Not available in your region"))
            }
        }
        do {
            guard let cfg = try await prov.proxy(for: cc) else {
                stop()
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "No server for \(RegionRoutingPolicy.countryName(cc)) from \(prov.displayName)"))
            }
            try Task.checkCancellation()
            let r = try relayFor(cfg, headers: stream.httpHeaders, country: cc)
            scheduleIdleStop()
            return (r.localURL(for: stream.url), decision)
        } catch {
            guard !Task.isCancelled else { return (stream.url, RouteDecision(route: decision.route, reason: "Route canceled")) }
            stop()
            let failure: String
            if let nord = error as? NordProxyError {
                switch nord {
                case .unknownCountry, .noServers, .noReachableServer:
                    failure = "No server for \(RegionRoutingPolicy.countryName(cc)) from \(prov.displayName)"
                case .noCredentials: failure = "Not available in your region"
                }
            } else { failure = "Not available in your region" }
            return (stream.url, RouteDecision(route: decision.route, reason: decision.reason, failure: failure))
        }
    }

    public func shutdown() async {
        stop()
        if let leaveSystemRoute { await leaveSystemRoute() }
    }

    public var onRouteSetup: (@Sendable (String) -> Void)?
    public var connectSystemRoute: (@Sendable (String) async throws -> Void)?
    public var leaveSystemRoute: (@Sendable () async -> Void)?
    private enum RoutingError: Error { case commandUnavailable }
    public var relayStats: ProxyRelayStats? { lock.withLock { relay?.stats } }
    @discardableResult
    public func recoverPlayback(after error: NSError) -> Bool {
        lock.withLock { relay?.recoverPlayback(after: error) ?? false }
    }

    private func relayFor(_ cfg: ProxyConfig, headers: [String: String], country cc: String) throws -> ProxyRelay {
        lock.lock(); defer { lock.unlock() }
        if let r = relay {
            r.reconfigure(config: cfg, headers: headers)
            activeCountry = cc
            return r
        }
        let r = try makeRelay(cfg, headers)
        relay = r; activeCountry = cc
        return r
    }

    /// Idle = no relay requests for `idleTimeout`; a playing stream keeps requesting segments, so it is never cut off.
    private func scheduleIdleStop() {
        lock.lock(); defer { lock.unlock() }
        idleTask?.cancel()
        guard let r = relay else { return }
        let t = idleTimeout
        idleTask = Task { [weak self, weak r] in
            var last = r?.stats.requests ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000))
                guard !Task.isCancelled, let r else { return }
                let n = r.stats.requests
                if n == last { self?.stop(); return }
                last = n
            }
        }
    }

    public func stop() {
        lock.lock(); let r = relay; relay = nil; activeCountry = nil; idleTask?.cancel(); idleTask = nil; lock.unlock()
        r?.stop()
    }
}
