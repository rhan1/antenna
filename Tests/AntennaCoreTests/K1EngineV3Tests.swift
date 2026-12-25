import Foundation
import XCTest
@testable import AntennaCore

/// Fake dual-engine player exercising `MPVEnginePolicy` together with `PlaybackStateMachine`.
private final class FakeDualEnginePlayer {
    struct LoadEvent: Equatable {
        var streamIndex: Int
        var url: URL
        var engine: MPVEnginePolicy.Engine
    }

    let mpvAvailable: Bool
    var machine = PlaybackStateMachine()
    var streams: [StreamSource] = []
    var activeEngine: MPVEnginePolicy.Engine = .av
    var currentStreamIndex = 0
    var mpvTriedForCurrentStream = false
    var loads: [LoadEvent] = []
    var unavailableShown = false

    init(mpvAvailable: Bool) {
        self.mpvAvailable = mpvAvailable
    }

    func play(_ channel: Channel) {
        streams = MPVEnginePolicy.streams(for: channel, mpvAvailable: mpvAvailable)
        mpvTriedForCurrentStream = false
        apply(machine.handle(.start(streamCount: streams.count)))
    }

    func avStartedPlaying() {
        apply(machine.handle(.didStartPlaying))
    }

    func avFailed(_ failure: MPVEnginePolicy.AVFailure, message: String) {
        if let fallback = MPVEnginePolicy.fallbackEngine(
            current: activeEngine,
            failure: failure,
            mpvAvailable: mpvAvailable,
            mpvAlreadyTried: mpvTriedForCurrentStream
        ) {
            // Retry the SAME URL once with mpv before forwarding to the retry state machine.
            activeEngine = fallback
            mpvTriedForCurrentStream = true
            loads.append(LoadEvent(streamIndex: currentStreamIndex, url: streams[currentStreamIndex].url, engine: fallback))
            return
        }
        switch failure {
        case .noDecodableVideo, .unsupportedFormat:
            apply(machine.handle(.unplayable(message)))
        case .other:
            apply(machine.handle(.failed(message)))
        }
    }

    func mpvStartedPlaying() {
        apply(machine.handle(.didStartPlaying))
    }

    func mpvFailed(_ message: String) {
        apply(machine.handle(.unplayable(message)))
    }

    private func apply(_ actions: [PlaybackStateMachine.Action]) {
        for action in actions {
            switch action {
            case .load(let index, _):
                guard streams.indices.contains(index) else { continue }
                if index != currentStreamIndex {
                    mpvTriedForCurrentStream = false
                }
                currentStreamIndex = index
                let url = streams[index].url
                let engine = MPVEnginePolicy.initialEngine(for: url, mpvAvailable: mpvAvailable)
                activeEngine = engine
                if engine == .mpv { mpvTriedForCurrentStream = true }
                loads.append(LoadEvent(streamIndex: index, url: url, engine: engine))
            case .showUnavailable:
                unavailableShown = true
            case .hideUnavailable:
                unavailableShown = false
            case .armTimer, .cancelTimer, .stopPlayer:
                break
            }
        }
    }
}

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
        let player = FakeDualEnginePlayer(mpvAvailable: true)
        let us = Channel(id: "bloomberg-us", name: "Bloomberg TV US", streams: [StreamSource(url: hlsURL, quality: "720p")], isSeed: true)

        player.play(us)
        player.avStartedPlaying()

        XCTAssertEqual(player.activeEngine, .av)
        XCTAssertEqual(player.loads, [.init(streamIndex: 0, url: hlsURL, engine: .av)])
        XCTAssertEqual(player.machine.phase, .playing(stream: 0))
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

        // Fake player tries AVPlayer on 2160p -> no decodable video -> switches to mpv on SAME URL.
        let player = FakeDualEnginePlayer(mpvAvailable: true)
        player.play(plus)
        XCTAssertEqual(player.loads.first, .init(streamIndex: 0, url: plus4KURL, engine: .av))

        player.avFailed(.noDecodableVideo, message: "no decodable video track")
        player.mpvStartedPlaying()

        XCTAssertEqual(player.activeEngine, .mpv)
        XCTAssertEqual(player.loads, [
            .init(streamIndex: 0, url: plus4KURL, engine: .av),
            .init(streamIndex: 0, url: plus4KURL, engine: .mpv),
        ])
        XCTAssertEqual(player.machine.phase, .playing(stream: 0))
    }

    func testMPVFailureAdvancesToNextStreamWithoutLooping() throws {
        let plus = FirstLaunchFixture.channel
        let plus4KURL = FirstLaunchFixture.high.url
        let plusH264URL = FirstLaunchFixture.compatible.url

        let player = FakeDualEnginePlayer(mpvAvailable: true)
        player.play(plus)
        player.avFailed(.unsupportedFormat, message: "unsupported format")
        XCTAssertEqual(player.activeEngine, .mpv)

        // Second failure after mpv was already tried advances to stream 1 (1080p H.264 on AVPlayer).
        player.mpvFailed("mpv decode failed")
        player.avStartedPlaying()

        XCTAssertEqual(player.activeEngine, .av)
        XCTAssertEqual(player.loads, [
            .init(streamIndex: 0, url: plus4KURL, engine: .av),
            .init(streamIndex: 0, url: plus4KURL, engine: .mpv),
            .init(streamIndex: 1, url: plusH264URL, engine: .av),
        ])
        XCTAssertEqual(player.machine.phase, .playing(stream: 1))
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
        let player = FakeDualEnginePlayer(mpvAvailable: true)
        let ch = Channel(id: "net.test@SD", name: "Net", streams: [StreamSource(url: hlsURL)])

        player.play(ch)
        player.avFailed(.other, message: "NSURLErrorDomain -1001: timed out")

        XCTAssertEqual(player.activeEngine, .av)
        XCTAssertEqual(player.loads.map(\.engine), [.av, .av])
        XCTAssertEqual(player.machine.phase, .loading(stream: 0, attempt: 1))
    }

    func testNonHLSStreamSelectionAndListingPolicyRedGreen() {
        // RED: without libmpv, non-HLS (.mpd) is NOT listable and never selects mpv.
        XCTAssertFalse(MPVEnginePolicy.isListableStreamURL(dashURL, mpvAvailable: false))
        XCTAssertEqual(MPVEnginePolicy.initialEngine(for: dashURL, mpvAvailable: false), .av)

        // GREEN: with libmpv, non-HLS (.mpd) is listable and starts directly on mpv.
        XCTAssertTrue(MPVEnginePolicy.isListableStreamURL(dashURL, mpvAvailable: true))
        XCTAssertEqual(MPVEnginePolicy.initialEngine(for: dashURL, mpvAvailable: true), .mpv)

        // RED: bare-IP non-HLS streams remain rejected even with libmpv.
        XCTAssertFalse(MPVEnginePolicy.isListableStreamURL(bareIPDashURL, mpvAvailable: true))

        let player = FakeDualEnginePlayer(mpvAvailable: true)
        let dashChannel = Channel(id: "dash.test@HD", name: "DASH", streams: [StreamSource(url: dashURL)])
        player.play(dashChannel)
        player.mpvStartedPlaying()
        XCTAssertEqual(player.loads, [.init(streamIndex: 0, url: dashURL, engine: .mpv)])
    }
}
