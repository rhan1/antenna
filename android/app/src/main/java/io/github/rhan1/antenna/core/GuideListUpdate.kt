package io.github.rhan1.antenna.core

import java.io.File
import java.io.InputStream
import java.net.URI

/**
 * The list of guides is rebuilt every week on GitHub (the Mac's GuideListUpdate). The app fetches it once a day at most,
 * keeps it only when it is newer and sound, and uses it from its next start; the list inside the app stays as the backup.
 */
class GuideListUpdate(directory: File, private val builtIn: () -> InputStream, private val now: () -> Long = System::currentTimeMillis,
                      private val fetch: (String) -> String) {
    private val saved = File(directory, "guide-map.json")
    private val checked = File(directory, "guide-map.checked")

    fun load(): GuideMap {
        val own = builtIn().bufferedReader().use { it.readText() }
        val newer = runCatching { saved.readText() }.getOrNull()?.takeIf { date(it) > date(own) }
        return newer?.let { runCatching { GuideMap.parse(it) }.getOrNull() } ?: GuideMap.parse(own)
    }

    /** True when a newer list was saved. */
    fun refresh(): Boolean {
        if (checked.isFile && kotlin.math.abs(now() - checked.lastModified()) < CHECK) return false
        val text = runCatching { fetch(ADDRESS) }.getOrNull() ?: return false
        return runCatching {
            checked.parentFile?.mkdirs(); checked.writeText(""); checked.setLastModified(now())
            val current = maxOf(date(builtIn().bufferedReader().use { it.readText() }), runCatching { date(saved.readText()) }.getOrDefault(""))
            if (date(text) <= current || GuideMap.parse(text).rows.size < 1000) return false
            val tmp = File(saved.parentFile, "guide-map.tmp")
            tmp.writeText(text)
            tmp.renameTo(saved)
        }.getOrDefault(false)
    }

    companion object {
        const val ADDRESS = "https://raw.githubusercontent.com/rhan1/antenna/main/Resources/guide-map.json"
        private const val CHECK = 24 * 60 * 60 * 1000L
        private val made = Regex(""""generated"\s*:\s*"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}Z)"""")
        fun date(text: String): String = made.find(text.take(200))?.groupValues?.get(1).orEmpty()
        /** Only listing files on the sites Antenna already uses. */
        fun isKnownSite(address: String): Boolean = runCatching {
            val uri = URI(address)
            uri.scheme == "https" && uri.userInfo == null && uri.port == -1 && uri.host in setOf("i.mjh.nz", "www.open-epg.com", "iptv-org.github.io")
        }.getOrDefault(false)
    }
}
