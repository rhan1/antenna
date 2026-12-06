import AppKit
import SwiftUI

/// The bat symbol's design. `current` is the shipped one; 1…6 are review options picked with `--bat-style <n>`.
enum BatStyle: Int, CaseIterable {
    case current = 0, scalloped, flying, geometric, badge, signal, minimal

    /// Chosen once at launch (`--bat-style`); everything that draws the bat reads it.
    static var selected: BatStyle = .current

    /// Width ÷ height of the design's box.
    var aspect: CGFloat {
        switch self {
        case .current, .scalloped: 2.2
        case .flying: 1.6
        case .geometric: 2.1
        case .badge: 1.5
        case .signal: 1
        case .minimal: 2.4
        }
    }

    /// Height in the hover bar and the guide header, relative to today's 10 pt (header: 11 pt) wing span.
    var heightScale: CGFloat {
        switch self {
        case .current, .scalloped, .geometric, .minimal: 1
        case .flying: 1.3
        case .badge: 1.45
        case .signal: 1.6
        }
    }

    func path(in rect: CGRect) -> Path {
        let width = min(rect.width, rect.height * aspect)
        let box = CGRect(x: rect.midX - width / 2, y: rect.midY - width / aspect / 2, width: width, height: width / aspect)
        switch self {
        case .current: return BatPaths.current(in: box)
        case .scalloped: return BatPaths.scalloped(in: box)
        case .flying: return BatPaths.flying(in: box)
        case .geometric: return BatPaths.geometric(in: box)
        case .badge: return BatPaths.badge(in: box)
        case .signal: return BatPaths.signal(in: box)
        case .minimal: return BatPaths.minimal(in: box)
        }
    }
}

/// An original bat silhouette in the selected style (today's by default).
struct BatShape: Shape {
    var style: BatStyle = .selected

    func path(in rect: CGRect) -> Path { style.path(in: rect) }
}

/// The designs, each in a unit box (x, y in 0…1, y down) mapped onto `box`.
private enum BatPaths {
    typealias P = (CGFloat, CGFloat) -> CGPoint

    static func mapper(_ box: CGRect) -> P {
        { CGPoint(x: box.minX + $0 * box.width, y: box.minY + $1 * box.height) }
    }

    /// Today's bat (2.2:1).
    static func current(in box: CGRect) -> Path {
        let p = mapper(box)
        var path = Path()
        path.move(to: p(0.5, 0.18))
        path.addLine(to: p(0.455, 0.03))
        path.addLine(to: p(0.44, 0.25))
        path.addCurve(to: p(0, 0.30), control1: p(0.31, 0.08), control2: p(0.12, 0.08))
        path.addCurve(to: p(0.16, 0.84), control1: p(0.025, 0.48), control2: p(0.08, 0.72))
        path.addQuadCurve(to: p(0.28, 0.85), control: p(0.21, 0.63))
        path.addQuadCurve(to: p(0.39, 0.89), control: p(0.33, 0.68))
        path.addQuadCurve(to: p(0.45, 0.77), control: p(0.42, 0.67))
        path.addCurve(to: p(0.55, 0.77), control1: p(0.46, 1.08), control2: p(0.54, 1.08))
        path.addQuadCurve(to: p(0.61, 0.89), control: p(0.58, 0.67))
        path.addQuadCurve(to: p(0.72, 0.85), control: p(0.67, 0.68))
        path.addQuadCurve(to: p(0.84, 0.84), control: p(0.79, 0.63))
        path.addCurve(to: p(1, 0.30), control1: p(0.92, 0.72), control2: p(0.975, 0.48))
        path.addCurve(to: p(0.56, 0.25), control1: p(0.88, 0.08), control2: p(0.69, 0.08))
        path.addLine(to: p(0.545, 0.03))
        path.addLine(to: p(0.5, 0.18))
        path.closeSubpath()
        return path
    }

    /// A left-half outline (from the top center, counterclockwise down to the bottom center), mirrored into a symmetric bat.
    enum Seg {
        case line(CGFloat, CGFloat)
        case quad(CGFloat, CGFloat, cx: CGFloat, cy: CGFloat)
        case curve(CGFloat, CGFloat, c1x: CGFloat, c1y: CGFloat, c2x: CGFloat, c2y: CGFloat)

