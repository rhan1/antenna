import AppKit
import SwiftUI

/// Antenna's bat symbol (original artwork): a compact bat cut out of a round disc of light.
/// The tablet draws the same outline (`BatSymbol.kt`), point for point.
struct BatShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let disc = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
        let batWidth = side * 0.74
        let bat = Self.bat(in: CGRect(x: disc.midX - batWidth / 2, y: disc.midY - batWidth / 2.2 / 2,
                                      width: batWidth, height: batWidth / 2.2))
        return Path(CGPath(ellipseIn: disc, transform: nil).subtracting(bat.cgPath))
    }

    /// The bat alone, in a 2.2:1 box: two sharp ears, raised wrists, two scallops per wing, a round body.
    static func bat(in box: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height) }
        var path = Path()
        path.move(to: p(0.5, 0.24))
        path.addLine(to: p(0.465, 0.24))
        path.addLine(to: p(0.435, 0))                                                  // left ear
        path.addLine(to: p(0.405, 0.30))
        path.addCurve(to: p(0.20, 0.06), control1: p(0.34, 0.28), control2: p(0.26, 0.08)) // up to the left wrist
        path.addLine(to: p(0, 0.42))                                                   // left wing tip
        path.addQuadCurve(to: p(0.17, 0.78), control: p(0.13, 0.46))                  // scallops
        path.addQuadCurve(to: p(0.37, 0.86), control: p(0.30, 0.58))
        path.addCurve(to: p(0.5, 1), control1: p(0.40, 0.98), control2: p(0.46, 1))   // round body
        path.addCurve(to: p(0.63, 0.86), control1: p(0.54, 1), control2: p(0.60, 0.98))
        path.addQuadCurve(to: p(0.83, 0.78), control: p(0.70, 0.58))
        path.addQuadCurve(to: p(1, 0.42), control: p(0.87, 0.46))                     // right wing tip
        path.addLine(to: p(0.80, 0.06))
        path.addCurve(to: p(0.595, 0.30), control1: p(0.74, 0.08), control2: p(0.66, 0.28))
        path.addLine(to: p(0.565, 0))                                                  // right ear
        path.addLine(to: p(0.535, 0.24))
        path.closeSubpath()
        return path
    }
}

enum BatGlyph {
    /// The symbol as a template image, `pointSize` square.
    @MainActor static func image(pointSize: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: pointSize, height: pointSize), flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: BatShape().path(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Self-test (`--bat-sheet <png>`): `image` at 16, 32 and 128 pt on dark and light, at 2×.
    @MainActor static func writeSheet(to path: String) -> Bool {
        let scale: CGFloat = 2, panel = NSSize(width: 300, height: 196)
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
                let glyph = tinted(image(pointSize: size), color: look.1)
                glyph.draw(in: NSRect(x: x, y: 40, width: glyph.size.width, height: glyph.size.height))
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
    /// In the guide header the symbol sits on the same button shape, and at the same height, as its neighbors.
    var inHeader = false

    var body: some View {
        Button(action: action) {
            if inHeader {
                ZStack {
                    Text("M").font(.system(size: 13, weight: .medium)).hidden() // the neighbors' text height
                    BatShape().fill().frame(width: 17, height: 17)
                }
                .chrome(.header)
            } else {
                BatShape().fill()
                    .frame(width: 16 * scale, height: 16 * scale)
                    .frame(width: 24 * scale, height: 22 * scale)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Batman Mode (⌘B)")
        .accessibilityLabel("Batman Mode")
    }
}
