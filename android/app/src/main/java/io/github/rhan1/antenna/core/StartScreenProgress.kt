package io.github.rhan1.antenna.core

/**
 * How far the first channel after the app's start has come (the Mac's StartScreenProgress). The start screen shows these
 * steps and leaves for good with the first picture, when the channel gives up, when it is skipped, or when something else is on.
 */
data class StartScreenProgress(val step: Step = Step.OPENING, val ended: Boolean = false, val channel: String? = null) {
    /** Real steps only: the bar never moves by itself. */
    enum class Step { OPENING, CHANNEL_KNOWN, ADDRESS_FOUND, DATA_ARRIVED, PICTURE }
    val fraction: Float get() = step.ordinal / Step.PICTURE.ordinal.toFloat()

    fun observe(now: String?, reached: Step, over: Boolean): StartScreenProgress = when {
        ended -> this
        over -> copy(ended = true)
        now == null -> this
        channel != null && channel != now -> copy(ended = true)
        else -> maxOf(step, reached, Step.CHANNEL_KNOWN).let { copy(step = it, ended = it == Step.PICTURE, channel = now) }
    }
    fun skip() = copy(ended = true)
}
