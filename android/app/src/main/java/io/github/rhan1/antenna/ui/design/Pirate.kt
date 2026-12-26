package io.github.rhan1.antenna.ui.design

import android.content.Context
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Typeface
import android.provider.Settings.Global
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.core.content.res.ResourcesCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import io.github.rhan1.antenna.R
import io.github.rhan1.antenna.core.StartScreenProgress
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlin.math.ceil
import kotlin.math.min

/**
 * One part of the piraTza Systems pictures in assets/pirate, the Mac's own files: where it stands, in pixels from the top
 * left, and its picture, or its twelve frames below one another when it moves.
 */
internal class PirateArt(private val sheet: ImageBitmap, val x: Int, val y: Int, val width: Int, val height: Int) {
    private val frames = sheet.height / height
    fun DrawScope.draw(frame: Int, atX: Int = x) = drawImage(sheet, IntOffset(0, (if (frames > 1) frame % frames else 0) * height), IntSize(width, height),
        IntOffset(atX, y), IntSize(width, height), filterQuality = FilterQuality.Medium)

    companion object {
        /** The frame of the still picture: flag up, eyes glowing. */
        const val STILL = 2
        val START = listOf("loading", "loading-flag", "loading-eyes", "loading-card")
        val SETTINGS = listOf("settings", "settings-flag", "settings-eyes", "settings-sea", "settings-more-sea")

        suspend fun load(context: Context, names: List<String>): List<PirateArt>? = withContext(Dispatchers.Default) {
            runCatching {
                val places = Json.decodeFromString<Map<String, List<Int>>>(context.assets.open("pirate/places.json").bufferedReader().use { it.readText() })
                coroutineScope {
                    names.map { name -> async {
                        val sheet = context.assets.open("pirate/$name.webp").use { checkNotNull(BitmapFactory.decodeStream(it)) }
                        val p = places[name] ?: listOf(0, 0, sheet.width, sheet.height)
                        PirateArt(sheet.asImageBitmap(), p[0], p[1], p[2], p[3])
                    } }.awaitAll()
                }
            }.getOrNull()
        }
    }
}

/** Eight frames a second while the app is on screen; one still picture when animations are turned off on the device. */
@Composable
private fun pirateFrame(): IntState {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val frame = remember { mutableIntStateOf(PirateArt.STILL) }
    LaunchedEffect(owner) {
        owner.repeatOnLifecycle(Lifecycle.State.STARTED) {
            if (motionOff(context)) { frame.intValue = PirateArt.STILL; return@repeatOnLifecycle }
            while (true) { delay(125); frame.intValue = (frame.intValue + 1) % 12 }
        }
    }
    return frame
}

private fun motionOff(context: Context) = Global.getFloat(context.contentResolver, Global.ANIMATOR_DURATION_SCALE, 1f) == 0f

private const val CHARACTER = 29 * .602f
private const val CELLS = 74
/** The card's five lines: how many characters each has. */
private val LINES = listOf(20, 28, 33, 28, 28)

