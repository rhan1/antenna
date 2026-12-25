package io.github.rhan1.antenna.core

class BandwidthGovernor(tileCount: Int) {
    companion object {
        val LADDER = listOf(0L, 3_000_000L, 1_800_000L, 1_000_000L, 600_000L)
        const val RECOVERY_MS = 60_000L
        const val STEP_DOWN_SPACING_MS = 4_000L
    }
    private val mutableLevels = MutableList(tileCount.coerceAtLeast(0)) { 0 }
    private val mutableStalls = MutableList(tileCount.coerceAtLeast(0)) { 0 }
    val levels: List<Int> get() = mutableLevels.toList()
    val stalls: List<Int> get() = mutableStalls.toList()
    var exempt: Int? = null
        set(value) { field = value; if (value != null && value in mutableLevels.indices) mutableLevels[value] = 0 }
    private val focusTimes = MutableList<Long?>(tileCount.coerceAtLeast(0)) { null }
    private var mostRecentFocus: Int? = null
    private var lastStall: Long? = null
    private val recentStalls = mutableMapOf<Int, Long>()
    private var lastStepDown: Long? = null
    private var lastStepUp: Long? = null

    fun noteFocus(tile: Int, atMs: Long) {
        if (tile !in mutableLevels.indices) return
        focusTimes[tile] = atMs; mostRecentFocus = tile
    }
    fun noteStall(tile: Int, atMs: Long): List<Int> {
        if (tile !in mutableLevels.indices) return emptyList()
        mutableStalls[tile]++; lastStall = atMs
        recentStalls[tile] = atMs
        if (lastStepDown?.let { atMs - it < STEP_DOWN_SPACING_MS } == true) return emptyList()
        val shared = recentStalls.any { (index, time) -> index != tile && atMs - time < RECOVERY_MS }
        val victim = mutableLevels.indices.filter {
            (shared || it == tile) && it != exempt && it != mostRecentFocus && mutableLevels[it] < LADDER.lastIndex
        }
            .minWithOrNull(compareBy<Int> { focusTimes[it] != null }.thenBy { focusTimes[it] }.thenByDescending { it }) ?: return emptyList()
        mutableLevels[victim]++; lastStepDown = atMs
        return listOf(victim)
    }
    fun tick(nowMs: Long): List<Int> {
        val stall = lastStall ?: return emptyList()
        if (nowMs - stall < RECOVERY_MS || lastStepUp?.let { nowMs - it < RECOVERY_MS } == true) return emptyList()
        val changed = mutableLevels.indices.filter { mutableLevels[it] > 0 && it != exempt }
        changed.forEach { mutableLevels[it]-- }
        if (changed.isNotEmpty()) lastStepUp = nowMs
        return changed
    }
    fun cap(tile: Int): Long = if (tile !in mutableLevels.indices || tile == exempt) 0 else LADDER[mutableLevels[tile]]
    fun resize(tileCount: Int) {
        val count = tileCount.coerceAtLeast(0)
        if (count < mutableLevels.size) {
            recentStalls.keys.removeAll { it >= count }
            while (mutableLevels.size > count) { mutableLevels.removeAt(mutableLevels.lastIndex); mutableStalls.removeAt(mutableStalls.lastIndex); focusTimes.removeAt(focusTimes.lastIndex) }
            if (mostRecentFocus?.let { it >= count } == true) mostRecentFocus = focusTimes.indices.filter { focusTimes[it] != null }.maxByOrNull { focusTimes[it]!! }
        } else while (mutableLevels.size < count) { mutableLevels.add(0); mutableStalls.add(0); focusTimes.add(null) }
        exempt?.let { if (it in mutableLevels.indices) mutableLevels[it] = 0 }
    }
}
