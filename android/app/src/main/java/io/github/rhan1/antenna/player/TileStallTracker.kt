package io.github.rhan1.antenna.player

/** A new stall requires actual playback since the previous buffering transition. */
internal class TileStallTracker {
    private var played = false

    fun onPlayingChanged(isPlaying: Boolean) {
        if (isPlaying) played = true
    }

    fun onBuffering(playWhenReady: Boolean): Boolean {
        val stalled = played && playWhenReady
        played = false
        return stalled
    }

    fun reset() { played = false }
}
