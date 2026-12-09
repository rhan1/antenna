package io.github.rhan1.antenna.core

object BatmanTileWatchdog {
    const val FIRST_START_MS = 30_000L
    const val STALL_MS = 20_000L

    enum class Decision { Wait, Replace }

    fun decide(hasStarted: Boolean, isPlaying: Boolean, unavailable: Boolean, pendingForMs: Long): Decision = when {
        unavailable -> Decision.Replace
        isPlaying -> Decision.Wait
        pendingForMs >= (if (hasStarted) STALL_MS else FIRST_START_MS) -> Decision.Replace
        else -> Decision.Wait
    }
}
