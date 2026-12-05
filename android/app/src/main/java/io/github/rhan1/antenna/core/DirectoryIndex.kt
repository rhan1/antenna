package io.github.rhan1.antenna.core

import kotlinx.serialization.Serializable

@Serializable data class DirectoryIndex(val regions: List<RegionNode>, val international: CountryNode, private val countriesByCode: Map<String, CountryNode>) {
    @Serializable data class SubdivisionNode(val code: String, val name: String, val count: Int)
    @Serializable data class CountryNode(val code: String, val name: String, val flag: String, val count: Int, val subdivisions: List<SubdivisionNode>)
    @Serializable data class RegionNode(val code: String, val name: String, val count: Int, val countries: List<CountryNode>)
    fun countryCount(code: String) = countriesByCode[code]?.count ?: 0
    fun region(code: String) = regions.firstOrNull { it.code == code }
    fun countriesInRegion(code: String) = region(code)?.countries.orEmpty()
    fun regionsContaining(country: String) = regions.filter { r -> r.countries.any { it.code == country } }
    companion object {
        fun build(channels: List<Channel>, data: DirectoryData, countries: List<CatalogCountry>): DirectoryIndex {
            val counts = mutableMapOf<String, MutableSet<String>>(); val subs = mutableMapOf<String, MutableSet<String>>(); val international = mutableSetOf<String>()
            for (channel in channels) {
                val detail = data.details[channel.id]; val key = Seed.catalogKey(channel.id) ?: channel.id
                val identity = if (key.startsWith("stream:")) key else key.substringBefore('@')
                val country = detail?.country ?: channel.country
                if (country.isNullOrEmpty()) { international.add(identity); continue }
                counts.getOrPut(country) { mutableSetOf() }.add(identity)
                detail?.subdivision?.let { subs.getOrPut(it) { mutableSetOf() }.add(identity) }
            }
            val info = countries.distinctBy { it.code }.associateBy { it.code }
            val codes = info.keys + counts.keys + data.regions.flatMap { it.countries }
            val nodes = codes.associateWith { code ->
                val children = data.subdivisions.filter { it.country == code }.map { SubdivisionNode(it.code, it.name, subs[it.code]?.size ?: 0) }.sortedWith(compareBy(naturalNameComparator) { it.name })
                CountryNode(code, info[code]?.name ?: code, info[code]?.flag ?: "", counts[code]?.size ?: 0, children)
            }
            val regions = data.regions.map { r ->
                val children = r.countries.mapNotNull { nodes[it] }.sortedWith(compareBy(naturalNameComparator) { it.name })
                RegionNode(r.code, r.name, children.sumOf { it.count }, children)
            }.sortedWith(compareBy(naturalNameComparator) { it.name })
            return DirectoryIndex(regions, CountryNode("", "International", "", international.size, emptyList()), nodes)
        }
    }
}
