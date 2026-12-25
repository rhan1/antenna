import Foundation

/// Ranks countries for the type-to-filter country picker.
/// Order: exact code ("US") or alias ("UK", "USA"), then name prefix, then word prefix, then substring.
public enum CountryMatcher {
    static let aliases: [String: String] = [
        "GB": "UK", "USA": "US", "AMERICA": "US", "BRITAIN": "UK", "ENGLAND": "UK", "UAE": "AE",
        "KOREA": "KR", "HOLLAND": "NL", "RUSSIA": "RU", "VIETNAM": "VN", "TURKEY": "TR", "MACAU": "MO", "BURMA": "MM",
    ]

    /// The list's country code when `query` is one of the shortcuts, for the channel searches.
    static func shortcutCode(_ query: String) -> String? {
        aliases[fold(query.trimmingCharacters(in: .whitespaces)).uppercased()]
    }

    public typealias Option = (code: String, name: String, flag: String, count: Int)

    public static func rank(_ options: [Option], query: String) -> [Option] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        if q.isEmpty { return options }
        let upper = q.uppercased()
        let aliasCode = aliases[upper]
        let aliasPrefixCodes: Set<String> = upper.count >= 2
            ? Set(aliases.compactMap { $0.key.count > 2 && $0.key.hasPrefix(upper) ? $0.value : nil })
            : []
        var scored: [(Int, Int, Option)] = []
        for (i, o) in options.enumerated() {
            let name = fold(o.name)
            let code = o.code.uppercased()
            let score: Int
            if code == upper || code == aliasCode { score = 0 }
            else if name.hasPrefix(q) { score = 1 }
            else if name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "(" }).contains(where: { $0.hasPrefix(q) })
                || aliasPrefixCodes.contains(code) { score = 2 }
            else if name.contains(q) { score = 3 }
            else { continue }
            scored.append((score, i, o))
        }
        return scored.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}
