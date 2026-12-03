import AVFoundation
import AntennaCore
import Darwin
import Foundation

// Developer-only muted playback probe. No credentials are accepted on the command line.
// --reliability-soak --seconds 1800 --muted --out <json>
// --switch-test US,UK,... --seconds 3 --muted --out <json>
// --url <m3u8> [--nord-country US | --proxy http://example.com:8080] --muted
// Authenticated providers require --credentials-file <path>; no default file is read.
// --route-test <country> <ok|offline|blocked|unknown> --muted
let args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8)); exit(2)
}
guard args.contains("--muted") else { fail("--muted is required") }
guard !args.contains("--proxy-user"), !args.contains("--proxy-pass") else { fail("credential arguments are not supported; use --credentials-file PATH") }
let credentialStore: ProxyCredentialStore? = {
    guard args.contains("--credentials-file") else { return nil }
    guard let path = opt("--credentials-file"), !path.isEmpty, !path.hasPrefix("--") else { fail("--credentials-file requires a path") }
    return ProxyCredentialStore(file: URL(fileURLWithPath: path))
}()

func rounded(_ value: Double) -> Double { value.isFinite ? (value * 100).rounded() / 100 : 0 }
func cpuSeconds() -> Double {
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
func rssBytes() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}
// Keep only numeric error codes and a small known set of domains, never localized text/userInfo/URLs.
func errorCodes(_ error: NSError, depth: Int = 0) -> [[String: Any]] {
    guard depth < 8 else { return [] }
    let known = ["CoreMediaErrorDomain", "AVFoundationErrorDomain", NSURLErrorDomain, NSPOSIXErrorDomain, NSOSStatusErrorDomain]
    var result: [[String: Any]] = [["domain": known.contains(error.domain) ? error.domain : "other", "code": error.code]]
    if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError { result += errorCodes(underlying, depth: depth + 1) }
    return result
}
func safeJSON(_ object: Any, secrets: [String]) -> Data? {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return nil }
    // Inspect the serialized representation as well as decoded strings (JSON may escape a secret).
    func clean(_ value: Any) -> Bool {
        if let text = value as? String { return secrets.allSatisfy { $0.isEmpty || !text.contains($0) } }
        if let list = value as? [Any] { return list.allSatisfy(clean) }
        if let map = value as? [String: Any] {
            let forbidden = ["username", "password", "authorization", "proxy-authorization", "argv", "credentials"]
            return map.allSatisfy { !forbidden.contains($0.key.lowercased()) && clean($0.key) && clean($0.value) }
        }
        return true
    }
    guard clean(object), secrets.allSatisfy({ secret in
        guard !secret.isEmpty else { return true }
        let encoded = secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? secret
        return !text.contains(secret) && !text.contains(encoded)
    }) else { return nil }
    return data
}
if args.contains("--output-check-self-test") {
    let fake = "fake-secret-example"
    let green = safeJSON(["playing": true, "errors": [["domain": "CoreMediaErrorDomain", "code": -12865]]], secrets: [fake]) != nil
    let red = safeJSON(["errors": [fake]], secrets: [fake]) == nil
        && safeJSON(["password": "fake"], secrets: [fake]) == nil
        && safeJSON(["errors": ["fake/secret"]], secrets: ["fake/secret"]) == nil
    print("output validation GREEN=\(green) RED=\(red)")
    exit(green && red ? 0 : 1)
}
if let i = args.firstIndex(of: "--route-test") {
    guard i + 2 < args.count, let status = StreamStatus(rawValue: args[i + 2]), let current = opt("--current") else {
        fail("usage: --route-test <country> <ok|offline|blocked|unknown> --current XX --muted")
    }
    let decision = RegionRoutingPolicy.decide(RegionRoutingInput(channelCountry: args[i + 1],
        streams: [StreamAvailability(status: status, labels: args.contains("--geo-label") ? ["Geo-blocked"] : [])],
        currentCountry: current, mode: RoutingMode(rawValue: opt("--mode") ?? "whenBlocked") ?? .whenBlocked,
        hasProvider: credentialStore?.read(key: "nord") != nil,
        directFailureStatus: opt("--fail").flatMap(Int.init)))
    print("route=\(decision.route)"); exit(0)
}

