package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.Seed
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.routing.CustomProxyRow
import io.github.rhan1.antenna.routing.ProviderKind
import io.github.rhan1.antenna.routing.ProxyScheme
import io.github.rhan1.antenna.routing.RoutingSettings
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
        val mixed = channel("mixed", "/dead", "/blocked").copy(country = "DE"); val unsure = channel("unsure", "/dead", "/unreachable")
        val nord = RoutingSettings(ProviderKind.NORD, true, "test-user", "test-password")
        store.probe(listOf(second, dead, mixed, unsure)); pass(60_000)
        assertEquals(StreamStatus.OFFLINE, store.status(second)); assertEquals(StreamStatus.OK, store.status(second, 1))
        assertFalse("the second address works", store.isUnavailable(second, RoutingSettings()))
        assertTrue("every address is dead", store.isUnavailable(dead, nord))
        assertTrue("dead and blocked", store.isUnavailable(mixed, RoutingSettings()))
        assertFalse("a blocked address can be routed", store.isUnavailable(mixed, nord))
        // proxy-2: with custom proxies only the countries that have a row.
        fun custom(country: String) = RoutingSettings(ProviderKind.CUSTOM, true, customRows = listOf(CustomProxyRow(country, "proxy.example.org", 1080, ProxyScheme.SOCKS5)))
        assertFalse("a row for its country", store.isUnavailable(mixed, custom("DE")))
        assertTrue("no row for its country", store.isUnavailable(mixed, custom("FR")))
        assertTrue("a channel without a country is never routed", store.isUnavailable(mixed.copy(country = null), nord))
        assertFalse("one address not known yet", store.isUnavailable(unsure, RoutingSettings()))
        assertFalse("no address", store.isUnavailable(channel("empty"), RoutingSettings()))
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
        store.save()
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
        assertEquals("the server said no once", StreamStatus.UNKNOWN, store.status(row))
        pass(30_000); store.recordPlayback("row", false, 404)
        assertEquals("the server said no again 30 s later", StreamStatus.OFFLINE, store.status(row))
    }

    // RA-2; the Mac's recordPlayback
    @Test fun aFailedPlayIsOnlyAFirstSign() {
        answers["/ok"] = 200 to playlist; answers["/new"] = 200 to playlist; answers["/dead"] = 404 to ""; answers["/geo"] = 403 to ""
        val store = store(); val known = channel("known", "/ok"); val fresh = channel("fresh", "/new"); val dead = channel("dead", "/dead"); val geo = channel("geo", "/geo")
        store.retainChannels(listOf(known, fresh, dead, geo))
        store.probe(listOf(known)); pass(1_000)
        store.recordPlayback("known", false, 503); store.recordPlayback("fresh", false, 404); store.recordPlayback("dead", false, 404); store.recordPlayback("geo", false, 403)
        assertEquals("a working channel after one failed play", StreamStatus.OK, store.status(known))
        assertEquals("a new channel after one failed play", StreamStatus.UNKNOWN, store.status(fresh))
        assertFalse(store.isUnavailable(fresh, RoutingSettings()))
        pass(20_000); store.recordPlayback("known", false, 503); pass(9_000)
        assertEquals("not asked before 30 s", listOf("/ok"), asked.toList())
        pass(2_000)
        assertEquals("asked once more by itself", listOf("/dead", "/geo", "/new", "/ok", "/ok"), asked.sorted())
        assertEquals("the server is fine", StreamStatus.OK, store.status(known)); assertEquals(StreamStatus.OK, store.status(fresh))
        assertEquals("the server still says no", StreamStatus.OFFLINE, store.status(dead)); assertEquals(StreamStatus.BLOCKED, store.status(geo))
    }

    @Test fun aPictureWinsAtOnceOverFailedPlaysAndChecks() {
        answers["/x"] = 404 to ""
        val store = store(); val row = channel("row", "/x")
        store.retainChannels(listOf(row))
        store.recordPlayback("row", false, 404); store.recordPlayback("row", true, null); pass(60_000)
        assertEquals("no second look after a picture", 0, asked.size)
        store.prioritize(listOf(row)); pass(60_000)
        assertEquals("asked for its quality", 1, asked.size)
        assertEquals("the picture counts more than a check", StreamStatus.OK, store.status(row))
    }

    @Test fun aCheckCorrectsAFailedPlaySavedEarlier() {
        answers["/ok"] = 200 to playlist
        root.resolve("store").apply { mkdirs() }.resolve("availability.json").writeText("""{"row":{"status":"OFFLINE","checkedAt":$start,"playback":true}}""")
        val store = store(); val row = channel("row", "/ok")
        assertEquals(StreamStatus.OFFLINE, store.status(row))
        store.prioritize(listOf(row)); pass(1_000)
        assertEquals("the server is fine", StreamStatus.OK, store.status(row))
    }

    @Test fun deadOnlyAfterASecondFailureThirtySecondsLater() {
        answers["/x"] = 404 to ""; answers["/geo"] = 404 to ""; answers["/back"] = 503 to ""
        val store = store(); val row = channel("row", "/x"); val back = channel("back", "/back"); val geo = channel("geo", "/geo", labels = listOf("Geo-blocked"))
        store.probe(listOf(row, back, geo)); pass(29_000)
        assertEquals("one failure", StreamStatus.UNKNOWN, store.status(row)); assertFalse(store.isUnavailable(row, RoutingSettings()))
        store.probe(listOf(row)); pass(500)
        assertEquals("not asked again before 30 s", 1, asked.count { it == "/x" })
        answers["/back"] = 200 to playlist
        pass(2_000)
        assertEquals("second failure", StreamStatus.OFFLINE, store.status(row)); assertEquals(2, asked.count { it == "/x" })
        assertEquals("recovered", StreamStatus.OK, store.status(back))
        assertEquals("labeled geo-blocked, as on the Mac", StreamStatus.BLOCKED, store.status(geo))
    }

    private val minute = 60_000L
    private val direct = RoutingSettings()
    /** How many whole minutes after [from] each request came. */
    private fun askedAfter(from: Int, step: () -> Unit, minutes: Int): List<Int> {
        var seen = from
        return (1..minutes).mapNotNull { m -> step(); if (asked.size > seen) { seen = asked.size; m } else null }
    }

    // avail-1 (1)
    @Test fun aDeadRowInViewIsBackFiveMinutesAfterItsLastFailure() {
        answers["/x"] = 503 to ""
        val store = store(); val row = channel("row", "/x")
        store.watch(listOf(row), emptyList()); pass(31_000)
        assertTrue("two failures", store.isUnavailable(row, direct))
        answers["/x"] = 200 to playlist
        pass(4 * minute)
        assertEquals("not asked before five minutes", 2, asked.size); assertTrue(store.isUnavailable(row, direct))
        pass(2 * minute)
        assertFalse("shown again after 5 min", store.isUnavailable(row, direct)); assertEquals(StreamStatus.OK, store.status(row))
        pass(120 * minute)
        assertEquals("a good answer ends the streak", 3, asked.size)
    }

    // avail-1 (2)
    @Test fun aHiddenRowComesBackByItself() {
        answers["/x"] = 503 to ""; answers["/ok"] = 200 to playlist
        val store = store(); val row = channel("row", "/x"); val seen = channel("seen", "/ok")
        store.watch(listOf(row), emptyList()); pass(31_000)
        store.watch(listOf(seen), listOf(row)); answers["/x"] = 200 to playlist
        val told = store.updates.value
        pass(6 * minute)
        assertFalse("hidden row shown again after 5 min", store.isUnavailable(row, direct))
        assertTrue("the list hears of it", store.updates.value > told)
    }

    // avail-1, R5
    @Test fun onlyFiftyHiddenRowsOfTheCurrentListAreAskedAfterTheVisibleOnes() {
        everyPath = 503 to ""
        val rows = (0 until 80).map { channel("c$it", "/$it") }; val other = channel("other", "/other")
        val store = store()
        store.watch(rows + other, emptyList()); pass(31_000); asked.clear()
        store.setGuideShown(false); store.watch(emptyList(), listOf(other)); store.watch(rows.takeLast(5), rows.take(75))
        pass(20 * minute); assertEquals("asked while the guide is not shown", 0, asked.size)
        store.setGuideShown(true); pass(1_000)
        assertEquals("visible rows first", (75 until 80).map { "/$it" }.toSet(), asked.take(5).toSet())
        assertEquals("then the first 50 hidden", (0 until 50).map { "/$it" }.toSet(), asked.drop(5).toSet())
        asked.clear(); store.watch(rows.takeLast(5), emptyList()); pass(16 * minute)
        assertEquals("switch off: only the visible rows", (75 until 80).map { "/$it" }.toSet(), asked.toSet())
    }

    // avail-1 (3)
    @Test fun aDeadRowIsAskedAfterFiveFifteenThenEveryFiftyFiveMinutes() {
        answers["/x"] = 503 to ""
        val store = store(); val row = channel("row", "/x")
        store.watch(listOf(row), emptyList()); pass(30_000)
        assertEquals(2, asked.size)
        val at = askedAfter(2, { pass(minute); assertTrue("stays marked", store.isUnavailable(row, direct)) }, 190)
        assertEquals("minutes of the next checks", listOf(5, 20, 75, 130, 185), at)
    }

    @Test fun theStepOutlivesARestart() {
        answers["/x"] = 503 to ""
        val row = channel("row", "/x")
        store().run { watch(listOf(row), emptyList()); pass(30_000 + 5 * minute); save(); setGuideShown(false) }
        assertEquals(3, asked.size)
        val again = store(); again.watch(listOf(row), emptyList())
        assertEquals("fifteen minutes after the third failure", listOf(15), askedAfter(3, { pass(minute) }, 20))
    }

    // avail-1 (4)
    @Test fun aMarkStandsForSixHoursThenNeedsTwoNewFailures() {
        answers["/x"] = 404 to ""
        val store = store(); val row = channel("row", "/x")
        store.watch(listOf(row), emptyList()); pass(31_000); store.watch(emptyList(), emptyList())
        pass(61 * minute); assertTrue("nobody asked it: not back by itself after an hour", store.isUnavailable(row, direct))
        pass(298 * minute); assertTrue("just under six hours", store.isUnavailable(row, direct))
        pass(2 * minute); assertFalse("six hours", store.isUnavailable(row, direct))
        store.watch(listOf(row), emptyList()); pass(1_000)
        assertEquals("asked at once", 3, asked.size); assertFalse("one new failure", store.isUnavailable(row, direct))
        pass(30_000)
        assertEquals(4, asked.size); assertTrue("the second one 30 s later", store.isUnavailable(row, direct))
        assertEquals("a new streak", listOf(5, 20), askedAfter(4, { pass(minute) }, 30))
    }

    // avail-1, R7
    @Test fun theListHearsWhenAMarkLapses() {
        val dir = root.resolve("store").apply { mkdirs() }
        dir.resolve("availability.json").writeText("""{"row":{"status":"OFFLINE","checkedAt":${start - 350 * minute}}}""")
        val store = store(); val row = channel("row", "/unreachable")
        store.watch(listOf(row), emptyList()); pass(9 * minute)
        assertTrue(store.isUnavailable(row, direct)); assertEquals(0L, store.updates.value)
        pass(3 * minute)
        assertFalse(store.isUnavailable(row, direct)); assertEquals("told once", 1L, store.updates.value)
    }

    // avail-1 (5)
    @Test fun noAnswerNeitherMarksNorRenews() {
        answers["/x"] = 503 to ""
        val store = store(); val row = channel("row", "/x"); val silent = channel("silent", "/silent")
        store.watch(listOf(row, silent), emptyList()); pass(31_000)
        answers.remove("/x")
        pass(40 * minute); assertTrue("not cleared either", store.isUnavailable(row, direct))
        assertTrue("silence waits ten minutes", asked.count { it == "/x" } in 5..6)
        online = false; pass(10 * minute); online = true
        pass(11 * minute); assertTrue("an hour of silence clears nothing", store.isUnavailable(row, direct))
        pass(300 * minute); assertFalse("six hours after the last real answer", store.isUnavailable(row, direct))
        assertEquals(StreamStatus.UNKNOWN, store.status(silent))
    }

    // avail-1 (6)
    @Test fun aFileOfTheOlderAppOpensWithItsMarks() {
        answers["/x"] = 503 to ""; answers["/geo"] = 403 to ""; answers["/ok"] = 200 to playlist
        root.resolve("store").apply { mkdirs() }.resolve("availability.json").writeText(
            """{"dead":{"status":"OFFLINE","checkedAt":$start,"url":"https://dead.example.org/x","probed":true},"geo":{"status":"BLOCKED","checkedAt":$start},"good":{"status":"OK","checkedAt":$start}}""")
        val store = store(); val dead = channel("dead", "/x"); val geo = channel("geo", "/geo"); val good = channel("good", "/ok")
        assertTrue(store.isUnavailable(dead, direct)); assertTrue(store.isUnavailable(geo, direct)); assertFalse(store.isUnavailable(good, direct))
        store.watch(listOf(dead, geo, good), emptyList())
        pass(4 * minute); assertEquals(0, asked.size)
        pass(2 * minute); assertEquals("both marks after five minutes", listOf("/geo", "/x"), asked.sorted())
    }

    // avail-1, R2 and R4
    @Test fun aFailedPlayKeepsAMarkAndOneAnswerDoesNotTurnBlockedIntoOffline() {
        answers["/x"] = 404 to ""; answers["/geo"] = 403 to ""
        val store = store(); val row = channel("row", "/x"); val geo = channel("geo", "/geo")
        store.retainChannels(listOf(row, geo))
        store.watch(listOf(row, geo), emptyList()); pass(31_000); store.watch(emptyList(), emptyList())
        assertEquals(4, asked.size)
        pass(50 * minute); store.recordPlayback("row", false, 404); store.recordPlayback("geo", false, 503); pass(20_000)
        assertEquals("no second request for a mark that stands", 4, asked.size)
        assertEquals("still blocked for the player", StreamStatus.BLOCKED, store.status(geo))
        pass(11_000); assertEquals("a different answer is asked once more", listOf("/geo"), asked.drop(4))
        pass(20 * minute)
        assertTrue("renewed by the failed play", store.isUnavailable(row, direct)); assertTrue(store.isUnavailable(geo, direct))
    }

    // avail-1, R6
    @Test fun theQualityQueueLeavesDeadChannelsAlone() {
        everyPath = 503 to ""
        val rows = (0 until 40).map { channel("c$it", "/$it") }; val store = store()
        store.prioritize(rows); pass(31_000); assertEquals(80, asked.size)
        repeat(100) { pass(minute); store.prioritize(rows) }
        assertEquals(80, asked.size)
    }

    // avail-1, review R4: with a Quality filter the row must stay in the list's reach, or nobody asks it again
    @Test fun aDeadChannelKeepsItsMeasuredQuality() {
        answers["/x"] = 200 to "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1920x1080\nhigh.m3u8\n"
        val store = store(); val row = channel("row", "/x")
        store.watch(listOf(row), emptyList()); pass(1_000); assertEquals(1080, store.verifiedLines(row))
        answers["/x"] = 503 to ""
        store.recordPlayback("row", false, 503); pass(31_000)
        store.probe(listOf(row)); pass(1_000)
        assertTrue(store.isUnavailable(row, direct)); assertEquals("as on the Mac", 1080, store.verifiedLines(row))
        store.watch(emptyList(), listOf(row)); pass(6 * minute)
        assertEquals("and after one more failure", 1080, store.verifiedLines(row))
    }

    // avail-1, review R6
    @Test fun aFailureNotedBeforeTheLapseIsNotTheFirstOfTheTwoNewOnes() {
        answers["/x"] = 404 to ""
        val store = store(); val row = channel("row", "/x")
        store.watch(listOf(row), emptyList()); pass(31_000); assertTrue(store.isUnavailable(row, direct))
        store.recordPlayback("row", false, 403) // another kind: noted, not counted
        store.setGuideShown(false); pass(361 * minute); assertFalse("lapsed", store.isUnavailable(row, direct))
        val before = asked.size
        store.setGuideShown(true); pass(1_000)
        assertEquals(before + 1, asked.size); assertFalse("one new failure", store.isUnavailable(row, direct))
        pass(31_000); assertTrue("the second one", store.isUnavailable(row, direct))
    }

    // avail-1 (7)
    private fun twoHours(name: String, hide: Boolean, saved: Boolean, perMinute: Int, total: Int) {
        everyPath = 503 to ""
        val rows = (0 until 2_300).map { channel("c$it", "/$it") }
        if (saved) root.resolve(name).apply { mkdirs() }.resolve("availability.json").writeText(rows.joinToString(",", "{", "}") {
            "\"${it.id}\":{\"status\":\"OFFLINE\",\"checkedAt\":$start,\"url\":\"${it.streams[0].url}\",\"probed\":true}" })
        val store = store(name); var told = -1L; val counts = mutableListOf<Int>()
        repeat(120) {
            val before = asked.size
            repeat(60) {
                if (store.updates.value != told) {
                    told = store.updates.value
                    val (dead, shown) = rows.partition { hide && store.isUnavailable(it, direct) }
                    store.watch(shown.take(12), dead)
                }
                pass(1_000)
            }
            counts += asked.size - before
        }
        if (hide) assertEquals("dead rows back in the list", 0, rows.count { !store.isUnavailable(it, direct) })
        println("REQUESTS $name: highest minute ${counts.max()}, two hours ${counts.sum()}")
        assertTrue("highest minute ${counts.max()}", counts.max() <= perMinute)
        assertTrue("two hours ${counts.sum()}", counts.sum() <= total)
    }
    @Test fun twoHoursWithTwelveDeadRowsInView() = twoHours("still rows, marks on file", hide = false, saved = true, perMinute = 12, total = 48)
    @Test fun twoHoursWithHiddenDeadRowsOnFile() = twoHours("dead rows hidden, marks on file", hide = true, saved = true, perMinute = 50, total = 200)
    @Test fun twoHoursWithHiddenDeadRowsNeverAsked() = twoHours("dead rows hidden, nothing on file", hide = true, saved = false, perMinute = 110, total = 5_000)

    // tablet-18: 12,109 saved results, then a check every two seconds for ten minutes
    @Test fun writesAtMostOnceEveryTenSeconds() {
        everyPath = 200 to playlist
        val rows = (0 until 12_109).map { channel("channel-number-$it.example@SD", "/live/$it/index.m3u8") }
        val dir = root.resolve("store").apply { mkdirs() }
        dir.resolve("availability.json").writeText(rows.joinToString(",", "{", "}") {
            "\"${it.id}\":{\"status\":\"OK\",\"checkedAt\":$start,\"url\":\"${it.streams[0].url}\",\"probed\":true}" })
        val size = dir.resolve("availability.json").length()
        val store = store()
        repeat(300) { store.probe(listOf(channel("new$it", "/new/$it"))); pass(2_000) }
        println("BYTES ten minutes, 300 checks, file of $size bytes: ${store.bytesWritten}")
        assertEquals(300, asked.size)
        assertTrue("at most 60 writes, wrote ${store.bytesWritten / size}", store.bytesWritten <= 61 * (size + 60_000))
        store.save()
        assertEquals("saved when the app stops", StreamStatus.OK, store().status(channel("new299", "/new/299")))
    }

    @Test fun announcesAtMostOnceASecond() {
        everyPath = 200 to playlist
        val store = store()
        store.probe((0 until 200).map { channel("c$it", "/$it") }); pass(5_000)
        assertEquals(200, asked.size)
        assertTrue("announced ${store.updates.value} times", store.updates.value in 1..2)
        assertEquals(StreamStatus.OK, store.status(channel("c199", "/199")))
    }

    // tablet-18, speed-6
    @Test fun checksRestWhileTheGuideIsNotShown() {
        everyPath = 200 to playlist
        val store = store(); val rows = (0 until 50).map { channel("c$it", "/$it") }
        store.setGuideShown(false); store.prioritize(rows); pass(60_000)
        assertEquals("asked while hidden", 0, asked.size)
        store.setGuideShown(true); pass(1_000)
        assertEquals(50, asked.size)
    }

    // speed-6
    @Test fun qualityBackToAnyEmptiesTheQueue() {
        everyPath = 200 to playlist
        val store = store(); val rows = (0 until 50).map { channel("c$it", "/$it") }
        store.setPaused(true)
        store.probe(rows.take(3)); store.prioritize(rows); store.prioritize(emptyList())
        store.setPaused(false); pass(60_000)
        assertEquals("only the rows on screen", listOf("/0", "/1", "/2"), asked.sorted())
    }

    // tablet-18: the main screen looks up about 35 channels at each redraw
    @Test fun channelLookupDoesNotWalkTheList() {
        val rows = Seed.channels.take(1) + (0 until 12_000).map { channel("c$it", "/$it") } + channel("BloombergTV.us@Asia", "/asia")
        var walked = 0
        val lookup = ChannelLookup(object : AbstractList<Channel>() {
            override val size get() = rows.size
            override fun get(index: Int): Channel { walked++; return rows[index] }
        })
        walked = 0
        assertSame(rows[12_000], lookup.find("c11999"))
        assertSame("offline id", rows.last(), lookup.find("bloomberg-asia"))
        assertSame("catalog id", rows[0], lookup.find("BloombergTV.us@US"))
        assertNull(lookup.find("unknown"))
        assertEquals("rows walked", 0, walked)
    }
}
