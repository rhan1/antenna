import Foundation

/// Pure routing rules. The controller supplies evidence from AVPlayer; a network
/// failure, timeout, stall, or authorization failure is never a format failure.
public enum MPVEnginePolicy {
    public enum Engine: String, Equatable, Sendable { case av, mpv }
    public enum AVFailure: Equatable, Sendable { case noDecodableVideo, unsupportedFormat, other }

    /// Reject only a complete master whose every declared video variant is
    /// unsupported by the platform. Missing declarations and audio renditions
    /// remain AVPlayer's decision. The capability query is injected for tests.
    public static func hasNoPlayableVideoVariant(in playlist: String,
                                                 supportsCodecs: (String) -> Bool) -> Bool {
        let variants = playlist.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        guard !variants.isEmpty else { return false }
        let videoPrefixes = ["avc1.", "avc3.", "hvc1.", "hev1.", "vp09.", "av01.", "dvhe.", "dvh1.", "mp4v."]
        var codecs: [String] = []
        for variant in variants {
            guard let start = variant.range(of: "CODECS=\""),
                  let end = variant[start.upperBound...].firstIndex(of: "\"") else { return false }
            let declaration = String(variant[start.upperBound..<end])
            let tokens = declaration.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            guard tokens.contains(where: { token in videoPrefixes.contains { token.hasPrefix($0) } }) else { return false }
            codecs.append(declaration)
        }
        return codecs.allSatisfy { !supportsCodecs($0) }
    }

    public static func isHLS(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8"
    }

    public static func initialEngine(for url: URL, mpvAvailable: Bool) -> Engine {
        mpvAvailable && !isHLS(url) ? .mpv : .av
    }

    /// Call before forwarding `.unplayable` or a format error to the retry
    /// machine. Retry this SAME URL with mpv once; only then advance streams.
    public static func fallbackEngine(current: Engine, failure: AVFailure,
                                      mpvAvailable: Bool, mpvAlreadyTried: Bool) -> Engine? {
        guard mpvAvailable, current == .av, !mpvAlreadyTried, failure != .other else { return nil }
        return .mpv
    }

    /// Preserve the catalog's HTTP(S)/no-bare-IP protections when admitting DASH
    /// and other non-HLS sources. Pass this at catalog construction time as well
    /// as on cached rows; changing a filtered catalog later cannot restore URLs.
    public static func isListableStreamURL(_ url: URL, mpvAvailable: Bool) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, !CatalogBuilder.isBareIPHost(url) else { return false }
        return mpvAvailable || isHLS(url)
    }

    /// Selects the highest-bandwidth media playlist URI from a simple HLS master
    /// playlist so libmpv opens one variant instead of probing every variant in
    /// sequence. Returns nil when the playlist is not a master playlist, uses
    /// separate audio renditions, or declares session-level encryption.
    public static func selectHighestBandwidthVariant(from playlist: String, baseURL: URL) -> URL? {
        let lines = playlist
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard lines.contains(where: { $0.hasPrefix("#EXTM3U") }),
              lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) else { return nil }
        for line in lines {
            if line.hasPrefix("#EXT-X-MEDIA:"), line.contains("TYPE=AUDIO"), line.contains("URI=") {
                return nil
            }
            if line.hasPrefix("#EXT-X-SESSION-KEY:") {
                return nil
            }
        }
        var best: (bandwidth: Int, pixels: Int, url: URL)?
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attrs = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
                var uriIndex = index + 1
                while uriIndex < lines.count, lines[uriIndex].hasPrefix("#") { uriIndex += 1 }
                if uriIndex < lines.count,
                   let resolved = URL(string: lines[uriIndex], relativeTo: baseURL)?.absoluteURL,
                   isListableStreamURL(resolved, mpvAvailable: true) {
                    let bandwidth = parseBandwidth(attrs)
                    let pixels = parseResolutionPixels(attrs)
                    if let current = best {
                        if bandwidth > current.bandwidth || (bandwidth == current.bandwidth && pixels > current.pixels) {
                            best = (bandwidth, pixels, resolved)
                        }
                    } else {
                        best = (bandwidth, pixels, resolved)
                    }
                }
                index = uriIndex + 1
                continue
            }
            index += 1
        }
        return best?.url
    }

    private static func parseBandwidth(_ attributes: String) -> Int {
        var average = 0
        for token in attributes.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("BANDWIDTH="),
               let value = Int(trimmed.dropFirst("BANDWIDTH=".count)) {
                return value
            }
            if trimmed.hasPrefix("AVERAGE-BANDWIDTH="),
               let value = Int(trimmed.dropFirst("AVERAGE-BANDWIDTH=".count)) {
                average = value
            }
        }
        return average
    }

    private static func parseResolutionPixels(_ attributes: String) -> Int {
        for token in attributes.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("RESOLUTION=") {
                let parts = trimmed.dropFirst("RESOLUTION=".count).lowercased().split(separator: "x")
                if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                    return w * h
                }
            }
        }
        return 0
    }

    /// Rank only catalog-supplied streams; preserve their request metadata and stable ties.
    /// When stream availability is provided, working or unchecked links come first, then blocked, then offline.
    public static func streams(for channel: Channel, mpvAvailable: Bool,
                               availability: ((StreamSource) -> [StreamAvailability])? = nil) -> [StreamSource] {
        let ordered: [StreamSource]
        if channel.id == Seed.firstLaunchChannelID {
            func rank(_ stream: StreamSource) -> Int {
                let properties = (stream.url.path + " " + (stream.quality ?? "")).lowercased()
                let highResolution = stream.qualityLines >= 2160 ||
                    ["2160", "hevc", "h265", "h.265", "hev1", "hvc1"].contains { properties.contains($0) }
                let h264 = ["h264", "h.264", "avc"].contains { properties.contains($0) } ||
                    (!highResolution && stream.qualityLines > 0 && stream.qualityLines <= 1080)
                if mpvAvailable { return highResolution ? 0 : (h264 ? 1 : 2) }
                return h264 ? 0 : (highResolution ? 2 : 1)
            }
            ordered = channel.streams.enumerated().sorted {
                let lhs = rank($0.element), rhs = rank($1.element)
                return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
            }.map(\.element)
        } else {
            ordered = channel.streams
        }
        guard let availability else { return ordered }
        func statusRank(_ stream: StreamSource) -> Int {
            let statuses = availability(stream).map(\.status)
            if statuses.isEmpty || statuses.contains(.ok) || statuses.contains(.unknown) { return 0 }
            if statuses.contains(.blocked) { return 1 }
            return 2
        }
        return ordered.enumerated().sorted {
            let lhs = statusRank($0.element), rhs = statusRank($1.element)
            return lhs == rhs ? $0.offset < $1.offset : lhs < rhs
        }.map(\.element)
    }
}
