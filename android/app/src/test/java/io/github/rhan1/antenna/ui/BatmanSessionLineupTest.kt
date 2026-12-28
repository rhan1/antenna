package io.github.rhan1.antenna.ui

import androidx.compose.runtime.*
import androidx.compose.runtime.snapshots.Snapshot
import io.github.rhan1.antenna.core.*
import io.github.rhan1.antenna.data.CatalogSnapshotCodec
import io.github.rhan1.antenna.data.CatalogStore
import io.github.rhan1.antenna.player.*
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.ui.design.rememberWallSession
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The tablet's 16 tiles with the shipped lineup in a saved channel list. */
@OptIn(ExperimentalCoroutinesApi::class)
class BatmanSessionLineupTest {
    @get:Rule val folder = TemporaryFolder()
    private val clock = TestCoroutineScheduler()
    private val dispatcher = StandardTestDispatcher(clock)
    private lateinit var app: TestApplication
    private lateinit var model: AntennaViewModel
    private lateinit var engines: List<FakeEngine>
    private val walls = mutableListOf<BatmanSession>()
    private val failed = mutableSetOf<String>()
    private val replaced = mutableMapOf<Int, String>()
    private val defaults = BatmanLineup.resolve(16, isPlayable = { true }).slots.map { it.id }

    private object Online : NetworkMonitor {
        override fun start(onChange: (NetworkPathSnapshot) -> Unit) = Unit
        override fun stop() = Unit
        override fun isOnline() = true
    }

    @Before fun begin() {
        Dispatchers.setMain(dispatcher)
        app = TestApplication(folder.root)
        val ids = BatmanLineup.defaultEntries.map { it.id } + listOf("CustomA.xx@SD", "CustomB.xx@SD")
        val now = System.currentTimeMillis()
        val catalog = Catalog(ids.map { Channel(it, it, country = "US", streams = listOf(StreamSource("https://stream.test/$it"))) }, fetchedAtMillis = now)
        File(app.filesDir, "catalog").mkdirs()
        File(app.filesDir, "catalog/built-v2.bin").outputStream().buffered().use {
            CatalogSnapshotCodec.write(CatalogStore.Snapshot(catalog, DirectoryData(details = mapOf("CustomA.xx@SD" to ChannelDetails(languages = listOf(DirectoryNamedCode("fra", "French"), DirectoryNamedCode("eng", "English")))),
                fetchedAtMillis = now)), it)
        }
        model = AntennaViewModel(app, Online, FakeEngine { clock.currentTime }.parts) { AppStreamRouter(app, it, countryUrl = "http://127.0.0.1:1/") }
        runBlocking { model.repository.start() }
    }

    @After fun end() {
        walls.forEach { it.release() }
        model.release()
        Dispatchers.resetMain()
    }

    private fun pass(ms: Long) { clock.advanceTimeBy(ms); clock.runCurrent() }
    /** A wall as the screen builds it: a new one after a turn of the tablet keeps [failed] and [replaced]. */
    private fun open(): BatmanSession {
        walls.lastOrNull()?.release()
        engines = List(16) { FakeEngine { clock.currentTime } }
        return BatmanSession(app, model, CoroutineScope(dispatcher), 16, 320, 180, true, network = Online,
            now = { clock.currentTime }, parts = { engines[it].parts }, failed = failed, replaced = replaced).also {
            walls += it
            clock.runCurrent()
            engines.forEach(FakeEngine::pictureArrives)
            clock.runCurrent()
        }
    }
    private val BatmanSession.ids get() = slots.map { it?.id }
    private fun List<String>.with(vararg changes: Pair<Int, String>) = toMutableList().also { list -> changes.forEach { (i, id) -> list[i] = id } }
    private fun dies(index: Int) { engines[index].runsDry(); pass(25_000); engines[index].pictureArrives() }

    // tablet-26
    // tablet half of batman-16
    @Test fun aPickedChannelIsCaptionedInItsDirectoryLanguage() {
        val wall = open()
        wall.choose(0, "CustomA.xx@SD"); wall.choose(1, "CustomB.xx@SD"); clock.runCurrent()
        assertEquals("fr", wall.captionLanguage(0))
        assertNull("no listed language: no captions, never the tablet's own", wall.captionLanguage(1))
        assertEquals(BatmanLineup.defaultEntries.first { it.id == wall.slots[2]?.id }.language, wall.captionLanguage(2))
    }

