package io.github.rhan1.antenna.core.guide

import java.io.ByteArrayInputStream
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.zip.GZIPInputStream
import javax.xml.parsers.SAXParserFactory
import org.xml.sax.Attributes
import org.xml.sax.helpers.DefaultHandler

/** Dates are UTC milliseconds from the epoch. */
data class GuideProgram(val title: String, val startMillis: Long, val stopMillis: Long, val description: String? = null, val episode: String? = null, val categories: List<String> = emptyList(), val iconUrl: String? = null, val subtitle: String? = null)
object GuideGzip {
    fun decompress(data: ByteArray): ByteArray = if (data.size >= 2 && data[0] == 0x1f.toByte() && data[1] == 0x8b.toByte()) GZIPInputStream(ByteArrayInputStream(data)).use { it.readBytes() } else data
}
object GuideXMLTVParser {
    fun parseDate(value: String): Long? = runCatching {
        val text = value.trim(); val normalized = if (text.contains(' ')) text else "$text +0000"
        SimpleDateFormat("yyyyMMddHHmmss Z", Locale.US).apply { isLenient = false; timeZone = TimeZone.getTimeZone("UTC") }.parse(normalized)?.time
    }.getOrNull()
    fun parse(data: ByteArray, channels: Set<String>? = null): Map<String, List<GuideProgram>> {
        val result = linkedMapOf<String, MutableList<GuideProgram>>()
        val handler = object : DefaultHandler() {
            var channel: String? = null; var start: Long? = null; var stop: Long? = null
            var title: String? = null; var desc: String? = null; var subtitle: String? = null; var icon: String? = null
            var categories = mutableListOf<String>(); var episodes = mutableListOf<Pair<String?, String>>(); var system: String? = null
            var active: String? = null; var text = StringBuilder(); var depth = 0
            override fun startElement(uri: String?, localName: String?, qName: String, attributes: Attributes) {
                if (qName == "programme") {
                    channel = attributes.getValue("channel")?.takeIf { channels == null || it in channels }; start = attributes.getValue("start")?.let(::parseDate); stop = attributes.getValue("stop")?.let(::parseDate)
                    title = null; desc = null; subtitle = null; icon = null; categories = mutableListOf(); episodes = mutableListOf(); depth = 1
                } else if (depth > 0) {
                    if (depth == 1) {
                        if (qName in listOf("title", "sub-title", "desc", "category", "episode-num")) { active = qName; text = StringBuilder(); system = attributes.getValue("system") }
                        if (qName == "icon" && icon == null) icon = attributes.getValue("src")
                    }
                    depth++
                }
            }
            override fun characters(ch: CharArray, offset: Int, length: Int) { if (active != null) text.append(ch, offset, length) }
            override fun endElement(uri: String?, localName: String?, qName: String) {
                if (depth == 0) return
                if (depth == 2 && active == qName) {
                    val value = text.toString().trim()
                    if (value.isNotEmpty()) when (active) {
                        "title" -> if (title == null) title = value
                        "sub-title" -> if (subtitle == null) subtitle = value
                        "desc" -> if (desc == null) desc = value
                        "category" -> if (value !in categories) categories.add(value)
                        "episode-num" -> episodes.add(system to value)
                    }
                    active = null
                }
                depth--
                if (qName == "programme") {
                    val id = channel; val s = start; val e = stop; val t = title
                    if (id != null && s != null && e != null && t != null) {
                        val selected = episodes.firstOrNull { it.first.equals("onscreen", true) } ?: episodes.firstOrNull { it.first.equals("xmltv_ns", true) } ?: episodes.firstOrNull()
                        val episode = if (selected?.first.equals("xmltv_ns", true)) formatEpisode(selected!!.second) ?: selected.second else selected?.second
                        result.getOrPut(id) { mutableListOf() }.add(GuideProgram(t, s, e, desc, episode, categories.toList(), icon, subtitle))
                    }
                }
            }
        }
        val parser = SAXParserFactory.newInstance().apply {
            isNamespaceAware = false
            runCatching { setFeature("http://xml.org/sax/features/external-general-entities", false) }
            runCatching { setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
            runCatching { setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false) }
        }.newSAXParser()
        runCatching { parser.setProperty("http://javax.xml.XMLConstants/property/accessExternalDTD", "") }
        runCatching { parser.parse(ByteArrayInputStream(data), handler) }
        return result.mapValues { it.value.sortedBy { program -> program.startMillis } }
    }
    private fun formatEpisode(raw: String): String? {
        val parts = raw.split('.'); fun component(i: Int) = parts.getOrNull(i)?.substringBefore('/')?.trim()?.toIntOrNull()?.takeIf { it >= 0 }?.plus(1)
        val s = component(0); val e = component(1)
        return when { s != null && e != null -> "S$s E$e"; s != null -> "S$s"; e != null -> "E$e"; else -> null }
    }
}

object GuideSchedule {
    fun nowNext(programs: List<GuideProgram>, atMillis: Long): Pair<GuideProgram?, GuideProgram?> {
        val sorted = programs.sortedBy { it.startMillis }
        val current = sorted.firstOrNull { it.startMillis <= atMillis && atMillis < it.stopMillis }
        val next = sorted.firstOrNull { it.startMillis >= (current?.stopMillis ?: atMillis) && it.startMillis > atMillis }
        return current to next
    }
}
