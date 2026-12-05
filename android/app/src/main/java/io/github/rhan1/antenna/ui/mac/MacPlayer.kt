package io.github.rhan1.antenna.ui.mac

import android.graphics.Color as AndroidColor
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.CloseFullscreen
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.SubcomposeLayout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.foundation.Canvas
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.PlaybackStatus
import kotlinx.coroutines.delay
import kotlin.math.abs

/** The Mac player surface: video, the hover bar (shown on tap here), the bottom-right mute button. */
@androidx.annotation.OptIn(UnstableApi::class)
@Composable
internal fun MacPlayer(
    spec: MacSpec, player: AntennaPlayer, current: Channel?, nowNextText: String?, barChannels: List<Channel>,
    isFavorite: Boolean, fullScreen: Boolean, docked: Boolean,
    onPlay: (Channel) -> Unit, onGuide: () -> Unit, onToggleFavorite: () -> Unit, onToggleFullScreen: () -> Unit,
    onToggleMute: () -> Unit, onPrevious: () -> Unit, onNext: () -> Unit, modifier: Modifier = Modifier,
    barInitiallyVisible: Boolean = !docked,
) {
    val state by player.state.collectAsState()
    var barVisible by remember { mutableStateOf(barInitiallyVisible) }
    var barVersion by remember { mutableIntStateOf(0) }
    val threshold = with(LocalDensity.current) { 80.dp.toPx() }
    val swipes = fullScreen || spec.swipeHint
    LaunchedEffect(barVisible, barVersion) { if (barVisible) { delay(6000); barVisible = false } }
    Box(modifier.background(Color.Black).semantics { contentDescription = "Live picture" }) {
        AndroidView(factory = { context -> PlayerView(context).apply { this.player = player.exoPlayer; useController = false; resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT; setBackgroundColor(AndroidColor.BLACK) } },
            update = { it.player = player.exoPlayer; it.keepScreenOn = state.status == PlaybackStatus.Playing || state.status == PlaybackStatus.Loading || state.status is PlaybackStatus.Connecting },
            modifier = Modifier.fillMaxSize())
        Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { barVisible = !barVisible; barVersion++ } }.pointerInput(swipes, threshold, onNext, onPrevious) {
            if (swipes) {
                var distance = 0f
                detectVerticalDragGestures(onDragStart = { distance = 0f }, onVerticalDrag = { _, amount -> distance += amount },
                    onDragEnd = { if (abs(distance) >= threshold) { if (distance < 0) onNext() else onPrevious() } })
            }
        })
        when (val status = state.status) {
            PlaybackStatus.Loading -> CircularProgressIndicator(Modifier.align(Alignment.Center), color = MacColors.teal)
            is PlaybackStatus.Connecting -> Text("Connecting via ${status.countryName}…", Modifier.align(Alignment.Center), color = Color.White, fontSize = spec.t(12f))
            is PlaybackStatus.Unavailable -> Text("Channel unavailable", Modifier.align(Alignment.Center), color = Color.White.copy(alpha = .9f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
            else -> Unit
        }
        val barScale = if (fullScreen) spec.fullScreenBarScale else spec.scale
        if (barVisible) {
            val height = if (fullScreen) (28f * barScale).dp else maxOf(26f * barScale, 0f).dp.coerceAtLeast(if (spec.minTarget > 0.dp) spec.minTarget else 26.dp)
            val barModifier = if (spec.apple) Modifier.padding((10f * barScale).dp).fillMaxWidth().height(height + (8f * barScale).dp)
                .clip(androidx.compose.foundation.shape.RoundedCornerShape((14f * barScale).dp))
                .border(0.5.dp, AppleColors.glassStroke, androidx.compose.foundation.shape.RoundedCornerShape((14f * barScale).dp))
            else Modifier.fillMaxWidth().height(height)
            MacHoverBar(spec, barScale, current, nowNextText, barChannels, isFavorite, fullScreen, onPlay, onGuide, onToggleFavorite, onToggleFullScreen,
                barModifier.align(Alignment.TopCenter))
        }
        if (barVisible || state.muted) {
            val side = (26f * barScale).dp.coerceAtLeast(if (spec.minTarget > 0.dp) spec.minTarget else 0.dp)
            Box(Modifier.align(Alignment.BottomEnd).padding((10f * barScale).dp).size(side).clip(CircleShape).background(MacColors.bar)
                .clickable(onClick = onToggleMute), contentAlignment = Alignment.Center) {
                Icon(if (state.muted) Icons.AutoMirrored.Filled.VolumeOff else Icons.AutoMirrored.Filled.VolumeUp, if (state.muted) "Unmute" else "Mute",
                    tint = Color.White, modifier = Modifier.size((14f * barScale).dp))
            }
        }
        if (spec.swipeHint && barVisible) {
            Row(Modifier.align(Alignment.BottomStart).padding(10.dp).clip(CircleShape).background(MacColors.bar).padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(Icons.Filled.SwapVert, null, tint = Color.White, modifier = Modifier.size(18.dp))
                Text("Swipe up or down to change channel", color = Color.White, fontSize = spec.t(11f))
            }
        }
    }
}

