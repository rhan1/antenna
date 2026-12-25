package io.github.rhan1.antenna.ui

import androidx.compose.ui.test.*
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamSource
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.net.ServerSocket
import kotlin.concurrent.thread

/** What the picture says while a channel does not play. The channel's server is a socket on the device itself. */
@RunWith(AndroidJUnit4::class)
class TabletStatesTest {
    @get:Rule val compose = mutedComposeRule()

    private fun shown(text: String) = compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    private fun play(id: String, port: Int) {
        val model = compose.runOnUiThread { ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        compose.runOnUiThread { model.play(Channel(id = id, name = id, streams = listOf(StreamSource(url = "http://127.0.0.1:$port/a.m3u8")))) }
    }

    @Test fun aSlowChannelSaysLoadingAndOffersReload() {
        // Connections are taken by the system and never answered.
        ServerSocket(0).use { server ->
            play("test-slow-feed", server.localPort)
            compose.waitUntil("Loading…", 15_000) { shown("Loading…") }
            compose.onNodeWithTag("reload-button").assertIsDisplayed()
            // The picture's own status (read by tests) keeps the word; no label on screen repeats it.
            compose.onAllNodes(hasText("Loading") and !hasTestTag("player-status")).assertCountEquals(0)
        }
    }

    @Test fun aRefusedChannelSaysWhy() {
        ServerSocket(0).use { server ->
            thread(isDaemon = true) {
                runCatching {
                    while (true) server.accept().use {
                        it.getInputStream().read(ByteArray(4096))
                        it.getOutputStream().write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
                    }
                }
            }
            play("test-refused-feed", server.localPort)
            compose.waitUntil("Channel unavailable", 60_000) { shown("Channel unavailable") }
            compose.onNodeWithText("Not available in your region").assertIsDisplayed()
        }
    }
}
