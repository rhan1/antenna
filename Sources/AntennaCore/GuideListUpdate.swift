import Foundation

/// `guide-map.json`: when it was made, the listing files it uses, and which channel uses which listing.
struct GuideListFile<Row: Decodable>: Decodable {
    let generated: String
    let sources: [String: String]
    let guides: [Row]

    private enum Keys: String, CodingKey { case generated, sources, guides }
    init(from decoder: Decoder) throws {
        // Lists without a date are a plain array of guides.
        if let rows = try? decoder.singleValueContainer().decode([Row].self) { (generated, sources, guides) = ("", [:], rows); return }
        let c = try decoder.container(keyedBy: Keys.self)
        generated = try c.decode(String.self, forKey: .generated)
        sources = try c.decode([String: String].self, forKey: .sources)
        guides = try c.decode([Row].self, forKey: .guides)
    }
}

/// The list of guides is rebuilt every week on GitHub. The app fetches it once a day at most, keeps it only when it is
/// newer and sound, and uses it from its next start; the list inside the app stays as the backup.
public struct GuideListUpdate: Sendable {
    public static let address = URL(string: "https://raw.githubusercontent.com/rhan1/antenna/main/Resources/guide-map.json")!
    static let checkInterval: TimeInterval = 24 * 60 * 60
    private let builtIn: URL
    private let saved: URL
    private let checked: URL
    private let fetch: @Sendable (URL) async throws -> Data
    private let now: @Sendable () -> Date

    public init(builtIn: URL, directory: URL, fetch: @escaping @Sendable (URL) async throws -> Data = GuideListUpdate.download,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.builtIn = builtIn
        saved = directory.appendingPathComponent("guide-map.json")
        checked = directory.appendingPathComponent("guide-map.checked")
        self.fetch = fetch
        self.now = now
    }

    /// The newer of the two lists. Reads only their first bytes, so the start does not wait.
    public var newest: URL { Self.date(of: saved) > Self.date(of: builtIn) ? saved : builtIn }

    static func date(of file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        return date(in: (try? handle.read(upToCount: 200)) ?? Data())
    }
    static func date(in data: Data) -> String {
        String(decoding: data.prefix(200), as: UTF8.self)
            .firstMatch(of: /"generated"\s*:\s*"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}Z)"/).map { String($0.1) } ?? ""
    }

    /// Only listing files on the sites Antenna already uses.
    static func address(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.user == nil, url.port == nil,
              ["i.mjh.nz", "www.open-epg.com", "iptv-org.github.io"].contains(url.host ?? "") else { return nil }
        return url
    }

    /// True when a newer list was saved.
    @discardableResult public func refresh() async -> Bool {
        let last = (try? FileManager.default.attributesOfItem(atPath: checked.path)[.modificationDate]) as? Date
        if let last, abs(now().timeIntervalSince(last)) < Self.checkInterval { return false }
        guard let data = try? await fetch(Self.address) else { return false }
        try? FileManager.default.createDirectory(at: checked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: checked)
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: checked.path)
        guard Self.date(in: data) > Self.date(of: newest),
              let map = try? JSONDecoder().decode(GuideSourceMap.self, from: data), map.rows.count >= 1000 else { return false }
        return (try? data.write(to: saved, options: .atomic)) != nil
    }

    public static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 10_000_000 else { throw URLError(.badServerResponse) }
        return data
    }
}
