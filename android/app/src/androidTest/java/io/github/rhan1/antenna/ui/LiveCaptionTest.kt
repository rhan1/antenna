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
        installEnglishModelOnEmulator()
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
            assertTrue("no tile got live captions; last: $line", "live caption shown" in line)
        } finally {
            compose.runOnUiThread { model.prefs.batmanCaptions = captions; model.prefs.batmanOverrides = overrides }
        }
    }

    private fun shell(command: String) = android.os.ParcelFileDescriptor.AutoCloseInputStream(
        androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(command)).use { String(it.readBytes()) }

    /** Emulator images ship without speech models; real devices are never touched (the app itself downloads nothing). */
    private fun installEnglishModelOnEmulator() {
        if (!android.os.Build.MODEL.startsWith("sdk_")) return
        val instrumentation = androidx.test.platform.app.InstrumentationRegistry.getInstrumentation()
        val query = android.content.Intent(android.speech.RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(android.speech.RecognizerIntent.EXTRA_LANGUAGE, "en-US")
        var recognizer: SpeechRecognizer? = null
        instrumentation.runOnMainSync { recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(instrumentation.targetContext) }
        fun installed(): List<String> {
            val done = java.util.concurrent.CountDownLatch(1); var list = emptyList<String>()
            instrumentation.runOnMainSync {
                recognizer!!.checkRecognitionSupport(query, { it.run() }, object : android.speech.RecognitionSupportCallback {
                    override fun onSupportResult(support: android.speech.RecognitionSupport) { list = support.installedOnDeviceLanguages; done.countDown() }
                    override fun onError(error: Int) { done.countDown() }
                })
            }
            done.await(20, java.util.concurrent.TimeUnit.SECONDS); return list
        }
        if ("en-US" !in installed()) {
            instrumentation.runOnMainSync { recognizer!!.triggerModelDownload(query) }
            for (i in 0 until 60) { Thread.sleep(5_000); if ("en-US" in installed()) break }
        }
        Log.i("ANTENNA_TEST", "emulator speech models installed=${installed()}")
        instrumentation.runOnMainSync { recognizer!!.destroy() }
    }

    /** The wall's timers run on the test's virtual clock: move it along with real time. */
    private fun tick(seconds: Int) = repeat(seconds) { Thread.sleep(1_000); compose.mainClock.advanceTimeBy(1_000) }

    private companion object { const val LOG = "logcat -d -s ANTENNA_BATMAN:I ANTENNA:I" }
}