        var end: (CGFloat, CGFloat) {
            switch self {
            case let .line(x, y), let .quad(x, y, _, _), let .curve(x, y, _, _, _, _): (x, y)
            }
        }
    }

    static func symmetric(start: (CGFloat, CGFloat), left: [Seg], in box: CGRect) -> Path {
        let p = mapper(box)
        func add(_ s: Seg, to path: inout Path, mirror: Bool) {
            func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(mirror ? 1 - x : x, y) }
            switch s {
            case let .line(x, y): path.addLine(to: q(x, y))
            case let .quad(x, y, cx, cy): path.addQuadCurve(to: q(x, y), control: q(cx, cy))
            case let .curve(x, y, c1x, c1y, c2x, c2y): path.addCurve(to: q(x, y), control1: q(c1x, c1y), control2: q(c2x, c2y))
            }
        }
        var path = Path()
        path.move(to: p(start.0, start.1))
        for s in left { add(s, to: &path, mirror: false) }
        // Walk the same outline back up the right side: each segment reversed and mirrored.
        var points = [start] + left.map(\.end)
        points.removeLast()
        for (i, s) in left.enumerated().reversed() {
            let to = points[i]
            let reversed: Seg
            switch s {
            case .line: reversed = .line(to.0, to.1)
            case let .quad(_, _, cx, cy): reversed = .quad(to.0, to.1, cx: cx, cy: cy)
            case let .curve(_, _, c1x, c1y, c2x, c2y): reversed = .curve(to.0, to.1, c1x: c2x, c1y: c2y, c2x: c1x, c2y: c1y)
            }
            add(reversed, to: &path, mirror: true)
        }
        path.closeSubpath()
        return path
    }

    /// 1. Wide wings with a raised wrist, three deep scallops between finger points, two sharp ears and a small head.
    static func scalloped(in box: CGRect) -> Path {
        symmetric(start: (0.5, 0.26), left: [
            .quad(0.468, 0.255, cx: 0.485, cy: 0.24),          // head crown
            .line(0.442, 0.0),                                  // ear tip
            .line(0.418, 0.30),                                 // ear outer base
            .curve(0.215, 0.06, c1x: 0.36, c1y: 0.30, c2x: 0.28, c2y: 0.08), // shoulder up to the wrist knuckle
            .line(0.0, 0.40),                                   // wing tip
            .quad(0.115, 0.70, cx: 0.09, cy: 0.42),            // scallop 1 → finger point
            .quad(0.255, 0.84, cx: 0.215, cy: 0.58),           // scallop 2 → finger point
            .quad(0.395, 0.86, cx: 0.345, cy: 0.62),           // scallop 3 → foot
            .curve(0.5, 0.97, c1x: 0.41, c1y: 0.95, c2x: 0.46, c2y: 0.97), // round body
        ], in: box)
    }

    /// 2. In flight, turned three-quarters: the far wing raised, the near wing swept down, finger bones as open slits.
    static func flying(in box: CGRect) -> Path {
        let p = mapper(box)
        var pieces: [Path] = []
        var body = Path()
        // Far wing (raised, upper left).
        body.move(to: p(0.50, 0.50))
        body.addCurve(to: p(0.34, 0.10), control1: p(0.44, 0.36), control2: p(0.38, 0.20))
        body.addLine(to: p(0.02, 0.0))
        body.addQuadCurve(to: p(0.10, 0.32), control: p(0.12, 0.12))
        body.addQuadCurve(to: p(0.25, 0.48), control: p(0.24, 0.30))
        body.addQuadCurve(to: p(0.48, 0.72), control: p(0.40, 0.46))
        body.closeSubpath()
        pieces.append(body); body = Path()
        // Near wing (swept down, right).
        body.move(to: p(0.56, 0.52))
        body.addCurve(to: p(0.80, 0.40), control1: p(0.64, 0.42), control2: p(0.72, 0.38))
        body.addLine(to: p(1.0, 0.66))
        body.addQuadCurve(to: p(0.84, 0.80), control: p(0.86, 0.64))
        body.addQuadCurve(to: p(0.70, 0.98), control: p(0.70, 0.76))
        body.addQuadCurve(to: p(0.54, 0.74), control: p(0.58, 0.78))
        body.closeSubpath()
        pieces.append(body); body = Path()
        // Torso and head, tilted toward the flight direction.
        pieces.append(Path(ellipseIn: CGRect(origin: p(0.42, 0.42), size: CGSize(width: 0.18 * box.width, height: 0.36 * box.height))))
        pieces.append(Path(ellipseIn: CGRect(origin: p(0.53, 0.30), size: CGSize(width: 0.14 * box.width, height: 0.22 * box.height))))
        // Ears, pointing up and forward.
        body.move(to: p(0.555, 0.36)); body.addLine(to: p(0.58, 0.10)); body.addLine(to: p(0.625, 0.33)); body.closeSubpath(); body.move(to: p(0.625, 0.34)); body.addLine(to: p(0.72, 0.15)); body.addLine(to: p(0.67, 0.42)); body.closeSubpath()
        pieces.append(body)
        // Separate pieces, unioned (overlapping subpaths of opposite direction would otherwise cancel).
        var solid = pieces.dropFirst().reduce(pieces[0].cgPath) { $0.union($1.cgPath) }
        // Finger bones: wedges from each wrist that open toward the wing edge and stop short of it.
        func wedge(_ from: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), width: CGFloat) -> CGPath {
            let a = p(from.0, from.1), b = p(to.0, to.1)
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 0.001)
            let nx = -dy / len * width * box.height / 2, ny = dx / len * width * box.height / 2
            let w = CGMutablePath()
            w.move(to: a)
            w.addLine(to: CGPoint(x: b.x + nx, y: b.y + ny))
            w.addLine(to: CGPoint(x: b.x - nx, y: b.y - ny))
            w.closeSubpath()
            return w
        }
        for slit in [wedge((0.34, 0.12), (0.15, 0.24), width: 0.07), wedge((0.36, 0.16), (0.27, 0.40), width: 0.07),
                     wedge((0.79, 0.43), (0.86, 0.68), width: 0.07), wedge((0.75, 0.44), (0.70, 0.80), width: 0.07)] {
            solid = solid.subtracting(slit)
        }
        return Path(solid)
    }

    /// 3. Only straight edges: a faceted bat built from sharp triangles, crisp at small sizes.
    static func geometric(in box: CGRect) -> Path {
        symmetric(start: (0.5, 0.30), left: [
            .line(0.468, 0.30),
            .line(0.44, 0.0),     // ear tip
            .line(0.415, 0.32),
            .line(0.22, 0.08),    // wrist
            .line(0.0, 0.44),     // wing tip
            .line(0.12, 0.56),
            .line(0.15, 0.82),    // finger point
            .line(0.255, 0.66),
            .line(0.30, 0.94),    // finger point
            .line(0.38, 0.76),
            .line(0.43, 0.92),    // blunt body base (no center point)
            .line(0.5, 0.92),
        ], in: box)
    }

    /// 4. A bold bat knocked out of a rounded-rectangle chip (the app's 5 pt-radius button family).
    static func badge(in box: CGRect) -> Path {
        let radius = box.height * 0.3125 // 5 pt at the hover bar's 16 pt
        let chip = CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let batWidth = box.width * 0.80
        let bat = boldBat(in: CGRect(x: box.midX - batWidth / 2, y: box.midY - batWidth / 2.2 / 2 - box.height * 0.01,
                                     width: batWidth, height: batWidth / 2.2))
        return Path(chip.subtracting(bat.cgPath))
    }

    /// 5. A compact bat knocked out of a round disc of light.
    static func signal(in box: CGRect) -> Path {
        let disc = CGPath(ellipseIn: box, transform: nil)
        let batWidth = box.width * 0.74
        let bat = boldBat(in: CGRect(x: box.midX - batWidth / 2, y: box.midY - batWidth / 2.2 / 2,
                                     width: batWidth, height: batWidth / 2.2))
        return Path(disc.subtracting(bat.cgPath))
    }

    /// The chunkier bat used inside the badge and the disc: fewer, wider scallops so it survives as a cut-out.
    static func boldBat(in box: CGRect) -> Path {
        symmetric(start: (0.5, 0.24), left: [
            .line(0.465, 0.24),
            .line(0.435, 0.0),     // ear tip
            .line(0.405, 0.30),
            .curve(0.20, 0.06, c1x: 0.34, c1y: 0.28, c2x: 0.26, c2y: 0.08),
            .line(0.0, 0.42),      // wing tip
            .quad(0.17, 0.78, cx: 0.13, cy: 0.46),
            .quad(0.37, 0.86, cx: 0.30, cy: 0.58),
            .curve(0.5, 1.0, c1x: 0.40, c1y: 0.98, c2x: 0.46, c2y: 1.0),
        ], in: box)
    }

    /// 6. Ultra-simple: one wing span, two tall ears and a notched tail edge; drawn first for 12 pt.
    static func minimal(in box: CGRect) -> Path {
        symmetric(start: (0.5, 0.40), left: [
            .line(0.458, 0.40),
            .line(0.43, 0.0),      // tall ear
            .line(0.398, 0.44),
            .quad(0.0, 0.28, cx: 0.20, cy: 0.34),   // leading edge out to the tip
            .quad(0.20, 0.80, cx: 0.15, cy: 0.47),  // scallop to the finger point
            .quad(0.38, 0.96, cx: 0.32, cy: 0.66),  // scallop to the foot
            .line(0.5, 0.80),      // tail notch
        ], in: box)
    }
}

