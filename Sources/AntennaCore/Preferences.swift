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
        static let channelNames = "savedChannelNames"
    }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        defaults.removeObject(forKey: "listedChannels") // left by an earlier test build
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

    /// Stars, pins, recents and the start channel go along when a channel gets a new id: to its known successor, else to
    /// the only row with its saved name when that row is new since `previous`, the last accepted list. An id that fits
    /// nothing stays as it is and counts again when its channel is back. `playing` is followed too, saved or not.
    /// Returns old to new ids; nil when the list is refused.
    @discardableResult
    public func followMovedChannels(in catalog: Catalog, after previous: Catalog? = nil, playing: String? = nil) -> [String: String]? {
        func listed(_ catalog: Catalog) -> Int { catalog.channels.reduce(0) { $0 + ($1.isSeed ? 0 : 1) } }
        // Built-in rows only, or a list that lost over a quarter of its rows at once: nothing says that a channel is gone.
        let count = listed(catalog)
        guard count > 0, count * 4 >= (previous.map(listed) ?? 0) * 3 else { return nil }

        let saved = Set(favorites + pinned + recents + [lastChannelID, playing].compactMap { $0 })
        let oldNames = defaults.dictionary(forKey: Key.channelNames) as? [String: String] ?? [:]
        var names = oldNames.filter { saved.contains($0.key) }
        if let previous, let playing, names[playing] == nil, let name = previous.channel(id: playing)?.name,
           previous.channels.filter({ $0.name == name }).count == 1 { names[playing] = name }
        var present = Set<String>()
        for row in catalog.channels where saved.contains(row.id) {
            present.insert(row.id)
            names[row.id] = row.name
        }
        let wanted = Set(names.values)
        var rows: [String: [String]] = [:]
        for row in catalog.channels where wanted.contains(row.name) { rows[row.name, default: []].append(row.id) }

        var moved: [String: String] = [:]
        let missing = saved.subtracting(present)
        for id in missing { moved[id] = catalog.successor(of: id) }
        if let previous {
            let taken = saved.union(moved.values)
            for (name, ids) in Dictionary(grouping: missing.filter { moved[$0] == nil && names[$0] != nil }, by: { names[$0]! }) {
                guard ids.count == 1, let row = rows[name], row.count == 1, !taken.contains(row[0]),
                      // "@main" stands for a feed the feeds file does not name: when that file is empty, no channel has moved.
                      row[0] != ids[0].prefix(while: { $0 != "@" }) + "@main",
                      previous.channel(id: row[0]) == nil else { continue }
                moved[ids[0]] = row[0]
            }
        }
        for (old, new) in moved {
            names[old] = nil
            guard let name = catalog.channel(id: new)?.name else { continue }
            names[new] = name
            rows[name] = catalog.channels.filter { $0.name == name }.map(\.id)
        }
        // A name that several listed channels share cannot tell later which of them was meant.
        for id in present.union(moved.values) where names[id].flatMap({ rows[$0]?.count }) != 1 { names[id] = nil }
        if names != oldNames { defaults.set(names, forKey: Key.channelNames) }
        guard !moved.isEmpty else { return moved }
        func follow(_ ids: [String]) -> [String] { ids.map { moved[$0] ?? $0 } }
        if favorites.contains(where: { moved[$0] != nil }) { favorites = follow(favorites) }
        if pinned.contains(where: { moved[$0] != nil }) { pinned = follow(pinned) }
        if recents.contains(where: { moved[$0] != nil }) { recents = follow(recents) }
        if let id = lastChannelID, let new = moved[id] { lastChannelID = new }
        return moved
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
