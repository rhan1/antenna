package io.github.rhan1.antenna.data

import android.content.Context
import io.github.rhan1.antenna.core.guide.GuideGzip
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSources
import io.github.rhan1.antenna.core.guide.GuideXMLTVParser
import java.io.File
import java.net.URI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.OkHttpClient
import okhttp3.Request

class GuideStore(context: Context, private val client: OkHttpClient = Http.client) {
    private val directory = File(context.filesDir, "guides").apply { mkdirs() }
    private val catalogGuides = File(context.filesDir, "catalog/guides.json")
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
                    val resolved = resolve(descriptor.url)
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
    private fun resolve(reference: String): String {
        val uri = URI(reference)
        val fragment = uri.fragment
        if (uri.host != "iptv-org.github.io" || uri.path != "/api/guides.json" || fragment?.startsWith("directory-") != true) return reference
        val region = fragment.removePrefix("directory-")
        require(region.matches(Regex("[A-Za-z0-9-]+")))
        val rows = Json.parseToJsonElement(catalogGuides.readText()).jsonArray
        val siteId = rows.firstNotNullOfOrNull { element ->
            runCatching { val obj = element.jsonObject; val site = obj["site"]?.jsonPrimitive?.content; val id = obj["site_id"]?.jsonPrimitive?.content; id?.takeIf { site == "i.mjh.nz" && it.endsWith("#GBBA3300033C2") } }.getOrNull()
        } ?: error("Guide directory unavailable")
        val folder = siteId.substringBefore('/')
        require(folder.matches(Regex("[A-Za-z0-9_-]+")))
        return "https://i.mjh.nz/$folder/$region.xml.gz"
    }
    private fun evict() {
        val files = directory.listFiles()?.filter { it.extension == "xml" }?.sortedBy { File(directory, "${it.nameWithoutExtension}.access").lastModified().takeIf { time -> time > 0 } ?: it.lastModified() }.orEmpty()
        var size = files.sumOf { it.length() }
        for (file in files) { if (size <= LIMIT) break; size -= file.length(); file.delete(); File(directory, "${file.nameWithoutExtension}.access").delete(); cache.remove(file.nameWithoutExtension) }
    }
    companion object { const val REFRESH = 24 * 60 * 60 * 1000L; const val LIMIT = 150L * 1024 * 1024 }
}
