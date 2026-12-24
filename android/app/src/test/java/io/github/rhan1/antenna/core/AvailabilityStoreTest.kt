package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.data.AvailabilityStore
import java.nio.file.Files
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Test

/** Against a real local server. A failure counts only the second time, so the clock is moved past the 30 seconds. */
class AvailabilityStoreTest {
    @Test fun mapsHttpAndIoFailures() = runBlocking {
        val root = Files.createTempDirectory("availability-test").toFile()
        try {
            for ((code, expected) in listOf(200 to StreamStatus.OK, 403 to StreamStatus.BLOCKED, 451 to StreamStatus.BLOCKED, 404 to StreamStatus.OFFLINE)) {
                MockWebServer().use { server ->
                    repeat(2) { server.enqueue(MockResponse().setResponseCode(code).setBody("#EXTM3U\n#EXTINF:3,\na.ts")) }; server.start()
                    var time = 1_000_000L
                    val channel = Channel("$code", "test", streams = listOf(StreamSource(server.url("/x.m3u8").toString())))
                    fun store() = AvailabilityStore(root.resolve("s$code"), now = { time })
                    var store = store()
                    store.probe(listOf(channel)); withTimeout(10000) { store.updates.first { it > 0 } }
                    assertEquals(if (expected == StreamStatus.OK) expected else StreamStatus.UNKNOWN, store.availability(channel).first().status)
                    // A restart keeps the first failure.
                    store.save(); time += 30_000; store = store()
                    store.probe(listOf(channel)); if (expected != StreamStatus.OK) withTimeout(10000) { store.updates.first { it > 0 } }
                    assertEquals(expected, store.availability(channel).first().status)
                }
            }
            val server = MockWebServer(); server.start(); val url = server.url("/offline").toString(); server.close()
            val store = AvailabilityStore(root.resolve("io")); val channel = Channel("io", "test", streams = listOf(StreamSource(url)))
            store.probe(listOf(channel)); kotlinx.coroutines.delay(1000)
            assertEquals(StreamStatus.UNKNOWN, store.availability(channel).first().status)
        } finally { root.deleteRecursively() }
    }
}
