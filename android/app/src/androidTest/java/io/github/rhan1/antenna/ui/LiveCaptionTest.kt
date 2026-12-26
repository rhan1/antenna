package io.github.rhan1.antenna.ui

import android.util.Log
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import android.speech.SpeechRecognizer
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** The audible tile without broadcast captions gets on-device live captions (muted run: the audio tap is before volume). */
@RunWith(AndroidJUnit4::class)
class LiveCaptionTest {
    @get:Rule val compose = mutedComposeRule()

    private fun text(tag: String) = compose.onAllNodesWithTag(tag).fetchSemanticsNodes().firstOrNull()
        ?.config?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()

    @Test fun audibleTileGetsOnDeviceCaptions() {
        assumeTrue("no on-device recognizer", SpeechRecognizer.isOnDeviceRecognitionAvailable(compose.activity))
        compose.waitUntil(60_000) { compose.onAllNodesWithTag("bat-button").fetchSemanticsNodes().isNotEmpty() }
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        compose.waitUntil(420_000) { compose.runOnUiThread { model.repository.ready.value } }
        val captions = compose.runOnUiThread { model.prefs.batmanCaptions.also { model.prefs.batmanCaptions = true } }
        val overrides = compose.runOnUiThread { model.prefs.batmanOverrides.also { model.prefs.batmanOverrides = emptyMap() } }
        try {
            compose.onNodeWithTag("bat-button").performClick()
            compose.waitUntil(90_000) { text("batman-wall").isNotEmpty() }
            tick(45)
            // A tile whose channel sends its own captions is rightly not transcribed, so try each tile in turn.
            var line = ""
            for (tile in 0 until 3) {
                if (text("batman-tile-$tile") != "Playing") continue
                shell("logcat -c")
                compose.onNodeWithTag("batman-tile-$tile").performTouchInput { click() }
                compose.mainClock.advanceTimeBy(350)
                tick(20)
                if ("transcribe tile=$tile" !in shell(LOG)) { Log.i("ANTENNA_TEST", "live_caption tile=$tile not transcribed (own captions or not playing)"); continue }
                for (step in 0 until 20) {
                    tick(3)
                    line = shell(LOG).lines().lastOrNull { "live caption shown" in it || "using=none" in it || "transcription unavailable" in it || "stopped after repeated" in it }.orEmpty()
                    if (line.isNotEmpty()) break
                }
                Log.i("ANTENNA_TEST", "live_caption tile=$tile result=${line.substringAfter(": ")}")
                if ("live caption shown" in line) break
            }
            assumeTrue("no on-device speech model installed", "installed=[]" !in line)
            assertTrue("no tile got live captions; last: $line", "live caption shown" in line)
        } finally {
            compose.runOnUiThread { model.prefs.batmanCaptions = captions; model.prefs.batmanOverrides = overrides }
        }
    }

    private fun shell(command: String) = android.os.ParcelFileDescriptor.AutoCloseInputStream(
        androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)).use { String(it.readBytes()) }

    /** The wall's timers run on the test's virtual clock: move it along with real time. */
    private fun tick(seconds: Int) = repeat(seconds) { Thread.sleep(1_000); compose.mainClock.advanceTimeBy(1_000) }

    private companion object { const val LOG = "logcat -d -s ANTENNA_BATMAN:I ANTENNA:I" }
}
