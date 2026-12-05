package io.github.rhan1.antenna.core

import java.util.Locale
import java.io.InputStream
import kotlinx.serialization.Serializable

object DirectoryBuilder {
    @Serializable private data class Station(val id: String, val alt_names: List<String>? = null, val network: String? = null, val owners: List<String>? = null, val country: String? = null, val subdivision: String? = null, val city: String? = null, val categories: List<String>? = null, val launched: String? = null, val closed: String? = null, val replaced_by: String? = null, val website: String? = null, val is_nsfw: Boolean? = null)
    @Serializable private data class Feed(val channel: String, val id: String, val name: String? = null, val is_main: Boolean? = null, val broadcast_area: List<String>? = null, val languages: List<String>? = null, val timezones: List<String>? = null, val format: String? = null)
    @Serializable private data class Stream(val channel: String? = null, val feed: String? = null, val url: String, val quality: String? = null, val labels: List<String>? = null, val title: String? = null, val user_agent: String? = null, val referrer: String? = null)
    @Serializable private data class Zone(val id: String, val utc_offset: String, val countries: List<String>)
    fun build(channels: String, feeds: String, streams: String, regions: String, subdivisions: String, languages: String, timezones: String, listed: List<Channel>, fetchedAtMillis: Long? = null): DirectoryData =
        build(channels.byteInputStream(), feeds.byteInputStream(), streams.byteInputStream(), regions.byteInputStream(), subdivisions.byteInputStream(), languages.byteInputStream(), timezones.byteInputStream(), listed, fetchedAtMillis)

    fun build(channels: InputStream, feeds: InputStream, streams: InputStream, regions: InputStream, subdivisions: InputStream, languages: InputStream, timezones: InputStream, listed: List<Channel>, fetchedAtMillis: Long? = null): DirectoryData {
        val listedKeys = listed.map { Seed.catalogKey(it.id) ?: it.id }.toHashSet()
        val stationIds = listedKeys.filterNot { it.startsWith("stream:") }.map { it.substringBefore('@') }.toHashSet()
        val stations = rowsForIds<Station>(channels, "id", stationIds).distinctBy { it.id }.associateBy { it.id }
        val fs = rowsForIds<Feed>(feeds, "channel", stationIds).groupBy { it.channel }
        val rs = rows<DirectoryRegion>(regions).toList(); val ss = rows<DirectorySubdivision>(subdivisions).toList(); val ls = rows<DirectoryNamedCode>(languages).toList()
        val zones = rows<Zone>(timezones).map { DirectoryTimeZone(it.id, it.utc_offset, it.countries) }.toList()
        val regionNames = rs.associate { it.code to it.name }; val subNames = ss.associate { it.code to it.name }; val langNames = ls.associate { it.code to it.name }
        val grouped = mutableMapOf<String, MutableList<StreamDetails>>()
        for (row in rows<Stream>(streams)) {
            if (!CatalogBuilder.isListableStreamURL(row.url)) continue
            val key = if (row.channel == null) {
                var hash = 14695981039346656037uL
                for (byte in row.url.toByteArray(Charsets.UTF_8)) hash = (hash xor byte.toUByte().toULong()) * 1099511628211uL
                "stream:${hash.toString(16)}"
            } else row.channel + "@" + (row.feed ?: fs[row.channel]?.firstOrNull { it.is_main == true }?.id ?: "main")
            if (key !in listedKeys) continue
            grouped.getOrPut(key) { mutableListOf() }.add(StreamDetails(row.url, row.quality, row.labels.orEmpty(), row.title, row.user_agent, row.referrer))
        }
        val details = listed.associate { row ->
            val key = Seed.catalogKey(row.id) ?: row.id
            if (key.startsWith("stream:")) row.id to ChannelDetails(streams = grouped[key].orEmpty()) else {
                val station = stations[key.substringBefore('@')]; val feedId = key.substringAfter('@', "main"); val feedRows = fs[key.substringBefore('@')].orEmpty(); val feed = feedRows.firstOrNull { it.id == feedId }
                val areas = feed?.broadcast_area.orEmpty().map { code ->
                    val type = code.substringBefore('/'); val value = code.substringAfter('/', code)
                    val name = when (type) { "r" -> regionNames[value]; "s" -> subNames[value]; else -> Locale("", value).getDisplayCountry(Locale.US).takeIf { it.isNotEmpty() } }
                    DirectoryNamedCode(code, name ?: value)
                }
                row.id to ChannelDetails(altNames = station?.alt_names.orEmpty(), network = station?.network, owners = station?.owners.orEmpty(), country = station?.country, subdivision = station?.subdivision, city = station?.city, broadcastArea = areas, languages = feed?.languages.orEmpty().map { DirectoryNamedCode(it, langNames[it] ?: it) }, categories = station?.categories.orEmpty(), timezones = feed?.timezones.orEmpty(), format = feed?.format, launched = station?.launched, closed = station?.closed, replacedBy = station?.replaced_by, website = station?.website, isNSFW = station?.is_nsfw, feedName = feed?.name, otherFeedNames = feedRows.filter { it.id != feedId }.mapNotNull { it.name }, streams = grouped[key].orEmpty())
            }
        }
        return DirectoryData(details, rs, ss, ls, zones, fetchedAtMillis)
    }
}
