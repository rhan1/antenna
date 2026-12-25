package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.guide.GuideGzip
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSources
import io.github.rhan1.antenna.core.guide.GuideXMLTVParser
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import io.github.rhan1.antenna.core.guide.GuideDirectoryResolver
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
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
) {
    constructor(context: Context, client: OkHttpClient = Http.client, online: () -> Boolean = { true }) :
        this(context.filesDir, client, online)
    private val directory = File(filesDir, "guides").apply { mkdirs() }
    private val catalogGuides = File(filesDir, "catalog/guides.source.json")
    private val resolver = GuideDirectoryResolver({
        if (!catalogGuides.isFile || now() - catalogGuides.lastModified() >= GuideDirectoryResolver.CACHE_MILLIS) {
            downloadFile(client, "https://iptv-org.github.io/api/guides.json", catalogGuides)
        }
        catalogGuides.inputStream().buffered()
    }, clock = now)
    private val cache = mutableMapOf<String, Map<String, List<GuideProgram>>>()
    private val failed = mutableMapOf<String, Long>()
    private val stateLock = Any()
    private val resolverLock = Mutex()
    private val locks = ConcurrentHashMap<String, Mutex>()
    suspend fun programs(code: String, channel: String): List<GuideProgram> {
        val descriptor = GuideSources.source(code) ?: return emptyList()
        if (!code.matches(Regex("[A-Za-z0-9_-]+"))) return emptyList()
        return locks.getOrPut(code) { Mutex() }.withLock {
            withContext(Dispatchers.IO) {
                val file = File(directory, "$code.xml")
                val now = this@GuideStore.now()
                val failureFile = File(directory, "$code.failed")
                val accessFile = File(directory, "$code.access")
                var cached = synchronized(stateLock) { cache[code] }
                if (cached == null && file.isFile) {
                    runCatching { GuideXMLTVParser.parse(file.readBytes()) }.getOrNull()?.takeIf { it.isNotEmpty() }?.let {
                        synchronized(stateLock) { cache[code] = it }
                        cached = it
                    }
                }
                val lastFailure = maxOf(synchronized(stateLock) { failed[code] ?: 0L }, readFailureTime(failureFile))
                val stale = !file.isFile || cached == null || now - file.lastModified() >= REFRESH
                if (online() && stale && now - lastFailure >= FAILURE_RETRY) {
                    val tmp = File(directory, "$code.tmp")
                    try {
                        val resolved = resolverLock.withLock { resolver.resolve(descriptor.url) }
                        val bytes = client.newCall(Request.Builder().url(resolved).build()).execute().use { response ->
                            check(response.isSuccessful); GuideGzip.decompress(response.body.bytes())
                        }
                        val parsed = GuideXMLTVParser.parse(bytes)
                        check(parsed.isNotEmpty())
                        tmp.writeBytes(bytes)
                        tmp.setLastModified(now)
                        check(tmp.renameTo(file))
                        synchronized(stateLock) { cache[code] = parsed; failed.remove(code) }
                        cached = parsed
                        failureFile.delete()
                        touch(accessFile, now)
                        evict(code)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        if (online()) {
                            synchronized(stateLock) { failed[code] = now }
                            writeFailureTime(failureFile, now)
                        }
                    } finally {
                        tmp.delete()
                    }
                }
                if (file.isFile) touch(accessFile, now)
                cached?.get(channel).orEmpty()
            }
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
    private fun evict(protecting: String? = null) = synchronized(stateLock) {
        val files = directory.listFiles()?.filter { it.extension == "xml" }?.sortedBy { File(directory, "${it.nameWithoutExtension}.access").lastModified().takeIf { time -> time > 0 } ?: it.lastModified() }.orEmpty()
        var size = files.sumOf { it.length() }
        for (file in files) {
            if (size <= LIMIT) break
            if (file.nameWithoutExtension == protecting) continue
            size -= file.length(); file.delete(); File(directory, "${file.nameWithoutExtension}.access").delete(); cache.remove(file.nameWithoutExtension)
        }
    }
    companion object {
        const val REFRESH = 24 * 60 * 60 * 1000L
        const val FAILURE_RETRY = 15 * 60 * 1000L
        const val LIMIT = 150L * 1024 * 1024
    }
}
