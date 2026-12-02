import Foundation

public enum DirectorySort: Sendable { case name, country, hasGuideFirst }
public struct DirectoryFilter: Hashable, Sendable {
    public var searchText: String = ""
    public var favoritesOnly: Bool = false
    public var region: String?
    public var country: String?
    public var subdivision: String?
    public var category: String?
    public var language: String?
    public var minQualityLines: Int?
    public var hasGuideOnly: Bool = false
    public init(searchText: String = "", favoritesOnly: Bool = false, region: String? = nil, country: String? = nil, subdivision: String? = nil, category: String? = nil, language: String? = nil, minQualityLines: Int? = nil, hasGuideOnly: Bool = false) {
        self.searchText = searchText; self.favoritesOnly = favoritesOnly; self.region = region; self.country = country; self.subdivision = subdivision; self.category = category; self.language = language; self.minQualityLines = minQualityLines; self.hasGuideOnly = hasGuideOnly
    }
    public func apply(to channels: [Channel], data: DirectoryData, index: DirectoryIndex, favorites: [String], hasGuide: (Channel) -> Bool, sort: DirectorySort) -> [Channel] {
        let regionCountries = region.map { Set(index.countries(inRegion: $0).map(\.code)) }
        let favoriteOrder = favoritesOnly ? Dictionary(favorites.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { a, _ in a }) : [:]
        let tokens = searchText.split(whereSeparator: { $0.isWhitespace }).map { String($0).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        let countryNames = (!tokens.isEmpty || sort == .country) ? Dictionary(index.regions.flatMap(\.countries).map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a }) : [:]
        var results: [(Channel, Bool)] = []
        for row in channels {
            let details = data.details[row.id]
            let rowCountry = details?.country ?? row.country
            if favoritesOnly && favoriteOrder[row.id] == nil { continue }
            if let country, rowCountry != country { continue }
            if let regionCountries, !regionCountries.contains(rowCountry ?? "") { continue }
            if let subdivision, details?.subdivision != subdivision { continue }
            if let category, !(details?.categories ?? row.categories).contains(category) { continue }
            if let language, !(details?.languages.contains { $0.code == language } ?? false) { continue }
            if let minQualityLines, !row.streams.contains(where: { $0.qualityLines > 0 && $0.qualityLines >= minQualityLines }) { continue }
            let guide = (hasGuideOnly || sort == .hasGuideFirst) ? hasGuide(row) : false
            if hasGuideOnly && !guide { continue }
            if !tokens.isEmpty {
                let haystack = DirectorySearchCache.shared.haystack(for: row, stamp: data.fetchedAt) {
                    let fields = [row.name, rowCountry ?? "", rowCountry.flatMap { countryNames[$0] } ?? "", details?.network ?? "", details?.city ?? ""] + row.altNames + row.categories + (details?.languages.map(\.name) ?? [])
                    return fields.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }.joined(separator: "\u{1}")
                }
                if !tokens.allSatisfy({ haystack.contains($0) }) { continue }
            }
            results.append((row, guide))
        }
        // The catalog is already sorted by name (localized standard order); a plain name sort keeps that order.
        if sort == .name && !favoritesOnly { return results.map(\.0) }
        results.sort { a, b in
            if favoritesOnly { return (favoriteOrder[a.0.id] ?? .max) < (favoriteOrder[b.0.id] ?? .max) }
            if sort == .hasGuideFirst && a.1 != b.1 { return a.1 }
            if sort == .country {
                let ac = countryNames[a.0.country ?? ""] ?? a.0.country ?? "", bc = countryNames[b.0.country ?? ""] ?? b.0.country ?? ""
                if ac != bc { return ac < bc }
            }
            return a.0.name < b.0.name
        }
        return results.map(\.0)
    }
}

/// Folded search text per row, computed once per directory data version (search runs on every keystroke).
final class DirectorySearchCache: @unchecked Sendable {
    static let shared = DirectorySearchCache()
    private let lock = NSLock()
    private var stamp: Date?
    private var values: [String: String] = [:]
    func haystack(for row: Channel, stamp: Date?, make: () -> String) -> String {
        lock.lock(); defer { lock.unlock() }
        if stamp != self.stamp { values.removeAll(keepingCapacity: true); self.stamp = stamp }
        if let v = values[row.id] { return v }
        let v = make(); values[row.id] = v; return v
    }
}
