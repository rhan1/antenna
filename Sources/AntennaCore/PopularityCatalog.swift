import Foundation

/// Curated recognition tiers, not audience measurements. Tier 1 is the strongest.
/// JSON is an array of {iptvChannel, tier, preferredFeed?}; IDs identify stations,
/// so a station's regional feeds and bundled seed rows inherit its recognition.
public struct PopularityCatalog: Codable, Sendable {
    public struct Row: Codable, Hashable, Sendable {
        public let iptvChannel: String
        public let tier: Int
        /// Optional editorial preference among this station's feeds (for example English).
        public let preferredFeed: String?

        public init(iptvChannel: String, tier: Int, preferredFeed: String? = nil) {
            self.iptvChannel = iptvChannel
            self.tier = tier
            self.preferredFeed = preferredFeed
        }
    }

    public enum ValidationError: Error, Equatable {
        case invalidChannelID(String)
        case invalidTier(String, Int)
        case duplicateChannelID(String)
    }

    public let rows: [Row]
    private let byID: [String: Row]

    public init(rows: [Row] = []) throws {
        var index: [String: Row] = [:]
        for row in rows {
            guard !row.iptvChannel.isEmpty,
                  row.iptvChannel == row.iptvChannel.trimmingCharacters(in: .whitespacesAndNewlines),
                  !row.iptvChannel.contains("@"), !row.iptvChannel.hasPrefix("stream:") else {
                throw ValidationError.invalidChannelID(row.iptvChannel)
            }
            guard (1...3).contains(row.tier) else {
                throw ValidationError.invalidTier(row.iptvChannel, row.tier)
            }
            guard index.updateValue(row, forKey: row.iptvChannel) == nil else {
                throw ValidationError.duplicateChannelID(row.iptvChannel)
            }
        }
        self.rows = rows
        self.byID = index
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(rows: container.decode([Row].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rows)
    }

    /// The caller supplies the resource URL; loading never accesses the network.
    public static func load(from url: URL) throws -> PopularityCatalog {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    public func row(for channel: Channel) -> Row? {
        Self.stationID(of: channel).flatMap { byID[$0] }
    }

    /// Sorted dangling IDs, for validating a curated list against a fresh catalog.
    public func missingChannelIDs(in channels: [Channel]) -> [String] {
        let listed = Set(channels.compactMap(Self.stationID))
        return rows.map(\.iptvChannel).filter { !listed.contains($0) }.sorted()
    }

    public static func stationID(of channel: Channel) -> String? {
        if let id = channel.iptvChannelID, !id.isEmpty { return id }
        let key = Seed.catalogKey(forSeedID: channel.id) ?? channel.id
        guard !key.hasPrefix("stream:"), let separator = key.firstIndex(of: "@") else { return nil }
        return String(key[..<separator])
    }
}
