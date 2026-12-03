import Foundation
@testable import AntennaCore

enum FirstLaunchFixture {
    static let high = StreamSource(url: URL(string: "https://example.com/live/hevc.m3u8")!, userAgent: "fixture-agent", quality: "2160p")
    static let compatible = StreamSource(url: URL(string: "https://example.com/live/h264.m3u8")!, referrer: "https://example.com", quality: "1080p")
    static let channel = Channel(id: Seed.firstLaunchChannelID, name: Seed.firstLaunchChannelID,
                                 streams: [compatible, high], iptvChannelID: "BloombergTV.us")
}
