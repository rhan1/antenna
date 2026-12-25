package io.github.rhan1.antenna.ui

import io.github.rhan1.antenna.ui.design.guideOffset
import org.junit.Assert.assertEquals
import org.junit.Test

class GuideOffsetTest {
    @Test fun scrollEndsAtLastLoadedSlotEvenAfterResize() {
        val end = guideOffset(5000f, 100f, 625)
        assertEquals(2400f, end + 625, 0f)
        assertEquals(1600f, guideOffset(end, 100f, 800), 0f)
        assertEquals(0f, guideOffset(end, 100f, 2500), 0f)
        assertEquals(0f, guideOffset(-20f, 100f, 625), 0f)
        assertEquals(125f, guideOffset(125f, 100f, 625), 0f)
    }
}
