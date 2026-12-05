import CoreGraphics

/// How the hover bar splits its middle between recent-channel pills and the Now/Next text (owner request 2026-12-06).
/// Floating window: pills first, Now/Next only in what is left. Full screen: Now/Next first (up to 40 %), then pills.
public enum HoverBarSpace {
    public static let minNowNext: CGFloat = 90
    public static let fullScreenTextShare: CGFloat = 0.4

    public static func plan(width: CGFloat, pillWidths: [CGFloat], textIdeal: CGFloat, nowNextFirst: Bool,
                            spacing: CGFloat, gap: CGFloat) -> (pillCount: Int, textWidth: CGFloat) {
        var textBudget: CGFloat = 0
        if nowNextFirst && textIdeal > 0 { textBudget = min(textIdeal, width * fullScreenTextShare) }
        var used = textBudget > 0 ? textBudget + gap : 0
        var count = 0
        for w in pillWidths {
            let next = used + (count > 0 ? spacing : 0) + w
            if next > width { break }
            used = next; count += 1
        }
        let pillsWidth = pillWidths.prefix(count).reduce(0, +) + CGFloat(max(0, count - 1)) * spacing
        var textWidth = width - pillsWidth - (count > 0 ? gap : 0)
        textWidth = nowNextFirst ? min(max(textBudget, textWidth), textIdeal) : min(textWidth, textIdeal)
        if textWidth < minNowNext || textIdeal <= 0 { textWidth = 0 }
        return (count, max(0, textWidth))
    }
}
