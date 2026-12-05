package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.Catalog
import io.github.rhan1.antenna.core.CatalogBuilder
import io.github.rhan1.antenna.core.DirectoryBuilder
import io.github.rhan1.antenna.core.DirectoryData
import io.github.rhan1.antenna.core.Seed
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request

class CatalogStore internal constructor(private val dir: File, private val client: OkHttpClient = Http.client) {
    constructor(context: Context, client: OkHttpClient = Http.client) : this(File(context.filesDir, "catalog"), client)
    data class Snapshot(val catalog: Catalog, val directory: DirectoryData)
    private val json = Json { ignoreUnknownKeys = true }
    private val mutex = Mutex()
    private val catalogFile = File(dir, "catalog.json"); private val directoryFile = File(dir, "directory.json"); private val attemptFile = File(dir, "last-attempt")
    fun loadCached(): Snapshot {
        val catalog = runCatching { json.decodeFromString<Catalog>(catalogFile.readText()) }.getOrElse { Catalog(emptyList()) }
        val directory = runCatching { json.decodeFromString<DirectoryData>(directoryFile.readText()) }.getOrElse { DirectoryData() }
        return Snapshot(Seed.merge(Seed.channels, catalog), directory)
    }
    fun needsRefresh(): Boolean = !catalogFile.isFile || !directoryFile.isFile || System.currentTimeMillis() - catalogFile.lastModified() >= REFRESH_MILLIS
    suspend fun refresh(force: Boolean = false): Snapshot = mutex.withLock {
        withContext(Dispatchers.IO) {
            // A failed first download must not leave an empty catalog stuck behind the daily backoff.
            val hasCache = catalogFile.isFile && directoryFile.isFile
            if (!force && (!needsRefresh() || (hasCache && attemptFile.isFile && System.currentTimeMillis() - attemptFile.lastModified() < REFRESH_MILLIS))) return@withContext loadCached()
            dir.mkdirs()
            attemptFile.writeText("")
            val files = listOf("channels", "feeds", "streams", "logos", "categories", "countries", "regions", "subdivisions", "languages", "timezones", "guides").associateWith { name ->
                client.newCall(Request.Builder().url("https://iptv-org.github.io/api/$name.json").build()).execute().use { response ->
                    check(response.isSuccessful) { "Catalog request failed: $name (${response.code})" }
                    response.body.string()
                }
            }
            val now = System.currentTimeMillis()
            val catalog = CatalogBuilder.build(files.getValue("channels"), files.getValue("feeds"), files.getValue("streams"), files.getValue("logos"), files.getValue("categories"), files.getValue("countries"), now)
            val merged = Seed.merge(Seed.channels, catalog)
            val directory = DirectoryBuilder.build(files.getValue("channels"), files.getValue("feeds"), files.getValue("streams"), files.getValue("regions"), files.getValue("subdivisions"), files.getValue("languages"), files.getValue("timezones"), merged.channels, now)
            dir.mkdirs()
            File(dir, "catalog.tmp").apply { writeText(json.encodeToString(catalog)); renameTo(catalogFile) }
            File(dir, "directory.tmp").apply { writeText(json.encodeToString(directory)); renameTo(directoryFile) }
            File(dir, "guides.json").writeText(files.getValue("guides"))
            Snapshot(merged, directory)
        }
    }
    companion object { const val REFRESH_MILLIS = 24 * 60 * 60 * 1000L }
}
