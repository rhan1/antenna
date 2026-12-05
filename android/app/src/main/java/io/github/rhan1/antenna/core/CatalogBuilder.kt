package io.github.rhan1.antenna.core

import java.net.URI
import java.io.InputStream
import kotlinx.serialization.Serializable

/** Case-insensitive natural ordering approximates Swift's localizedStandardCompare. */
private val naturalNameParts = Regex("\\d+|\\D+")
internal val naturalNameComparator = Comparator<String> { a, b ->
    val x = naturalNameParts.findAll(a).map { it.value }.toList()
    val y = naturalNameParts.findAll(b).map { it.value }.toList()
    var result = 0
    for (i in 0 until minOf(x.size, y.size)) {
        val left = x[i]; val right = y[i]
        result = if (left.all(Char::isDigit) && right.all(Char::isDigit)) {
            val l = left.trimStart('0').ifEmpty { "0" }; val r = right.trimStart('0').ifEmpty { "0" }
            compareValues(l.length, r.length).takeIf { it != 0 } ?: l.compareTo(r)
        } else left.compareTo(right, ignoreCase = true)
        if (result != 0) break
    }
    if (result == 0) compareValues(x.size, y.size) else result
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
        val stations = rows<Station>(channels).distinctBy { it.id }.associateBy { it.id }
        val feedRows = rows<Feed>(feeds).groupBy { it.channel }
        val logoRows = rows<Logo>(logos).groupBy { it.channel }
        val groups = linkedMapOf<Pair<String, String>, MutableList<StreamSource>>()
        val result = mutableListOf<Channel>()
        for (row in rows<Stream>(streams)) {
            if (!isListableStreamURL(row.url, includeNonHLS)) continue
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
