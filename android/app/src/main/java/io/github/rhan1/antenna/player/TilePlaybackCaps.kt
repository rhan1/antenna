package io.github.rhan1.antenna.player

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

    val maxWidth: Int get() = if (expanded) Int.MAX_VALUE else width
    val maxHeight: Int get() = minOf(if (expanded) Int.MAX_VALUE else height, decoderHeight ?: Int.MAX_VALUE)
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
