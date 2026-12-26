package io.github.rhan1.antenna.batman

import io.github.rhan1.antenna.core.BatmanLayout
import io.github.rhan1.antenna.core.BatmanRect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class BatmanLayoutTest {
    @Test fun macReferenceGridsCoverExactlyAndKeepAspectCloseTo16By9() {
        data class Case(val width: Double, val height: Double, val columns: Int, val rows: Int)
        val cases = listOf(
            Case(1800.0, 1169.0, 4, 5),
            Case(2220.0, 1386.0, 5, 5),
            Case(1512.0, 982.0, 3, 3),
            Case(3840.0, 2160.0, 5, 5),
        )
        for (c in cases) {
            val grid = BatmanLayout.grid(c.width, c.height)
            assertEquals("columns for ${c.width}x${c.height}", c.columns, grid.columns)
            assertEquals("rows for ${c.width}x${c.height}", c.rows, grid.rows)
            assertEquals(c.columns * c.rows, grid.tiles.size)
            assertEquals((c.width / c.columns) / (c.height / c.rows), grid.tileAspect, 1e-12)
            assertTrue(
                "aspect ${grid.tileAspect} should be close to 16:9 for ${c.width}x${c.height}",
                abs(grid.tileAspect / BatmanLayout.TARGET_ASPECT - 1.0) < 0.15,
            )
            for (tile in grid.tiles) {
                assertEquals(c.width / c.columns, tile.width, 1.0)
                assertEquals(c.height / c.rows, tile.height, 1.0)
            }
            assertTrue("tiles must cover ${c.width}x${c.height} exactly", BatmanLayout.coversExactly(grid.tiles, c.width, c.height))
        }

        val wall8k = BatmanLayout.grid(7680.0, 4320.0)
        assertEquals(BatmanLayout.MAX_TILES, wall8k.tiles.size)
        assertTrue(BatmanLayout.coversExactly(wall8k.tiles, 7680.0, 4320.0))

        val narrow = BatmanLayout.grid(600.0, 400.0)
        assertEquals(2, narrow.columns)
        assertTrue(BatmanLayout.coversExactly(narrow.tiles, 600.0, 400.0))
    }

    @Test fun tablet2960x1848At280DpiCoversScreenExactlyWithAspectCloseTo16By9() {
        val pixelWidth = 2960.0
        val pixelHeight = 1848.0
        val density = 280.0 / 160.0 // 1.75x
        val widthDp = pixelWidth / density
        val heightDp = pixelHeight / density

        val grid = BatmanLayout.grid(widthDp, heightDp)
        assertEquals(4, grid.columns)
        assertEquals(4, grid.rows)
        assertEquals(16, grid.tiles.size)
        assertEquals((pixelWidth / 4.0) / (pixelHeight / 4.0), grid.tileAspect, 1e-12)
        assertTrue(
            "tablet tile aspect ${grid.tileAspect} should be close to 16:9",
            abs(grid.tileAspect / BatmanLayout.TARGET_ASPECT - 1.0) < 0.10,
        )

        val pixelTiles = BatmanLayout.tileRects(grid.columns, grid.rows, pixelWidth, pixelHeight)
        assertEquals(16, pixelTiles.size)
        assertTrue(BatmanLayout.coversExactly(pixelTiles, pixelWidth, pixelHeight))
        for (tile in pixelTiles) {
            assertEquals(740.0, tile.width, 0.0)
            assertEquals(462.0, tile.height, 0.0)
            assertTrue(abs((tile.width / tile.height) / BatmanLayout.TARGET_ASPECT - 1.0) < 0.10)
        }
    }

    @Test fun sharedFixtureLayoutCasesMatchAndroidLayout() {
        val fixture = loadBatmanFixture()
        assertTrue("fixture should contain layout cases", fixture.layoutCases.isNotEmpty())
        for (c in fixture.layoutCases) {
            val label = c.name ?: "${c.width}x${c.height}"
            val grid = BatmanLayout.grid(c.width, c.height)
            assertEquals("columns for $label", c.columns, grid.columns)
            assertEquals("rows for $label", c.rows, grid.rows)
            assertEquals("tile count for $label", c.columns * c.rows, grid.tiles.size)
            assertTrue(
                "aspect ${grid.tileAspect} should be close to 16:9 for $label",
                abs(grid.tileAspect / BatmanLayout.TARGET_ASPECT - 1.0) < 0.15,
            )
            if (c.pixelWidth != null && c.pixelHeight != null) {
                val pixelW = c.pixelWidth.toDouble()
                val pixelH = c.pixelHeight.toDouble()
                val pixelTiles = BatmanLayout.tileRects(grid.columns, grid.rows, pixelW, pixelH)
                assertTrue("pixel tiles must cover $label exactly", BatmanLayout.coversExactly(pixelTiles, pixelW, pixelH))
            } else {
                assertTrue("tiles must cover $label exactly", BatmanLayout.coversExactly(grid.tiles, c.width, c.height))
            }
        }
    }

    @Test fun gappedOverlappingAndOutOfBoundsLayoutsFailCoversExactly() {
        val width = 1800.0
        val height = 1169.0
        val tiles = BatmanLayout.grid(width, height).tiles
        assertTrue(BatmanLayout.coversExactly(tiles, width, height))

        val gap = tiles.toMutableList()
        gap[gap.lastIndex] = gap.last().copy(width = gap.last().width - 1.0)
        assertFalse(BatmanLayout.coversExactly(gap, width, height))

        val overlap = tiles.toMutableList()
        overlap[1] = overlap[1].copy(x = overlap[1].x - 1.0)
        assertFalse(BatmanLayout.coversExactly(overlap, width, height))

        val outside = tiles.toMutableList()
        outside[0] = outside[0].copy(x = -1.0)
        assertFalse(BatmanLayout.coversExactly(outside, width, height))

        assertTrue(BatmanLayout.grid(0.0, 1000.0).tiles.isEmpty())
        assertTrue(BatmanLayout.grid(1000.0, -1.0).tiles.isEmpty())
        assertTrue(BatmanLayout.grid(Double.NaN, 1000.0).tiles.isEmpty())
        assertFalse(BatmanLayout.coversExactly(listOf(BatmanRect(0.0, 0.0, 10.0, 10.0)), -10.0, 10.0))
    }

    @Test fun budgetClampedTabletGridPreservesOrientationAndExactCoverage() {
        val pixelWidth = 2960.0
        val pixelHeight = 1848.0
        val widthDp = pixelWidth / 1.75
        val heightDp = pixelHeight / 1.75

        val full = BatmanLayout.gridForBudget(widthDp, heightDp, 16)
        assertEquals(4, full.columns)
        assertEquals(4, full.rows)

        val twelve = BatmanLayout.gridForBudget(widthDp, heightDp, 12)
        assertEquals(4, twelve.columns)
        assertEquals(3, twelve.rows)

        val nine = BatmanLayout.gridForBudget(widthDp, heightDp, 9)
        assertEquals(3, nine.columns)
        assertEquals(3, nine.rows)

        val eight = BatmanLayout.gridForBudget(widthDp, heightDp, 8)
        assertEquals(4, eight.columns)
        assertEquals(2, eight.rows)

        val six = BatmanLayout.gridForBudget(widthDp, heightDp, 6)
        assertEquals(3, six.columns)
        assertEquals(2, six.rows)

        val four = BatmanLayout.gridForBudget(widthDp, heightDp, 4)
        assertEquals(2, four.columns)
        assertEquals(2, four.rows)

        val one = BatmanLayout.gridForBudget(widthDp, heightDp, 1)
        assertEquals(1, one.columns)
        assertEquals(1, one.rows)
        assertTrue("one tile must fill the screen", BatmanLayout.coversExactly(one.tiles, widthDp, heightDp))

        for (budget in listOf(16, 12, 9, 8, 6, 4, 1)) {
            val grid = BatmanLayout.gridForBudget(widthDp, heightDp, budget)
            assertTrue(grid.tiles.size <= budget)
            val pixelTiles = BatmanLayout.tileRects(grid.columns, grid.rows, pixelWidth, pixelHeight)
            assertTrue("budget $budget must cover tablet screen exactly", BatmanLayout.coversExactly(pixelTiles, pixelWidth, pixelHeight))
        }

        assertTrue(BatmanLayout.gridForBudget(widthDp, heightDp, 0).tiles.isEmpty())
    }
}
