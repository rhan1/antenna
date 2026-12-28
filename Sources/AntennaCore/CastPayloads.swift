import Foundation

/// The TV's own volume, as the TV reports it.
public struct CastVolume: Equatable, Sendable {
    public var level: Double
    public var muted: Bool
}

public struct CastMedia: Sendable {
    public let url: URL
    public let title: String
    public let imageURL: URL?
    /// The video comes in MP4 pieces; a TV that is not told expects Transport Stream.
    public let usesFMP4: Bool

    public init(url: URL, title: String, imageURL: URL? = nil, usesFMP4: Bool = false) {
        self.url = url
        self.title = title
        self.imageURL = imageURL
        self.usesFMP4 = usesFMP4
    }
}

struct CastCommand: Encodable {
    static let receiverID = "receiver-0"
    static let defaultMediaReceiver = "CC1AD845"

    let type: String
    var requestId: Int?
    var appId: String?
    var sessionId: String?
    var mediaSessionId: Int?
    var origin: [String: String]?
    var autoplay: Bool?
    var media: Media?
    var volume: Volume?

    struct Volume: Encodable {
        var level: Double?
        var muted: Bool?
    }

    struct Media: Encodable {
        let contentId: String
        let contentType = "application/x-mpegURL"
        let streamType = "LIVE"
        var hlsSegmentFormat: String?
        var hlsVideoSegmentFormat: String?
        let metadata: Metadata

        struct Metadata: Encodable {
            let metadataType = 0 // Generic Media Metadata
            let title: String
            let images: [Image]?

            struct Image: Encodable {
                let url: String
            }
        }
    }

    static let connect = Self(type: "CONNECT", origin: [:])

    static func load(_ media: CastMedia, requestID: Int, sessionID: String) -> Self {
        let metadata = Media.Metadata(title: media.title,
                                      images: media.imageURL.map { [.init(url: $0.absoluteString)] })
        let format = media.usesFMP4 ? "fmp4" : nil
        return Self(type: "LOAD", requestId: requestID, sessionId: sessionID, autoplay: true,
                    media: Media(contentId: media.url.absoluteString, hlsSegmentFormat: format,
                                 hlsVideoSegmentFormat: format, metadata: metadata))
    }

    func frame(from sourceID: String, to destinationID: String, on namespace: CastNamespace) throws -> Data {
        let json = try JSONEncoder().encode(self)
        return try CastMessage(sourceID: sourceID, destinationID: destinationID,
                               namespace: namespace.rawValue, payload: .string(String(decoding: json, as: UTF8.self)))
            .encodeFrame()
    }
}

struct CastReply: Decodable {
    /// Some receivers (for example AirScreen on Android) omit `type` on the RECEIVER_STATUS reply to LAUNCH;
    /// a reply without `type` that carries `status` is treated as RECEIVER_STATUS.
    let type: String
    let requestId: Int?
    let mediaSessionId: Int?

    private enum CodingKeys: String, CodingKey { case type, requestId, mediaSessionId, status }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestId = try c.decodeIfPresent(Int.self, forKey: .requestId)
        mediaSessionId = try c.decodeIfPresent(Int.self, forKey: .mediaSessionId)
        if let type = try c.decodeIfPresent(String.self, forKey: .type) {
            self.type = type
        } else {
            self.type = c.contains(.status) ? "RECEIVER_STATUS" : ""
        }
    }

    var isUnsolicited: Bool { requestId == nil || requestId == 0 }
}

struct CastReceiverStatus: Decodable {
    let status: Status

    struct Status: Decodable {
        let applications: [Application]?
        let volume: Volume?
    }

    struct Volume: Decodable {
        let level: Double?
        let muted: Bool?
    }

    struct Application: Decodable {
        let appId: String
        let sessionId: String?
        let transportId: String?
    }
}

struct CastMediaStatus: Decodable {
    let status: [Item]

    struct Item: Decodable {
        let mediaSessionId: Int
        let playerState: String?
        let idleReason: String?
        let media: Media?

        struct Media: Decodable {
            let contentId: String?
        }
    }
}
