import Foundation
import os

public enum QuickSwitchRanking {
    private struct FoldedText: Sendable {
        let text: String
        let ascii: [UInt8]?

        init(_ folded: String) {
            self.text = folded
            if folded.utf8.allSatisfy({ $0 < 0x80 }) {
                self.ascii = Array(folded.utf8)
            } else {
                self.ascii = nil
            }
        }

        @_optimize(speed)
        func contains(_ needle: FoldedText) -> Bool {
            if let haystack = ascii, let needleBytes = needle.ascii {
                return Self.asciiContains(haystack, needleBytes)
            }
            return text.contains(needle.text)
        }

        @_optimize(speed)
        func hasPrefix(_ needle: FoldedText) -> Bool {
            if let haystack = ascii, let needleBytes = needle.ascii {
                return haystack.count >= needleBytes.count && haystack.starts(with: needleBytes)
            }
            return text.hasPrefix(needle.text)
        }

        @_optimize(speed)
        private static func asciiContains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
            let n = needle.count
            if n == 0 { return true }
            let h = haystack.count
            if n > h { return false }
            let first = needle[0]
            let limit = h - n
            var i = 0
            while i <= limit {
                if haystack[i] == first {
                    var j = 1
                    while j < n && haystack[i + j] == needle[j] {
                        j += 1
                    }
                    if j == n { return true }
                }
                i += 1
            }
            return false
        }
    }

    private struct FoldedChannel: Sendable {
        let rawName: String
        let rawAltNames: [String]
        let rawCountry: String?
        let rawCategories: [String]
        let name: FoldedText
        let nameLength: Int
        let nameWords: [FoldedText]
        let otherFields: [FoldedText]

        init(channel: Channel) {
            self.rawName = channel.name
            self.rawAltNames = channel.altNames
            self.rawCountry = channel.country
            self.rawCategories = channel.categories

            let foldedName = QuickSwitchRanking.fold(channel.name)
            self.name = FoldedText(foldedName)
            self.nameLength = channel.name.count

            var words: [String] = []
            var seenWords = Set<String>()
            for part in foldedName.split(whereSeparator: { $0.isWhitespace }) {
                let s = String(part)
                if seenWords.insert(s).inserted { words.append(s) }
            }
            for part in foldedName.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let s = String(part)
                if seenWords.insert(s).inserted { words.append(s) }
            }
            self.nameWords = words.map(FoldedText.init)

            var others: [FoldedText] = []
            others.reserveCapacity(channel.altNames.count + channel.categories.count + 1)
            for alt in channel.altNames where !alt.isEmpty {
                others.append(FoldedText(QuickSwitchRanking.fold(alt)))
            }
            if let country = channel.country, !country.isEmpty {
                others.append(FoldedText(QuickSwitchRanking.fold(country)))
            }
            for category in channel.categories where !category.isEmpty {
                others.append(FoldedText(QuickSwitchRanking.fold(category)))
            }
            self.otherFields = others
        }

        @_optimize(speed)
        func matches(_ channel: Channel) -> Bool {
            rawName == channel.name
                && rawAltNames == channel.altNames
                && rawCountry == channel.country
                && rawCategories == channel.categories
        }
    }

    private struct RankedMatch {
        let channel: Channel
        let isFavorite: Bool
        let quality: Int
        let nameLength: Int

        @_optimize(speed)
        static func precedes(_ lhs: RankedMatch, _ rhs: RankedMatch) -> Bool {
            if lhs.isFavorite != rhs.isFavorite { return lhs.isFavorite }
            if lhs.quality != rhs.quality { return lhs.quality < rhs.quality }
            if lhs.nameLength != rhs.nameLength { return lhs.nameLength < rhs.nameLength }
            let cmp = lhs.channel.name.localizedStandardCompare(rhs.channel.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.channel.id < rhs.channel.id
        }
    }

    private static let cache = OSAllocatedUnfairLock<[String: FoldedChannel]>(initialState: [:])

    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    @_optimize(speed)
    private static func foldedEntries(for channels: [Channel]) -> [FoldedChannel] {
        cache.withLock { store in
            var result: [FoldedChannel] = []
            result.reserveCapacity(channels.count)
            for channel in channels {
                if let cached = store[channel.id], cached.matches(channel) {
                    result.append(cached)
                } else {
                    let entry = FoldedChannel(channel: channel)
                    store[channel.id] = entry
                    result.append(entry)
                }
            }
            return result
        }
    }

    @_optimize(speed)
    public static func rank(
        _ channels: [Channel],
        query: String,
        favorites: [String],
        limit: Int = 50
    ) -> [Channel] {
        guard limit > 0 else { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)

        if tokens.isEmpty {
            guard !favorites.isEmpty else { return [] }
            let byID = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var result: [Channel] = []
            result.reserveCapacity(min(limit, favorites.count))
            var seen = Set<String>()
            for id in favorites {
                guard seen.insert(id).inserted, let channel = byID[id] else { continue }
                result.append(channel)
                if result.count == limit { break }
            }
            return result
        }

        let favoriteSet = Set(favorites)
        let foldedTokenStrings = tokens.map(fold)
        let foldedTokens = foldedTokenStrings.map(FoldedText.init)
        let fullQuery = FoldedText(foldedTokenStrings.joined(separator: " "))
        let entries = foldedEntries(for: channels)

        // For normal panel limits (<= 256), maintain a sorted top-K buffer to avoid O(N log N) locale string comparisons.
        let useBoundedTopK = limit <= 256
        var matches: [RankedMatch] = []
        if useBoundedTopK {
            matches.reserveCapacity(limit + 1)
        }

        for index in channels.indices {
            let channel = channels[index]
            let entry = entries[index]

            var allMatch = true
            for token in foldedTokens {
                if entry.name.contains(token) { continue }
                var foundOther = false
                for other in entry.otherFields where other.contains(token) {
                    foundOther = true
                    break
                }
                if !foundOther {
                    allMatch = false
                    break
                }
            }
            guard allMatch else { continue }

            let quality: Int
            if entry.name.text == fullQuery.text {
                quality = 0
            } else if entry.name.hasPrefix(fullQuery) {
                quality = 1
            } else if foldedTokens.allSatisfy({ token in entry.nameWords.contains { $0.hasPrefix(token) } }) {
                quality = 2
            } else if entry.name.contains(fullQuery) || foldedTokens.allSatisfy({ entry.name.contains($0) }) {
                quality = 3
            } else {
                quality = 4
            }

            let candidate = RankedMatch(
                channel: channel,
                isFavorite: favoriteSet.contains(channel.id),
                quality: quality,
                nameLength: entry.nameLength
            )

            if useBoundedTopK {
                if matches.count == limit, let worst = matches.last {
                    // Fast integer reject before touching localizedStandardCompare.
                    if !candidate.isFavorite && worst.isFavorite { continue }
                    if candidate.isFavorite == worst.isFavorite {
                        if candidate.quality > worst.quality { continue }
                        if candidate.quality == worst.quality {
                            if candidate.nameLength > worst.nameLength { continue }
                            if candidate.nameLength == worst.nameLength && !RankedMatch.precedes(candidate, worst) { continue }
                        }
                    }
                }
                var lo = 0
                var hi = matches.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if RankedMatch.precedes(candidate, matches[mid]) {
                        hi = mid
                    } else {
                        lo = mid + 1
                    }
                }
                matches.insert(candidate, at: lo)
                if matches.count > limit {
                    matches.removeLast()
                }
            } else {
                matches.append(candidate)
            }
        }

        if !useBoundedTopK {
            matches.sort(by: RankedMatch.precedes)
            if matches.count > limit {
                return matches.prefix(limit).map(\.channel)
            }
        }
        return matches.map(\.channel)
    }
}
