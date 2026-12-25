package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.Catalog
import io.github.rhan1.antenna.core.CatalogBuilder
import io.github.rhan1.antenna.core.DirectoryBuilder
import io.github.rhan1.antenna.core.DirectoryData
import io.github.rhan1.antenna.core.DirectoryIndex
import io.github.rhan1.antenna.core.Seed
import java.io.File
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.decodeFromStream
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient

@OptIn(ExperimentalSerializationApi::class)
class CatalogStore internal constructor(private val dir: File, private val client: OkHttpClient = Http.client) {
    constructor(context: Context, client: OkHttpClient = Http.client) : this(File(context.filesDir, "catalog"), client)
    @Serializable data class Snapshot(val catalog: Catalog, val directory: DirectoryData,
        val index: DirectoryIndex = DirectoryIndex.build(catalog.channels, directory, catalog.countries))
    private val json = Json { ignoreUnknownKeys = true }
    private val mutex = Mutex()
    private val catalogFile = File(dir, "catalog.json")
    private val directoryFile = File(dir, "directory.json")
    private val snapshotFile = File(dir, "built-v2.bin")
    private val legacySnapshotFile = File(dir, "built-v1.bin")
    private val attemptFile = File(dir, "last-attempt")
    private var loaded = false
    private var cached: Snapshot? = null

    fun loadCached(): Snapshot? {
        if (loaded) return cached
        loaded = true
        cached = if (snapshotFile.isFile) {
            runCatching { snapshotFile.inputStream().use { CatalogSnapshotCodec.read(it, snapshotFile.length()) } }.getOrNull()
        } else if (legacySnapshotFile.isFile) {
            runCatching {
                legacySnapshotFile.inputStream().use { CatalogSnapshotCodec.read(it, legacySnapshotFile.length()) }
                    .also(::saveSnapshot)
            }.getOrNull()
        } else {
            // Upgrade existing installations once, preserving the original refresh timestamp.
            runCatching {
                val catalog = catalogFile.inputStream().buffered().use { json.decodeFromStream<Catalog>(it) }
                val directory = directoryFile.inputStream().buffered().use { json.decodeFromStream<DirectoryData>(it) }
                require(catalog.fetchedAtMillis != null && catalog.fetchedAtMillis == directory.fetchedAtMillis)
                Snapshot(Seed.merge(Seed.channels, catalog), directory).also(::saveSnapshot)
            }.getOrNull()
        }
        return cached
    }

    fun needsRefresh(): Boolean = loadCached()?.catalog?.fetchedAtMillis?.let {
        System.currentTimeMillis() - it >= REFRESH_MILLIS
    } ?: true
    suspend fun refresh(force: Boolean = false): Snapshot = mutex.withLock {
        withContext(Dispatchers.IO) {
            // A failed first download must not leave an empty catalog stuck behind the daily backoff.
            val existing = loadCached()
            val hasCache = existing != null
            if (!force && (!needsRefresh() || (hasCache && attemptFile.isFile && System.currentTimeMillis() - attemptFile.lastModified() < REFRESH_MILLIS))) return@withContext checkNotNull(existing)
            dir.mkdirs()
            attemptFile.writeText("")
            val names = listOf("channels", "feeds", "streams", "logos", "categories", "countries", "regions", "subdivisions", "languages", "timezones")
            val files = try {
                names.associateWith { name ->
                    File(dir, "$name.source.json").also {
                        downloadFile(client, "https://iptv-org.github.io/api/$name.json", it)
                    }
                }
            } catch (e: IOException) {
                // No answer (offline) does not use up the day's try: the next return to the app asks again.
                attemptFile.delete()
                throw e
            }
            val now = System.currentTimeMillis()
            val catalog = withInputs(files, listOf("channels", "feeds", "streams", "logos", "categories", "countries")) {
                CatalogBuilder.build(it[0], it[1], it[2], it[3], it[4], it[5], now)
            }
            val merged = Seed.merge(Seed.channels, catalog)
            val directory = withInputs(files, listOf("channels", "feeds", "streams", "regions", "subdivisions", "languages", "timezones")) {
                DirectoryBuilder.build(it[0], it[1], it[2], it[3], it[4], it[5], it[6], merged.channels, now)
            }
            Snapshot(merged, directory).also {
                saveSnapshot(it)
                cached = it
                loaded = true
            }
        }
    }
    private inline fun <T> withInputs(files: Map<String, File>, names: List<String>, block: (List<java.io.InputStream>) -> T): T {
        val inputs = mutableListOf<java.io.InputStream>()
        try {
            names.forEach { inputs += files.getValue(it).inputStream().buffered() }
            return block(inputs)
        } finally { inputs.forEach { it.close() } }
    }
    private fun saveSnapshot(snapshot: Snapshot) {
        dir.mkdirs()
        writeCache(snapshotFile) { CatalogSnapshotCodec.write(snapshot, it) }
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
