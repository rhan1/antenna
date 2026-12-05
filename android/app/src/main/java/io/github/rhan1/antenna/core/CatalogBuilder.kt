package io.github.rhan1.antenna.core

import java.net.URI
import java.io.InputStream
import kotlinx.serialization.Serializable

/** Case-insensitive natural ordering approximates Swift's localizedStandardCompare. */
internal val naturalNameComparator = Comparator<String> { a, b -> compareNaturalNames(a, b) }

/** Compare digit/non-digit runs without allocating regex matches or substring lists. */
private fun compareNaturalNames(a: String, b: String): Int {
    var ai = 0
    var bi = 0
    while (ai < a.length && bi < b.length) {
        val ad = a[ai].isDigit()
        val bd = b[bi].isDigit()
        var ae = ai + 1
        var be = bi + 1
        while (ae < a.length && a[ae].isDigit() == ad) ae++
        while (be < b.length && b[be].isDigit() == bd) be++
        if (ad && bd) {
            while (ai < ae - 1 && a[ai] == '0') ai++
            while (bi < be - 1 && b[bi] == '0') bi++
            val lengthOrder = (ae - ai).compareTo(be - bi)
            if (lengthOrder != 0) return lengthOrder
        }
        var offset = 0
        while (ai + offset < ae && bi + offset < be) {
            val left = a[ai + offset]
            val right = b[bi + offset]
            val order = if (ad && bd || left == right) left.compareTo(right) else {
                val upperLeft = left.uppercaseChar(); val upperRight = right.uppercaseChar()
                if (upperLeft == upperRight) 0 else upperLeft.lowercaseChar().compareTo(upperRight.lowercaseChar())
            }
            if (order != 0) return order
            offset++
        }
        val lengthOrder = (ae - ai).compareTo(be - bi)
        if (lengthOrder != 0) return lengthOrder
        ai = ae
        bi = be
    }
    return (if (ai < a.length) 1 else 0).compareTo(if (bi < b.length) 1 else 0)
}

object CatalogBuilder {
    @Serializable private data class Station(val id: String, val name: String? = null, val alt_names: List<String>? = null, val country: String? = null, val categories: List<String>? = null, val is_nsfw: Boolean? = null, val closed: String? = null)
    @Serializable private data class Feed(val channel: String, val id: String, val name: String? = null, val is_main: Boolean? = null)
    @Serializable private data class Stream(val channel: String? = null, val feed: String? = null, val title: String? = null, val url: String, val quality: String? = null, val user_agent: String? = null, val referrer: String? = null, val labels: List<String>? = null)
    @Serializable private data class Logo(val channel: String, val feed: String? = null, val in_use: Boolean? = null, val width: Int? = null, val url: String)
    @Serializable private data class Category(val id: String, val name: String? = null)
    @Serializable private data class Country(val code: String, val name: String? = null, val flag: String? = null)
    fun isBareIPHost(url: String): Boolean {
        val host = runCatching { URI(url).host }.getOrNull()?.trim('[', ']') ?: return false
        if (host.contains(':')) return true
        val parts = host.split('.')
        return parts.size == 4 && parts.all { it.isNotEmpty() && it.all(Char::isDigit) && (it.toIntOrNull() ?: 256) <= 255 }
    }
    fun isListableStreamURL(url: String, includeNonHLS: Boolean = false): Boolean = runCatching {
        val uri = URI(url)
        uri.scheme?.lowercase() in listOf("http", "https") && !uri.host.isNullOrEmpty() &&
            (includeNonHLS || uri.path.lowercase().endsWith(".m3u8")) && !isBareIPHost(url)
    }.getOrDefault(false)
    fun build(channels: String, feeds: String, streams: String, logos: String, categories: String, countries: String, fetchedAtMillis: Long? = null, includeNonHLS: Boolean = false): Catalog =
        build(channels.byteInputStream(), feeds.byteInputStream(), streams.byteInputStream(), logos.byteInputStream(), categories.byteInputStream(), countries.byteInputStream(), fetchedAtMillis, includeNonHLS)

    fun build(channels: InputStream, feeds: InputStream, streams: InputStream, logos: InputStream, categories: InputStream, countries: InputStream, fetchedAtMillis: Long? = null, includeNonHLS: Boolean = false): Catalog {
        val playableStreams = rows<Stream>(streams).filter { isListableStreamURL(it.url, includeNonHLS) }.toList()
        val stationIds = playableStreams.mapNotNull { it.channel }.toHashSet()
        val stations = rowsForIds<Station>(channels, "id", stationIds).distinctBy { it.id }.associateBy { it.id }
        val feedRows = rowsForIds<Feed>(feeds, "channel", stationIds).groupBy { it.channel }
        val logoRows = rowsForIds<Logo>(logos, "channel", stationIds).groupBy { it.channel }
        val groups = linkedMapOf<Pair<String, String>, MutableList<StreamSource>>()
        val result = mutableListOf<Channel>()
        for (row in playableStreams) {
            val source = StreamSource(row.url, row.user_agent, row.referrer, row.quality, row.title, row.labels ?: emptyList())
            if (row.channel == null) {
                var hash = 14695981039346656037uL
                for (byte in row.url.toByteArray(Charsets.UTF_8)) hash = (hash xor byte.toUByte().toULong()) * 1099511628211uL
                result += Channel("stream:${hash.toString(16)}", row.title ?: URI(row.url).host ?: row.url, streams = listOf(source))
                continue
            }
            val station = stations[row.channel] ?: continue
            if (station.closed != null) continue
            val main = feedRows[row.channel]?.firstOrNull { it.is_main == true }?.id ?: "main"
            groups.getOrPut(row.channel to (row.feed ?: main)) { mutableListOf() }.add(source)
        }
        val counts = groups.keys.groupingBy { it.first }.eachCount()
        for ((key, sources) in groups) {
            val (id, feedId) = key; val station = stations.getValue(id); val fs = feedRows[id].orEmpty()
            val main = fs.firstOrNull { it.is_main == true }?.id ?: "main"
            val titles = sources.mapNotNull { it.title }
            val stationName = station.name ?: station.id
            val name = when {
                feedId == main || counts[id] == 1 -> stationName
                titles.size == sources.size && titles.isNotEmpty() && titles.all { it == titles.first() } -> titles.first()
                else -> "$stationName ${fs.firstOrNull { it.id == feedId }?.name ?: feedId}"
            }
            val ordered = sources.distinctBy { it.url }.sortedByDescending { it.qualityLines }
            val selected = logoRows[id].orEmpty().filter { logo -> runCatching { val uri = URI(logo.url); uri.scheme?.lowercase() in listOf("http", "https") && uri.host != null }.getOrDefault(false) }
                .sortedWith(compareBy<Logo> { if (it.feed == feedId) 0 else if (it.feed == null) 1 else 2 }.thenByDescending { it.in_use == true }.thenByDescending { it.width ?: 0 }).firstOrNull()
            result += Channel("$id@$feedId", name, ((station.alt_names ?: emptyList()) + titles).filterNot { it == name }.distinct(), station.country, station.categories ?: emptyList(), selected?.url, ordered, id)
        }
        return Catalog(result.sortedWith(compareBy(naturalNameComparator) { it.name }), rows<Category>(categories).map { CatalogCategory(it.id, it.name ?: it.id) }.sortedWith(compareBy(naturalNameComparator) { it.name }).toList(), rows<Country>(countries).map { CatalogCountry(it.code, it.name ?: it.code, it.flag ?: "") }.sortedWith(compareBy(naturalNameComparator) { it.name }).toList(), fetchedAtMillis)
    }
}
