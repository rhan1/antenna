import CoreGraphics

/// Geometry of the mute button, matching the mpv prototype (mute-button.lua):
/// side = floor(8.5 % of height), margin = floor(3 % of height), bottom-right corner.
public enum MuteButtonGeometry {
    public static let sideFraction: CGFloat = 0.085
    public static let marginFraction: CGFloat = 0.03
    public static let cornerFraction: CGFloat = 0.25
    /// Background alpha: ASS alpha &H70& = 0x70 transparency -> opacity 1 - 112/255 ≈ 0.56.
    public static let backgroundOpacity: CGFloat = 1 - 112.0 / 255.0

    /// Button rect in a top-left-origin coordinate space of the given view size.
    public static func rect(in size: CGSize) -> CGRect {
        let side = (size.height * sideFraction).rounded(.down)
        let margin = (size.height * marginFraction).rounded(.down)
        return CGRect(x: size.width - margin - side, y: size.height - margin - side, width: side, height: side)
    }

    /// Same rect for a bottom-left-origin (AppKit, non-flipped) view.
    public static func rectBottomLeftOrigin(in size: CGSize) -> CGRect {
        let r = rect(in: size)
        return CGRect(x: r.minX, y: size.height - r.maxY, width: r.width, height: r.height)
    }
}
