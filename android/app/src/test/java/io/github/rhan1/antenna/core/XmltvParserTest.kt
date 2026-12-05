package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.core.guide.GuideGzip
import io.github.rhan1.antenna.core.guide.GuideXMLTVParser
import io.github.rhan1.antenna.core.guide.GuideSchedule
import java.time.Instant
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class XmltvParserTest {
    @Test fun parsesOffsetsAndGzip() {
        val bytes = requireNotNull(javaClass.getResourceAsStream("/fixtures/guide.xml")).readBytes()
        val compressed = requireNotNull(javaClass.getResourceAsStream("/fixtures/guide.xml.gz")).readBytes()
        assertArrayEquals(bytes, GuideGzip.decompress(bytes)); assertArrayEquals(bytes, GuideGzip.decompress(compressed))
        val programs = GuideXMLTVParser.parse(GuideGzip.decompress(compressed))["one"]!!
        assertEquals(listOf("First", "Second"), programs.map { it.title })
        assertEquals(Instant.parse("2026-01-01T00:00:00Z").toEpochMilli(), programs[0].startMillis)
        assertEquals(Instant.parse("2026-01-01T01:00:00Z").toEpochMilli(), programs[1].startMillis)
        assertEquals("S1 E2", programs[0].episode)
        val clock = Instant.parse("2026-01-01T00:30:00Z").toEpochMilli()
        val (now, next) = GuideSchedule.nowNext(programs, clock)
        assertEquals("First", now?.title); assertEquals("Second", next?.title)
    }
}
