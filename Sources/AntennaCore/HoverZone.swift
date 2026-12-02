import CoreGraphics

/// The hover bar appears only while the pointer is inside the top strip of the player:
/// 14 % of the window height, at least 40 points tall.
public enum HoverZone {
    public static let heightFraction: CGFloat = 0.14
    public static let minHeight: CGFloat = 40
    /// Fade-out delay after the pointer leaves the strip.
    public static let fadeDelay: Double = 0.6

    /// The strip in top-left-origin coordinates of a view of the given size.
    public static func barZone(in size: CGSize) -> CGRect {
        let h = min(size.height, max(minHeight, (size.height * heightFraction).rounded()))
        return CGRect(x: 0, y: 0, width: size.width, height: h)
    }

    /// `point` uses top-left-origin coordinates (y grows downward).
    public static func showsBar(at point: CGPoint?, in size: CGSize) -> Bool {
        guard let p = point else { return false }
        return barZone(in: size).contains(p)
    }

    /// The mute button shows when the pointer is anywhere over the window, or always while muted.
    public static func showsMuteButton(pointerInside: Bool, muted: Bool) -> Bool { pointerInside || muted }
}
