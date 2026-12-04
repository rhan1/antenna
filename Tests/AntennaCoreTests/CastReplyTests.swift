import XCTest
@testable import AntennaCore

final class CastReplyTests: XCTestCase {
    func testReceiverStatusWithoutTypeIsRecognized() throws {
        // AirScreen (Android) answers LAUNCH with a status body and no "type".
        let json = Data(#"{"requestId":2,"status":{"applications":[{"appId":"CC1AD845","sessionId":"s","transportId":"t"}]}}"#.utf8)
        let reply = try JSONDecoder().decode(CastReply.self, from: json)
        XCTAssertEqual(reply.type, "RECEIVER_STATUS")
        XCTAssertEqual(reply.requestId, 2)
    }

    func testExplicitTypeIsKept() throws {
        let reply = try JSONDecoder().decode(CastReply.self, from: Data(#"{"type":"PONG"}"#.utf8))
        XCTAssertEqual(reply.type, "PONG")
    }
}
