import CoreGraphics

/// Window placement rules. All rects use global top-left-origin coordinates
/// (the Quartz / CGWindowList convention), with y growing downward.
public struct DisplayInfo: Equatable, Sendable {
    public var name: String
    public var frame: CGRect
    public var isMain: Bool
    /// The part free of the menu bar and Dock, where known.
    public var visible: CGRect?
    public init(name: String, frame: CGRect, isMain: Bool, visible: CGRect? = nil) {
        self.visible = visible
        self.name = name
        self.frame = frame
        self.isMain = isMain
    }
}

public enum FrameRules {
    public static let defaultSize = CGSize(width: 668, height: 376)
    public static let minSize = CGSize(width: 320, height: 180)

    /// First-launch frame: centered on the main display.
    public static func firstLaunchFrame(displays: [DisplayInfo]) -> CGRect {
        let main = displays.first(where: { $0.isMain }) ?? displays.first
        guard let m = main?.frame else { return CGRect(origin: .zero, size: defaultSize) }
        return CGRect(x: (m.midX - defaultSize.width / 2).rounded(),
                      y: (m.midY - defaultSize.height / 2).rounded(),
                      width: defaultSize.width, height: defaultSize.height)
    }

    /// A saved frame is usable when it is at least the minimum size and overlaps some display
    /// by a reasonable grabbable amount (at least 40 x 40 points).
    public static func isOnSomeDisplay(_ frame: CGRect, displays: [DisplayInfo]) -> Bool {
        guard frame.width >= minSize.width - 0.5, frame.height >= minSize.height - 0.5 else { return false }
        return displays.contains { d in
            let i = d.frame.intersection(frame)
            return !i.isNull && i.width >= 40 && i.height >= 40
        }
    }

    /// Launch frame: the saved frame when it is still on an attached display, else the first-launch rule.
    public static func launchFrame(saved: CGRect?, displays: [DisplayInfo]) -> CGRect {
        if let s = saved, isOnSomeDisplay(s, displays: displays) { return s }
        return firstLaunchFrame(displays: displays)
    }

    /// `frame` moved as little as needed to lie fully on the display; made smaller only when it cannot fit.
    public static func fitted(_ frame: CGRect, on display: DisplayInfo) -> CGRect {
        let area = display.visible ?? display.frame
        let scale = min(1, area.width / frame.width, area.height / frame.height)
        let size = CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
        return CGRect(x: max(area.minX, min(frame.minX, area.maxX - size.width)),
                      y: max(area.minY, min(frame.minY, area.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    /// Height that keeps 16:9 for a given width.
    public static func height(forWidth w: CGFloat) -> CGFloat { (w * 9 / 16).rounded() }
}
