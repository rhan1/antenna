import AppKit
import AVFoundation

@MainActor protocol GuideSelfTestProbe: AnyObject {
    var guideWindow: NSWindow? { get }
    var isGuideOpen: Bool { get }
    var dockedPictureSize: CGSize { get }
    var rowsListed: Int { get }
    var rowsWithGuide: Int { get }
    var listedCountryCodes: [String?] { get }
    func openGuideForTesting()
    func applyCountryFilterForTesting(_ code: String)
    func setFavoritesOnlyForTesting(_ on: Bool)
    func selectRowForTesting(_ index: Int)
    func popOutForTesting()
    func setContentSizeForTesting(_ size: CGSize)
}

@MainActor protocol QuickSwitchSelfTestProbe: AnyObject {
    var panelWindow: NSWindow? { get }
    var isOpen: Bool { get }
    var panelLevelRawValue: Int { get }
    var resultNames: [String] { get }
    func openForTesting(query: String)
    func closeForTesting()
}

private final class ItemChangeCounter: @unchecked Sendable {
    // KVO can deliver on the thread that replaces the item, outside the main actor.
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var total: Int { lock.lock(); defer { lock.unlock() }; return count }
    var hasChanged: Bool { total > 0 }
}

@MainActor final class PlayerContinuityProbe {
    private let player: AVPlayer
    private weak var engineProbe: PlaybackEngineSelfTestProbe?
    private var playerID: ObjectIdentifier?
    private var itemID: ObjectIdentifier?
    private var markedEngineLoadCount = 0
    private var markedSessionCount = 0
    private var markedEngineName = "av"
    private var changes = ItemChangeCounter()
    private var observation: NSKeyValueObservation?

    init(player: AVPlayer) { self.player = player }

    func attachEngineProbe(_ probe: PlaybackEngineSelfTestProbe?) {
        engineProbe = probe
    }

    func mark() {
        observation = nil
        playerID = ObjectIdentifier(player)
        itemID = player.currentItem.map(ObjectIdentifier.init)
        markedEngineLoadCount = engineProbe?.alternateEngineLoadCount ?? 0
        markedSessionCount = engineProbe?.playbackSessionCount ?? 0
        markedEngineName = engineProbe?.activeEngineName ?? "av"
        let counter = ItemChangeCounter()
        changes = counter
        observation = player.observe(\.currentItem, options: [.old, .new]) { _, change in
            let oldID = change.oldValue.flatMap({ $0 }).map(ObjectIdentifier.init)
            let newID = change.newValue.flatMap({ $0 }).map(ObjectIdentifier.init)
            // Count each newly loaded AVPlayerItem once (ignore the intermediate replaceCurrentItem(with: nil)).
            if newID != nil, oldID != newID {
                counter.record()
            }
        }
    }

    /// Explicit channel switches since the picture handoff began. A first
    /// automatic AV-to-mpv decode fallback is a load, not a restarted stream.
    var switchCount: Int {
        guard playerID != nil else { return 0 }
        return max(0, (engineProbe?.playbackSessionCount ?? markedSessionCount) - markedSessionCount)
    }

    var restarted: Bool {
        guard let playerID else { return false }
        if playerID != ObjectIdentifier(player) || switchCount > 0 { return true }
        let engine = engineProbe?.activeEngineName ?? "av"
        let loads = engineProbe?.alternateEngineLoadCount ?? 0
        if engine == "mpv" {
            let initialFallback = markedEngineName == "av" && markedEngineLoadCount == 0 ? 1 : 0
            return loads - markedEngineLoadCount > initialFallback
        }
        return itemID != player.currentItem.map(ObjectIdentifier.init) || changes.hasChanged
    }

    func checkpoint() -> PlayerContinuityProbe {
        let probe = PlayerContinuityProbe(player: player)
        probe.attachEngineProbe(engineProbe)
        probe.mark()
        return probe
    }
}

