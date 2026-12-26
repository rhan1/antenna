package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.guide.GuideGzip
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSources
import io.github.rhan1.antenna.core.guide.GuideXMLTVParser
import java.io.BufferedInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.zip.GZIPOutputStream
import io.github.rhan1.antenna.core.guide.GuideDirectoryResolver
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

class GuideStore internal constructor(
    filesDir: File,
    private val client: OkHttpClient = Http.client,
    private val online: () -> Boolean = { true },
    private val now: () -> Long = System::currentTimeMillis,
    private val wantedChannels: (String) -> Set<String>? = { null },
    private val maxMemorySources: Int = MAX_MEMORY_SOURCES,
    /** The address the list of guides gives for a source; without one the built-in address counts. */
    private val address: (String) -> String? = { null },
) {
    constructor(
        context: Context,
        client: OkHttpClient = Http.client,
        online: () -> Boolean = { true },
        wantedChannels: (String) -> Set<String>? = { null },
        address: (String) -> String? = { null },
    ) : this(context.filesDir, client, online, wantedChannels = wantedChannels, address = address)
    private val directory = File(filesDir, "guides").apply { mkdirs() }
    private val resolver = GuideDirectoryResolver({
        val response = client.newCall(Request.Builder().url("https://iptv-org.github.io/api/guides.json").build()).execute()
        if (!response.isSuccessful) {
            response.close()
            throw IOException("Guide directory unavailable")
        }
        response.body.byteStream()
    }, File(directory, "folder"), File(filesDir, "catalog/guides.source.json"))
    private val cache = LinkedHashMap<String, Map<String, List<GuideProgram>>>(16, 0.75f, true)
    private val failed = mutableMapOf<String, Long>()
    private val stateLock = Any()
    private val refreshScope = CoroutineScope(Dispatchers.IO)
    private val refreshing = ConcurrentHashMap<String, Map<String, List<GuideProgram>>>()
    private val locks = ConcurrentHashMap<String, Mutex>()
    suspend fun programs(code: String, channel: String): List<GuideProgram> {
        val listing = address(code) ?: GuideSources.source(code)?.url ?: return emptyList()
        if (!code.matches(Regex("[A-Za-z0-9_-]+"))) return emptyList()
        return locks.getOrPut(code) { Mutex() }.withLock {
            refreshing[code]?.let { return@withLock it[channel].orEmpty() }
            withContext(Dispatchers.IO) {
                val gzFile = File(directory, "$code.xml.gz")
                val legacyFile = File(directory, "$code.xml")
                val diskFile = when {
                    gzFile.isFile -> gzFile
                    legacyFile.isFile -> legacyFile
                    else -> null
                }
                val wanted = wantedChannels(code)
                val now = this@GuideStore.now()
                val failureFile = File(directory, "$code.failed")
                val accessFile = File(directory, "$code.access")
                var cached = synchronized(stateLock) { cache[code] }
                if (cached == null && diskFile != null) {
                    runCatching { parseFile(diskFile, wanted) }.getOrNull()?.takeIf { it.isNotEmpty() }?.let {
                        putCache(code, it)
                        cached = it
                    }
                }
                val lastFailure = maxOf(synchronized(stateLock) { failed[code] ?: 0L }, readFailureTime(failureFile))
                val stale = diskFile == null || cached == null || now - diskFile.lastModified() >= REFRESH
                fun refresh(): Map<String, List<GuideProgram>>? {
                    val tmp = File(directory, "$code.tmp")
                    try {
                        fun download(url: String): Map<String, List<GuideProgram>> {
                            client.newCall(Request.Builder().url(url).build()).execute().use { response ->
                                check(response.isSuccessful)
                                writePacked(response.body.byteStream(), tmp)
                            }
                            return parseFile(tmp, wanted).also { check(it.isNotEmpty()) }
                        }
                        val revision = resolver.revision
                        val resolved = resolver.resolve(listing)
                        val parsed = try {
                            download(resolved)
                        } catch (e: Exception) {
                            if (e is CancellationException || resolved == listing || !online()) throw e
                            val updated = resolver.resolve(listing, refreshIfRevision = revision)
                            if (updated == resolved) throw e
                            download(updated)
                        }
                        tmp.setLastModified(now)
                        check(tmp.renameTo(gzFile))
                        legacyFile.delete()
                        putCache(code, parsed)
                        synchronized(stateLock) { failed.remove(code) }
                        failureFile.delete()
                        touch(accessFile, now)
                        evict(code)
                        return parsed
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        if (online()) {
                            synchronized(stateLock) { failed[code] = now }
                            writeFailureTime(failureFile, now)
                        }
                        return null
                    } finally {
                        tmp.delete()
                    }
                }
                if (diskFile != null) touch(accessFile, now)
                if (online() && stale && now - lastFailure >= FAILURE_RETRY) {
                    val saved = cached
                    if (saved != null && saved.values.any { rows -> rows.any { it.stopMillis > now } }) {
                        refreshing[code] = saved
                        refreshScope.launch {
                            try { refresh() } finally { refreshing.remove(code) }
                        }
                    } else {
                        cached = refresh() ?: saved
                    }
                }
                cached?.get(channel).orEmpty()
            }
        }
    }
    private fun parseFile(file: File, channels: Set<String>?): Map<String, List<GuideProgram>> =
        file.inputStream().buffered().use { raw ->
            GuideGzip.openStream(raw).use { GuideXMLTVParser.parse(it, channels) }
        }
    private fun writePacked(input: InputStream, target: File) {
        val buffered = BufferedInputStream(input)
        buffered.mark(2)
        val b0 = buffered.read()
        val b1 = buffered.read()
        buffered.reset()
        val isGzip = b0 == 0x1f && b1 == 0x8b
        target.outputStream().buffered().use { out ->
            if (isGzip) buffered.copyTo(out)
            else GZIPOutputStream(out).use { gz -> buffered.copyTo(gz) }
        }
    }
    private fun putCache(code: String, parsed: Map<String, List<GuideProgram>>) = synchronized(stateLock) {
        cache[code] = parsed
        val cap = maxMemorySources.coerceAtLeast(1)
        val iterator = cache.entries.iterator()
        while (cache.size > cap && iterator.hasNext()) {
            iterator.next()
            iterator.remove()
        }
    }
    private fun readFailureTime(file: File): Long {
        if (!file.isFile) return 0L
        return try { file.readText().trim().toLongOrNull() ?: file.lastModified() } catch (_: IOException) { file.lastModified() }
    }
    private fun writeFailureTime(file: File, at: Long) {
        try { file.writeText(at.toString()); file.setLastModified(at) } catch (_: IOException) { }
    }
    private fun touch(file: File, at: Long) {
        try { file.writeText(""); file.setLastModified(at) } catch (_: IOException) { }
    }
    private fun codeOf(file: File): String? = when {
        file.name.endsWith(".xml.gz") -> file.name.removeSuffix(".xml.gz")
        file.name.endsWith(".xml") -> file.name.removeSuffix(".xml")
        else -> null
    }
    private fun evict(protecting: String? = null) = synchronized(stateLock) {
        val files = directory.listFiles()?.mapNotNull { file -> codeOf(file)?.let { file to it } }
            ?.sortedBy { (file, code) -> File(directory, "$code.access").lastModified().takeIf { time -> time > 0 } ?: file.lastModified() }
            .orEmpty()
        var size = files.sumOf { it.first.length() }
        for ((file, code) in files) {
            if (size <= LIMIT) break
            if (code == protecting) continue
            size -= file.length(); file.delete(); File(directory, "$code.access").delete(); cache.remove(code)
        }
    }
    internal fun loadedSourceCodes(): Set<String> = synchronized(stateLock) { cache.keys.toSet() }
    internal fun cachedProgramCount(): Int = synchronized(stateLock) { cache.values.sumOf { byChannel -> byChannel.values.sumOf { it.size } } }
    companion object {
        const val REFRESH = 24 * 60 * 60 * 1000L
        const val FAILURE_RETRY = 15 * 60 * 1000L
        const val LIMIT = 150L * 1024 * 1024
        const val MAX_MEMORY_SOURCES = 16
    }
}
