package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.IOException

class GuideListUpdateTest {
    @get:Rule val folder = TemporaryFolder()
    private var time = 1_800_000_000_000L
    private var asked = 0
    private var builtIn = list("2026-12-26T08:00Z")

    private fun list(date: String, rows: Int = 1200, address: String = "https://www.open-epg.com/files/moved.xml.gz"): String {
        val guides = (0 until rows).joinToString(",") { """{"iptvChannel":"C$it.us","feed":null,"source":"oepg-moved","sourceChannel":"c$it","method":"name"}""" }
        return """{"generated":"$date","sources":{"oepg-moved":"$address"},"guides":[$guides]}"""
    }
    private fun update(answer: String?) = GuideListUpdate(folder.root, { builtIn.byteInputStream() }, { time }) { url ->
        assertEquals(GuideListUpdate.ADDRESS, url); asked++; answer ?: throw IOException()
    }

    @Test fun aNewerListIsUsedFromTheNextStartWithItsOwnAddresses() {
        assertTrue(update(list("2027-01-02T05:00Z", rows = 1300)).refresh())
        val map = update(null).load()
        assertEquals(1300, map.rows.size)
        assertEquals("https://www.open-epg.com/files/moved.xml.gz", map.addresses["oepg-moved"])
        builtIn = list("2027-02-01T05:00Z")
        assertEquals("a later app brings a newer list", 1200, update(null).load().rows.size)
    }

    @Test fun anOldBrokenOrTinyListAndNoAnswerChangeNothing() {
        for (answer in listOf(list("2026-12-26T08:00Z", 1300), list("2026-12-01T08:00Z", 1300), list("2027-01-02T05:00Z", 20), list("2027-01-02T05:00Z", 1300).dropLast(40), "<html>", null)) {
            assertFalse(update(answer).refresh())
            assertEquals(1200, update(null).load().rows.size)
            time += 48 * 3_600_000L
        }
    }

    @Test fun asksOnceADayAndAgainAtOnceAfterNoAnswer() {
        update(null).refresh(); assertEquals(1, asked)
        update(builtIn).refresh(); assertEquals(2, asked)
        time += 23 * 3_600_000L; update(builtIn).refresh(); assertEquals(2, asked)
        time += 2 * 3_600_000L; update(builtIn).refresh(); assertEquals(3, asked)
    }

    @Test fun addressesStayOnTheKnownSites() {
        for (bad in listOf("http://www.open-epg.com/a.xml.gz", "https://example.com/a.xml.gz", "file:///etc/passwd", "https://i.mjh.nz@example.com/a"))
            assertFalse(bad, GuideListUpdate.isKnownSite(bad))
        assertTrue(GuideMap.parse(list("2027-01-02T05:00Z", address = "https://example.com/a.xml.gz")).addresses.isEmpty())
    }

    @Test fun aListWithoutADateStillLoads() =
        assertEquals("X.us", GuideMap.parse("""[{"iptvChannel":"X.us","source":"O","sourceChannel":"x"}]""").rows.single().iptvChannel)
}
