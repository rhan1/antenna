import AVFoundation
import AntennaCore
import Foundation

// relay-probe --url <m3u8> [--proxy http://host:port] [--proxy-user U --proxy-pass P] [--ua UA] [--referer R] [--seconds N] [--no-relay]
// Plays MUTED (isMuted + volume 0 before play) and prints one JSON object.

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ n: String) -> String? { if let i = args.firstIndex(of: n), i + 1 < args.count { return args[i + 1] }; return nil }
guard let urlStr = opt("--url"), let url = URL(string: urlStr) else {
    FileHandle.standardError.write(Data("usage: relay-probe --url <m3u8> [--proxy http://host:port] [--proxy-user U --proxy-pass P] [--seconds N] [--no-relay]\n".utf8))
    exit(2)
}
let seconds = Double(opt("--seconds") ?? "30") ?? 30
let noRelay = args.contains("--no-relay")
var proxy: ProxyConfig?
if let p = opt("--proxy") {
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
            "mode": noRelay ? "direct-no-relay" : (proxy == nil ? "relay-direct" : "relay-proxy"),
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
