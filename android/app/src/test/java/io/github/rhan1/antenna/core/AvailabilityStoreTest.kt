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

class AvailabilityStoreTest {
    @Test fun mapsHttpAndIoFailures() = runBlocking {
        val root = Files.createTempDirectory("availability-test").toFile()
        try {
            for ((code, expected) in listOf(200 to StreamStatus.OK, 403 to StreamStatus.BLOCKED, 451 to StreamStatus.BLOCKED, 404 to StreamStatus.OFFLINE)) {
                MockWebServer().use { server ->
                    server.enqueue(MockResponse().setResponseCode(code).setBody("#EXTM3U\n#EXTINF:3,\na.ts")); server.start()
                    val store = AvailabilityStore(root.resolve("s$code")); val channel = Channel("$code", "test", streams = listOf(StreamSource(server.url("/x.m3u8").toString())))
                    store.probe(listOf(channel)); withTimeout(10000) { store.updates.first { it > 0 } }
                    assertEquals(expected, store.availability(channel).first().status)
                }
            }
            val server = MockWebServer(); server.start(); val url = server.url("/offline").toString(); server.close()
            val store = AvailabilityStore(root.resolve("io")); val channel = Channel("io", "test", streams = listOf(StreamSource(url)))
            store.probe(listOf(channel)); withTimeout(10000) { store.updates.first { it > 0 } }
            assertEquals(StreamStatus.OFFLINE, store.availability(channel).first().status)
        } finally { root.deleteRecursively() }
    }
}
