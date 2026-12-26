package io.github.rhan1.antenna.ui.design

import androidx.compose.ui.input.key.Key
import io.github.rhan1.antenna.ui.design.OkPress.Result.*
import org.junit.Assert.*
import org.junit.Test

class TvKeysTest {
    @Test fun okIsTheRemotesCenterAndEveryEnter() {
        for (key in listOf(Key.DirectionCenter, Key.Enter, Key.NumPadEnter)) assertTrue(isOk(key))
        for (key in listOf(Key.DirectionUp, Key.Back, Key.Menu)) assertFalse(isOk(key))
    }

    @Test fun aShortPressClicksWhenLetGo() {
        val ok = OkPress()
        assertEquals(NONE, ok.on(true, 0))
        assertEquals(CLICK, ok.on(false, 0))
    }

    @Test fun aHeldPressHoldsOnceAndDoesNotClick() {
        val ok = OkPress()
        assertEquals(listOf(NONE, HOLD, NONE, NONE), (0..3).map { ok.on(true, it) })
        assertEquals(NONE, ok.on(false, 0))
        assertEquals(NONE, ok.on(true, 0))
        assertEquals("the next press is a new one", CLICK, ok.on(false, 0))
    }

    @Test fun aPressThatBeganElsewhereCountsForNothing() {
        val ok = OkPress()
        assertEquals(NONE, ok.on(true, 4))
        assertEquals(NONE, ok.on(false, 0))
        ok.on(true, 0); ok.reset()
        assertEquals(NONE, ok.on(false, 0))
    }

    @Test fun aMenuIgnoresTheOkThatOpenedIt() {
        val held = HeldOk()
        assertTrue(held.swallows(true, 2))
        assertTrue(held.swallows(false, 0))
        assertFalse(held.swallows(true, 0))
        assertFalse(held.swallows(false, 0))
    }

    @Test fun backOnlyClosesTheKeyboard() {
        val field = TvField()
        assertFalse("without the keyboard Back belongs to the screen", field.onBack(true))
        field.open()
        assertTrue(field.onBack(true)); assertFalse(field.editing)
        assertTrue("its release too", field.onBack(false))
        assertFalse(field.onBack(true)); assertFalse(field.onBack(false))
    }

    @Test fun theEnterThatClosesTheFieldDoesNotOpenItAgain() {
        val field = TvField()
        assertFalse(field.onOk(true)); assertFalse("OK on the closed field opens it", field.onOk(false))
        field.open()
        assertFalse("the field itself gets the press", field.onOk(true))
        field.close()
        assertTrue("its release goes nowhere", field.onOk(false))
        assertFalse(field.onOk(true)); assertFalse("the next press opens it", field.onOk(false))
        field.open(); field.onOk(true)
        assertFalse("still typing", field.onOk(false))
    }
}
