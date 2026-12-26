package io.github.rhan1.antenna.player

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Timeline
import androidx.media3.common.TrackGroup
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.RendererCapabilities
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.TrackGroupArray
import androidx.media3.exoplayer.trackselection.TrackSelector
import androidx.media3.exoplayer.upstream.BandwidthMeter
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.routing.*
import java.lang.reflect.Proxy
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.cancel
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Runs the app's real player on a fake clock; only the library engine underneath is a stand-in. */
@OptIn(ExperimentalCoroutinesApi::class)
class AntennaPlayerTest {
    @get:Rule val folder = TemporaryFolder()
    private val clock = TestCoroutineScheduler()
    private val scope = CoroutineScope(StandardTestDispatcher(clock))
    private val engine = FakeEngine { clock.currentTime }
    private val direct = OkHttpClient()
    private val proxied = OkHttpClient()
    private val reports = mutableListOf<Triple<String, Boolean, Int?>>()
    private val invalidated = mutableListOf<String>()
    private var saved = StreamStatus.UNKNOWN
    private var routing = false
    private var lookups = 0
    private var lookup: () -> ProxyConfig? = { ProxyConfig("proxy.example", 1080, ProxyScheme.SOCKS5) }
    private var selectorReady = false

    /** The app's real routing rule with a proxy that needs no network. */
    private val router = object : StreamRouter {
        override fun decide(channel: Channel, availability: List<StreamAvailability>, directFailureStatus: Int?) =
            routingDecision(RoutingSettings(ProviderKind.NORD, routing, "user-example", "pass-example"), channel.country, availability, directFailureStatus, null)
        override suspend fun proxyFor(countryCode: String): ProxyConfig? { lookups++; return lookup() }
        override fun httpClientFor(proxy: ProxyConfig) = proxied
        override fun invalidate(countryCode: String) { invalidated += countryCode }
    }
    private fun player(tile: Boolean = false) = AntennaPlayer(TestApplication(folder.root), router,
        { channel -> channel.streams.map { StreamAvailability(saved) } }, { id, ok, status -> reports += Triple(id, ok, status) },
        scope, tile = tile, directClient = direct, parts = engine.parts)
    private fun channel(vararg urls: String) = Channel("test", "Test", country = "US", streams = urls.map { StreamSource(it) })
    private fun pass(seconds: Long) { clock.advanceTimeBy(seconds * 1000); clock.runCurrent() }
    @After fun end() { scope.cancel() }

    // tablet-2
    @Test fun onlyAWallTileCropsItsPictureToTheTile() {
        player()
        assertEquals(C.VIDEO_SCALING_MODE_DEFAULT, engine.scalingMode)
        player(tile = true)
        assertEquals(C.VIDEO_SCALING_MODE_SCALE_TO_FIT_WITH_CROPPING, engine.scalingMode)
    }
    @Test fun blockedFirstAddressPlaysTheNextOne() {
        val player = player(); player.play(channel("a", "b"))
        engine.fails(httpError(403)); pass(0)
        assertEquals(listOf("a", "b"), engine.urls)
        engine.pictureArrives()
        assertEquals(PlaybackStatus.Playing, player.state.value.status)
    }
    @Test fun freeAddressIsTriedBeforeAnotherCountry() {
        routing = true
        player().play(channel("a", "b"))
        engine.fails(httpError(403)); pass(0)
        assertEquals(listOf("a" to direct, "b" to direct), engine.opened)
        engine.fails(httpError(451)); pass(0)
        assertEquals("a" to proxied, engine.opened.last())
    }
    @Test fun failedRoutedAddressGoesOnToTheNextAddress() {
        routing = true; saved = StreamStatus.BLOCKED
        val player = player(); player.play(channel("a", "b")); pass(0)
        engine.fails(connectionError()); pass(0)
        engine.fails(connectionError()); pass(0)
        assertEquals(listOf("a" to proxied, "a" to proxied, "b" to direct), engine.opened)
        engine.pictureArrives()
        assertNull(player.state.value.routedVia)
    }

