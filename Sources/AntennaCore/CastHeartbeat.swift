struct CastHeartbeat: Sendable {
    enum Action: Equatable {
        case wait
        case ping
        case timedOut
    }

    static let pingInterval: Duration = .seconds(5)
    static let pongTimeout: Duration = .seconds(15)

    private var nextPing = pingInterval
    private var lastPong: Duration = .zero

    var nextDeadline: Duration { min(nextPing, lastPong + Self.pongTimeout) }

    mutating func recordPong(at elapsed: Duration) {
        guard elapsed >= lastPong, elapsed < lastPong + Self.pongTimeout else { return }
        lastPong = elapsed
    }

    mutating func poll(at elapsed: Duration) -> Action {
        if elapsed >= lastPong + Self.pongTimeout { return .timedOut }
        guard elapsed >= nextPing else { return .wait }
        // Skip missed ticks if the process woke late and keep the regular cadence.
        repeat { nextPing += Self.pingInterval } while nextPing <= elapsed
        return .ping
    }
}
