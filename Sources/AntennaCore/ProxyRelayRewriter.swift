import Foundation

/// Rewrites every URI in an HLS playlist so it points at the local relay.
public enum HLSPlaylistRewriter {
    /// True when the bytes start (after an optional BOM / whitespace) with `#EXTM3U`.
    public static func looksLikePlaylist(_ head: Data) -> Bool {
        var d = head
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        while let f = d.first, f == 0x20 || f == 0x0A || f == 0x0D || f == 0x09 { d = d.dropFirst() }
        return d.starts(with: Array("#EXTM3U".utf8))
    }

    /// - Parameters:
    ///   - base: the playlist's final URL (after redirects); relative URIs resolve against it.
    ///   - map: turns an absolute remote URL into the relay URL.
    public static func rewrite(_ text: String, base: URL, map: (URL) -> URL) -> String {
        // components(separatedBy:) works on UTF-16 units; Swift's Character treats "\r\n" as one grapheme and would not split on "\n".
        let lines = text.components(separatedBy: "\n")
        var result = ""
        for (i, raw) in lines.enumerated() {
            let hasCR = raw.utf8.last == 0x0D
            let line = hasCR ? String(raw.dropLast()) : raw
            var newLine: String
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                newLine = String(line)
            } else if trimmed.hasPrefix("#") {
                newLine = rewriteTag(String(line), base: base, map: map)
            } else {
                newLine = mapURI(trimmed, base: base, map: map) ?? String(line)
            }
            if hasCR { newLine += "\r" }
            result += newLine
            if i < lines.count - 1 { result += "\n" }
        }
        return result
    }

    private static let uriAttr = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9-])URI=\"([^\"]*)\"")

    private static func rewriteTag(_ line: String, base: URL, map: (URL) -> URL) -> String {
        guard line.contains("URI=\"") else { return line }
        let ns = line as NSString
        var result = ""
        var last = 0
        for m in uriAttr.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
            let valueRange = m.range(at: 1)
            result += ns.substring(with: NSRange(location: last, length: valueRange.location - last))
            let value = ns.substring(with: valueRange)
            result += mapURI(value, base: base, map: map) ?? value
            last = valueRange.location + valueRange.length
        }
        result += ns.substring(from: last)
        return result
    }

    /// nil when the URI must be left alone (empty, non-http scheme such as skd:// or data:).
    private static func mapURI(_ value: String, base: URL, map: (URL) -> URL) -> String? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty, let resolved = URL(string: v, relativeTo: base)?.absoluteURL,
              let scheme = resolved.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return map(resolved).absoluteString
    }
}
