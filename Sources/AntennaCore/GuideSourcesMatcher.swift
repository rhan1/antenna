import Foundation

/// How a row in `Resources/guide-map.json` was established.
public enum GuideMatchMethod: String, Codable, Hashable, Sendable {
    /// Hand-verified source mapping (takes precedence over automated rows).
    case verified
    /// Source channel ID appears verbatim (with non-alphanumeric boundaries) in an iptv-org stream URL.
    case id
    /// Normalized channel name and country match uniquely on both the catalog and source sides.
    case name
}

/// One mapping row in `Resources/guide-map.json`, including its matching method.
public struct GuideSourceMapRow: Codable, Hashable, Sendable {
    public let iptvChannel: String
    public let feed: String?
    public let source: String
    public let sourceChannel: String
    public let method: GuideMatchMethod

    public init(
        iptvChannel: String,
        feed: String?,
        source: String,
        sourceChannel: String,
        method: GuideMatchMethod = .verified
    ) {
        self.iptvChannel = iptvChannel
        self.feed = feed
        self.source = source
        self.sourceChannel = sourceChannel
        self.method = method
    }

    private enum CodingKeys: String, CodingKey {
        case iptvChannel
        case feed
        case source
        case sourceChannel
        case method
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        iptvChannel = try c.decode(String.self, forKey: .iptvChannel)
        feed = try c.decodeIfPresent(String.self, forKey: .feed)
        source = try c.decode(String.self, forKey: .source)
        sourceChannel = try c.decode(String.self, forKey: .sourceChannel)
        method = try c.decodeIfPresent(GuideMatchMethod.self, forKey: .method) ?? .verified
    }

    public func toGuideMapRow() -> GuideMap.Row {
        GuideMap.Row(iptvChannel: iptvChannel, feed: feed, source: source, sourceChannel: sourceChannel)
    }

    /// Returns whether this mapping row applies to `channel`.
    public func matches(_ channel: Channel) -> Bool {
        matches(channel, feedID: GuideMap.feedID(of: channel))
    }

    /// Returns whether this mapping row applies to `channel` with a precomputed feed ID.
    public func matches(_ channel: Channel, feedID: String?) -> Bool {
        guard let channelID = channel.iptvChannelID, iptvChannel == channelID else {
            return false
        }
        return feed == nil || feed == feedID
    }
}

/// Extended guide map retaining each row's match method and supporting on-demand source lookup.
public struct GuideSourceMap: Codable, Hashable, Sendable {
    public let rows: [GuideSourceMapRow]
    /// Addresses that came with the list; they win over the built-in ones, which can be older.
    public let addresses: [String: URL]
    private let rowsByChannel: [String: [GuideSourceMapRow]]

    public init(rows: [GuideSourceMapRow] = [], addresses: [String: URL] = [:]) {
        self.rows = rows
        self.addresses = addresses
        self.rowsByChannel = Dictionary(grouping: rows, by: \.iptvChannel)
    }

    public init(from decoder: Decoder) throws {
        let file = try GuideListFile<GuideSourceMapRow>(from: decoder)
        self.init(rows: file.guides, addresses: file.sources.compactMapValues(GuideListUpdate.address))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rows)
    }

    public static func load(from url: URL) throws -> GuideSourceMap {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GuideSourceMap.self, from: data)
    }

    /// Converts to the legacy `GuideMap` representation used by `GuideSnapshot`.
    public func toGuideMap() -> GuideMap {
        GuideMap(rows: rows.map { $0.toGuideMapRow() })
    }

    /// All mapping rows matching `channel`, in map preference order.
    public func matchingRows(for channel: Channel) -> [GuideSourceMapRow] {
        guard let channelID = channel.iptvChannelID,
              let candidates = rowsByChannel[channelID] else {
            return []
        }
        let channelFeed = GuideMap.feedID(of: channel)
        return candidates.filter { $0.feed == nil || $0.feed == channelFeed }
    }

    /// Returns `true` when at least one row in the map matches `channel`.
    public func hasMatch(for channel: Channel) -> Bool {
        guard let channelID = channel.iptvChannelID,
              let candidates = rowsByChannel[channelID] else {
            return false
        }
        let channelFeed = GuideMap.feedID(of: channel)
        return candidates.contains { $0.feed == nil || $0.feed == channelFeed }
    }

    /// Distinct source codes required by `channels`, in map preference order.
    public func sourceCodes(for channels: [Channel]) -> [String] {
        var seen = Set<String>()
        var codes: [String] = []
        for channel in channels {
            for row in matchingRows(for: channel) where seen.insert(row.source).inserted {
                codes.append(row.source)
            }
        }
        return codes
    }

    /// Row counts grouped by `GuideMatchMethod`.
    public func countsByMethod() -> [GuideMatchMethod: Int] {
        var counts: [GuideMatchMethod: Int] = [:]
        for row in rows {
            counts[row.method, default: 0] += 1
        }
        return counts
    }
}

