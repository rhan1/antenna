import Foundation

/// One scheduled program entry parsed from an XMLTV guide feed.
public struct GuideProgram: Codable, Hashable, Sendable {
    public var title: String
    public var start: Date
    public var stop: Date
    public var description: String?
    public var episode: String?
    public var categories: [String]
    public var iconURL: URL?

    public init(
        title: String,
        start: Date,
        stop: Date,
        description: String? = nil,
        episode: String? = nil,
        categories: [String] = [],
        iconURL: URL? = nil
    ) {
        self.title = title
        self.start = start
        self.stop = stop
        self.description = description
        self.episode = episode
        self.categories = categories
        self.iconURL = iconURL
    }
}

/// Fast streaming UTF-8 XMLTV parser producing `[sourceChannelID: [GuideProgram]]`.
public enum GuideXMLTVParser {
    /// Parses XMLTV data, optionally filtering to `channels`.
    /// When `channels` is provided, programmes for other channels are skipped without parsing child elements.
    public static func parse(_ data: Data, channels: Set<String>? = nil) -> [String: [GuideProgram]] {
        data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return [:] }
            var scanner = Scanner(bytes: UnsafeBufferPointer(start: base, count: raw.count), wanted: channels)
            return scanner.parseDocument()
        }
    }

    public static func parseDate(_ string: String) -> Date? {
        XMLTVParser.parseDate(string)
    }

    /// Formats an `xmltv_ns` value (0-based `season.episode.part`) as 1-based `"S1 E2"`, or `nil` if unparseable.
    static func formatXMLTVNS(_ raw: String) -> String? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        func parseComponent(_ index: Int) -> Int? {
            guard index < parts.count else { return nil }
            let trimmed = parts[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let primary = trimmed.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(trimmed)
            let cleaned = primary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, let value = Int(cleaned), value >= 0 else { return nil }
            return value + 1
        }
        let season = parseComponent(0)
        let episode = parseComponent(1)
        switch (season, episode) {
        case let (s?, e?): return "S\(s) E\(e)"
        case let (nil, e?): return "E\(e)"
        case let (s?, nil): return "S\(s)"
        case (nil, nil): return nil
        }
    }

    static func resolveEpisode(_ candidates: [(system: String?, text: String)]) -> String? {
        if let onscreen = candidates.first(where: { $0.system?.caseInsensitiveCompare("onscreen") == .orderedSame }) {
            return onscreen.text
        }
        if let xmltvNS = candidates.first(where: { $0.system?.caseInsensitiveCompare("xmltv_ns") == .orderedSame }) {
            return formatXMLTVNS(xmltvNS.text) ?? xmltvNS.text
        }
        return candidates.first?.text
    }
}

private struct Scanner {
    private enum ActiveTag {
        case title
        case desc
        case category
        case episodeNum(system: String?)
    }

    let bytes: UnsafeBufferPointer<UInt8>
    let wanted: Set<String>?
    var index = 0

    init(bytes: UnsafeBufferPointer<UInt8>, wanted: Set<String>?) {
        self.bytes = bytes
        self.wanted = wanted
    }

    private var count: Int { bytes.count }

    mutating func parseDocument() -> [String: [GuideProgram]] {
        var result: [String: [GuideProgram]] = [:]
        while let lt = findNextByte(0x3C) { // '<'
            index = lt
            if startsWith("<!--") {
                index += 4
                skipUntil("-->")
                continue
            }
            if startsWith("<?") {
                index += 2
                skipUntil("?>")
                continue
            }
            if startsWith("<!DOCTYPE") || startsWith("<!doctype") {
                index += 9
                skipDoctype()
                continue
            }
            if startsWith("<![CDATA[") {
                index += 9
                skipUntil("]]>")
                continue
            }
            index += 1 // past '<'
            if index < count && bytes[index] == 0x2F { // '/'
                skipToTagEnd()
                continue
            }
            let nameRange = readName()
            if Self.matchesASCII(bytes, nameRange, "programme") {
                parseProgramme(into: &result)
            } else {
                _ = skipAttributes()
            }
        }
        return result
    }