/** The Mac hover bar: channel name, Now/Next, recent-channel pills, Guide, star, bat, Cast, full screen. */
@Composable
internal fun MacHoverBar(
    spec: MacSpec, s: Float, current: Channel?, nowNextText: String?, channels: List<Channel>, isFavorite: Boolean, fullScreen: Boolean,
    onPlay: (Channel) -> Unit, onGuide: () -> Unit, onToggleFavorite: () -> Unit, onToggleFullScreen: () -> Unit, modifier: Modifier,
) {
    val type = spec.typeDelta
    fun ts(points: Float) = (points * s + type).let { androidx.compose.ui.unit.TextUnit(it, androidx.compose.ui.unit.TextUnitType.Sp) }
    val target = spec.minTarget
    val labels = remember(channels) { pillLabels(channels.map { it.name }) }
    Row(modifier.background(if (spec.apple) Color(0xB31C1C1E) else MacColors.bar).padding(horizontal = (10f * s).dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy((8f * s).dp)) {
        Text(current?.name.orEmpty(), color = Color.White, fontSize = ts(12f), fontWeight = FontWeight.SemiBold, maxLines = 1)
        if (nowNextText != null) Text(nowNextText, Modifier.widthIn(min = (150f * s).dp).weight(1f), color = Color.White.copy(alpha = .75f),
            fontSize = ts(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        Row(Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy((8f * s).dp, Alignment.End), verticalAlignment = Alignment.CenterVertically) {
        // Whole trailing pills drop when they do not fit, as on the Mac.
        FittingPills(channels.zip(labels), Modifier.weight(1f, fill = false)) { (channel, label) ->
            Box(Modifier.heightIn(min = target).clickable { onPlay(channel) }, contentAlignment = Alignment.Center) {
                Text(label, Modifier.clip(if (spec.apple) androidx.compose.foundation.shape.RoundedCornerShape((6f * s).dp) else CircleShape)
                    .background(if (spec.apple) AppleColors.fillStrong else Color.White.copy(alpha = .14f)).padding(horizontal = (7f * s).dp, vertical = (if (spec.apple) 4f else 2f * s).dp),
                    color = Color.White, fontSize = ts(10.5f), fontWeight = FontWeight.Medium, maxLines = 1)
            }
        }
        Box(Modifier.heightIn(min = target).clickable(onClick = onGuide), contentAlignment = Alignment.Center) {
            Text("Guide", Modifier.then(if (spec.apple) Modifier.clip(androidx.compose.foundation.shape.RoundedCornerShape((6f * s).dp)).background(MacColors.teal)
                else Modifier.border(1.dp, Color.White.copy(alpha = .5f), CircleShape)).padding(horizontal = (8f * s).dp, vertical = (if (spec.apple) 4f else 2f * s).dp),
                color = Color.White, fontSize = ts(10.5f), fontWeight = FontWeight.SemiBold)
        }
        BarIcon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder, if (isFavorite) "Remove from Favorites" else "Add to Favorites",
            if (isFavorite) MacColors.teal else Color.White, s, target, onToggleFavorite)
        Box(Modifier.sizeIn(minWidth = maxOf((24f * s).dp, target), minHeight = maxOf((22f * s).dp, target)).clickable { }
            .semantics { contentDescription = "Batman Mode" }, contentAlignment = Alignment.Center) {
            BatGlyph(Modifier.size(width = (22f * s).dp, height = (10f * s).dp), Color.White)
        }
        BarIcon(Icons.Filled.Cast, "Cast", Color.White, s, target) { }
        BarIcon(if (fullScreen) Icons.Filled.CloseFullscreen else Icons.Filled.OpenInFull, if (fullScreen) "Exit full screen" else "Full screen",
            Color.White, s, target, onToggleFullScreen)
        }
    }
}

@Composable
private fun BarIcon(icon: ImageVector, label: String, tint: Color, s: Float, target: androidx.compose.ui.unit.Dp, onClick: () -> Unit) {
    Box(Modifier.sizeIn(minWidth = maxOf((24f * s).dp, target), minHeight = maxOf((22f * s).dp, target)).clickable(onClick = onClick),
        contentAlignment = Alignment.Center) {
        Icon(icon, label, tint = tint, modifier = Modifier.size((14f * s).dp))
    }
}

/** Lays out as many leading items as fit; never a partial item. */
@Composable
private fun <T> FittingPills(items: List<T>, modifier: Modifier, content: @Composable (T) -> Unit) {
    SubcomposeLayout(modifier) { constraints ->
        val gap = 4.dp.roundToPx()
        val placeables = subcompose("pills") { items.forEach { content(it) } }.map { it.measure(Constraints()) }
        var used = 0
        val shown = placeables.takeWhile { p -> val next = used + (if (used > 0) gap else 0) + p.width; (next <= constraints.maxWidth).also { if (it) used = next } }
        val height = (shown.maxOfOrNull { it.height } ?: 0).coerceAtMost(constraints.maxHeight)
        layout(used, height) {
            var x = 0
            shown.forEach { it.placeRelative(x, (height - it.height) / 2); x += it.width + gap }
        }
    }
}

/** The Mac's original bat silhouette (BatShape, 2.2 : 1). */
@Composable
internal fun BatGlyph(modifier: Modifier, color: Color) {
    Canvas(modifier) {
        val w = minOf(size.width, size.height * 2.2f)
        val h = w / 2.2f
        val x0 = (size.width - w) / 2
        val y0 = (size.height - h) / 2
        fun p(x: Float, y: Float) = Offset(x0 + x * w, y0 + y * h)
        val path = Path().apply {
            fun m(a: Offset) = moveTo(a.x, a.y)
            fun l(a: Offset) = lineTo(a.x, a.y)
            fun c(to: Offset, c1: Offset, c2: Offset) = cubicTo(c1.x, c1.y, c2.x, c2.y, to.x, to.y)
            fun q(to: Offset, c1: Offset) = quadraticTo(c1.x, c1.y, to.x, to.y)
            m(p(.5f, .18f)); l(p(.455f, .03f)); l(p(.44f, .25f))
            c(p(0f, .30f), p(.31f, .08f), p(.12f, .08f))
            c(p(.16f, .84f), p(.025f, .48f), p(.08f, .72f))
            q(p(.28f, .85f), p(.21f, .63f))
            q(p(.39f, .89f), p(.33f, .68f))
            q(p(.45f, .77f), p(.42f, .67f))
            c(p(.55f, .77f), p(.46f, 1.08f), p(.54f, 1.08f))
            q(p(.61f, .89f), p(.58f, .67f))
            q(p(.72f, .85f), p(.67f, .68f))
            q(p(.84f, .84f), p(.79f, .63f))
            c(p(1f, .30f), p(.92f, .72f), p(.975f, .48f))
            c(p(.56f, .25f), p(.88f, .08f), p(.69f, .08f))
            l(p(.545f, .03f)); l(p(.5f, .18f)); close()
        }
        drawPath(path, color)
    }
}

/** Port of the Mac's AppModel.pillLabels: drop the words every name shares at the front. */
internal fun pillLabels(names: List<String>): List<String> {
    val words = names.map { it.split(" ") }
    if (names.size <= 1) return names
    val first = words.first()
    var common = 0
    while (common < first.size && words.all { it.size > common && it[common] == first[common] }) common++
    return words.mapIndexed { i, w -> w.drop(common).joinToString(" ").ifEmpty { names[i] } }
}

/** Port of the Mac's RecentChannels.barItems (favorites fill a short history up to three). */
internal fun barItems(recents: List<String>, favorites: List<String>, current: String?, limit: Int = 30): List<String> {
    val items = recents.distinct().filter { it != current }.toMutableList()
    if (items.size < 3) {
        val seen = items.toMutableSet()
        for (id in favorites) {
            if (id == current || !seen.add(id)) continue
            items.add(id)
            if (items.size == 3) break
        }
    }
    return items.take(limit)
}