final class RelayBox: @unchecked Sendable {
    let lock = NSLock()
    private var value: ProxyRelay?
    var relay: ProxyRelay? { lock.withLock { value } }
    func set(_ relay: ProxyRelay) { lock.withLock { value = relay } }
}
@MainActor final class PlaybackProbe {
    let player = AVPlayer()
    let box = RelayBox()
    let secrets: [String]
    let provider: any RegionProxyProvider
    var router: RegionRouter!
    var stallCount = 0
    var failures: [[String: Any]] = []
    var observations: [NSObjectProtocol] = []
    var peakRSS: UInt64 = 0
    var rssTotal: Double = 0
    var rssCount = 0
    var progressSamples: [[String: Any]] = []
    var routeError: NSError?
    var directRelay: ProxyRelay?
    var heartbeat: Timer?
    var beforeIP: [String: Any] = [:]
    let started = Date()
    let cpuStart = cpuSeconds()

    init() {
        var custom: CustomProxyProvider.Parsed?
        if let path = opt("--custom-providers") {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let parsed = try? CustomProxyProvider.parse(data),
                  parsed.rows.allSatisfy({ $0.credentialKey == nil || $0.credentialKey == $0.country }) else {
                fail("custom probe rows require a valid injected file and normalized country credential keys")
            }
            custom = parsed
        }
        let needsNord = custom == nil && (args.contains("--reliability-soak") || opt("--switch-test") != nil || opt("--nord-country") != nil)
        let keys = custom.map { Array(Set($0.rows.compactMap(\.credentialKey))).sorted() } ?? (needsNord ? ["nord"] : [])
        if !keys.isEmpty && credentialStore == nil { fail("authenticated providers require --credentials-file PATH") }
        let pairs: [(String, ProxyCredentials)] = keys.map { key in
            guard let credentials = credentialStore?.read(key: key), !credentials.username.isEmpty, !credentials.password.isEmpty else {
                fail("required proxy credentials unavailable in the supplied file")
            }
            return (key, credentials)
        }
        let credentials = Dictionary(uniqueKeysWithValues: pairs)
        secrets = credentials.values.flatMap { [$0.username, $0.password, Data(($0.username + ":" + $0.password).utf8).base64EncodedString()] }
        if let custom {
            provider = CustomProxyProvider(parsed: custom, credentials: { credentials[$0] })
        } else {
            provider = NordProxyProvider(directory: NordProxyDirectory(cacheFile: nil, credentials: { credentials["nord"] }))
        }
        let box = self.box
        router = RegionRouter(provider: provider, settings: RegionRoutingSettings(activeProviderID: provider.id, defaultMode: .always),
            makeRelay: { config, headers in
                let relay = try ProxyRelay(config: config, headers: headers); box.set(relay); return relay
            })
        player.isMuted = true; player.volume = 0
        player.automaticallyWaitsToMinimizeStalling = true
        let started = self.started
        heartbeat = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            FileHandle.standardError.write(Data("HEARTBEAT muted reliability probe elapsed=\(Int(Date().timeIntervalSince(started)))\n".utf8))
        }
    }

    func emit(_ object: [String: Any], checkpoint: Bool = false) {
        guard let data = safeJSON(object, secrets: secrets) else { fail("output rejected by in-memory secret/field validation") }
        if let path = opt("--out") {
            do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
            catch { fail("could not write validated output") }
        }
        if !checkpoint { print(String(decoding: data, as: UTF8.self)) }
    }
    func sampleResources() {
        let rss = rssBytes(); peakRSS = max(peakRSS, rss); rssTotal += Double(rss); rssCount += 1
    }
    func install(_ item: AVPlayerItem) {
        for observation in observations { NotificationCenter.default.removeObserver(observation) }
        observations.removeAll(); routeError = nil
        observations.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stallCount += 1 }
        })
        observations.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated { self?.routeError = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError }
        })
        player.pause(); player.replaceCurrentItem(with: item)
        player.isMuted = true; player.volume = 0; player.play()
    }
    func publicIP(_ phase: String) async -> [String: Any] {
        var result: [String: Any] = ["phase": phase, "elapsedSeconds": rounded(Date().timeIntervalSince(started))]
        for (key, path) in [("ip", "ip"), ("country", "country")] {
            var request = URLRequest(url: URL(string: "https://ipinfo.io/" + path)!)
            request.timeoutInterval = 10
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               (key == "country" ? value.count == 2 && value.allSatisfy(\.isLetter) : value.count <= 45 && value.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" })) {
                result[key] = value
            } else { result[key] = NSNull() }
        }
        return result
    }
    static let urls = [
        "US": "https://amg01918-cnnus-amg01918c1-vizio-us-1813.playouts.now.amagi.tv/playlist/amg01918-cnnus-cnnheadlines-vizious/playlist.m3u8",
        "GB": "https://vs-hls-push-uk-live.akamaized.net/x=4/i=urn:bbc:pips:service:bbc_news_channel_hd/mobile_wifi_main_hd_abr_v2.m3u8"
    ]
    func route(_ country: String, url: URL) async -> (URL, String, Double) {
        let start = Date()
        let channel = Channel(id: "probe-" + country, name: country, country: country, streams: [])
        let result = await router.playableURL(for: StreamSource(url: url), channel: channel)
        let routed: Bool
        if case .viaProxy = result.route.route { routed = result.url.host == "127.0.0.1" } else { routed = false }
        return (result.url, routed ? "proxy" : "direct", Date().timeIntervalSince(start))
    }
    func play(country: String, duration: Double, switchNumber: Int?, urlOverride: URL? = nil, routed: Bool = true) async -> [String: Any] {
        player.pause(); player.replaceCurrentItem(with: nil)
        peakRSS = 0; rssTotal = 0; rssCount = 0
        let start = Date(), cpu = cpuSeconds(), stalls = stallCount
        let initialBytes = box.relay?.stats.bytesRelayed ?? 0
        let url = urlOverride ?? URL(string: Self.urls[country]!)!
        var playbackURL = url
        var routeName = "direct"
        var setup = 0.0
        if routed {
            (playbackURL, routeName, setup) = await route(country, url: url)
            guard routeName == "proxy" else {
                return ["country": country, "playing": false, "route": routeName, "failure": "provider route unavailable", "routeSetupSeconds": rounded(setup), "attempts": []]
            }
        } else if !args.contains("--no-relay") {
            do {
                var proxy: ProxyConfig?
                if let text = opt("--proxy") {
                    guard let url = URL(string: text), url.user == nil, url.password == nil,
                          let parsed = ProxyConfig(urlString: text) else { fail("an HTTP(S) --proxy without credentials is required") }
                    proxy = parsed
                }
                var headers: [String: String] = [:]
                if let ua = opt("--ua") { headers["User-Agent"] = ua }
                if let referer = opt("--referer") { headers["Referer"] = referer }
                directRelay = try ProxyRelay(config: proxy, headers: headers); box.set(directRelay!)
                playbackURL = directRelay!.localURL(for: url); routeName = proxy == nil ? "relay-direct" : "proxy"
            } catch { return ["playing": false, "failure": "relay startup failed"] }
        }
        var item = AVPlayerItem(url: playbackURL)
        install(item)
        let injected = switchNumber != nil && switchNumber == opt("--inject-coremedia-failure-at-switch").flatMap(Int.init)
        if injected { routeError = NSError(domain: "CoreMediaErrorDomain", code: -12865) }
        var previous: Double?, first: Double?, firstMedia: Double?, attemptFirst: Double?
        var advanced = 0.0, attemptAdvanced = 0.0
        var retryCount = 0
        var attempts: [[String: Any]] = []
        var lastProgress = Date(), lastTick = Date(), lastMediaAdvance = Date(), attemptStart = Date()
        var stallSeconds = 0.0
        var duringIP: [String: Any]?
        let deadline = start.addingTimeInterval(duration)
        // Switch duration is time after the first frame; startup/retry is bounded independently.
        var switchDeadline: Date?
        while true {
            try? await Task.sleep(nanoseconds: 200_000_000)
            player.isMuted = true; player.volume = 0; sampleResources()
            let now = Date(), current = player.currentTime().seconds
            if current.isFinite, player.timeControlStatus == .playing {
                if let previous {
                    let delta = current - previous
                    if delta > 0, delta <= max(2, now.timeIntervalSince(lastTick) + 1) { advanced += delta; attemptAdvanced += delta; lastMediaAdvance = now }
                }
                if firstMedia == nil { firstMedia = current }
                if attemptFirst == nil, current - (firstMedia ?? current) >= 0.3, item.presentationSize.width > 0 {
                    attemptFirst = now.timeIntervalSince(start)
                    if first == nil { first = attemptFirst }
                    switchDeadline = now.addingTimeInterval(duration)
                }
            }
            if current.isFinite { previous = current }
            if first != nil && now.timeIntervalSince(lastMediaAdvance) > 1 { stallSeconds += now.timeIntervalSince(lastTick) }
            lastTick = now
            var failure = item.error as NSError? ?? routeError
            var failureSource = "player"
            if failure == nil, attemptFirst == nil, now.timeIntervalSince(attemptStart) >= 20 {
                failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut); failureSource = "startup-timeout"
            } else if failure == nil, attemptFirst != nil, now.timeIntervalSince(lastMediaAdvance) >= 15 {
                failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut); failureSource = "stalled-media-timeout"
            }
            if let error = failure {
                let codes = errorCodes(error)
                failures.append(["country": country, "attempt": retryCount + 1, "elapsedSeconds": rounded(now.timeIntervalSince(start)), "source": failureSource, "errors": codes])
                attempts.append(["number": retryCount + 1, "errors": codes, "secondsAdvanced": rounded(attemptAdvanced)])
                if box.relay?.recoverPlayback(after: error) == true {
                    retryCount += 1; item = AVPlayerItem(url: playbackURL); install(item)
                    previous = nil; firstMedia = nil; attemptFirst = nil; attemptAdvanced = 0; switchDeadline = nil
                    attemptStart = now; lastMediaAdvance = now
                } else { routeError = error; break }
            }
            if switchNumber == nil, routed, duringIP == nil, now.timeIntervalSince(start) >= duration / 2 {
                duringIP = await publicIP("during")
            }
            if now.timeIntervalSince(lastProgress) >= 30 {
                let stats = box.relay?.stats
                let sample: [String: Any] = ["elapsedSeconds": rounded(now.timeIntervalSince(start)), "secondsAdvanced": rounded(advanced),
                    "stalls": stallCount - stalls, "bytesRelayed": (stats?.bytesRelayed ?? 0) - initialBytes,
                    "cpuSeconds": rounded(cpuSeconds() - cpu), "rssBytes": rssBytes(), "retryCount": retryCount]
                progressSamples.append(sample)
                emit(["status": "running", "muted": true, "samples": progressSamples, "failures": failures, "publicIPBefore": beforeIP, "publicIPDuring": duringIP as Any? ?? NSNull()], checkpoint: true)
                FileHandle.standardError.write(Data("HEARTBEAT muted playback elapsed=\(Int(now.timeIntervalSince(start))) advanced=\(rounded(advanced)) stalls=\(stallCount - stalls) bytes=\(stats?.bytesRelayed ?? 0)\n".utf8))
                lastProgress = now
            }
            if switchNumber != nil {
                if let switchDeadline, now >= switchDeadline { break }
                if attemptFirst == nil, now.timeIntervalSince(start) >= 45 { break }
            } else if now >= deadline { break }
        }
        player.pause()
        attempts.append(["number": retryCount + 1, "secondsAdvanced": rounded(attemptAdvanced), "playing": attemptFirst != nil && item.status != .failed && routeError == nil])
        let elapsed = Date().timeIntervalSince(start), stats = box.relay?.stats
        var result: [String: Any] = ["country": country, "route": routeName,
            "playing": attemptFirst != nil && item.status != .failed && routeError == nil,
            "muted": player.isMuted && player.volume == 0, "elapsedSeconds": rounded(elapsed), "secondsAdvanced": rounded(advanced),
            "routeSetupSeconds": rounded(setup), "switchToFirstAdvancingFrameSeconds": attemptFirst.map(rounded) as Any? ?? NSNull(),
            "stalls": stallCount - stalls, "stallSeconds": rounded(stallSeconds), "retryCount": retryCount, "attempts": attempts,
            "bytesRelayed": (stats?.bytesRelayed ?? 0) - initialBytes, "requestsViaRelay": stats?.requests ?? 0,
            "injectedFailure": injected, "relayRecoveries": stats?.playbackRecoveries ?? 0, "relayErrorCount": stats?.errors.count ?? 0,
            "cpuSeconds": rounded(cpuSeconds() - cpu), "cpuPercent": rounded((cpuSeconds() - cpu) / max(elapsed, 0.001) * 100),
            "peakRSSBytes": peakRSS, "meanRSSBytes": rounded(rssTotal / Double(max(rssCount, 1))),
            "presentationWidth": Int(item.presentationSize.width), "presentationHeight": Int(item.presentationSize.height)]
        if let switchNumber { result["switch"] = switchNumber }
        if let duringIP { result["publicIPDuring"] = duringIP }
        return result
    }
    func run() async -> Never {
        let soak = args.contains("--reliability-soak")
        let countries = opt("--switch-test")?.split(separator: ",").map { normalizedCountryCode(String($0)) }
        let duration = Double(opt("--seconds") ?? (soak ? "1800" : countries != nil ? "3" : "30")) ?? 0
        guard duration.isFinite, duration > 0 else { fail("--seconds must be positive and finite") }
        let before = await publicIP("before"); beforeIP = before
        var rows: [[String: Any]] = []
        if let countries {
            guard !countries.isEmpty, countries.allSatisfy({ Self.urls[$0] != nil }) else { fail("switch test supports US and UK/GB") }
            for (index, country) in countries.enumerated() {
                let row = await play(country: country, duration: duration, switchNumber: index + 1)
                rows.append(row)
                emit(["status": "running", "muted": true, "switches": rows, "failures": failures, "publicIPBefore": before], checkpoint: true)
                FileHandle.standardError.write(Data("HEARTBEAT switch=\(index + 1)/\(countries.count) country=\(country) playing=\(row["playing"] ?? false)\n".utf8))
            }
        } else if soak {
            rows.append(await play(country: "US", duration: duration, switchNumber: nil))
        } else {
            guard let text = opt("--url"), let url = URL(string: text), ["http", "https"].contains(url.scheme), url.user == nil, url.password == nil else { fail("an HTTP(S) --url without credentials is required") }
            rows.append(await play(country: normalizedCountryCode(opt("--nord-country") ?? opt("--country") ?? "US"), duration: duration, switchNumber: nil,
                urlOverride: url, routed: opt("--nord-country") != nil || opt("--custom-providers") != nil))
        }
        router.stop(); directRelay?.stop(); player.replaceCurrentItem(with: nil); heartbeat?.invalidate()
        for observation in observations { NotificationCenter.default.removeObserver(observation) }
        let after = await publicIP("after")
        let passed = rows.allSatisfy { ($0["playing"] as? Bool) == true }
        var output: [String: Any] = ["status": "complete", "scope": "core RegionRouter/provider AVPlayer probe; app integration pending", "muted": true,
            "publicIPBefore": before, "publicIPAfter": after,
            "results": rows, "failures": failures, "samples": progressSamples, "playing": passed,
            "elapsedSeconds": rounded(Date().timeIntervalSince(started)), "cpuSeconds": rounded(cpuSeconds() - cpuStart)]
        // Keep the existing single-URL probe's top-level measurements available to scripts.
        if !soak, countries == nil, let row = rows.first {
            output.merge(row) { _, measurement in measurement }
            output["startupSeconds"] = row["switchToFirstAdvancingFrameSeconds"]
            output["presentationSize"] = "\(row["presentationWidth"] ?? 0)x\(row["presentationHeight"] ?? 0)"
            output["errors"] = failures
            if args.contains("--no-relay") { output["mode"] = "direct-no-relay" }
            else if opt("--nord-country") != nil || opt("--custom-providers") != nil { output["mode"] = "relay-" + provider.id + "-" + (row["country"] as? String ?? "US") }
            else { output["mode"] = row["route"] }
        }
        emit(output)
        exit(passed ? 0 : 1)
    }
}
// AVFoundation stays on the main actor/run loop across every provider await and item switch.
Task { @MainActor in await PlaybackProbe().run() }
RunLoop.main.run()
