package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

class BatmanLayoutTest {
    @Test fun budgetKeepsTilesLargeAndCoversScreen() {
        for ((budget, columns, rows) in listOf(Triple(16, 4, 4), Triple(12, 4, 3), Triple(9, 3, 3), Triple(1, 1, 1))) {
            val grid = BatmanLayout.gridForBudget(1691.43, 1056.0, budget)
            assertEquals(columns, grid.columns)
            assertEquals(rows, grid.rows)
            assertTrue(BatmanLayout.coversExactly(grid.tiles, 1691.43, 1056.0))
        }
    }
    @Test fun tabletGridChosenInDpLaidOutInPixels() {
        // 2960x1848 px at 1.75x: the grid is chosen in dp like the Mac (points), the tiles are placed in whole pixels.
        val grid = BatmanLayout.grid(2960 / 1.75, 1848 / 1.75)
        assertEquals(4, grid.columns); assertEquals(4, grid.rows)
        val pixels = BatmanLayout.tileRects(grid.columns, grid.rows, 2960.0, 1848.0)
        assertEquals(16, pixels.size)
        assertTrue(BatmanLayout.coversExactly(pixels, 2960.0, 1848.0))
        pixels.forEach { assertEquals(740.0, it.width, 0.0); assertEquals(462.0, it.height, 0.0) }
    }

    @Test fun grids() {
        val cases = listOf(doubleArrayOf(1800.0, 1169.0, 4.0, 5.0), doubleArrayOf(2220.0, 1386.0, 5.0, 5.0), doubleArrayOf(1512.0, 982.0, 3.0, 3.0), doubleArrayOf(3840.0, 2160.0, 5.0, 5.0))
        for ((w, h, columns, rows) in cases) {
            val grid = BatmanLayout.grid(w, h)
            assertEquals(columns.toInt(), grid.columns); assertEquals(rows.toInt(), grid.rows)
            assertEquals((columns * rows).toInt(), grid.tiles.size)
            assertEquals((w / columns) / (h / rows), grid.tileAspect, 1e-12)
            grid.tiles.forEach { assertEquals(w / columns, it.width, 1.0); assertEquals(h / rows, it.height, 1.0) }
            assertTrue(BatmanLayout.coversExactly(grid.tiles, w, h))
        }
        assertEquals(25, BatmanLayout.grid(7680.0, 4320.0).tiles.size)
        assertEquals(2, BatmanLayout.grid(600.0, 400.0).columns)
    }
    @Test fun gappedLayoutFailsUnionCheck() {
        val tiles = BatmanLayout.grid(1800.0, 1169.0).tiles
        fun covers(t: List<BatmanRect>) = BatmanLayout.coversExactly(t, 1800.0, 1169.0)
        assertTrue(covers(tiles))
        val gap = tiles.toMutableList(); gap[gap.lastIndex] = gap.last().copy(width = gap.last().width - 1); assertFalse(covers(gap))
        val overlap = tiles.toMutableList(); overlap[1] = overlap[1].copy(x = overlap[1].x - 1); assertFalse(covers(overlap))
        val outside = tiles.toMutableList(); outside[0] = outside[0].copy(x = -1.0); assertFalse(covers(outside))
    }
}
