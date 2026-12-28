package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.*
import io.github.rhan1.antenna.routing.RoutingSettings
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

class AvailabilityStore(filesDir: File, client: OkHttpClient = Http.client, private val online: () -> Boolean = { true },
    private val now: () -> Long = System::currentTimeMillis, dispatcher: CoroutineDispatcher = Dispatchers.IO) {
    @Serializable private data class Resolution(val width: Int, val height: Int)
    @Serializable private data class Record(val status: StreamStatus, val checkedAt: Long, val playback: Boolean = false, val resolution: Resolution? = null, val url: String? = null, val probed: Boolean = false, val firstFailureAt: Long? = null,
        /** Failures in a row since the mark was confirmed; 0: failing again after the mark lapsed, not confirmed yet; null in older files. */
        val streak: Int? = null)
    /** What a server said; code 0 stands for an address that leads nowhere (not a web address, a header that cannot be sent, or more than five forwards). */
    private data class Answer(val code: Int, val body: String = "")
    private data class Task(val key: String, val source: StreamSource)
    private val file = File(filesDir, "availability.json")
    private val json = Json { ignoreUnknownKeys = true }
    private val records = runCatching { json.decodeFromString<Map<String, Record>>(file.readText()) }.getOrDefault(emptyMap()).let { ConcurrentHashMap(it) }
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val hosts = ConcurrentHashMap<String, Mutex>()
    private val probeClient = client.newBuilder().followRedirects(false).cookieJar(okhttp3.CookieJar.NO_COOKIES).build()
    private val mutableUpdates = MutableStateFlow(0L)
    val updates: StateFlow<Long> = mutableUpdates
    private val high = LinkedHashMap<String, Task>()
    private val normal = LinkedHashMap<String, Task>()
    private val low = LinkedHashMap<String, Task>()
    private val running = mutableSetOf<String>()
    /** Failed once: asked a second time 30 seconds later, before that failure counts. In the order they are due. */
    private val confirm = LinkedHashMap<String, Task>()
    /** No answer at all says nothing about the channel; it is only not asked again for a while. */
    private val silentUntil = mutableMapOf<String, Long>()
    private var wake: Job? = null
    private var visible = emptyList<Channel>()
    private var hidden = emptyList<Channel>()
    private var rounds: Job? = null
    private var lapsesSeenAt = now()
    private var workers = 0
    @Volatile private var paused = false
    private var guideShown = true
    private var unsaved = false
    private var saveJob: Job? = null
    private var announceJob: Job? = null
    private var announcedAt = 0L
    private val writing = Any()
    internal var bytesWritten = 0L
    /** Instrumented tests freeze background probing so the list they check does not change underneath them. */
    fun setPaused(value: Boolean) {
        synchronized(this) { paused = value }
        if (!value) startWorkers()
        startRounds()
    }
    /** The checks rest in full screen, on the wall and while the app is not visible; what is queued waits. */
    fun setGuideShown(value: Boolean) {
        synchronized(this) { guideShown = value }
        startWorkers()
        startRounds()
    }
    private var validSources: Map<String, StreamSource>? = null
    private fun key(channel: Channel, index: Int) = if (index == 0) channel.id else "${channel.id}|${channel.streams[index].url}"
    /** Results stay in memory: the screen hears of them at most once a second, the file is written at most once every ten. */
    @Synchronized private fun changed() {
        unsaved = true
        if (saveJob == null) saveJob = scope.launch { delay(SAVE_EVERY); synchronized(this@AvailabilityStore) { saveJob = null }; save() }
        if (announceJob != null) return
        val wait = (announcedAt + ANNOUNCE_EVERY - now()).coerceIn(0, ANNOUNCE_EVERY)
        if (wait == 0L) announce() else announceJob = scope.launch { delay(wait); announce() }
    }
    @Synchronized private fun announce() { announceJob = null; announcedAt = now(); mutableUpdates.value++ }
    /** Writes what is not saved yet, without holding up the rows that are being drawn. */
    internal fun save(): Unit = synchronized(writing) {
        val copy = synchronized(this) { if (!unsaved) return; unsaved = false; HashMap(records) }
        try {
            val bytes = json.encodeToString<Map<String, Record>>(copy).toByteArray()
            file.parentFile?.mkdirs()
            val temporary = File(file.path + ".tmp")
            temporary.writeBytes(bytes)
            if (!temporary.renameTo(file)) throw IOException("availability not saved")
            bytesWritten += bytes.size
        } catch (_: IOException) { synchronized(this) { unsaved = true } }
    }
    /** The app is being left: save now, off the main thread. */
    fun flush() { scope.launch { save() } }
    private fun current(id: String, url: String? = null): Record? = records[id]?.takeIf {
        now() - it.checkedAt < TTL && (url == null || it.url == null || it.url == url)
    }
    private val Record.isDead get() = status == StreamStatus.OFFLINE || status == StreamStatus.BLOCKED
    /** The list's rule: an hour after its last failure a mark says nothing any more. The player and the wall go by [current]. */
    private fun isMarked(record: Record) = record.isDead && record.streak != 0 && now() - record.checkedAt < MARK
    fun availability(channel: Channel): List<StreamAvailability> = channel.streams.mapIndexed { index, source ->
        StreamAvailability(current(key(channel, index), source.url)?.status ?: StreamStatus.UNKNOWN, source.labels)
    }
    fun verifiedLines(channel: Channel): Int? = channel.streams.mapIndexedNotNull { index, source -> current(key(channel, index), source.url)?.resolution?.height }.maxOrNull()
    fun isUnavailable(channel: Channel, routing: RoutingSettings): Boolean {
        // As on the Mac: one address that works, or is not known yet, keeps the channel; dead and blocked together count as blocked.
        val statuses = channel.streams.mapIndexed { index, source ->
            current(key(channel, index), source.url)?.takeIf { !it.isDead || isMarked(it) }?.status ?: StreamStatus.UNKNOWN
        }
        if (statuses.isEmpty() || statuses.any { it != StreamStatus.OFFLINE && it != StreamStatus.BLOCKED }) return false
        return StreamStatus.BLOCKED !in statuses || !routing.canRoute(channel.country)
    }
    fun probe(channels: List<Channel>) = enqueue(channels, normal)
    /** What the guide shows now, and what "Hide unavailable" took out of that list: asked again by themselves when their time comes. */
    @Synchronized fun watch(visible: List<Channel>, hidden: List<Channel>) {
        this.visible = visible
        this.hidden = hidden.take(HIDDEN_ROWS)
        low.clear()
        startRounds()
    }
    @Synchronized private fun startRounds() {
        rounds?.cancel()
        rounds = if (paused || !guideShown || (visible.isEmpty() && hidden.isEmpty())) null
            else scope.launch { while (true) { round(); delay(ROUND) } }
    }
    private fun round() {
        val since = synchronized(this) {
            enqueue(visible, normal); enqueue(hidden, low)
            val at = now()
            if (at - lapsesSeenAt in 0 until LAPSES_EVERY) return
            (lapsesSeenAt + 1..at).also { lapsesSeenAt = at }
        }
        if (records.values.any { it.isDead && it.streak != 0 && it.checkedAt + MARK in since }) announce()
    }
    /** The whole Quality queue: an empty list ends it. Rows on screen keep their own place in the other queue. */
    @Synchronized fun prioritize(channels: List<Channel>) {
        high.clear()
        enqueue(channels, high)
    }
    private fun confirmAt(id: String) = (records[id]?.firstFailureAt ?: 0) + CONFIRM
    private fun needsCheck(id: String, source: StreamSource, priority: Boolean): Boolean {
        if (id in running || id in confirm || now() < (silentUntil[id] ?: 0)) return false
        val record = current(id, source.url) ?: return true
        if (record.firstFailureAt != null) return now() >= confirmAt(id)
        if (priority) return record.playback && !record.probed
        return record.isDead && now() - record.checkedAt >= RETRY[((record.streak ?: 1) - 1).coerceIn(RETRY.indices)]
    }
    @Synchronized private fun enqueue(channels: List<Channel>, queue: LinkedHashMap<String, Task>) {
        channels.forEach { channel -> channel.streams.forEachIndexed { index, source ->
            val id = key(channel, index)
            if (needsCheck(id, source, queue === high)) queue[id] = Task(id, source)
        } }
        startWorkers()
    }
    @Synchronized private fun startWorkers() {
        if (paused || !guideShown) return
        while (workers < 4 && (high.isNotEmpty() || normal.isNotEmpty() || low.isNotEmpty() || confirm.isNotEmpty())) { workers++; scope.launch { work() } }
    }
    private fun nextTask(): Task? {
        val queue = if (confirm.isNotEmpty() && confirmAt(confirm.keys.first()) <= now()) confirm else if (high.isNotEmpty()) high else if (normal.isNotEmpty()) normal else low
        val first = queue.entries.firstOrNull() ?: return null
        high.remove(first.key); normal.remove(first.key); low.remove(first.key); confirm.remove(first.key); running.add(first.key)
        return first.value
    }
    /** Work is left but cannot be done yet: look again when the second check is due, or every few seconds without a network. */
    private fun wakeLater(connected: Boolean) {
        if (!connected) silentUntil.clear()
        if (paused || !guideShown || wake != null || (high.isEmpty() && normal.isEmpty() && low.isEmpty() && confirm.isEmpty())) return
        val wait = if (!connected) NETWORK_RETRY else (confirmAt(confirm.keys.firstOrNull() ?: return) - now()).coerceIn(0, CONFIRM)
        wake = scope.launch { delay(wait); synchronized(this@AvailabilityStore) { wake = null }; startWorkers() }
    }
    private suspend fun work() {
        while (true) {
            val connected = online()
            val task = synchronized(this) {
                val next = if (paused || !guideShown || !connected) null else nextTask()
                if (next == null) { workers--; wakeLater(connected) }
                next
            } ?: return
            val answer = try { fetch(task.source) } catch (_: IOException) { null }
            val stillConnected = online()
            synchronized(this) {
                running.remove(task.key)
                if (validSources == null || validSources?.get(task.key)?.url == task.source.url) when {
                    answer != null && stillConnected -> record(task, answer)
                    stillConnected -> silentUntil[task.key] = now() + SILENCE
                    else -> normal[task.key] = task
                }
            }
        }
    }
    private fun record(task: Task, answer: Answer) {
        val status = classify(answer, task.source)
        val resolution = if (status == StreamStatus.OK) PlaylistResolution.maxResolution(answer.body)?.let { Resolution(it.first, it.second) } else null
        val old = current(task.key, task.source.url)
        val at = now()
        val first = old?.let(::firstFailure)
        val marked = old != null && isMarked(old)
        records[task.key] = when {
            old?.playback == true && old.status == StreamStatus.OK -> Record(old.status, at, true, resolution, task.source.url, true)
            // The Mac's AvailabilityPolicy.recordingProbe: the first failure is only remembered, a second one 30 seconds later counts.
            // One more failure of the same kind keeps a mark that still stands.
            status != StreamStatus.OK && !(marked && status == old.status) && (first == null || at - first < CONFIRM) -> {
                confirm[task.key] = task
                Record(old?.status ?: StreamStatus.UNKNOWN, at, false, old?.resolution, task.source.url, true, first ?: at, if (marked) old.streak else 0)
            }
            // A dead channel keeps its measured quality, as on the Mac: a Quality filter must not take it out of reach.
            else -> Record(status, at, false, if (status == StreamStatus.OK) resolution else old?.resolution, task.source.url, true, streak = nextStreak(status, old))
        }
        changed()
    }
    /** A failure noted before the mark lapsed is not the first of the two that confirm it again. */
    private fun firstFailure(record: Record) = record.firstFailureAt?.takeUnless { record.isDead && record.streak != 0 && !isMarked(record) }
    private fun nextStreak(status: StreamStatus, old: Record?) = when {
        status == StreamStatus.OK -> null
        old != null && isMarked(old) -> (old.streak ?: 1) + 1
        else -> 1
    }
    /** Follows up to five forwards by hand, so that each address waits its turn at its own host; eight seconds of network time in all. */
    private suspend fun fetch(source: StreamSource): Answer {
        var url = source.url.toHttpUrlOrNull() ?: return Answer(0)
        var left = PROBE_NANOS
        repeat(6) {
            val request = runCatching { Request.Builder().url(url).apply { source.httpHeaders.forEach { (name, value) -> header(name, value) } }.build() }.getOrNull() ?: return Answer(0)
            val (answer, target) = hosts.getOrPut(url.host) { Mutex() }.withLock {
                val started = System.nanoTime()
                val call = probeClient.newCall(request)
                call.timeout().timeout(left, TimeUnit.NANOSECONDS)
                call.execute().use { response ->
                    val next = if (response.code in FORWARDS) response.header("Location")?.let(url::resolve) else null
                    Answer(response.code, if (response.isSuccessful) read(response.body.byteStream()) else "") to next
                }.also { left = (left - (System.nanoTime() - started)).coerceAtLeast(1) }
            }
            url = target ?: return answer
        }
        return Answer(0)
    }
    private fun read(input: java.io.InputStream): String {
        val output = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (output.size() < 65536) { val count = input.read(buffer, 0, minOf(buffer.size, 65536 - output.size())); if (count < 0) break; output.write(buffer, 0, count) }
        // A playlist can exceed the ordinary probe budget; read it through EOF
        // so a later variant cannot be mistaken for a lower maximum.
        if (output.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF").startsWith("#EXTM3U")) {
            while (true) { val count = input.read(buffer); if (count < 0) break; output.write(buffer, 0, count) }
        }
        return output.toString(Charsets.UTF_8.name())
    }
    @Synchronized fun retainChannels(channels: List<Channel>) {
        val valid = channels.flatMap { channel -> channel.streams.mapIndexed { index, source -> key(channel, index) to source } }.toMap()
        validSources = valid
        val changed = records.entries.removeAll { (key, record) -> key !in valid || (record.url != null && record.url != valid[key]?.url) }
        high.entries.removeAll { (key, task) -> valid[key]?.url != task.source.url }
        low.entries.removeAll { (key, task) -> valid[key]?.url != task.source.url }
        normal.entries.removeAll { (key, task) -> valid[key]?.url != task.source.url }
        confirm.entries.removeAll { (key, task) -> valid[key]?.url != task.source.url }
        if (changed) changed()
    }
    /** A picture counts at once, a failed play only as a first sign. A success with a status: seen through another country, refused here. */
    @Synchronized fun recordPlayback(channelId: String, succeeded: Boolean, httpStatus: Int?) {
        // Only what the channel's server said counts against it, never a lost connection.
        if (!succeeded && (httpStatus == null || !online())) return
        val old = current(channelId)
        val at = now()
        val first = old?.let(::firstFailure)
        val status = if (httpStatus == null) StreamStatus.OK else if (httpStatus in REFUSALS) StreamStatus.BLOCKED else StreamStatus.OFFLINE
        val marked = old != null && isMarked(old)
        val counts = succeeded || (marked && status == old.status) || (first != null && at - first >= CONFIRM)
        records[channelId] = Record(if (counts) status else old?.status ?: StreamStatus.UNKNOWN, at, succeeded, old?.resolution, old?.url, old?.probed ?: false, if (counts) null else first ?: at,
            if (counts) nextStreak(status, old) else if (marked) old.streak else 0)
        val source = validSources?.get(channelId)
        if (counts) confirm.remove(channelId) else if (source != null) { confirm[channelId] = Task(channelId, source); startWorkers() }
        changed()
    }
    companion object {
        private const val TTL = 6 * 60 * 60 * 1000L
        private const val MARK = 60 * 60_000L
        /** When a dead channel is asked again. Hourly is 55 minutes, so that the answer is there before the mark lapses. */
        private val RETRY = longArrayOf(5 * 60_000L, 15 * 60_000L, 55 * 60_000L)
        internal const val HIDDEN_ROWS = 50
        private const val ROUND = 30_000L
        private const val LAPSES_EVERY = 60_000L
        private const val SAVE_EVERY = 10_000L
        private const val ANNOUNCE_EVERY = 1_000L
        private const val CONFIRM = 30_000L
        private const val NETWORK_RETRY = 5_000L
        private const val SILENCE = 10 * 60_000L
        private val PROBE_NANOS = TimeUnit.SECONDS.toNanos(8)
        private val FORWARDS = setOf(301, 302, 303, 307, 308)
        private val REFUSALS = setOf(401, 403, 451)
        /** The Mac's AvailabilityPolicy.classify: only a real playlist counts as working. */
        private fun classify(answer: Answer, source: StreamSource) = when {
            answer.code in 200..299 && isPlaylist(answer.body) -> StreamStatus.OK
            answer.code in REFUSALS || source.labels.any { it.trim().equals("Geo-blocked", true) } -> StreamStatus.BLOCKED
            else -> StreamStatus.OFFLINE
        }
        /** The Mac's AvailabilityPolicy.isValidPlaylist: the header, a stream or segment tag, and an address after it. */
        private fun isPlaylist(body: String): Boolean {
            val lines = body.removePrefix("\uFEFF").lines()
            if (lines.first() != "#EXTM3U") return false
            var expectsAddress = false
            for (line in lines) {
                if (line.startsWith("#EXT-X-STREAM-INF:") || line.startsWith("#EXTINF:")) expectsAddress = true
                if (expectsAddress && line.isNotEmpty() && !line.startsWith("#") && line.none { it.isWhitespace() }) return true
            }
            return lines.any { it.startsWith("#EXT-X-I-FRAME-STREAM-INF:") && "URI=\"" in it }
        }
    }
}
