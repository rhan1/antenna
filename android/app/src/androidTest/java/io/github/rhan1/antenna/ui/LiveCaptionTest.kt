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
            var caption = ""
            try {
                compose.waitUntil(120_000) { text("batman-live-caption-0").also { if (it.isNotEmpty()) caption = it }.isNotEmpty() }
            } catch (_: ComposeTimeoutException) { }
            Log.i("ANTENNA_TEST", "live_caption chars=${caption.length} text=${caption.take(80)}")
            assertTrue("no live caption text within 120 s", caption.isNotEmpty())
        } finally {
            compose.runOnUiThread { model.prefs.batmanCaptions = captions; model.prefs.batmanOverrides = overrides }
        }
    }
}
