package io.github.rhan1.antenna.core

data class NetworkPathSnapshot(val satisfied: Boolean, var interfaces: List<String>) {
    init { interfaces = interfaces.sorted() }
}

/** PAUSED: another app has the sound. */
enum class FeedPhase { IDLE, LOADING, PLAYING, STALLED, PAUSED, UNAVAILABLE }

class FeedRecoveryPolicy {
    data class Action(val after: Long)

    companion object {
        const val settleDelay = 1_500L
        const val debounce = 5_000L
        const val stallReloadAfter = 8_000L
        const val buttonAfter = 3_000L
        const val loadingAfter = 3_000L
        const val healthyAfter = 10_000L
    }

    private var phase = FeedPhase.IDLE
    private var lastSnapshot: NetworkPathSnapshot? = null
    private var lastPathReload: Long? = null
    private var scheduledPathReload: Long? = null
    private var deadSince: Long? = null
    private var healthySince: Long? = null
    private var loadingSince: Long? = null
    private var autoReloadUsed = false
    private var failedAfterAuto = false

    fun channelStarted() {
        clearDead()
        loadingSince = null
        scheduledPathReload = null
        autoReloadUsed = false
        failedAfterAuto = false
    }

    fun automaticReloadRan() {
        clearDead()
        scheduledPathReload = null
        failedAfterAuto = false
    }

    private fun clearDead() {
        deadSince = null
        healthySince = null
    }

    fun observe(phase: FeedPhase, advancing: Boolean, nowMs: Long): List<Action> {
        if (this.phase == FeedPhase.PAUSED && phase != FeedPhase.PAUSED) clearDead()
        this.phase = phase
        loadingSince = if (phase == FeedPhase.LOADING) loadingSince ?: nowMs else null
        when (phase) {
            FeedPhase.PLAYING -> if (advancing) {
                deadSince = null
                failedAfterAuto = false
                if (healthySince == null) healthySince = nowMs
                if (nowMs - healthySince!! >= healthyAfter) autoReloadUsed = false
            } else {
                healthySince = null
                if (deadSince == null) deadSince = nowMs
            }
            FeedPhase.STALLED, FeedPhase.PAUSED -> {
                healthySince = null
                if (deadSince == null) deadSince = nowMs
            }
            FeedPhase.LOADING, FeedPhase.IDLE -> clearDead()
            FeedPhase.UNAVAILABLE -> {
                clearDead()
                if (autoReloadUsed) failedAfterAuto = true
            }
        }
        val since = deadSince
        if (since != null && phase != FeedPhase.PAUSED && nowMs - since >= stallReloadAfter) {
            if (autoReloadUsed) {
                failedAfterAuto = true
            } else {
                autoReloadUsed = true
                clearDead()
                return listOf(Action(0))
            }
        }
        return emptyList()
    }

    fun pathChanged(snapshot: NetworkPathSnapshot, nowMs: Long): List<Action> {
        val previous = lastSnapshot
        lastSnapshot = snapshot
        if (previous == null || previous == snapshot || !snapshot.satisfied) return emptyList()
        when (phase) {
            FeedPhase.LOADING, FeedPhase.PLAYING, FeedPhase.STALLED -> Unit
            // Given up around a time without a network: once more now that it is back.
            FeedPhase.UNAVAILABLE -> {
                if (previous.satisfied) return emptyList()
                lastPathReload = nowMs
                scheduledPathReload = nowMs + settleDelay
                return listOf(Action(settleDelay))
            }
            FeedPhase.IDLE, FeedPhase.PAUSED -> return emptyList()
        }
        val last = lastPathReload
        val scheduled = scheduledPathReload
        if (scheduled != null && nowMs < scheduled) {
            val target = maxOf(nowMs + settleDelay, scheduled)
            if (last != null && last >= scheduled) lastPathReload = target
            scheduledPathReload = target
            return listOf(Action(target - nowMs))
        }
        // Too soon after the last reload: wait for the end of the 5 seconds, never forget the change.
        if (last != null && nowMs - last < debounce) {
            val target = maxOf(nowMs + settleDelay, last + debounce)
            lastPathReload = target
            scheduledPathReload = target
            return listOf(Action(target - nowMs))
        }
        lastPathReload = nowMs
        scheduledPathReload = nowMs + settleDelay
        return listOf(Action(settleDelay))
    }

    /** The stopped feed's own words win while a failed automatic reload is still being reported. */
    fun showsLoading(nowMs: Long): Boolean {
        val since = loadingSince ?: return false
        return !showsButton(nowMs) && nowMs - since >= loadingAfter
    }

    fun showsButton(nowMs: Long): Boolean {
        if (phase == FeedPhase.UNAVAILABLE || failedAfterAuto) return true
        return deadSince?.let { nowMs - it >= buttonAfter } ?: false
    }
}
