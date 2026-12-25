package io.github.rhan1.antenna.ui

import io.github.rhan1.antenna.core.*
import io.github.rhan1.antenna.data.CatalogSnapshotCodec
import io.github.rhan1.antenna.data.CatalogStore
import io.github.rhan1.antenna.player.*
import io.github.rhan1.antenna.routing.AppStreamRouter
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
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
        wall.choose(9, defaults[1])
        val moved = defaults.with(9 to defaults[1], 1 to "MilenioTelevision.mx@SD")
        assertEquals(moved, wall.ids)
        assertEquals("only the two tiles load again", List(16) { if (it == 1 || it == 9) 2 else 1 }, engines.map { it.opened.size })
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
}
