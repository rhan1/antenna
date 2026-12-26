package io.github.rhan1.antenna.ui

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.data.ChannelLookup
import io.github.rhan1.antenna.player.*
import io.github.rhan1.antenna.routing.AppStreamRouter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Runs the app's real view model, player, recovery rule and saved results on a fake clock. */
@OptIn(ExperimentalCoroutinesApi::class)
class AntennaViewModelTest {
    @get:Rule val folder = TemporaryFolder()
    private val clock = TestCoroutineScheduler()
    private val engine = FakeEngine { clock.currentTime }
    private val network = FakeNetwork()
    private lateinit var model: AntennaViewModel
    private val channel = Channel("test", "Test", country = "US", streams = listOf(StreamSource("a")))
    private val wifi = NetworkPathSnapshot(true, listOf("wifi"))
    private val down = NetworkPathSnapshot(false, emptyList())

    private class FakeNetwork : NetworkMonitor {
        private var handler: ((NetworkPathSnapshot) -> Unit)? = null
        override fun start(onChange: (NetworkPathSnapshot) -> Unit) { handler = onChange }
        override fun stop() { handler = null }
        fun push(snapshot: NetworkPathSnapshot) { handler?.invoke(snapshot) }
    }

    @Before fun begin() {
        Dispatchers.setMain(StandardTestDispatcher(clock))
        val application = TestApplication(folder.root)
        // The country lookup goes to a closed port on this machine, never to the internet.
        model = AntennaViewModel(application, network, engine.parts) { AppStreamRouter(application, it, countryUrl = "http://127.0.0.1:1/") }
    }
    @After fun end() { model.release(); Dispatchers.resetMain() }
    private fun pass(seconds: Long) { clock.advanceTimeBy(seconds * 1000); clock.runCurrent() }
    private fun playing() { model.start(); network.push(wifi); model.play(channel); engine.pictureArrives(); pass(15) }

    @Test fun theStartScreenFollowsTheFirstChannelAndNeverComesBack() {
        val start = { model.startScreen.value }
        model.start(); network.push(wifi); pass(0)
        assertEquals(0f, start().fraction)
        model.play(channel); pass(1)
        assertEquals(.5f, start().fraction)
        engine.dataArrives("video/avc")
        assertEquals(.75f, start().fraction)
        engine.pictureArrives(); pass(1)
        assertFalse("ready is not yet a picture", start().ended)
        engine.firstFrameShows()
        assertTrue(start().ended)
        assertEquals(1f, start().fraction)
        model.play(channel.copy(id = "other")); pass(5)
        assertTrue(start().ended)
    }
    @Test fun theStartScreenStaysThreeSecondsAndTheSoundWaitsForIt() {
        model.start(); network.push(wifi); model.play(channel)
        model.startScreenShown()
        engine.pictureArrives(); engine.firstFrameShows(); pass(2)
        assertFalse("nobody could see it", model.startScreen.value.ended)
        assertEquals(1f, model.startScreen.value.fraction)
        assertEquals("the channel is heard behind it", 0f, engine.volume)
        assertFalse("his own setting stays", model.player.state.value.muted)
        pass(1)
        assertTrue(model.startScreen.value.ended)
        assertEquals(1f, engine.volume)
    }
    @Test fun aSkippedStartScreenGivesTheSoundBackAtOnce() {
        model.start(); network.push(wifi); model.play(channel); model.startScreenShown()
        assertEquals(0f, engine.volume)
        model.skipStartScreen()
        assertEquals(1f, engine.volume)
        model.toggleMute(); assertEquals(0f, engine.volume)
    }
    @Test fun aChannelWithSoundOnlyEndsTheStartScreen() {
        model.start(); network.push(wifi); model.play(channel); pass(1)
        assertFalse(model.startScreen.value.ended)
        engine.dataArrives("audio/mp4a-latm"); engine.pictureArrives(); pass(1)
        assertTrue("sound without a picture", model.startScreen.value.ended)
    }
    @Test fun theStartScreenStaysWhenTheAppChangesFromItsStandInToTheLastChannel() {
        model.prefs.lastChannelId = "last"
        model.configureLaunch(muted = true, channelId = null)
        model.start(); network.push(wifi); pass(1)
        val standIn = model.current.value
        assertNotNull("the app starts with a stand-in", standIn)
        assertFalse(model.startScreen.value.ended)
        // The saved channel list arrives.
        fun <T> set(name: String, value: T) {
            @Suppress("UNCHECKED_CAST")
            (model.repository.javaClass.getDeclaredField(name).apply { isAccessible = true }.get(model.repository) as MutableStateFlow<T>).value = value
        }
        model.repository.javaClass.getDeclaredField("lookup").apply { isAccessible = true }.set(model.repository, ChannelLookup(listOf(channel.copy(id = "last"))))
        set("mutableReady", true); pass(1)
        assertEquals("last", model.current.value?.id)
        assertFalse("the app's own change is not his", model.startScreen.value.ended)
        model.play(channel.copy(id = "his")); pass(0)
        assertTrue(model.startScreen.value.ended)
    }
    @Test fun aDeadFirstChannelEndsTheStartScreen() {
        model.start(); network.push(wifi); model.play(channel); pass(120)
        assertTrue(model.startScreen.value.ended)
        assertTrue(model.startScreen.value.fraction < 1f)
    }
    @Test fun skippingEndsTheStartScreenAndTheChannelGoesOn() {
        model.start(); network.push(wifi); model.play(channel); pass(1)
        model.skipStartScreen()
        assertTrue(model.startScreen.value.ended)
        engine.pictureArrives()
        assertTrue(model.player.state.value.isPlaying)
    }

