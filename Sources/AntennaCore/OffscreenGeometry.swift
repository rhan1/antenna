import CoreGraphics

public enum OffscreenGeometry {
    public static func virtualScreen(size: CGSize) -> CGRect {
        CGRect(x: -30000, y: 0, width: size.width, height: size.height)
    }

    public static func intersectsAny(_ frame: CGRect, screens: [CGRect]) -> Bool {
        screens.contains { $0.intersects(frame) }
    }
}
