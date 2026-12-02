import Foundation

/// Sufficient statistics for watched events: the exact sum of exponentially
/// decayed event counts at updatedAt. No growing event log is needed.
public struct PopularityWatchRecord: Codable, Hashable, Sendable {
    public static let halfLife: TimeInterval = 30 * 24 * 60 * 60
    public let count: Double
    public let updatedAt: Date

    public init(count: Double, updatedAt: Date) {
        self.count = count
        self.updatedAt = updatedAt
    }

    /// One watch counts as 1 now, 0.5 after 30 days, and 0.25 after 60 days.
    /// A future timestamp cannot amplify an event's count.
    public func decayedCount(at now: Date) -> Double {
        guard count.isFinite, count > 0, updatedAt.timeIntervalSinceReferenceDate.isFinite,
              now.timeIntervalSinceReferenceDate.isFinite else { return 0 }
        let age = max(0, now.timeIntervalSince(updatedAt))
        return count * exp2(-age / Self.halfLife)
    }
}

/// Records a successful watch using only an explicitly supplied defaults store.
/// Use the same injected suite as Preferences, including in self-tests. This
/// helper owns only its key; it never changes favorites, recents, or launch state.
/// Keep one instance per suite/key so read-modify-write operations share its lock.
public final class PopularityHistoryStore: @unchecked Sendable {
    public static let defaultKey = "popularityWatchHistory.v1"
    private let defaults: UserDefaults
    private let key: String
    private let lock = NSLock()

    public init(defaults: UserDefaults, key: String = PopularityHistoryStore.defaultKey) {
        self.defaults = defaults
        self.key = key
    }

    /// Immutable value snapshot for a ranking context. Missing or corrupt history
    /// is treated as empty; malformed individual records have zero scoring weight.
    public func snapshot() -> [String: PopularityWatchRecord] {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    /// Call once per successful channel start, not per segment or retry attempt.
    /// Explicit dates permit deterministic tests. Out-of-order events retain
    /// their original decay without moving the accumulated timestamp backward.
    public func noteWatched(_ channelID: String, at date: Date = Date()) throws {
        guard !channelID.isEmpty, date.timeIntervalSinceReferenceDate.isFinite else { return }
        lock.lock(); defer { lock.unlock() }
        var records = read()
        let old = records[channelID]
        let validOld = old.flatMap { $0.decayedCount(at: $0.updatedAt) > 0 ? $0 : nil }
        let stamp = max(validOld?.updatedAt ?? date, date)
        let prior = validOld?.decayedCount(at: stamp) ?? 0
        let event = PopularityWatchRecord(count: 1, updatedAt: date).decayedCount(at: stamp)
        // Saturation prevents overflow even with an externally corrupted count.
        records[channelID] = PopularityWatchRecord(count: min(Double.greatestFiniteMagnitude, prior + event), updatedAt: stamp)
        defaults.set(try JSONEncoder().encode(records), forKey: key)
    }

    public func removeAll() {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: key)
    }

    private func read() -> [String: PopularityWatchRecord] {
        guard let data = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: PopularityWatchRecord].self, from: data)) ?? [:]
    }
}