    @Test fun pickingAChannelOfAnotherTileMovesIt() {
        val wall = open()
        assertEquals(defaults, wall.ids)
        wall.choose(9, defaults[3])
        val moved = defaults.with(9 to defaults[3], 3 to "SkyNews.ie@SD")
        assertEquals(moved, wall.ids)
        assertEquals("only the two tiles load again", List(16) { if (it == 3 || it == 9) 2 else 1 }, engines.map { it.opened.size })
        assertEquals("the next opening shows the same wall", moved, open().ids)
    }

    @Test fun movingAPickGivesItsOldTileTheDefaultBack() {
        val wall = open()
        wall.choose(1, "CustomA.xx@SD")
        wall.choose(9, "CustomA.xx@SD")
        assertEquals(defaults.with(9 to "CustomA.xx@SD"), wall.ids)
        assertEquals(mapOf(9 to "CustomA.xx@SD"), model.prefs.batmanOverrides)
        wall.choose(9, "CustomA.xx@SD")
        assertEquals(defaults.with(9 to "CustomA.xx@SD"), wall.ids)
    }

    @Test fun oldTileGetsASpareCountryWhenItsCountryHasNoOther() {
        val wall = open()
        wall.choose(9, defaults[2])
        val moved = defaults.with(9 to defaults[2], 2 to "NHKWorldJapan.jp@HD")
        assertEquals(moved, wall.ids)
        assertEquals("the next opening shows the same wall", moved, open().ids)
    }

    // batman-1
    @Test fun deadChannelsStayAwayAndNoOtherTileMoves() {
        val wall = open()
        dies(4) // France: the same channel's other listing comes first
        dies(7) // Ukraine, which has none
        val repaired = defaults.with(4 to "France24.fr@French", 7 to "NHKWorldJapan.jp@HD")
        assertEquals(repaired, wall.ids)
        wall.choose(0, "CustomB.xx@SD")
        assertEquals(repaired.with(0 to "CustomB.xx@SD"), wall.ids)
        val turned = open()
        assertEquals(repaired.with(0 to "CustomB.xx@SD"), turned.ids)
        turned.reset()
        assertEquals(defaults, turned.ids)
    }

    /** The screen's own rule for its session, composed without a screen: [show] is a turn, a new size or a step-down. */
    private inner class Screen {
        private var size by mutableStateOf(Triple(16, 320, 180))
        private val frames = BroadcastFrameClock()
        private val recomposer = Recomposer(dispatcher + frames)
        private val nodes = object : AbstractApplier<Unit>(Unit) {
            override fun insertTopDown(index: Int, instance: Unit) = Unit
            override fun insertBottomUp(index: Int, instance: Unit) = Unit
            override fun remove(index: Int, count: Int) = Unit
            override fun move(from: Int, to: Int, count: Int) = Unit
            override fun onClear() = Unit
        }
        private val composition = Composition(nodes, recomposer)
        lateinit var wall: BatmanSession
        init {
            CoroutineScope(dispatcher + frames).launch { recomposer.runRecomposeAndApplyChanges() }
            composition.setContent {
                val (tiles, width, height) = size
                wall = rememberWallSession(tiles, width, height) { from ->
                    engines = List(tiles) { FakeEngine { clock.currentTime } }
                    BatmanSession(app, model, CoroutineScope(dispatcher), tiles, width, height, false, network = Online,
                        now = { clock.currentTime }, parts = { engines[it].parts }, failed = failed, replaced = replaced, from = from).also { walls += it }
                }
            }
            settle()
        }
        private fun settle() {
            clock.runCurrent()
            engines.forEach(FakeEngine::pictureArrives)
            clock.runCurrent()
        }
        fun show(tiles: Int, width: Int, height: Int) {
            size = Triple(tiles, width, height)
            Snapshot.sendApplyNotifications()
            clock.runCurrent()
            frames.sendFrame(clock.currentTime)
            settle()
        }
        fun close() { composition.dispose(); recomposer.cancel(); clock.runCurrent() }
    }
    private val heard get() = engines.indices.filter { engines[it].volume > 0f }
    private fun fullQuality() = engines.indices.filter { engines[it].selector.parameters.forceHighestSupportedBitrate }

