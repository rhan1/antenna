package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.PinnedChannelsStore
import io.github.rhan1.antenna.core.PopularityHistoryStore
import io.github.rhan1.antenna.core.PopularityKeyValue
import io.github.rhan1.antenna.core.RecentChannelsStore
import io.github.rhan1.antenna.core.Seed
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.json.JSONObject

class AppPrefs(context: Context) {
    private val prefs = context.getSharedPreferences("antenna", Context.MODE_PRIVATE)
    private val json = Json { ignoreUnknownKeys = true }
    private val mutableFavorites = MutableStateFlow(prefs.getString("favorites", null)?.let { runCatching { json.decodeFromString<List<String>>(it) }.getOrNull() } ?: Seed.favoriteIDs)
    val favorites: StateFlow<List<String>> = mutableFavorites
    private val savedFilter = prefs.getString("filter", null)?.let { runCatching { json.decodeFromString<GuideFilterState>(it) }.getOrNull() }
    private val mutableFilter = MutableStateFlow(savedFilter?.copy(searchText = "") ?: GuideFilterState())
    val filter: StateFlow<GuideFilterState> = mutableFilter
    private var persistedFilter: GuideFilterState? = savedFilter
    var lastChannelId: String?
        get() = prefs.getString("lastChannelId", null)
        set(value) { prefs.edit().putString("lastChannelId", value).apply() }
    var muted: Boolean
        get() = prefs.getBoolean("muted", false)
        set(value) { prefs.edit().putBoolean("muted", value).apply() }
    var batmanCaptions: Boolean
        get() = prefs.getBoolean("batmanCaptions", false)
        set(value) { prefs.edit().putBoolean("batmanCaptions", value).apply() }
    var batmanOverrides: Map<Int, String>
        get() = runCatching {
            val obj = JSONObject(prefs.getString("batmanLineupOverrides", "{}") ?: "{}")
            obj.keys().asSequence().mapNotNull { key ->
                val index = key.toIntOrNull() ?: return@mapNotNull null
                (obj.opt(key) as? String)?.let { index to it }
            }.toMap()
        }.getOrDefault(emptyMap())
        set(value) {
            val editor = prefs.edit()
            if (value.isEmpty()) editor.remove("batmanLineupOverrides")
            else editor.putString("batmanLineupOverrides", JSONObject().apply { value.forEach { (index, id) -> put(index.toString(), id) } }.toString())
            editor.apply()
        }
    var fullScreenSwipeHintShown: Boolean
        get() = prefs.getBoolean("fullScreenSwipeHintShown", false)
        set(value) { prefs.edit().putBoolean("fullScreenSwipeHintShown", value).apply() }
    private val keyValue = object : PopularityKeyValue {
        override fun get(key: String) = prefs.getString(key, null)
        override fun put(key: String, value: String) { prefs.edit().putString(key, value).apply() }
        override fun remove(key: String) { prefs.edit().remove(key).apply() }
    }
    val history = PopularityHistoryStore(keyValue)
    val pins = PinnedChannelsStore(keyValue)
    val recents = RecentChannelsStore(keyValue, history)
    fun setFavorites(value: List<String>) { mutableFavorites.value = value; prefs.edit().putString("favorites", json.encodeToString(value)).apply() }
    fun setFilter(value: GuideFilterState) {
        mutableFilter.value = value
        val persisted = value.copy(searchText = "")
        if (persisted != persistedFilter) {
            persistedFilter = persisted
            prefs.edit().putString("filter", json.encodeToString(persisted)).apply()
        }
    }
    /** Only a channel that really played, never the stand-in shown while the catalog loads. */
    fun noteWatched(id: String) { history.noteWatched(id); recents.noteWatched(id) }
}
