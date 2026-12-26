import AntennaCore
import AppKit
import ImageIO
import SwiftUI

/// One part of the piraTza Systems pictures in `Resources/pirate` (made by `scripts/make-pirate.sh`): where it stands, in
/// pixels from the top left, and its picture, or its twelve frames when it moves.
struct PirateArt: @unchecked Sendable {
    /// The frame of the still picture: flag up, eyes glowing.
    static let still = 2
    /// Eight frames a second.
    static let loop: TimeInterval = 1.5
    let frames: [CGImage]
    let place: CGRect

    private static func url(_ file: String) -> URL? {
        let name = file as NSString
        if let url = Bundle.main.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension, subdirectory: "pirate") { return url }
        #if DEBUG
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/pirate/\(file)")
        #else
        return nil
        #endif
    }

    private static let places: [String: [Int]] = url("places.json").flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode([String: [Int]].self, from: $0) } ?? [:]

    /// Reads and unpacks a picture; call it away from the main thread.
    static func load(_ name: String) -> PirateArt? {
        guard let url = url(name + ".webp"), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let p = places[name] ?? [0, 0, sheet.width, sheet.height]
        guard p.count == 4, p[3] > 0 else { return nil }
        let frames = (0..<sheet.height / p[3]).compactMap { i -> CGImage? in
            // A copy of its own, so that one frame does not keep the whole sheet.
            guard let part = sheet.cropping(to: CGRect(x: 0, y: i * p[3], width: p[2], height: p[3])),
                  let c = CGContext(data: nil, width: p[2], height: p[3], bitsPerComponent: 8, bytesPerRow: 0,
                                    space: sheet.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            c.draw(part, in: CGRect(x: 0, y: 0, width: p[2], height: p[3]))
            return c.makeImage()
        }
        return frames.isEmpty ? nil : PirateArt(frames: frames, place: CGRect(x: p[0], y: p[1], width: p[2], height: p[3]))
    }

    static func load(all names: [String]) -> [PirateArt] {
        var found = [PirateArt?](repeating: nil, count: names.count)
        found.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: names.count) { slots[$0] = load(names[$0]) }
        }
        return found.compactMap { $0 }
    }

    var picture: CGImage { frames[min(Self.still, frames.count - 1)] }

    @MainActor func layer() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "onOrderIn": NSNull()]
        layer.contents = picture
        layer.frame = place
        layer.minificationFilter = .trilinear
        return layer
    }

    /// The window server turns the frames; the app itself does nothing meanwhile.
    @MainActor func move(_ layer: CALayer) {
        guard frames.count > 1 else { return }
        let turn = CAKeyframeAnimation(keyPath: "contents")
        turn.values = frames
        turn.calculationMode = .discrete
        turn.duration = Self.loop
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        layer.add(turn, forKey: "pirate")
    }
}

/// Lays the parts out from the top left and moves them only while the window can be seen and motion is wanted.
@MainActor class PirateView: NSView {
    let stage = CALayer()
    private(set) var parts: [(art: PirateArt, layer: CALayer)] = []
    /// Tests of an unseen window replace it.
    var wantsMotion: () -> Bool = { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var isMoving: Bool { parts.contains { $0.layer.animation(forKey: "pirate") != nil } }
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stage.isGeometryFlipped = true
        stage.anchorPoint = .zero
        layer?.addSublayer(stage)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }
    /// Never in the way of a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func add(_ art: [PirateArt]) {
        for a in art { let l = a.layer(); stage.addSublayer(l); parts.append((a, l)) }
    }
    func removeParts() {
        for p in parts { p.layer.removeFromSuperlayer() }
        parts = []
    }

    var isSeen: Bool { window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor }

    func updateMotion() {
        let move = isSeen && wantsMotion()
        for p in parts {
            if !move { p.layer.removeAnimation(forKey: "pirate") } else if p.layer.animation(forKey: "pirate") == nil { p.art.move(p.layer) }
        }
    }
    func seenChanged() { updateMotion() }

    override func viewDidHide() { super.viewDidHide(); seenChanged() }
    override func viewDidUnhide() { super.viewDidUnhide(); seenChanged() }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        if let window {
            for (center, name, object) in [(NotificationCenter.default, NSWindow.didChangeOcclusionStateNotification, window as Any?),
                                           (NSWorkspace.shared.notificationCenter, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, nil)] {
                observers.append((center, center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.seenChanged() }
                }))
            }
        }
        seenChanged()
    }
}

// MARK: - The start screen

