import Foundation

/// What a channel's playlist says about the pieces its video comes in.
public struct CastPlaylist {
    private let lines: [String]

    /// Nil when the text is no playlist.
    init?(_ text: String) {
        lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespaces)) }
            .filter { !$0.isEmpty }
        guard lines.first?.hasPrefix("#EXTM3U") == true else { return nil }
    }

    var usesFMP4: Bool { lines.contains { $0.hasPrefix("#EXT-X-MAP:") } }

    /// The first quality of a master list; nil for a list of pieces.
    func firstQuality(relativeTo base: URL) -> URL? {
        guard let quality = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }),
              let address = lines[(quality + 1)...].first(where: { !$0.hasPrefix("#") }) else { return nil }
        return URL(string: address, relativeTo: base)?.absoluteURL
    }

    /// Looks at the playlist, or at the first quality below it. Nil without an answer within `limit` in all.
    public static func usesFMP4(at url: URL, headers: [String: String], limit: TimeInterval = 3) async -> Bool? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let look = Task { () -> Bool? in
            guard let (list, address) = await read(url, headers, session) else { return nil }
            guard let quality = list.firstQuality(relativeTo: address) else { return list.usesFMP4 }
            return await read(quality, headers, session)?.list.usesFMP4
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(limit))
            look.cancel()
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler { await look.value } onCancel: { look.cancel() }
    }

    private static func read(_ url: URL, _ headers: [String: String],
                             _ session: URLSession) async -> (list: CastPlaylist, address: URL)? {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let list = CastPlaylist(String(decoding: data, as: UTF8.self)) else { return nil }
        return (list, http.url ?? url)
    }
}
