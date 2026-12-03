import AntennaCore
import Darwin
import Foundation

/// Measurements from the running app, using its ordinary provider, router, and player.
/// This hook exists only for isolated, muted self-tests; it supplies no credentials.
@MainActor final class RegionGateProof {
    private unowned let model: AppModel
    private let switches: Int?
    private let finish: () -> Void
    private var timer: Timer?
    private let began = Date()
    private let initialCPU = RegionGateProof.cpu()
    private var rss: [UInt64] = []
    private var advanced: Double = 0
    private var previousMedia: Double = 0
    private var stalls = 0
    private var stalledSeconds: Double = 0
    private var lastAdvance = Date()
    private var inStall = false
    private var hasAdvanced = false
    private var rows: [[String: Any]] = []
    private var switchBegan: Date?
    private var firstFrame: Date?
    private var rowAdvanced: Double = 0
    private var rowRelayBytes = 0
    private var rowRecoveries = 0
    private var failure: String?
    private var heartbeat = Date()

    init(model: AppModel, switches: Int?, finish: @escaping () -> Void) {
        self.model = model; self.switches = switches; self.finish = finish
    }

    func start() {
        guard model.isSelfTest, model.muted else { failure = "Muted self-test required"; return }
        if let switches, !(1...100).contains(switches) { failure = "Invalid switch count"; return }
        if switches != nil { model.refreshCatalogIfNeeded() }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        let now = Date(), pc = model.playerController
        rss.append(Self.memory())
        if now.timeIntervalSince(heartbeat) >= 45 {
            heartbeat = now
            FileHandle.standardError.write(Data("HEARTBEAT region-gate elapsed=\(Int(now.timeIntervalSince(began))) switches=\(rows.count)\n".utf8))
        }
        if let count = switches, switchBegan == nil {
            let name = rows.count % 2 == 0 ? "CNN Headlines" : "BBC News UK HD"
            guard let channel = model.catalog.channels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                if now.timeIntervalSince(began) > 25 {
                    failure = "Requested channel missing from catalog"; complete()
                }
                return
            }
            guard rows.count < count else { complete(); return }
            switchBegan = now; firstFrame = nil; rowAdvanced = 0; previousMedia = 0
            rowRelayBytes = model.regionRouter.relayStats?.bytesRelayed ?? 0
            rowRecoveries = model.regionRouter.relayStats?.playbackRecoveries ?? 0
            model.play(channel)
            return
        }
        let media = pc.secondsAdvanced
        let delta = max(0, media - previousMedia)
        previousMedia = media
        advanced += delta; rowAdvanced += delta
        if delta > 0.01 {
            lastAdvance = now; hasAdvanced = true; inStall = false
            if pc.isPlaying, pc.lastFrameSize.width > 0, firstFrame == nil { firstFrame = now }
        } else if hasAdvanced, now.timeIntervalSince(lastAdvance) >= 2 {
            stalledSeconds += 0.25
            if !inStall { stalls += 1; inStall = true }
        }
        guard let switchBegan else { return }
        let played = firstFrame.map { now.timeIntervalSince($0) >= 3 } ?? false
        guard played || now.timeIntervalSince(switchBegan) >= 40 || pc.isUnavailable else { return }
        rows.append([
            "switch": rows.count + 1, "country": rows.count % 2 == 0 ? "US" : "GB",
            "route": pc.route, "routeCountry": pc.routeCountry,
            "playing": played && pc.isPlaying && pc.route == "proxy",
            "secondsAdvanced": Self.round(rowAdvanced),
            "firstAdvancingFrameSeconds": firstFrame.map { Self.round($0.timeIntervalSince(switchBegan)) } as Any? ?? NSNull(),
            "routeSetupSeconds": Self.round(pc.routeSetupSeconds),
            "relayBytes": max(0, (model.regionRouter.relayStats?.bytesRelayed ?? 0) - rowRelayBytes),
            "retryCount": max(0, (model.regionRouter.relayStats?.playbackRecoveries ?? 0) - rowRecoveries),
            "errors": Self.codes(pc.errors)
        ])
        self.switchBegan = nil
        if rows.count == switches { complete() }
    }

    private func complete() { timer?.invalidate(); timer = nil; finish() }

    func fields() -> [String: Any] {
        let elapsed = Date().timeIntervalSince(began), cpu = Self.cpu() - initialCPU
        var result: [String: Any] = [
            "measurementSeconds": Self.round(elapsed), "totalSecondsAdvanced": Self.round(advanced),
            "stalls": stalls, "stallSeconds": Self.round(stalledSeconds),
            "cpuSeconds": Self.round(cpu), "cpuPercent": Self.round(cpu / max(0.01, elapsed) * 100),
            "meanRSSBytes": rss.isEmpty ? 0 : rss.reduce(0.0) { $0 + Double($1) } / Double(rss.count),
            "peakRSSBytes": rss.max() ?? 0, "switches": rows,
            "gateMeasurementError": failure ?? ""
        ]
        result["switchesRequested"] = switches ?? 0
        return result
    }

    /// Error domains and numeric codes only: never URLs, descriptions, or userInfo.
    static func codes(_ errors: [String]) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"(?:CoreMediaErrorDomain|AVFoundationErrorDomain|NSURLErrorDomain|NSPOSIXErrorDomain|NSOSStatusErrorDomain) -?\d+"#)
        return errors.map { text in
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            return matches.compactMap { Range($0.range, in: text).map { String(text[$0]) } }.joined(separator: "; ")
        }.map { $0.isEmpty ? "Playback failed (no numeric code)" : $0 }
    }

    private static func round(_ value: Double) -> Double { (value * 100).rounded() / 100 }
    private static func cpu() -> Double {
        var value = rusage(); getrusage(RUSAGE_SELF, &value)
        return Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec)
            + Double(value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1_000_000
    }
    private static func memory() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }
}
