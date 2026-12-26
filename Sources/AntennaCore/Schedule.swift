import Foundation

/// One scheduled program.
public struct Program: Codable, Hashable, Sendable {
    public var title: String
    public var start: Date
    public var stop: Date
    public init(title: String, start: Date, stop: Date) {
        self.title = title
        self.start = start
        self.stop = stop
    }
}

/// A source of schedule data. Providers only claim channels they verifiably cover;
/// channels nobody covers show no schedule text at all.
public protocol ScheduleProvider: Sendable {
    func covers(_ channel: Channel) -> Bool
    /// Programs for the channel, any order; the service sorts and windows them.
    func programs(for channel: Channel) async throws -> [Program]
}

/// Now / next lookups with a per-channel cache refreshed at most every `refreshInterval` (30 min), an empty answer
/// after `emptyRetryInterval`.
public actor ScheduleService {
    public static let refreshInterval: TimeInterval = 30 * 60
    public static let emptyRetryInterval: TimeInterval = 60

    private let providers: [any ScheduleProvider]
    private let now: @Sendable () -> Date
    private var cache: [String: (fetched: Date, programs: [Program])] = [:]
    private var inFlight: [String: Task<[Program], Never>] = [:]

    public init(providers: [any ScheduleProvider], now: @escaping @Sendable () -> Date = Date.init) {
        self.providers = providers
        self.now = now
    }

    public nonisolated func isCovered(_ channel: Channel) -> Bool {
        providers.contains { $0.covers(channel) }
    }

    /// Sorted programs for a channel (cached). Empty when not covered or the fetch failed.
    public func programs(for channel: Channel) async -> [Program] {
        guard let provider = providers.first(where: { $0.covers(channel) }) else { return [] }
        let t = now()
        if let c = cache[channel.id],
           t.timeIntervalSince(c.fetched) < (c.programs.isEmpty ? Self.emptyRetryInterval : Self.refreshInterval) {
            return c.programs
        }
        if let task = inFlight[channel.id] { return await task.value }
        let task = Task<[Program], Never> {
            let list = (try? await provider.programs(for: channel)) ?? []
            return list.sorted { $0.start < $1.start }
        }
        inFlight[channel.id] = task
        let result = await task.value
        inFlight[channel.id] = nil
        // A failed or empty fetch is kept only briefly: the guide store itself limits how often a dead source is asked.
        cache[channel.id] = (t, result)
        return result
    }

    public func nowNext(for channel: Channel) async -> (now: Program?, next: Program?) {
        Self.nowNext(in: await programs(for: channel), at: now())
    }

    public func upcoming(for channel: Channel, hours: Double = 6) async -> [Program] {
        Self.window(await programs(for: channel), from: now(), hours: hours)
    }

    public static func nowNext(in programs: [Program], at t: Date) -> (now: Program?, next: Program?) {
        let sorted = programs.sorted { $0.start < $1.start }
        let current = sorted.first { $0.start <= t && t < $0.stop }
        let next = sorted.first { $0.start >= (current?.stop ?? t) && $0.start > t }
        return (current, next)
    }

    /// Programs that overlap [t, t + hours).
    public static func window(_ programs: [Program], from t: Date, hours: Double) -> [Program] {
        let end = t.addingTimeInterval(hours * 3600)
        return programs.sorted { $0.start < $1.start }.filter { $0.stop > t && $0.start < end }
    }
}

/// Minimal XMLTV reader: `<programme start="20261202190000 +0000" stop="…" channel="id"><title>…</title></programme>`.
public final class XMLTVParser: NSObject, XMLParserDelegate {
    private var wanted: Set<String>?
    private var result: [String: [Program]] = [:]
    private var current: (channel: String, start: Date, stop: Date)?
    private var inTitle = false
    private var titleText = ""
    private var gotTitle = false

    /// Parses XMLTV data. When `channels` is given, only those source channel ids are kept.
    public static func parse(_ data: Data, channels: Set<String>? = nil) -> [String: [Program]] {
        let p = XMLTVParser()
        p.wanted = channels
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.result
    }

    /// "20261202190000 +0000" (offset optional; UTC when missing).
    public static func parseDate(_ s: String) -> Date? {
        let parts = s.split(separator: " ")
        guard let stamp = parts.first, stamp.count >= 14 else { return nil }
        let digits = Array(stamp.prefix(14))
        func num(_ a: Int, _ b: Int) -> Int? { Int(String(digits[a..<b])) }
        guard let y = num(0, 4), let mo = num(4, 6), let d = num(6, 8), let h = num(8, 10), let mi = num(10, 12), let se = num(12, 14) else { return nil }
        var offset = 0
        if parts.count > 1 {
            let o = parts[1]
            if o.count == 5, let sign = o.first, let hh = Int(o.dropFirst().prefix(2)), let mm = Int(o.suffix(2)) {
                offset = (hh * 3600 + mm * 60) * (sign == "-" ? -1 : 1)
            }
        }
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = se
        c.timeZone = TimeZone(secondsFromGMT: offset)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: c)
    }

    public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "programme" {
            guard let ch = attributes["channel"], wanted?.contains(ch) ?? true,
                  let s = attributes["start"].flatMap(Self.parseDate),
                  let e = attributes["stop"].flatMap(Self.parseDate) else { current = nil; return }
            current = (ch, s, e)
            gotTitle = false
        } else if name == "title", current != nil, !gotTitle {
            inTitle = true
            titleText = ""
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inTitle { titleText += string }
    }

    public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "title", inTitle {
            inTitle = false
            gotTitle = true
        } else if name == "programme", let c = current {
            let t = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
            if gotTitle, !t.isEmpty { result[c.channel, default: []].append(Program(title: t, start: c.start, stop: c.stop)) }
            current = nil
        }
    }
}
