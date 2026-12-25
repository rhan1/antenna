package io.github.rhan1.antenna.core.guide

import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.io.InputStreamReader
import java.io.Reader
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone
import java.util.zip.GZIPInputStream

/** Dates are UTC milliseconds from the epoch. */
data class GuideProgram(val title: String, val startMillis: Long, val stopMillis: Long, val description: String? = null, val episode: String? = null, val categories: List<String> = emptyList(), val iconUrl: String? = null, val subtitle: String? = null)
object GuideGzip {
    fun decompress(data: ByteArray): ByteArray = if (data.size >= 2 && data[0] == 0x1f.toByte() && data[1] == 0x8b.toByte()) GZIPInputStream(ByteArrayInputStream(data)).use { it.readBytes() } else data
    fun openStream(input: InputStream): InputStream {
        val buffered = if (input is BufferedInputStream) input else BufferedInputStream(input)
        buffered.mark(2)
        val b0 = buffered.read()
        val b1 = buffered.read()
        buffered.reset()
        return if (b0 == 0x1f && b1 == 0x8b) GZIPInputStream(buffered) else buffered
    }
}
object GuideXMLTVParser {
    private val utc = TimeZone.getTimeZone("UTC")
    private val dateFormat = ThreadLocal.withInitial {
        SimpleDateFormat("yyyyMMddHHmmss", Locale.US).apply {
            isLenient = true
            timeZone = utc
        }
    }
    private val entityRegex = Regex("&(#x[0-9a-fA-F]+|#X[0-9a-fA-F]+|#[0-9]+|amp|lt|gt|quot|apos);")

    fun parseDate(value: String): Long? = runCatching {
        var i = 0
        val len = value.length
        while (i < len && value[i].isWhitespace()) i++
        val stampStart = i
        while (i < len && !value[i].isWhitespace()) i++
        if (i - stampStart < 14) return null
        for (k in 0 until 14) if (!value[stampStart + k].isDigit()) return null
        val base = dateFormat.get()!!.parse(value.substring(stampStart, stampStart + 14))?.time ?: return null
        while (i < len && value[i].isWhitespace()) i++
        val offsetStart = i
        while (i < len && !value[i].isWhitespace()) i++
        val seconds = if (i - offsetStart == 5) {
            val hour = parseTwoDigits(value, offsetStart + 1)
            val minute = parseTwoDigits(value, offsetStart + 3)
            if (hour != null && minute != null) (hour * 3600 + minute * 60) * if (value[offsetStart] == '-') -1 else 1 else 0
        } else 0
        base - seconds * 1000L
    }.getOrNull()

    private fun parseTwoDigits(s: String, index: Int): Int? {
        val d0 = s[index] - '0'
        val d1 = s[index + 1] - '0'
        return if (d0 in 0..9 && d1 in 0..9) d0 * 10 + d1 else null
    }

    fun parse(data: ByteArray, channels: Set<String>? = null): Map<String, List<GuideProgram>> =
        parse(ByteArrayInputStream(data), channels)

    /** Stream-parses XMLTV without holding the full document in memory, skipping unwanted channels early. */
    fun parse(input: InputStream, channels: Set<String>? = null): Map<String, List<GuideProgram>> {
        val result = linkedMapOf<String, MutableList<GuideProgram>>()
        val scanner = CharScanner(InputStreamReader(input, Charsets.UTF_8))
        val nameBuf = StringBuilder(32)
        val keyBuf = StringBuilder(32)
        val valBuf = StringBuilder(128)
        val textBuf = StringBuilder(256)
        while (scanner.skipTo('<')) {
            val next = scanner.peek()
            if (next < 0) break
            when (next) {
                '!'.code -> { scanner.next(); skipBang(scanner) }
                '?'.code -> { scanner.next(); scanner.skipUntil("?>") }
                '/'.code -> { scanner.next(); skipToTagEnd(scanner) }
                else -> {
                    readName(scanner, nameBuf)
                    if (nameBuf.contentEquals("programme")) {
                        parseProgramme(scanner, channels, result, nameBuf, keyBuf, valBuf, textBuf)
                    } else {
                        skipAttributes(scanner)
                    }
                }
            }
        }
        return result.mapValues { it.value.toList() }
    }

