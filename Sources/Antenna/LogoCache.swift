import AntennaCore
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
    private var inFlight: [URL: Task<Loaded?, Never>] = [:]
    /// Logos that cannot be made out on a light or a dark square, noted as each one loads.
    private var lostOnLight: Set<URL> = []
    private var lostOnDark: Set<URL> = []
    private struct Loaded: @unchecked Sendable { let image: NSImage; let lostOnLight: Bool; let lostOnDark: Bool }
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

    /// The square behind a logo in the guide: light, unless the logo would vanish on it.
    func guideSquare(for url: URL) -> NSColor {
        lostOnLight.contains(url) ? Self.color(LogoContrast.darkSquare) : NSColor(white: 1, alpha: 0.92)
    }

    /// The square behind a logo in Quick Switch: faint, unless the logo would vanish on the dark panel.
    func quickSwitchSquare(for url: URL) -> NSColor {
        NSColor(white: 1, alpha: lostOnDark.contains(url) ? 0.92 : 0.12)
    }

    func image(for url: URL) async -> NSImage? {
        if let m = memory[url] { return m }
        if let last = failed[url], now().timeIntervalSince(last) < Self.retryInterval { return nil }
        if let t = inFlight[url] { return await t.value?.image }
        let file = directory.appendingPathComponent(Self.key(url))
        let session = self.session
        let dir = directory
        let task = Task<Loaded?, Never>.detached {
            if let data = try? Data(contentsOf: file), let img = NSImage(data: data) { return Self.judged(img) }
            guard let (data, resp) = try? await session.data(from: url),
                  (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
                  let img = NSImage(data: data) else { return nil }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            return Self.judged(img)
        }
        inFlight[url] = task
        let startedIn = connection
        let loaded = await task.value
        inFlight[url] = nil
        if let loaded {
            memory[url] = loaded.image
            failed[url] = nil
            if loaded.lostOnLight { lostOnLight.insert(url) }
            if loaded.lostOnDark { lostOnDark.insert(url) }
        } else if startedIn == connection {
            failed[url] = now()
        }
        return loaded?.image
    }

    private nonisolated static func judged(_ image: NSImage) -> Loaded {
        let pixels = pixels(of: image)
        return Loaded(image: image, lostOnLight: LogoContrast.isLost(pixels, on: LogoContrast.lightSquare),
                      lostOnDark: LogoContrast.isLost(pixels, on: LogoContrast.darkSquare))
    }

    /// The logo drawn small (at most 64 pixels a side), as 0xAARRGGBB with the color not premultiplied.
    private nonisolated static func pixels(of image: NSImage) -> [UInt32] {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let scale = min(1, 64 / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale)), height = max(1, Int(Double(source.height) * scale))
        var pixels = [UInt32](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels.map { pixel in
            let alpha = pixel >> 24
            guard alpha > 0 else { return 0 }
            func straight(_ shift: UInt32) -> UInt32 { min(255, (pixel >> shift & 0xFF) * 255 / alpha) << shift }
            return alpha << 24 | straight(16) | straight(8) | straight(0)
        }
    }

    private static func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    private static func key(_ url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
