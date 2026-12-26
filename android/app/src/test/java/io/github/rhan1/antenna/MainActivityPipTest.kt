package io.github.rhan1.antenna

import android.app.Activity
import android.content.res.Configuration
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.AbstractApplier
import androidx.compose.runtime.Composition
import androidx.compose.runtime.Recomposer
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import kotlinx.coroutines.test.runTest
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.player.FakeEngine
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.ProviderKind
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.design.RoutingSettingsController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestCoroutineScheduler
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

@OptIn(ExperimentalCoroutinesApi::class)
class MainActivityPipTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun manifestAndMainActivityDeclarePictureInPicture() {
        val manifest = listOf(
            File("src/main/AndroidManifest.xml"),
            File("app/src/main/AndroidManifest.xml"),
        ).firstOrNull { it.isFile }?.readText() ?: error("AndroidManifest.xml not found")
        assertTrue(
            "MainActivity manifest entry must declare supportsPictureInPicture",
            manifest.contains("""android:supportsPictureInPicture="true""""),
        )
        val hasLeaveHint = MainActivity::class.java.declaredMethods.any {
            it.name == "onUserLeaveHint" && it.parameterCount == 0
        }
        assertTrue("MainActivity must override onUserLeaveHint", hasLeaveHint)
        val hasPipChanged = MainActivity::class.java.declaredMethods.any {
            it.name == "onPictureInPictureModeChanged" &&
                it.parameterTypes.contentEquals(arrayOf(Boolean::class.javaPrimitiveType, Configuration::class.java))
        }
        assertTrue("MainActivity must override onPictureInPictureModeChanged", hasPipChanged)
    }

    @Test fun pipLogicEntersOnlyWhenPlayingSingleChannel() {
        val clock = TestCoroutineScheduler()
        Dispatchers.setMain(StandardTestDispatcher(clock))
        val app = TestApplication(folder.root)
        val engine = FakeEngine { clock.currentTime }
        val network = object : NetworkMonitor {
            override fun start(onChange: (NetworkPathSnapshot) -> Unit) {}
            override fun stop() {}
        }
        val model = AntennaViewModel(app, network, engine.parts) {
            AppStreamRouter(app, it, countryUrl = "http://127.0.0.1:1/")
        }
        try {
            val channel = Channel("live", "Live", streams = listOf(StreamSource("http://example.com/a.m3u8")))
            assertFalse("idle never enters PiP", shouldEnterPictureInPicture(model.player.state.value))

            model.start()
            model.play(channel)
            clock.runCurrent()
            assertFalse("loading without picture does not enter PiP", shouldEnterPictureInPicture(model.player.state.value))

            engine.pictureArrives()
            clock.runCurrent()
            assertTrue("playing single channel enters PiP", shouldEnterPictureInPicture(model.player.state.value))
            assertFalse("already in PiP does not re-enter", shouldEnterPictureInPicture(model.player.state.value, alreadyInPip = true))
            assertFalse("unsupported device does not enter PiP", shouldEnterPictureInPicture(model.player.state.value, supported = false))

            engine.otherAppTakesTheSound()
            clock.runCurrent()
            assertFalse("paused by another app does not enter PiP", shouldEnterPictureInPicture(model.player.state.value))

            model.reload()
            engine.pictureArrives()
            clock.runCurrent()
            assertTrue(shouldEnterPictureInPicture(model.player.state.value))

            model.enterWall()
            clock.runCurrent()
            assertFalse("Batman wall open never enters PiP", shouldEnterPictureInPicture(model.player.state.value))

            model.exitWall()
            engine.pictureArrives()
            clock.runCurrent()
            assertTrue("after leaving wall and resuming playback, PiP is allowed again", shouldEnterPictureInPicture(model.player.state.value))

            model.stop()
            clock.runCurrent()
            assertFalse(model.player.exoPlayer.isPlaying)
            assertFalse("stopped player does not enter PiP", shouldEnterPictureInPicture(model.player.state.value))
        } finally {
            model.release()
            Dispatchers.resetMain()
        }
    }

