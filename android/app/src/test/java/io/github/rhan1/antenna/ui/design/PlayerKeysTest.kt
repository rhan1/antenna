package io.github.rhan1.antenna.ui.design

import androidx.compose.ui.input.key.Key
import io.github.rhan1.antenna.ui.design.PlayerAction.*
import org.junit.Assert.*
import org.junit.Test

class PlayerKeysTest {
    private val ok = listOf(Key.DirectionCenter, Key.Enter, Key.NumPadEnter)
    private val done = mutableListOf<PlayerAction>()
    private val keys = PlayerKeys()
    private fun down(key: Key, repeat: Int = 0, barShown: Boolean = false) = keys.onDown(key, repeat, barShown) { done += it }

    @Test fun withoutTheBarUpAndDownChangeTheChannel() {
        for (key in listOf(Key.DirectionUp, Key.ChannelUp)) assertEquals(NEXT, playerAction(key, false))
        for (key in listOf(Key.DirectionDown, Key.ChannelDown)) assertEquals(PREVIOUS, playerAction(key, false))
    }

    @Test fun withoutTheBarOkLeftRightAndMenuShowIt() {
        for (key in ok + Key.DirectionLeft + Key.DirectionRight + Key.Menu) assertEquals(SHOW_BAR, playerAction(key, false))
    }

    @Test fun withTheBarOnlyTheChannelKeysChangeTheChannel() {
        assertEquals(NEXT, playerAction(Key.ChannelUp, true))
        assertEquals(PREVIOUS, playerAction(Key.ChannelDown, true))
    }

    @Test fun withTheBarArrowsOkAndMenuBelongToTheControls() {
        val moves = listOf(Key.DirectionUp, Key.DirectionDown, Key.DirectionLeft, Key.DirectionRight)
        for (key in moves + ok + Key.Menu) assertNull(playerAction(key, true))
    }

    @Test fun theGuideKeyOpensTheGuide() {
        for (barShown in listOf(false, true)) assertEquals(GUIDE, playerAction(Key.Guide, barShown))
    }

    @Test fun backAndOtherKeysAreNotThePlayers() {
        for (barShown in listOf(false, true)) for (key in listOf(Key.Back, Key.VolumeUp, Key.A)) assertNull(playerAction(key, barShown))
        assertFalse(down(Key.Back)); assertFalse(keys.onUp(Key.Back))
    }

    @Test fun aHeldKeyChangesTheChannelOnce() {
        for (repeat in 0..5) assertTrue("repeats go nowhere else either", down(Key.DirectionUp, repeat))
        assertEquals(listOf(NEXT), done)
        assertTrue(keys.onUp(Key.DirectionUp))
        assertTrue(down(Key.DirectionUp))
        assertEquals("the next press is a new one", listOf(NEXT, NEXT), done)
    }

    @Test fun theReleaseOfTheOkThatShowedTheBarPressesNothing() {
        assertTrue(down(Key.DirectionCenter))
        assertEquals(listOf(SHOW_BAR), done)
        assertTrue(keys.onUp(Key.DirectionCenter))
        assertFalse("the next OK is for the control", down(Key.DirectionCenter, barShown = true))
        assertFalse(keys.onUp(Key.DirectionCenter))
        assertEquals(listOf(SHOW_BAR), done)
    }

    @Test fun anOkHeldOnReloadStillPressesReload() {
        // Reload takes the first press itself; only the repeats come through to the player.
        assertTrue(down(Key.DirectionCenter, repeat = 1))
        assertEquals(emptyList<PlayerAction>(), done)
        assertFalse("its release belongs to Reload", keys.onUp(Key.DirectionCenter))
    }
}
