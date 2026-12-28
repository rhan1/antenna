import Foundation
import Testing
@testable import AntennaCore

@Suite struct CastProtocolTests {
    // Cast v2 heartbeat PING, with its four-byte length and protobuf fields in wire order.
    private let pingFrame = Data([
        0x00, 0x00, 0x00, 0x54,
        0x08, 0x00,
        0x12, 0x08, 0x73, 0x65, 0x6e, 0x64, 0x65, 0x72, 0x2d, 0x30,
        0x1a, 0x0a, 0x72, 0x65, 0x63, 0x65, 0x69, 0x76, 0x65, 0x72, 0x2d, 0x30,
        0x22, 0x27, 0x75, 0x72, 0x6e, 0x3a, 0x78, 0x2d, 0x63, 0x61, 0x73, 0x74, 0x3a,
        0x63, 0x6f, 0x6d, 0x2e, 0x67, 0x6f, 0x6f, 0x67, 0x6c, 0x65, 0x2e, 0x63, 0x61, 0x73, 0x74,
        0x2e, 0x74, 0x70, 0x2e, 0x68, 0x65, 0x61, 0x72, 0x74, 0x62, 0x65, 0x61, 0x74,
        0x28, 0x00,
        0x32, 0x0f, 0x7b, 0x22, 0x74, 0x79, 0x70, 0x65, 0x22, 0x3a, 0x22, 0x50, 0x49, 0x4e, 0x47, 0x22, 0x7d,
    ])

    private var ping: CastMessage {
        CastMessage(sourceID: "sender-0", destinationID: "receiver-0",
                    namespace: "urn:x-cast:com.google.cast.tp.heartbeat", payload: .string(#"{"type":"PING"}"#))
    }

    @Test func fixtureRoundTripsAndTruncationFails() throws {
        #expect(throws: CastFrameError.truncated) {
            _ = try CastMessage.decodeFrame(Data(pingFrame.dropLast()))
        }
        #expect(throws: CastFrameError.truncated) {
            _ = try CastMessage.decodeFrame(Data([0x00, 0x00, 0x00]))
        }
        #expect(try CastMessage.decodeFrame(pingFrame) == ping)
        #expect(try ping.encodeFrame() == pingFrame)
        print("RED Cast frame: \(pingFrame.dropLast().map { String(format: "%02x", $0) }.joined()) -> truncated")
        print("GREEN Cast frame: \(pingFrame.map { String(format: "%02x", $0) }.joined()) -> PING; identical re-encoding")
    }

