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
        guard let (d, _) = try? await URLSession.shared.data(from: URL(string: "https://ipinfo.io/country")!),
              let s = String(data: d, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), s.count == 2 else { return nil }
        return s.uppercased()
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
        let prov = provider
        var sup: [String]?
        if let prov { sup = try? await prov.supportedCountries() }
        let input = RegionRoutingInput(channelCountry: channel.country, streams: streams, currentCountry: await country.current(),
                                       mode: settings.mode(forChannel: channel.id), hasProvider: prov != nil, supportedCountries: sup,
                                       systemVPN: prov is SystemVPNProvider, directFailureStatus: directFailureStatus)
        let decision = RegionRoutingPolicy.decide(input)
        // TODO: .viaSystemVPN is decided but the provider's connect command is not executed yet; the URL stays direct.
        guard case .viaProxy(let cc) = decision.route, let prov else { scheduleIdleStop(); return (stream.url, decision) }
        do {
            guard let cfg = try await prov.proxy(for: cc) else {
                scheduleIdleStop()
                return (stream.url, RouteDecision(route: .direct, reason: "No route for \(RegionRoutingPolicy.countryName(cc))"))
            }
            let r = try relayFor(cfg, headers: stream.httpHeaders, country: cc)
            scheduleIdleStop()
            return (r.localURL(for: stream.url), decision)
        } catch {
            return (stream.url, RouteDecision(route: .direct, reason: "Proxy unavailable (\(error)); playing direct"))
        }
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