enum WindowShot {
    @MainActor static func writeMenu(_ window: NSWindow, titles: [String], to path: String) -> Bool {
        guard write(window, to: path), let base = NSImage(contentsOfFile: path) else { return false }
        let width: CGFloat = 230, row: CGFloat = 25
        let menuHeight = CGFloat(titles.count) * row + 16
        let result = NSImage(size: NSSize(width: base.size.width + width, height: max(base.size.height, menuHeight)))
        result.lockFocus()
        base.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
        let rect = NSRect(x: base.size.width, y: result.size.height - menuHeight, width: width, height: menuHeight)
        NSColor.windowBackgroundColor.setFill(); NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        for (i, title) in titles.enumerated() {
            (title as NSString).draw(at: NSPoint(x: rect.minX + 10, y: rect.maxY - 28 - CGFloat(i) * row), withAttributes: [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: NSColor.labelColor])
        }
        result.unlockFocus()
        guard let tiff = result.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff), let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// Draws one window capture over another; frames are in top-left screen points, images at any pixel scale.
    @MainActor static func overlay(_ topPath: String, frame top: CGRect, onto basePath: String, frame base: CGRect) -> Bool {
        guard let baseImage = NSImage(contentsOfFile: basePath), let topImage = NSImage(contentsOfFile: topPath),
              let baseRep = baseImage.representations.first else { return false }
        let scale = CGFloat(baseRep.pixelsWide) / base.width
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: baseRep.pixelsWide, pixelsHigh: baseRep.pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let height = CGFloat(baseRep.pixelsHigh)
        baseImage.draw(in: CGRect(x: 0, y: 0, width: CGFloat(baseRep.pixelsWide), height: height))
        let rect = CGRect(x: (top.minX - base.minX) * scale, y: height - (top.maxY - base.minY) * scale,
                          width: top.width * scale, height: top.height * scale)
        topImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: basePath))) != nil
    }

    @MainActor static func write(_ window: NSWindow, to path: String) -> Bool {
        writeComposited(window, videoFrame: nil, videoRect: .zero, to: path)
    }

    @MainActor static func writeComposited(_ window: NSWindow, videoFrame: CGImage?, videoRect: CGRect, overlays: [NSView] = [], cornerRadius: CGFloat = 0, to path: String) -> Bool {
        guard let content = window.contentView else { return false }
        let view = content.superview ?? content
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let videoFrame {
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = context
            // Conversion handles flipped content views and the frame's title bar inset.
            // The bitmap context uses bottom-left coordinates and scales to backing pixels.
            var rect = view.convert(videoRect, from: content)
            rect.origin.x -= view.bounds.minX
            rect.origin.y -= view.bounds.minY
            if view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).addClip()
            let image = NSImage(cgImage: videoFrame, size: rect.size)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            // Compositing decoded video must preserve the existing mute button
            // and hover controls above it, just as the live view does.
            for overlay in overlays where !overlay.isHidden && overlay.alphaValue > 0 {
                guard let image = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { continue }
                overlay.cacheDisplay(in: overlay.bounds, to: image)
                var target = view.convert(overlay.bounds, from: overlay)
                target.origin.x -= view.bounds.minX
                target.origin.y -= view.bounds.minY
                if view.isFlipped { target.origin.y = view.bounds.height - target.maxY }
                let picture = NSImage(size: overlay.bounds.size)
                picture.addRepresentation(image)
                picture.draw(in: target, from: .zero, operation: .sourceOver, fraction: overlay.alphaValue)
            }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: URL(fileURLWithPath: path), options: .atomic); return true } catch { return false }
    }
}

@MainActor enum SelfTestGuide {
    // Retain query-time results because closing the panel may clear its model.
    private static var quickSwitchResults: [String] = []

    static func schedule(options: LaunchOptions, guide: GuideSelfTestProbe?, quickSwitch: QuickSwitchSelfTestProbe?, continuity: PlayerContinuityProbe, shotWindow: @escaping () -> NSWindow?, shotWriter: @escaping (NSWindow, String) -> Bool) {
        quickSwitchResults = []
        SelfTestProofV3.schedule(options: options, guide: guide, continuity: continuity)
        if options.openGuide && !options.runsGuideCycles {
            let at = options.guideOpenAt.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 2
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                continuity.mark()
                guide?.openGuideForTesting()
            }
        }
        if let size = options.guideSize {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { guide?.setContentSizeForTesting(size) }
        }
        // Filters apply once the guide (and its model) exists.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(4, (options.guideOpenAt ?? 2) + 2)) {
            if let code = options.filterCountry { guide?.applyCountryFilterForTesting(code) }
            if options.favoritesOnly { guide?.setFavoritesOnlyForTesting(true) }
        }
        if let row = options.selectRow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { guide?.selectRowForTesting(row) }
        }
        if let query = options.quickSwitch {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                quickSwitch?.openForTesting(query: query)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    quickSwitchResults = Array((quickSwitch?.resultNames ?? []).prefix(10))
                }
            }
        }
        if let at = options.popOutAt, at.isFinite {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at)) { guide?.popOutForTesting() }
        }
        if options.openGuide, let path = options.qualityMenuShot {
            let at = options.qualityMenuAt ?? ((options.selfTestSeconds ?? 30) - 2)
            if at.isFinite {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at)) {
                    NotificationCenter.default.post(name: .qualityMenuProof, object: path)
                }
            }
        }
        if let path = options.shot {
            let at = options.shotAt ?? ((options.selfTestSeconds ?? 30) - 2)
            if at.isFinite {
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at)) {
                    if let window = shotWindow() { _ = shotWriter(window, path) }
                }
            }
        }
    }

    static func fields(guide: GuideSelfTestProbe?, quickSwitch: QuickSwitchSelfTestProbe?, continuity: PlayerContinuityProbe) -> [String: Any] {
        if quickSwitch?.isOpen == true {
            // Results as listed right before closing (the catalog may have arrived after the 1 s capture).
            let live = Array((quickSwitch?.resultNames ?? []).prefix(10))
            if !live.isEmpty { quickSwitchResults = live }
            quickSwitch?.closeForTesting()
        }
        var counts: [String: Int] = [:]
        for code in guide?.listedCountryCodes ?? [] { counts[code ?? "none", default: 0] += 1 }
        let topCounts = Dictionary(uniqueKeysWithValues: counts.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.prefix(10).map { ($0.key, $0.value) })
        let size = guide?.dockedPictureSize ?? .zero
        var result: [String: Any] = [
            "guideOpen": guide?.isGuideOpen ?? false,
            "dockedPictureSize": [Int(size.width), Int(size.height)],
            "playerRestarted": continuity.restarted,
            "rowsListed": guide?.rowsListed ?? 0,
            "rowsWithGuide": guide?.rowsWithGuide ?? 0,
            "rowsCountryCounts": topCounts,
            "quickSwitchOpen": quickSwitch?.isOpen ?? false,
            "quickSwitchLevel": quickSwitch?.panelLevelRawValue ?? 0,
            "quickSwitchResults": quickSwitchResults,
        ]
        result.merge(SelfTestProofV3.fields(guide: guide, continuity: continuity)) { _, new in new }
        return result
    }
}
