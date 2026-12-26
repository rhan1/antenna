package io.github.rhan1.antenna.player

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.annotation.RequiresApi
import io.github.rhan1.antenna.AntennaLog
import io.github.rhan1.antenna.core.CaptionRollingBuffer
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal enum class TranscriberErrorAction {
    SILENCE_RESTART,
    RECOVERABLE_RESTART,
    STOP,
}

internal object TranscriberErrorPolicy {
    // Matches android.speech.SpeechRecognizer error constants for pure JVM testing.
    const val ERROR_NETWORK_TIMEOUT = 1
    const val ERROR_NETWORK = 2
    const val ERROR_AUDIO = 3
    const val ERROR_SERVER = 4
    const val ERROR_CLIENT = 5
    const val ERROR_SPEECH_TIMEOUT = 6
    const val ERROR_NO_MATCH = 7
    const val ERROR_RECOGNIZER_BUSY = 8
    const val ERROR_INSUFFICIENT_PERMISSIONS = 9
    const val ERROR_TOO_MANY_REQUESTS = 10
    const val ERROR_SERVER_DISCONNECTED = 11
    const val ERROR_LANGUAGE_NOT_SUPPORTED = 12
    const val ERROR_LANGUAGE_UNAVAILABLE = 13

    fun classify(errorCode: Int): TranscriberErrorAction = when (errorCode) {
        ERROR_NO_MATCH,
        ERROR_SPEECH_TIMEOUT,
        -> TranscriberErrorAction.SILENCE_RESTART

        ERROR_AUDIO,
        ERROR_SERVER,
        ERROR_CLIENT,
        ERROR_RECOGNIZER_BUSY,
        ERROR_TOO_MANY_REQUESTS,
        ERROR_SERVER_DISCONNECTED,
        -> TranscriberErrorAction.RECOVERABLE_RESTART

        // Never retry network errors or unsupported/unavailable on-device languages.
        ERROR_NETWORK,
        ERROR_NETWORK_TIMEOUT,
        ERROR_INSUFFICIENT_PERMISSIONS,
        ERROR_LANGUAGE_NOT_SUPPORTED,
        ERROR_LANGUAGE_UNAVAILABLE,
        -> TranscriberErrorAction.STOP

        else -> TranscriberErrorAction.STOP
    }

    /** Regions for the lineup's bare language codes: the recognizer rejects "en" (error 12) but takes "en-US". */
    private val defaultRegions = mapOf("en" to "US", "es" to "US", "pt" to "BR", "fr" to "FR", "de" to "DE", "ru" to "RU", "uk" to "UA",
        "ar" to "EG", "he" to "IL", "iw" to "IL", "tr" to "TR", "fa" to "IR", "zh" to "CN", "ja" to "JP", "hi" to "IN", "ko" to "KR",
        "id" to "ID", "in" to "ID", "it" to "IT")

    /** The slot's language as a full BCP-47 tag, or the device's own when the slot has none. */
    fun resolveLanguage(slotLanguage: String?, defaultLocale: Locale = Locale.getDefault()): String {
        val cleaned = slotLanguage?.trim()?.replace('_', '-').orEmpty()
        if (cleaned.isEmpty()) return defaultLocale.toLanguageTag()
        return if ('-' in cleaned) cleaned else defaultRegions[cleaned.lowercase(Locale.ROOT)]?.let { "$cleaned-$it" } ?: cleaned
    }

    /** The installed on-device model to use for [requested]: the exact tag, else another region of the same language, else none. */
    fun pickInstalled(requested: String, installed: List<String>): String? {
        fun base(tag: String) = tag.substringBefore('-').lowercase(Locale.ROOT).let { if (it == "iw") "he" else if (it == "in") "id" else it }
        return installed.firstOrNull { it.replace('_', '-').equals(requested, ignoreCase = true) }
            ?: installed.firstOrNull { base(it.replace('_', '-')) == base(requested) }
    }
}

