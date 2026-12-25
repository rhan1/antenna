package io.github.rhan1.antenna.core.guide

import io.github.rhan1.antenna.core.rows
import java.io.File
import java.io.InputStream
import java.net.URI
import kotlinx.serialization.Serializable

class GuideDirectoryResolver(
    private val input: () -> InputStream,
    private val folderFile: File? = null,
    private val legacyFile: File? = null,
) {
    @Serializable private data class Entry(val site: String? = null, val site_id: String? = null)
    private val validFolder = Regex("[A-Za-z0-9_-]+")
    private var folder: String? = null
    @Volatile var revision = 0L
        private set

    private fun scan(stream: InputStream): String = stream.use {
        rows<Entry>(it).firstOrNull { row -> row.site == "i.mjh.nz" && row.site_id?.endsWith("#GBBA3300033C2") == true }
            ?.site_id?.substringBefore('/')?.takeIf(validFolder::matches)
            ?: error("Guide directory unavailable")
    }

    fun resolve(reference: String, refreshIfRevision: Long? = null): String {
        val uri = URI(reference)
        val fragment = uri.fragment
        if (uri.host != "iptv-org.github.io" || uri.path != "/api/guides.json" || fragment?.startsWith("directory-") != true) return reference
        val region = fragment.removePrefix("directory-")
        require(region.matches(Regex("[A-Za-z0-9-]+")))
        fun url(name: String) = "https://i.mjh.nz/$name/$region.xml.gz"
        return synchronized(this) {
            val saved = folder ?: runCatching { folderFile?.readText()?.takeIf(validFolder::matches) }.getOrNull()
            if (saved != null && revision != refreshIfRevision) {
                folder = saved
                return@synchronized url(saved)
            }
            val legacy = legacyFile?.takeIf { saved == null && it.isFile }
            val name = legacy?.let { runCatching { scan(it.inputStream().buffered()) }.getOrNull() } ?: scan(input()).also { revision++ }
            folder = name
            folderFile?.let { file ->
                runCatching {
                    val tmp = File(file.parentFile, "${file.name}.tmp")
                    tmp.writeText(name)
                    if (tmp.renameTo(file)) legacy?.delete()
                }
            }
            url(name)
        }
    }
}
