import Foundation

/// Most recently watched first, using the same history as Preferences.
public enum RecentChannels {
    public static let capacity = 30

    public static func noteWatched(_ id: String, recents: [String]) -> [String] {
        normalized([id] + recents)
    }

    public static func normalized(_ recents: [String]) -> [String] {
        var seen = Set<String>()
        return Array(recents.filter { seen.insert($0).inserted }.prefix(capacity))
    }

    /// Favorites fill only a short history, after recents and in favorite order. Pinned channels have their own pills.
    public static func barItems(recents: [String], favorites: [String], pinned: [String] = [], current: String?,
                                limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        var items = normalized(recents).filter { $0 != current && !pinned.contains($0) }
        if items.count < 3 {
            var seen = Set(items)
            for id in favorites where id != current && !pinned.contains(id) && seen.insert(id).inserted {
                items.append(id)
                if items.count == 3 { break }
            }
        }
        return Array(items.prefix(limit))
    }
}
