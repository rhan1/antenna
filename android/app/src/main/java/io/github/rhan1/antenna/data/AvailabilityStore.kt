package io.github.rhan1.antenna.data

import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamStatus
import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.OkHttpClient
import okhttp3.Request

class AvailabilityStore(filesDir: File, client: OkHttpClient = Http.client) {
    @Serializable private data class Record(val status: StreamStatus, val checkedAt: Long, val playback: Boolean = false)
    private val file = File(filesDir, "availability.json")
    private val json = Json { ignoreUnknownKeys = true }
    private val records = runCatching { json.decodeFromString<Map<String, Record>>(file.readText()) }.getOrDefault(emptyMap()).toMutableMap()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val gate = Semaphore(4)
    private val hosts = ConcurrentHashMap<String, Mutex>()
    private val probeClient = client.newBuilder().callTimeout(8, TimeUnit.SECONDS).followRedirects(false).cookieJar(okhttp3.CookieJar.NO_COOKIES).build()
    private val mutableUpdates = MutableStateFlow(0L)
    val updates: StateFlow<Long> = mutableUpdates
    @Synchronized private fun save(id: String, record: Record) {
        if (!record.playback && records[id]?.playback == true && System.currentTimeMillis() - records.getValue(id).checkedAt < TTL) return
        records[id] = record
        runCatching { file.parentFile?.mkdirs(); file.writeText(json.encodeToString(records)) }
        mutableUpdates.value++
    }
    @Synchronized private fun current(id: String): Record? = records[id]?.takeIf { System.currentTimeMillis() - it.checkedAt < TTL }
    fun availability(channel: Channel): List<StreamAvailability> = channel.streams.mapIndexed { index, source ->
        StreamAvailability(if (index == 0) current(channel.id)?.status ?: StreamStatus.UNKNOWN else StreamStatus.UNKNOWN, source.labels)
    }
    fun isUnavailable(channel: Channel, routingActive: Boolean): Boolean {
        val status = availability(channel).firstOrNull()?.status ?: StreamStatus.UNKNOWN
        return status == StreamStatus.OFFLINE || (!routingActive && status == StreamStatus.BLOCKED)
    }
    fun probe(channels: List<Channel>) {
        channels.forEach { channel ->
            val source = channel.streams.firstOrNull() ?: return@forEach
            if (current(channel.id) != null) return@forEach
            scope.launch {
                gate.withPermit {
                    val request = runCatching { Request.Builder().url(source.url).apply { source.httpHeaders.forEach { (name, value) -> header(name, value) } }.get().build() }.getOrNull()
                    val status = if (request == null) StreamStatus.OFFLINE else hosts.getOrPut(request.url.host) { Mutex() }.withLock {
                        try {
                            probeClient.newCall(request).execute().use { response ->
                                val buffer = ByteArray(8192); var remaining = 65536
                                val input = response.body.byteStream()
                                while (remaining > 0) { val count = input.read(buffer, 0, minOf(buffer.size, remaining)); if (count < 0) break; remaining -= count }
                                classify(response.code)
                            }
                        } catch (_: IOException) { StreamStatus.OFFLINE }
                    }
                    save(channel.id, Record(status, System.currentTimeMillis()))
                }
            }
        }
    }
    fun recordPlayback(channelId: String, succeeded: Boolean, httpStatus: Int?) = save(channelId, Record(if (succeeded) StreamStatus.OK else httpStatus?.let(::classify)?.takeIf { it == StreamStatus.BLOCKED } ?: StreamStatus.OFFLINE, System.currentTimeMillis(), true))
    companion object {
        private const val TTL = 6 * 60 * 60 * 1000L
        fun classify(status: Int) = when (status) { in 200..299 -> StreamStatus.OK; 401, 403, 451 -> StreamStatus.BLOCKED; else -> StreamStatus.OFFLINE }
    }
}
