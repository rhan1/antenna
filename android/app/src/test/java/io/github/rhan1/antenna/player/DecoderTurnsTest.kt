package io.github.rhan1.antenna.player

import androidx.media3.common.util.ThrowingRunnable
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.mediacodec.MediaCodecAdapter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.reflect.Proxy
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

@androidx.annotation.OptIn(UnstableApi::class)
class DecoderTurnsTest {
    private val inside = AtomicInteger()
    private val most = AtomicInteger()
    private val calls = Collections.synchronizedList(mutableListOf<String>())

    private fun codec(): MediaCodecAdapter = Proxy.newProxyInstance(javaClass.classLoader, arrayOf(MediaCodecAdapter::class.java)) { _, method, _ ->
        calls += method.name
        most.accumulateAndGet(inside.incrementAndGet(), ::maxOf)
        Thread.sleep(3)
        inside.decrementAndGet()
        if (method.returnType == Boolean::class.javaPrimitiveType) true else null
    } as MediaCodecAdapter

    @Test fun everyTileTakesTurnsWithOrWithoutOnDeviceSpeech() {
        val context = TestApplication(java.io.File("build"))
        fun turns(tile: Boolean, tap: TileAudioTap?): Boolean {
            val factory = tileOrPlainRenderers(context, tile, tap)
            val get = generateSequence<Class<*>>(factory.javaClass) { it.superclass }
                .firstNotNullOf { c -> c.declaredMethods.firstOrNull { it.name == "getCodecAdapterFactory" } }.apply { isAccessible = true }
            return get.invoke(factory) is DecoderTurns
        }
        assertTrue(turns(tile = true, tap = TileAudioTap()))
        assertTrue("a tablet without on-device speech locks up", turns(tile = true, tap = null))
        assertEquals(false, turns(tile = false, tap = null))
    }

    @Test fun sixteenTilesEmptyAndCloseTheirDecodersOneAtATime() {
        val turn = Any()
        val go = CountDownLatch(1)
        val tiles = List(16) { TurnTakingAdapter(codec(), turn) }
        val threads = tiles.map { tile -> thread { go.await(); tile.flush(); tile.release() } }
        go.countDown()
        threads.forEach { it.join(5_000) }
        assertEquals(16, calls.count { it == "flush" })
        assertEquals(16, calls.count { it == "release" })
        assertEquals(1, most.get())
    }

    @Test fun theLibrarysOptionalCallsStillReachTheDecoder() {
        val tile = TurnTakingAdapter(codec(), Any())
        assertTrue(tile.registerOnBufferAvailableListener(object : MediaCodecAdapter.OnBufferAvailableListener {}))
        tile.useBuffer(ThrowingRunnable<Exception> { })
        assertEquals(listOf("registerOnBufferAvailableListener", "useBuffer"), calls.toList())
    }
}
