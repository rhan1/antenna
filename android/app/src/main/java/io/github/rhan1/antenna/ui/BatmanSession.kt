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
import io.github.rhan1.antenna.core.BatmanWallPolicy
import io.github.rhan1.antenna.core.BatmanCaptionPolicy
import io.github.rhan1.antenna.core.StreamStatus
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.NetworkMonitor
import io.github.rhan1.antenna.player.PlayerParts
import io.github.rhan1.antenna.player.SystemNetworkMonitor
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
    val count: Int, private var width: Int, private var height: Int, private val forceMuted: Boolean,
    carried: List<BatmanSlot>? = null, private val gridSize: (Int) -> Int = { it },
    private val network: NetworkMonitor = SystemNetworkMonitor(context),
    private val now: () -> Long = SystemClock::elapsedRealtime, parts: (Int) -> PlayerParts = { PlayerParts() },
    private val failed: MutableSet<String> = mutableSetOf(), private val replaced: MutableMap<Int, String> = mutableMapOf(),
    from: BatmanSession? = null) {
    private val directClient = newDirectPlaybackClient()
    /** On-device speech only (never the network recognizer); every tile gets an idle audio tap when it exists. */
    val onDeviceSpeech = TileTranscriber.isAvailable(context)
    val players = List(count) { AntennaPlayer(context, model.router, model.repository.availability::availability,
        { _, _, _ -> }, scope, tile = true, directClient = directClient, parts = parts(it), audioTap = if (onDeviceSpeech) TileAudioTap() else null) }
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
    private val playbackJobs = PlaybackJobs(scope)
    private val loadJobs = mutableMapOf<Int, Job>()
    private val governor = BandwidthGovernor(count)
    private val policy = BatmanWallPolicy(count)
    /** Set once when this wall should give way to a smaller complete grid. */
    var shrinkTo by mutableStateOf<Int?>(null)
        private set
    private val active get() = playbackJobs.active
    private var online = false
    var audible by mutableStateOf<Int?>(null)
        private set
    var enlarged: Int? = null
        private set
    private fun connected(): Boolean {
        if (online && !network.isOnline()) online = false
        return online
    }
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
            player.onStall = { if (active && connected()) { policy.noteStall(i, now()); applyCaps(governor.noteStall(i, now())) } }
            player.exoPlayer.addListener(object : Player.Listener {
                override fun onCues(cueGroup: CueGroup) { if (cueGroup.cues.isNotEmpty()) broadcastCues[i] = true }
            })
        }
        // A wall that stepped down keeps the channels that already worked.
        if (carried != null && carried.size == count) { carried.forEachIndexed { i, slot -> slots[i] = slot }; resolved = true }
        if (from != null) takeOver(from)
        start()
    }
    /** From the wall of another size: its channels, or the lineup when there is room for more, and the heard and the large tile. */
    private fun takeOver(old: BatmanSession) {
        if (old.resolved) {
            val kept = old.carry(count).takeIf { it.size == count } ?: lineup().slots
            for (i in 0 until count) slots[i] = kept.getOrNull(i)
            resolved = true
            // A pick made on the smaller wall can push the heard channel out of the lineup.
            (old.audible ?: old.enlarged)?.let { if (it < count && old.slots[it] != null && tileFrom(old, it) == null) slots[it] = old.slots[it] }
        }
        enlarged = old.enlarged?.let { tileFrom(old, it) }
        enlarge(enlarged)
        old.audible?.let { tileFrom(old, it) }?.let { sound(it) }
    }
    /** The tile that shows the channel of [tile] of the [old] wall; before the channels are known, the same tile. */
    fun tileFrom(old: BatmanSession, tile: Int): Int? {
        val id = old.slots.getOrNull(tile)?.id
        return (if (!resolved) tile else if (id == null) -1 else slots.indexOfFirst { it != null && BatmanLineup.sameChannel(it.id, id) }).takeIf { it in slots.indices }
    }
    /** The same tiles in another size: nothing loads again, a large tile keeps full quality. */
    fun resize(width: Int, height: Int) {
        if (width == this.width && height == this.height) return
        this.width = width; this.height = height
        players.forEachIndexed { i, player -> if (i != enlarged) player.setTileCap(width, height) }
    }
    /** The channels for a smaller wall of [size] tiles: the audible or large one, then playing ones, in their order on the wall. */
    fun carry(size: Int): List<BatmanSlot> = carriedTiles(slots.map { it != null }, players.map { it.state.value.isPlaying }, audible ?: enlarged, size)
        .mapIndexed { i, old -> slots[old]!!.copy(index = i) }
    private fun checkSize() {
        if (!online || !resolved || shrinkTo != null) return
        val playing = players.count { it.state.value.isPlaying }
        val usable = slots.count { it != null }
        val next = policy.nextLimit(usable, playing, now(), gridSize) ?: return
        Log.i("ANTENNA_BATMAN", "step down tiles=$count to=$next usable=$usable playing=$playing stalls=${governor.stalls.sum()}")
        shrinkTo = next
    }
    private fun cap(index: Int) = if (enlarged != null && enlarged != index) BandwidthGovernor.LADDER.last() else governor.cap(index)
    private fun applyCaps(indices: List<Int>) = indices.forEach { players[it].setPeakBitrate(cap(it)) }
    /** The user's picks and the app's own replacements each stand in for their tile's country; listings that failed stay out. */
    private fun lineup() = BatmanLineup.resolve(count, overrides = replaced.filterValues { it !in failed } + model.prefs.batmanOverrides,
        isPlayable = { it !in failed && playable(it) }, regionFor = ::region)
    private fun replace(index: Int, entry: BatmanLineupEntry) {
        replaced[index] = entry.id
        slots[index] = BatmanSlot(index, entry.id, entry.region, entry.language, false)
    }
    fun resolve() {
        if (!active) return
        val lineup = lineup()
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
        if (slot == null) { retryLater(index); return }
        player.stop()
        if (!online) return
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
                        policy.notePlaying(index)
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
                    if (!connected()) break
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
    private fun retryLater(index: Int) {
        loadJobs.remove(index)?.cancel()
        players[index].stop()
        val activeScope = playbackJobs.scope ?: return
        if (!online) return
        loadJobs[index] = activeScope.launch {
            delay(120_000)
            if (connected()) retry(index)
        }
    }
    private fun retry(index: Int) {
        if (online && slots[index] == null) {
            val entry = chooseBatmanReplacement("", slots.mapNotNull { it?.id }, failed, ::playable)
            if (entry != null) replace(index, entry)
        }
        load(index)
    }
    private fun replaceFailed(index: Int) {
        if (!active) return
        val slot = slots[index] ?: return
        failed += slot.id
        policy.noteFailure(index)
        val others = slots.filterIndexed { i, _ -> i != index }.mapNotNull { it?.id }
        val entry = chooseBatmanReplacement(slot.region, others, failed, ::playable)
        if (entry == null) {
            retryLater(index)
            return
        }
        replace(index, entry)
        load(index)
    }
    fun choose(index: Int, id: String) {
        if (playbackJobs.released) return
        fun repeats(tile: Int, other: String?) = tile != index && other != null && BatmanLineup.sameChannel(other, id)
        model.prefs.batmanOverrides = model.prefs.batmanOverrides.filterNot { repeats(it.key, it.value) } + (index to id)
        failed -= id
        replaced.entries.removeAll { it.key == index || repeats(it.key, it.value) }
        val oldTiles = slots.indices.filter { repeats(it, slots[it]?.id) }
        slots[index] = BatmanSlot(index, id, region(id), "", true)
        load(index)
        oldTiles.forEach(::restoreDefault)
    }
    /** The tile's channel moved to another tile: its default comes back, or a spare when that one is on the wall too. */
    private fun restoreDefault(index: Int) {
        val shown = slots.mapNotNull { it?.id }
        val default = lineup().slots.getOrNull(index)?.takeIf { slot -> shown.none { BatmanLineup.sameChannel(it, slot.id) } }
        val spare = if (default == null) chooseBatmanReplacement(slots[index]?.region.orEmpty(), shown, failed, ::playable) else null
        slots[index] = default
        spare?.let { replace(index, it) }
        load(index)
    }
    fun reset() {
        if (playbackJobs.released) return
        model.prefs.batmanOverrides = emptyMap(); failed.clear(); replaced.clear(); resolved = false; resolve()
    }
    fun captions(on: Boolean) {
        if (playbackJobs.released) return
        model.prefs.batmanCaptions = on; players.forEach { it.setCaptions(on) }
        if (on) captionsSince = now()
        updateTranscription()
    }
    /** The language for live captions of a tile; null while none is known: then it gets none instead of the tablet's own. */
    internal fun captionLanguage(index: Int): String? {
        val slot = slots[index] ?: return null
        if (slot.language.isNotEmpty()) return slot.language
        val code = model.repository.directory.value.details[slot.id]?.languages?.firstOrNull()?.code ?: return null
        return twoLetterLanguages[code] ?: code
    }
    /** Transcribes the audible tile only when captions are on and it showed no broadcast captions within the grace period. */
    private fun updateTranscription() {
        val engine = transcriber ?: return
        val index = audible
        val language = index?.let(::captionLanguage)
        val should = index != null && language != null && players[index].state.value.isPlaying && BatmanCaptionPolicy.shouldTranscribe(
            model.prefs.batmanCaptions, index, index, broadcastCues[index], now() - maxOf(captionsSince, audibleSince), onDeviceSpeech)
        if (should && index != null) {
            if (liveCaptionIndex != index) {
                engine.start(players[index], language)
                liveCaptionIndex = index
                Log.i("ANTENNA_BATMAN", "transcribe tile=$index on-device")
            }
        } else if (liveCaptionIndex != null) {
            engine.stop(); liveCaptionIndex = null; liveCaption = ""
        }
    }
    fun sound(index: Int, toggle: Boolean = true) {
        if (playbackJobs.released) return
        val next = if (toggle && audible == index) null else index
        governor.noteFocus(index, now())
        if (next != audible) {
            audible?.let { players[it].setMuted(true) }
            audible = next
            audibleSince = now()
            updateTranscription()
        }
        next?.let { players[it].setMuted(forceMuted) }
    }
    fun enlarge(index: Int?) {
        if (playbackJobs.released) return
        if (index != null && index != enlarged) sound(index, toggle = false)
        enlarged = index; governor.exempt = index
        players.forEachIndexed { i, player ->
            if (i == index) player.clearCaps() else { player.setTileCap(width, height); player.setPeakBitrate(cap(i)) }
        }
    }
    fun stop() {
        if (playbackJobs.released) return
        network.stop()
        playbackJobs.stop()
        transcriber?.stop(); liveCaptionIndex = null; liveCaption = ""
        loadJobs.clear()
        players.forEach { it.stop() }
    }
    fun start() {
        if (!playbackJobs.start()) return
        val activeScope = playbackJobs.scope ?: return
        online = network.isOnline()
        network.start {
            if (!active) return@start
            val wasOnline = online
            online = network.isOnline()
            if (!wasOnline && online && resolved) slots.indices.forEach(::retry)
        }
        if (resolved) slots.indices.forEach(::retry)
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
            while (true) { delay(1000); updateTranscription(); checkSize() }
        }
    }
    fun release() {
        if (!playbackJobs.release()) return
        network.stop()
        loadJobs.clear()
        transcriber?.release()
        players.forEach { it.onStall = null; it.release() }
    }
}

/** Which tiles a smaller wall keeps: the audible one first, then playing ones, then any with a channel; returned in wall order. */
internal fun carriedTiles(hasChannel: List<Boolean>, playing: List<Boolean>, audible: Int?, size: Int): List<Int> =
    hasChannel.indices.filter { hasChannel[it] }.sortedBy { if (it == audible) 0 else if (playing[it]) 1 else 2 }.take(size).sorted()

/** The directory writes "eng" where the recognizer wants "en". */
private val twoLetterLanguages by lazy { Locale.getISOLanguages().associateBy { Locale.forLanguageTag(it).isO3Language } }

internal fun chooseBatmanReplacement(region: String, excluded: List<String>, failed: Set<String> = emptySet(), isPlayable: (String) -> Boolean): BatmanLineupEntry? =
    BatmanLineup.replacementEntries(region, excluded, failed).firstOrNull { isPlayable(it.id) }
