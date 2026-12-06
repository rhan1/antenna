package io.github.rhan1.antenna.core

/** Width allocation shared with the Mac hover bar. All values use the same units. */
object HoverBarSpace {
    const val minNowNext = 90f
    const val fullScreenTextShare = .4f
    data class Plan(val pillCount: Int, val textWidth: Float)

    fun plan(width: Float, pillWidths: List<Float>, textIdeal: Float, nowNextFirst: Boolean,
             spacing: Float, gap: Float): Plan {
        var textBudget = 0f
        if (nowNextFirst && textIdeal > 0) textBudget = minOf(textIdeal, width * fullScreenTextShare)
        var used = if (textBudget > 0) textBudget + gap else 0f
        var count = 0
        for (w in pillWidths) {
            val next = used + (if (count > 0) spacing else 0f) + w
            if (next > width) break
            used = next
            count++
        }
        val pillsWidth = pillWidths.take(count).sum() + maxOf(0, count - 1) * spacing
        var textWidth = width - pillsWidth - if (count > 0) gap else 0f
        textWidth = if (nowNextFirst) minOf(maxOf(textBudget, textWidth), textIdeal) else minOf(textWidth, textIdeal)
        if (textWidth < minNowNext || textIdeal <= 0) textWidth = 0f
        return Plan(count, maxOf(0f, textWidth))
    }
}
