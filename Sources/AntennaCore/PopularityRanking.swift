import Foundation

/// All inputs to ranking are values. Capture now and history once per refresh;
/// no ranking operation reads preferences, the clock, a bundle, or the network.
public struct PopularityContext: Sendable {
    public var favorites: [String]
    public var watched: [String: PopularityWatchRecord]
    public var popular: PopularityCatalog
    /// Exact catalog row IDs, since guide coverage can differ by feed.
    public var guideChannelIDs: Set<String>
    /// Exact row IDs; unknown availability should not be included here.
    public var unavailableChannelIDs: Set<String>
    public var now: Date

    public init(favorites: [String] = [], watched: [String: PopularityWatchRecord] = [:],
                popular: PopularityCatalog, guideChannelIDs: Set<String> = [],
                unavailableChannelIDs: Set<String> = [], now: Date) {
        self.favorites = favorites
        self.watched = watched
        self.popular = popular
        self.guideChannelIDs = guideChannelIDs
        self.unavailableChannelIDs = unavailableChannelIDs
        self.now = now
    }
}

public enum PopularityRanking {
    public enum MatchTier: Int, Comparable, Sendable {
        case exact, prefix, wordPrefix, contains, metadata
        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Weights, largest first: favorite 1,000,000; decayed watch count mapped to
    /// [0, 10,000); curated tier 300/200/100 (preferred feed +25); streams [0, 10];
    /// guide 2; logo 1. Stream count is logarithmic and capped at 1,023 streams.
    /// Recent watch weight is 10,000*c/(c+1), so repetition cannot beat a favorite.
    public static func score(_ channel: Channel, context: PopularityContext) -> Double {
        score(channel, context: context, isFavorite: context.favorites.contains(channel.id))
    }

    private static func score(_ channel: Channel, context: PopularityContext, isFavorite: Bool) -> Double {
        var result = isFavorite ? 1_000_000.0 : 0
        let count = context.watched[channel.id]?.decayedCount(at: context.now) ?? 0
        result += 10_000 * (count / (1 + count))
        if let row = context.popular.row(for: channel) {
            result += Double(4 - row.tier) * 100
            if let preferred = row.preferredFeed, GuideMap.feedID(of: channel) == preferred { result += 25 }
        }
        result += log2(1 + Double(min(1_023, channel.streams.count)))
        if context.guideChannelIDs.contains(channel.id) { result += 2 }
        if channel.logoURL != nil { result += 1 }
        return result
    }

    /// Name matching uses exact / prefix / word-prefix / contains tiers. All
    /// query tokens must match; alternate names, country, categories, and injected
    /// directory fields retain the existing search's metadata fallback.
    public static func matchTier(for channel: Channel, query: String, additionalFields: [String] = []) -> MatchTier? {
        let query = foldQuery(query)
        let tokens = query.split(separator: " ").map(String.init)
        return matchTier(name: fold(channel.name), channel: channel, query: query,
                         tokens: tokens, tokenShortcuts: tokens.map(CountryMatcher.shortcutCode),
                         additionalFields: additionalFields)
    }

    /// Apply active guide filters before calling this API. With empty search,
    /// favorites keep the owner's order, then popularity, then name. For search,
    /// exact/prefix/word-prefix form a strong-name group, sorted by popularity
    /// then tier: a recognized prefix can outrank an obscure exact match.
    /// Contains and metadata matches follow, each sorted by popularity.
    /// Unavailable rows always come last, including favorites in quick switch.
    /// additionalSearchFields allows callers to include directory country names,
    /// languages, and other fields without introducing I/O into ranking.
    public static func rank(_ channels: [Channel], query: String = "", context: PopularityContext,
                            additionalSearchFields: [String: [String]] = [:], limit: Int? = nil) -> [Channel] {
        if let limit, limit <= 0 { return [] }
        let query = foldQuery(query)
        let tokens = query.split(separator: " ").map(String.init)
        let tokenShortcuts = tokens.map(CountryMatcher.shortcutCode)
        let favoriteOrder = Dictionary(context.favorites.enumerated().map { ($0.element, $0.offset) },
                                       uniquingKeysWith: { first, _ in first })
        let matches = channels.compactMap { channel -> Candidate? in
            let name = fold(channel.name)
            let tier: MatchTier
            if query.isEmpty { tier = .exact }
            else {
                guard let match = matchTier(name: name, channel: channel, query: query,
                                           tokens: tokens, tokenShortcuts: tokenShortcuts,
                                           additionalFields: additionalSearchFields[channel.id] ?? []) else { return nil }
                tier = match
            }
            return Candidate(channel: channel, name: name, tier: tier,
                             score: score(channel, context: context, isFavorite: favoriteOrder[channel.id] != nil),
                             favoriteOrder: query.isEmpty ? favoriteOrder[channel.id] : nil,
                             unavailable: context.unavailableChannelIDs.contains(channel.id))
        }.sorted(by: Candidate.precedes)
        return matches.prefix(limit ?? matches.count).map(\.channel)
    }

    private struct Candidate {
        let channel: Channel
        let name: String
        let tier: MatchTier
        let score: Double
        let favoriteOrder: Int?
        let unavailable: Bool
        var group: Int { tier.rawValue <= MatchTier.wordPrefix.rawValue ? 0 : tier.rawValue }

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.unavailable != rhs.unavailable { return !lhs.unavailable }
            if lhs.favoriteOrder != rhs.favoriteOrder {
                return (lhs.favoriteOrder ?? .max) < (rhs.favoriteOrder ?? .max)
            }
            if lhs.group != rhs.group { return lhs.group < rhs.group }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            let order = lhs.name.compare(rhs.name, options: .numeric, locale: Locale(identifier: "en_US_POSIX"))
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.channel.id < rhs.channel.id
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func foldQuery(_ query: String) -> String {
        fold(query).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func matchTier(name: String, channel: Channel, query: String, tokens: [String],
                                  tokenShortcuts: [String?], additionalFields: [String]) -> MatchTier? {
        guard !query.isEmpty else { return .exact }
        if name == query { return .exact }
        if name.hasPrefix(query) { return .prefix }
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if tokens.allSatisfy({ token in words.contains { $0.hasPrefix(token) } }) { return .wordPrefix }
        if tokens.allSatisfy({ name.contains($0) }) { return .contains }
        let others = (channel.altNames + [channel.country ?? ""] + channel.categories + additionalFields).map(fold)
        if zip(tokens, tokenShortcuts).allSatisfy({ token, code in
            name.contains(token) || (code != nil && channel.country == code) || others.contains { $0.contains(token) }
        }) { return .metadata }
        return nil
    }
}