/**
 * On-device live caption transcriber for the audible uncaptioned wall tile.
 *
 * Uses Android's API 33+ on-device [SpeechRecognizer] fed with 16 kHz mono 16-bit PCM from the
 * tile's [TileAudioTap] over a [ParcelFileDescriptor] pipe. Inert on API < 33 or on devices
 * without on-device speech recognition — never uses cloud speech.
 */
class TileTranscriber(
    context: Context,
    private val onText: (String) -> Unit,
) {
    companion object {
        const val SAMPLE_RATE_HZ = Pcm16kMonoConverter.TARGET_SAMPLE_RATE
        const val CHANNEL_COUNT = Pcm16kMonoConverter.TARGET_CHANNEL_COUNT

        fun isAvailable(context: Context): Boolean =
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                SpeechRecognizer.isOnDeviceRecognitionAvailable(context)
    }

    private val impl: Api33Transcriber? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Api33Transcriber(context.applicationContext, onText)
        } else {
            null
        }

    fun start(player: AntennaPlayer, language: String? = null) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) impl?.start(player, language)
    }

    fun stop() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) impl?.stop()
    }

    fun release() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) impl?.release()
    }
}

@RequiresApi(Build.VERSION_CODES.TIRAMISU)
private class Api33Transcriber(
    private val appContext: Context,
    private val onText: (String) -> Unit,
) {
    companion object {
        private const val MAX_BUFFERED_CHUNKS = 64
        private const val SEGMENT_RESTART_DELAY_MS = 150L
        private const val SILENCE_RESTART_DELAY_MS = 250L
        private const val INITIAL_ERROR_BACKOFF_MS = 400L
        private const val MAX_ERROR_BACKOFF_MS = 3_000L
        private const val MAX_CONSECUTIVE_ERRORS = 6
    }

    private class PipeSession(
        private val tap: TileAudioTap,
        val readPfd: ParcelFileDescriptor,
        private val writePfd: ParcelFileDescriptor,
    ) {
        private val queue = ArrayBlockingQueue<ByteArray>(MAX_BUFFERED_CHUNKS)
        private val stopped = AtomicBoolean(false)
        private val writerThread = Thread({
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(writePfd).use { out ->
                    while (!stopped.get()) {
                        val chunk = try {
                            queue.poll(100, TimeUnit.MILLISECONDS)
                        } catch (_: InterruptedException) {
                            break
                        } ?: continue
                        out.write(chunk)
                    }
                }
            } catch (_: IOException) {
                // Pipe closed by recognizer or stop(); exit cleanly.
            } finally {
                closeQuietly(writePfd)
            }
        }, "antenna-tile-pcm").apply {
            isDaemon = true
        }

        fun start() {
            tap.attach(queue)
            writerThread.start()
        }

        fun close() {
            if (!stopped.compareAndSet(false, true)) return
            tap.detach(queue)
            queue.clear()
            writerThread.interrupt()
            closeQuietly(writePfd)
            closeQuietly(readPfd)
        }

        private fun closeQuietly(pfd: ParcelFileDescriptor) {
            try {
                pfd.close()
            } catch (_: IOException) {
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val captionBuffer = CaptionRollingBuffer()

    private var recognizer: SpeechRecognizer? = null
    private var pipeSession: PipeSession? = null
    private var activePlayer: AntennaPlayer? = null
    private var activeLanguage: String? = null
    private var requestedLanguage: String? = null
    private var running = false
    private var released = false
    private var sessionGeneration = 0L
    private var consecutiveErrors = 0
    private var lastEmittedText = ""
    private var pendingRestart: Runnable? = null

    fun start(player: AntennaPlayer, language: String?) {
        onMain {
            if (released) return@onMain
            if (!SpeechRecognizer.isOnDeviceRecognitionAvailable(appContext)) {
                stopOnMain(clearText = true)
                return@onMain
            }
            val tap = player.audioTap
            if (tap == null) {
                stopOnMain(clearText = true)
                AntennaLog.event("on-device transcription skipped: player has no audio tap")
                return@onMain
            }
            val resolvedLanguage = TranscriberErrorPolicy.resolveLanguage(language)
            if (running && activePlayer === player && requestedLanguage == resolvedLanguage) return@onMain
            stopOnMain(clearText = true)
            activePlayer = player
            requestedLanguage = resolvedLanguage
            activeLanguage = resolvedLanguage
            running = true
            consecutiveErrors = 0
            chooseInstalledLanguage(resolvedLanguage)
        }
    }

    fun stop() {
        onMain { stopOnMain(clearText = true) }
    }

    /** Starts with the installed on-device model for the language; never downloads a model by itself. */
    private fun chooseInstalledLanguage(requested: String) {
        val generation = ++sessionGeneration
        val sr = try {
            SpeechRecognizer.createOnDeviceSpeechRecognizer(appContext)
        } catch (e: RuntimeException) {
            AntennaLog.event("on-device recognizer init failed: ${e.message}")
            stopOnMain(clearText = true)
            return
        }
        recognizer = sr
        val query = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, requested)
        sr.checkRecognitionSupport(query, { mainHandler.post(it) }, object : RecognitionSupportCallback {
            override fun onSupportResult(support: RecognitionSupport) {
                if (!isCurrent(generation)) return
                val pick = TranscriberErrorPolicy.pickInstalled(requested, support.installedOnDeviceLanguages)
                AntennaLog.event("on-device speech requested=$requested using=${pick ?: "none"} installed=${support.installedOnDeviceLanguages} supported=${support.supportedOnDeviceLanguages.size} pending=${support.pendingOnDeviceLanguages}")
                if (pick == null) { stopOnMain(clearText = true); return }
                activeLanguage = pick
                startSessionOnMain(recreateRecognizer = false)
            }
            override fun onError(error: Int) {
                if (!isCurrent(generation)) return
                AntennaLog.event("on-device speech support check failed: error=$error; trying $requested")
                startSessionOnMain(recreateRecognizer = false)
            }
        })
    }

    fun release() {
        onMain {
            released = true
            stopOnMain(clearText = false)
        }
    }

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else mainHandler.post(block)
    }

    private fun stopOnMain(clearText: Boolean) {
        sessionGeneration++
        running = false
        cancelPendingRestart()
        pipeSession?.close()
        pipeSession = null
        destroyRecognizer()
        activePlayer = null
        activeLanguage = null
        requestedLanguage = null
        consecutiveErrors = 0
        captionBuffer.clear()
        if (clearText && lastEmittedText.isNotEmpty()) {
            lastEmittedText = ""
            onText("")
        } else {
            lastEmittedText = ""
        }
    }

    private fun cancelPendingRestart() {
        pendingRestart?.let(mainHandler::removeCallbacks)
        pendingRestart = null
    }

    private fun destroyRecognizer() {
        recognizer?.let { r ->
            try {
                r.setRecognitionListener(null)
                r.cancel()
                r.destroy()
            } catch (_: RuntimeException) {
            }
        }
        recognizer = null
    }

    private fun startSessionOnMain(recreateRecognizer: Boolean) {
        if (!running || released) return
        val tap = activePlayer?.audioTap ?: run {
            stopOnMain(clearText = true)
            return
        }
        val language = activeLanguage ?: return

        cancelPendingRestart()
        pipeSession?.close()
        pipeSession = null

        val generation = ++sessionGeneration

        if (recreateRecognizer || recognizer == null) {
            destroyRecognizer()
            // On-device recognition only; never use cloud/network speech recognition.
            recognizer = try {
                SpeechRecognizer.createOnDeviceSpeechRecognizer(appContext)
            } catch (e: RuntimeException) {
                AntennaLog.event("on-device recognizer init failed: ${e.message}")
                stopOnMain(clearText = true)
                return
            }
        }

        val pipe = try {
            ParcelFileDescriptor.createPipe()
        } catch (e: IOException) {
            AntennaLog.event("on-device transcription pipe failed: ${e.message}")
            stopOnMain(clearText = true)
            return
        }
        val session = PipeSession(tap, readPfd = pipe[0], writePfd = pipe[1])
        pipeSession = session
        session.start()

        val sr = recognizer ?: return
        sr.setRecognitionListener(listenerFor(generation))

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, appContext.packageName)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, session.readPfd)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, TileTranscriber.SAMPLE_RATE_HZ)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, TileTranscriber.CHANNEL_COUNT)
            // Decision: request a continuous segmented session tied to the PCM pipe so multi-sentence
            // live TV audio keeps streaming without dropping words between sentences; if a device
            // delivers onResults or onEndOfSegmentedSession instead, we restart cleanly.
            putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
        }

        try {
            sr.startListening(intent)
        } catch (e: SecurityException) {
            AntennaLog.event("on-device recognizer permission denied: ${e.message}")
            stopOnMain(clearText = true)
        } catch (e: RuntimeException) {
            AntennaLog.event("on-device recognizer start failed: ${e.message}")
            handleErrorOnMain(generation, TranscriberErrorPolicy.ERROR_CLIENT)
        }
    }

    private fun listenerFor(generation: Long): RecognitionListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}

        override fun onPartialResults(partialResults: Bundle?) {
            if (!isCurrent(generation)) return
            val text = firstText(partialResults) ?: return
            consecutiveErrors = 0
            emit(captionBuffer.onPartial(text))
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            if (!isCurrent(generation)) return
            val text = firstText(segmentResults) ?: return
            consecutiveErrors = 0
            emit(captionBuffer.onFinal(text))
        }

        override fun onEndOfSegmentedSession() {
            if (!isCurrent(generation)) return
            scheduleRestart(SEGMENT_RESTART_DELAY_MS, recreateRecognizer = false)
        }

        override fun onResults(results: Bundle?) {
            if (!isCurrent(generation)) return
            val text = firstText(results)
            if (text != null) {
                consecutiveErrors = 0
                emit(captionBuffer.onFinal(text))
            }
            scheduleRestart(SEGMENT_RESTART_DELAY_MS, recreateRecognizer = false)
        }

        override fun onError(error: Int) {
            handleErrorOnMain(generation, error)
        }
    }

    private fun handleErrorOnMain(generation: Long, error: Int) {
        if (!isCurrent(generation)) return
        when (TranscriberErrorPolicy.classify(error)) {
            TranscriberErrorAction.SILENCE_RESTART -> {
                scheduleRestart(SILENCE_RESTART_DELAY_MS, recreateRecognizer = false)
            }
            TranscriberErrorAction.RECOVERABLE_RESTART -> {
                consecutiveErrors++
                if (consecutiveErrors > MAX_CONSECUTIVE_ERRORS) {
                    AntennaLog.event("on-device transcription stopped after repeated errors: last=$error lang=$activeLanguage")
                    stopOnMain(clearText = true)
                    return
                }
                val shift = (consecutiveErrors - 1).coerceAtMost(4)
                val backoff = (INITIAL_ERROR_BACKOFF_MS shl shift).coerceAtMost(MAX_ERROR_BACKOFF_MS)
                scheduleRestart(backoff, recreateRecognizer = true)
            }
            TranscriberErrorAction.STOP -> {
                AntennaLog.event("on-device transcription unavailable: error=$error lang=$activeLanguage")
                stopOnMain(clearText = true)
            }
        }
    }

    private fun scheduleRestart(delayMs: Long, recreateRecognizer: Boolean) {
        if (!running || released) return
        val expectedGen = ++sessionGeneration
        cancelPendingRestart()
        try {
            recognizer?.cancel()
        } catch (_: RuntimeException) {
        }
        pipeSession?.close()
        pipeSession = null
        val runnable = Runnable {
            pendingRestart = null
            if (!running || released || sessionGeneration != expectedGen) return@Runnable
            startSessionOnMain(recreateRecognizer)
        }
        pendingRestart = runnable
        mainHandler.postDelayed(runnable, delayMs)
    }

    private fun isCurrent(generation: Long): Boolean =
        running && !released && generation == sessionGeneration

    private fun firstText(bundle: Bundle?): String? =
        bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            ?.firstOrNull { it.isNotBlank() }

    private fun emit(text: String) {
        if (text != lastEmittedText) {
            lastEmittedText = text
            onText(text)
        }
    }
}
