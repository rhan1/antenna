package io.github.rhan1.antenna.core

import java.text.Normalizer
import java.util.Locale
import kotlin.math.ln
import kotlin.math.pow
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable data class PopularityWatchRecord(val count: Double, val updatedAtMillis: Long) {
    fun decayedCount(nowMillis: Long): Double = if (!count.isFinite() || count <= 0) 0.0 else count * 2.0.pow(-maxOf(0.0, (nowMillis.toDouble() - updatedAtMillis)) / HALF_LIFE_MILLIS)
    companion object { const val HALF_LIFE_MILLIS = 30L * 24 * 60 * 60 * 1000 }
}
interface PopularityKeyValue { fun get(key: String): String?; fun put(key: String, value: String); fun remove(key: String) }
class PopularityHistoryStore(private val storage: PopularityKeyValue, private val key: String = "popularityWatchHistory.v1") {
    @Synchronized fun snapshot(): Map<String, PopularityWatchRecord> = runCatching { Json.decodeFromString<Map<String, PopularityWatchRecord>>(storage.get(key) ?: "{}") }.getOrDefault(emptyMap())
    @Synchronized fun noteWatched(id: String, atMillis: Long = System.currentTimeMillis()) {
        if (id.isEmpty()) return
        val records = snapshot().toMutableMap()
        val old = records[id]?.takeIf { it.decayedCount(it.updatedAtMillis) > 0 }
        val stamp = maxOf(old?.updatedAtMillis ?: atMillis, atMillis)
        val count = (old?.decayedCount(stamp) ?: 0.0) + PopularityWatchRecord(1.0, atMillis).decayedCount(stamp)
        records[id] = PopularityWatchRecord(if (count.isFinite()) count else Double.MAX_VALUE, stamp)
        storage.put(key, Json.encodeToString(records))
    }
}
class PopularityCatalog(val rows: List<Row> = emptyList()) {
    @Serializable data class Row(val iptvChannel: String, val tier: Int, val preferredFeed: String? = null)
    init { require(rows.all { it.iptvChannel.isNotEmpty() && it.iptvChannel.trim() == it.iptvChannel && '@' !in it.iptvChannel && !it.iptvChannel.startsWith("stream:") && it.tier in 1..3 } && rows.distinctBy { it.iptvChannel }.size == rows.size) }
    private val byId = rows.associateBy { it.iptvChannel }
    fun row(channel: Channel): Row? = stationID(channel)?.let { byId[it] }
    companion object {
        fun parse(json: String): PopularityCatalog = PopularityCatalog(Json { ignoreUnknownKeys = true }.decodeFromString<List<Row>>(json))
        fun stationID(channel: Channel): String? {
            channel.iptvChannelId?.takeIf { it.isNotEmpty() }?.let { return it }
            val key = Seed.catalogKey(channel.id) ?: channel.id
            return if (key.startsWith("stream:") || '@' !in key) null else key.substringBefore('@')
        }
    }
}
class GuideMap(val rows: List<Row> = emptyList(), /** Addresses that came with the list; they win over the built-in ones. */ val addresses: Map<String, String> = emptyMap()) {
    @Serializable data class Row(val iptvChannel: String, val feed: String? = null, val source: String, val sourceChannel: String)
    private val byChannel = rows.groupBy { it.iptvChannel }
    fun matchingRows(channel: Channel): List<Row> = byChannel[channel.iptvChannelId].orEmpty().filter { it.feed == null || it.feed == feedID(channel) }
    fun hasMatch(channel: Channel): Boolean = matchingRows(channel).isNotEmpty()
    companion object {
        fun feedID(channel: Channel): String? { val key = if (channel.isSeed) Seed.catalogKey(channel.id) ?: channel.id else channel.id; return key.substringAfter('@', "").ifEmpty { null } }
        @Serializable private data class ListFile(val generated: String, val sources: Map<String, String>, val guides: List<Row>)
        fun parse(data: String): GuideMap {
            val json = Json { ignoreUnknownKeys = true }
            // Lists without a date are a plain array of guides.
            if (data.trimStart().startsWith("[")) return GuideMap(json.decodeFromString<List<Row>>(data))
            val file = json.decodeFromString<ListFile>(data)
            return GuideMap(file.guides, file.sources.filterValues(GuideListUpdate::isKnownSite))
        }
    }
}
data class PopularityContext(val favorites: List<String> = emptyList(), val watched: Map<String, PopularityWatchRecord> = emptyMap(), val popular: PopularityCatalog = PopularityCatalog(), val guideChannelIDs: Set<String> = emptySet(), val unavailableChannelIDs: Set<String> = emptySet(), val nowMillis: Long = System.currentTimeMillis())
object PopularityRanking {
    enum class MatchTier { EXACT, PREFIX, WORD_PREFIX, CONTAINS, METADATA }
    private val combiningMarks = Regex("\\p{Mn}")
    private val whitespace = Regex("\\s+")
    private val wordSeparators = Regex("[^\\p{L}\\p{N}]+")
    private fun fold(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD).replace(combiningMarks, "").lowercase(Locale.ROOT)
    fun score(channel: Channel, context: PopularityContext): Double {
        var result = if (channel.id in context.favorites) 1_000_000.0 else 0.0
        val count = context.watched[channel.id]?.decayedCount(context.nowMillis) ?: 0.0
        result += 10000 * (count / (1 + count))
        context.popular.row(channel)?.let { result += (4 - it.tier) * 100; if (it.preferredFeed != null && GuideMap.feedID(channel) == it.preferredFeed) result += 25 }
        result += ln(1.0 + minOf(1023, channel.streams.size)) / ln(2.0)
        if (channel.id in context.guideChannelIDs) result += 2
        if (channel.logoUrl != null) result += 1
        return result
    }
    fun matchTier(channel: Channel, query: String, additionalFields: List<String> = emptyList()): MatchTier? {
        val q = fold(query).trim().split(whitespace).joinToString(" ")
        if (q.isEmpty()) return MatchTier.EXACT
        val name = fold(channel.name)
        if (name == q) return MatchTier.EXACT
        if (name.startsWith(q)) return MatchTier.PREFIX
        val tokens = q.split(' '); val words = name.split(wordSeparators)
        if (tokens.all { t -> words.any { it.startsWith(t) } }) return MatchTier.WORD_PREFIX
        if (tokens.all { name.contains(it) }) return MatchTier.CONTAINS
        val other = (channel.altNames + listOf(channel.country ?: "") + channel.categories + additionalFields).map(::fold)
        return if (tokens.all { t -> name.contains(t) || (channel.country != null && channel.country == CountryMatcher.shortcutCode(t)) || other.any { it.contains(t) } }) MatchTier.METADATA else null
    }
    fun rank(channels: List<Channel>, query: String = "", context: PopularityContext, additionalSearchFields: Map<String, List<String>> = emptyMap(), limit: Int? = null): List<Channel> {
        if (limit != null && limit <= 0) return emptyList()
        val fav = context.favorites.withIndex().reversed().associate { it.value to it.index }
        data class Candidate(val channel: Channel, val tier: MatchTier, val score: Double, val foldedName: String)
        return channels.mapNotNull { c -> matchTier(c, query, additionalSearchFields[c.id].orEmpty())?.let { Candidate(c, it, score(c, context), fold(c.name)) } }.sortedWith { a, b ->
            compareValues(a.channel.id in context.unavailableChannelIDs, b.channel.id in context.unavailableChannelIDs).takeIf { it != 0 }
                ?: (if (query.isBlank()) compareValues(fav[a.channel.id] ?: Int.MAX_VALUE, fav[b.channel.id] ?: Int.MAX_VALUE) else 0).takeIf { it != 0 }
                ?: compareValues(if (a.tier.ordinal <= 2) 0 else a.tier.ordinal, if (b.tier.ordinal <= 2) 0 else b.tier.ordinal).takeIf { it != 0 }
                ?: compareValues(b.score, a.score).takeIf { it != 0 }
                ?: compareValues(a.tier.ordinal, b.tier.ordinal).takeIf { it != 0 }
                ?: naturalNameComparator.compare(a.foldedName, b.foldedName).takeIf { it != 0 }
                ?: a.channel.id.compareTo(b.channel.id)
        }.let { if (limit == null) it else it.take(limit) }.map { it.channel }
    }
}
