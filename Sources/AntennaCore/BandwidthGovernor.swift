import Foundation

public struct BandwidthGovernor: Sendable {
    public static let ladder: [Double] = [0, 3_000_000, 1_800_000, 1_000_000, 600_000]
    public static let recoverySeconds: TimeInterval = 60
    public static let stepDownSpacing: TimeInterval = 4
    public private(set) var levels: [Int]
    public private(set) var stalls: [Int]
    public var exempt: Int? {
        didSet {
            if let tile = exempt, levels.indices.contains(tile) { levels[tile] = 0 }
        }
    }
    private var focusTimes: [Date?]
    private var mostRecentFocus: Int?
    private var lastStall: Date?
    private var recentStalls: [Int: Date] = [:]
    private var lastStepDown: Date?
    private var lastStepUp: Date?

    public init(tileCount: Int) {
        let count = max(0, tileCount)
        levels = Array(repeating: 0, count: count)
        stalls = Array(repeating: 0, count: count)
        focusTimes = Array(repeating: nil, count: count)
    }

    public mutating func noteFocus(_ tile: Int, at time: Date) {
        guard levels.indices.contains(tile) else { return }
        focusTimes[tile] = time
        mostRecentFocus = tile
    }

    public mutating func noteStall(_ tile: Int, at time: Date) -> [Int] {
        guard levels.indices.contains(tile) else { return [] }
        stalls[tile] += 1
        lastStall = time
        recentStalls[tile] = time
        if let lastStepDown, time.timeIntervalSince(lastStepDown) < Self.stepDownSpacing { return [] }
        let shared = recentStalls.contains { $0.key != tile && time.timeIntervalSince($0.value) < Self.recoverySeconds }
        let candidates = levels.indices.filter {
            (shared || $0 == tile) && $0 != exempt && $0 != mostRecentFocus && levels[$0] < Self.ladder.count - 1
        }
        let victim = candidates.min { a, b in
            switch (focusTimes[a], focusTimes[b]) {
            case (nil, nil): return a > b
            case (nil, _): return true
            case (_, nil): return false
            case let (aTime?, bTime?): return aTime == bTime ? a > b : aTime < bTime
            }
        }
        guard let victim else { return [] }
        levels[victim] += 1
        lastStepDown = time
        return [victim]
    }

    public mutating func tick(now: Date) -> [Int] {
        guard let lastStall, now.timeIntervalSince(lastStall) >= Self.recoverySeconds,
              lastStepUp.map({ now.timeIntervalSince($0) >= Self.recoverySeconds }) ?? true else { return [] }
        let changed = levels.indices.filter { levels[$0] > 0 && $0 != exempt }
        for tile in changed { levels[tile] -= 1 }
        if !changed.isEmpty { lastStepUp = now }
        return changed
    }

    public func cap(for tile: Int) -> Double {
        guard levels.indices.contains(tile), tile != exempt else { return 0 }
        return Self.ladder[levels[tile]]
    }

    public mutating func resize(tileCount: Int) {
        let count = max(0, tileCount)
        if count < levels.count {
            recentStalls = recentStalls.filter { $0.key < count }
            levels.removeLast(levels.count - count)
            stalls.removeLast(stalls.count - count)
            focusTimes.removeLast(focusTimes.count - count)
            if let mostRecentFocus, mostRecentFocus >= count {
                self.mostRecentFocus = focusTimes.indices.filter { focusTimes[$0] != nil }.max { focusTimes[$0]! < focusTimes[$1]! }
            }
        } else if count > levels.count {
            let added = count - levels.count
            levels += Array(repeating: 0, count: added)
            stalls += Array(repeating: 0, count: added)
            focusTimes += Array(repeating: nil, count: added)
        }
        if let exempt, levels.indices.contains(exempt) { levels[exempt] = 0 }
    }
}
