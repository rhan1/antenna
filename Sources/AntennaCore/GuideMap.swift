import Foundation

/// Mapping from an iptv-org channel (and optional feed) to an XMLTV guide source and source channel ID.
public struct GuideMap: Codable, Hashable, Sendable {
    /// One ordered mapping row from `guide-map.json`.
    public struct Row: Codable, Hashable, Sendable {
        public let iptvChannel: String
        public let feed: String?
        public let source: String
        public let sourceChannel: String

        public init(iptvChannel: String, feed: String?, source: String, sourceChannel: String) {
            self.iptvChannel = iptvChannel
            self.feed = feed
            self.source = source
            self.sourceChannel = sourceChannel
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

    // Note: iptv-org feeds.json lists two feeds for BloombergOriginals.us ("SD" and "US"),
    // so guide-map.json has one row for each rather than collapsing them to null: both carry the same programs
    // (picture and listing compared 2026-12-25). Other editions stay without a listing.
    public let rows: [Row]
    private let rowsByChannel: [String: [Row]]

    public init(rows: [Row] = []) {
        self.rows = rows
        self.rowsByChannel = Dictionary(grouping: rows, by: \.iptvChannel)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let decoded = try container.decode([Row].self)
        self.init(rows: decoded)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rows)
    }

    /// Loads a guide map JSON array from disk.
    public static func load(from url: URL) throws -> GuideMap {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GuideMap.self, from: data)
    }

    /// Extracts the feed identifier from a channel ID (`"<iptvChannel>@<feed>"`),
    /// resolving seed channels through `Seed.catalogKey(forSeedID:)`.
    public static func feedID(of channel: Channel) -> String? {
        let key: String
        if channel.isSeed {
            key = Seed.catalogKey(forSeedID: channel.id) ?? channel.id
        } else {
            key = channel.id
        }
        guard let atIndex = key.firstIndex(of: "@") else { return nil }
        let feed = String(key[key.index(after: atIndex)...])
        return feed.isEmpty ? nil : feed
    }

    /// All mapping rows matching `channel`, in map preference order.
    public func matchingRows(for channel: Channel) -> [Row] {
        guard let channelID = channel.iptvChannelID,
              let candidates = rowsByChannel[channelID] else {
            return []
        }
        let channelFeed = Self.feedID(of: channel)
        return candidates.filter { $0.feed == nil || $0.feed == channelFeed }
    }

    /// Returns `true` when at least one row in the map matches `channel`.
    public func hasMatch(for channel: Channel) -> Bool {
        guard let channelID = channel.iptvChannelID,
              let candidates = rowsByChannel[channelID] else {
            return false
        }
        let channelFeed = Self.feedID(of: channel)
        return candidates.contains { $0.feed == nil || $0.feed == channelFeed }
    }

    /// Distinct source codes referenced by this map, in first-appearance order.
    public var referencedSourceCodes: [String] {
        var seen = Set<String>()
        var codes: [String] = []
        for row in rows where seen.insert(row.source).inserted {
            codes.append(row.source)
        }
        return codes
    }
}
