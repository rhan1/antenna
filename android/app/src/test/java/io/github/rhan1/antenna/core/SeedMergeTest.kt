package io.github.rhan1.antenna.core

import org.junit.Assert.assertEquals
import org.junit.Test

class SeedMergeTest {
    @Test fun mergeKeepsFirstLaunchAbsorbsFeedsAndRemovesDuplicateSeedUrls() {
        val seed = Seed.channels.first()
        val first = Channel(Seed.FIRST_LAUNCH_CHANNEL_ID, "Plus", streams = listOf(StreamSource("https://example.org/plus.m3u8")))
        val matched = Channel("BloombergTV.us@US", "US", logoUrl = "https://example.org/logo.png", streams = listOf(StreamSource(seed.streams.first().url), StreamSource("https://example.org/fallback.m3u8")))
        val duplicate = Channel("duplicate@main", "Duplicate", streams = listOf(StreamSource(seed.streams.first().url.replace("www.", ""))))
        val result = Seed.merge(listOf(seed), Catalog(listOf(matched, duplicate, first)))
        assertEquals(listOf(first.id, seed.id), result.channels.map { it.id })
        assertEquals(listOf(seed.streams.first().url, "https://example.org/fallback.m3u8"), result.channels[1].streams.map { it.url })
        assertEquals("https://example.org/logo.png", result.channels[1].logoUrl)
    }
}
