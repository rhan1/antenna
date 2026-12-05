package io.github.rhan1.antenna.core

import java.net.URI
import java.util.Locale

object Seed {
    const val FIRST_LAUNCH_CHANNEL_ID = "BloombergTV.us@Plus"
    val favoriteIDs = listOf(FIRST_LAUNCH_CHANNEL_ID, "bloomberg-us", "bloomberg-asia", "bloomberg-eu", "bloomberg-aus", "bloomberg-originals")
    private val keys = mapOf("bloomberg-us" to "BloombergTV.us@US", "bloomberg-asia" to "BloombergTV.us@Asia", "bloomberg-eu" to "BloombergTV.us@Europe", "bloomberg-aus" to "BloombergTV.us@Australia", "bloomberg-originals" to "BloombergOriginals.us@US")
    fun catalogKey(id: String): String? = keys[id]
    val channels = listOf(
        Triple("bloomberg-us", "Bloomberg TV US", "us"), Triple("bloomberg-asia", "Bloomberg TV Asia", "asia"),
        Triple("bloomberg-eu", "Bloomberg TV Europe", "eu"), Triple("bloomberg-aus", "Bloomberg TV Australia", "aus"),
        Triple("bloomberg-originals", "Bloomberg Originals", "qt"),
    ).map { (id, name, path) ->
        Channel(id = id, name = name, country = "US", categories = listOf("business"),
            streams = listOf(StreamSource("https://www.bloomberg.com/media-manifest/streams/$path.m3u8", quality = when (path) { "us" -> "720p"; "qt" -> "1080p"; else -> null })),
            iptvChannelId = if (id == "bloomberg-originals") "BloombergOriginals.us" else "BloombergTV.us", isSeed = true)
    }
    private fun normalized(url: String): String = runCatching {
        val uri = URI(url)
        val host = uri.host?.lowercase(Locale.ROOT)?.removePrefix("www.") ?: return url
        URI(uri.scheme, uri.userInfo, host, uri.port, uri.path, uri.query, uri.fragment).toString()
    }.getOrDefault(url)
    fun merge(seed: List<Channel>, catalog: Catalog): Catalog {
        val seedUrls = seed.flatMap { it.streams }.map { normalized(it.url) }.toSet()
        val byId = catalog.channels.associateBy { it.id }
        val absorbed = seed.mapNotNull { catalogKey(it.id) }.toSet()
        val merged = seed.map { original ->
            val match = catalogKey(original.id)?.let { byId[it] }
            if (match == null) original else {
                val seen = seedUrls.toMutableSet()
                original.copy(streams = original.streams + match.streams.filter { seen.add(normalized(it.url)) }, logoUrl = original.logoUrl ?: match.logoUrl)
            }
        }
        val remaining = catalog.channels.filter { it.id !in absorbed }.mapNotNull { row ->
            val streams = row.streams.filterNot { normalized(it.url) in seedUrls }
            if (streams.isEmpty()) null else row.copy(streams = streams)
        }
        return catalog.copy(channels = remaining.filter { it.id == FIRST_LAUNCH_CHANNEL_ID }.take(1) + merged + remaining.filterNot { it.id == FIRST_LAUNCH_CHANNEL_ID })
    }
}
