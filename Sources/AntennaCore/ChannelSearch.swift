import Foundation

public enum ChannelSearch {
    /// Catalog metadata supplies the country needed for routing. Title-only stream rows are a fallback.
    public static func preferred(named name: String, in channels: [Channel]) -> Channel? {
        let matches = channels.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        return matches.first { channel in
            guard let country = channel.country else { return false }
            return country.utf8.count == 2 && normalizedCountryCode(country).utf8.allSatisfy { (65...90).contains($0) }
        } ?? matches.first
    }

    public static func filter(_ channels: [Channel], query: String, countries: [CatalogCountry] = [], categories: [CatalogCategory] = []) -> [Channel] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return channels }
        func fold(_ value: String) -> String { value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
        let countryNames = Dictionary(countries.map { ($0.code, $0.name) }, uniquingKeysWith: { first, _ in first })
        let categoryNames = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let foldedTokens = tokens.map(fold)
        let full = fold(trimmed)
        var groups = [[Channel]](repeating: [], count: 3)
        for row in channels {
            let fields = [row.name] + row.altNames + [row.country ?? "", row.country.flatMap { countryNames[$0] } ?? ""] + row.categories + row.categories.compactMap { categoryNames[$0] }
            let values = fields.map(fold)
            guard foldedTokens.allSatisfy({ token in values.contains { $0.contains(token) } }) else { continue }
            let name = fold(row.name)
            groups[name.hasPrefix(full) ? 0 : (name.contains(full) ? 1 : 2)].append(row)
        }
        return groups.flatMap { $0 }
    }
}
