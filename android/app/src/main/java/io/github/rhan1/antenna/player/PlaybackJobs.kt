package io.github.rhan1.antenna.player

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.isActive

/** Owns only playback work, leaving the caller's UI scope alive on stop. */
internal class PlaybackJobs(private val parent: CoroutineScope) {
    var scope: CoroutineScope? = null
        private set
    var released = false
        private set
    val active: Boolean get() = scope?.isActive == true

    fun start(): Boolean {
        if (released || active || !parent.isActive) return false
        scope = CoroutineScope(parent.coroutineContext + SupervisorJob(parent.coroutineContext[Job]))
        return true
    }

    fun stop() {
        scope?.cancel()
        scope = null
    }

    fun release(): Boolean {
        if (released) return false
        released = true
        stop()
        return true
    }
}