/// The pirate over the picture while the first channel loads.
@MainActor final class PirateStartView: PirateView {
    /// The picture is read before the window exists, so that the first thing it shows is the pirate. Flag, eyes and card
    /// follow a moment later: the start waits for nothing but the picture.
    private static let early = DispatchQueue(label: "antenna.pirate", qos: .userInteractive)
    nonisolated(unsafe) private static var waiting: PirateArt?
    nonisolated static func prepare() { early.async { if waiting == nil { waiting = PirateArt.load("loading") } } }
    private static func take() -> PirateArt? { prepare(); return early.sync { let art = waiting; waiting = nil; return art } }

    private static let size = CGSize(width: 1920, height: 1080)
    private static let font = NSFont(name: "Menlo-Bold", size: 29) ?? .monospacedSystemFont(ofSize: 29, weight: .bold)
    private static let character = 29 * 0.602
    /// The card's five lines: how many characters each has (the name and its dots fill 12, one stays free).
    private static let lines = [20, 28, 33, 28, 28]
    private static let cells = 74

    private let revealed = CAShapeLayer()
    private let name = CALayer()
    private(set) var tuningText = ""
    /// The window was hidden, covered or shown again.
    var onSeenChange: () -> Void = {}
    override func seenChanged() { super.seenChanged(); onSeenChange() }
    /// What the bar shows, 0...1; it runs to the step reached, never beyond.
    private(set) var shown = 0.0
    private var target = 0.0
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.backgroundColor = NSColor(srgbRed: 8 / 255, green: 5 / 255, blue: 2 / 255, alpha: 1).cgColor
        stage.bounds = CGRect(origin: .zero, size: Self.size)
        if let picture = Self.take() { add([picture]) }
        name.actions = ["contents": NSNull()]
        name.frame = CGRect(x: 936, y: 1000, width: 960, height: 80)
        stage.addSublayer(name)
        Task { [weak self] in
            let art = await Task.detached(priority: .userInitiated) { PirateArt.load(all: ["loading-flag", "loading-eyes", "loading-card"]) }.value
            self?.addMoving(art)
        }
    }

    private func addMoving(_ art: [PirateArt]) {
        guard art.count == 3, parts.count == 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        add(art)
        let card = parts[3].layer
        revealed.actions = ["path": NSNull()]
        revealed.frame = card.bounds
        card.mask = revealed
        reveal()
        updateMotion()
        CATransaction.commit()
    }
    required init?(coder: NSCoder) { nil }

    var isReady: Bool { !parts.isEmpty }
    var isComplete: Bool { parts.count == 4 }

    override func layout() {
        super.layout()
        let k = min(bounds.width / Self.size.width, bounds.height / Self.size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        stage.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
        stage.position = CGPoint(x: (bounds.width - Self.size.width * k) / 2, y: (bounds.height - Self.size.height * k) / 2)
        CATransaction.commit()
    }

    func show(_ fraction: Double, channel: String?) {
        let text = channel.map { "TUNING IN: " + $0 } ?? ""
        if text != tuningText { tuningText = text; name.contents = Self.draw(text) }
        guard fraction > target else { return }
        target = fraction
        guard wantsMotion() else { shown = target; reveal(); return }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self else { t.invalidate(); return }
                self.shown = min(self.target, self.shown + 1.0 / 60) // a quarter of the bar in a quarter of a second
                self.reveal()
                if self.shown >= self.target { t.invalidate(); self.timer = nil }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// The card's lines are written one after the other; the bar fills cell by cell.
    private func reveal() {
        guard isComplete else { return }
        let origin = parts[3].art.place.origin, path = CGMutablePath()
        var left = Int(min(0.99, shown * 0.72) * 1.9 * 190)
        if left >= Self.lines.reduce(0, +) { // written: the whole card with all its light
            path.addRect(CGRect(x: 936, y: 670, width: 940, height: 262).offsetBy(dx: -origin.x, dy: -origin.y))
            left = 0
        }
        for (i, count) in Self.lines.enumerated() where left > 0 {
            let n = min(left, count), all = left >= count
            path.addRect(CGRect(x: 948, y: 732 - 31 + Double(i) * 44, width: 24 + Double(n) * Self.character + (all ? 24 : 0), height: 44).offsetBy(dx: -origin.x, dy: -origin.y))
            left -= n
        }
        let on = Int(Double(Self.cells) * shown)
        if on > 0 { path.addRect(CGRect(x: 936, y: 936, width: 24 + Double(on) * 12 + (on == Self.cells ? 24 : 0), height: 72).offsetBy(dx: -origin.x, dy: -origin.y)) }
        revealed.path = path
    }

    /// The channel's name in the card's letters, with the same fine lines and the same light.
    private static func draw(_ text: String) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let W = 960, H = 80, space = CGColorSpace(name: CGColorSpace.sRGB)!
        func canvas() -> CGContext? { CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) }
        guard let letters = canvas(), let lit = canvas() else { return nil }
        let color = NSColor(srgbRed: 1, green: 0.86, blue: 0.47, alpha: 1)
        let room = Int((Double(W) - 48) / character)
        let fitting = text.count > room ? text.prefix(room - 1) + "…" : text[...]
        letters.textPosition = CGPoint(x: 24, y: 32)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: String(fitting), attributes: [.font: font, .foregroundColor: color])), letters)
        letters.setBlendMode(.sourceAtop)
        letters.setFillColor(CGColor(gray: 0, alpha: 0.2))
        for y in stride(from: 0, to: H, by: 4) { letters.fill(CGRect(x: 0, y: y, width: W, height: 1)) }
        guard let image = letters.makeImage() else { return nil }
        lit.setShadow(offset: .zero, blur: 20, color: color.withAlphaComponent(0.4).cgColor)
        lit.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        return lit.makeImage()
    }

    /// Gives way to the picture: at once when skipped, otherwise in a short fade with the bar full.
    func leave(fading: Bool) {
        timer?.invalidate(); timer = nil
        guard fading, wantsMotion(), isSeen else { removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; animator().alphaValue = 0 }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.removeFromSuperview() }
        })
    }
}

