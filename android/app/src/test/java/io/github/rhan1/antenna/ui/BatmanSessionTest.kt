package io.github.rhan1.antenna.ui

import io.github.rhan1.antenna.core.BatmanSlot
import io.github.rhan1.antenna.core.NetworkPathSnapshot
import io.github.rhan1.antenna.core.Seed
import io.github.rhan1.antenna.player.*
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.ui.design.closeWall
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

@OptIn(ExperimentalCoroutinesApi::class)
class BatmanSessionTest {
    @get:Rule val folder = TemporaryFolder()
    private val clock = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(clock)
    private val single = FakeEngine { clock.currentTime }
    private val engines = List(2) { FakeEngine { clock.currentTime } }
    private val network = WallNetwork()
    private lateinit var model: AntennaViewModel
    private lateinit var wall: BatmanSession
    private val slots = Seed.channels.take(2).mapIndexed { i, channel -> BatmanSlot(i, channel.id, "US", "en", true) }

    private class WallNetwork : NetworkMonitor {
        var online = true
        var listener: ((NetworkPathSnapshot) -> Unit)? = null
        override fun start(onChange: (NetworkPathSnapshot) -> Unit) { listener = onChange }
        override fun stop() { listener = null }
        override fun isOnline() = online
        fun publish(up: Boolean) {
            online = up
            listener?.invoke(NetworkPathSnapshot(up, listOf("wifi")))
        }
    }

    @Before fun begin() {
        Dispatchers.setMain(dispatcher)
        val app = TestApplication(folder.root)
        model = AntennaViewModel(app, WallNetwork(), single.parts) { AppStreamRouter(app, it, countryUrl = "http://127.0.0.1:1/") }
        wall = BatmanSession(app, model, CoroutineScope(dispatcher), 2, 320, 180, false, slots,
            network = network, now = { clock.currentTime }, parts = { engines[it].parts })
        clock.runCurrent()
    }

    @After fun end() {
        wall.release()
        model.release()
        Dispatchers.resetMain()
    }

    private fun pass(ms: Long) { clock.advanceTimeBy(ms); clock.runCurrent() }

    @Test fun outageKeepsChannelsAndReloadsEveryTileOnce() {
        engines.last().pictureArrives()
        network.online = false
        engines.first().fails(connectionError())
        pass(1000) // the watchdog fires before the network callback
        network.publish(false)
        pass(44_000)
        assertEquals(slots, wall.slots.toList())
        assertEquals(listOf(1, 1), engines.map { it.opened.size })
        network.publish(true)
        network.publish(true)
        pass(1000)
        assertEquals(listOf(2, 2), engines.map { it.opened.size })
        assertEquals(slots.map { it.id }, wall.players.map { it.state.value.channel?.id })
        wall.stop()
        assertNull(network.listener)
        network.publish(false)
        wall.start()
        pass(31_000)
        assertEquals(listOf(2, 2), engines.map { it.opened.size })
        network.publish(true)
        assertEquals(listOf(3, 3), engines.map { it.opened.size })
        wall.release()
        assertNull(network.listener)
    }

    @Test fun exhaustedTileRetriesAfterTwoMinutes() {
        engines.last().pictureArrives()
        engines.first().fails(httpError(404))
        pass(1000)
        pass(119_999)
        assertEquals(1, engines.first().opened.size)
        pass(1)
        assertEquals(2, engines.first().opened.size)
        assertEquals(1, engines.last().opened.size)
        assertEquals(slots.first().id, wall.players.first().state.value.channel?.id)
        engines.first().fails(httpError(404))
        pass(1000)
        wall.choose(0, Seed.channels.last().id)
        engines.first().pictureArrives()
        pass(120_000)
        assertEquals(3, engines.first().opened.size)
        assertEquals(Seed.channels.last().id, wall.players.first().state.value.channel?.id)
    }

    @Test fun closingWallRestartsEvenAnUnavailableChannelOnce() {
        model.start()
        model.play(Seed.channels.first())
        repeat(4) { single.fails(httpError(404)); if (it < 3) pass(1000) }
        assertTrue(model.player.state.value.status is PlaybackStatus.Unavailable)
        repeat(2) {
            val before = single.opened.size
            model.enterWall()
            model.closeWall(model::exitWall)
            assertEquals(before + 1, single.opened.size)
            assertEquals(Seed.channels.first().id, model.player.state.value.channel?.id)
            single.pictureArrives()
        }
    }

    @Test fun enlargingTransfersSoundAndShrinkingKeepsIt() {
        wall.sound(1)
        assertEquals(listOf(0f, 1f), engines.map { it.volume })
        wall.enlarge(0)
        assertEquals(listOf(1f, 0f), engines.map { it.volume })
        wall.enlarge(null)
        assertEquals(listOf(1f, 0f), engines.map { it.volume })
        wall.enlarge(0)
        assertEquals(listOf(1f, 0f), engines.map { it.volume })
        wall.enlarge(null)
        wall.sound(0)
        assertEquals(listOf(0f, 0f), engines.map { it.volume })
        wall.enlarge(1)
        assertEquals(listOf(0f, 1f), engines.map { it.volume })
    }

    @Test fun goingBackFromAMutedLargeTileStaysMuted() {
        wall.enlarge(0)
        wall.sound(0)
        wall.enlarge(null)
        assertEquals(listOf(0f, 0f), engines.map { it.volume })
    }

    @Test fun hiddenTilesStayAtLowestBitrateUntilRestored() {
        engines.forEach { it.pictureArrives() }
        wall.enlarge(0)
        assertTrue(engines.first().selector.parameters.forceHighestSupportedBitrate)
        val hidden = engines.last()
        assertEquals(600_000, hidden.selector.parameters.maxVideoBitrate)
        hidden.runsDry()
        hidden.pictureArrives()
        pass(65_000)
        assertEquals(600_000, hidden.selector.parameters.maxVideoBitrate)
        wall.enlarge(null)
        assertEquals(Int.MAX_VALUE, hidden.selector.parameters.maxVideoBitrate)
        assertFalse(engines.first().selector.parameters.forceHighestSupportedBitrate)
    }
}
