import Foundation
import XCTest
@testable import AntennaCore

/// The rules for choosing a player and ordering streams. The app's real player follows them in PlaybackAppTests.
final class K1EngineV3Tests: XCTestCase {
    func testDeclaredVideoCapabilitiesPreservePlayableAndIncompleteMasters() {
        func master(_ codec: String) -> String {
            "#EXTM3U\n#EXT-X-STREAM-INF:CODECS=\"\(codec),mp4a.40.2\",BANDWIDTH=100\nvideo.m3u8\n"
        }
        let supported: (String) -> Bool = { $0.hasPrefix("avc1.") || $0.hasPrefix("hvc1.") }
        XCTAssertTrue(MPVEnginePolicy.hasNoPlayableVideoVariant(in: master("hev1.1.1.L153.90"), supportsCodecs: supported))
        XCTAssertFalse(MPVEnginePolicy.hasNoPlayableVideoVariant(in: master("avc1.640028"), supportsCodecs: supported))
        XCTAssertFalse(MPVEnginePolicy.hasNoPlayableVideoVariant(in: master("hev1.1.1.L153.90") + master("hvc1.1.1.L153.90"), supportsCodecs: supported))
        XCTAssertFalse(MPVEnginePolicy.hasNoPlayableVideoVariant(in: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100\nx.m3u8", supportsCodecs: supported))
        XCTAssertFalse(MPVEnginePolicy.hasNoPlayableVideoVariant(in: master("mp4a.40.2"), supportsCodecs: supported))
    }

    private let hlsURL = URL(string: "https://example.com/us.m3u8")!
    private let dashURL = URL(string: "https://example.test/live/stream.mpd")!
    private let bareIPDashURL = URL(string: "http://23.237.104.106:8080/live/stream.mpd")!

    func testPlayableHLSStaysOnAVPlayerEvenWhenMPVIsAvailable() {
        XCTAssertEqual(MPVEnginePolicy.initialEngine(for: hlsURL, mpvAvailable: true), .av)
    }

    func testFirstLaunch4KOrderingAndUnplayableHandoffToMPV() throws {
        let plus = FirstLaunchFixture.channel
        let plus4KURL = FirstLaunchFixture.high.url
        let plusH264URL = FirstLaunchFixture.compatible.url

        // RED (no libmpv): existing v2 order (1080p H.264 first), no mpv handoff.
        XCTAssertEqual(MPVEnginePolicy.streams(for: plus, mpvAvailable: false).first?.url, plusH264URL)

        // GREEN (with libmpv): 2160p HEVC first, 1080p H.264 second.
        let mpvStreams = MPVEnginePolicy.streams(for: plus, mpvAvailable: true)
        XCTAssertEqual(mpvStreams.prefix(2).map(\.url), [plus4KURL, plusH264URL])

        // AVPlayer cannot decode the 2160p one -> mpv gets the SAME URL, once.
        for failure in [MPVEnginePolicy.AVFailure.noDecodableVideo, .unsupportedFormat] {
            XCTAssertEqual(MPVEnginePolicy.fallbackEngine(current: .av, failure: failure, mpvAvailable: true, mpvAlreadyTried: false), .mpv)
            XCTAssertNil(MPVEnginePolicy.fallbackEngine(current: .mpv, failure: failure, mpvAvailable: true, mpvAlreadyTried: true))
            XCTAssertNil(MPVEnginePolicy.fallbackEngine(current: .av, failure: failure, mpvAvailable: true, mpvAlreadyTried: true))
            XCTAssertNil(MPVEnginePolicy.fallbackEngine(current: .av, failure: failure, mpvAvailable: false, mpvAlreadyTried: false))
        }
    }

    func testCatalogOrderingPreservesMetadataAndDoesNotInventAddresses() {
        var channel = FirstLaunchFixture.channel
        let unknown = StreamSource(url: URL(string: "https://example.com/unknown.m3u8")!)
        channel.streams = [unknown, FirstLaunchFixture.compatible, FirstLaunchFixture.high]
        XCTAssertEqual(MPVEnginePolicy.streams(for: channel, mpvAvailable: true),
                       [FirstLaunchFixture.high, FirstLaunchFixture.compatible, unknown])
        XCTAssertEqual(MPVEnginePolicy.streams(for: channel, mpvAvailable: false),
                       [FirstLaunchFixture.compatible, unknown, FirstLaunchFixture.high])
        channel.streams = [unknown]
        XCTAssertEqual(MPVEnginePolicy.streams(for: channel, mpvAvailable: true), [unknown])
        channel.streams = []
        XCTAssertEqual(MPVEnginePolicy.streams(for: channel, mpvAvailable: true), [])
        channel.id = "Other.us@HD"
        channel.streams = [unknown, FirstLaunchFixture.high]
        XCTAssertEqual(MPVEnginePolicy.streams(for: channel, mpvAvailable: true), channel.streams)
    }

    // playback-5
    func testAvailabilityOrderingPreservesCatalogAndFirstLaunchOrder() {
        let offline = StreamSource(url: URL(string: "https://example.com/offline.m3u8")!)
        let blocked = StreamSource(url: URL(string: "https://example.com/blocked.m3u8")!, labels: ["Geo-blocked"])
        let unchecked = StreamSource(url: URL(string: "https://example.com/unchecked.m3u8")!)
        let ok = StreamSource(url: URL(string: "https://example.com/ok.m3u8")!)
        let statuses: [URL: StreamStatus] = [
            offline.url: .offline, blocked.url: .blocked, unchecked.url: .unknown, ok.url: .ok,
        ]
        let lookup: (StreamSource) -> [StreamAvailability] = {
            [StreamAvailability(status: statuses[$0.url] ?? .unknown, labels: $0.labels ?? [])]
        }

        let ordinary = Channel(id: "bbc.eu@SD", name: "BBC News Europe", streams: [offline, blocked, unchecked, ok])
        XCTAssertEqual(MPVEnginePolicy.streams(for: ordinary, mpvAvailable: true, availability: lookup),
                       [unchecked, ok, blocked, offline],
                       "working or unchecked first in catalog order, then blocked, then offline")

        // Keep the first-launch channel's special 4K/H.264 order inside each availability tier.
        let highDead = StreamSource(url: URL(string: "https://example.com/4k-dead.m3u8")!, quality: "2160p")
        let highOK = StreamSource(url: URL(string: "https://example.com/4k-ok.m3u8")!, quality: "2160p")
        let compatOK = StreamSource(url: URL(string: "https://example.com/1080p-ok.m3u8")!, quality: "1080p")
        let firstLaunch = Channel(id: Seed.firstLaunchChannelID, name: Seed.firstLaunchChannelID,
                                  streams: [compatOK, highDead, highOK])
        let tvStatuses: [URL: StreamStatus] = [highDead.url: .offline, highOK.url: .ok, compatOK.url: .ok]
        let tvLookup: (StreamSource) -> [StreamAvailability] = { [StreamAvailability(status: tvStatuses[$0.url] ?? .unknown)] }

        XCTAssertEqual(MPVEnginePolicy.streams(for: firstLaunch, mpvAvailable: true, availability: tvLookup),
                       [highOK, compatOK, highDead],
                       "with mpv, working 4K stays ahead of working 1080p while known-offline 4K moves last")
        XCTAssertEqual(MPVEnginePolicy.streams(for: firstLaunch, mpvAvailable: false, availability: tvLookup),
                       [compatOK, highOK, highDead],
                       "without mpv, working 1080p stays ahead of working 4K while known-offline 4K moves last")
    }

    func testNetworkErrorDoesNotRouteToMPV() {
        XCTAssertNil(MPVEnginePolicy.fallbackEngine(current: .av, failure: .other, mpvAvailable: true, mpvAlreadyTried: false))
    }

    func testNonHLSStreamSelectionAndListingPolicyRedGreen() {
        // RED: without libmpv, non-HLS (.mpd) is NOT listable and never selects mpv.
        XCTAssertFalse(MPVEnginePolicy.isListableStreamURL(dashURL, mpvAvailable: false))
        XCTAssertEqual(MPVEnginePolicy.initialEngine(for: dashURL, mpvAvailable: false), .av)

        // libmpv's ffmpeg has no DASH reader, so .mpd stays unlisted with it too; other non-HLS links are listed.
        XCTAssertFalse(MPVEnginePolicy.isListableStreamURL(dashURL, mpvAvailable: true))
        XCTAssertTrue(MPVEnginePolicy.isListableStreamURL(URL(string: "https://example.test/live/stream.ts")!, mpvAvailable: true))
        XCTAssertEqual(MPVEnginePolicy.initialEngine(for: dashURL, mpvAvailable: true), .mpv)

        // RED: bare-IP non-HLS streams remain rejected even with libmpv.
        XCTAssertFalse(MPVEnginePolicy.isListableStreamURL(bareIPDashURL, mpvAvailable: true))
    }
}
