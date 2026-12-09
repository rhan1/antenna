package io.github.rhan1.antenna.player

import kotlin.math.ceil

/** Selector constraints retained across captions, channel changes, and decoder retries. */
internal class TilePlaybackCaps {
    var width = Int.MAX_VALUE
        private set
    var height = Int.MAX_VALUE
        private set
    var expanded = false
        private set
    private var peakBitrate = 0L
    private var decoderHeight: Int? = null

    /** The 16:9 box that covers the tile: the selector takes the smallest rendition at or above it, so the picture is not stretched. */
    val viewportWidth: Int get() = if (expanded || width == Int.MAX_VALUE) Int.MAX_VALUE else maxOf(width, ceil(height * 16.0 / 9.0).toInt())
    val viewportHeight: Int get() = if (expanded || height == Int.MAX_VALUE) Int.MAX_VALUE else maxOf(height, ceil(width * 9.0 / 16.0).toInt())
    /** A hard limit only after a decoder refused a rendition. */
    val maxHeight: Int get() = decoderHeight ?: Int.MAX_VALUE
    val maxBitrate: Int get() = if (expanded || peakBitrate <= 0) Int.MAX_VALUE else peakBitrate.coerceAtMost(Int.MAX_VALUE.toLong()).toInt()

    fun setTileSize(widthPx: Int, heightPx: Int) {
        width = widthPx.coerceAtLeast(1)
        height = heightPx.coerceAtLeast(1)
        expanded = false
    }

    fun setPeakBitrate(bps: Long) { peakBitrate = bps }
    fun expand() { expanded = true }
    fun resetDecoder() { decoderHeight = null }
    fun limitDecoder(height: Int) { decoderHeight = height.coerceAtLeast(1) }
}