    // tablet-9
    @Test fun aShortHiccupStartsTheSameAddressAgain() {
        val player = player(); player.play(channel("a"))
        engine.pictureArrives(); pass(120)
        engine.fails(connectionError()); pass(1)
        engine.fails(httpError(503)); pass(1)
        engine.fails(behindLive()); pass(1)
        assertEquals(listOf("a", "a", "a", "a"), engine.urls)
        engine.pictureArrives()
        assertEquals(PlaybackStatus.Playing, player.state.value.status)
        assertEquals(listOf(Triple("test", true, null)), reports)
    }
    @Test fun aMinuteOfGoodPictureForgetsEarlierHiccups() {
        val player = player(); player.play(channel("a"))
        repeat(6) { engine.pictureArrives(); pass(61); engine.fails(connectionError()); pass(1) }
        assertEquals(PlaybackStatus.Loading, player.state.value.status)
        assertEquals(7, engine.urls.size)
    }
    @Test fun anAddressThatStartsAndDiesIsLeftForTheNextOne() {
        player().play(channel("a", "b"))
        repeat(4) { engine.pictureArrives(); pass(5); engine.fails(connectionError()); pass(1) }
        assertEquals(listOf("a", "a", "a", "a", "b"), engine.urls)
    }
    @Test fun aWallTileThatNeverStartedGivesWayAtOnce() {
        val player = player(tile = true); player.play(channel("a"))
        engine.fails(httpError(404)); pass(0)
        assertTrue(player.state.value.status is PlaybackStatus.Unavailable)
    }
    @Test fun aPictureTheTabletCannotDecodeIsNotTriedAgain() {
        val player = player(); player.play(channel("a"))
        engine.fails(PlaybackException("no decoder", null, PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED)); pass(0)
        assertTrue(player.state.value.status is PlaybackStatus.Unavailable)
        assertEquals(listOf(Triple("test", false, null)), reports)
    }
    @Test fun theFourthFailureInARowGivesUp() {
        val player = player(); player.play(channel("a"))
        repeat(4) { assertTrue(player.state.value.status !is PlaybackStatus.Unavailable); engine.fails(httpError(404)); pass(1) }
        assertEquals(PlaybackStatus.Unavailable(PlaybackPolicy.STREAM), player.state.value.status)
        assertEquals(4, engine.urls.size)
        assertEquals(listOf(Triple("test", false, 404)), reports)
    }
    @Test fun noAnswerIsNoProofAgainstTheChannel() {
        val player = player(); player.play(channel("a"))
        repeat(4) { engine.fails(connectionError()); pass(1) }
        assertTrue(player.state.value.status is PlaybackStatus.Unavailable)
        assertEquals(emptyList<Triple<String, Boolean, Int?>>(), reports)
    }

    // tablet-17
    @Test fun unpluggedHeadphonesMuteAndThePictureGoesOn() {
        val player = player(); player.play(channel("a")); engine.pictureArrives()
        engine.headphonesUnplugged()
        assertTrue(player.state.value.muted)
        assertEquals(0f, engine.volume)
        assertTrue(player.state.value.isPlaying)
    }
    @Test fun unpluggedHeadphonesMuteAWallTileToo() {
        val player = player(tile = true); player.play(channel("a")); engine.pictureArrives()
        player.setMuted(false)
        engine.headphonesUnplugged()
        assertTrue(player.state.value.muted)
        assertEquals(0f, engine.volume)
        assertTrue(player.state.value.isPlaying)
    }

    // tablet-20
    @Test fun aSilentAddressGetsTwentySeconds() {
        val player = player(); player.play(channel("a", "b"))
        pass(19); assertEquals(listOf("a"), engine.urls)
        pass(1); assertEquals(listOf("a", "b"), engine.urls)
        pass(19); assertEquals(PlaybackStatus.Loading, player.state.value.status)
        pass(1); assertEquals(PlaybackStatus.Unavailable(PlaybackPolicy.STREAM), player.state.value.status)
        assertEquals(emptyList<Triple<String, Boolean, Int?>>(), reports)
    }

    // tablet-21
    @Test fun aRoutedChannelSurvivesHiccupsFarApart() {
        routing = true; saved = StreamStatus.BLOCKED
        val player = player(); player.play(channel("a")); pass(0)
        repeat(5) {
            engine.pictureArrives(); pass(3600)
            engine.fails(connectionError()); pass(1)
            assertTrue("gave up at hiccup ${it + 1}", player.state.value.status !is PlaybackStatus.Unavailable)
        }
        engine.fails(connectionError()); pass(1)
        assertTrue(player.state.value.status is PlaybackStatus.Unavailable)
        assertEquals("never saved as offline", emptyList<Any>(), reports.filter { !it.second })
    }

