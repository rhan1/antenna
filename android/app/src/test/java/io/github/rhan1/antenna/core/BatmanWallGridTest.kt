package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.player.DecoderBudgets
import io.github.rhan1.antenna.player.TilePlaybackCaps
import org.junit.Assert.*
import org.junit.Test

/** The tablet wall: 4 x 4, full rows only, one step down at a time. */
class BatmanWallGridTest {
    private val width = 2960 / 2.0 // 2960 x 1848 px at 320 dpi
    private val height = 1848 / 2.0
    private fun size(limit: Int) = BatmanLayout.wallGrid(width, height, limit).let { it.columns to it.rows }

    @Test fun tabletShowsFourByFour() {
        for (density in listOf(1.75, 2.0)) {
            val grid = BatmanLayout.wallGrid(2960 / density, 1848 / density, 16)
            assertEquals("density $density", 4 to 4, grid.columns to grid.rows)
        }
        val pixels = BatmanLayout.tileRects(4, 4, 2960.0, 1848.0)
        pixels.forEach { assertEquals(740.0, it.width, 0.0); assertEquals(462.0, it.height, 0.0) }
        assertEquals("more decoders never mean more than 16 tiles", 4 to 4, size(25))
    }

    @Test fun fewerTilesDropToTheNextCompleteGrid() {
        val expected = mapOf(16 to (4 to 4), 15 to (4 to 3), 12 to (4 to 3), 11 to (3 to 3), 10 to (3 to 3), 9 to (3 to 3),
            8 to (3 to 2), 6 to (3 to 2), 5 to (2 to 2), 4 to (2 to 2), 3 to (2 to 1), 1 to (1 to 1))
        for ((limit, grid) in expected) assertEquals("limit $limit", grid, size(limit))
    }

    @Test fun everyRowIsFullOnEveryScreen() {
        for ((w, h) in listOf(width to height, 1691.43 to 1056.0, height to width, 1280.0 to 800.0, 900.0 to 400.0)) for (limit in 1..25) {
            val grid = BatmanLayout.wallGrid(w, h, limit)
            assertTrue(grid.tiles.size in 1..limit)
            assertEquals(grid.columns * grid.rows, grid.tiles.size)
            assertTrue("$w x $h limit $limit", BatmanLayout.coversExactly(grid.tiles, w, h))
        }
        assertTrue(BatmanLayout.wallGrid(width, height, 0).tiles.isEmpty())
    }

    /** Pixels and density of tablets, foldables and phones, both ways up: every column and row is the same size, to the one pixel that does not divide. */
    @Test fun tilesAreEvenOnEveryScreen() {
        val screens = listOf(2960 to 1848, 2800 to 1752, 2560 to 1600, 2304 to 1440, 2000 to 1200, 1920 to 1080, 1340 to 800, 1280 to 800,
            2208 to 1768, 2176 to 1812, 3120 to 1440, 2400 to 1080, 2424 to 1080, 3840 to 2160)
        for ((long, short) in screens) for ((w, h) in listOf(long to short, short to long)) for (density in listOf(1.0, 1.5, 2.0, 2.625, 3.5)) for (limit in 1..16) {
            val grid = BatmanLayout.wallGrid(w / density, h / density, limit)
            val tiles = BatmanLayout.tileRects(grid.columns, grid.rows, w.toDouble(), h.toDouble())
            val name = "$w x $h at $density, $limit tiles"
            assertTrue(name, BatmanLayout.coversExactly(tiles, w.toDouble(), h.toDouble()))
            assertTrue(name, tiles.maxOf { it.width } - tiles.minOf { it.width } <= 1.0)
            assertTrue(name, tiles.maxOf { it.height } - tiles.minOf { it.height } <= 1.0)
        }
    }

    @Test fun sixteenDecodersAllPlayTiles() {
        assertEquals(16, DecoderBudgets.instanceLimit(16)) // no spare when it is all that stands between 15 and 16
        assertEquals(16, DecoderBudgets.instanceLimit(17))
        assertEquals(14, DecoderBudgets.instanceLimit(15))
        assertEquals(3, DecoderBudgets.instanceLimit(4))
        assertEquals(1, DecoderBudgets.instanceLimit(1))
    }

    @Test fun tileAsksForTheSmallestPictureThatCoversIt() {
        val caps = TilePlaybackCaps().apply { setTileSize(740, 462) }
        // A 16:9 picture that fills 740 x 462 is 822 x 462: 854 x 480 qualifies, 768 x 432 would be stretched.
        assertEquals(822, caps.viewportWidth); assertEquals(462, caps.viewportHeight)
        assertEquals("the size itself must not rule out the next picture up", Int.MAX_VALUE, caps.maxHeight)
        caps.setTileSize(986, 462)
        assertEquals(986, caps.viewportWidth); assertEquals(555, caps.viewportHeight)
        caps.limitDecoder(479); assertEquals(479, caps.maxHeight)
    }

    private fun next(policy: BatmanWallPolicy, usable: Int, playing: Int, now: Long = 0) =
        policy.nextLimit(usable, playing, now) { BatmanLayout.wallGrid(width, height, it).tiles.size }

    @Test fun deadTilesWithoutReplacementStepDownButNeverBelowWhatPlays() {
        val policy = BatmanWallPolicy(16)
        assertNull(next(policy, usable = 16, playing = 16))
        assertEquals(12, next(policy, usable = 15, playing = 15))
        assertEquals(9, next(policy, usable = 10, playing = 10))
        assertNull("still loading: wait until the smaller grid would be full", next(policy, usable = 15, playing = 11))
        assertNull("no network: nothing plays, so nothing shrinks", next(policy, usable = 0, playing = 0))
    }

    @Test fun repeatedStallsOnSixteenTilesStepDownOnce() {
        val policy = BatmanWallPolicy(16)
        for (round in 0 until 3) for (tile in 0 until 3) policy.noteStall(tile, round * 10_000L)
        assertNull("three busy tiles are the governor's job", next(policy, 16, 13, 20_000))
        for (round in 0 until 3) policy.noteStall(3, round * 10_000L)
        assertEquals(12, next(policy, 16, 12, 20_000))
        assertNull("old stalls are forgotten", next(policy, 16, 16, 90_000))
        val twelve = BatmanWallPolicy(12)
        for (round in 0 until 5) for (tile in 0 until 12) twelve.noteStall(tile, round * 1_000L)
        assertNull("stalls only take 16 down to 12", next(twelve, 12, 6, 5_000))
    }

    @Test fun aTileThatCannotStartAnythingMeansTooManyDecoders() {
        val policy = BatmanWallPolicy(16)
        repeat(2) { policy.noteFailure(15) }
        assertNull(next(policy, 16, 15))
        policy.notePlaying(15); policy.noteFailure(15)
        assertNull("playing in between starts the count again", next(policy, 16, 15))
        repeat(2) { policy.noteFailure(15) }
        assertNull("an outage is not a decoder limit", next(policy, 16, 4))
        assertEquals(12, next(policy, 16, 15))
    }
}
