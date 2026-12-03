import Foundation

public enum CommandVPNError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidCountry
    case missingCommand
    case invalidTimeout
    case launchFailed(Int32)
    case commandFailed(Int32)
    case timedOut
    case countryNotVerified(String)

    public var description: String {
        switch self {
        case .invalidCountry: return "A two-letter country code is required."
        case .missingCommand: return "Save a connect command containing {country} first."
        case .invalidTimeout: return "The command timeout must be positive and finite."
        case .launchFailed(let code): return "Could not start the VPN command (\(code))."
        case .commandFailed(let code): return "The VPN command failed (\(code))."
        case .timedOut: return "The VPN command timed out."
        case .countryNotVerified(let country): return "The public country did not change to \(country)."
        }
    }
}

/// Executes only when the caller explicitly selects a saved CommandVPNProvider.
/// Keep one instance for the app lifetime. Await restore() when leaving a routed
/// channel, disabling routing, or quitting; it is safe to call more than once.
/// Failed/canceled connections retain restoration because a command may have
/// changed the connection before failing. Calls are serialized, including restore.
public final class CommandVPNRuntime: Sendable {
    public typealias CountryLookup = @Sendable () async -> String?

    public static var defaultLogDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Antenna/Logs", isDirectory: true)
    }

    /// Ephemeral, uncached, and separate from CurrentCountryProvider's cached value.
    /// Constructing the runtime does not perform a request or touch the filesystem.
    public static let livePublicCountry: CountryLookup = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://ipinfo.io/country")!)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 64, let text = String(data: data, encoding: .utf8) else { return nil }
        return validatedCountry(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private let state = CommandVPNState()
    private let logDirectory: URL
    private let publicCountry: CountryLookup
    private let verificationTimeout: TimeInterval
    private let pollInterval: TimeInterval
    private let maximumLogBytes: Int
    private let logBackups: Int

    public init(logDirectory: URL = CommandVPNRuntime.defaultLogDirectory,
                publicCountry: @escaping CountryLookup = CommandVPNRuntime.livePublicCountry,
                verificationTimeout: TimeInterval = 15,
                pollInterval: TimeInterval = 0.5,
                maximumLogBytes: Int = 1_048_576,
                logBackups: Int = 3) {
        self.logDirectory = logDirectory
        self.publicCountry = publicCountry
        self.verificationTimeout = verificationTimeout.isFinite ? min(15, max(0.01, verificationTimeout)) : 15
        self.pollInterval = pollInterval.isFinite ? max(0.01, pollInterval) : 0.5
        self.maximumLogBytes = max(1, maximumLogBytes)
        self.logBackups = min(10, max(1, logBackups))
    }

    /// Returns the verified normalized ISO code. Only a successful return permits
    /// the caller to retry playback directly. A missing template/placeholder or
    /// invalid country is rejected before any command or lookup runs.
    @discardableResult
    public func connect(provider: CommandVPNProvider, country: String, timeout: TimeInterval = 20) async throws -> String {
        guard let code = Self.validatedCountry(country) else { throw CommandVPNError.invalidCountry }
        guard !provider.connectTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              provider.connectTemplate.contains("{country}") else { throw CommandVPNError.missingCommand }
        guard timeout.isFinite, timeout > 0 else { throw CommandVPNError.invalidTimeout }
        let command = provider.connectTemplate.replacingOccurrences(of: "{country}", with: code)
        await state.acquire()
        do {
            try Task.checkCancellation()
            // Restore the previous provider before replacing its cleanup command.
            try await restoreLocked()
            let log = try makeLog()
            await state.setRestore(provider.restoreCommand, timeout: timeout)
            try await CommandVPNProcess.run(command: command, timeout: timeout, log: log)
            let deadline = ProcessInfo.processInfo.systemUptime + verificationTimeout
            while ProcessInfo.processInfo.systemUptime < deadline {
                try Task.checkCancellation()
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                let observed = try await CommandVPNLookupRace.lookup(publicCountry, timeout: remaining)
                if let observed, Self.validatedCountry(observed.trimmingCharacters(in: .whitespacesAndNewlines)) == code {
                    await state.release()
                    return code
                }
                let pause = min(pollInterval, deadline - ProcessInfo.processInfo.systemUptime)
                if pause > 0 { try await Task.sleep(for: .seconds(pause)) }
            }
            throw CommandVPNError.countryNotVerified(code)
        } catch {
            await state.release()
            throw error
        }
    }

    /// Runs the saved restore command, if any, using the last connect timeout.
    /// A failed restore remains pending so a later call can retry it. No public
    /// lookup is needed to restore. Await this before terminating the application.
    public func restore() async throws {
        await state.acquire()
        do {
            try Task.checkCancellation()
            try await restoreLocked()
            await state.release()
        } catch {
            await state.release()
            throw error
        }
    }

    private func restoreLocked() async throws {
        guard let pending = await state.pendingRestore else { return }
        if let command = pending.command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let log = try makeLog()
            try await CommandVPNProcess.run(command: command, timeout: pending.timeout, log: log)
        }
        await state.clearRestore()
    }

    private func makeLog() throws -> CommandVPNLog {
        try CommandVPNLog(directory: logDirectory, maximumBytes: maximumLogBytes, backups: logBackups)
    }

    private static func validatedCountry(_ country: String) -> String? {
        let normalized = normalizedCountryCode(country)
        guard normalized.utf8.count == 2,
              normalized.utf8.allSatisfy({ (65...90).contains($0) }) else { return nil }
        return normalized
    }
}

private actor CommandVPNState {
    struct Restore: Sendable { let command: String?; let timeout: TimeInterval }
    var pendingRestore: Restore?
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
    func setRestore(_ command: String?, timeout: TimeInterval) { pendingRestore = Restore(command: command, timeout: timeout) }
    func clearRestore() { pendingRestore = nil }
}

/// An unstructured race is intentional: even a noncooperative injected lookup
/// cannot hold the caller past the verification deadline. The live URLSession
/// request cooperates with cancellation and is invalidated after every lookup.
private final class CommandVPNLookupRace: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var continuation: CheckedContinuation<String?, Error>?
    private var tasks: [Task<Void, Never>] = []

    static func lookup(_ fetch: @escaping CommandVPNRuntime.CountryLookup, timeout: TimeInterval) async throws -> String? {
        let race = CommandVPNLookupRace()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let canceled = race.lock.withLock {
                    if race.finished { return true }
                    race.continuation = continuation
                    return false
                }
                if canceled { continuation.resume(throwing: CancellationError()); return }
                let work = Task { race.finish(.success(await fetch())) }
                let timer = Task {
                    do { try await Task.sleep(for: .seconds(max(0, timeout))) }
                    catch { return }
                    race.finish(.success(nil))
                }
                let done = race.lock.withLock {
                    if race.finished { return true }
                    race.tasks = [work, timer]
                    return false
                }
                if done { work.cancel(); timer.cancel() }
            }
        } onCancel: { race.finish(.failure(CancellationError())) }
    }

    private func finish(_ result: Result<String?, Error>) {
        let captured = lock.withLock { () -> (CheckedContinuation<String?, Error>?, [Task<Void, Never>]) in
            guard !finished else { return (nil, []) }
            finished = true
            let captured = (continuation, tasks)
            continuation = nil; tasks = []
            return captured
        }
        for task in captured.1 { task.cancel() }
        captured.0?.resume(with: result)
    }
}
