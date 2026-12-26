package io.github.rhan1.antenna.ui.design

import androidx.compose.ui.input.key.Key
import io.github.rhan1.antenna.data.FilterOption
import io.github.rhan1.antenna.ui.design.GuideFocus.Clear
import io.github.rhan1.antenna.ui.design.GuideFocus.Reload
import io.github.rhan1.antenna.ui.design.GuideFocus.Row
import org.junit.Assert.*
import org.junit.Test

class GuideFocusTest {
    private fun GuideFocus.show(vararg rows: String, empty: Boolean = false, playing: String? = null, reload: Boolean = false, filter: Any? = null) =
        next(rows.toList(), empty, playing, reload, filter)

    /** The keys are on [spot] because the user put them there. */
    private fun on(spot: GuideFocus.Spot?, vararg rows: String) = GuideFocus().apply {
        next(rows.toList(), false, null, false); key(); took(spot)
    }

    @Test fun untilTheFirstKeyTheFocusFollowsThePlayingRow() {
        val focus = GuideFocus()
        assertNull("no rows yet", focus.show(playing = "b"))
        assertEquals("the playing channel is not known yet", Row("a"), focus.show("a", "b"))
        focus.took(Row("a"))
        assertEquals(Row("b"), focus.show("a", "b", playing = "b"))
        assertTrue(focus.moving)
        focus.took(Row("b"))
        assertFalse(focus.moving)
        assertEquals("another order", Row("b"), focus.show("b", "c", "a", playing = "b"))
        assertFalse("it is there already", focus.moving)
        assertEquals("not in the list", Row("c"), focus.show("c", "a", playing = "b"))
        assertEquals(Clear, focus.show(empty = true, playing = "b"))
    }

    @Test fun whatAndroidFocusesByItselfAtTheStartDoesNotCount() {
        val focus = GuideFocus()
        focus.took(null)
        assertEquals(Row("b"), focus.show("a", "b", playing = "b"))
        focus.took(null)
        assertEquals(Row("b"), focus.at)
        assertTrue(focus.moving)
    }

    @Test fun afterTheFirstKeyTheRowKeepsTheFocus() {
        val focus = on(Row("c"), "a", "b", "c")
        assertEquals("another channel plays", Row("c"), focus.show("a", "b", "c", playing = "a"))
        assertEquals("a favorite goes to the top", Row("c"), focus.show("c", "a", "b", playing = "a"))
        assertFalse(focus.moving)
    }

    @Test fun aRowThatGoesByItselfGivesTheFocusToTheOneInItsPlace() {
        val focus = on(Row("c"), "a", "b", "c", "d")
        assertEquals("a dead channel is hidden", Row("d"), focus.show("a", "b", "d", playing = "a"))
        focus.took(Row("d"))
        assertEquals("the last row", Row("b"), focus.show("a", "b", playing = "a"))
    }

    @Test fun aRowTakenAwayByAFilterGivesTheFocusToTheFirstRow() {
        val focus = on(Row("c"), "a", "b", "c")
        assertEquals(Row("a"), focus.show("a", "b", playing = "b", filter = "news"))
        focus.took(null) // Android's own choice, before the first row has it
        assertTrue(focus.moving)
        assertEquals("the rows change again on the way", Row("b"), focus.show("b", playing = "b", filter = "news"))
        focus.took(Row("b"))
        assertFalse(focus.moving)
    }

    @Test fun anEmptyListGivesTheFocusToClearFiltersAndBack() {
        val focus = on(Row("c"), "a", "c")
        assertEquals(Clear, focus.show(empty = true, playing = "a"))
        focus.took(Clear); focus.key()
        assertEquals("still empty", Clear, focus.show(empty = true, playing = "b"))
        assertFalse(focus.moving)
        assertEquals("the first row, not the playing one", Row("a"), focus.show("a", "b", playing = "b"))
    }

    @Test fun rowsStillBeingComputedDoNotLoseTheFocus() {
        val focus = on(Clear)
        assertNull(focus.show())
        focus.took(null) // the button is gone, Android chose another control
        assertEquals(Row("a"), focus.show("a", "b"))
        val row = on(Row("b"), "a", "b")
        assertNull(row.show())
        row.took(null)
        assertEquals("the same row is back", Row("b"), row.show("a", "b"))
        assertTrue(row.moving)
    }

    @Test fun aFilterButtonKeepsTheFocus() {
        val focus = on(null, "a", "b")
        assertNull(focus.show("b", playing = "b"))
        assertNull(focus.show(empty = true))
        assertNull(focus.show("a", "b", playing = "b"))
        assertFalse(focus.moving)
    }

    @Test fun aKeyOnTheWayEndsTheMove() {
        val focus = on(Row("c"), "a", "c")
        focus.show("a")
        focus.took(null)
        focus.key()
        assertNull("the user is on the control Android chose", focus.at)
        assertFalse(focus.moving)
        assertNull(focus.show("a", "b"))
    }

    @Test fun reloadGivesTheFocusToThePlayingRowWhenItIsGone() {
        val focus = on(Reload, "a", "b")
        assertNull(focus.show("a", "b", playing = "b", reload = true))
        assertEquals(Row("b"), focus.show("a", "b", playing = "b"))
        assertEquals("the playing channel is filtered out", Row("a"), on(Reload, "a").show("a", playing = "b"))
    }

    @Test fun leftAndRightMoveTheStripByOneSlotWithinItsLimits() {
        // As the guide's scroll state applies it: a positive delta goes back in time.
        fun press(offset: Float, key: Key) = guideOffset(offset - stripDelta(key, 100f)!!, 100f, 625)
        assertEquals(100f, press(0f, Key.DirectionRight), 0f)
        assertEquals(0f, press(100f, Key.DirectionLeft), 0f)
        assertEquals("already at the start", 0f, press(0f, Key.DirectionLeft), 0f)
        assertEquals("already at the end", 1775f, press(1775f, Key.DirectionRight), 0f)
        for (key in listOf(Key.DirectionUp, Key.DirectionDown, Key.DirectionCenter, Key.Back)) assertNull(stripDelta(key, 100f))
    }

    @Test fun aMenuStartsOnItsSelectedEntry() {
        val options = listOf("deu", "eng", "spa").map { FilterOption(it, it, 1) }
        assertEquals("nothing selected: the entry for all", 0, menuStart(options, null))
        assertEquals(1, menuStart(options, "deu"))
        assertEquals(3, menuStart(options, "spa"))
        assertEquals("the selected entry has no channel now", 0, menuStart(options, "ita"))
    }
}