enum BatGlyph {
    @MainActor static func image(pointSize: CGFloat, style: BatStyle = .selected) -> NSImage {
        let size = NSSize(width: pointSize * style.aspect, height: pointSize)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: BatShape(style: style).path(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Self-test (`--bat-sheet <png>`): the selected style's `image` at 16, 32 and 128 pt on dark and light, at 2×.
    @MainActor static func writeSheet(to path: String, style: BatStyle = .selected) -> Bool {
        let scale: CGFloat = 2, panel = NSSize(width: 560, height: 196)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(panel.width * 2 * scale),
                                         pixelsHigh: Int(panel.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        rep.size = NSSize(width: panel.width * 2, height: panel.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        let looks: [(NSColor, NSColor, NSColor)] = [
            (NSColor(white: 0.11, alpha: 1), .white, NSColor(white: 0.62, alpha: 1)),
            (NSColor(white: 0.96, alpha: 1), .black, NSColor(white: 0.40, alpha: 1)),
        ]
        for (index, look) in looks.enumerated() {
            let origin = CGFloat(index) * panel.width
            look.0.setFill()
            NSRect(x: origin, y: 0, width: panel.width, height: panel.height).fill()
            var x = origin + 24
            for size: CGFloat in [16, 32, 128] {
                let glyph = tinted(image(pointSize: size, style: style), color: look.1)
                let frame = NSRect(x: x, y: 40, width: glyph.size.width, height: glyph.size.height)
                glyph.draw(in: frame)
                ("\(Int(size)) pt" as NSString).draw(at: NSPoint(x: x, y: 16), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: look.2,
                ])
                x += glyph.size.width + 28
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    @MainActor private static func tinted(_ template: NSImage, color: NSColor) -> NSImage {
        NSImage(size: template.size, flipped: false) { rect in
            template.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}

struct BatmanButton: View {
    var action: () -> Void
    var scale: CGFloat = 1
    /// In the guide header the glyph sits on the same button shape, and at the same height, as its neighbors.
    var inHeader = false

    var body: some View {
        let style = BatStyle.selected
        Button(action: action) {
            if inHeader {
                ZStack {
                    Text("M").font(.system(size: 13, weight: .medium)).hidden() // the neighbors' text height
                    BatShape().fill().frame(width: 11 * style.heightScale * style.aspect, height: 11 * style.heightScale)
                }
                .chrome(.header)
            } else {
                let height = 10 * style.heightScale
                BatShape().fill()
                    .frame(width: height * style.aspect * scale, height: height * scale)
                    .frame(width: max(24, height * style.aspect + 2) * scale, height: 22 * scale)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Batman Mode (⌘B)")
        .accessibilityLabel("Batman Mode")
    }
}