// MARK: - Settings

/// Skull and ship on moving waves, which are the line above the Save row. No background of its own; its light falls on the window.
@MainActor final class PirateSeaView: PirateView {
    /// Of the 208 points the drawing is high, the last 14 lie over the Save row's empty edge.
    static let height: CGFloat = 194
    private static let width = 980.0
    private var more: [CALayer] = []
    private var asked = false
    private var artHidden = true

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The files are drawn at two pixels a point, with 72 points of light above the drawing.
        stage.setAffineTransform(CGAffineTransform(scaleX: 0.5, y: 0.5))
        stage.bounds = CGRect(x: 0, y: 0, width: Self.width * 2, height: 662)
        stage.position = CGPoint(x: ((bounds.width - Self.width) / 2).rounded(), y: bounds.height + 72 - 331)
        extendTheSea()
        CATransaction.commit()
    }

    /// A window wider than the drawing gets more of the same waves on both sides.
    private func extendTheSea() {
        guard parts.count == 5, bounds.width > 0 else { return }
        let tile = parts[4].art, beside = (bounds.width - Self.width) / 2
        let side = beside > 0 ? Int((beside / (tile.place.width / 2)).rounded(.up)) + 1 : 0
        guard more.count != side * 2 else { return }
        for l in more { l.removeFromSuperlayer() }
        // The waves repeat every 160 pixels; the drawing holds twelve and a quarter of them.
        more = (0..<side).flatMap { i in [-CGFloat(i + 1) * 160, 1920 + CGFloat(i) * 160].map { x in
            let l = tile.layer(); l.frame.origin.x = x
            if x == 1920 { // only what lies beyond the drawing
                let mask = CALayer(); mask.backgroundColor = .black; mask.frame = CGRect(x: 40, y: 0, width: 120, height: l.bounds.height); l.mask = mask
            }
            stage.addSublayer(l); return l
        } }
        updateMotion()
    }

    override func updateMotion() {
        super.updateMotion()
        let move = isMoving
        for l in more { if !move { l.removeAnimation(forKey: "pirate") } }
        guard move, let tile = parts.last?.art else { return }
        // All waves start together, or their ends would not meet.
        for p in parts { p.layer.removeAnimation(forKey: "pirate"); p.art.move(p.layer) }
        for l in more { l.removeAnimation(forKey: "pirate"); tile.move(l) }
    }

    /// The pictures are read when the window opens and let go when it closes.
    override func seenChanged() {
        if window?.isVisible == true, !asked {
            asked = true
            Task { [weak self] in
                let art = await Task.detached(priority: .userInitiated) {
                    PirateArt.load(all: ["settings", "settings-flag", "settings-eyes", "settings-sea", "settings-more-sea"])
                }.value
                guard let self, self.asked, art.count == 5 else { return }
                self.add(art)
                self.parts[4].layer.isHidden = true // the pattern for the sides
                self.needsLayout = true
                self.updateMotion()
            }
        } else if window?.isVisible != true, asked {
            asked = false
            for l in more { l.removeFromSuperlayer() }
            more = []
            removeParts()
        }
        updateMotion()
    }
}

struct PirateSea: NSViewRepresentable {
    func makeNSView(context: Context) -> PirateSeaView { PirateSeaView(frame: .zero) }
    func updateNSView(_ view: PirateSeaView, context: Context) {}
}
