package io.github.rhan1.antenna.probe

import android.os.Build
import android.os.Bundle
import android.speech.SpeechRecognizer
import android.util.Log
import android.view.WindowManager
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.rhan1.antenna.core.BatmanLayout
import io.github.rhan1.antenna.player.DecoderBudgets
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.roundToInt

/**
 * No-UI probe: reads the decoder limits and the wall grid for this device's full screen. Launches no activity,
 * so it can run on a real device (`am instrument -w -e class ...DecoderBudgetProbe`) without touching its screen.
 */
@RunWith(AndroidJUnit4::class)
class DecoderBudgetProbe {
    @Test fun reportDecoderBudget() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        val bounds = context.getSystemService(WindowManager::class.java).maximumWindowMetrics.bounds
        val density = context.resources.displayMetrics.density
        val grid = BatmanLayout.wallGrid(bounds.width() / density.toDouble(), bounds.height() / density.toDouble(), BatmanLayout.WALL_TILES)
        val tileWidth = (bounds.width() / grid.columns.toDouble()).roundToInt()
        val tileHeight = (bounds.height() / grid.rows.toDouble()).roundToInt()
        val budget = DecoderBudgets.measure(tileWidth, tileHeight)
        val tiles = minOf(grid.tiles.size, budget.budget)
        val lines = listOf(
            "screen=${bounds.width()}x${bounds.height()}px density=$density grid=${grid.columns}x${grid.rows} fits=${grid.tiles.size} tilePx=${tileWidth}x$tileHeight",
            "avc=${budget.avc?.name} maxInstances=${budget.avc?.maxInstances} perfPoints=${budget.avc?.performancePoints}",
            "hevc=${budget.hevc?.name} maxInstances=${budget.hevc?.maxInstances} perfPoints=${budget.hevc?.performancePoints}",
            "instanceLimit=${budget.instanceLimit} performanceLimit=${budget.performanceLimit} budget=${budget.budget} reason=${budget.reason}",
            "speech recognitionAvailable=${SpeechRecognizer.isRecognitionAvailable(context)} onDeviceAvailable=${if (Build.VERSION.SDK_INT >= 31) SpeechRecognizer.isOnDeviceRecognitionAvailable(context) else "n/a (API ${Build.VERSION.SDK_INT})"} sdk=${Build.VERSION.SDK_INT} model=${Build.MODEL}",
            "speechModels ${speechModels(instrumentation, context)}",
            "chosenTiles=$tiles reason=${if (tiles == grid.tiles.size) "layout fits ${grid.tiles.size} (decoder budget ${budget.budget})" else "decoder budget ${budget.budget} < layout ${grid.tiles.size}"}",
        )
        lines.forEach { Log.i("ANTENNA_PROBE", it) }
        instrumentation.sendStatus(0, Bundle().apply { lines.forEachIndexed { i, line -> putString("probe$i", line) } })
        assertTrue(tiles >= 1)
    }

    /** Installed and supported on-device speech languages (API 33+). Asks the recognizer service; downloads nothing. */
    private fun speechModels(instrumentation: android.app.Instrumentation, context: android.content.Context): String {
        if (Build.VERSION.SDK_INT < 33 || !SpeechRecognizer.isOnDeviceRecognitionAvailable(context)) return "unavailable"
        val done = java.util.concurrent.CountDownLatch(1)
        var result = "no answer within 20 s"
        var recognizer: SpeechRecognizer? = null
        instrumentation.runOnMainSync {
            val sr = SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
            val query = android.content.Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                .putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, "en-US")
            sr.checkRecognitionSupport(query, { it.run() }, object : android.speech.RecognitionSupportCallback {
                override fun onSupportResult(support: android.speech.RecognitionSupport) {
                    result = "installed=${support.installedOnDeviceLanguages} pending=${support.pendingOnDeviceLanguages} supported=${support.supportedOnDeviceLanguages}"
                    done.countDown()
                }
                override fun onError(error: Int) { result = "error=$error"; done.countDown() }
            })
        }
        done.await(20, java.util.concurrent.TimeUnit.SECONDS)
        instrumentation.runOnMainSync { recognizer?.destroy() }
        return result
    }
}
