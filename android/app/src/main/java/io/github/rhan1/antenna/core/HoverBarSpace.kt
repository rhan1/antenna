package io.github.rhan1.antenna.core

/** Width allocation shared with the Mac hover bar. All values use the same units. */
object HoverBarSpace {
    const val minNowNext = 90f
    const val fullScreenTextShare = .4f
    data class Plan(val shown: List<Int>, val textWidth: Float) { val pillCount get() = shown.size }

    /**
     * The first [pinCount] pills are pinned channels. A pin too long for the space left gives way to the next pin that fits;
     * recents get space only when every pin has its place. [Plan.shown] holds the indices of the pills to draw.
     */
    fun plan(width: Float, pillWidths: List<Float>, textIdeal: Float, nowNextFirst: Boolean,
             spacing: Float, gap: Float, pinCount: Int = 0): Plan {
        var textBudget = 0f
        if (nowNextFirst && textIdeal > 0) textBudget = minOf(textIdeal, width * fullScreenTextShare)
        var used = if (textBudget > 0) textBudget + gap else 0f
        val shown = mutableListOf<Int>()
        for ((i, w) in pillWidths.withIndex()) {
            if (i == pinCount && shown.size < pinCount) break
            val next = used + (if (shown.isEmpty()) 0f else spacing) + w
            if (next > width) { if (i < pinCount) continue else break }
            used = next
            shown += i
        }
        val count = shown.size
        val pillsWidth = shown.sumOf { pillWidths[it].toDouble() }.toFloat() + maxOf(0, count - 1) * spacing
        var textWidth = width - pillsWidth - if (count > 0) gap else 0f
        textWidth = if (nowNextFirst) minOf(maxOf(textBudget, textWidth), textIdeal) else minOf(textWidth, textIdeal)
        if (textWidth < minOf(minNowNext, textIdeal) || textIdeal <= 0) textWidth = 0f
        return Plan(shown, maxOf(0f, textWidth))
    }
}
