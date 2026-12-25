import CoreGraphics
import Foundation

/// A window raised above the menu bar (full screen, the Batman wall) stands back only for an app that has a
/// window on the same screen, and is raised again on the return to Antenna. Rects are global, top-left origin.
public enum RaisedWindowRule {
    /// Whether the window is raised after an app came to the front; `raised` is what it was before.
    public static func isRaised(_ raised: Bool, screen: CGRect, frontIsThisApp: Bool, frontWindows: [CGRect]) -> Bool {
        frontIsThisApp || raised && !frontWindows.contains { !$0.intersection(screen).isEmpty }
    }

    /// The ordinary windows that another app shows now. Their places need no screen-recording permission.
    public static func windows(ofProcess pid: pid_t) -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? Int == Int(pid), info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowAlpha as String] as? Double != 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any] else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }
}
