import Foundation

/// AirPlay callbacks derived from playback events, independent of AVFoundation and AppKit.
public enum CastAirPlayState: Equatable, Sendable {
    case idle
    case prepared
    case active(String)
    /// Antenna replaced the item of an active route; until the new one plays, a lost route can be its own doing.
    case switching(String)
    /// The route was lost while switching. The TV gets `returnTime` to come back.
    case waiting(String)

    public static let returnTime: TimeInterval = 5

    /// A TV was connected and the cast has not ended.
    public var isConnected: Bool {
        switch self {
        case .idle, .prepared: false
        case .active, .switching, .waiting: true
        }
    }

    public var isWaiting: Bool {
        if case .waiting = self { true } else { false }
    }

    public enum Event: Equatable, Sendable {
        case prepare
        case itemReplaced
        /// The current item plays on the TV.
        case playing
        case returnTimeOver
        case routeChanged(active: Bool, name: String?)
        case stop(reason: String)
        case failure(String)
    }

    public enum Update: Equatable, Sendable {
        case changed(active: Bool, message: String)
        case failed(String)
    }

    public mutating func handle(_ event: Event) -> Update? {
        switch event {
        case .prepare:
            if self == .idle { self = .prepared }
        case .itemReplaced:
            if case .active(let name) = self { self = .switching(name) }
        case .playing:
            if case .switching(let name) = self { self = .active(name) }
        case .returnTimeOver:
            if isWaiting { return handle(.stop(reason: "AirPlay disconnected")) }
        case .routeChanged(true, let name):
            guard self != .idle else { return nil }
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = trimmed.isEmpty ? "AirPlay" : trimmed
            guard self != .active(displayName), self != .switching(displayName) else { return nil }
            if self == .waiting(displayName) { self = .active(displayName); return nil }
            self = .active(displayName)
            return .changed(active: true, message: displayName)
        case .routeChanged(false, _):
            if case .switching(let name) = self { self = .waiting(name) }
            else if case .active = self { return handle(.stop(reason: "AirPlay disconnected")) }
        case .stop(let reason):
            let wasConnected = isConnected
            self = .idle
            if wasConnected { return .changed(active: false, message: reason) }
        case .failure(let message):
            guard self != .idle else { return nil }
            self = .idle
            return .failed(message)
        }
        return nil
    }
}
