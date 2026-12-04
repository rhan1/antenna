import Foundation

/// AirPlay callbacks derived from playback events, independent of AVFoundation and AppKit.
public enum CastAirPlayState: Equatable, Sendable {
    case idle
    case prepared
    case active(String)

    public enum Event: Equatable, Sendable {
        case prepare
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
        case .routeChanged(true, let name):
            guard self != .idle else { return nil }
            let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayName = trimmed.isEmpty ? "AirPlay" : trimmed
            guard self != .active(displayName) else { return nil }
            self = .active(displayName)
            return .changed(active: true, message: displayName)
        case .routeChanged(false, _):
            if case .active = self { return handle(.stop(reason: "AirPlay disconnected")) }
        case .stop(let reason):
            let wasActive = self
            self = .idle
            if case .active = wasActive { return .changed(active: false, message: reason) }
        case .failure(let message):
            guard self != .idle else { return nil }
            self = .idle
            return .failed(message)
        }
        return nil
    }
}
