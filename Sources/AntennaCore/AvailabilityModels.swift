import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Observations describe this computer's network, not worldwide stream availability.
public enum AvailabilityStatus: String, Codable, CaseIterable, Sendable {
    case ok, offline, blocked, unknown

    public var isUnavailable: Bool { self == .offline || self == .blocked }
    public var label: String? {
        switch self {
        case .offline: return "Offline"
        case .blocked: return "Not available in your region"
        case .ok, .unknown: return nil
        }
    }
}

/// A request identity includes headers: the same URL with different credentials can behave differently.
/// Only its digest is persisted; URLs and catalog header values are never written to the status file.
public struct AvailabilityStream: Hashable, Sendable {
    public let source: StreamSource
    public let isGeoBlocked: Bool
    public let id: String
    public var host: String { source.url.host?.lowercased() ?? "" }

    public init(source: StreamSource, isGeoBlocked: Bool = false) {
        self.source = source
        self.isGeoBlocked = isGeoBlocked
        let identity = [source.url.absoluteString, source.userAgent ?? "", source.referrer ?? ""]
        let data = (try? JSONEncoder().encode(identity)) ?? Data()
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 0x0f)])
        }
        self.id = String(decoding: hex, as: UTF8.self)
    }

    /// Uses only playable catalog streams; directory metadata supplies labels and missing headers.
    public static func streams(for channel: Channel, details: ChannelDetails? = nil) -> [Self] {
        channel.streams.map { source in
            let matches = details?.streams.filter { $0.url == source.url } ?? []
            let detail = matches.first {
                ($0.userAgent ?? source.userAgent) == source.userAgent &&
                ($0.referrer ?? source.referrer) == source.referrer
            } ?? matches.first
            var effective = source
            effective.userAgent = source.userAgent ?? detail?.userAgent
            effective.referrer = source.referrer ?? detail?.referrer
            return Self(source: effective, isGeoBlocked: (source.labels ?? []).contains { $0.caseInsensitiveCompare("Geo-blocked") == .orderedSame } || matches.contains { item in
                item.labels.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("Geo-blocked") == .orderedSame }
            })
        }
    }

    public var request: URLRequest {
        var request = URLRequest(url: source.url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: AvailabilityPolicy.requestTimeout)
        request.httpMethod = "GET"
        for (name, value) in source.httpHeaders { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}

/// `checkedAt` is the last observation, including a first, unconfirmed probe failure.
/// `firstFailureAt` schedules the confirmation; it never makes a channel unavailable by itself.
public struct AvailabilityRecord: Codable, Equatable, Sendable {
    public var status: AvailabilityStatus
    public var checkedAt: Date?
    public var firstFailureAt: Date?

    public init(status: AvailabilityStatus = .unknown, checkedAt: Date? = nil, firstFailureAt: Date? = nil) {
        self.status = status; self.checkedAt = checkedAt; self.firstFailureAt = firstFailureAt
    }
}

public struct AvailabilityResponse: Sendable {
    public let statusCode: Int
    public let body: Data
    public init(statusCode: Int, body: Data) { self.statusCode = statusCode; self.body = body }
}

public enum AvailabilityPolicy {
    public static let requestTimeout: TimeInterval = 8
    public static let confirmationInterval: TimeInterval = 30
    public static let noAnswerRetryInterval: TimeInterval = 10 * 60
    public static let okRefreshInterval: TimeInterval = 24 * 60 * 60
    public static let otherRefreshInterval: TimeInterval = 6 * 60 * 60
    public static let unavailableExpiryInterval: TimeInterval = 3 * 24 * 60 * 60
    public static let guideClosedGraceInterval: TimeInterval = 10 * 60
    public static let persistInterval: TimeInterval = 10
    public static let publishInterval: TimeInterval = 1
    public static let maximumConcurrentRequests = 8

    /// A 2xx HTML/error body is a failure. Require an HLS header, a playlist tag and a URI.
    public static func isValidPlaylist(_ data: Data) -> Bool {
        guard var text = String(data: data, encoding: .utf8) else { return false }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        let lines = text.components(separatedBy: .newlines)
        guard lines.first == "#EXTM3U" else { return false }
        var expectsURI = false
        for line in lines.dropFirst() {
            if line.hasPrefix("#EXT-X-STREAM-INF:") || line.hasPrefix("#EXTINF:") { expectsURI = true }
            if expectsURI && !line.isEmpty && !line.hasPrefix("#"),
               !line.contains(where: { $0.isWhitespace }), URL(string: line) != nil { return true }
        }
        // HLS also permits a master made entirely of I-frame variants.
        return lines.contains { $0.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") && $0.contains("URI=\"") }
    }

    public static func classify(_ response: AvailabilityResponse?, isGeoBlocked: Bool) -> AvailabilityStatus {
        guard let response else { return .unknown }
        if (200..<300).contains(response.statusCode), isValidPlaylist(response.body) { return .ok }
        if [401, 403, 451].contains(response.statusCode) { return .blocked }
        return isGeoBlocked ? .blocked : .offline
    }

    public static func nextCheck(for record: AvailabilityRecord) -> Date {
        if let first = record.firstFailureAt { return first.addingTimeInterval(confirmationInterval) }
        guard let checked = record.checkedAt else { return .distantPast }
        return checked.addingTimeInterval(record.status == .ok ? okRefreshInterval : otherRefreshInterval)
    }

    public static func effectiveStatus(of record: AvailabilityRecord?, at date: Date) -> AvailabilityStatus {
        guard let record else { return .unknown }
        if record.status.isUnavailable, let checkedAt = record.checkedAt,
           date.timeIntervalSince(checkedAt) >= unavailableExpiryInterval {
            return .unknown
        }
        return record.status
    }

    public static func recordingProbe(_ status: AvailabilityStatus, in record: AvailabilityRecord,
                                      at date: Date) -> AvailabilityRecord {
        if status == .ok { return AvailabilityRecord(status: .ok, checkedAt: date) }
        guard status.isUnavailable else { return record }
        if let first = record.firstFailureAt,
           date.timeIntervalSince(first) >= confirmationInterval,
           date.timeIntervalSince(first) < unavailableExpiryInterval {
            return AvailabilityRecord(status: status, checkedAt: date)
        }
        let baseStatus = effectiveStatus(of: record, at: date)
        let pendingFirst = record.firstFailureAt.flatMap { date.timeIntervalSince($0) < unavailableExpiryInterval ? $0 : nil }
        return AvailabilityRecord(status: baseStatus, checkedAt: date,
                                  firstFailureAt: pendingFirst ?? date)
    }
}

