package io.github.rhan1.antenna.data

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.*
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSchedule
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

data class NowNext(val now: GuideProgram?, val next: GuideProgram?)
data class FilterOption(val name: String, val code: String, val count: Int)
class AntennaRepository(context: Context) {
    private val appContext = context.applicationContext
    val prefs = AppPrefs(appContext)
    val availability = AvailabilityStore(appContext.filesDir, online = ::hasInternet)
    private val store = CatalogStore(appContext)
    private val guides = GuideStore(appContext)
    private var guideMap = GuideMap()
    private var popular = PopularityCatalog()
    private val mutableCatalog = MutableStateFlow(Catalog(Seed.channels))
    val catalog: StateFlow<Catalog> = mutableCatalog
    @Volatile private var lookup = ChannelLookup(Seed.channels)
    private val mutableDirectory = MutableStateFlow(DirectoryData())
    val directory: StateFlow<DirectoryData> = mutableDirectory
    private val mutableIndex = MutableStateFlow(DirectoryIndex.build(Seed.channels, DirectoryData(), emptyList()))
    val index: StateFlow<DirectoryIndex> = mutableIndex
    private val mutableCachedLoaded = MutableStateFlow(false)
    val cachedLoaded: StateFlow<Boolean> = mutableCachedLoaded
    private val mutableReady = MutableStateFlow(false)
    val ready: StateFlow<Boolean> = mutableReady
    private val mutableLoading = MutableStateFlow(false)
    val loading: StateFlow<Boolean> = mutableLoading
    /** Android has reached the internet over this network; a hotel login page or a dead router does not count. */
    private fun hasInternet(): Boolean {
        val connectivity = appContext.getSystemService(ConnectivityManager::class.java)
        val network = connectivity.getNetworkCapabilities(connectivity.activeNetwork) ?: return false
        return network.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) && network.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }
    private suspend fun setSnapshot(snapshot: CatalogStore.Snapshot) = withContext(Dispatchers.Default) {
        availability.retainChannels(snapshot.catalog.channels)
        val index = snapshot.index
        mutableDirectory.value = snapshot.directory
        mutableIndex.value = index
        lookup = ChannelLookup(snapshot.catalog.channels)
        mutableCatalog.value = snapshot.catalog
    }
    suspend fun start() {
        val startedAt = System.nanoTime()
        mutableLoading.value = true
        // Seed rows are already published; allow playback before any disk or network work.
        mutableCachedLoaded.value = true
        try {
            withContext(Dispatchers.IO) {
                guideMap = runCatching { GuideMap.parse(appContext.assets.open("guide-map.json").bufferedReader().use { it.readText() }) }.getOrDefault(GuideMap())
                popular = runCatching { PopularityCatalog.parse(appContext.assets.open("popular.json").bufferedReader().use { it.readText() }) }.getOrDefault(PopularityCatalog())
            }
            val cached = withContext(Dispatchers.IO) { store.loadCached() }
            if (cached != null) {
                setSnapshot(cached)
                mutableReady.value = true
                AntennaLog.event("catalog ready channels=${catalog.value.channels.size} ms=${(System.nanoTime() - startedAt) / 1_000_000} source=cache")
            }
            if (withContext(Dispatchers.IO) { store.needsRefresh() }) {
                try {
                    setSnapshot(store.refresh())
                    mutableReady.value = true
                    AntennaLog.event("catalog ready channels=${catalog.value.channels.size} ms=${(System.nanoTime() - startedAt) / 1_000_000} source=refresh")
                }
                catch (e: kotlinx.coroutines.CancellationException) { throw e }
                catch (_: Exception) { AntennaLog.event("catalog refresh failed") }
            }
        } finally { mutableLoading.value = false }
    }
    fun hasGuide(channel: Channel): Boolean = guideMap.hasMatch(channel)
    suspend fun nowNext(channel: Channel): NowNext? {
        val now = System.currentTimeMillis()
        for (row in guideMap.matchingRows(channel)) {
            val programs = guides.programs(row.source, row.sourceChannel)
            val (current, next) = GuideSchedule.nowNext(programs, now)
            if (current != null || next != null) return NowNext(current, next)
        }
        return null
    }
    suspend fun programs(channel: Channel, fromMillis: Long, toMillis: Long): List<GuideProgram> {
        for (row in guideMap.matchingRows(channel)) {
            val programs = guides.programs(row.source, row.sourceChannel)
                .filter { it.stopMillis > fromMillis && it.startMillis < toMillis }
            if (programs.isNotEmpty()) return programs
        }
        return emptyList()
    }
    fun filtered(filter: GuideFilterState, favorites: List<String>, routingActive: Boolean): List<Channel> {
        val channels = DirectoryFilter.apply(catalog.value.channels, filter, directory.value, index.value, favorites, availability::verifiedLines, ::hasGuide)
        val countryNames = catalog.value.countries.associate { it.code to it.name }
        val fields = channels.associate { row -> val detail = directory.value.details[row.id]; row.id to (listOf(countryNames[row.country].orEmpty(), detail?.network.orEmpty(), detail?.city.orEmpty()) + detail?.languages.orEmpty().map { it.name }) }
        val context = PopularityContext(favorites, prefs.history.snapshot(), popular, channels.filter(::hasGuide).map { it.id }.toSet())
        val ranked = PopularityRanking.rank(channels, filter.searchText, context, fields)
        return if (filter.hideUnavailable) ranked.filterNot { availability.isUnavailable(it, routingActive) } else ranked
    }
    fun countryOptions(filter: GuideFilterState): List<CountryMatcher.Option> {
        val region = filter.region
        return if (region != null) {
            index.value.countriesInRegion(region).filter { it.count > 0 }.map { CountryMatcher.Option(it.code, it.name, it.flag, it.count) }
        } else {
            catalog.value.countries.map { CountryMatcher.Option(it.code, it.name, it.flag, index.value.countryCount(it.code)) }.filter { it.count > 0 }
        }
    }
    fun regionOptions(filter: GuideFilterState): List<FilterOption> {
        return index.value.regions.map { FilterOption(it.name, it.code, it.count) }
    }
    fun categoryOptions(filter: GuideFilterState): List<FilterOption> {
        val rows = filtered(filter.copy(category = null, searchText = ""), prefs.favorites.value, false)
        val names = catalog.value.categories.associate { it.id to it.name }
        return rows.flatMap { directory.value.details[it.id]?.categories ?: it.categories }.groupingBy { it }.eachCount().map { (code, count) -> FilterOption(names[code] ?: code, code, count) }.sortedWith(compareBy(naturalNameComparator) { it.name })
    }
    fun languageOptions(filter: GuideFilterState): List<FilterOption> {
        val rows = filtered(filter.copy(language = null, searchText = ""), prefs.favorites.value, false)
        return rows.flatMap { directory.value.details[it.id]?.languages.orEmpty().distinctBy { language -> language.code } }.groupBy { it.code }.map { (code, values) -> FilterOption(values.first().name, code, values.size) }.sortedWith(compareBy(naturalNameComparator) { it.name })
    }
    fun channel(id: String): Channel? = lookup.find(id)
}

/** Finds a channel by its id, or by the id the same channel has in the other list (offline seed or catalog), without walking the list. */
internal class ChannelLookup(channels: List<Channel>) {
    private val byId = HashMap<String, Channel>(channels.size * 2)
    private val byCatalogKey = HashMap<String, Channel>()
    init {
        for (channel in channels) {
            byId.putIfAbsent(channel.id, channel)
            Seed.catalogKey(channel.id)?.let { byCatalogKey.putIfAbsent(it, channel) }
        }
    }
    fun find(id: String): Channel? = byId[id] ?: byCatalogKey[id] ?: Seed.catalogKey(id)?.let(byId::get)
}
