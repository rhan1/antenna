package io.github.rhan1.antenna.core

/**
 * How far the first channel after the app's start has come (the Mac's StartScreenProgress). The start screen shows these
 * steps and leaves for good with the first picture, when the channel gives up, when it is skipped, or when something else is on.
 */
data class StartScreenProgress(val step: Step = Step.OPENING, val ended: Boolean = false) {
    /** Real steps only: the bar never moves by itself. */
    enum class Step { OPENING, CHANNEL_KNOWN, ADDRESS_FOUND, DATA_ARRIVED, PICTURE }
    val fraction: Float get() = step.ordinal / Step.PICTURE.ordinal.toFloat()

    /** [known]: there is a channel to start. The app itself may still change it, from a stand-in to the last one watched. */
    fun observe(known: Boolean, reached: Step, over: Boolean, seenLongEnough: Boolean = true): StartScreenProgress = when {
        ended -> this
        over -> copy(ended = true)
        !known -> this
        else -> maxOf(step, reached, Step.CHANNEL_KNOWN).let { copy(step = it, ended = it == Step.PICTURE && seenLongEnough) }
    }
    fun skip() = copy(ended = true)
    companion object {
        /** Milliseconds it stays at least: nobody sees a start screen that flashes by. */
        const val SHORTEST = 3000L
    }
}
