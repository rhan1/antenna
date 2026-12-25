package io.github.rhan1.antenna.core

import java.text.Normalizer
import java.util.Locale

object DirectoryFilter {
    private val combiningMarks = Regex("\\p{Mn}")
    private val whitespace = Regex("\\s+")
    fun apply(channels: List<Channel>, filter: GuideFilterState, data: DirectoryData, index: DirectoryIndex, favorites: List<String>, verifiedLines: (Channel) -> Int? = { null }, hasGuide: (Channel) -> Boolean): List<Channel> {
        fun fold(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD).replace(combiningMarks, "").lowercase(Locale.ROOT)
        val tokens = filter.searchText.split(whitespace).filter { it.isNotEmpty() }.map(::fold)
        val tokenShortcuts = tokens.map(CountryMatcher::shortcutCode)
        val favoriteOrder = favorites.withIndex().reversed().associate { it.value to it.index }
        val regionCountries = filter.region?.let { r -> index.countriesInRegion(r).map { it.code }.toSet() }
        val countryNames = index.regions.flatMap { it.countries }.associate { it.code to it.name }
        val result = channels.filter { row ->
            val detail = data.details[row.id]; val country = detail?.country ?: row.country
            (!filter.favoritesOnly || row.id in favoriteOrder) &&
                (filter.country == null || filter.country == country) &&
                (regionCountries == null || country in regionCountries) &&
                (filter.subdivision == null || detail?.subdivision == filter.subdivision) &&
                (filter.category == null || filter.category in (detail?.categories ?: row.categories)) &&
                (filter.language == null || detail?.languages?.any { it.code == filter.language } == true) &&
                (filter.minQualityLines == null || effectiveLines(row, verifiedLines) >= filter.minQualityLines) &&
                (!filter.hasGuideOnly || hasGuide(row)) &&
                tokens.indices.all { i ->
                    val token = tokens[i]; val code = tokenShortcuts[i]
                    (code != null && country == code) || fold((listOf(row.name, country.orEmpty(), countryNames[country].orEmpty(), detail?.network.orEmpty(), detail?.city.orEmpty()) + row.altNames + row.categories + detail?.languages.orEmpty().map { it.name }).joinToString("\u0001")).contains(token)
                }
        }
        return if (filter.favoritesOnly) result.sortedBy { favoriteOrder[it.id] ?: Int.MAX_VALUE } else result
    }
}
