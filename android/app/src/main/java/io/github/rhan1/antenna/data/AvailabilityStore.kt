package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.*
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
    @Serializable private data class Record(val status: StreamStatus, val checkedAt: Long, val playback: Boolean = false, val resolution: Resolution? = null, val url: String? = null, val probed: Boolean = false, val firstFailureAt: Long? = null)
    /** What a server said; code 0 stands for an address that leads nowhere (not a web address, a header that cannot be sent, or more than five forwards). */
    private data class Answer(val code: Int, val body: String = "")
    private data class Task(val key: String, val source: StreamSource)
    private val file = File(filesDir, "availability.json")
    private val json = Json { ignoreUnknownKeys = true }
    private val records = runCatching { json.decodeFromString<Map<String, Record>>(file.readText()) }.getOrDefault(emptyMap()).toMutableMap()
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private val hosts = ConcurrentHashMap<String, Mutex>()
    private val probeClient = client.newBuilder().followRedirects(false).cookieJar(okhttp3.CookieJar.NO_COOKIES).build()
    private val mutableUpdates = MutableStateFlow(0L)
    val updates: StateFlow<Long> = mutableUpdates
    private val high = LinkedHashMap<String, Task>()
    private val normal = LinkedHashMap<String, Task>()
    private val running = mutableSetOf<String>()
    /** Failed once: asked a second time 30 seconds later, before that failure counts. In the order they are due. */
    private val confirm = LinkedHashMap<String, Task>()
    /** No answer at all says nothing about the channel; it is only not asked again for a while. */
    private val silentUntil = mutableMapOf<String, Long>()
    private var wake: Job? = null
    private var workers = 0
    @Volatile private var paused = false
    /** Instrumented tests freeze background probing so the list they check does not change underneath them. */
    fun setPaused(value: Boolean) {
        synchronized(this) { paused = value }
        if (!value) enqueue(emptyList(), false)
    }
    private var validUrls: Map<String, String>? = null
    private fun key(channel: Channel, index: Int) = if (index == 0) channel.id else "${channel.id}|${channel.streams[index].url}"
    @Synchronized private fun persist() { runCatching { file.parentFile?.mkdirs(); file.writeText(json.encodeToString(records)) }; mutableUpdates.value++ }
    @Synchronized private fun current(id: String, url: String? = null): Record? = records[id]?.takeIf {
        now() - it.checkedAt < TTL && (url == null || it.url == null || it.url == url)
    }
    fun availability(channel: Channel): List<StreamAvailability> = channel.streams.mapIndexed { index, source ->
        StreamAvailability(current(key(channel, index), source.url)?.status ?: StreamStatus.UNKNOWN, source.labels)
    }
    fun verifiedLines(channel: Channel): Int? = channel.streams.mapIndexedNotNull { index, source -> current(key(channel, index), source.url)?.resolution?.height }.maxOrNull()
    fun isUnavailable(channel: Channel, routingActive: Boolean): Boolean {
        // As on the Mac: one address that works, or is not known yet, keeps the channel; dead and blocked together count as blocked.
        val statuses = availability(channel).map { it.status }
        if (statuses.isEmpty() || statuses.any { it != StreamStatus.OFFLINE && it != StreamStatus.BLOCKED }) return false
        return !routingActive || StreamStatus.BLOCKED !in statuses
    }
    fun probe(channels: List<Channel>) = enqueue(channels, false)
    @Synchronized fun prioritize(channels: List<Channel>) {
        high.forEach { (key, task) -> normal[key] = task }
        high.clear()
        enqueue(channels, true)
    }
    private fun confirmAt(id: String) = (records[id]?.firstFailureAt ?: 0) + CONFIRM
    private fun needsCheck(id: String, source: StreamSource, priority: Boolean): Boolean {
        if (id in running || id in confirm || now() < (silentUntil[id] ?: 0)) return false
        val record = current(id, source.url) ?: return true
        return if (record.firstFailureAt != null) now() >= confirmAt(id) else priority && record.playback && !record.probed
    }
    @Synchronized private fun enqueue(channels: List<Channel>, priority: Boolean) {
        channels.forEach { channel -> channel.streams.forEachIndexed { index, source ->
            val id = key(channel, index)
            if (needsCheck(id, source, priority)) {
                val task = Task(id, source)
                if (priority) { normal.remove(id); high[id] = task } else if (id !in high) normal[id] = task
            }
        } }
        startWorkers()
    }
    @Synchronized private fun startWorkers() {
        if (paused) return
        while (workers < 4 && (high.isNotEmpty() || normal.isNotEmpty() || confirm.isNotEmpty())) { workers++; scope.launch { work() } }
    }
    private fun nextTask(): Task? {
        val queue = if (confirm.isNotEmpty() && confirmAt(confirm.keys.first()) <= now()) confirm else if (high.isNotEmpty()) high else normal
        val first = queue.entries.firstOrNull() ?: return null
        queue.remove(first.key); running.add(first.key)
        return first.value
    }
    /** Work is left but cannot be done yet: look again when the second check is due, or every few seconds without a network. */
    private fun wakeLater(connected: Boolean) {
        if (!connected) silentUntil.clear()
        if (paused || wake != null || (high.isEmpty() && normal.isEmpty() && confirm.isEmpty())) return
        val wait = if (!connected) NETWORK_RETRY else (confirmAt(confirm.keys.firstOrNull() ?: return) - now()).coerceIn(0, CONFIRM)
        wake = scope.launch { delay(wait); synchronized(this@AvailabilityStore) { wake = null }; startWorkers() }
    }
    private suspend fun work() {
        while (true) {
            val connected = online()
            val task = synchronized(this) {
                val next = if (paused || !connected) null else nextTask()
                if (next == null) { workers--; wakeLater(connected) }
                next
            } ?: return
            val answer = try { fetch(task.source) } catch (_: IOException) { null }
            val stillConnected = online()
            synchronized(this) {
                running.remove(task.key)
                if (validUrls == null || validUrls?.get(task.key) == task.source.url) when {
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
        val first = old?.firstFailureAt
        records[task.key] = when {
            old?.playback == true -> Record(old.status, at, true, resolution, task.source.url, true)
            // The Mac's AvailabilityPolicy.recordingProbe: the first failure is only remembered, a second one 30 seconds later counts.
            status != StreamStatus.OK && (first == null || at - first < CONFIRM) -> {
                confirm[task.key] = task
                Record(old?.status ?: StreamStatus.UNKNOWN, at, false, old?.resolution, task.source.url, true, first ?: at)
            }
            else -> Record(status, at, false, resolution, task.source.url, true)
        }
        persist()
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
        val valid = channels.flatMap { channel -> channel.streams.mapIndexed { index, source -> key(channel, index) to source.url } }.toMap()
        validUrls = valid
        val changed = records.entries.removeAll { (key, record) -> key !in valid || (record.url != null && record.url != valid[key]) }
        high.entries.removeAll { (key, task) -> valid[key] != task.source.url }
        normal.entries.removeAll { (key, task) -> valid[key] != task.source.url }
        confirm.entries.removeAll { (key, task) -> valid[key] != task.source.url }
        if (changed) persist()
    }
    @Synchronized fun recordPlayback(channelId: String, succeeded: Boolean, httpStatus: Int?) {
        // Only what the channel's server said counts against it, never a lost connection.
        if (!succeeded && (httpStatus == null || !online())) return
        val old = current(channelId)
        confirm.remove(channelId)
        records[channelId] = Record(if (succeeded) StreamStatus.OK else if (httpStatus in REFUSALS) StreamStatus.BLOCKED else StreamStatus.OFFLINE, now(), true, old?.resolution, old?.url, old?.probed ?: false)
        persist()
    }
    companion object {
        private const val TTL = 6 * 60 * 60 * 1000L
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
