package io.github.rhan1.antenna.ui.design

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class WallButtonsTimerTest {
    private fun TestScope.at(ms: Long): Long { advanceTimeBy(ms - currentTime); runCurrent(); return ms }
    private fun TestScope.check(buttons: WallButtonsTimer, ms: Long, visible: Boolean) =
        assertEquals("visible at ${at(ms)} ms", visible, buttons.visible)

    // looks-40
    @Test fun buttonsLeaveAfterSixSecondsAndEveryTapBringsThemBackForThree() = runTest {
        val buttons = WallButtonsTimer(backgroundScope) { currentTime }
        check(buttons, 5_999, true)
        check(buttons, 6_000, false)
        at(20_000); buttons.show()
        check(buttons, 22_000, true)
        buttons.show() // a second tap starts the three seconds again
        check(buttons, 24_999, true)
        check(buttons, 25_000, false)
    }

    @Test fun anEarlyTapNeverShortensTheFirstSixSeconds() = runTest {
        val buttons = WallButtonsTimer(backgroundScope) { currentTime }
        at(1_000); buttons.show()
        check(buttons, 5_999, true)
        check(buttons, 6_000, false)
    }
}
