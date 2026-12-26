package io.github.rhan1.antenna.ui.design

import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import org.junit.Assert.*
import org.junit.Test

class SheetKeysTest {
    @Test fun theChosenRowHasTheKeysFirstElseTheFirstRow() {
        val rows = listOf("ANY", "US", "UK")
        assertEquals(2, tvRowAfter(rows, "UK", 0))
        assertEquals(0, tvRowAfter(rows, "FR", 0))
        assertEquals(0, tvRowAfter(rows, null, 0))
    }

    @Test fun theKeysFollowTheirRowElseTakeItsPlace() {
        assertEquals("the row moved", 0, tvRowAfter(listOf("c", "a", "b"), "c", 2))
        assertEquals("the row is gone", 1, tvRowAfter(listOf("a", "c", "d"), "b", 1))
        assertEquals("the last row is gone", 1, tvRowAfter(listOf("a", "b"), "c", 2))
        assertNull("no row is left", tvRowAfter(emptyList(), "a", 0))
    }

    @Test fun enterInTheFieldOnlyClosesTheKeyboard() {
        for (key in listOf(Key.DirectionCenter, Key.Enter, Key.NumPadEnter)) {
            val field = TvField().apply { open() }
            assertTrue(field.onSheetKey(key, KeyEventType.KeyDown))
            assertTrue("a held key does not open it again", field.editing)
            assertTrue(field.onSheetKey(key, KeyEventType.KeyUp))
            assertFalse(field.editing)
        }
    }

    @Test fun upStaysInTheFieldAndDownLeavesIt() {
        val field = TvField().apply { open() }
        assertTrue(field.onSheetKey(Key.DirectionUp, KeyEventType.KeyDown))
        assertFalse(field.onSheetKey(Key.DirectionDown, KeyEventType.KeyDown))
        assertFalse(field.onSheetKey(Key.A, KeyEventType.KeyDown))
        assertTrue(field.editing)
    }
}
