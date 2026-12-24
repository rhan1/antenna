package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

/** The real store on a fake clock; the interceptor stands in for the channels' servers. */
@OptIn(ExperimentalCoroutinesApi::class)
class AvailabilityRulesTest {
    private val playlist = "#EXTM3U\n#EXTINF:3,\na.ts\n"
    private val root: File = Files.createTempDirectory("availability-rules").toFile()
    private val scheduler = TestCoroutineScheduler()
    private val start = 1_800_000_000_000L
    private val asked = CopyOnWriteArrayList<String>()
    /** Path to (code, body or forward address); a missing path means the server cannot be reached. */
    private val answers = mutableMapOf<String, Pair<Int, String>>()
    private var everyPath: Pair<Int, String>? = null
    private val client = OkHttpClient.Builder().addInterceptor { chain ->
        val path = chain.request().url.encodedPath
        asked += path
        val (code, body) = answers[path] ?: everyPath ?: throw java.net.ConnectException("no connection")
        Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(code).message("test")
            .apply { if (code in 300..399) header("Location", body) }.body((if (code in 300..399) "" else body).toResponseBody()).build()
    }.build()
    private fun store(dir: String = "store") = AvailabilityStore(root.resolve(dir).apply { mkdirs() }, client,
        { start + scheduler.currentTime }, StandardTestDispatcher(scheduler))
    private fun channel(id: String, vararg paths: String, labels: List<String> = emptyList()) =
        Channel(id, id, streams = paths.map { StreamSource("https://$id.example.org$it", labels = labels) })
    private fun pass(millis: Long) { scheduler.advanceTimeBy(millis); scheduler.runCurrent() }
    private fun AvailabilityStore.status(channel: Channel, index: Int = 0) = availability(channel)[index].status
    @After fun cleanUp() { root.deleteRecursively() }

    // tablet-1
    @Test fun followsUpToFiveForwards() {
        answers["/start"] = 302 to "/1"
        for (i in 1..4) answers["/$i"] = 307 to "/${i + 1}"
        answers["/5"] = 200 to playlist
        answers["/toofar"] = 302 to "/start"
        val store = store(); val good = channel("good", "/start"); val endless = channel("endless", "/toofar")
        store.probe(listOf(good, endless)); pass(1_000)
        assertEquals("five forwards", StreamStatus.OK, store.status(good))
        assertNotEquals("six forwards", StreamStatus.OK, store.status(endless))
    }

    // tablet-1 (tablet-11, tests-1); the Mac's testChannelRequiresAllStreamsUnavailableAndCountsAddUp
    @Test fun unavailableOnlyWhenEveryAddressIsDead() {
        answers["/dead"] = 404 to ""; answers["/gone"] = 410 to ""; answers["/blocked"] = 403 to ""; answers["/ok"] = 200 to playlist
        val store = store()
        val second = channel("second", "/dead", "/ok"); val dead = channel("dead", "/dead", "/gone")
        val mixed = channel("mixed", "/dead", "/blocked")
        store.probe(listOf(second, dead, mixed)); pass(60_000)
        assertEquals(StreamStatus.OFFLINE, store.status(second)); assertEquals(StreamStatus.OK, store.status(second, 1))
        assertFalse("the second address works", store.isUnavailable(second, false))
        assertTrue("every address is dead", store.isUnavailable(dead, true))
        assertTrue("dead and blocked", store.isUnavailable(mixed, false))
        assertFalse("a blocked address can be routed", store.isUnavailable(mixed, true))
        assertFalse("no address", store.isUnavailable(channel("empty"), false))
    }

    // tests-15
    @Test fun webPageIsNotAWorkingChannel() {
        answers["/page"] = 200 to "<html>error</html>"
        answers["/empty"] = 200 to "#EXTM3U\n"
        answers["/list"] = 200 to "\uFEFF#EXTM3U\r\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720\r\nlow.m3u8\r\n"
        val store = store(); val page = channel("page", "/page"); val empty = channel("empty", "/empty"); val good = channel("good", "/list")
        store.probe(listOf(page, empty, good)); pass(60_000)
        assertEquals("web page", StreamStatus.OFFLINE, store.status(page))
        assertEquals("playlist without a stream", StreamStatus.OFFLINE, store.status(empty))
        assertEquals("real playlist", StreamStatus.OK, store.status(good)); assertEquals(720, store.verifiedLines(good))
    }
}