    // playback-19
    @Test fun aFailedServerLookupIsTriedAgain() {
        routing = true; saved = StreamStatus.BLOCKED
        val works = lookup
        lookup = { if (lookups == 1) throw java.io.IOException("no line") else works() }
        val player = player(); player.play(channel("a")); pass(0)
        assertEquals(PlaybackStatus.Connecting("United States"), player.state.value.status)
        pass(1); engine.pictureArrives()
        assertEquals(PlaybackStatus.Playing, player.state.value.status)
        assertEquals(listOf("a" to proxied), engine.opened)
    }
    @Test fun aServerLookupThatKeepsFailingEnds() {
        routing = true; saved = StreamStatus.BLOCKED
        lookup = { throw java.io.IOException("no line") }
        val player = player(); player.play(channel("a")); pass(5)
        assertEquals(PlaybackStatus.Unavailable(PlaybackPolicy.REGION), player.state.value.status)
        assertEquals(2, lookups)
        assertEquals("no proof against the channel", emptyList<Any>(), reports)
    }
    @Test fun aCountryWithoutAServerEndsAtOnce() {
        routing = true; saved = StreamStatus.BLOCKED
        lookup = { null }
        val player = player(); player.play(channel("a")); pass(0)
        assertEquals(PlaybackStatus.Unavailable(PlaybackPolicy.REGION), player.state.value.status)
        assertEquals(1, lookups)
    }

    // playback-18
    @Test fun reloadLeavesTheRegionServer() {
        routing = true; saved = StreamStatus.BLOCKED
        val player = player(); player.play(channel("a")); pass(0)
        engine.pictureArrives()
        player.play(channel("a"), automatic = true); pass(0)
        engine.pictureArrives()
        assertEquals("the app's own restart says nothing about the server", emptyList<String>(), invalidated)
        player.reload(channel("a")); pass(0)
        assertEquals(listOf("US"), invalidated)
        assertEquals(PlaybackStatus.Connecting("United States"), player.state.value.status)
    }

    // tablet-22
    @Test fun aRoutedSuccessSaysThatItIsBlockedHere() {
        routing = true; saved = StreamStatus.BLOCKED
        player().play(channel("a")); pass(0)
        engine.pictureArrives()
        assertEquals(listOf(Triple("test", true, 403)), reports)
    }

    // tablet-23
    @Test fun fullQualityUntilAStallThenThePictureMayAdapt() {
        val player = player(); player.play(channel("a")); engine.pictureArrives()
        assertEquals("starts at full quality and cannot step down", listOf(2160), offered(2_000_000))
        engine.runsDry()
        assertEquals("after a stall every quality is available", listOf(2160, 1080, 540), offered(2_000_000))
        player.play(channel("b"))
        assertEquals("a new pick starts at full quality again", listOf(2160), offered(2_000_000))
    }

    // helpers
    /** The heights the library's real selector lets the player choose from on a line of [bitsPerSecond]. */
    private fun offered(bitsPerSecond: Long): List<Int> {
        if (!selectorReady) engine.selector.init({ }, object : BandwidthMeter {
            override fun getBitrateEstimate() = bitsPerSecond
            override fun getTransferListener(): TransferListener? = null
            override fun addEventListener(eventHandler: android.os.Handler, eventListener: BandwidthMeter.EventListener) {}
            override fun removeEventListener(eventListener: BandwidthMeter.EventListener) {}
        })
        selectorReady = true
        engine.selector.onParametersActivated(engine.selector.parameters) // the engine does this before every selection
        val formats = listOf(540 to 1_000_000, 1080 to 5_000_000, 2160 to 16_000_000).map { (height, bitrate) ->
            Format.Builder().setId("$height").setSampleMimeType(MimeTypes.VIDEO_H264).setWidth(height * 16 / 9).setHeight(height)
                .setLanguage("en").setAverageBitrate(bitrate).setPeakBitrate(bitrate).build()
        }
        val video = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(RendererCapabilities::class.java)) { self, method, args ->
            when (method.name) {
                "getTrackType" -> C.TRACK_TYPE_VIDEO
                "getName" -> "video"
                "supportsFormat" -> RendererCapabilities.create(C.FORMAT_HANDLED, RendererCapabilities.ADAPTIVE_SEAMLESS, RendererCapabilities.TUNNELING_NOT_SUPPORTED)
                "supportsMixedMimeTypeAdaptation" -> RendererCapabilities.ADAPTIVE_SEAMLESS
                else -> plain(self, method.name, method.returnType, args)
            }
        } as RendererCapabilities
        val result = engine.selector.selectTracks(arrayOf(video), TrackGroupArray(TrackGroup(*formats.toTypedArray())), MediaSource.MediaPeriodId(Any()), Timeline.EMPTY)
        val selection = result.selections[0]!!
        return (0 until selection.length()).map { selection.getFormat(it).height }
    }
}
