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
import okhttp3.OkHttpClient
import okhttp3.Request

class AvailabilityStore(filesDir: File, client: OkHttpClient = Http.client) {
    @Serializable private data class Resolution(val width: Int, val height: Int)
    @Serializable private data class Record(val status: StreamStatus, val checkedAt: Long, val playback: Boolean = false, val resolution: Resolution? = null, val url: String? = null, val probed: Boolean = false)
    private data class Task(val key: String, val source: StreamSource)
    private val file = File(filesDir, "availability.json")
    private val json = Json { ignoreUnknownKeys = true }
    private val records = runCatching { json.decodeFromString<Map<String, Record>>(file.readText()) }.getOrDefault(emptyMap()).toMutableMap()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val hosts = ConcurrentHashMap<String, Mutex>()
    private val probeClient = client.newBuilder().callTimeout(8, TimeUnit.SECONDS).followRedirects(false).cookieJar(okhttp3.CookieJar.NO_COOKIES).build()
    private val mutableUpdates = MutableStateFlow(0L)
    val updates: StateFlow<Long> = mutableUpdates
    private val high = LinkedHashMap<String, Task>()
    private val normal = LinkedHashMap<String, Task>()
    private val running = mutableSetOf<String>()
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
        System.currentTimeMillis() - it.checkedAt < TTL && (url == null || it.url == null || it.url == url)
    }
    fun availability(channel: Channel): List<StreamAvailability> = channel.streams.mapIndexed { index, source ->
        StreamAvailability(current(key(channel, index), source.url)?.status ?: StreamStatus.UNKNOWN, source.labels)
    }
    fun verifiedLines(channel: Channel): Int? = channel.streams.mapIndexedNotNull { index, source -> current(key(channel, index), source.url)?.resolution?.height }.maxOrNull()
    fun isUnavailable(channel: Channel, routingActive: Boolean): Boolean {
        val status = availability(channel).firstOrNull()?.status ?: StreamStatus.UNKNOWN
        return status == StreamStatus.OFFLINE || (!routingActive && status == StreamStatus.BLOCKED)
    }
    fun probe(channels: List<Channel>) = enqueue(channels, false)
    @Synchronized fun prioritize(channels: List<Channel>) {
        high.forEach { (key, task) -> normal[key] = task }
        high.clear()
        enqueue(channels, true)
    }
    @Synchronized private fun enqueue(channels: List<Channel>, priority: Boolean) {
        channels.forEach { channel -> channel.streams.forEachIndexed { index, source ->
            val id = key(channel, index)
            if ((current(id, source.url) == null || (priority && current(id, source.url)?.let { it.playback && !it.probed } == true)) && id !in running) {
                val task = Task(id, source)
                if (priority) { normal.remove(id); high[id] = task } else if (id !in high) normal[id] = task
            }
        } }
        while (!paused && workers < 4 && (high.isNotEmpty() || normal.isNotEmpty())) { workers++; scope.launch { work() } }
    }
    private suspend fun work() {
        while (true) {
            val task = synchronized(this) {
                val queue = if (high.isNotEmpty()) high else normal
                val first = queue.entries.firstOrNull()
                if (first == null || paused) { workers--; null } else { queue.remove(first.key); running.add(first.key); first.value }
            } ?: return
            val request = runCatching { Request.Builder().url(task.source.url).apply { task.source.httpHeaders.forEach { (name, value) -> header(name, value) } }.get().build() }.getOrNull()
            var resolution: Resolution? = null
            val status = if (request == null) StreamStatus.OFFLINE else hosts.getOrPut(request.url.host) { Mutex() }.withLock {
                try {
                    probeClient.newCall(request).execute().use { response ->
                        val input = response.body.byteStream()
                        val output = java.io.ByteArrayOutputStream()
                        val buffer = ByteArray(8192)
                        while (output.size() < 65536) { val count = input.read(buffer, 0, minOf(buffer.size, 65536 - output.size())); if (count < 0) break; output.write(buffer, 0, count) }
                        // A playlist can exceed the ordinary probe budget; read it through EOF
                        // so a later variant cannot be mistaken for a lower maximum.
                        if (response.isSuccessful && output.toString(Charsets.UTF_8.name()).trimStart().startsWith("#EXTM3U")) {
                            while (true) { val count = input.read(buffer); if (count < 0) break; output.write(buffer, 0, count) }
                            PlaylistResolution.maxResolution(output.toString(Charsets.UTF_8.name()))?.let { resolution = Resolution(it.first, it.second) }
                        }
                        classify(response.code)
                    }
                } catch (_: IOException) { StreamStatus.OFFLINE }
            }
            synchronized(this) {
                val old = current(task.key, task.source.url)
                val preservePlayback = old?.playback == true
                if (validUrls == null || validUrls?.get(task.key) == task.source.url) {
                    records[task.key] = Record(if (preservePlayback) old!!.status else status, System.currentTimeMillis(), preservePlayback, resolution, task.source.url, true)
                    persist()
                }
                running.remove(task.key)
            }
        }
    }
    @Synchronized fun retainChannels(channels: List<Channel>) {
        val valid = channels.flatMap { channel -> channel.streams.mapIndexed { index, source -> key(channel, index) to source.url } }.toMap()
        validUrls = valid
        val changed = records.entries.removeAll { (key, record) -> key !in valid || (record.url != null && record.url != valid[key]) }
        high.entries.removeAll { (key, task) -> valid[key] != task.source.url }
        normal.entries.removeAll { (key, task) -> valid[key] != task.source.url }
        if (changed) persist()
    }
    @Synchronized fun recordPlayback(channelId: String, succeeded: Boolean, httpStatus: Int?) {
        val old = current(channelId)
        records[channelId] = Record(if (succeeded) StreamStatus.OK else httpStatus?.let(::classify)?.takeIf { it == StreamStatus.BLOCKED } ?: StreamStatus.OFFLINE, System.currentTimeMillis(), true, old?.resolution, old?.url, old?.probed ?: false)
        persist()
    }
    companion object {
        private const val TTL = 6 * 60 * 60 * 1000L
        fun classify(status: Int) = when (status) { in 200..299 -> StreamStatus.OK; 401, 403, 451 -> StreamStatus.BLOCKED; else -> StreamStatus.OFFLINE }
    }
}