    @Test func rejectsOversizeAndMalformedFieldsAndSkipsWellFormedUnknownFields() throws {
        #expect(throws: CastFrameError.invalidLength) {
            _ = try CastMessage.bodyLength(from: Data([0x00, 0x01, 0x00, 0x01]))
        }
        #expect(try CastMessage.bodyLength(from: Data([0x00, 0x01, 0x00, 0x00])) == 65_536)
        #expect(throws: CastFrameError.malformedProtobuf) {
            _ = try CastMessage.decodeBody(Data([0x08, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x02]))
        }
        #expect(throws: CastFrameError.malformedProtobuf) {
            _ = try CastMessage.decodeBody(Data([0x08, 0x00, 0x12, 0x04, 0x73]))
        }
        #expect(throws: CastFrameError.malformedProtobuf) {
            _ = try CastMessage.decodeBody(Data([0x08, 0x00, 0x12, 0x01, 0xff]))
        }
        var extended = pingFrame
        extended[3] = 0x5e
        // Unknown fields 8 (varint), 9 (bytes), and 10 (group containing a varint).
        extended.append(contentsOf: [0x40, 0x01, 0x4a, 0x02, 0xff, 0xff, 0x53, 0x08, 0x01, 0x54])
        #expect(try CastMessage.decodeFrame(extended) == ping)
    }

    @Test func loadCarriesLiveHLSMetadataAndReceiverSessionID() throws {
        let url = try #require(URL(string: "https://example.test/live.m3u8?variant=1080"))
        let logo = try #require(URL(string: "https://example.test/logo.png"))
        let media = CastMedia(url: url, title: "Example Live", imageURL: logo)
        let command = CastCommand.load(media, requestID: 7, sessionID: "receiver-session")
        let frame = try command.frame(from: "sender-0", to: "app-transport", on: .media)
        let message = try CastMessage.decodeFrame(frame)
        #expect(message.sourceID == "sender-0")
        #expect(message.destinationID == "app-transport")
        #expect(message.namespace == "urn:x-cast:com.google.cast.media")
        guard case .string(let json) = message.payload else {
            Issue.record("Expected a UTF-8 Cast payload")
            return
        }
        let payload = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(payload["type"] as? String == "LOAD")
        #expect(payload["requestId"] as? Int == 7)
        #expect(payload["sessionId"] as? String == "receiver-session")
        #expect(payload["mediaSessionId"] == nil)
        #expect(payload["autoplay"] as? Bool == true)
        let item = try #require(payload["media"] as? [String: Any])
        #expect(item["contentId"] as? String == "https://example.test/live.m3u8?variant=1080")
        #expect(item["contentType"] as? String == "application/x-mpegURL")
        #expect(item["streamType"] as? String == "LIVE")
        let metadata = try #require(item["metadata"] as? [String: Any])
        #expect(metadata["metadataType"] as? Int == 0)
        #expect(metadata["title"] as? String == "Example Live")
        #expect(metadata["images"] as? [[String: String]] == [["url": "https://example.test/logo.png"]])
        let withoutLogo = CastCommand.load(.init(url: url, title: "Other Live"), requestID: 8, sessionID: "receiver-session")
        let second = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(withoutLogo)) as? [String: Any])
        let secondMedia = try #require(second["media"] as? [String: Any])
        let secondMetadata = try #require(secondMedia["metadata"] as? [String: Any])
        #expect(second["requestId"] as? Int == 8)
        #expect(second["sessionId"] as? String == "receiver-session")
        #expect(secondMetadata["images"] == nil)
        #expect(item["hlsSegmentFormat"] == nil && item["hlsVideoSegmentFormat"] == nil)
    }

    // cast-9
    @Test func loadNamesTheSegmentFormatOfAnMP4Channel() throws {
        let media = CastMedia(url: URL(string: "https://example.test/live.m3u8")!, title: "Example Live", usesFMP4: true)
        let command = CastCommand.load(media, requestID: 7, sessionID: "receiver-session")
        let payload = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        let item = try #require(payload["media"] as? [String: Any])
        #expect(item["hlsSegmentFormat"] as? String == "fmp4")
        #expect(item["hlsVideoSegmentFormat"] as? String == "fmp4")
        #expect(item["contentType"] as? String == "application/x-mpegURL")
    }

    // cast-9
    @Test func playlistTellsItsSegmentFormatAndFirstQuality() throws {
        let base = try #require(URL(string: "https://example.test/tv/index.m3u8?key=1"))
        let mp4 = "\u{FEFF}#EXTM3U\r\n#EXT-X-TARGETDURATION:4\r\n  #EXT-X-MAP:URI=\"init.mp4\"\r\n#EXTINF:4,\r\n1.m4s\r\n"
        let ts = "#EXTM3U\n# no #EXT-X-MAP: here\n#EXTINF:4,\n1.ts\n"
        let master = "#EXTM3U\n#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1,URI=\"i.m3u8\"\n#EXT-X-STREAM-INF:BANDWIDTH=5\n\n# note\nhd/a.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=9\nb.m3u8\n"
        #expect(CastPlaylist(mp4)?.usesFMP4 == true)
        #expect(CastPlaylist(ts)?.usesFMP4 == false)
        #expect(CastPlaylist(mp4)?.firstQuality(relativeTo: base) == nil)
        #expect(CastPlaylist(master)?.usesFMP4 == false)
        #expect(CastPlaylist(master)?.firstQuality(relativeTo: base)?.absoluteString == "https://example.test/tv/hd/a.m3u8")
        #expect(CastPlaylist("<html>#EXT-X-MAP:</html>") == nil)
    }

    @Test func heartbeatPingsOnFiveSecondTicksAndStaleConnectionsTimeOut() {
        var stale = CastHeartbeat()
        #expect(stale.nextDeadline == .seconds(5))
        #expect(stale.poll(at: .milliseconds(4_999)) == .wait)
        #expect(stale.poll(at: .seconds(5)) == .ping)
        #expect(stale.poll(at: .seconds(5)) == .wait)
        #expect(stale.poll(at: .seconds(10)) == .ping)
        #expect(stale.poll(at: .seconds(15)) == .timedOut)
        stale.recordPong(at: .seconds(15))
        #expect(stale.poll(at: .seconds(15)) == .timedOut)

        var responsive = CastHeartbeat()
        #expect(responsive.poll(at: .seconds(5)) == .ping)
        responsive.recordPong(at: .seconds(6))
        #expect(responsive.poll(at: .seconds(10)) == .ping)
        #expect(responsive.poll(at: .seconds(15)) == .ping)
        #expect(responsive.poll(at: .seconds(20)) == .ping)
        #expect(responsive.nextDeadline == .seconds(21))
        #expect(responsive.poll(at: .milliseconds(20_999)) == .wait)
        #expect(responsive.poll(at: .seconds(21)) == .timedOut)
    }
}
