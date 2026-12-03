import AVFoundation
import AntennaCore
import Foundation

// relay-probe --url <m3u8> [--proxy http://host:port] [--proxy-user U --proxy-pass P] [--ua UA] [--referer R] [--seconds N] [--no-relay]
// Plays MUTED (isMuted + volume 0 before play) and prints one JSON object.

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ n: String) -> String? { if let i = args.firstIndex(of: n), i + 1 < args.count { return args[i + 1] }; return nil }
// relay-probe --nord-country <ISO> --url ...   (proxy from NordVPN directory + Keychain)
// relay-probe --route-test <channelCountry> <ok|offline|blocked|unknown> [--mode whenBlocked|always|off] [--current XX] [--fail 403]
// relay-probe --switch-test US,UK,US [--seconds N]   (one process, one relay; times each switch to first advancing frame)
if let i = args.firstIndex(of: "--route-test") {
    guard i + 2 < args.count, let st = StreamStatus(rawValue: args[i + 2]) else { print("usage: --route-test <country> <ok|offline|blocked|unknown>"); exit(2) }
    var cur: String? = opt("--current")
    if cur == nil { cur = await CurrentCountryProvider().current() }
    let mode = RoutingMode(rawValue: opt("--mode") ?? "whenBlocked") ?? .whenBlocked
    let d = RegionRoutingPolicy.decide(RegionRoutingInput(channelCountry: args[i + 1], streams: [StreamAvailability(status: st, labels: args.contains("--geo-label") ? ["Geo-blocked"] : [])],
                                                          currentCountry: cur, mode: mode, hasProvider: KeychainCredentials.exists(service: NordProxyDirectory.keychainService),
                                                          directFailureStatus: opt("--fail").flatMap(Int.init)))
    print("current=\(cur ?? "?") mode=\(mode.rawValue) -> \(d.route) | \(d.reason)")
    exit(0)
}
if let list = opt("--switch-test") {
    let urls: [String: String] = [
        "US": "https://amg01918-cnnus-amg01918c1-vizio-us-1813.playouts.now.amagi.tv/playlist/amg01918-cnnus-cnnheadlines-vizious/playlist.m3u8",
        "UK": "https://vs-hls-push-uk-live.akamaized.net/x=4/i=urn:bbc:pips:service:bbc_news_channel_hd/mobile_wifi_main_hd_abr_v2.m3u8",
    ]
    let hold = Double(opt("--seconds") ?? "12") ?? 12
    let router = RegionRouter(provider: NordProxyProvider(), settings: RegionRoutingSettings(activeProviderID: "nord", defaultMode: .always))
    let player = AVPlayer(); player.isMuted = true; player.volume = 0
    var results: [[String: Any]] = []
    for cc in list.split(separator: ",").map(String.init) {
        guard let u = urls[cc].flatMap(URL.init(string:)) else { print("no test url for \(cc)"); exit(2) }
        let t0 = Date()
        let ch = Channel(id: "t-\(cc)", name: cc, country: cc, streams: [])
        let r = await router.playableURL(for: StreamSource(url: u), channel: ch)
        let tRoute = Date().timeIntervalSince(t0)
        let item = AVPlayerItem(url: r.url)
        player.replaceCurrentItem(with: item); player.isMuted = true; player.volume = 0; player.play()
        var first: Double?; var base: Double?
        let limit = Date().addingTimeInterval(hold + 20)
        while Date() < limit {
            try? await Task.sleep(nanoseconds: 100_000_000)
            player.isMuted = true; player.volume = 0
            let ct = player.currentTime().seconds
            if player.timeControlStatus == .playing, ct.isFinite {
                if base == nil { base = ct }
                if first == nil, ct - base! > 0.3 { first = Date().timeIntervalSince(t0) }
            }
            if first != nil, Date().timeIntervalSince(t0) > hold { break }
        }
        var row: [String: Any] = ["country": cc, "route": "\(r.route.route)", "routeSetupSeconds": (tRoute * 100).rounded() / 100]
        row["switchToFirstAdvancingFrameSeconds"] = first.map { ($0 * 100).rounded() / 100 } ?? NSNull()
        row["playing"] = first != nil
        if let e = item.error as NSError? { row["itemError"] = "\(e.domain) \(e.code)" }
        results.append(row)
    }
    player.pause(); router.stop()
    let d = try! JSONSerialization.data(withJSONObject: results, options: [.sortedKeys])
    print(String(decoding: d, as: UTF8.self))
    exit(results.allSatisfy { ($0["playing"] as? Bool) == true } ? 0 : 1)
}

