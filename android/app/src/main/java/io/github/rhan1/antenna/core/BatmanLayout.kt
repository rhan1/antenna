package io.github.rhan1.antenna.core

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

data class BatmanRect(val x: Double, val y: Double, val width: Double, val height: Double) {
    val maxX get() = x + width
    val maxY get() = y + height
    fun intersection(other: BatmanRect): BatmanRect? {
        val left = max(x, other.x); val top = max(y, other.y)
        val right = min(maxX, other.maxX); val bottom = min(maxY, other.maxY)
        return if (right < left || bottom < top) null else BatmanRect(left, top, right - left, bottom - top)
    }
}
data class BatmanGrid(val columns: Int, val rows: Int, val tiles: List<BatmanRect>, val tileAspect: Double)

object BatmanLayout {
    const val MAX_TILES = 25
    const val MIN_TILE_WIDTH = 400.0
    const val TARGET_ASPECT = 16.0 / 9.0
    /** The tablet wall (owner request 2026-12-10): 4 x 4 whatever the density, with no minimum tile width. */
    const val WALL_TILES = 16
    private const val TABLET_MIN_SIDE = 600.0
    /** Columns to rows. Every grid is complete: fewer tiles mean the next grid down, never a short last row. */
    private val WALL_GRIDS = listOf(4 to 4, 4 to 3, 3 to 3, 3 to 2, 2 to 2, 2 to 1, 1 to 1)

    fun grid(width: Double, height: Double): BatmanGrid {
        if (!width.isFinite() || !height.isFinite() || width <= 0 || height <= 0) return BatmanGrid(2, 1, emptyList(), 0.0)
        val columns = max(2, floor(min(width / MIN_TILE_WIDTH, (Int.MAX_VALUE / 2).toDouble())).toInt())
        val idealRows = height * columns * TARGET_ASPECT / width
        val maxRows = max(1, min(height, (Int.MAX_VALUE / 2).toDouble()).toInt())
        val lower = max(1, min(maxRows, min(floor(idealRows), (Int.MAX_VALUE / 2).toDouble()).toInt()))
        val upper = min(maxRows, lower + 1)
        fun error(c: Int, r: Int) = abs((width / c) / (height / r) / TARGET_ASPECT - 1)
        var c = columns
        var r = if (error(c, lower) <= error(c, upper)) lower else upper
        if (c > MAX_TILES / r) {
            var bestCount = 0; var bestError = Double.POSITIVE_INFINITY
            for (candidateC in 2..MAX_TILES) for (candidateR in 1..MAX_TILES / candidateC) {
                val count = candidateC * candidateR; val candidateError = error(candidateC, candidateR)
                if (count > bestCount || (count == bestCount && (candidateError < bestError || (candidateError == bestError && candidateC > c)))) {
                    c = candidateC; r = candidateR; bestCount = count; bestError = candidateError
                }
            }
        }
        return BatmanGrid(c, r, tileRects(c, r, width, height), (width / c) / (height / r))
    }

    fun gridForBudget(width: Double, height: Double, budget: Int): BatmanGrid {
        val original = grid(width, height)
        if (original.tiles.isEmpty() || budget <= 0) return BatmanGrid(1, 1, emptyList(), 0.0)
        var bestColumns = 1
        var bestRows = 1
        var bestCount = 0
        var bestError = Double.POSITIVE_INFINITY
        var bestOrientation = false
        for (columns in 1..original.columns) for (rows in 1..original.rows) {
            val count = columns * rows
            if (count > budget) continue
            val error = abs((width / columns) / (height / rows) / TARGET_ASPECT - 1)
            // Decision: prefer the screen's grid orientation on count ties, matching the specified 4x3 tablet case.
            val orientation = if (width >= height) columns >= rows else rows >= columns
            if (count > bestCount || (count == bestCount && (orientation && !bestOrientation ||
                    orientation == bestOrientation && (error < bestError || (error == bestError && columns > bestColumns))))) {
                bestColumns = columns; bestRows = rows; bestCount = count; bestError = error; bestOrientation = orientation
            }
        }
        return BatmanGrid(bestColumns, bestRows, tileRects(bestColumns, bestRows, width, height),
            (width / bestColumns) / (height / bestRows))
    }

    /** The Android wall for at most [limit] tiles. A tablet held upright and small screens keep the Mac's rule, which fills every row too. */
    fun wallGrid(width: Double, height: Double, limit: Int): BatmanGrid {
        if (!width.isFinite() || !height.isFinite() || width < height || height < TABLET_MIN_SIDE) return gridForBudget(width, height, min(limit, WALL_TILES))
        val (columns, rows) = WALL_GRIDS.firstOrNull { (c, r) -> c * r <= limit } ?: return BatmanGrid(1, 1, emptyList(), 0.0)
        return BatmanGrid(columns, rows, tileRects(columns, rows, width, height), (width / columns) / (height / rows))
    }

    fun tileRects(columns: Int, rows: Int, width: Double, height: Double): List<BatmanRect> {
        if (columns <= 0 || rows <= 0 || !width.isFinite() || !height.isFinite() || width < 0 || height < 0) return emptyList()
        // Swift rounds half away from zero; edges are nonnegative, so Math.round matches.
        fun edge(i: Int, count: Int, length: Double) = if (i == count) length else Math.round(i * length / count).toDouble()
        return (0 until rows).flatMap { row -> (0 until columns).map { col ->
            val x = edge(col, columns, width); val y = edge(row, rows, height)
            BatmanRect(x, y, edge(col + 1, columns, width) - x, edge(row + 1, rows, height) - y)
        } }
    }

    fun coversExactly(tiles: List<BatmanRect>, width: Double, height: Double): Boolean {
        if (!width.isFinite() || !height.isFinite() || width < 0 || height < 0) return false
        var area = 0.0
        for ((index, tile) in tiles.withIndex()) {
            if (!tile.x.isFinite() || !tile.y.isFinite() || !tile.width.isFinite() || !tile.height.isFinite() || tile.width < 0 || tile.height < 0 || tile.x < 0 || tile.y < 0 || tile.maxX > width || tile.maxY > height) return false
            for (other in tiles.take(index)) {
                val intersection = tile.intersection(other)
                if (intersection != null && intersection.width > 0 && intersection.height > 0) return false
            }
            area += tile.width * tile.height
        }
        return area == width * height
    }
}
