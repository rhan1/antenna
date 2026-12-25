import CoreGraphics

/// How the hover bar splits its middle between recent-channel pills and the Now/Next text (owner request 2026-12-06).
/// Floating window: pills first, Now/Next only in what is left. Full screen: Now/Next first (up to 40 %), then pills.
public enum HoverBarSpace {
    public static let minNowNext: CGFloat = 90
    public static let fullScreenTextShare: CGFloat = 0.4

    /// The first `pinCount` pills are pinned channels. A pin too long for the space left gives way to the next pin that fits;
    /// recents get space only when every pin has its place. `shown` holds the indices of the pills to draw.
    public static func plan(width: CGFloat, pillWidths: [CGFloat], pinCount: Int = 0, textIdeal: CGFloat, nowNextFirst: Bool,
                            spacing: CGFloat, gap: CGFloat) -> (pillCount: Int, shown: [Int], textWidth: CGFloat) {
        var textBudget: CGFloat = 0
        if nowNextFirst && textIdeal > 0 { textBudget = min(textIdeal, width * fullScreenTextShare) }
        var used = textBudget > 0 ? textBudget + gap : 0
        var shown: [Int] = []
        for (i, w) in pillWidths.enumerated() {
            if i == pinCount, shown.count < pinCount { break }
            let next = used + (shown.isEmpty ? 0 : spacing) + w
            if next > width {
                if i < pinCount { continue } else { break }
            }
            used = next; shown.append(i)
        }
        let count = shown.count
        let pillsWidth = shown.reduce(0) { $0 + pillWidths[$1] } + CGFloat(max(0, count - 1)) * spacing
        var textWidth = width - pillsWidth - (count > 0 ? gap : 0)
        textWidth = nowNextFirst ? min(max(textBudget, textWidth), textIdeal) : min(textWidth, textIdeal)
        if textWidth < min(minNowNext, textIdeal) || textIdeal <= 0 { textWidth = 0 }
        return (count, shown, max(0, textWidth))
    }
}
