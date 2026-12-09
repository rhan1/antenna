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
import io.github.rhan1.antenna.core.BatmanTileWatchdog
import io.github.rhan1.antenna.core.BatmanCaptionPolicy
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.PlaybackJobs
import io.github.rhan1.antenna.player.newDirectPlaybackClient
import io.github.rhan1.antenna.player.TileAudioTap
import io.github.rhan1.antenna.player.TileTranscriber
import androidx.media3.common.Player
import androidx.media3.common.text.CueGroup
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import java.util.Locale

internal class BatmanSession(context: Context, private val model: AntennaViewModel, private val scope: CoroutineScope,
    val count: Int, private val width: Int, private val height: Int, private val forceMuted: Boolean) {
    private val directClient = newDirectPlaybackClient()
    /** On-device speech only (never the network recognizer); every tile gets an idle audio tap when it exists. */
    val onDeviceSpeech = TileTranscriber.isAvailable(context)
    val players = List(count) { AntennaPlayer(context, model.router, model.repository.availability::availability,
        { _, _, _ -> }, scope, tile = true, directClient = directClient, audioTap = if (onDeviceSpeech) TileAudioTap() else null) }
    /** Live transcript of the audible uncaptioned tile (Mac: BatmanController.updateTranscription). */
    var liveCaption by mutableStateOf("")
        private set
    var liveCaptionIndex by mutableStateOf<Int?>(null)
        private set
    private val transcriber = if (onDeviceSpeech) TileTranscriber(context) { text ->
        if (liveCaption.isEmpty() && text.isNotEmpty()) Log.i("ANTENNA_BATMAN", "live caption shown tile=$liveCaptionIndex chars=${text.length}")
        liveCaption = text
    } else null
    private val broadcastCues = BooleanArray(count)
    private var captionsSince = now()
    private var audibleSince = now()
    val slots = mutableStateListOf<BatmanSlot?>().apply { repeat(count) { add(null) } }
    var resolved by mutableStateOf(false)
        private set
    private val failed = mutableSetOf<String>()
    private val playbackJobs = PlaybackJobs(scope)
    private val loadJobs = mutableMapOf<Int, Job>()
    private val governor = BandwidthGovernor(count)
    private val active get() = playbackJobs.active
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
            player.onStall = { if (active) applyCaps(governor.noteStall(i, now())) }
            player.exoPlayer.addListener(object : Player.Listener {
                override fun onCues(cueGroup: CueGroup) { if (cueGroup.cues.isNotEmpty()) broadcastCues[i] = true }
            })
        }
        start()
    }
    private fun applyCaps(indices: List<Int>) = indices.forEach { players[it].setPeakBitrate(governor.cap(it)) }
    fun resolve() {
        if (!active) return
        val lineup = BatmanLineup.resolve(count, overrides = model.prefs.batmanOverrides, isPlayable = ::playable, regionFor = ::region)
        resolved = true
        for (i in 0 until count) {
            slots[i] = lineup.slots.getOrNull(i)
            load(i)
        }
    }
    private fun load(index: Int) {
        val activeScope = playbackJobs.scope?.takeIf { active } ?: return
        loadJobs.remove(index)?.cancel()
        val slot = slots[index]
        val player = players[index]
        broadcastCues[index] = false
        player.stop()
        if (slot == null) return
        model.repository.channel(slot.id)?.let(player::play)
        loadJobs[index] = activeScope.launch {
            var started = false
            var pendingSince = now()
            launch {
                var wasPlaying = false
                var loggedPlaying = false
                player.state.collect { state ->
                    val playing = state.status == PlaybackStatus.Playing && state.isPlaying
                    if (playing || wasPlaying) pendingSince = now()
                    wasPlaying = playing
                    if (playing) {
                        started = true
                        if (!loggedPlaying) {
                            loggedPlaying = true
                            logTileOutcome(index, slot.id, "Playing")
                        }
                    }
                }
            }
            while (true) {
                delay(1000)
                val state = player.state.value
                val playing = state.status == PlaybackStatus.Playing && state.isPlaying
                val currentTime = now()
                if (playing) { started = true; pendingSince = currentTime }
                if (BatmanTileWatchdog.decide(started, playing, state.status is PlaybackStatus.Unavailable,
                        currentTime - pendingSince) == BatmanTileWatchdog.Decision.Replace) {
                    logTileOutcome(index, slot.id, "Unavailable")
                    replaceFailed(index); break
                }
            }
        }
    }
    private fun logTileOutcome(index: Int, id: String, outcome: String) {
        val state = players[index].state.value
        Log.i("ANTENNA_BATMAN", "tile=$index id=$id state=$outcome routedVia=${state.routedVia ?: "direct"} height=${state.height ?: 0}")
    }
    private fun replaceFailed(index: Int) {
        if (!active) return
        val slot = slots[index] ?: return
        failed += slot.id
        val excluded = slots.mapNotNull { it?.id } + failed
        val entry = chooseBatmanReplacement(slot.region, excluded, ::playable)
        if (entry == null) {
            loadJobs.remove(index)?.cancel()
            slots[index] = null; players[index].stop(); return
        }
        slots[index] = BatmanSlot(index, entry.id, entry.region, entry.language, false)
        load(index)
    }
    fun choose(index: Int, id: String) {
        if (playbackJobs.released) return
        model.prefs.batmanOverrides = model.prefs.batmanOverrides + (index to id)
        slots[index] = BatmanSlot(index, id, region(id), "", true)
        load(index)
    }
    fun reset() {
        if (playbackJobs.released) return
        model.prefs.batmanOverrides = emptyMap(); failed.clear(); resolved = false; resolve()
    }
    fun captions(on: Boolean) {
        if (playbackJobs.released) return
        model.prefs.batmanCaptions = on; players.forEach { it.setCaptions(on) }
        if (on) captionsSince = now()
        updateTranscription()
    }
    /** Transcribes the audible tile only when captions are on and it showed no broadcast captions within the grace period. */
    private fun updateTranscription() {
        val engine = transcriber ?: return
        val index = audible
        val should = index != null && players[index].state.value.isPlaying && BatmanCaptionPolicy.shouldTranscribe(
            model.prefs.batmanCaptions, index, index, broadcastCues[index], now() - maxOf(captionsSince, audibleSince), onDeviceSpeech)
        if (should && index != null) {
            if (liveCaptionIndex != index) {
                engine.start(players[index], slots[index]?.language?.takeIf { it.isNotEmpty() })
                liveCaptionIndex = index
                Log.i("ANTENNA_BATMAN", "transcribe tile=$index on-device")
            }
        } else if (liveCaptionIndex != null) {
            engine.stop(); liveCaptionIndex = null; liveCaption = ""
        }
    }
    fun sound(index: Int): Boolean {
        if (playbackJobs.released) return false
        audible = if (audible == index) null else index
        audibleSince = now()
        governor.noteFocus(index, now())
        players.forEachIndexed { i, player -> player.setMuted(forceMuted || audible != i) }
        return audible == index
    }
    fun enlarge(index: Int?) {
        if (playbackJobs.released) return
        enlarged = index; governor.exempt = index
        players.forEachIndexed { i, player ->
            if (i == index) player.clearCaps() else { player.setTileCap(width, height); player.setPeakBitrate(governor.cap(i)) }
        }
    }
    fun stop() {
        if (playbackJobs.released) return
        playbackJobs.stop()
        transcriber?.stop(); liveCaptionIndex = null; liveCaption = ""
        loadJobs.clear()
        players.forEach { it.stop() }
    }
    fun start() {
        if (!playbackJobs.start()) return
        val activeScope = playbackJobs.scope ?: return
        if (resolved) slots.indices.forEach(::load)
        else activeScope.launch {
            // Decision: wait at most 20 seconds for the catalog before resolving the lineup.
            val deadline = now() + 20_000
            val lineupIds = BatmanLineup.defaultEntries.map { it.id }.toSet()
            while (!model.repository.ready.value && model.repository.catalog.value.channels.none { it.id in lineupIds } && now() < deadline) delay(100)
            resolve()
        }
        activeScope.launch {
            while (true) { delay(5000); applyCaps(governor.tick(now())) }
        }
        activeScope.launch {
            while (true) { delay(1000); updateTranscription() }
        }
    }
    fun release() {
        if (!playbackJobs.release()) return
        loadJobs.clear()
        transcriber?.release()
        players.forEach { it.onStall = null; it.release() }
    }
}

internal fun chooseBatmanReplacement(region: String, excluded: List<String>, isPlayable: (String) -> Boolean): BatmanLineupEntry? =
    BatmanLineup.replacementEntries(region, excluded).firstOrNull { isPlayable(it.id) }
