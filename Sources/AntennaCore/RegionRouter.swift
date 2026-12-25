import Foundation

/// Caches the Mac's public country (ipinfo.io/country) for 10 minutes, a failed lookup for one.
public final class CurrentCountryProvider: @unchecked Sendable {
    public typealias Fetcher = @Sendable () async -> String?
    private let fetch: Fetcher
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var cached: (at: Date, code: String)?
    private var failedAt: Date?
    private var network = 0
    static let failureTTL: TimeInterval = 60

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

    /// - Parameter maxAge: looks an older remembered country up again.
    public func current(maxAge: TimeInterval = .infinity) async -> String? {
        let (c, failed, asked) = lock.withLock { (cached, failedAt, network) }
        if let c, now().timeIntervalSince(c.at) < min(ttl, maxAge) { return c.code }
        if let failed, now().timeIntervalSince(failed) < Self.failureTTL { return c?.code }
        let code = await fetch()
        // A lookup cut short by a channel change did not fail.
        if code == nil, Task.isCancelled { return c?.code }
        // An answer from before a network change says nothing about the new network.
        lock.withLock {
            guard network == asked else { return }
            if let code { cached = (now(), code); failedAt = nil } else { failedAt = now() }
        }
        return code ?? c?.code
    }

    public func forget() { lock.withLock { cached = nil; failedAt = nil; network += 1 } }
    func forgetFailure() { lock.withLock { failedAt = nil } }
}

/// Ties policy + directory + relay: hands the player either the original URL or a relay URL through the right country's proxy.
public final class RegionRouter: @unchecked Sendable {
    public var provider: RegionProxyProvider?
    var country: CurrentCountryProvider
    private let idleTimeout: TimeInterval
    private let lanIPv4: String?
    private let makeRelay: @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay
    private let lock = NSLock()
    private var relay: ProxyRelay?
    /// The region server behind the relay.
    private var server: (config: ProxyConfig, country: String)?
    private var idleTask: Task<Void, Never>?
    private var routeGeneration: UInt64 = 0
    private var routeIsForCasting = false
    public var settings: RegionRoutingSettings

    /// - Parameter lanIPv4: Optional exact IPv4 bind address for a cast fixture. Defaults to LAN discovery.
    public init(provider: RegionProxyProvider?,
                country: CurrentCountryProvider = CurrentCountryProvider(),
                settings: RegionRoutingSettings = RegionRoutingSettings(),
                idleTimeout: TimeInterval = 300,
                lanIPv4: String? = nil,
                makeRelay: @escaping @Sendable (ProxyConfig?, [String: String]) throws -> ProxyRelay = { try ProxyRelay(config: $0, headers: $1) }) {
        self.provider = provider; self.country = country; self.settings = settings
        self.idleTimeout = idleTimeout; self.lanIPv4 = lanIPv4; self.makeRelay = makeRelay
    }

    public var relayIsRunning: Bool { lock.lock(); defer { lock.unlock() }; return relay != nil }

    /// True when a refused or blocked channel can be tried through another route.
    public func canRoute(_ channel: Channel) -> Bool {
        guard let provider, settings.mode(forChannel: channel.id) != .off, let country = channel.country,
              country.count == 2 else { return false }
        return provider.covers(normalizedCountryCode(country))
    }

