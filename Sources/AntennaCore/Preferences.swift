import CoreGraphics
import Foundation

/// User settings, backed by an injectable UserDefaults suite (self-test and unit tests use a temporary suite).
public final class Preferences: @unchecked Sendable {
    public let defaults: UserDefaults
    public static let maxRecents = RecentChannels.capacity

    private enum Key {
        static let favorites = "favorites"
        static let lastChannel = "lastChannel"
        static let muted = "muted"
        static let volume = "volume"
        static let recents = "recents"
        static let pinned = "pinned"
        static let frame = "playerFrame"
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        migrateFirstLaunchReference()
    }

    /// Rewrite the retired seed identity once, preserving order and removing alias duplicates.
    private func migrateFirstLaunchReference() {
        let migrationKey = "catalogLaunchReferenceMigrated"
        guard !defaults.bool(forKey: migrationKey) else { return }
        let oldID = "bloomberg-plus"
        if defaults.string(forKey: Key.lastChannel) == oldID {
            defaults.set(Seed.firstLaunchChannelID, forKey: Key.lastChannel)
        }
        for key in [Key.favorites, Key.recents] {
            if let ids = defaults.stringArray(forKey: key) {
                defaults.set(Self.dedup(ids.map { $0 == oldID ? Seed.firstLaunchChannelID : $0 }), forKey: key)
            }
        }
        defaults.set(true, forKey: migrationKey)
    }

    public var favorites: [String] {
        get { defaults.stringArray(forKey: Key.favorites) ?? Seed.favoriteIDs }
        set { defaults.set(Self.dedup(newValue), forKey: Key.favorites) }
    }

    /// The channel that last started playing; nil before the first launch.
    public var lastChannelID: String? {
        get { defaults.string(forKey: Key.lastChannel) }
        set { defaults.set(newValue, forKey: Key.lastChannel) }
    }

    public var muted: Bool {
        get { defaults.bool(forKey: Key.muted) }
        set { defaults.set(newValue, forKey: Key.muted) }
    }

    public var batmanOverrides: [Int: String] {
        get {
            let values = defaults.dictionary(forKey: "batmanLineupOverrides") as? [String: String] ?? [:]
            return values.reduce(into: [:]) { result, pair in
                if let key = Int(pair.key) { result[key] = pair.value }
            }
        }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: "batmanLineupOverrides") }
            else { defaults.set(Dictionary(uniqueKeysWithValues: newValue.map { (String($0.key), $0.value) }), forKey: "batmanLineupOverrides") }
        }
    }

    public var batmanCaptions: Bool {
        get { defaults.bool(forKey: "batmanCaptions") }
        set { defaults.set(newValue, forKey: "batmanCaptions") }
    }

    /// 0...1, defaults to 1.
    public var volume: Float {
        get { defaults.object(forKey: Key.volume) == nil ? 1 : min(1, max(0, defaults.float(forKey: Key.volume))) }
        set { defaults.set(min(1, max(0, newValue)), forKey: Key.volume) }
    }

    public var recents: [String] {
        get { RecentChannels.normalized(defaults.stringArray(forKey: Key.recents) ?? []) }
        set { defaults.set(RecentChannels.normalized(newValue), forKey: Key.recents) }
    }

    /// Channels pinned to the hover bar, oldest pin first.
    public var pinned: [String] {
        get { PinnedChannels.normalized(defaults.stringArray(forKey: Key.pinned) ?? []) }
        set { defaults.set(PinnedChannels.normalized(newValue), forKey: Key.pinned) }
    }

    public func togglePinned(_ id: String) { pinned = PinnedChannels.toggled(id, in: pinned) }

    /// Saved player frame in global top-left-origin coordinates.
    public var savedFrame: CGRect? {
        get {
            guard let a = defaults.array(forKey: Key.frame) as? [Double], a.count == 4 else { return nil }
            return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
        }
        set {
            if let r = newValue {
                defaults.set([Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)], forKey: Key.frame)
            } else {
                defaults.removeObject(forKey: Key.frame)
            }
        }
    }

    public func isFavorite(_ id: String) -> Bool { favorites.contains(id) }

    public func toggleFavorite(_ id: String) {
        var f = favorites
        if let i = f.firstIndex(of: id) { f.remove(at: i) } else { f.append(id) }
        favorites = f
    }

    /// Move favorites (List.onMove semantics: `offsets` are source indices, `destination` is the insertion index before removal).
    public func moveFavorites(from offsets: IndexSet, to destination: Int) {
        var f = favorites
        let moving = offsets.sorted().filter { $0 < f.count }.map { f[$0] }
        let before = offsets.filter { $0 < destination }.count
        for i in offsets.sorted(by: >) where i < f.count { f.remove(at: i) }
        let insertAt = min(max(0, destination - before), f.count)
        f.insert(contentsOf: moving, at: insertAt)
        favorites = f
    }

    /// Called every time a channel starts: it becomes the launch channel and the top recent.
    public func noteWatched(_ id: String) {
        lastChannelID = id
        recents = RecentChannels.noteWatched(id, recents: recents)
    }

    /// Launch rule: the last channel watched when the catalog still has it; on the very first launch, or when
    /// that channel no longer exists, the catalog launch reference; else the first built-in channel.
    public func launchChannel(in catalog: Catalog) -> Channel? {
        lastChannelID.flatMap { catalog.channel(id: $0) } ?? catalog.channel(id: Seed.defaultChannelID) ?? catalog.channels.first
    }

    private static func dedup(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
