import AppKit
import SwiftUI

/// An original bat silhouette, described in a 2.2:1 coordinate space.
struct BatShape: Shape {
    func path(in rect: CGRect) -> Path {
        let width = min(rect.width, rect.height * 2.2)
        let height = width / 2.2
        let x = rect.midX - width / 2
        let y = rect.midY - height / 2
        func p(_ xValue: CGFloat, _ yValue: CGFloat) -> CGPoint {
            CGPoint(x: x + xValue * width, y: y + yValue * height)
        }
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
}

enum BatGlyph {
    @MainActor static func image(pointSize: CGFloat) -> NSImage {
        let size = NSSize(width: pointSize * 2.2, height: pointSize)
        let image = NSImage(size: size, flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: BatShape().path(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct BatmanButton: View {
    var action: () -> Void
    var scale: CGFloat = 1
    /// In the guide header the glyph sits on the same button shape, and at the same height, as its neighbors.
    var inHeader = false

    var body: some View {
        Button(action: action) {
            if inHeader {
                ZStack {
                    Text("M").font(.system(size: 13, weight: .medium)).hidden() // the neighbors' text height
                    BatShape().fill().frame(width: 24.2, height: 11)
                }
                .chrome(.header)
            } else {
                BatShape().fill()
                    .frame(width: 22 * scale, height: 10 * scale)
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
