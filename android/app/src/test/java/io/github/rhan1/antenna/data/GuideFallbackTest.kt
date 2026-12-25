package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.GuideMap
import io.github.rhan1.antenna.core.StreamSource
import io.github.rhan1.antenna.player.TestApplication
import java.io.File
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Tests the real AntennaRepository and GuideStore with saved guide files; nothing is downloaded. */
class GuideFallbackTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun nextSourceContinuesWhereTheFirstOneEnds() = runBlocking {
        val app = TestApplication(folder.root)
        val hour = 3_600_000L
        val base = System.currentTimeMillis() / hour * hour
        val stamp = DateTimeFormatter.ofPattern("yyyyMMddHHmmss").withZone(ZoneOffset.UTC)
        fun time(half: Int) = stamp.format(Instant.ofEpochMilli(base + half * hour / 2)) + " +0000"
        fun save(code: String, vararg shows: Triple<String, Int, Int>) =
            File(app.filesDir, "guides/$code.xml").apply { parentFile?.mkdirs() }.writeText(
                shows.joinToString("", "<tv>", "</tv>") { (title, start, stop) ->
                    """<programme channel="ID" start="${time(start)}" stop="${time(stop)}"><title>$title</title></programme>"""
                })
        save("SG", Triple("First 0", 0, 2), Triple("First 1", 2, 4))
        save("PU", Triple("Second 0", 0, 3), Triple("Second 1:30", 3, 6), Triple("Second 3", 6, 8))
        save("PG", Triple("Third 2", 4, 7), Triple("Third 4", 8, 10))
        val repo = AntennaRepository(app, online = { false })
        AntennaRepository::class.java.getDeclaredField("guideMap").apply { isAccessible = true }
            .set(repo, GuideMap(listOf("SG", "PU", "PG").map {
                GuideMap.Row("BloombergTV.us", "Plus", it, "ID")
            }))
        val plus = Channel("BloombergTV.us@Plus", "Plus", streams = listOf(StreamSource("https://example.org/a.m3u8")), iptvChannelId = "BloombergTV.us")

        val all = repo.programs(plus, base, base + 12 * hour)
        assertEquals(listOf("First 0", "First 1", "Second 1:30", "Second 3", "Third 4"), all.map { it.title })
        assertEquals(listOf(0L, 1L, 2L, 3L, 4L), all.map { (it.startMillis - base) / hour })
    }
}
