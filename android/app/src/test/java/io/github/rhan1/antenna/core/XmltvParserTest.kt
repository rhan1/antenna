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
        assertEquals("Details", programs[0].description)
        assertEquals("Subtitle", programs[1].subtitle)
        val clock = Instant.parse("2026-01-01T00:30:00Z").toEpochMilli()
        val (now, next) = GuideSchedule.nowNext(programs, clock)
        assertEquals("First", now?.title); assertEquals("Second", next?.title)
    }
    @Test fun recoversProgrammesAfterMalformedMarkup() {
        val xml = requireNotNull(javaClass.getResource("/fixtures/guide.xml")).readText()
        val malformed = xml.replace("<tv>", "<tv><invalid attr=>")
        assertEquals(listOf("First", "Second"), GuideXMLTVParser.parse(malformed.toByteArray())["one"]?.map { it.title })
    }
    @Test fun decodesEntitiesAndCdata() {
        val xml = """<tv><programme channel="one" start="20260101000000 +0000" stop="20260101010000 +0000"><title>A &amp; B</title><desc><![CDATA[Less < More]]></desc><episode-num system="onscreen">E3</episode-num></programme></tv>"""
        val program = GuideXMLTVParser.parse(xml.toByteArray())["one"]!!.single()
        assertEquals("A & B", program.title)
        assertEquals("Less < More", program.description)
        assertEquals("E3", program.episode)
    }
    @Test fun streamsCompressedGuideAndFiltersChannels() {
        val xml = """<tv><!-- extra ---><programme channel="drop" start="20260101000000 +0000" stop="20260101010000 +0000"><title>Ignored &amp; <![CDATA[</programme>]]]></title></programme><programme channel="keep" start="20260101240000 +0000" stop="20260102010000 +0000"><title>Kept &amp; <![CDATA[Raw &amp; Tag [x]]]></title><category>News</category><category>News</category><icon src="https://example.org/i.png" /></programme></tv>"""
        val parsed = GuideXMLTVParser.parse(GuideGzip.openStream(xml.byteInputStream()), channels = setOf("keep"))
        assertEquals(setOf("keep"), parsed.keys)
        val program = parsed["keep"]!!.single()
        assertEquals("Kept & Raw &amp; Tag [x]", program.title)
        assertEquals(Instant.parse("2026-01-02T00:00:00Z").toEpochMilli(), program.startMillis)
        assertEquals(listOf("News"), program.categories)
        assertEquals("https://example.org/i.png", program.iconUrl)
    }
    @Test fun parseDateIsThreadSafeAndFast() {
        val failure = java.util.concurrent.atomic.AtomicReference<Throwable>()
        val threads = (0 until 4).map { t ->
            Thread {
                runCatching {
                    val expected = Instant.parse("2026-01-01T0${t}:00:00Z").toEpochMilli()
                    repeat(500) {
                        assertEquals(expected, GuideXMLTVParser.parseDate("202601010${t}0000 +0000"))
                    }
                }.onFailure { failure.compareAndSet(null, it) }
            }
        }
        threads.forEach { it.start() }
        threads.forEach { it.join() }
        failure.get()?.let { throw it }
    }
}