    /// - Parameters:
    ///   - streams: availability of all the channel's streams (for the policy); defaults to unknown.
    ///   - directFailureStatus: HTTP status of a direct attempt that just failed, if any.
    ///   - forCasting: uses a LAN relay URL when the decision routes through a proxy.
    public func playableURL(for stream: StreamSource, channel: Channel, streams: [StreamAvailability] = [],
                            directFailureStatus: Int? = nil, forCasting: Bool = false) async -> (url: URL, route: RouteDecision) {
        func canceled(_ route: Route = .direct) -> (url: URL, route: RouteDecision) {
            (stream.url, RouteDecision(route: route, reason: "Route canceled",
                failure: Task.isCancelled ? nil : "Route canceled"))
        }

        guard let generation = beginRoute(forCasting: forCasting) else { return canceled() }
        let prov = provider
        let mode = settings.mode(forChannel: channel.id)
        // The Off path performs no country lookup, directory lookup, or relay work.
        guard mode != .off, let prov, let rawCountry = channel.country,
              rawCountry.count == 2, normalizedCountryCode(rawCountry).utf8.allSatisfy({ (65...90).contains($0) }) else {
            guard stopRelay(for: generation) else { return canceled() }
            if let leaveSystemRoute { await leaveSystemRoute() }
            return (stream.url, RouteDecision(route: .direct, reason: "Region routing is off"))
        }
        guard prov.covers(normalizedCountryCode(rawCountry)) else {
            guard stopRelay(for: generation) else { return canceled() }
            if let leaveSystemRoute { await leaveSystemRoute() }
            return (stream.url, RouteDecision(route: .direct,
                reason: "No proxy for \(RegionRoutingPolicy.countryName(rawCountry))"))
        }
        var input = RegionRoutingInput(channelCountry: rawCountry, streams: streams,
            currentCountry: nil, mode: mode, hasProvider: true,
            systemVPN: prov is SystemVPNProvider, directFailureStatus: directFailureStatus)
        // The country can only turn a detour into "direct", so a channel that plays directly never waits for it.
        if RegionRoutingPolicy.decide(input).route != .direct {
            input.currentCountry = await country.current()
            // A refusal in the channel's own country: the remembered country may be wrong.
            if let directFailureStatus, RegionRoutingPolicy.refusals.contains(directFailureStatus),
               let known = input.currentCountry, normalizedCountryCode(known) == normalizedCountryCode(rawCountry) {
                input.currentCountry = await country.current(maxAge: 5)
            }
        }
        guard isCurrentRoute(generation) else { return canceled() }
        let decision = RegionRoutingPolicy.decide(input)
        guard decision.route != .direct else {
            guard stopRelay(for: generation) else { return canceled() }
            if let leaveSystemRoute { await leaveSystemRoute() }
            return (stream.url, decision)
        }
        let cc = normalizedCountryCode(rawCountry)
        onRouteSetup?(cc)
        if case .viaSystemVPN = decision.route {
            if forCasting {
                _ = stopRelay(for: generation)
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "Casting a blocked channel requires a proxy provider"))
            }
            do {
                guard let connectSystemRoute else { throw RoutingError.commandUnavailable }
                try await connectSystemRoute(cc)
                guard isCurrentRoute(generation) else { return canceled(decision.route) }
                return (stream.url, decision)
            } catch {
                guard isCurrentRoute(generation) else { return canceled(decision.route) }
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "Not available in your region"))
            }
        }
        do {
            guard let cfg = try await prov.proxy(for: cc) else {
                guard stopRelay(for: generation) else { return canceled(decision.route) }
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "No server for \(RegionRoutingPolicy.countryName(cc)) from \(prov.displayName)"))
            }
            let url = try relayURL(for: stream, config: cfg, country: cc, forCasting: forCasting, generation: generation)
            return (url, decision)
        } catch {
            if error as? RoutingError == .castRelayUnavailable {
                guard isCurrentRoute(generation) else { return canceled(decision.route) }
                return (stream.url, RouteDecision(route: decision.route, reason: decision.reason,
                    failure: "Could not start the casting relay"))
            }
            guard stopRelay(for: generation) else { return canceled(decision.route) }
            let failure: String
            if let nord = error as? NordProxyError {
                switch nord {
                case .unknownCountry, .noServers, .noReachableServer:
                    failure = "No server for \(RegionRoutingPolicy.countryName(cc)) from \(prov.displayName)"
                case .noCredentials: failure = "Not available in your region"
                }
            } else { failure = "Not available in your region" }
            let mayPass: Bool
            switch error {
            case NordProxyError.unknownCountry, NordProxyError.noServers, NordProxyError.noCredentials, is RegionProviderError: mayPass = false
            default: mayPass = true
            }
            return (stream.url, RouteDecision(route: decision.route, reason: decision.reason, failure: failure, failureMayPass: mayPass))
        }
    }

    /// Relays a stream to a TV through this Mac's own connection (no region server), with the stream's own headers
    /// and the Mac kept awake while casting.
    public func castViaMac(for stream: StreamSource) async -> (url: URL, route: RouteDecision) {
        func canceled() -> (url: URL, route: RouteDecision) {
            (stream.url, RouteDecision(route: .direct, reason: "Route canceled",
                failure: Task.isCancelled ? nil : "Route canceled"))
        }
        guard let generation = beginRoute(forCasting: true) else { return canceled() }
        do {
            let url = try relayURL(for: stream, config: nil, country: nil, forCasting: true, generation: generation)
            return (url, RouteDecision(route: .direct, reason: "Relaying through this Mac"))
        } catch {
            if error as? RoutingError == .castRelayUnavailable {
                guard isCurrentRoute(generation) else { return canceled() }
            } else {
                guard stopRelay(for: generation) else { return canceled() }
            }
            return (stream.url, RouteDecision(route: .direct, reason: "Relaying through this Mac",
                failure: "Could not start the casting relay"))
        }
    }

    /// A command-driven VPN keeps the known country: there the app's own tunnel changes the network.
    public func networkChanged() {
        if provider is SystemVPNProvider { country.forgetFailure() } else { country.forget() }
    }

    public func shutdown() async {
        stop()
        if let leaveSystemRoute { await leaveSystemRoute() }
    }

    public var onRouteSetup: (@Sendable (String) -> Void)?
    public var connectSystemRoute: (@Sendable (String) async throws -> Void)?
    public var leaveSystemRoute: (@Sendable () async -> Void)?
    private enum RoutingError: Error { case commandUnavailable, castRelayUnavailable }
    public var relayStats: ProxyRelayStats? { lock.withLock { relay?.stats } }
    @discardableResult
    public func recoverPlayback(after error: NSError) -> Bool {
        lock.withLock { relay?.recoverPlayback(after: error) ?? false }
    }

    /// The channel failed or was reloaded on the current region server: the next route tries the others first.
    public func serverFailed() {
        if let server = lock.withLock({ server }) { provider?.serverFailed(server.config, for: server.country) }
    }

    public func playedWell() { lock.withLock { relay?.playedWell() } }

    private func beginRoute(forCasting: Bool) -> UInt64? {
        lock.withLock {
            guard !Task.isCancelled else { return nil }
            routeGeneration &+= 1
            routeIsForCasting = forCasting
            // A route change retires the old cast URL before another stream can use the proxy.
            if relay?.endCasting() == true { scheduleIdleStopLocked() }
            return routeGeneration
        }
    }

    private func isCurrentRoute(_ generation: UInt64) -> Bool {
        lock.withLock { !Task.isCancelled && routeGeneration == generation }
    }

    private func relayURL(for stream: StreamSource, config: ProxyConfig?, country: String?, forCasting: Bool, generation: UInt64) throws -> URL {
        try lock.withLock {
            guard !Task.isCancelled, routeGeneration == generation else { throw CancellationError() }
            let existing = relay
            let r = try existing ?? makeRelay(config, stream.httpHeaders)
            relay = r
            server = config.flatMap { cfg in country.map { (cfg, $0) } }
            existing?.reconfigure(config: config, headers: stream.httpHeaders)
            defer { scheduleIdleStopLocked() }
            let url: URL
            if forCasting {
                do { url = try r.startCasting(for: stream.url, ipv4: lanIPv4) }
                catch { throw RoutingError.castRelayUnavailable }
            } else {
                url = r.localURL(for: stream.url)
            }
            if Task.isCancelled {
                if forCasting { r.endCasting() }
                throw CancellationError()
            }
            return url
        }
    }

    /// Closes LAN access and cancels pending cast setup while leaving loopback playback available.
    public func endCasting() {
        lock.withLock {
            if routeIsForCasting {
                routeGeneration &+= 1
                routeIsForCasting = false
            }
            if relay?.endCasting() == true { scheduleIdleStopLocked() }
        }
    }

    /// Idle = no requests for `idleTimeout`. A routed cast can stay open without requests.
    private func scheduleIdleStopLocked() {
        idleTask?.cancel()
        idleTask = nil
        guard let r = relay else { return }
        let t = idleTimeout
        idleTask = Task { [weak self, weak r] in
            var last = r?.stats.requests ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000))
                guard !Task.isCancelled, let r else { return }
                let n = r.stats.requests
                if n == last, self?.stopIfIdle(r) != false { return }
                last = n
            }
        }
    }

    /// Returns true when the task should exit. A replaced timer must never stop a new route.
    private func stopIfIdle(_ r: ProxyRelay) -> Bool {
        lock.withLock {
            guard !Task.isCancelled, relay === r else { return true }
            guard !r.isCasting else { return false }
            stopRelayLocked()
            return true
        }
    }

    private func stopRelay(for generation: UInt64) -> Bool {
        lock.withLock {
            guard !Task.isCancelled, routeGeneration == generation else { return false }
            stopRelayLocked()
            return true
        }
    }

    private func stopRelayLocked() {
        idleTask?.cancel()
        idleTask = nil
        relay?.stop()
        relay = nil
        server = nil
    }

    public func stop() {
        lock.withLock {
            routeGeneration &+= 1
            routeIsForCasting = false
            stopRelayLocked()
        }
    }

    deinit { stop() }
}
