package io.github.rhan1.antenna.core.guide

import io.github.rhan1.antenna.core.rows
import java.io.InputStream
import java.net.URI
import kotlinx.serialization.Serializable

/** Called under GuideStore's IO mutex; only the folder survives the streamed scan. */
class GuideDirectoryResolver(private val input: () -> InputStream, private val clock: () -> Long = System::currentTimeMillis) {
    @Serializable private data class Entry(val site: String? = null, val site_id: String? = null)
    private var folder: String? = null
    private var fetchedAt = 0L

    fun resolve(reference: String): String {
        val uri = URI(reference)
        val fragment = uri.fragment
        if (uri.host != "iptv-org.github.io" || uri.path != "/api/guides.json" || fragment?.startsWith("directory-") != true) return reference
        val region = fragment.removePrefix("directory-")
        require(region.matches(Regex("[A-Za-z0-9-]+")))
        val now = clock()
        if (folder == null || now - fetchedAt >= CACHE_MILLIS) {
            folder = input().use { stream ->
                rows<Entry>(stream).firstOrNull { it.site == "i.mjh.nz" && it.site_id?.endsWith("#GBBA3300033C2") == true }
                    ?.site_id?.substringBefore('/')
                    ?.takeIf { it.matches(Regex("[A-Za-z0-9_-]+")) }
                    ?: error("Guide directory unavailable")
            }
            fetchedAt = now
        }
        return "https://i.mjh.nz/$folder/$region.xml.gz"
    }
    companion object { const val CACHE_MILLIS = 6 * 60 * 60 * 1000L }
}
