package io.github.rhan1.antenna.ui

import android.graphics.Bitmap
import android.util.Log
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import androidx.core.view.children
import androidx.compose.ui.test.*
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.rhan1.antenna.player.DecoderBudgets
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.math.abs

/** The real wall's tile bounds for 16, 15 and 10 possible tiles: complete grids that fill the screen. Layout only; nothing has to play. */
@RunWith(AndroidJUnit4::class)
class BatmanGridTest {
    @get:Rule val compose = mutedComposeRule()

    @After fun restore() { DecoderBudgets.budgetForTest = null }

    private fun check(budget: Int, columns: Int, rows: Int) {
        DecoderBudgets.budgetForTest = budget
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("bat-button").performClick()
        val count = columns * rows
        compose.waitUntil(30_000) { compose.onAllNodesWithTag("batman-tile-${count - 1}").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithTag("batman-tile-$count").assertCountEquals(0)
        val wall = compose.onNodeWithTag("batman-wall").fetchSemanticsNode().boundsInRoot
        val tiles = (0 until count).map { compose.onNodeWithTag("batman-tile-$it").fetchSemanticsNode().boundsInRoot }
        assertEquals("every row is full", List(rows) { columns }, tiles.groupBy { it.top }.toSortedMap().values.map { it.size })
        tiles.forEachIndexed { i, tile ->
            assertTrue("tile $i $tile in $wall", abs(tile.width - wall.width / columns) <= 2f && abs(tile.height - wall.height / rows) <= 2f)
        }
        assertEquals(wall.right, tiles.last().right, 1f)
        assertEquals(wall.bottom, tiles.last().bottom, 1f)
        // The picture itself, not only its box: a wider one would cover part of its neighbor.
        fun pictures(view: View): List<View> = if (view is SurfaceView) listOf(view) else (view as? ViewGroup)?.children?.flatMap(::pictures)?.toList().orEmpty()
        compose.waitUntil(30_000) { compose.runOnUiThread { pictures(compose.activity.window.decorView).count { it.width > 0 } == count } }
        Thread.sleep(8_000) // a channel's own shape arrives with its first picture
        val shown = compose.runOnUiThread { pictures(compose.activity.window.decorView).map { it.width to it.height } }
        shown.forEach { (w, h) -> assertTrue("picture $w x $h in tile ${tiles[0]}", abs(w - wall.width / columns) <= 2f && abs(h - wall.height / rows) <= 2f) }
        Log.i("ANTENNA_TEST", "batman_grid budget=$budget grid=${columns}x$rows wall=${wall.width.toInt()}x${wall.height.toInt()} tile=${tiles[0].width.toInt()}x${tiles[0].height.toInt()}")
        if (budget == 16 && InstrumentationRegistry.getArguments().getString("captureGrid") != null) {
            Thread.sleep(12_000)
            val shot = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
            File(compose.activity.getExternalFilesDir(null)!!, "tablet-batman-4x4.png").outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitUntil(30_000) { compose.onAllNodesWithTag("batman-wall").fetchSemanticsNodes().isEmpty() }
    }

    @Test fun sixteenIsFourByFour() = check(16, 4, 4)
    @Test fun fifteenIsFourByThree() = check(15, 4, 3)
    @Test fun tenIsThreeByThree() = check(10, 3, 3)
}
