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
    /// The country the guide starts on, until someone picks a country or region.
    public static let defaultCountry = "US"
    /// What the guide lists while nobody has picked a country or region: the default country. Favorites and search still cover every country.
    public func withDefaultCountry() -> DirectoryFilter {
        guard country == nil, region == nil, !favoritesOnly, searchText.isEmpty else { return self }
        var filter = self
        filter.country = Self.defaultCountry
        return filter
    }
    public func apply(to channels: [Channel], data: DirectoryData, index: DirectoryIndex, favorites: [String], hasGuide: (Channel) -> Bool, sort: DirectorySort, verifiedLines: (Channel) -> Int? = { _ in nil }) -> [Channel] {
        var regionCountries: Set<String>?
        if let region {
            var codes = Set<String>()
            for node in index.countries(inRegion: region) { codes.insert(node.code) }
            regionCountries = codes
        }
        var favoriteOrder: [String: Int] = [:]
        if favoritesOnly {
            for (offset, id) in favorites.enumerated() where favoriteOrder[id] == nil { favoriteOrder[id] = offset }
        }
        var tokens: [String] = []
        var tokenShortcuts: [String?] = []
        for part in searchText.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(part).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            tokens.append(token)
            tokenShortcuts.append(CountryMatcher.shortcutCode(token))
        }
        var countryNames: [String: String] = [:]
        if !tokens.isEmpty || sort == .country {
            for regionNode in index.regions {
                for node in regionNode.countries where countryNames[node.code] == nil { countryNames[node.code] = node.name }
            }
        }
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
            if let minQualityLines, effectiveLines(row, verified: verifiedLines(row)) < minQualityLines { continue }
            let guide = (hasGuideOnly || sort == .hasGuideFirst) ? hasGuide(row) : false
            if hasGuideOnly && !guide { continue }
            if !tokens.isEmpty {
                let haystack = DirectorySearchCache.shared.haystack(for: row, stamp: data.fetchedAt) {
                    var fields: [String] = [row.name, rowCountry ?? ""]
                    if let code = rowCountry, let countryName = countryNames[code] { fields.append(countryName) }
                    fields.append(details?.network ?? "")
                    fields.append(details?.city ?? "")
                    fields.append(contentsOf: row.altNames)
                    fields.append(contentsOf: row.categories)
                    if let languages = details?.languages { for language in languages { fields.append(language.name) } }
                    var folded: [String] = []
                    for field in fields { folded.append(field.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)) }
                    return folded.joined(separator: "\u{1}")
                }
                if !zip(tokens, tokenShortcuts).allSatisfy({ token, code in
                    haystack.contains(token) || (code != nil && rowCountry == code)
                }) { continue }
            }
            results.append((row, guide))
        }
        // The catalog is already sorted by name (localized standard order); a plain name sort keeps that order.
        if sort == .name && !favoritesOnly { return results.map(\.0) }
        results.sort { a, b in
            if favoritesOnly { return (favoriteOrder[a.0.id] ?? .max) < (favoriteOrder[b.0.id] ?? .max) }
            if sort == .hasGuideFirst && a.1 != b.1 { return a.1 }
            if sort == .country {
                let aCode: String = a.0.country ?? ""
                let bCode: String = b.0.country ?? ""
                let ac: String = countryNames[aCode] ?? aCode
                let bc: String = countryNames[bCode] ?? bCode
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
