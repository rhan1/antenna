package io.github.rhan1.antenna.core

import kotlinx.serialization.Serializable

/** One playable source for a channel (port of the Mac `StreamSource`). */
@Serializable
data class StreamSource(
    val url: String,
    val userAgent: String? = null,
    val referrer: String? = null,
    /** e.g. "2160p", "720p"; null when the catalog does not say. */
    val quality: String? = null,
    val title: String? = null,
    val labels: List<String> = emptyList(),
) {
    /** Vertical resolution parsed from quality ("1080p" -> 1080), 0 when unknown. */
    val qualityLines: Int get() = quality?.lowercase()?.takeWhile { it.isDigit() }?.toIntOrNull() ?: 0
    val httpHeaders: Map<String, String> get() = buildMap {
        if (!userAgent.isNullOrEmpty()) put("User-Agent", userAgent)
        if (!referrer.isNullOrEmpty()) put("Referer", referrer)
    }
}

/** A row in the channel list (port of the Mac `Channel`). Seed ids "bloomberg-us"; catalog ids "BloombergTV.us@SD"; channel-less "stream:<hash>". */
@Serializable
data class Channel(
    val id: String,
    val name: String,
    val altNames: List<String> = emptyList(),
    /** ISO 3166-1 alpha-2 as given by iptv-org (may be "UK"). */
    val country: String? = null,
    val categories: List<String> = emptyList(),
    val logoUrl: String? = null,
    /** Ordered: the first stream is tried first, then the rest as fallbacks. */
    val streams: List<StreamSource>,
    val iptvChannelId: String? = null,
    val isSeed: Boolean = false,
)

@Serializable data class CatalogCategory(val id: String, val name: String)
@Serializable data class CatalogCountry(val code: String, val name: String, val flag: String)

@Serializable
data class Catalog(
    val channels: List<Channel>,
    val categories: List<CatalogCategory> = emptyList(),
    val countries: List<CatalogCountry> = emptyList(),
    val fetchedAtMillis: Long? = null,
)

@Serializable enum class StreamStatus { OK, OFFLINE, BLOCKED, UNKNOWN }
@Serializable data class StreamAvailability(val status: StreamStatus, val labels: List<String> = emptyList())
