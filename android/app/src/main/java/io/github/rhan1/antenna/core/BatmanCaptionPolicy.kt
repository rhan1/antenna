package io.github.rhan1.antenna.core

/**
 * Pure policy deciding when on-device live transcription should run for a wall tile.
 * Mirrors the Mac app: only the audible tile, only when captions are enabled, only when
 * no broadcast captions arrived within the 8-second grace period, and only when Android
 * reports an on-device speech recognizer is available (never cloud speech).
 */
object BatmanCaptionPolicy {
    const val BROADCAST_GRACE_MS: Long = 8_000L

    fun shouldTranscribe(
        captionsOn: Boolean,
        audibleIndex: Int?,
        tileIndex: Int,
        hasBroadcastCaptions: Boolean,
        msSinceCaptionsEnabled: Long,
        onDeviceAvailable: Boolean,
    ): Boolean =
        captionsOn &&
            audibleIndex != null &&
            tileIndex >= 0 &&
            audibleIndex == tileIndex &&
            !hasBroadcastCaptions &&
            msSinceCaptionsEnabled >= BROADCAST_GRACE_MS &&
            onDeviceAvailable

    fun remainingGraceMs(msSinceCaptionsEnabled: Long): Long =
        (BROADCAST_GRACE_MS - msSinceCaptionsEnabled).coerceAtLeast(0L)
}

/**
 * Rolling caption text buffer keeping the latest ~2 lines of live-transcribed text.
 */
class CaptionRollingBuffer(
    private val maxChars: Int = DEFAULT_MAX_CHARS,
    private val maxSegments: Int = 3,
) {
    companion object {
        // Matches the Mac live caption window (~2 lines on a wall tile).
        const val DEFAULT_MAX_CHARS = 110
        private val WHITESPACE = Regex("\\s+")

        fun formatTail(text: String, maxChars: Int = DEFAULT_MAX_CHARS): String {
            if (maxChars <= 0) return ""
            val normalized = text.trim().replace(WHITESPACE, " ")
            if (normalized.length <= maxChars) return normalized
            val startIndex = normalized.length - maxChars
            val suffix = normalized.substring(startIndex)
            val cutMidWord = !normalized[startIndex - 1].isWhitespace() && !suffix[0].isWhitespace()
            if (cutMidWord) {
                val space = suffix.indexOf(' ')
                if (space in 0 until suffix.lastIndex) {
                    return suffix.substring(space + 1)
                }
            }
            return suffix.trimStart()
        }
    }

    private val finalized = ArrayDeque<String>()

    fun onPartial(text: String): String {
        val cleaned = text.trim().replace(WHITESPACE, " ")
        val combined = buildString {
            for (seg in finalized) {
                if (isNotEmpty()) append(' ')
                append(seg)
            }
            if (cleaned.isNotEmpty()) {
                if (isNotEmpty()) append(' ')
                append(cleaned)
            }
        }
        return formatTail(combined, maxChars)
    }

    fun onFinal(text: String): String {
        val cleaned = text.trim().replace(WHITESPACE, " ")
        if (cleaned.isNotEmpty()) {
            finalized.addLast(cleaned)
            while (finalized.size > maxSegments) finalized.removeFirst()
        }
        return formatTail(finalized.joinToString(" "), maxChars)
    }

    fun clear() {
        finalized.clear()
    }
}