/// Deterministic channel-to-XMLTV matching rules mirroring `scripts/build-guide-map.py`.
///
/// Precedence:
/// 1. Verified rows are always preserved and win any conflict.
/// 2. `id` match: source channel ID (length >= 8) appears verbatim in a stream URL with non-alphanumeric boundaries.
/// 3. `name` match: normalized name and normalized country match and are unique on both the catalog side and the source side.
///    Any ambiguous or one-sided-duplicate name is dropped.
public enum GuideSourcesMatcher {
    public struct CatalogEntry: Hashable, Sendable {
        public let iptvChannel: String
        public let feed: String?
        public let name: String
        public let country: String?
        public let streamURLs: [String]

        public init(
            iptvChannel: String,
            feed: String? = nil,
            name: String,
            country: String?,
            streamURLs: [String] = []
        ) {
            self.iptvChannel = iptvChannel
            self.feed = feed
            self.name = name
            self.country = country
            self.streamURLs = streamURLs
        }
    }

    public struct SourceChannelEntry: Hashable, Sendable {
        public let source: String
        public let sourceChannel: String
        public let displayName: String
        public let country: String?
        /// Provider grouping metadata. Uniqueness is checked across all providers.
        public let duplicateGroup: String?

        public init(
            source: String,
            sourceChannel: String,
            displayName: String,
            country: String?,
            duplicateGroup: String? = nil
        ) {
            self.source = source
            self.sourceChannel = sourceChannel
            self.displayName = displayName
            self.country = country
            self.duplicateGroup = duplicateGroup
        }
    }

    private struct NameCountryKey: Hashable {
        let name: String
        let country: String
    }

    private struct FeedKey: Hashable {
        let iptvChannel: String
        let feed: String?
    }

    /// Normalizes ISO country codes so `GB` and `UK` compare equal (matching iptv-org's `"UK"` convention).
    public static func normalizeCountry(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "GB" { return "UK" }
        return trimmed
    }

