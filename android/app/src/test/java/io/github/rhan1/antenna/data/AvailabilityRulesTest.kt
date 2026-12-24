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
    private var online = true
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
    private fun store(dir: String = "store") = AvailabilityStore(root.resolve(dir).apply { mkdirs() }, client, { online },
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
        val mixed = channel("mixed", "/dead", "/blocked"); val unsure = channel("unsure", "/dead", "/unreachable")
        store.probe(listOf(second, dead, mixed, unsure)); pass(60_000)
        assertEquals(StreamStatus.OFFLINE, store.status(second)); assertEquals(StreamStatus.OK, store.status(second, 1))
        assertFalse("the second address works", store.isUnavailable(second, false))
        assertTrue("every address is dead", store.isUnavailable(dead, true))
        assertTrue("dead and blocked", store.isUnavailable(mixed, false))
        assertFalse("a blocked address can be routed", store.isUnavailable(mixed, true))
        assertFalse("one address not known yet", store.isUnavailable(unsure, false))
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

    // tablet-5
    @Test fun savesNothingWithoutANetwork() {
        answers["/ok"] = 200 to playlist; answers["/login"] = 200 to "<html>log in</html>"
        online = false
        val store = store(); val row = channel("row", "/ok"); val hotel = channel("hotel", "/login")
        store.probe(listOf(row, hotel)); pass(120_000)
        store.recordPlayback("row", false, 404)
        assertEquals("nothing asked without a network", emptyList<String>(), asked.toList())
        assertEquals(StreamStatus.UNKNOWN, store.status(row)); assertEquals(StreamStatus.UNKNOWN, store.status(hotel))
        assertEquals("nothing saved", StreamStatus.UNKNOWN, store().status(row))
        online = true; pass(10_000)
        assertEquals("checked when the network is back", StreamStatus.OK, store.status(row))
    }

    @Test fun noConnectionIsNoProofAgainstAChannel() {
        val store = store(); val row = channel("row", "/unreachable")
        store.probe(listOf(row)); pass(1_000); store.probe(listOf(row)); pass(60_000); store.probe(listOf(row)); pass(60_000)
        assertEquals("check without an answer", StreamStatus.UNKNOWN, store.status(row))
        assertEquals("a silent server is not asked over and over", 1, asked.size)
        store.recordPlayback("row", false, null)
        assertEquals("playback without an answer", StreamStatus.UNKNOWN, store.status(row))
        store.recordPlayback("row", false, 404)
        assertEquals("the server said no", StreamStatus.OFFLINE, store.status(row))
    }

    @Test fun deadOnlyAfterASecondFailureThirtySecondsLater() {
        answers["/x"] = 404 to ""; answers["/geo"] = 404 to ""; answers["/back"] = 503 to ""
        val store = store(); val row = channel("row", "/x"); val back = channel("back", "/back"); val geo = channel("geo", "/geo", labels = listOf("Geo-blocked"))
        store.probe(listOf(row, back, geo)); pass(29_000)
        assertEquals("one failure", StreamStatus.UNKNOWN, store.status(row)); assertFalse(store.isUnavailable(row, false))
        store.probe(listOf(row)); pass(500)
        assertEquals("not asked again before 30 s", 1, asked.count { it == "/x" })
        answers["/back"] = 200 to playlist
        pass(2_000)
        assertEquals("second failure", StreamStatus.OFFLINE, store.status(row)); assertEquals(2, asked.count { it == "/x" })
        assertEquals("recovered", StreamStatus.OK, store.status(back))
        assertEquals("labeled geo-blocked, as on the Mac", StreamStatus.BLOCKED, store.status(geo))
    }
}
