import Foundation

/// Retry / fallback rules for one channel, independent of AVFoundation so it can be tested with a fake player.
///
/// - A stream that does not start within `startTimeout` (20 s), stalls for `stallTimeout` (15 s), or fails
///   is retried up to `maxRetries` (3) times.
/// - Then the channel's next stream is tried (same rules).
/// - When every stream is exhausted the machine enters `.unavailable` ("Channel unavailable").
public struct PlaybackStateMachine: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case loading(stream: Int, attempt: Int)
        case playing(stream: Int)
        case stalled(stream: Int)
        case unavailable
    }

    public enum Event: Equatable, Sendable {
        case start(streamCount: Int)
        case didStartPlaying
        /// Sustained healthy playback clears earlier retry counts for this stream.
        case playedWell
        case stallBegan
        case stallEnded
        case timerFired
        case failed(String)
        /// The stream can never work here (e.g. it has no decodable video): skip its retries, go to the next stream.
        case unplayable(String)
        /// The other player opens the same stream: a new start with the normal start time; the retry count stays.
        case playerChanged
        case stop
    }

    public enum Action: Equatable, Sendable {
        /// Load stream `index`, after `delay` seconds (0 = now).
        case load(index: Int, delay: TimeInterval)
        case armTimer(TimeInterval)
        case cancelTimer
        case stopPlayer
        case showUnavailable
        case hideUnavailable
    }

    public static let startTimeout: TimeInterval = 20
    public static let stallTimeout: TimeInterval = 15
    public static let maxRetries = 3
    public static let retryDelay: TimeInterval = 1
    /// Continuous healthy playback required before earlier failures on this stream are forgotten.
    public static let healthyPlayDuration: TimeInterval = 60

    public private(set) var phase: Phase = .idle
    public private(set) var streamCount = 0
    public private(set) var attempt = 0
    public private(set) var errors: [String] = []

    public init() {}

    public mutating func handle(_ event: Event) -> [Action] {
        switch event {
        case .start(let count):
            streamCount = count
            attempt = 0
            errors = []
            guard count > 0 else { phase = .unavailable; return [.cancelTimer, .stopPlayer, .showUnavailable] }
            phase = .loading(stream: 0, attempt: 0)
            return [.hideUnavailable, .load(index: 0, delay: 0), .armTimer(Self.startTimeout)]

        case .didStartPlaying:
            switch phase {
            case .loading(let s, let a):
                attempt = a
                phase = .playing(stream: s)
                return [.cancelTimer]
            case .stalled(let s), .playing(let s):
                phase = .playing(stream: s)
                return [.cancelTimer]
            default: return []
            }

        case .playedWell:
            if case .playing = phase { attempt = 0 }
            return []

        case .stallBegan:
            if case .playing(let s) = phase {
                phase = .stalled(stream: s)
                return [.armTimer(Self.stallTimeout)]
            }
            return []

        case .stallEnded:
            if case .stalled(let s) = phase {
                phase = .playing(stream: s)
                return [.cancelTimer]
            }
            return []

        case .timerFired:
            switch phase {
            case .loading(let s, let a): errors.append("stream \(s) attempt \(a): did not start within \(Int(Self.startTimeout)) s")
            case .stalled(let s): errors.append("stream \(s): stalled for \(Int(Self.stallTimeout)) s")
            default: return []
            }
            return advance()

        case .failed(let message):
            switch phase {
            case .loading(let s, let a): errors.append("stream \(s) attempt \(a): \(message)")
            case .playing(let s), .stalled(let s): errors.append("stream \(s): \(message)")
            default: return []
            }
            return advance()

        case .unplayable(let message):
            let s: Int
            switch phase {
            case .loading(let i, _), .playing(let i), .stalled(let i): s = i
            default: return []
            }
            errors.append("stream \(s): \(message)")
            attempt = 0
            if s + 1 < streamCount {
                phase = .loading(stream: s + 1, attempt: 0)
                return [.cancelTimer, .load(index: s + 1, delay: 0), .armTimer(Self.startTimeout)]
            }
            phase = .unavailable
            return [.cancelTimer, .stopPlayer, .showUnavailable]

        case .playerChanged:
            switch phase {
            case .loading(let s, let a): phase = .loading(stream: s, attempt: a)
            case .playing(let s), .stalled(let s): phase = .loading(stream: s, attempt: attempt)
            default: return []
            }
            return [.armTimer(Self.startTimeout)]

        case .stop:
            attempt = 0
            phase = .idle
            return [.cancelTimer, .stopPlayer]
        }
    }

    private mutating func advance() -> [Action] {
        let s: Int
        switch phase {
        case .loading(let stream, let a): (s, attempt) = (stream, a)
        case .playing(let stream), .stalled(let stream): s = stream
        default: return []
        }
        if attempt < Self.maxRetries {
            attempt += 1
            phase = .loading(stream: s, attempt: attempt)
            return [.cancelTimer, .load(index: s, delay: Self.retryDelay), .armTimer(Self.startTimeout + Self.retryDelay)]
        }
        attempt = 0
        if s + 1 < streamCount {
            phase = .loading(stream: s + 1, attempt: 0)
            return [.cancelTimer, .load(index: s + 1, delay: 0), .armTimer(Self.startTimeout)]
        }
        phase = .unavailable
        return [.cancelTimer, .stopPlayer, .showUnavailable]
    }
}