    private mutating func parseProgramme(into result: inout [String: [GuideProgram]]) {
        var channel: String?
        var startStr: String?
        var stopStr: String?
        let bytes = self.bytes
        let selfClosing = parseAttributes { key, valueRange in
            if Self.matchesASCII(bytes, key, "channel") {
                channel = Self.decodeText(bytes, valueRange)
            } else if Self.matchesASCII(bytes, key, "start") {
                startStr = Self.decodeText(bytes, valueRange)
            } else if Self.matchesASCII(bytes, key, "stop") {
                stopStr = Self.decodeText(bytes, valueRange)
            }
        }

        guard let channelID = channel,
              wanted?.contains(channelID) ?? true,
              let startDate = startStr.flatMap(XMLTVParser.parseDate),
              let stopDate = stopStr.flatMap(XMLTVParser.parseDate) else {
            if !selfClosing {
                skipUnwantedProgramme()
            }
            return
        }

        if selfClosing { return }

        var title: String?
        var desc: String?
        var categories: [String] = []
        var seenCategories = Set<String>()
        var episodeCandidates: [(system: String?, text: String)] = []
        var iconURL: URL?

        var depth = 1
        var activeTag: ActiveTag?
        var textBuffer: [UInt8] = []

        while index < count {
            guard let lt = findNextByte(0x3C) else {
                index = count
                break
            }

            if activeTag != nil && lt > index {
                Self.appendDecodedBytes(bytes, index..<lt, to: &textBuffer)
            }
            index = lt

            if startsWith("<!--") {
                index += 4
                skipUntil("-->")
                continue
            }
            if startsWith("<![CDATA[") {
                index += 9
                let cdataStart = index
                if let cdataEnd = findBytes("]]>") {
                    if activeTag != nil && cdataEnd > cdataStart {
                        textBuffer.append(contentsOf: bytes[cdataStart..<cdataEnd])
                    }
                    index = cdataEnd + 3
                } else {
                    index = count
                }
                continue
            }
            if startsWith("<?") {
                index += 2
                skipUntil("?>")
                continue
            }

            index += 1 // past '<'
            guard index < count else { break }

            if bytes[index] == 0x2F { // closing tag '</...'
                index += 1
                _ = readName()
                skipToTagEnd()

                if depth == 2, let tag = activeTag {
                    let trimmed = String(decoding: textBuffer, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        switch tag {
                        case .title:
                            if title == nil { title = trimmed }
                        case .desc:
                            if desc == nil { desc = trimmed }
                        case .category:
                            if seenCategories.insert(trimmed).inserted {
                                categories.append(trimmed)
                            }
                        case .episodeNum(let system):
                            episodeCandidates.append((system: system, text: trimmed))
                        }
                    }
                    activeTag = nil
                    textBuffer.removeAll(keepingCapacity: true)
                }

                depth -= 1
                if depth == 0 {
                    break
                }
                continue
            }

            let tagRange = readName()
            if depth == 1 {
                var systemAttr: String?
                var iconSrc: String?
                let bytes = self.bytes
                let isTitle = Self.matchesASCII(bytes, tagRange, "title")
                let isDesc = Self.matchesASCII(bytes, tagRange, "desc")
                let isCategory = Self.matchesASCII(bytes, tagRange, "category")
                let isEpisode = Self.matchesASCII(bytes, tagRange, "episode-num")
                let isIcon = Self.matchesASCII(bytes, tagRange, "icon")

                let childSelfClosing = parseAttributes { key, valueRange in
                    if isEpisode && Self.matchesASCII(bytes, key, "system") {
                        systemAttr = Self.decodeText(bytes, valueRange)
                    } else if isIcon && Self.matchesASCII(bytes, key, "src") {
                        iconSrc = Self.decodeText(bytes, valueRange)
                    }
                }

                if isIcon, iconURL == nil, let src = iconSrc?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
                    iconURL = URL(string: src)
                }

                if !childSelfClosing {
                    depth += 1
                    textBuffer.removeAll(keepingCapacity: true)
                    if isTitle && title == nil {
                        activeTag = .title
                    } else if isDesc && desc == nil {
                        activeTag = .desc
                    } else if isCategory {
                        activeTag = .category
                    } else if isEpisode {
                        activeTag = .episodeNum(system: systemAttr)
                    } else {
                        activeTag = nil
                    }
                }
            } else {
                let childSelfClosing = skipAttributes()
                if !childSelfClosing {
                    depth += 1
                }
            }
        }

