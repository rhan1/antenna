package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.core.StartScreenProgress.Step
import org.junit.Assert.*
import org.junit.Test

class StartScreenProgressTest {
    @Test fun theBarFollowsTheRealStepsAndNeverGoesBack() {
        var p = StartScreenProgress().observe(false, Step.OPENING, false)
        assertEquals(0f, p.fraction)
        p = p.observe(true, Step.OPENING, false)
        assertEquals(.25f, p.fraction)
        p = p.observe(true, Step.DATA_ARRIVED, false)
        assertEquals(.75f, p.fraction)
        p = p.observe(true, Step.ADDRESS_FOUND, false)
        assertEquals(.75f, p.fraction)
        assertFalse(p.ended)
        p = p.observe(true, Step.PICTURE, false)
        assertEquals(1f, p.fraction)
        assertTrue(p.ended)
    }

    @Test fun aFailureOrASkipEndsItForGood() {
        val started = StartScreenProgress().observe(true, Step.ADDRESS_FOUND, false)
        assertTrue(started.observe(true, Step.ADDRESS_FOUND, true).ended)
        val skipped = StartScreenProgress().skip().observe(true, Step.DATA_ARRIVED, false)
        assertTrue(skipped.ended)
        assertEquals(Step.OPENING, skipped.step)
    }
}