/** The pirate over everything while the first channel loads; gone for good after that. */
@Composable
internal fun PirateStartScreen(progress: StartScreenProgress, channel: String?, onShown: () -> Unit, onSkip: () -> Unit) {
    var present by remember { mutableStateOf(!progress.ended) }
    if (!present) return
    val context = LocalContext.current
    // The picture first; flag, eyes and card follow.
    val art by produceState(emptyList<PirateArt>()) {
        value = PirateArt.load(context, PirateArt.START.take(1)).orEmpty()
        value += PirateArt.load(context, PirateArt.START.drop(1)).orEmpty()
    }
    val bar = remember { Animatable(0f) }
    val alpha = remember { Animatable(1f) }
    val frame = pirateFrame()
    val still = remember { motionOff(context) }
    LaunchedEffect(progress.fraction) {
        // Runs to the step reached, a quarter of the bar in a quarter of a second, never beyond.
        if (still) bar.snapTo(progress.fraction) else bar.animateTo(progress.fraction, tween(((progress.fraction - bar.value) * 1000).toInt().coerceAtLeast(0), easing = LinearEasing))
    }
    LaunchedEffect(progress.ended) {
        if (!progress.ended) return@LaunchedEffect
        if (progress.step == StartScreenProgress.Step.PICTURE && !still) alpha.animateTo(0f, tween(250))
        present = false
    }
    LaunchedEffect(art.isNotEmpty()) { if (art.isNotEmpty()) onShown() }
    val letters = remember { nameLetters(context) }
    val lines = remember { Paint().apply { color = 0x33000000; xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_ATOP) } }
    val skip by rememberUpdatedState(onSkip)
    Canvas(Modifier.fillMaxSize().testTag("pirate-start").graphicsLayer { this.alpha = alpha.value }
        // The guide below cannot be seen yet, so a tap only skips.
        .pointerInput(Unit) { awaitEachGesture { awaitFirstDown().consume(); skip() } }) {
        drawRect(Color(0xFF080502))
        val parts = art
        if (parts.isEmpty()) return@Canvas
        val k = min(size.width / 1920f, size.height / 1080f)
        withTransform({ translate((size.width - 1920 * k) / 2, (size.height - 1080 * k) / 2); scale(k, k, Offset.Zero) }) {
            for (part in parts.take(3)) with(part) { draw(frame.intValue) }
            val card = parts.getOrNull(3) ?: return@withTransform
            fun reveal(x: Float, y: Float, width: Float, height: Float) = clipRect(x, y, x + width, y + height) { with(card) { draw(0) } }
            var left = (min(.99f, bar.value * .72f) * 1.9f * 190).toInt()
            if (left >= LINES.sum()) { reveal(936f, 670f, 940f, 262f); left = 0 } // written: the whole card with all its light
            LINES.forEachIndexed { i, count ->
                if (left > 0) reveal(948f, 701f + i * 44, 24 + min(left, count) * CHARACTER + if (left >= count) 24 else 0, 44f)
                left -= count
            }
            val on = (CELLS * bar.value).toInt()
            if (on > 0) reveal(936f, 936f, 24f + on * 12 + if (on == CELLS) 24 else 0, 72f)
            if (channel != null) drawContext.canvas.nativeCanvas.let { c ->
                val text = "TUNING IN: $channel"
                val room = ((1896 - 960) / CHARACTER).toInt()
                val layer = c.saveLayer(936f, 1000f, 1920f, 1080f, null)
                c.drawText(if (text.length > room) text.take(room - 1) + "…" else text, 960f, 1048f, letters)
                for (y in 1000 until 1080 step 4) c.drawRect(936f, y + 3f, 1920f, y + 4f, lines)
                c.restoreToCount(layer)
            }
        }
    }
}

/** The channel's name in the card's letters and light. */
private fun nameLetters(context: Context) = Paint(Paint.ANTI_ALIAS_FLAG).apply {
    typeface = runCatching { ResourcesCompat.getFont(context, R.font.dejavu_sans_mono_bold) }.getOrNull() ?: Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
    textSize = 29f
    color = 0xFFFFDB78.toInt()
    setShadowLayer(14f, 0f, 0f, 0x66FFDB78)
}

/** Skull and ship on moving waves at the end of the Settings page, right on the page's own background. */
@Composable
internal fun PirateSea(modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val art by produceState<List<PirateArt>?>(null) { value = PirateArt.load(context, PirateArt.SETTINGS) }
    val frame = pirateFrame()
    BoxWithConstraints(modifier.fillMaxWidth().testTag("pirate-sea")) {
        val k = min(1f, maxWidth / 980.dp)
        Canvas(Modifier.fillMaxWidth().height(208.dp * k)) {
            val parts = art ?: return@Canvas
            // The files are drawn at two pixels a point, with 72 points of light above the drawing.
            val scale = density * k / 2
            val left = ((size.width - 1960 * scale) / 2).coerceAtLeast(0f)
            withTransform({ translate(left, -144 * scale); scale(scale, scale, Offset.Zero) }) {
                for (part in parts.take(4)) with(part) { draw(frame.intValue) }
                // The waves repeat every 160 pixels, so they run on to both edges of the page.
                val more = parts[4]
                val beside = ceil(left / scale / 160).toInt()
                if (left > 0) for (i in 0..beside) with(more) {
                    draw(frame.intValue, -160 * (i + 1))
                    clipRect(1960f, 0f, 1960f + left / scale, 662f) { draw(frame.intValue, 1920 + 160 * i) }
                }
            }
        }
    }
}
