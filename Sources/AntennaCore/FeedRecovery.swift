import Foundation
#if canImport(Network)
import Network
#endif

/// What the network looks like to the player: whether a route exists and which interfaces carry it.
/// A VPN switch shows up as a different interface list (a tunnel appears or disappears) or a status flip.
public struct NetworkPathSnapshot: Equatable, Sendable {
    public var satisfied: Bool
    public var interfaces: [String]
    public init(satisfied: Bool, interfaces: [String]) {
        self.satisfied = satisfied
        self.interfaces = interfaces.sorted()
    }
}

/// Source of network-path changes. The system implementation wraps `NWPathMonitor`; tests inject events by hand.
public protocol NetworkPathMonitoring: AnyObject {
    func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void)
    func stop()
}

#if canImport(Network)
public final class SystemNetworkPathMonitor: NetworkPathMonitoring, @unchecked Sendable {
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "antenna.network-path")
    public init() {}
    public func start(_ handler: @escaping @Sendable (NetworkPathSnapshot) -> Void) {
        stop()
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            handler(NetworkPathSnapshot(satisfied: path.status == .satisfied,
                                        interfaces: path.availableInterfaces.map(\.name)))
        }
        m.start(queue: queue)
        monitor = m
    }
    public func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
#endif

/// When a dead or changed feed reloads itself, and when the Reload button shows. Pure and clock-free: the caller
/// passes monotonic seconds, so tests drive time by hand.
///
/// - A path change (interface set or status) while a channel is loading, playing or stalled reloads it once after
///   `settleDelay`; at most one such reload per `debounce` seconds. A path that is not satisfied never reloads.
/// - A feed that stays stalled (or "playing" without time advancing) for `stallReloadAfter` reloads once. If it dies
///   again before it has played healthily, no second automatic reload: the button stays up.
/// - The button shows for a stall of `buttonAfter`, for `.unavailable`, and after a failed automatic reload.
/// - "Loading…" shows once a channel has been loading, retries included, for `loadingAfter`.
public struct FeedRecoveryPolicy: Sendable {
    public enum Action: Equatable, Sendable {
        case reload(after: TimeInterval)
    }

    public static let settleDelay: TimeInterval = 1.5
    public static let debounce: TimeInterval = 5
    public static let stallReloadAfter: TimeInterval = 8
    public static let buttonAfter: TimeInterval = 3
    public static let loadingAfter: TimeInterval = 3
    /// Healthy playing time that earns the next automatic reload back.
    public static let healthyAfter: TimeInterval = 10

    private var phase: PlaybackStateMachine.Phase = .idle
    private var lastSnapshot: NetworkPathSnapshot?
    private var lastPathReload: TimeInterval?
    private var scheduledPathReload: TimeInterval?
    private var deadSince: TimeInterval?
    private var loadingSince: TimeInterval?
    private var healthySince: TimeInterval?
    private var autoReloadUsed = false
    private var failedAfterAuto = false

    /// False only after the network monitor has reported that no path is satisfied.
    public var isNetworkSatisfied: Bool { lastSnapshot?.satisfied ?? true }

    public init() {}

    /// A new channel (or the user's own reload): every budget starts over.
    public mutating func channelStarted() {
        clearDead()
        loadingSince = nil
        scheduledPathReload = nil
        autoReloadUsed = false
        failedAfterAuto = false
    }

    /// An automatic reload ran: keep the used budget, clear the dead timers.
    public mutating func automaticReloadRan() {
        clearDead()
        scheduledPathReload = nil
        failedAfterAuto = false
    }

    private mutating func clearDead() {
        deadSince = nil
        healthySince = nil
    }

    /// Call on every phase change and about once a second. `advancing` is whether playback time moved since the last call.
    public mutating func observe(phase: PlaybackStateMachine.Phase, advancing: Bool, at now: TimeInterval) -> [Action] {
        self.phase = phase
        if case .loading = phase { loadingSince = loadingSince ?? now } else { loadingSince = nil }
        switch phase {
        case .playing:
            if advancing {
                deadSince = nil
                failedAfterAuto = false
                healthySince = healthySince ?? now
                if now - healthySince! >= Self.healthyAfter { autoReloadUsed = false }
            } else {
                healthySince = nil
                deadSince = deadSince ?? now
            }
        case .stalled:
            healthySince = nil
            deadSince = deadSince ?? now
        case .loading, .idle:
            clearDead()
        case .unavailable:
            clearDead()
            if autoReloadUsed { failedAfterAuto = true }
        }
        if let since = deadSince, now - since >= Self.stallReloadAfter {
            deadSince = since // keeps counting for the button
            if autoReloadUsed {
                failedAfterAuto = true
            } else {
                autoReloadUsed = true
                clearDead()
                return [.reload(after: 0)]
            }
        }
        return []
    }

    /// Call with every path update. The first update only records the baseline.
    public mutating func pathChanged(_ snapshot: NetworkPathSnapshot, at now: TimeInterval) -> [Action] {
        defer { lastSnapshot = snapshot }
        guard let previous = lastSnapshot, previous != snapshot, snapshot.satisfied else { return [] }
        switch phase {
        case .loading, .playing, .stalled: break
        case .unavailable:
            guard !previous.satisfied else { return [] }
            lastPathReload = now
            scheduledPathReload = now + Self.settleDelay
            return [.reload(after: Self.settleDelay)]
        case .idle: return []
        }
        if let scheduled = scheduledPathReload, now < scheduled {
            let target = max(now + Self.settleDelay, scheduled)
            if let last = lastPathReload, last >= scheduled { lastPathReload = target }
            scheduledPathReload = target
            return [.reload(after: target - now)]
        }
        if let last = lastPathReload, now - last < Self.debounce {
            let target = max(now + Self.settleDelay, last + Self.debounce)
            lastPathReload = target
            scheduledPathReload = target
            return [.reload(after: target - now)]
        }
        lastPathReload = now
        scheduledPathReload = now + Self.settleDelay
        return [.reload(after: Self.settleDelay)]
    }

    /// The stopped feed's own words win while a failed automatic reload is still being reported.
    public func showsLoading(at now: TimeInterval) -> Bool {
        guard let since = loadingSince, !showsButton(at: now) else { return false }
        return now - since >= Self.loadingAfter
    }

    public func showsButton(at now: TimeInterval) -> Bool {
        if phase == .unavailable || failedAfterAuto { return true }
        if let since = deadSince, now - since >= Self.buttonAfter { return true }
        return false
    }
}
