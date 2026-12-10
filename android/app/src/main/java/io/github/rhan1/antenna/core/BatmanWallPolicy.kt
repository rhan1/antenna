package io.github.rhan1.antenna.core

/**
 * When the running wall drops to a smaller complete grid (one wall's worth of state; the next wall gets a new one).
 * Two reasons: tiles that died and have no replacement left, and a device that cannot keep 16 going.
 */
class BatmanWallPolicy(private val tiles: Int) {
    companion object {
        const val WINDOW_MS = 60_000L
        /** 16 tiles are too many when this many tiles each stalled this often within the window; less is the governor's job. */
        const val STALLED_TILES = 4
        const val STALLS_PER_TILE = 3
        /** One tile failing this many channels in a row while the others play has no decoder, not bad channels. */
        const val FAILURES_PER_TILE = 3
    }
    private val stalls = List(tiles) { ArrayDeque<Long>() }
    private val failures = IntArray(tiles)

    fun noteStall(tile: Int, atMs: Long) { stalls.getOrNull(tile)?.addLast(atMs) }
    fun noteFailure(tile: Int) { if (tile in failures.indices) failures[tile]++ }
    fun notePlaying(tile: Int) { if (tile in failures.indices) failures[tile] = 0 }

    /**
     * The tile count to drop to, or null to stay. [usable] tiles have a channel, [playing] play now;
     * [gridSize] gives the tiles of the largest complete grid within a limit.
     */
    fun nextLimit(usable: Int, playing: Int, nowMs: Long, gridSize: (Int) -> Int): Int? {
        // Wait until the smaller grid would be full of playing tiles: an outage must not shrink the wall.
        if (usable < tiles) return gridSize(usable).takeIf { it in 1..playing }
        if (tiles != BatmanLayout.WALL_TILES) return null
        stalls.forEach { times -> while (times.isNotEmpty() && nowMs - times.first() > WINDOW_MS) times.removeFirst() }
        val next = gridSize(tiles - 1)
        val stalling = stalls.count { it.size >= STALLS_PER_TILE } >= STALLED_TILES
        val noDecoder = failures.any { it >= FAILURES_PER_TILE } && playing >= next
        return next.takeIf { stalling || noDecoder }
    }
}