/// Counts are channels, not streams; unknown channels remain visible.
public struct AvailabilityCounts: Codable, Equatable, Sendable {
    public var ok = 0
    public var offline = 0
    public var blocked = 0
    public var unknown = 0
    public var total: Int { ok + offline + blocked + unknown }
    public var unavailable: Int { offline + blocked }
    public init() {}
}

/// Value snapshot intended for GuideModel/AppModel. Apply after the active directory filters and
/// popularity ordering. Mixed blocked/offline channels get the more informative region label.
public struct AvailabilitySnapshot: Sendable {
    public let records: [String: AvailabilityRecord]
    public let streamIDsByChannel: [String: [String]]
    public let hideUnavailable: Bool
    public let verifiedResolutions: [String: VerifiedResolution]
    public let asOf: Date

    public func verifiedLines(for channel: Channel) -> Int? {
        (streamIDsByChannel[channel.id] ?? AvailabilityStream.streams(for: channel).map(\.id)).compactMap { verifiedResolutions[$0]?.height }.max()
    }

    public init(records: [String: AvailabilityRecord] = [:], streamIDsByChannel: [String: [String]] = [:],
                hideUnavailable: Bool = true, verifiedResolutions: [String: VerifiedResolution] = [:],
                asOf: Date = Date()) {
        self.verifiedResolutions = verifiedResolutions
        self.records = records; self.streamIDsByChannel = streamIDsByChannel
        self.hideUnavailable = hideUnavailable
        self.asOf = asOf
    }

    public func status(forStreamID id: String) -> AvailabilityStatus {
        AvailabilityPolicy.effectiveStatus(of: records[id], at: asOf)
    }

    public func status(for channelID: String) -> AvailabilityStatus {
        combinedStatus(streamIDsByChannel[channelID] ?? [])
    }

    public func status(for channel: Channel) -> AvailabilityStatus {
        combinedStatus(streamIDsByChannel[channel.id] ?? AvailabilityStream.streams(for: channel).map(\.id))
    }

    private func combinedStatus(_ ids: [String]) -> AvailabilityStatus {
        guard !ids.isEmpty else { return .unknown }
        let statuses = ids.map { status(forStreamID: $0) }
        if statuses.contains(.ok) { return .ok }
        guard statuses.allSatisfy(\.isUnavailable) else { return .unknown }
        return statuses.contains(.blocked) ? .blocked : .offline
    }

    public func counts(for channels: [Channel]) -> AvailabilityCounts {
        var counts = AvailabilityCounts()
        for channel in channels {
            switch status(for: channel) {
            case .ok: counts.ok += 1
            case .offline: counts.offline += 1
            case .blocked: counts.blocked += 1
            case .unknown: counts.unknown += 1
            }
        }
        return counts
    }

    public func visibleChannels(_ channels: [Channel]) -> [Channel] {
        hideUnavailable ? channels.filter { !status(for: $0).isUnavailable } : channels
    }

    public func countText(for channels: [Channel]) -> String {
        let counts = counts(for: channels)
        let hidden = hideUnavailable ? counts.unavailable : 0
        return "\(counts.total - hidden) channels · \(hidden) hidden"
    }

    /// Stable partition, preserving popularity/match ordering inside each group. Call BEFORE limiting results.
    public func rankingUnavailableLast(_ channels: [Channel]) -> [Channel] {
        var available: [Channel] = [], unavailable: [Channel] = []
        for channel in channels {
            if status(for: channel).isUnavailable { unavailable.append(channel) }
            else { available.append(channel) }
        }
        return available + unavailable
    }
}
