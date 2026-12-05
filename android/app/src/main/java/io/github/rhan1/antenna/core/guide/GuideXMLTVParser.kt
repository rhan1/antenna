package io.github.rhan1.antenna.core.guide

import java.io.ByteArrayInputStream
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.zip.GZIPInputStream
import org.xml.sax.Attributes
import org.xml.sax.helpers.DefaultHandler
import org.xml.sax.helpers.AttributesImpl

/** Dates are UTC milliseconds from the epoch. */
data class GuideProgram(val title: String, val startMillis: Long, val stopMillis: Long, val description: String? = null, val episode: String? = null, val categories: List<String> = emptyList(), val iconUrl: String? = null, val subtitle: String? = null)
object GuideGzip {
    fun decompress(data: ByteArray): ByteArray = if (data.size >= 2 && data[0] == 0x1f.toByte() && data[1] == 0x8b.toByte()) GZIPInputStream(ByteArrayInputStream(data)).use { it.readBytes() } else data
}
object GuideXMLTVParser {
    fun parseDate(value: String): Long? = runCatching {
        val parts = value.trim().split(Regex("\\s+"))
        val stamp = parts.firstOrNull().orEmpty()
        if (stamp.length < 14 || !stamp.take(14).all(Char::isDigit)) return null
        val base = SimpleDateFormat("yyyyMMddHHmmss", Locale.US).apply {
            isLenient = true
            timeZone = TimeZone.getTimeZone("UTC")
        }.parse(stamp.take(14))?.time ?: return null
        val offset = parts.getOrNull(1).orEmpty()
        val seconds = if (offset.length == 5) {
            val hour = offset.substring(1, 3).toIntOrNull()
            val minute = offset.substring(3, 5).toIntOrNull()
            if (hour != null && minute != null) (hour * 3600 + minute * 60) * if (offset[0] == '-') -1 else 1 else 0
        } else 0
        base - seconds * 1000L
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
                    title = null; desc = null; subtitle = null; icon = null; active = null; categories = mutableListOf(); episodes = mutableListOf(); depth = 1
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
        scan(data.toString(Charsets.UTF_8), handler)
        return result.mapValues { it.value.toList() }
    }
    /** Scan tags and text without requiring a well-formed enclosing document. */
    private fun scan(xml: String, handler: DefaultHandler) {
        val attributes = Regex("""([^\s=/>]+)\s*=\s*(["'])(.*?)\2""", setOf(RegexOption.DOT_MATCHES_ALL))
        var position = 0
        fun emit(value: String, decode: Boolean = true) {
            val chars = (if (decode) decodeEntities(value) else value).toCharArray()
            if (chars.isNotEmpty()) handler.characters(chars, 0, chars.size)
        }
        while (position < xml.length) {
            val opening = xml.indexOf('<', position)
            if (opening < 0) { emit(xml.substring(position)); break }
            if (opening > position) emit(xml.substring(position, opening))
            if (xml.startsWith("<!--", opening)) {
                val end = xml.indexOf("-->", opening + 4)
                if (end < 0) break
                position = end + 3
                continue
            }
            if (xml.startsWith("<![CDATA[", opening)) {
                val end = xml.indexOf("]]>", opening + 9)
                if (end < 0) { emit(xml.substring(opening + 9), false); break }
                emit(xml.substring(opening + 9, end), false)
                position = end + 3
                continue
            }
            var end = opening + 1
            var quote: Char? = null
            while (end < xml.length) {
                val ch = xml[end]
                if (quote != null) { if (ch == quote) quote = null }
                else if (ch == '\'' || ch == '"') quote = ch
                else if (ch == '>') break
                end++
            }
            if (end == xml.length) break
            val tag = xml.substring(opening + 1, end).trim()
            position = end + 1
            if (tag.isEmpty() || tag[0] == '!' || tag[0] == '?') continue
            val closing = tag[0] == '/'
            val content = if (closing) tag.substring(1).trimStart() else tag
            val name = content.takeWhile { !it.isWhitespace() && it != '/' && it != '>' }
            if (name.isEmpty()) continue
            if (closing) {
                handler.endElement("", "", name)
            } else {
                val parsed = AttributesImpl()
                for (match in attributes.findAll(content.substring(name.length))) {
                    val key = match.groupValues[1]
                    parsed.addAttribute("", key, key, "CDATA", decodeEntities(match.groupValues[3]))
                }
                handler.startElement("", "", name, parsed)
                if (content.trimEnd().endsWith('/')) handler.endElement("", "", name)
            }
        }
    }
    private fun decodeEntities(value: String): String = Regex("&(#x[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);").replace(value) { match ->
        when (val entity = match.groupValues[1]) {
            "amp" -> "&"; "lt" -> "<"; "gt" -> ">"; "quot" -> "\""; "apos" -> "'"
            else -> runCatching {
                val number = if (entity.startsWith("#x")) entity.substring(2).toInt(16) else entity.substring(1).toInt()
                String(Character.toChars(number))
            }.getOrDefault(match.value)
        }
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
