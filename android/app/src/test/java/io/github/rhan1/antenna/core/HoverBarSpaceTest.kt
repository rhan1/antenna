package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class HoverBarSpaceTest {
    private val pills = listOf(90f, 110f, 80f, 120f, 100f, 95f, 105f, 90f)

    private fun assertPlan(count: Int, text: Float, width: Float, widths: List<Float>, ideal: Float, first: Boolean) {
        val plan = HoverBarSpace.plan(width, widths, ideal, first, 4f, 10f)
        assertEquals(count, plan.pillCount)
        assertEquals(text, plan.textWidth, .001f)
    }

    @Test fun windowedRecentsTakePriority() {
        assertPlan(3, 0f, 330f, pills, 420f, false)
    }

    @Test fun shortHistoryLeavesRoomForText() {
        assertPlan(1, 230f, 330f, listOf(90f), 420f, false)
    }

    @Test fun fullScreenTextTakesPriority() {
        assertPlan(8, 420f, 1400f, pills, 420f, true)
        assertPlan(4, 378f, 800f, pills, 420f, true)
    }

    @Test fun aShortProgramNameShowsWhenItFits() {
        assertPlan(1, 60f, 330f, listOf(90f), 60f, false)
        assertPlan(1, 60f, 330f, listOf(90f), 60f, true)
        assertPlan(1, 0f, 140f, listOf(90f), 60f, false) // 40 left: does not fit
    }

    @Test fun missingGuideDoesNotReserveSpace() {
        assertPlan(3, 0f, 330f, pills, 0f, true)
    }
}
