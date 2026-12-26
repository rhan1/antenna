package io.github.rhan1.antenna.ui.design

import androidx.compose.ui.input.key.Key
import org.junit.Assert.*
import org.junit.Test

class WallKeysTest {
    private fun step(key: Key, tile: Int, columns: Int = 4, tiles: Int = 16, large: Boolean = false) = wallArrow(key, tile, columns, tiles, large)

    @Test fun okGivesTheSoundThenTheLargePictureThenTheWall() {
        assertEquals(WallOk.SOUND, wallOk(heard = false, large = false))
        assertEquals(WallOk.LARGE, wallOk(heard = true, large = false))
        assertEquals(WallOk.WALL, wallOk(heard = true, large = true))
        assertEquals("also when its sound was taken away", WallOk.WALL, wallOk(heard = false, large = true))
    }

    @Test fun arrowsGoToTheNeighborTile() {
        assertEquals(1, step(Key.DirectionUp, 5))
        assertEquals(9, step(Key.DirectionDown, 5))
        assertEquals(4, step(Key.DirectionLeft, 5))
        assertEquals(6, step(Key.DirectionRight, 5))
    }

    @Test fun theTopRowLeadsToTheButtonsAndTheOtherEdgesStay() {
        for (tile in 0..3) assertEquals(WALL_BUTTONS, step(Key.DirectionUp, tile))
        for (tile in 12..15) assertEquals(tile, step(Key.DirectionDown, tile))
        for (tile in listOf(0, 4, 8, 12)) assertEquals("no jump to the row above", tile, step(Key.DirectionLeft, tile))
        for (tile in listOf(3, 7, 11, 15)) assertEquals("no jump to the row below", tile, step(Key.DirectionRight, tile))
    }

    @Test fun everyStepStaysOnSmallerWalls() {
        for ((columns, rows) in listOf(4 to 3, 3 to 3, 3 to 2, 2 to 2, 2 to 1, 1 to 1)) for (tile in 0 until columns * rows)
            for (key in listOf(Key.DirectionUp, Key.DirectionDown, Key.DirectionLeft, Key.DirectionRight))
                assertTrue("$columns x $rows, tile $tile", step(key, tile, columns, columns * rows)!! in WALL_BUTTONS until columns * rows)
    }

    @Test fun theLargePictureIsAloneBelowTheButtons() {
        assertEquals(WALL_BUTTONS, step(Key.DirectionUp, 9, large = true))
        for (key in listOf(Key.DirectionDown, Key.DirectionLeft, Key.DirectionRight)) assertEquals(9, step(key, 9, large = true))
    }

    @Test fun otherKeysAreNotTheWalls() {
        for (key in listOf(Key.DirectionCenter, Key.Back, Key.VolumeUp)) assertNull(step(key, 5))
    }

    @Test fun theKeysStartOnTheHeardTileAndComeBackToTheirOwn() {
        assertEquals(0, wallStart(last = null, heard = null, tiles = 16))
        assertEquals(6, wallStart(last = null, heard = 6, tiles = 16))
        assertEquals(2, wallStart(last = 2, heard = 6, tiles = 16))
        assertEquals("a smaller grid", 11, wallStart(last = 15, heard = null, tiles = 12))
        assertEquals("no tiles yet", 0, wallStart(last = 3, heard = null, tiles = 0))
    }
}
