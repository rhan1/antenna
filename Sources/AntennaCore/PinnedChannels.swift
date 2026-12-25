import Foundation

/// The few channels kept at the left of the hover bar, in the order they were pinned (oldest first).
/// Independent of favorites.
public enum PinnedChannels {
    public static let capacity = 4

    /// Pins an unpinned channel at the end (a fifth pin replaces the oldest) or unpins a pinned one.
    /// Pins whose channel no longer `exists` are dropped first when the new pin needs room.
    public static func toggled(_ id: String, in pinned: [String], exists: (String) -> Bool = { _ in true }) -> [String] {
        if pinned.contains(id) { return pinned.filter { $0 != id } }
        return normalized((pinned.count < capacity ? pinned : pinned.filter(exists)) + [id])
    }

    /// No duplicates; when there are too many, the newest stay.
    public static func normalized(_ pinned: [String]) -> [String] {
        var seen = Set<String>()
        return Array(pinned.filter { seen.insert($0).inserted }.suffix(capacity))
    }
}
