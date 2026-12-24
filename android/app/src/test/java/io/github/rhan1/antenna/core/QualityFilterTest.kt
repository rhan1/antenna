package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.data.AvailabilityStore
import java.nio.file.Files
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test

class QualityFilterTest {
    @Test fun labels() {
        listOf("2160p" to 2160, "2160i" to 2160, "2160" to 2160, "4K" to 2160, "4k" to 2160, "UHD" to 2160, "4K UHD" to 2160, "8K" to 4320, "1080i" to 1080, "1080p" to 1080, "1080p50" to 1080, "1080p60" to 1080, "FHD" to 1080, "Full HD" to 1080, "720p" to 720, "720p50" to 720, " HD " to 720, "576i" to 576, "480p" to 480, "360p" to 360, null to 0, "" to 0, "auto" to 0, "garbage" to 0).forEach { (label, expected) -> assertEquals(label, expected, QualityLabel.lines(label)) }
    }
    @Test fun playlists() {
        val body = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720\na\n#EXT-X-STREAM-INF:RESOLUTION=3840x2160,BANDWIDTH=3\nb\n#EXT-X-STREAM-INF:RESOLUTION=1920x1080\nc"
        assertEquals(3840 to 2160, PlaylistResolution.maxResolution(body))
        assertNull(PlaylistResolution.maxResolution("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=3\na"))
        assertNull(PlaylistResolution.maxResolution("#EXTM3U\n#EXTINF:3,\na.ts"))
    }
    @Test fun filtering() {
        fun channel(id: String, quality: String?, category: String) = Channel(id, id, categories = listOf(category), streams = listOf(StreamSource("https://example.org/$id", quality = quality)))
        val rows = listOf(channel("overstated", "2160p", "movies"), channel("understated", "720p", "movies"), channel("unknown", null, "movies"), channel("sports", "2160p", "sports"))
        val data = DirectoryData(); val index = DirectoryIndex.build(rows, data, emptyList())
        val verified: (Channel) -> Int? = { if (it.id in setOf("overstated", "understated")) 1080 else null }
        fun filtered(filter: GuideFilterState) = DirectoryFilter.apply(rows, filter, data, index, emptyList(), verified) { false }.map { it.id }
        assertEquals(listOf("sports"), filtered(GuideFilterState(minQualityLines = 2160)))
        assertEquals(listOf("overstated", "understated"), filtered(GuideFilterState(category = "movies", minQualityLines = 1080)))
        assertFalse("unknown" in filtered(GuideFilterState(minQualityLines = 720)))
        assertTrue(effectiveQuality(rows[0], verified).verified)
        assertFalse(effectiveQuality(rows[3], verified).verified)
    }
    @Test fun emptyText() {
        listOf(QualityTier.FOUR_K to "4K", QualityTier.FULL_HD to "Full HD", QualityTier.HD to "HD").forEach { (tier, word) ->
            assertEquals("No $word channels in this category yet", qualityEmptyText(tier, true))
            assertEquals("No $word channels match these filters yet", qualityEmptyText(tier, false))
        }
    }
    @Test fun storePersistsAndReadsOldRecords() = runBlocking {
        val root = Files.createTempDirectory("quality-test").toFile()
        try {
            val oldDir = root.resolve("old").apply { mkdirs() }
            oldDir.resolve("availability.json").writeText("""{"old":{"status":"OK","checkedAt":${System.currentTimeMillis()}}}""")
            val old = Channel("old", "Old", streams = listOf(StreamSource("https://example.org/old")))
            assertEquals(StreamStatus.OK, AvailabilityStore(oldDir).availability(old).first().status)
            assertNull(AvailabilityStore(oldDir).verifiedLines(old))
            MockWebServer().use { server ->
                server.enqueue(MockResponse().setBody("#EXTM3U\n" + "# padding\n".repeat(7000) + "#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1920x1080\na")); server.start()
                val channel = Channel("one", "One", streams = listOf(StreamSource(server.url("/master").toString())))
                val store = AvailabilityStore(root.resolve("new"))
                store.probe(listOf(channel)); withTimeout(10000) { store.updates.first { it > 0 } }
                assertEquals(1080, store.verifiedLines(channel))
                store.save()
                assertEquals(1080, AvailabilityStore(root.resolve("new")).verifiedLines(channel))
                store.retainChannels(emptyList()); assertNull(store.verifiedLines(channel))
            }
        } finally { root.deleteRecursively() }
    }
}