guard let urlStr = opt("--url"), let url = URL(string: urlStr) else {
    FileHandle.standardError.write(Data("usage: relay-probe --url <m3u8> [--proxy http://host:port] [--proxy-user U --proxy-pass P] [--seconds N] [--no-relay]\n".utf8))
    exit(2)
}
let seconds = Double(opt("--seconds") ?? "30") ?? 30
let noRelay = args.contains("--no-relay")
var proxy: ProxyConfig?
var nordTag: String?
let providerCountry = opt("--nord-country") ?? opt("--country")
if let cc = providerCountry, args.contains("--nord-country") || args.contains("--custom-providers") {
    // Resolve off the main thread and block: awaiting here would resume the rest of main.swift off the main run loop and AVPlayer would never load.
    let provider: RegionProxyProvider = opt("--custom-providers").map { CustomProxyProvider(file: URL(fileURLWithPath: $0)) } ?? NordProxyProvider()
    let sem = DispatchSemaphore(value: 0)
    final class Box: @unchecked Sendable { var cfg: ProxyConfig?; var err: String? }
    let box = Box()
    Task.detached { do { box.cfg = try await provider.proxy(for: cc) } catch { box.err = "\(error)" }; sem.signal() }
    sem.wait()
    if let e = box.err { print("nord proxy lookup failed: \(e)"); exit(1) }
    guard let found = box.cfg else { print("provider \(provider.id) has no route for \(cc)"); exit(1) }
    proxy = found; nordTag = "\(provider.id)-\(normalizedCountryCode(cc))"
} else if let p = opt("--proxy") {
    guard let c = ProxyConfig(urlString: p, username: opt("--proxy-user"), password: opt("--proxy-pass")) else { print("bad --proxy"); exit(2) }
    proxy = c
}
var hdrs: [String: String] = [:]
if let ua = opt("--ua") { hdrs["User-Agent"] = ua }
if let r = opt("--referer") { hdrs["Referer"] = r }

func cpuSeconds() -> Double {
    var u = rusage(); getrusage(RUSAGE_SELF, &u)
    func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return s(u.ru_utime) + s(u.ru_stime)
}

final class Probe: @unchecked Sendable {
    var stalls = 0
    var errors: [String] = []
}
let probe = Probe()

let relay: ProxyRelay? = noRelay ? nil : try ProxyRelay(config: proxy, headers: hdrs)
let playURL = relay?.localURL(for: url) ?? url
var options: [String: Any] = [:]
if noRelay, !hdrs.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = hdrs }
let item = AVPlayerItem(asset: AVURLAsset(url: playURL, options: options))
let player = AVPlayer(playerItem: item)
player.isMuted = true
player.volume = 0
player.automaticallyWaitsToMinimizeStalling = true

let t0 = Date()
let cpu0 = cpuSeconds()
var playing = false
var firstPlay: Double?
var startup: Double?
var wasPlaying = false
var stallObs = NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { _ in probe.stalls += 1 }
_ = stallObs
_ = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { n in
    probe.errors.append(((n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription) ?? "failed to play to end")
}
player.play()

let deadline = Date().addingTimeInterval(seconds)
var lastTime = 0.0
var reportedItemError = false
let timer = Timer(timeInterval: 0.2, repeats: true) { t in
    player.isMuted = true; player.volume = 0
    if player.timeControlStatus == .playing {
        if firstPlay == nil { firstPlay = player.currentTime().seconds; startup = Date().timeIntervalSince(t0) }
        playing = true
        wasPlaying = true
    }
    let ct = player.currentTime().seconds
    if ct.isFinite { lastTime = ct }
    if item.status == .failed, !reportedItemError {
        reportedItemError = true
        var m = item.error.map { e -> String in
            let ns = e as NSError
            var s = "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
            if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError { s += " (\(u.domain) \(u.code): \(u.localizedDescription))" }
            return s
        } ?? "item failed"
        if m.isEmpty { m = "item failed" }
        probe.errors.append(m)
    }
    if Date() >= deadline || (item.status == .failed && Date().timeIntervalSince(t0) > 3) {
        t.invalidate()
        let st = relay?.stats
        let adv = (firstPlay != nil) ? max(0, lastTime - firstPlay!) : 0
        var errs = probe.errors + (st?.errors ?? [])
        if !playing && errs.isEmpty { errs.append("never started playing") }
        let size = item.presentationSize
        let out: [String: Any] = [
            "playing": playing,
            "secondsAdvanced": (adv * 100).rounded() / 100,
            "presentationSize": "\(Int(size.width))x\(Int(size.height))",
            "stalls": probe.stalls,
            "requestsViaRelay": st?.requests ?? 0,
            "bytesRelayed": st?.bytesRelayed ?? 0,
            "upstreamHostsSeen": st?.upstreamHosts ?? [],
            "errors": errs,
            "startupSeconds": startup.map { ($0 * 100).rounded() / 100 } ?? NSNull(),
            "cpuSeconds": ((cpuSeconds() - cpu0) * 100).rounded() / 100,
            "mode": noRelay ? "direct-no-relay" : (proxy == nil ? "relay-direct" : (nordTag != nil ? "relay-\(nordTag!)" : "relay-proxy")),
            "proxyHost": (nordTag != nil ? proxy?.host : nil) ?? NSNull(),
        ]
        let d = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
        print(String(decoding: d, as: UTF8.self))
        player.pause()
        relay?.stop()
        exit(playing ? 0 : 1)
    }
}
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.run()
