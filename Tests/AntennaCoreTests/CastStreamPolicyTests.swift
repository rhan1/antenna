import AntennaCore
import Foundation
import Testing

@Suite struct CastStreamPolicyTests {
    private func makeChannel(streams: [StreamSource]) -> Channel {
        Channel(id: "sample-channel", name: "Sample Channel", streams: streams)
    }

    @Test func rejectsHEVCAnd2160HLSStreams() {
        let streams = [
            StreamSource(url: URL(string: "https://streams.invalid/live/uhd/master.m3u8")!, quality: "2160p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/qhd/master.m3u8")!, quality: "1440p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/HEVC/master.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/h265/master.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/h.265/master.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/Hev1/master.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/HVC1/master.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/2160/master.m3u8")!, quality: nil),
            StreamSource(url: URL(string: "https://streams.invalid/live/meta-codec/master.m3u8")!, quality: "1080p HEVC"),
            StreamSource(url: URL(string: "https://streams.invalid/live/meta-h265/master.m3u8")!, quality: "H.265"),
            StreamSource(url: URL(string: "https://streams.invalid/live/h264-1080/master.m3u8")!, quality: "1080p"),
        ]

        let selected = CastStreamPolicy.preferred(for: makeChannel(streams: streams))
        #expect(selected == streams.last)
    }

    @Test func chooses1080H264Over720() {
        let low = StreamSource(url: URL(string: "https://streams.invalid/live/480/index.m3u8")!, quality: "480p")
        let hd720 = StreamSource(url: URL(string: "https://streams.invalid/live/720/index.m3u8")!, quality: "720p")
        let hd1080 = StreamSource(url: URL(string: "https://streams.invalid/live/1080/index.m3u8")!, quality: "1080p")

        let selected = CastStreamPolicy.preferred(for: makeChannel(streams: [hd720, hd1080, low]))
        #expect(selected == hd1080)
    }

    @Test func breaksEqualQualityTiesStably() {
        let first1080 = StreamSource(url: URL(string: "https://primary.invalid/live/a.m3u8")!, quality: "1080p")
        let second1080 = StreamSource(url: URL(string: "https://backup.invalid/live/b.m3u8")!, quality: "1080p")
        let hd720 = StreamSource(url: URL(string: "https://backup.invalid/live/c.m3u8")!, quality: "720p")

        let selected = CastStreamPolicy.preferred(for: makeChannel(streams: [hd720, first1080, second1080]))
        #expect(selected == first1080)

        let firstUnknown = StreamSource(url: URL(string: "https://primary.invalid/live/u1.m3u8")!, quality: nil)
        let secondUnknown = StreamSource(url: URL(string: "https://backup.invalid/live/u2.m3u8")!, quality: nil)
        let selectedUnknown = CastStreamPolicy.preferred(for: makeChannel(streams: [firstUnknown, secondUnknown]))
        #expect(selectedUnknown == firstUnknown)
    }

    @Test func preservesOriginalStreamRequestMetadata() {
        let expected = StreamSource(
            url: URL(string: "https://cdn.invalid/live/main.m3u8?session=demo")!,
            userAgent: "AntennaCastTest/1.0",
            referrer: "https://player.invalid/embed",
            quality: "1080p",
            title: "Primary HD",
            labels: ["hd", "main"]
        )
        let fallback = StreamSource(
            url: URL(string: "https://cdn.invalid/live/fallback.m3u8")!,
            quality: "720p"
        )

        let selected = CastStreamPolicy.preferred(for: makeChannel(streams: [fallback, expected]))
        #expect(selected == expected)
        #expect(selected?.userAgent == "AntennaCastTest/1.0")
        #expect(selected?.referrer == "https://player.invalid/embed")
        #expect(selected?.title == "Primary HD")
        #expect(selected?.labels == ["hd", "main"])
        #expect(selected?.httpHeaders == [
            "User-Agent": "AntennaCastTest/1.0",
            "Referer": "https://player.invalid/embed",
        ])
    }

    @Test func rejectsNonHLSStreams() {
        let dash = StreamSource(url: URL(string: "https://streams.invalid/live/manifest.mpd")!, quality: "1080p")
        let mp4 = StreamSource(url: URL(string: "https://streams.invalid/live/video.mp4")!, quality: "1080p")
        let rawTS = StreamSource(url: URL(string: "https://streams.invalid/live/stream.ts")!, quality: "1080p")
        let hls720 = StreamSource(url: URL(string: "https://streams.invalid/live/playlist.m3u8")!, quality: "720p")

        let selected = CastStreamPolicy.preferred(for: makeChannel(streams: [dash, mp4, rawTS, hls720]))
        #expect(selected == hls720)
        #expect(CastStreamPolicy.preferred(for: makeChannel(streams: [dash, mp4, rawTS])) == nil)
    }

    @Test func returnsNilWhenNoCompatibleStreamExists() {
        #expect(CastStreamPolicy.preferred(for: makeChannel(streams: [])) == nil)

        let incompatible = [
            StreamSource(url: URL(string: "https://streams.invalid/live/main.m3u8")!, quality: "4K"),
            StreamSource(url: URL(string: "https://streams.invalid/live/ultra.m3u8")!, quality: "UHD"),
            StreamSource(url: URL(string: "https://streams.invalid/live/uhd.m3u8")!, quality: "2160p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/hevc/index.m3u8")!, quality: "1080p"),
            StreamSource(url: URL(string: "https://streams.invalid/live/hvc1/index.m3u8")!, quality: nil),
            StreamSource(url: URL(string: "https://streams.invalid/live/manifest.mpd")!, quality: "1080p"),
        ]
        #expect(CastStreamPolicy.preferred(for: makeChannel(streams: incompatible)) == nil)
    }

    @Test func allowsUnknownQualityHLSFallbackWithoutHighCodecMarkers() {
        let hevcUnknown = StreamSource(url: URL(string: "https://streams.invalid/live/hev1/stream.m3u8")!, quality: nil)
        let cleanUnknown = StreamSource(url: URL(string: "https://streams.invalid/live/default/stream.m3u8")!, quality: nil)

        let fallback = CastStreamPolicy.preferred(for: makeChannel(streams: [hevcUnknown, cleanUnknown]))
        #expect(fallback == cleanUnknown)

        let advertised720 = StreamSource(url: URL(string: "https://streams.invalid/live/720/stream.m3u8")!, quality: "720p")
        let ranked = CastStreamPolicy.preferred(for: makeChannel(streams: [cleanUnknown, advertised720]))
        #expect(ranked == advertised720)
    }

    // cast-20
    @Test(arguments: [
        "/livemaster/w4kz7pki62_nts_tv/playlist.m3u8",
        "/streams/in/YuppTV/ZeeTeluguHD.m3u8",
        "/ptnr-yupptv/title-zee24kalak/v1/3.m3u8",
        "/hls/iptv_providers/fhvtgifbqbcjp0g19mdd76t18tpalu4k.m3u8",
        "/live/S62628868/uhdWBlkC1AoO/playlist.m3u8",
        "/dvr/rewind-21600.m3u8",
    ])
    func acceptsMarksThatAreOnlyPartOfAWord(path: String) {
        let stream = StreamSource(url: URL(string: "https://streams.invalid\(path)")!, quality: "1080p")
        #expect(CastStreamPolicy.preferred(for: makeChannel(streams: [stream])) == stream)
    }

    // cast-20
    @Test(arguments: [
        ("/live/test_stingray_iconcerts_hd_hevc50/playlist.m3u8", nil),
        ("/cnl/cl_h265/cl_h265.m3u8", nil),
        ("/Clarity_4K.m3u8", nil),
        ("/live/3840x2160p50/index.m3u8", nil),
        ("/live/main.m3u8", "FunBox UHD"),
        ("/live/main.m3u8", "Sport 1 (2160p)"),
    ] as [(String, String?)])
    func stillRefusesMarksThatAreWholeWords(path: String, title: String?) {
        let stream = StreamSource(url: URL(string: "https://streams.invalid\(path)")!, title: title)
        #expect(CastStreamPolicy.preferred(for: makeChannel(streams: [stream])) == nil)
    }
}
