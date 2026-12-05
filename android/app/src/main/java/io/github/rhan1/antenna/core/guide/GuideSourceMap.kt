package io.github.rhan1.antenna.core.guide

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.GuideMap
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@Serializable enum class GuideMatchMethod { @SerialName("verified") VERIFIED, @SerialName("id") ID, @SerialName("name") NAME }
@Serializable data class GuideSourceMapRow(val iptvChannel: String, val feed: String? = null, val source: String, val sourceChannel: String, val method: GuideMatchMethod = GuideMatchMethod.VERIFIED) {
    fun matches(channel: Channel): Boolean = iptvChannel == channel.iptvChannelId && (feed == null || feed == GuideMap.feedID(channel))
    fun toGuideMapRow() = GuideMap.Row(iptvChannel, feed, source, sourceChannel)
}
class GuideSourceMap(val rows: List<GuideSourceMapRow> = emptyList()) {
    private val byChannel = rows.groupBy { it.iptvChannel }
    fun matchingRows(channel: Channel) = byChannel[channel.iptvChannelId].orEmpty().filter { it.matches(channel) }
    fun hasMatch(channel: Channel) = matchingRows(channel).isNotEmpty()
    fun sourceCodes(channels: List<Channel>) = channels.flatMap { matchingRows(it) }.map { it.source }.distinct()
    fun countsByMethod() = rows.groupingBy { it.method }.eachCount()
    fun toGuideMap() = GuideMap(rows.map { it.toGuideMapRow() })
    companion object { fun parse(data: String) = GuideSourceMap(Json { ignoreUnknownKeys = true }.decodeFromString<List<GuideSourceMapRow>>(data)) }
}
