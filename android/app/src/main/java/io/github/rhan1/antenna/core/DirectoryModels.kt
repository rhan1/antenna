package io.github.rhan1.antenna.core

import kotlinx.serialization.Serializable

@Serializable data class DirectoryNamedCode(val code: String, val name: String)
@Serializable data class StreamDetails(val url: String, val quality: String? = null, val labels: List<String> = emptyList(), val title: String? = null, val userAgent: String? = null, val referrer: String? = null)
@Serializable data class ChannelDetails(val altNames: List<String> = emptyList(), val network: String? = null, val owners: List<String> = emptyList(), val country: String? = null, val subdivision: String? = null, val city: String? = null, val broadcastArea: List<DirectoryNamedCode> = emptyList(), val languages: List<DirectoryNamedCode> = emptyList(), val categories: List<String> = emptyList(), val timezones: List<String> = emptyList(), val format: String? = null, val launched: String? = null, val closed: String? = null, val replacedBy: String? = null, val website: String? = null, val isNSFW: Boolean? = null, val feedName: String? = null, val otherFeedNames: List<String> = emptyList(), val streams: List<StreamDetails> = emptyList())
@Serializable data class DirectoryRegion(val code: String, val name: String, val countries: List<String>)
@Serializable data class DirectorySubdivision(val code: String, val country: String, val name: String)
@Serializable data class DirectoryTimeZone(val id: String, val utcOffset: String, val countries: List<String>)
@Serializable data class DirectoryData(val details: Map<String, ChannelDetails> = emptyMap(), val regions: List<DirectoryRegion> = emptyList(), val subdivisions: List<DirectorySubdivision> = emptyList(), val languages: List<DirectoryNamedCode> = emptyList(), val timezones: List<DirectoryTimeZone> = emptyList(), val fetchedAtMillis: Long? = null)
/** [countryChosen]: a country, a region or "All" of them was picked: the default country no longer applies, until Clear filters. */
@Serializable data class GuideFilterState(val searchText: String = "", val favoritesOnly: Boolean = false, val hasGuideOnly: Boolean = false, val hideUnavailable: Boolean = false, val region: String? = null, val country: String? = null, val category: String? = null, val language: String? = null, val subdivision: String? = null, val minQualityLines: Int? = null, val countryChosen: Boolean = false) {
    /** What the guide lists: the default country until one is chosen, also after an update. Favorites and search still cover every country. */
    fun withDefaultCountry(): GuideFilterState =
        if (countryChosen || country != null || region != null || favoritesOnly || searchText.isNotEmpty()) this else copy(country = DEFAULT_COUNTRY)
    companion object { const val DEFAULT_COUNTRY = "US" }
}
