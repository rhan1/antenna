import Foundation
import Network
import Testing
@testable import AntennaCore

@Suite struct ProxyRelayTests {
    private func map(_ u: URL) -> URL { URL(string: "http://127.0.0.1:1/r/" + u.absoluteString.replacingOccurrences(of: "/", with: "~"))! }
    private func rw(_ text: String, base: String) -> [String] {
        HLSPlaylistRewriter.rewrite(text, base: URL(string: base)!, map: map).components(separatedBy: "\n")
    }

    @Test func relativeAndAbsoluteMediaLines() {
        let out = rw("#EXTM3U\n#EXTINF:4,\nseg1.ts\n#EXTINF:4,\n../x/seg2.ts?tok=a&b=c\n#EXTINF:4,\nhttps://cdn.example.org/s3.ts\n#EXTINF:4,\n/abs/s4.ts\n",
                     base: "https://a.example.com/live/main/index.m3u8?sess=1")
        #expect(out[0] == "#EXTM3U")
        #expect(out[1] == "#EXTINF:4,")
        #expect(out[2].hasSuffix("https:~~a.example.com~live~main~seg1.ts"))
        #expect(out[4].hasSuffix("https:~~a.example.com~live~x~seg2.ts?tok=a&b=c"))
        #expect(out[6].hasSuffix("https:~~cdn.example.org~s3.ts"))
        #expect(out[8].hasSuffix("https:~~a.example.com~abs~s4.ts"))
        #expect(out[9] == "")
    }

    @Test func tagURIs() {
        let text = """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="key.bin?k=1",IV=0x1
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="800@0"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="en",URI="audio/en.m3u8"
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1000,URI="iframe.m3u8"
        #EXT-X-PART:DURATION=0.5,URI="part1.mp4"
        #EXT-X-PRELOAD-HINT:TYPE=PART,URI="part2.mp4?x=1"
        #EXT-X-RENDITION-REPORT:URI="../other/index.m3u8",LAST-MSN=9
        #EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="skd://abc"
        #EXT-X-STREAM-INF:BANDWIDTH=1
        v/1.m3u8
        """
        let out = rw(text, base: "http://h.test/p/q/master.m3u8")
        #expect(out[1].contains("URI=\"http://127.0.0.1:1/r/http:~~h.test~p~q~key.bin?k=1\",IV=0x1"))
        #expect(out[2].contains("init.mp4\",BYTERANGE=\"800@0\"") && out[2].contains("127.0.0.1"))
        #expect(out[3].contains("GROUP-ID=\"aud\"") && out[3].contains("r/http:~~h.test~p~q~audio~en.m3u8\""))
        #expect(out[4].contains("127.0.0.1") && out[4].contains("iframe.m3u8"))
        #expect(out[5].contains("127.0.0.1") && out[5].contains("part1.mp4"))
        #expect(out[6].contains("127.0.0.1") && out[6].contains("part2.mp4?x=1"))
        #expect(out[7].contains("http:~~h.test~p~other~index.m3u8\",LAST-MSN=9"))
        #expect(out[8].contains("URI=\"skd://abc\""))
        #expect(out[10].hasSuffix("http:~~h.test~p~q~v~1.m3u8"))
    }

    @Test func redirectedBaseResolvesRelative() {
        // The caller passes the FINAL url after redirects; relative URIs must resolve against that, not the original.
        let out = rw("#EXTM3U\n#EXTINF:1,\nseg.ts\n", base: "https://edge7.cdn.test/hls/v1/index.m3u8")
        #expect(out[2].hasSuffix("https:~~edge7.cdn.test~hls~v1~seg.ts"))
    }

    @Test func crlfAndCommentsPreserved() {
        let out = HLSPlaylistRewriter.rewrite("#EXTM3U\r\n# a comment\r\n#EXTINF:1,\r\ns.ts\r\n", base: URL(string: "http://h/a/i.m3u8")!, map: map)
        #expect(out.hasPrefix("#EXTM3U\r\n# a comment\r\n#EXTINF:1,\r\n"))
        #expect(out.contains("http:~~h~a~s.ts\r\n"))
    }

    @Test func playlistSniff() {
        #expect(HLSPlaylistRewriter.looksLikePlaylist(Data("#EXTM3U\n".utf8)))
        #expect(HLSPlaylistRewriter.looksLikePlaylist(Data([0xEF, 0xBB, 0xBF] + Array("  \n#EXTM3U".utf8))))
        #expect(!HLSPlaylistRewriter.looksLikePlaylist(Data([0x47, 0x40, 0x00, 0x10, 0, 0, 0, 0])))
    }

