package io.github.rhan1.antenna.player

import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import io.github.rhan1.antenna.core.BatmanLayout

/** One hardware decoder's limits, as the device reports them. */
data class DecoderLimits(val name: String, val mime: String, val maxInstances: Int, val performancePoints: List<String>)

/**
 * How many tiles the device can decode at once, measured from MediaCodecList (no playback, no UI).
 * [budget] = min(the AVC decoder's max concurrent instances, minus one spare unless that costs the 16th tile,
 * the largest tile count whose combined pixel rate the decoder's performance points cover).
 */
data class DecoderBudget(
    val avc: DecoderLimits?, val hevc: DecoderLimits?, val tileWidth: Int, val tileHeight: Int,
    val instanceLimit: Int, val performanceLimit: Int, val budget: Int, val reason: String,
)

object DecoderBudgets {
    /** The Mac wall's ceiling; the layout never asks for more. */
    const val MAX_TILES = 25
    /** Tiles assumed when the device reports nothing usable (software decode). */
    const val FALLBACK_TILES = 4

    /** Layout tests only: the emulator decodes four streams, too few to show the tablet's grid. */
    @Volatile var budgetForTest: Int? = null

    /** One decoder stays spare, except when it is all that stands between 15 tiles and the full wall of 16. */
    fun instanceLimit(maxInstances: Int): Int =
        if (maxInstances == BatmanLayout.WALL_TILES) maxInstances else (maxInstances - 1).coerceAtLeast(1)

    fun measure(tileWidth: Int, tileHeight: Int, fps: Int = 30): DecoderBudget {
        val infos = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }
        val avcInfo = pick(infos, MediaFormat.MIMETYPE_VIDEO_AVC)
        val hevcInfo = pick(infos, MediaFormat.MIMETYPE_VIDEO_HEVC)
        val avc = avcInfo?.let { limits(it, MediaFormat.MIMETYPE_VIDEO_AVC) }
        val hevc = hevcInfo?.let { limits(it, MediaFormat.MIMETYPE_VIDEO_HEVC) }
        val instanceLimit = avc?.let { instanceLimit(it.maxInstances) } ?: FALLBACK_TILES
        val performanceLimit = avcInfo?.let { performanceLimit(it, tileWidth, tileHeight, fps) } ?: FALLBACK_TILES
        val budget = budgetForTest ?: minOf(instanceLimit, performanceLimit, MAX_TILES).coerceAtLeast(1)
        val reason = when {
            avc == null -> "no AVC decoder reported; fallback $FALLBACK_TILES"
            budget == MAX_TILES -> "device covers the wall ceiling ($MAX_TILES)"
            instanceLimit <= performanceLimit -> "AVC max instances ${avc.maxInstances}" + if (instanceLimit < avc.maxInstances) " minus one spare" else ""
            else -> "AVC performance points cover $performanceLimit tiles of ${tileWidth}x$tileHeight@$fps"
        }
        return DecoderBudget(avc, hevc, tileWidth, tileHeight, instanceLimit, performanceLimit, budget, reason)
    }

    /** Hardware decoder first (the one Media3 picks), else any decoder for [mime]. */
    private fun pick(infos: List<MediaCodecInfo>, mime: String): MediaCodecInfo? {
        val all = infos.filter { info -> info.supportedTypes.any { it.equals(mime, true) } }
        return all.firstOrNull { Build.VERSION.SDK_INT >= 29 && it.isHardwareAccelerated } ?: all.firstOrNull()
    }

    private fun limits(info: MediaCodecInfo, mime: String): DecoderLimits {
        val caps = info.getCapabilitiesForType(mime)
        val points = if (Build.VERSION.SDK_INT >= 29) caps.videoCapabilities?.supportedPerformancePoints.orEmpty().map { it.toString() } else emptyList()
        return DecoderLimits(info.name, mime, caps.maxSupportedInstances, points)
    }

    /**
     * Largest n whose combined load (n tiles of tileWidth x tileHeight at fps) a reported performance point covers.
     * The combined load is expressed as one tall frame (tileWidth x n*tileHeight), the same macroblock rate.
     * Without performance points, falls back to the decoder's achievable frame rate at the tile size.
     */
    private fun performanceLimit(info: MediaCodecInfo, width: Int, height: Int, fps: Int): Int {
        val video = info.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).videoCapabilities ?: return FALLBACK_TILES
        if (Build.VERSION.SDK_INT >= 29 && !video.supportedPerformancePoints.isNullOrEmpty()) {
            val points = video.supportedPerformancePoints.orEmpty()
            var best = 0
            for (n in 1..MAX_TILES) {
                val load = MediaCodecInfo.VideoCapabilities.PerformancePoint(width, height * n, fps)
                if (points.any { it.covers(load) }) best = n
            }
            return best.coerceAtLeast(1)
        }
        val w = width.coerceIn(video.supportedWidths.lower, video.supportedWidths.upper)
        val h = height.coerceIn(video.supportedHeights.lower, video.supportedHeights.upper)
        val rate = runCatching { video.getAchievableFrameRatesFor(w, h)?.lower }.getOrNull() ?: return FALLBACK_TILES
        return (rate / fps).toInt().coerceIn(1, MAX_TILES)
    }
}
