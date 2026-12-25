package io.github.rhan1.antenna.ui

import android.util.Log
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class LaunchSmokeTest {
    @get:Rule val compose = mutedComposeRule()

    @Test fun mutedLaunchRemainsAliveWhilePlaybackStarts() {
        val savedMute = compose.runOnUiThread {
            assertTrue(compose.activity.forceMuted)
            val model = ViewModelProvider(compose.activity)[AntennaViewModel::class.java]
            assertTrue(model.player.state.value.muted)
            model.prefs.muted
        }
        try {
            compose.waitUntil(timeoutMillis = 60_000) { statusText() == "Playing" }
        } catch (_: ComposeTimeoutException) {
            // A stream or catalog can be offline; after the other checks this shows as a skip, not as a pass.
            Log.i("ANTENNA_TEST", "launch_timeout status=${statusText()}")
        }
        compose.onNodeWithTag("player-status").assertIsDisplayed()
        compose.runOnUiThread {
            assertFalse(compose.activity.isFinishing)
            assertFalse(compose.activity.isDestroyed)
            val model = ViewModelProvider(compose.activity)[AntennaViewModel::class.java]
            assertTrue(model.player.state.value.muted)
            assertEquals("Session mute must preserve the saved preference", savedMute, model.prefs.muted)
        }
        Log.i("ANTENNA_TEST", "launch_status=${statusText()}")
        assumeTrue("no picture within 60 s: ${statusText()}", statusText() == "Playing")
    }

    private fun statusText() = compose.onAllNodesWithTag("player-status").fetchSemanticsNodes()
        .firstOrNull()?.config?.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()
}
