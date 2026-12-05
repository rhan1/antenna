package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.guide.GuideGzip
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSources
import io.github.rhan1.antenna.core.guide.GuideXMLTVParser
import java.io.File
import io.github.rhan1.antenna.core.guide.GuideDirectoryResolver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

class GuideStore(context: Context, private val client: OkHttpClient = Http.client) {
    private val directory = File(context.filesDir, "guides").apply { mkdirs() }
    private val catalogGuides = File(context.filesDir, "catalog/guides.source.json")
    private val resolver = GuideDirectoryResolver({
        if (!catalogGuides.isFile || System.currentTimeMillis() - catalogGuides.lastModified() >= GuideDirectoryResolver.CACHE_MILLIS) {
            downloadFile(client, "https://iptv-org.github.io/api/guides.json", catalogGuides)
        }
        catalogGuides.inputStream().buffered()
    })
    private val cache = mutableMapOf<String, Map<String, List<GuideProgram>>>()
    private val failed = mutableMapOf<String, Long>()
    private val mutex = Mutex()
    suspend fun programs(code: String, channel: String): List<GuideProgram> = mutex.withLock {
        withContext(Dispatchers.IO) {
            val descriptor = GuideSources.source(code) ?: return@withContext emptyList()
            if (!code.matches(Regex("[A-Za-z0-9_-]+"))) return@withContext emptyList()
            val file = File(directory, "$code.xml")
            val now = System.currentTimeMillis()
            val failureFile = File(directory, "$code.failed")
            val accessFile = File(directory, "$code.access")
            if (cache[code] == null && file.isFile) runCatching { GuideXMLTVParser.parse(file.readBytes()) }.getOrNull()?.let { cache[code] = it }
            if ((!file.isFile || now - file.lastModified() >= REFRESH) && now - maxOf(failed[code] ?: 0L, if (failureFile.isFile) failureFile.lastModified() else 0L) >= REFRESH) {
                try {
                    val resolved = resolver.resolve(descriptor.url)
                    val bytes = client.newCall(Request.Builder().url(resolved).build()).execute().use { response ->
                        check(response.isSuccessful); GuideGzip.decompress(response.body.bytes())
                    }
                    val parsed = GuideXMLTVParser.parse(bytes)
                    File(directory, "$code.tmp").apply { writeBytes(bytes); renameTo(file) }
                    cache[code] = parsed
                    failureFile.delete()
                    accessFile.writeText("")
                    evict()
                } catch (_: Exception) { failed[code] = now; runCatching { failureFile.writeText("") } }
            }
            if (file.isFile) runCatching { accessFile.writeText("") }
            cache[code]?.get(channel).orEmpty()
        }
    }
    private fun evict() {
        val files = directory.listFiles()?.filter { it.extension == "xml" }?.sortedBy { File(directory, "${it.nameWithoutExtension}.access").lastModified().takeIf { time -> time > 0 } ?: it.lastModified() }.orEmpty()
        var size = files.sumOf { it.length() }
        for (file in files) { if (size <= LIMIT) break; size -= file.length(); file.delete(); File(directory, "${file.nameWithoutExtension}.access").delete(); cache.remove(file.nameWithoutExtension) }
    }
    companion object { const val REFRESH = 24 * 60 * 60 * 1000L; const val LIMIT = 150L * 1024 * 1024 }
}
