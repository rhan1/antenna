package io.github.rhan1.antenna

import android.content.res.Configuration
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.player.FakeEngine
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.TestApplication
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.ui.AntennaViewModel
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

    @Test fun pipLogicEntersOnlyWhenPlayingSingleChannelAndOffUntilApproved() {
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
            assertFalse("off by default until picture is approved", PICTURE_IN_PICTURE_ENABLED)
            assertFalse("idle never enters PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            model.start()
            model.play(channel)
            clock.runCurrent()
            assertFalse("loading without picture does not enter PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            engine.pictureArrives()
            clock.runCurrent()
            assertFalse("stays off while approval constant is false", shouldEnterPictureInPicture(model.player.state.value))
            assertTrue("playing single channel enters PiP when enabled", shouldEnterPictureInPicture(model.player.state.value, enabled = true))
            assertFalse("already in PiP does not re-enter", shouldEnterPictureInPicture(model.player.state.value, enabled = true, alreadyInPip = true))
            assertFalse("unsupported device does not enter PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true, supported = false))

            engine.otherAppTakesTheSound()
            clock.runCurrent()
            assertFalse("paused by another app does not enter PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            model.reload()
            engine.pictureArrives()
            clock.runCurrent()
            assertTrue(shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            model.enterWall()
            clock.runCurrent()
            assertFalse("Batman wall open never enters PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            model.exitWall()
            engine.pictureArrives()
            clock.runCurrent()
            assertTrue("after leaving wall and resuming playback, PiP is allowed again", shouldEnterPictureInPicture(model.player.state.value, enabled = true))

            model.stop()
            clock.runCurrent()
            assertFalse("stopped player does not enter PiP", shouldEnterPictureInPicture(model.player.state.value, enabled = true))
        } finally {
            model.release()
            Dispatchers.resetMain()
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
}
