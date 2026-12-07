package io.github.rhan1.antenna.ui

import android.content.Context
import android.os.SystemClock
import android.util.Log
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import io.github.rhan1.antenna.core.BandwidthGovernor
import io.github.rhan1.antenna.core.BatmanLineup
import io.github.rhan1.antenna.core.BatmanSlot
import io.github.rhan1.antenna.core.BatmanLineupEntry
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.PlaybackStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.Locale

internal class BatmanSession(context: Context, private val model: AntennaViewModel, private val scope: CoroutineScope,
    val count: Int, private val width: Int, private val height: Int, private val forceMuted: Boolean) {
    val players = List(count) { AntennaPlayer(context, model.router, model.repository.availability::availability, { _, _, _ -> }, scope, tile = true) }
    val slots = mutableStateListOf<BatmanSlot?>().apply { repeat(count) { add(null) } }
    var resolved by mutableStateOf(false)
        private set
    private val failed = mutableSetOf<String>()
    private val jobs = mutableListOf<Job>()
    private val governor = BandwidthGovernor(count)
    private var active = true
    private var audible: Int? = null
    private var enlarged: Int? = null
    private fun now() = SystemClock.elapsedRealtime()
    private fun playable(id: String): Boolean {
        val channel = model.repository.channel(id) ?: return false
        val availability = model.repository.availability.availability(channel)
        return channel.streams.isNotEmpty() && (availability.isEmpty() || availability.any { it.status != StreamStatus.OFFLINE })
    }
    private fun region(id: String) = model.repository.channel(id)?.country?.let { Locale("", it).getDisplayCountry(Locale.US) } ?: "Custom"
    init {
        players.forEachIndexed { i, player ->
            player.setTileCap(width, height)
            player.setCaptions(model.prefs.batmanCaptions)
            player.onStall = { applyCaps(governor.noteStall(i, now())) }
        }
        jobs += scope.launch {
            // Decision: wait at most 20 seconds for the catalog before resolving the lineup.
            val deadline = now() + 20_000
            val lineupIds = BatmanLineup.defaultEntries.map { it.id }.toSet()
            while (!model.repository.ready.value && model.repository.catalog.value.channels.none { it.id in lineupIds } && now() < deadline) delay(100)
            resolve()
        }
        jobs += scope.launch {
            while (true) { delay(5000); applyCaps(governor.tick(now())) }
        }
    }
    private fun applyCaps(indices: List<Int>) = indices.forEach { players[it].setPeakBitrate(governor.cap(it)) }
    fun resolve() {
        val lineup = BatmanLineup.resolve(count, overrides = model.prefs.batmanOverrides, isPlayable = ::playable, regionFor = ::region)
        resolved = true
        for (i in 0 until count) {
            slots[i] = lineup.slots.getOrNull(i)
            load(i)
        }
    }
    private val loadJobs = mutableMapOf<Int, Job>()
    private fun load(index: Int) {
        loadJobs.remove(index)?.cancel()
        val slot = slots[index]
        val player = players[index]
        player.stop()
        if (slot == null || !active) return
        model.repository.channel(slot.id)?.let(player::play)
        loadJobs[index] = scope.launch {
            var started = false
            var pendingSince = now()
            while (true) {
                delay(1000)
                val status = player.state.value.status
                if (status == PlaybackStatus.Playing && player.state.value.isPlaying) {
                    started = true; pendingSince = now()
                } else if (status is PlaybackStatus.Unavailable || now() - pendingSince > if (started) 20_000 else 30_000) {
                    replaceFailed(index); break
                }
            }
        }
    }
    private fun replaceFailed(index: Int) {
        val slot = slots[index] ?: return
        failed += slot.id
        val excluded = slots.mapNotNull { it?.id } + failed
        val entry = chooseBatmanReplacement(slot.region, excluded, ::playable)
        if (entry == null) { slots[index] = null; players[index].stop(); return }
        Log.i("ANTENNA_BATMAN", "replace index=$index from=${slot.id} to=${entry.id}")
        slots[index] = BatmanSlot(index, entry.id, entry.region, entry.language, false)
        load(index)
    }
    fun choose(index: Int, id: String) {
        model.prefs.batmanOverrides = model.prefs.batmanOverrides + (index to id)
        slots[index] = BatmanSlot(index, id, region(id), "", true)
        load(index)
    }
    fun reset() { model.prefs.batmanOverrides = emptyMap(); failed.clear(); resolve() }
    fun captions(on: Boolean) { model.prefs.batmanCaptions = on; players.forEach { it.setCaptions(on) } }
    fun sound(index: Int): Boolean {
        audible = if (audible == index) null else index
        governor.noteFocus(index, now())
        players.forEachIndexed { i, player -> player.setMuted(forceMuted || audible != i) }
        return audible == index
    }
    fun enlarge(index: Int?) {
        enlarged = index; governor.exempt = index
        players.forEachIndexed { i, player ->
            if (i == index) player.clearCaps() else { player.setTileCap(width, height); player.setPeakBitrate(governor.cap(i)) }
        }
    }
    fun stop() { active = false; loadJobs.values.forEach { it.cancel() }; players.forEach { it.stop() } }
    fun start() { if (!active) { active = true; slots.indices.forEach(::load) } }
    fun release() { jobs.forEach { it.cancel() }; loadJobs.values.forEach { it.cancel() }; players.forEach { it.release() } }
}

internal fun chooseBatmanReplacement(region: String, excluded: List<String>, isPlayable: (String) -> Boolean): BatmanLineupEntry? =
    BatmanLineup.replacementEntries(region, excluded).firstOrNull { isPlayable(it.id) }
