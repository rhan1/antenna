package io.github.rhan1.antenna.core

object QualityLabel {
    fun lines(label: String?): Int {
        val value = label?.trim()?.uppercase(java.util.Locale.ROOT).orEmpty()
        return when (value) {
            "4K", "UHD", "4K UHD" -> 2160
            "8K" -> 4320
            "FHD", "FULL HD" -> 1080
            "HD" -> 720
            else -> Regex("^(\\d+)(?:[PI]\\d*)?$").matchEntire(value)?.groupValues?.get(1)?.toIntOrNull() ?: 0
        }
    }
}

object PlaylistResolution {
    private val resolution = Regex("(?:^|,)\\s*RESOLUTION\\s*=\\s*(\\d+)\\s*[xX]\\s*(\\d+)(?=\\s*(?:,|$))", RegexOption.IGNORE_CASE)
    fun maxResolution(body: String): Pair<Int, Int>? = body.lineSequence()
        .map { it.trim() }
        .filter { it.startsWith("#EXT-X-STREAM-INF:", ignoreCase = true) }
        .mapNotNull { resolution.find(it.substringAfter(':'))?.let { match ->
            val width = match.groupValues[1].toIntOrNull()
            val height = match.groupValues[2].toIntOrNull()
            if (width != null && height != null && width > 0 && height > 0) width to height else null
        } }.maxByOrNull { it.second }
}

enum class QualityTier(val minLines: Int, val menuTitle: String, val pillTitle: String, val tierWord: String) {
    ANY(0, "Any", "Quality", ""),
    FOUR_K(2160, "4K (2160p)", "Quality: 4K", "4K"),
    FULL_HD(1080, "Full HD (1080p and up)", "Quality: Full HD", "Full HD"),
    HD(720, "HD (720p and up)", "Quality: HD", "HD");
    companion object { fun fromLines(lines: Int?) = entries.firstOrNull { it.minLines == lines } ?: ANY }
}

data class EffectiveQuality(val lines: Int, val verified: Boolean)
fun effectiveQuality(channel: Channel, verifiedLines: (Channel) -> Int? = { null }): EffectiveQuality {
    val verified = verifiedLines(channel)
    return if (verified != null) EffectiveQuality(verified, true)
    else EffectiveQuality(channel.streams.maxOfOrNull { it.qualityLines } ?: 0, false)
}
fun effectiveLines(channel: Channel, verifiedLines: (Channel) -> Int? = { null }): Int = effectiveQuality(channel, verifiedLines).lines
fun qualityEmptyText(tier: QualityTier, hasCategory: Boolean): String = if (hasCategory)
    "No ${tier.tierWord} channels in this category yet" else "No ${tier.tierWord} channels match these filters yet"