    @Test fun returningFromPipRestoresFullScreenSettingsAndGuidePosition() = runTest {
        val recomposer = Recomposer(coroutineContext)
        val composition = Composition(object : AbstractApplier<Unit>(Unit) {
            override fun insertTopDown(index: Int, instance: Unit) = Unit
            override fun insertBottomUp(index: Int, instance: Unit) = Unit
            override fun move(from: Int, to: Int, count: Int) = Unit
            override fun remove(index: Int, count: Int) = Unit
            override fun onClear() = Unit
        }, recomposer)
        var videoOnly = false
        var initial = true
        fun render(pip: Boolean, fullScreen: Boolean) {
            composition.setContent {
                PipContent(pip, { videoOnly = true }) {
                    videoOnly = false
                    val full = rememberSaveable { mutableStateOf(false) }
                    val settings = rememberSaveable { mutableStateOf(false) }
                    val guide = rememberLazyListState(if (initial) 17 else 0, if (initial) 8 else 0)
                    if (!initial) {
                        assertEquals("full screen", fullScreen, full.value)
                        assertEquals("Settings", !fullScreen, settings.value)
                        assertEquals(17, guide.firstVisibleItemIndex)
                        assertEquals(8, guide.firstVisibleItemScrollOffset)
                    }
                    full.value = initial
                    settings.value = !initial
                }
            }
            assertEquals(pip, videoOnly)
        }
        try {
            render(false, true)
            initial = false
            render(true, true)
            render(false, true)
            render(true, false)
            render(false, false)
        } finally {
            composition.dispose()
            recomposer.cancel()
        }
    }

    @Test fun pipAspectRatioClampsToAndroidBounds() {
        assertEquals(16 to 9, pipAspectRatio(0, 0))
        val (hdNum, hdDen) = pipAspectRatio(1920, 1080)
        assertEquals(16.0 / 9.0, hdNum.toDouble() / hdDen, 0.01)
        val (wideNum, wideDen) = pipAspectRatio(4000, 1000)
        assertTrue(wideNum.toDouble() / wideDen <= 2.39)
        val (tallNum, tallDen) = pipAspectRatio(1000, 4000)
        assertTrue(tallNum.toDouble() / tallDen >= 1.0 / 2.39)
    }

    // RM-1
    @Test fun aClosingActivityIsNeverAskedForTheFloatingWindow() {
        class Closing(val finishing: Boolean, val destroyed: Boolean) : Activity() {
            override fun isFinishing() = finishing
            override fun isDestroyed() = destroyed
        }
        var asked = 0
        val gone = { asked++; throw IllegalStateException("setPictureInPictureParams: Can't find activity") }
        Closing(finishing = true, destroyed = false).pictureInPicture(gone)
        Closing(finishing = false, destroyed = true).pictureInPicture(gone)
        assertEquals("a finished activity is left alone", 0, asked)
        // Android can drop the activity before the app hears of it.
        Closing(finishing = false, destroyed = false).pictureInPicture(gone)
        assertEquals(1, asked)
        Closing(finishing = false, destroyed = false).pictureInPicture { asked++ }
        assertEquals("a living activity still gets the call", 2, asked)
    }

    // RB-5
    @Test fun typedLoginsSurviveTheFloatingWindowUntilSettingsIsClosed() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val app = TestApplication(folder.root)
        val network = object : NetworkMonitor {
            override fun start(onChange: (NetworkPathSnapshot) -> Unit) {}
            override fun stop() {}
        }
        val model = AntennaViewModel(app, network, FakeEngine { testScheduler.currentTime }.parts) {
            AppStreamRouter(app, it, countryUrl = "http://127.0.0.1:1/")
        }
        val recomposer = Recomposer(coroutineContext)
        val composition = Composition(object : AbstractApplier<Unit>(Unit) {
            override fun insertTopDown(index: Int, instance: Unit) = Unit
            override fun insertBottomUp(index: Int, instance: Unit) = Unit
            override fun move(from: Int, to: Int, count: Int) = Unit
            override fun remove(index: Int, count: Int) = Unit
            override fun onClear() = Unit
        }, recomposer)
        lateinit var form: RoutingSettingsController
        fun render(pip: Boolean) = composition.setContent {
            PipContent(pip, {}) { form = remember { model.routingForm() } }
        }
        try {
            render(false)
            form.selectProvider(ProviderKind.NORD)
            form.nordUsername = "typed-user"
            form.addCustomRow()
            render(true)
            render(false)
            assertEquals("the typed user name is still there", "typed-user", form.nordUsername)
            assertEquals(ProviderKind.NORD, form.provider)
            assertEquals(1, form.customRows.size)
            assertNull("nothing is stored before Save", model.router.store.settings.value.nordUsername)

            render(true)
            model.closeRoutingForm()
            render(false)
            assertEquals("closing Settings drops what was not saved", "", form.nordUsername)
            assertEquals(ProviderKind.NONE, form.provider)
        } finally {
            composition.dispose()
            recomposer.cancel()
            model.release()
            Dispatchers.resetMain()
        }
    }
}