    // tablet-19
    @Test fun aTurnWithTheSameNumberOfTilesOpensNoChannelAgain() {
        val screen = Screen()
        screen.wall.choose(3, "CustomA.xx@SD"); clock.runCurrent()
        screen.wall.sound(5)
        val before = screen.wall.ids
        val opened = engines.map { it.opened.size }
        screen.show(16, 180, 320)
        assertEquals("no channel opens again", opened, engines.map { it.opened.size })
        assertEquals("one wall", 1, walls.size)
        assertEquals(before, screen.wall.ids)
        assertEquals("the heard tile stays heard", listOf(5), heard)
        assertEquals("the picture fits the new tile", List(16) { 569 to 320 }, engines.map { it.selector.parameters.run { viewportWidth to viewportHeight } })
        screen.close()
    }

    @Test fun aTurnKeepsTheLargeTileAtFullQuality() {
        val screen = Screen()
        screen.wall.enlarge(6)
        screen.wall.sound(6) // muted by a tap
        screen.show(16, 180, 320)
        assertEquals(6, screen.wall.enlarged)
        assertEquals(listOf(6), fullQuality())
        assertEquals("muted stays muted", emptyList<Int>(), heard)
        screen.wall.enlarge(null)
        assertEquals("small again, in the new size", 569, engines[6].selector.parameters.viewportWidth)
        screen.close()
    }

    @Test fun anotherNumberOfTilesTakesChannelsAndSoundAlong() {
        val screen = Screen()
        val sixteen = screen.wall.ids
        screen.wall.sound(14)
        screen.show(12, 370, 154)
        assertEquals(sixteen.take(11) + sixteen[14], screen.wall.ids)
        assertEquals("the heard channel is now tile 11", listOf(11), heard)
        screen.show(16, 320, 180)
        assertEquals("room for all again: the usual wall", sixteen, screen.wall.ids)
        assertEquals("and the sound is back on its tile", listOf(14), heard)
        screen.close()
    }

    @Test fun aPickAfterAStepDownSurvivesATurn() {
        val screen = Screen()
        screen.wall.sound(14)
        screen.show(12, 370, 154)
        screen.wall.choose(4, "CustomB.xx@SD"); clock.runCurrent()
        val picked = screen.wall.ids
        screen.show(12, 462, 246)
        assertEquals(picked, screen.wall.ids)
        assertEquals("CustomB.xx@SD", screen.wall.ids[4])
        assertEquals(listOf(11), heard)
        screen.close()
    }

    @Test fun theLargeTileStaysLargeWhenTheNumberChanges() {
        val screen = Screen()
        val sixteen = screen.wall.ids
        screen.wall.enlarge(14)
        screen.wall.sound(14) // muted by a tap
        screen.show(12, 370, 154)
        assertEquals(11, screen.wall.enlarged)
        assertEquals(sixteen[14], screen.wall.ids[11])
        assertEquals(listOf(11), fullQuality())
        assertEquals("muted stays muted", emptyList<Int>(), heard)
        screen.show(16, 320, 180)
        assertEquals(14, screen.wall.enlarged)
        assertEquals(listOf(14), fullQuality())
        screen.close()
    }

    @Test fun theHeardChannelStaysWhenAPickHasItsPlaceInTheLineup() {
        val screen = Screen()
        engines[1].runsDry(); clock.runCurrent()
        screen.show(12, 370, 154) // tile 1 was not playing: the others move up
        assertEquals(defaults[4], screen.wall.ids[3])
        screen.wall.choose(4, "CustomA.xx@SD"); clock.runCurrent()
        screen.wall.sound(3)
        screen.show(16, 320, 180)
        assertEquals("CustomA.xx@SD", screen.wall.ids[4])
        assertEquals(listOf(defaults[4]), heard.map { screen.wall.ids[it] })
        screen.close()
    }

    @Test fun everyWallReleasesItsPlayersOnce() {
        val screen = Screen()
        val sixteen = engines
        screen.show(16, 180, 320)
        assertEquals(0, sixteen.sumOf { it.releases })
        screen.show(12, 370, 154)
        val twelve = engines
        assertEquals(List(16) { 1 }, sixteen.map { it.releases })
        assertEquals(0, twelve.sumOf { it.releases })
        screen.close()
        assertEquals(List(16) { 1 }, sixteen.map { it.releases })
        assertEquals(List(12) { 1 }, twelve.map { it.releases })
    }
}
