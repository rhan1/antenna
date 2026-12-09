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
            compose.waitUntil(90_000) { text("batman-tile-0") == "Playing" }
            compose.onNodeWithTag("batman-tile-0").performTouchInput { click() }
            compose.mainClock.advanceTimeBy(350)
            assertTrue("tile 0 is audible", compose.onNodeWithTag("batman-tile-0").fetchSemanticsNode().config
                .getOrNull(SemanticsProperties.StateDescription).orEmpty().contains("audible"))
            // Poll the app's own log instead of the UI: several live videos never let a slow emulator go idle.
            val deadline = android.os.SystemClock.elapsedRealtime() + 120_000
            var line = ""
            while (line.isEmpty() && android.os.SystemClock.elapsedRealtime() < deadline) {
                // The wall's timers run on the test's virtual clock: move it along with real time.
                repeat(3) { Thread.sleep(1_000); compose.mainClock.advanceTimeBy(1_000) }
                line = shell("logcat -d -s ANTENNA_BATMAN:I ANTENNA:I").lines().lastOrNull { "live caption shown" in it || "using=none" in it || "transcription unavailable" in it }.orEmpty()
            }
            Log.i("ANTENNA_TEST", "live_caption result=${line.substringAfter(": ")}")
            assertTrue("no live caption within 120 s: $line", "live caption shown" in line)
        } finally {
            compose.runOnUiThread { model.prefs.batmanCaptions = captions; model.prefs.batmanOverrides = overrides }
        }
    }

    private fun shell(command: String) = android.os.ParcelFileDescriptor.AutoCloseInputStream(
        androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)).use { String(it.readBytes()) }
}