    // tablet-7
    @Test fun anotherAppKeepsTheSoundItTook() {
        playing()
        engine.otherAppTakesTheSound(); pass(60)
        assertEquals("no automatic start", 1, engine.opened.size)
        assertFalse(engine.playWhenReady)
        assertTrue("the Reload button is there", model.showReload.value)
        network.push(NetworkPathSnapshot(true, listOf("cellular"))); pass(10)
        engine.fails(connectionError()); pass(30)
        assertEquals("neither a new network nor an error takes the sound back", 1, engine.opened.size)
        model.reload()
        assertTrue(engine.playWhenReady)
        engine.pictureArrives()
        assertTrue(model.player.state.value.isPlaying)
    }
    @Test fun aCallPausesAndThePictureComesBackByItself() {
        playing()
        engine.call(true); pass(60)
        assertEquals(1, engine.opened.size)
        engine.call(false); pass(2)
        assertEquals(1, engine.opened.size)
        assertTrue(model.player.state.value.isPlaying)
        assertFalse(model.showReload.value)
    }
    @Test fun mutedNeverAsksForTheSound() {
        playing()
        assertTrue(engine.asksForSound)
        model.toggleMute()
        assertFalse(engine.asksForSound)
        engine.otherAppTakesTheSound()
        assertTrue(model.player.state.value.isPlaying)
        model.toggleMute()
        assertTrue(engine.asksForSound)
    }
    // keep: a real freeze still repairs itself
    @Test fun aRealFreezeStillReloadsOnce() {
        playing()
        engine.runsDry(); pass(9)
        assertEquals(2, engine.opened.size)
    }

    // playback-2 / tablet-10
    @Test fun aChannelThatDiedWithoutANetworkComesBackOnce() {
        playing()
        network.push(down)
        repeat(4) { engine.fails(connectionError()); pass(1) }
        assertTrue(model.player.state.value.status is PlaybackStatus.Unavailable)
        val before = engine.opened.size
        pass(600); assertEquals(before, engine.opened.size)
        network.push(wifi); pass(2)
        assertEquals(before + 1, engine.opened.size)
        engine.pictureArrives(); pass(60)
        assertEquals(before + 1, engine.opened.size)
    }

    @Test fun openedBeforeTheNetworkIsReady() {
        model.start(); network.push(down); model.play(channel)
        repeat(4) { engine.fails(connectionError()); pass(1) }
        pass(30)
        val before = engine.opened.size
        network.push(wifi); pass(2)
        assertEquals(before + 1, engine.opened.size)
    }

    // RA-5
    @Test fun aVpnServerChangeReloadsAgainOnTheNewTunnel() {
        playing()
        network.push(NetworkPathSnapshot(true, listOf("cellular"))); pass(3)
        assertEquals("the old tunnel went down", 2, engine.opened.size)
        network.push(NetworkPathSnapshot(true, listOf("tunnel", "wifi"))); pass(1)
        assertEquals("not before the 5 s are over", 2, engine.opened.size)
        pass(1)
        assertEquals("the new tunnel is up", 3, engine.opened.size)
        engine.pictureArrives(); pass(30)
        assertEquals(3, engine.opened.size)
    }

    // tablet-22
    @Test fun aRoutedSuccessIsSavedAsBlockedHereAndStillCountsAsWatched() {
        model.configureLaunch(muted = true, channelId = null)
        model.start(); model.play(channel)
        model.notePlayback("test", true, 403)
        assertEquals(StreamStatus.BLOCKED, model.repository.availability.availability(channel).single().status)
        assertEquals("test", model.prefs.lastChannelId)
        assertEquals("test", model.prefs.recents.recents.value.first())
    }

    // tablet-14
    @Test fun aChannelStillLoadingAfterThreeSecondsSaysSo() {
        model.start(); network.push(wifi); model.play(channel)
        pass(2); assertFalse(model.showLoading.value)
        pass(2); assertTrue("Loading after 3 s", model.showLoading.value)
        engine.pictureArrives(); pass(2)
        assertFalse(model.showLoading.value)
    }

    // tablet-23
    @Test fun theAutomaticReloadKeepsTheSofterPictureAndAPickDoesNot() {
        playing()
        fun fixed() = engine.selector.parameters.forceHighestSupportedBitrate
        assertTrue(fixed())
        engine.runsDry(); pass(9)
        assertEquals(2, engine.opened.size)
        assertFalse(fixed())
        model.play(channel)
        assertTrue(fixed())
    }
}