    private fun parseProgramme(
        scanner: CharScanner,
        channels: Set<String>?,
        result: MutableMap<String, MutableList<GuideProgram>>,
        nameBuf: StringBuilder,
        keyBuf: StringBuilder,
        valBuf: StringBuilder,
        textBuf: StringBuilder,
    ) {
        var channel: String? = null
        var startRaw: String? = null
        var stopRaw: String? = null
        val selfClosing = parseAttributes(scanner, keyBuf, valBuf) { key, value ->
            when (key) {
                "channel" -> channel = value
                "start" -> startRaw = value
                "stop" -> stopRaw = value
            }
        }
        val wantedChannel = channel?.takeIf { channels == null || it in channels }
        if (wantedChannel == null) {
            if (!selfClosing) skipUnwantedProgramme(scanner, nameBuf)
            return
        }
        val start = startRaw?.let(::parseDate)
        val stop = stopRaw?.let(::parseDate)
        if (start == null || stop == null || selfClosing) {
            if (!selfClosing) skipUnwantedProgramme(scanner, nameBuf)
            return
        }

        var title: String? = null
        var desc: String? = null
        var subtitle: String? = null
        var icon: String? = null
        val categories = mutableListOf<String>()
        val episodes = mutableListOf<Pair<String?, String>>()
        var active: String? = null
        var system: String? = null
        var depth = 1
        textBuf.setLength(0)

        while (depth > 0) {
            val sawLt = if (active != null) readTextUntilLt(scanner, textBuf) else scanner.skipTo('<')
            if (!sawLt) break
            val c = scanner.peek()
            if (c < 0) break
            when (c) {
                '!'.code -> {
                    scanner.next()
                    if (scanner.peek() == '-'.code) {
                        scanner.next()
                        if (scanner.peek() == '-'.code) { scanner.next(); scanner.skipUntil("-->") } else skipToTagEnd(scanner)
                    } else if (scanner.peek() == '['.code && scanner.consumeIf("[CDATA[")) {
                        if (active != null) readCdata(scanner, textBuf) else scanner.skipUntil("]]>")
                    } else {
                        skipDoctype(scanner)
                    }
                }
                '?'.code -> { scanner.next(); scanner.skipUntil("?>") }
                '/'.code -> {
                    scanner.next()
                    scanner.skipWhitespace()
                    readName(scanner, nameBuf)
                    skipToTagEnd(scanner)
                    if (depth == 2 && active != null && nameBuf.contentEquals(active)) {
                        val value = textBuf.toString().trim()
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
                    if (nameBuf.contentEquals("programme")) break
                }
                else -> {
                    readName(scanner, nameBuf)
                    if (depth == 1) {
                        val tag = matchTrackedTag(nameBuf)
                        val isIcon = tag == null && nameBuf.contentEquals("icon")
                        var attrSystem: String? = null
                        var attrSrc: String? = null
                        val childSelfClosing = if (tag == "episode-num" || isIcon) {
                            parseAttributes(scanner, keyBuf, valBuf) { key, value ->
                                if (tag == "episode-num" && key == "system") attrSystem = value
                                else if (isIcon && key == "src") attrSrc = value
                            }
                        } else {
                            skipAttributes(scanner)
                        }
                        if (isIcon && icon == null) icon = attrSrc
                        if (!childSelfClosing) {
                            depth++
                            if (tag != null) {
                                active = tag
                                system = attrSystem
                                textBuf.setLength(0)
                            } else {
                                active = null
                            }
                        }
                    } else {
                        if (!skipAttributes(scanner)) depth++
                    }
                }
            }
        }

        val finalTitle = title ?: return
        val selected = episodes.firstOrNull { it.first.equals("onscreen", true) }
            ?: episodes.firstOrNull { it.first.equals("xmltv_ns", true) }
            ?: episodes.firstOrNull()
        val episode = if (selected?.first.equals("xmltv_ns", true)) formatEpisode(selected!!.second) ?: selected.second else selected?.second
        result.getOrPut(wantedChannel) { mutableListOf() }.add(
            GuideProgram(finalTitle, start, stop, desc, episode, categories.toList(), icon, subtitle)
        )
    }

    private fun matchTrackedTag(name: StringBuilder): String? = when {
        name.contentEquals("title") -> "title"
        name.contentEquals("sub-title") -> "sub-title"
        name.contentEquals("desc") -> "desc"
        name.contentEquals("category") -> "category"
        name.contentEquals("episode-num") -> "episode-num"
        else -> null
    }

    private fun skipUnwantedProgramme(scanner: CharScanner, nameBuf: StringBuilder) {
        while (scanner.skipTo('<')) {
            val c = scanner.peek()
            if (c < 0) return
            when (c) {
                '!'.code -> { scanner.next(); skipBang(scanner) }
                '?'.code -> { scanner.next(); scanner.skipUntil("?>") }
                '/'.code -> {
                    scanner.next()
                    scanner.skipWhitespace()
                    readName(scanner, nameBuf)
                    skipToTagEnd(scanner)
                    if (nameBuf.contentEquals("programme")) return
                }
                else -> skipAttributes(scanner)
            }
        }
    }

    private fun skipBang(scanner: CharScanner) {
        when (scanner.peek()) {
            '-'.code -> {
                scanner.next()
                if (scanner.peek() == '-'.code) { scanner.next(); scanner.skipUntil("-->") } else skipToTagEnd(scanner)
            }
            '['.code -> {
                if (scanner.consumeIf("[CDATA[")) scanner.skipUntil("]]>") else skipToTagEnd(scanner)
            }
            else -> skipDoctype(scanner)
        }
    }

    private fun skipDoctype(scanner: CharScanner) {
        var brackets = 0
        while (true) {
            val c = scanner.next()
            if (c < 0) return
            when (c) {
                '"'.code, '\''.code -> { while (true) { val q = scanner.next(); if (q < 0 || q == c) break } }
                '['.code -> brackets++
                ']'.code -> if (brackets > 0) brackets--
                '>'.code -> if (brackets == 0) return
            }
        }
    }

    private fun readName(scanner: CharScanner, out: StringBuilder) {
        out.setLength(0)
        while (true) {
            val c = scanner.peek()
            if (c < 0 || c == '>'.code || c == '/'.code || c == '='.code || c.toChar().isWhitespace()) break
            out.append(scanner.next().toChar())
        }
    }

    private fun skipToTagEnd(scanner: CharScanner) {
        while (true) {
            val c = scanner.next()
            if (c < 0 || c == '>'.code) return
        }
    }

    private fun skipAttributes(scanner: CharScanner): Boolean {
        var quote = 0
        var lastSlash = false
        while (true) {
            val c = scanner.next()
            if (c < 0) return false
            if (quote != 0) {
                if (c == quote) quote = 0
            } else when (c) {
                '"'.code, '\''.code -> { quote = c; lastSlash = false }
                '/'.code -> lastSlash = true
                '>'.code -> return lastSlash
                else -> if (!c.toChar().isWhitespace()) lastSlash = false
            }
        }
    }

    private inline fun parseAttributes(
        scanner: CharScanner,
        keyBuf: StringBuilder,
        valBuf: StringBuilder,
        onAttribute: (String, String) -> Unit,
    ): Boolean {
        while (true) {
            scanner.skipWhitespace()
            val c = scanner.peek()
            if (c < 0) return false
            if (c == '>'.code) { scanner.next(); return false }
            if (c == '/'.code) {
                scanner.next()
                if (scanner.peek() == '>'.code) { scanner.next(); return true }
                continue
            }
            readName(scanner, keyBuf)
            if (keyBuf.isEmpty()) { scanner.next(); continue }
            scanner.skipWhitespace()
            if (scanner.peek() != '='.code) continue
            scanner.next()
            scanner.skipWhitespace()
            val q = scanner.peek()
            if (q < 0) return false
            valBuf.setLength(0)
            if (q == '"'.code || q == '\''.code) {
                scanner.next()
                while (true) {
                    val ch = scanner.next()
                    if (ch < 0 || ch == q) break
                    valBuf.append(ch.toChar())
                }
            } else {
                while (true) {
                    val ch = scanner.peek()
                    if (ch < 0 || ch == '>'.code || ch == '/'.code || ch.toChar().isWhitespace()) break
                    valBuf.append(scanner.next().toChar())
                }
            }
            onAttribute(keyBuf.toString(), decodeEntities(valBuf.toString()))
        }
    }

    private fun readTextUntilLt(scanner: CharScanner, out: StringBuilder): Boolean {
        val startLen = out.length
        var hasAmp = false
        while (true) {
            val c = scanner.next()
            if (c < 0) {
                if (hasAmp) decodeRange(out, startLen)
                return false
            }
            if (c == '<'.code) {
                if (hasAmp) decodeRange(out, startLen)
                return true
            }
            if (c == '&'.code) hasAmp = true
            out.append(c.toChar())
        }
    }

    private fun readCdata(scanner: CharScanner, out: StringBuilder) {
        var brackets = 0
        while (true) {
            val c = scanner.next()
            if (c < 0) return
            if (c == ']'.code) {
                brackets++
            } else if (c == '>'.code && brackets >= 2) {
                repeat(brackets - 2) { out.append(']') }
                return
            } else {
                repeat(brackets) { out.append(']') }
                brackets = 0
                out.append(c.toChar())
            }
        }
    }

    private fun decodeRange(out: StringBuilder, startLen: Int) {
        val decoded = decodeEntities(out.substring(startLen))
        out.setLength(startLen)
        out.append(decoded)
    }

    private fun decodeEntities(value: String): String {
        if ('&' !in value) return value
        return entityRegex.replace(value) { match ->
            when (val entity = match.groupValues[1]) {
                "amp" -> "&"; "lt" -> "<"; "gt" -> ">"; "quot" -> "\""; "apos" -> "'"
                else -> runCatching {
                    val number = if (entity.startsWith("#x", true)) entity.substring(2).toInt(16) else entity.substring(1).toInt()
                    String(Character.toChars(number))
                }.getOrDefault(match.value)
            }
        }
    }

    private fun formatEpisode(raw: String): String? {
        val parts = raw.split('.'); fun component(i: Int) = parts.getOrNull(i)?.substringBefore('/')?.trim()?.toIntOrNull()?.takeIf { it >= 0 }?.plus(1)
        val s = component(0); val e = component(1)
        return when { s != null && e != null -> "S$s E$e"; s != null -> "S$s"; e != null -> "E$e"; else -> null }
    }

    private class CharScanner(private val reader: Reader) {
        private val buffer = CharArray(16384)
        private var pos = 0
        private var len = 0
        private var done = false

        private fun refill(): Boolean {
            if (done) return false
            len = reader.read(buffer)
            pos = 0
            if (len <= 0) {
                len = 0
                done = true
                return false
            }
            return true
        }

        fun peek(): Int {
            if (pos >= len && !refill()) return -1
            return buffer[pos].code
        }

        fun next(): Int {
            if (pos >= len && !refill()) return -1
            return buffer[pos++].code
        }

        fun skipWhitespace() {
            while (true) {
                val c = peek()
                if (c < 0 || !c.toChar().isWhitespace()) return
                pos++
            }
        }

        fun skipTo(target: Char): Boolean {
            val code = target.code
            while (true) {
                while (pos < len) {
                    if (buffer[pos++].code == code) return true
                }
                if (!refill()) return false
            }
        }

        fun skipUntil(terminator: String) {
            var matched = 0
            val last = terminator.length
            while (true) {
                val c = next()
                if (c < 0) return
                if (c == terminator[matched].code) {
                    matched++
                    if (matched == last) return
                } else if (matched == 2 && c == terminator[0].code && terminator[0] == terminator[1]) {
                    matched = 2
                } else {
                    matched = if (c == terminator[0].code) 1 else 0
                }
            }
        }

        fun consumeIf(expected: String): Boolean {
            for (i in expected.indices) {
                if (peek() != expected[i].code) return false
                next()
            }
            return true
        }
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