    @Test func localURLRoundTrip() throws {
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        let remote = URL(string: "https://x.example.com/a/b.m3u8?t=1&u=%20z")!
        let local = relay.localURL(for: remote)
        #expect(local.host == "127.0.0.1" && local.port == Int(relay.port) && local.pathExtension == "m3u8")
        #expect(ProxyRelay.remoteURL(fromPath: local.path) == remote)
        #expect(ProxyRelay.remoteURL(fromPath: "/nope") == nil)
    }

    @Test func proxyConfigParsing() {
        let c = ProxyConfig(urlString: "https://us1.proxy.test:89", username: "u", password: "p")
        #expect(c?.host == "us1.proxy.test" && c?.port == 89 && c?.scheme == .https && c?.username == "u")
        #expect(ProxyConfig(urlString: "http://h:3128")?.scheme == .http)
    }
}

@Suite struct ProxyRelayRecoveryTests {
    @Test func recoveryIsBoundedAndResetsForAnExplicitRouteChange() throws {
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        let transient = NSError(domain: "CoreMediaErrorDomain", code: -12865)
        #expect(relay.recoverPlayback(after: transient))
        #expect(relay.stats.playbackRecoveries == 1)
        #expect(!relay.recoverPlayback(after: transient))
        #expect(relay.stats.playbackRecoveries == 1)
        relay.reconfigure(config: nil, headers: [:])
        #expect(relay.recoverPlayback(after: transient))
        #expect(relay.stats.playbackRecoveries == 2)
    }

    @Test func permanentErrorsDoNotConsumeTheRecovery() throws {
        let relay = try ProxyRelay(config: nil)
        defer { relay.stop() }
        #expect(!relay.recoverPlayback(after: NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired)))
        #expect(!relay.recoverPlayback(after: NSError(domain: "CoreMediaErrorDomain", code: -12660)))
        #expect(!relay.recoverPlayback(after: NSError(domain: "example.com", code: -12865)))
        #expect(relay.stats.playbackRecoveries == 0)
        let wrapped = NSError(domain: "AVFoundationErrorDomain", code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: "CoreMediaErrorDomain", code: -12865)])
        #expect(relay.recoverPlayback(after: wrapped))
        #expect(relay.stats.playbackRecoveries == 1)
    }

    @Test func transientClassificationRedAndGreen() {
        for code in [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost] {
            #expect(ProxyRelay.isRecoverablePlaybackError(NSError(domain: NSURLErrorDomain, code: code)))
        }
        for code in [NSURLErrorCancelled, NSURLErrorBadServerResponse, NSURLErrorUserAuthenticationRequired] {
            #expect(!ProxyRelay.isRecoverablePlaybackError(NSError(domain: NSURLErrorDomain, code: code)))
        }
    }
}

@Suite struct ProxyRelayExchangeTests {
    final class RedirectCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var request: URLRequest?
        func set(_ request: URLRequest?) { lock.withLock { self.request = request } }
        var value: URLRequest? { lock.withLock { request } }
    }
    @Test func redirectUsesOriginalRouteSnapshotAndPreservesRange() throws {
        let first = ProxyConfig(host: "first.example.com", port: 89, username: "fake-first", password: "fake-pass", scheme: .https)
        let relay = try ProxyRelay(config: first, headers: ["Referer": "https://first.example.com/"])
        defer { relay.stop() }
        let connection = NWConnection(host: "127.0.0.1", port: 1, using: .tcp)
        let exchange = RelayExchange(relay: relay, conn: connection, head: false, config: first, headers: relay.headers)
        relay.reconfigure(config: ProxyConfig(host: "second.example.com", port: 89), headers: ["Referer": "https://second.example.com/"])
        #expect(exchange.config == first)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        var original = URLRequest(url: URL(string: "https://first.example.com/segment.ts")!)
        original.setValue("bytes=10-19", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: original) // Deliberately never resumed; no external traffic.
        let target = URLRequest(url: URL(string: "https://edge.example.com/segment.ts")!)
        let response = HTTPURLResponse(url: original.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let capture = RedirectCapture()
        let delegate: URLSessionTaskDelegate = exchange
        delegate.urlSession?(session, task: task, willPerformHTTPRedirection: response, newRequest: target) { capture.set($0) }
        let redirected = capture.value
        #expect(redirected?.value(forHTTPHeaderField: "Referer") == "https://first.example.com/")
        #expect(redirected?.value(forHTTPHeaderField: "Referer") != "https://second.example.com/")
        #expect(redirected?.value(forHTTPHeaderField: "Range") == "bytes=10-19")
    }
}
