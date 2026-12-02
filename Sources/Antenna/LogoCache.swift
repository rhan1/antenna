import AppKit
import CryptoKit
import Foundation

/// Loads channel logos lazily and caches them on disk (`<data dir>/Logos/`) and in memory.
@MainActor
final class LogoCache {
    private let directory: URL
    private var memory: [URL: NSImage] = [:]
    private var failed: Set<URL> = []
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]
    private let session: URLSession

    init(directory: URL) {
        self.directory = directory
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config)
    }

    func cached(_ url: URL) -> NSImage? { memory[url] }

    func image(for url: URL) async -> NSImage? {
        if let m = memory[url] { return m }
        if failed.contains(url) { return nil }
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
        let img = await task.value
        inFlight[url] = nil
        if let img { memory[url] = img } else { failed.insert(url) }
        return img
    }

    private static func key(_ url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
