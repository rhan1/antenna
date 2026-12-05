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
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.decodeFromStream
import kotlinx.serialization.json.encodeToStream
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient

@OptIn(ExperimentalSerializationApi::class)
class CatalogStore internal constructor(private val dir: File, private val client: OkHttpClient = Http.client) {
    constructor(context: Context, client: OkHttpClient = Http.client) : this(File(context.filesDir, "catalog"), client)
    data class Snapshot(val catalog: Catalog, val directory: DirectoryData)
    private val json = Json { ignoreUnknownKeys = true }
    private val mutex = Mutex()
    private val catalogFile = File(dir, "catalog.json"); private val directoryFile = File(dir, "directory.json"); private val attemptFile = File(dir, "last-attempt")
    fun loadCached(): Snapshot {
        val catalog = runCatching { catalogFile.inputStream().buffered().use { json.decodeFromStream<Catalog>(it) } }.getOrElse { Catalog(emptyList()) }
        val directory = runCatching { directoryFile.inputStream().buffered().use { json.decodeFromStream<DirectoryData>(it) } }.getOrElse { DirectoryData() }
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
            val names = listOf("channels", "feeds", "streams", "logos", "categories", "countries", "regions", "subdivisions", "languages", "timezones", "guides")
            val files = names.associateWith { name ->
                File(dir, "$name.source.json").also {
                    downloadFile(client, "https://iptv-org.github.io/api/$name.json", it)
                }
            }
            val now = System.currentTimeMillis()
            val catalog = withInputs(files, listOf("channels", "feeds", "streams", "logos", "categories", "countries")) {
                CatalogBuilder.build(it[0], it[1], it[2], it[3], it[4], it[5], now)
            }
            val merged = Seed.merge(Seed.channels, catalog)
            val directory = withInputs(files, listOf("channels", "feeds", "streams", "regions", "subdivisions", "languages", "timezones")) {
                DirectoryBuilder.build(it[0], it[1], it[2], it[3], it[4], it[5], it[6], merged.channels, now)
            }
            writeCache(catalogFile) { json.encodeToStream(catalog, it) }
            writeCache(directoryFile) { json.encodeToStream(directory, it) }
            Snapshot(merged, directory)
        }
    }
    private inline fun <T> withInputs(files: Map<String, File>, names: List<String>, block: (List<java.io.InputStream>) -> T): T {
        val inputs = mutableListOf<java.io.InputStream>()
        try {
            names.forEach { inputs += files.getValue(it).inputStream().buffered() }
            return block(inputs)
        } finally { inputs.forEach { it.close() } }
    }
    private fun writeCache(target: File, write: (java.io.OutputStream) -> Unit) {
        val temporary = File.createTempFile(target.name, ".tmp", dir)
        try {
            temporary.outputStream().buffered().use(write)
            check(temporary.renameTo(target))
        } finally { temporary.delete() }
    }
    companion object { const val REFRESH_MILLIS = 24 * 60 * 60 * 1000L }
}