    /// Normalizes a channel display name for strict equality matching.
    ///
    /// Strips a trailing synthetic country tag (such as Open-EPG's `.uk` / `.us` / `.ca`) when `stripCountrySuffix`
    /// matches, folds Unicode diacritics, maps `&` to `and` and `+` to `plus`, replaces other punctuation with
    /// single spaces, and lowercases. Keeps non-Latin letters and digits so international names never collapse.
    public static func normalizeName(_ raw: String, stripCountrySuffix: String? = nil) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawSuffix = stripCountrySuffix?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawSuffix.isEmpty {
            var suffixes = [".\(rawSuffix)"]
            if rawSuffix == "uk" { suffixes.append(".gb") }
            if rawSuffix == "gb" { suffixes.append(".uk") }
            let lower = text.lowercased()
            for suffix in suffixes where lower.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
                break
            }
        }

        // Fold diacritics while preserving base Unicode letters (including Cyrillic, CJK, Arabic, Korean, Greek).
        let decomposed = text.decomposedStringWithCompatibilityMapping
        var expanded = ""
        expanded.reserveCapacity(decomposed.count + 8)
        for scalar in decomposed.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            switch scalar {
            case "&":
                expanded.append(" and ")
            case "+":
                expanded.append(" plus ")
            default:
                if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                    expanded.unicodeScalars.append(scalar)
                } else {
                    expanded.append(" ")
                }
            }
        }

        return expanded
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// Returns `true` when `sourceChannelID` (at least 8 characters) appears verbatim in `streamURL`
    /// surrounded by non-alphanumeric boundaries (or string start/end).
    public static func idAppearsInURL(sourceChannelID: String, streamURL: String) -> Bool {
        guard sourceChannelID.count >= 8 else { return false }
        var searchStart = streamURL.startIndex
        while let range = streamURL.range(of: sourceChannelID, options: [], range: searchStart..<streamURL.endIndex) {
            let leftOK: Bool = {
                guard range.lowerBound > streamURL.startIndex else { return true }
                let prev = streamURL[streamURL.index(before: range.lowerBound)]
                return !isASCIIAlphanumeric(prev)
            }()
            let rightOK: Bool = {
                guard range.upperBound < streamURL.endIndex else { return true }
                let next = streamURL[range.upperBound]
                return !isASCIIAlphanumeric(next)
            }()
            if leftOK && rightOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isASCIIAlphanumeric(_ c: Character) -> Bool {
        guard let ascii = c.asciiValue else { return false }
        return (ascii >= 48 && ascii <= 57) || (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    }

    /// Generates guide map rows from `catalog` and `sources`, preserving `verifiedRows` with conflict precedence.
    ///
    /// Sources are evaluated in the order they first appear in `sources`.
    public static func match(
        catalog: [CatalogEntry],
        sources: [SourceChannelEntry],
        verifiedRows: [GuideSourceMapRow] = [],
        stripSourceCountrySuffix: Bool = false
    ) -> [GuideSourceMapRow] {
        var result: [GuideSourceMapRow] = verifiedRows
        var verifiedWildcardChannels = Set<String>()
        var verifiedFeedKeys = Set<FeedKey>()
        for row in verifiedRows {
            if let feed = row.feed {
                verifiedFeedKeys.insert(FeedKey(iptvChannel: row.iptvChannel, feed: feed))
            } else {
                verifiedWildcardChannels.insert(row.iptvChannel)
            }
        }

        func isCoveredByVerified(_ entry: CatalogEntry) -> Bool {
            if verifiedWildcardChannels.contains(entry.iptvChannel) { return true }
            if let feed = entry.feed, verifiedFeedKeys.contains(FeedKey(iptvChannel: entry.iptvChannel, feed: feed)) {
                return true
            }
            return false
        }

        var matchedFeedKeys = Set<FeedKey>()

        // 1. Exact ID matching against stream URLs.
        let idEligibleSources = sources.filter { $0.sourceChannel.count >= 8 }
        for entry in catalog {
            guard !isCoveredByVerified(entry), !entry.streamURLs.isEmpty else { continue }
            let feedKey = FeedKey(iptvChannel: entry.iptvChannel, feed: entry.feed)
            if matchedFeedKeys.contains(feedKey) { continue }
            var found: SourceChannelEntry?
            outer: for src in idEligibleSources {
                for url in entry.streamURLs {
                    if idAppearsInURL(sourceChannelID: src.sourceChannel, streamURL: url) {
                        found = src
                        break outer
                    }
                }
            }
            if let src = found {
                result.append(GuideSourceMapRow(
                    iptvChannel: entry.iptvChannel,
                    feed: entry.feed,
                    source: src.source,
                    sourceChannel: src.sourceChannel,
                    method: .id
                ))
                matchedFeedKeys.insert(feedKey)
            }
        }

        var catalogByName: [NameCountryKey: [CatalogEntry]] = [:]
        for entry in catalog {
            guard let country = normalizeCountry(entry.country) else { continue }
            let name = normalizeName(entry.name)
            guard name.count >= 2 else { continue }
            catalogByName[NameCountryKey(name: name, country: country), default: []].append(entry)
        }

        var sourcesByName: [NameCountryKey: [SourceChannelEntry]] = [:]
        for source in sources {
            guard let country = normalizeCountry(source.country) else { continue }
            let suffix = stripSourceCountrySuffix ? country : nil
            let name = normalizeName(source.displayName, stripCountrySuffix: suffix)
            guard name.count >= 2 else { continue }
            sourcesByName[NameCountryKey(name: name, country: country), default: []].append(source)
        }

        for key in catalogByName.keys.sorted(by: { ($0.country, $0.name) < ($1.country, $1.name) }) {
            guard let entries = catalogByName[key], entries.count == 1,
                  let sources = sourcesByName[key], sources.count == 1 else { continue }
            let entry = entries[0], source = sources[0]
            let feedKey = FeedKey(iptvChannel: entry.iptvChannel, feed: entry.feed)
            guard !isCoveredByVerified(entry), !matchedFeedKeys.contains(feedKey) else { continue }
            result.append(GuideSourceMapRow(
                iptvChannel: entry.iptvChannel, feed: entry.feed, source: source.source,
                sourceChannel: source.sourceChannel, method: .name
            ))
        }

        return result
    }
}
