import AppKit
import CryptoKit
import Foundation

/// Loads channel logos lazily and caches them on disk (`<data dir>/Logos/`) and in memory.
@MainActor
final class LogoCache {
    private let directory: URL
    private var memory: [URL: NSImage] = [:]
    private static let retryInterval: TimeInterval = 10 * 60
    private var failed: [URL: Date] = [:]
    /// Counts returns of the internet: a download begun before the last one says nothing about the logo.
    private var connection = 0
    private let now: () -> Date
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]
    private let session: URLSession

    init(directory: URL, configuration config: URLSessionConfiguration = .ephemeral, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config)
    }

    /// The internet returned: every missing logo may be tried again at once.
    func retryFailed() {
        connection += 1
        failed.removeAll()
    }

    func cached(_ url: URL) -> NSImage? { memory[url] }

    func image(for url: URL) async -> NSImage? {
        if let m = memory[url] { return m }
        if let last = failed[url], now().timeIntervalSince(last) < Self.retryInterval { return nil }
        if let t = inFlight[url] { return await t.value }
        let file = directory.appendingPathComponent(Self.key(url))
        let session = self.session
        let dir = directory
        let task = Task<NSImage?, Never>.detached {
            if let data = try? Data(contentsOf: file), let img = NSImage(data: data) { return img }
            guard let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                  let img = NSImage(data: data) else { return nil }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return img
        }
        inFlight[url] = task
        let startedIn = connection
        let img = await task.value
        inFlight[url] = nil
        if let img { memory[url] = img; failed[url] = nil } else if startedIn == connection { failed[url] = now() }
        return img
    }

    private static func key(_ url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