        if let title {
            let episode = GuideXMLTVParser.resolveEpisode(episodeCandidates)
            let program = GuideProgram(
                title: title,
                start: startDate,
                stop: stopDate,
                description: desc,
                episode: episode,
                categories: categories,
                iconURL: iconURL
            )
            result[channelID, default: []].append(program)
        }
    }

    private mutating func skipUnwantedProgramme() {
        while let lt = findNextByte(0x3C) {
            index = lt
            if startsWith("<!--") {
                index += 4
                skipUntil("-->")
            } else if startsWith("<![CDATA[") {
                index += 9
                skipUntil("]]>")
            } else if startsWith("</programme") {
                let after = index + 11
                if after == count || isWhitespace(bytes[after]) || bytes[after] == 0x3E {
                    index = after
                    skipToTagEnd()
                    return
                }
                index += 1
            } else {
                index += 1
            }
        }
        index = count
    }

    // MARK: - Low-level scanning

    private func findNextByte(_ target: UInt8) -> Int? {
        guard index < count, let base = bytes.baseAddress else { return nil }
        guard let found = memchr(base + index, Int32(target), count - index) else { return nil }
        return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
    }

    private func findBytes(_ pattern: StaticString) -> Int? {
        let len = pattern.utf8CodeUnitCount
        guard len > 0 else { return index }
        let first = pattern.withUTF8Buffer { $0[0] }
        var pos = index
        while pos <= count - len {
            guard let base = bytes.baseAddress,
                  let found = memchr(base + pos, Int32(first), count - pos - len + 1) else {
                return nil
            }
            let candidate = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            let matched = pattern.withUTF8Buffer { pat -> Bool in
                for i in 1..<len where bytes[candidate + i] != pat[i] {
                    return false
                }
                return true
            }
            if matched { return candidate }
            pos = candidate + 1
        }
        return nil
    }

    private func startsWith(_ literal: StaticString) -> Bool {
        let len = literal.utf8CodeUnitCount
        guard index + len <= count else { return false }
        return literal.withUTF8Buffer { pat in
            for i in 0..<len where bytes[index + i] != pat[i] {
                return false
            }
            return true
        }
    }

    private static func matchesASCII(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, _ literal: StaticString) -> Bool {
        let len = literal.utf8CodeUnitCount
        guard range.count == len else { return false }
        return literal.withUTF8Buffer { pat in
            for i in 0..<len where bytes[range.lowerBound + i] != pat[i] {
                return false
            }
            return true
        }
    }

    private mutating func skipUntil(_ terminator: StaticString) {
        if let end = findBytes(terminator) {
            index = end + terminator.utf8CodeUnitCount
        } else {
            index = count
        }
    }

    private mutating func skipDoctype() {
        var bracketDepth = 0
        while index < count {
            let b = bytes[index]
            index += 1
            if b == 0x22 || b == 0x27 { // quotes
                while index < count && bytes[index] != b { index += 1 }
                if index < count { index += 1 }
            } else if b == 0x5B { // '['
                bracketDepth += 1
            } else if b == 0x5D { // ']'
                if bracketDepth > 0 { bracketDepth -= 1 }
            } else if b == 0x3E && bracketDepth == 0 { // '>'
                return
            }
        }
    }

    private mutating func readName() -> Range<Int> {
        let start = index
        while index < count {
            let b = bytes[index]
            if isWhitespace(b) || b == 0x3E || b == 0x2F || b == 0x3D { break }
            index += 1
        }
        return start..<index
    }

    private mutating func skipWhitespace() {
        while index < count && isWhitespace(bytes[index]) {
            index += 1
        }
    }

    private func isWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09
    }

    private mutating func skipToTagEnd() {
        while index < count {
            let b = bytes[index]
            index += 1
            if b == 0x3E { return }
        }
    }

    private mutating func skipAttributes() -> Bool {
        parseAttributes { _, _ in }
    }

    private mutating func parseAttributes(_ onAttribute: (Range<Int>, Range<Int>) -> Void) -> Bool {
        while index < count {
            skipWhitespace()
            guard index < count else { return false }
            let b = bytes[index]
            if b == 0x3E { // '>'
                index += 1
                return false
            }
            if b == 0x2F { // '/'
                index += 1
                if index < count && bytes[index] == 0x3E {
                    index += 1
                    return true
                }
                continue
            }
            let keyRange = readName()
            if keyRange.isEmpty {
                index += 1
                continue
            }
            skipWhitespace()
            guard index < count && bytes[index] == 0x3D else { continue } // '='
            index += 1
            skipWhitespace()
            guard index < count else { return false }
            let quote = bytes[index]
            if quote == 0x22 || quote == 0x27 {
                index += 1
                let valStart = index
                while index < count && bytes[index] != quote {
                    index += 1
                }
                let valEnd = index
                if index < count { index += 1 }
                onAttribute(keyRange, valStart..<valEnd)
            } else {
                let valStart = index
                while index < count {
                    let c = bytes[index]
                    if isWhitespace(c) || c == 0x3E || c == 0x2F { break }
                    index += 1
                }
                onAttribute(keyRange, valStart..<index)
            }
        }
        return false
    }

    private static func decodeText(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> String {
        let slice = bytes[range]
        guard slice.contains(0x26) else { // '&'
            return String(decoding: slice, as: UTF8.self)
        }
        var out: [UInt8] = []
        out.reserveCapacity(range.count)
        appendDecodedBytes(bytes, range, to: &out)
        return String(decoding: out, as: UTF8.self)
    }

    private static func appendDecodedBytes(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>, to out: inout [UInt8]) {
        let slice = bytes[range]
        guard slice.contains(0x26) else {
            out.append(contentsOf: slice)
            return
        }
        var i = range.lowerBound
        let end = range.upperBound
        while i < end {
            let b = bytes[i]
            if b == 0x26 { // '&'
                if let semi = (i..<end).first(where: { bytes[$0] == 0x3B }) { // ';'
                    if let decoded = decodeEntity(bytes, (i + 1)..<semi) {
                        out.append(contentsOf: decoded)
                        i = semi + 1
                        continue
                    }
                }
            }
            out.append(b)
            i += 1
        }
    }

    private static func decodeEntity(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> [UInt8]? {
        let len = range.count
        let start = range.lowerBound
        if len == 3 && bytes[start] == 0x61 && bytes[start + 1] == 0x6D && bytes[start + 2] == 0x70 { // amp
            return [0x26]
        }
        if len == 2 && bytes[start] == 0x6C && bytes[start + 1] == 0x74 { // lt
            return [0x3C]
        }
        if len == 2 && bytes[start] == 0x67 && bytes[start + 1] == 0x74 { // gt
            return [0x3E]
        }
        if len == 4 && bytes[start] == 0x71 && bytes[start + 1] == 0x75 && bytes[start + 2] == 0x6F && bytes[start + 3] == 0x74 { // quot
            return [0x22]
        }
        if len == 4 && bytes[start] == 0x61 && bytes[start + 1] == 0x70 && bytes[start + 2] == 0x6F && bytes[start + 3] == 0x73 { // apos
            return [0x27]
        }
        if len >= 2 && bytes[start] == 0x23 { // '#'
            let numStart = start + 1
            let scalarValue: UInt32?
            if bytes[numStart] == 0x78 || bytes[numStart] == 0x58 { // 'x' / 'X'
                let hexStr = String(decoding: bytes[(numStart + 1)..<range.upperBound], as: UTF8.self)
                scalarValue = UInt32(hexStr, radix: 16)
            } else {
                let decStr = String(decoding: bytes[numStart..<range.upperBound], as: UTF8.self)
                scalarValue = UInt32(decStr, radix: 10)
            }
            if let value = scalarValue, let scalar = UnicodeScalar(value) {
                return Array(String(scalar).utf8)
            }
        }
        return nil
    }
}
