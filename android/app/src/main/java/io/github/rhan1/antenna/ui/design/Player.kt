package io.github.rhan1.antenna.ui.design

import android.graphics.Color as AndroidColor
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CloseFullscreen
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.Player as MediaPlayer
import androidx.media3.common.VideoSize
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.github.rhan1.antenna.core.HoverBarSpace
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.player.AntennaPlayer
import io.github.rhan1.antenna.player.PlaybackPolicy
import io.github.rhan1.antenna.player.PlaybackStatus
import kotlinx.coroutines.delay
import kotlin.math.abs

/** The player surface and the Mac's floating controls, revealed by a tap. */
@androidx.annotation.OptIn(UnstableApi::class)
@Composable
internal fun Player(
    spec: Spec, player: AntennaPlayer, current: Channel?, nowNextText: String?, barChannels: List<Channel>,
    isFavorite: Boolean, fullScreen: Boolean, docked: Boolean,
    onPlay: (Channel) -> Unit, onGuide: () -> Unit, onToggleFavorite: () -> Unit, onToggleFullScreen: () -> Unit,
    onToggleMute: () -> Unit, onPrevious: () -> Unit, onNext: () -> Unit, modifier: Modifier = Modifier,
    showSwipeHint: Boolean = false,
    onBatman: () -> Unit = {},
    showReload: Boolean = false, onReload: () -> Unit = {}, showLoading: Boolean = false,
    pinnedChannels: List<Channel> = emptyList(), isPinned: Boolean = false, onTogglePin: (String) -> Unit = {},
) {
    val state by player.state.collectAsState()
    val statusName = playbackStatusName(state.status)
    var videoSize by remember(player) { mutableStateOf(player.exoPlayer.videoSize) }
    DisposableEffect(player) {
        val listener = object : MediaPlayer.Listener {
            override fun onVideoSizeChanged(size: VideoSize) { videoSize = size }
        }
        player.exoPlayer.addListener(listener)
        onDispose { player.exoPlayer.removeListener(listener) }
    }
    val videoAspectRatio = if (videoSize.width > 0 && videoSize.height > 0) {
        videoSize.width * videoSize.pixelWidthHeightRatio / videoSize.height
    } else 16f / 9f
    var barVisible by remember { mutableStateOf(!docked) }
    var barVersion by remember { mutableIntStateOf(0) }
    val threshold = with(LocalDensity.current) { 80.dp.toPx() }
    LaunchedEffect(barVisible, barVersion) { if (barVisible) { delay(6000); barVisible = false } }
    val interact: (() -> Unit) -> Unit = { action -> barVisible = true; barVersion++; action() }
    Box(modifier.background(Color.Black).testTag("player-status").semantics { text = AnnotatedString(statusName) }) {
        // Fit the native surface in the edge-to-edge viewport and center both letterbox bands.
        AndroidView(factory = { context ->
            PlayerView(context).apply {
                this.player = player.exoPlayer
                useController = false
                resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                setBackgroundColor(AndroidColor.BLACK)
            }
        }, update = {
            it.player = player.exoPlayer
            it.keepScreenOn = state.status == PlaybackStatus.Playing || state.status == PlaybackStatus.Loading || state.status is PlaybackStatus.Connecting
        }, onRelease = { it.player = null }, modifier = if (fullScreen) Modifier.align(Alignment.Center).aspectRatio(videoAspectRatio)
            else Modifier.fillMaxSize())
        Box(Modifier.fillMaxSize().pointerInput(Unit) {
            detectTapGestures { barVisible = !barVisible; barVersion++ }
        }.pointerInput(fullScreen, threshold, onNext, onPrevious) {
            if (fullScreen) {
                var distance = 0f
                detectVerticalDragGestures(onDragStart = { distance = 0f },
                    onVerticalDrag = { change, amount -> change.consume(); distance += amount },
                    onDragCancel = { distance = 0f },
                    onDragEnd = { if (abs(distance) >= threshold) { if (distance < 0) onNext() else onPrevious() } })
            }
        })
        // The view model looks once a second: a picture that has just arrived wins over its "still loading".
        val loading = showLoading && (state.status == PlaybackStatus.Loading || state.status is PlaybackStatus.Connecting)
        val overlay = showReload || loading
        if (!loading) when (val status = state.status) {
            PlaybackStatus.Loading -> CircularProgressIndicator(Modifier.align(Alignment.Center), color = AntennaColors.teal)
            is PlaybackStatus.Connecting -> Text("Connecting via ${status.countryName}…", Modifier.align(Alignment.Center), color = Color.White, fontSize = spec.t(12f))
            else -> Unit
        }
        // The one dead-feed overlay (Mac: a caption and a centered Reload button), visible without touching.
        if (overlay) {
            val scale = if (fullScreen) 1.5f else 1f
            val failure = state.status as? PlaybackStatus.Unavailable
            Column(Modifier.align(Alignment.Center).background(Color.Black.copy(alpha = .56f), RoundedCornerShape(10.dp)).padding(12.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp * scale)) {
                if (loading) CircularProgressIndicator(color = AntennaColors.teal)
                Text(if (loading) "Loading…" else if (failure != null) "Channel unavailable" else "Stream stopped",
                    color = Color.White, fontSize = spec.t(12f * scale), fontWeight = FontWeight.Medium)
                if (failure?.message == PlaybackPolicy.REGION) Text(PlaybackPolicy.REGION, color = Color.White.copy(alpha = .75f), fontSize = spec.t(11f * scale))
                Box(Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                    .testTag("reload-button").semantics { contentDescription = "Reload channel" }
                    .clickable(onClick = onReload), contentAlignment = Alignment.Center) {
                    Row(Modifier.height(BAR_CONTROL_HEIGHT * scale).nativeSurface().padding(horizontal = 10.dp * scale),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp * scale)) {
                        Icon(Icons.Filled.Refresh, null, tint = Color.White, modifier = Modifier.size(18.dp * scale))
                        Text("Reload", color = Color.White, fontSize = spec.t(12f * scale))
                    }
                }
            }
        }
        if (barVisible) HoverBar(spec, current, nowNextText, barChannels, isFavorite, fullScreen,
            onPlay = { channel -> interact { onPlay(channel) } }, onGuide = { interact(onGuide) },
            onToggleFavorite = { interact(onToggleFavorite) }, onToggleFullScreen = { interact(onToggleFullScreen) },
            onBatman = onBatman, pinned = pinnedChannels, isPinned = isPinned,
            onTogglePin = { id -> interact { onTogglePin(id) } }, onTouch = { interact {} },
            modifier = Modifier.align(Alignment.TopCenter).padding(10.dp).fillMaxWidth().height(56.dp)
                .clip(RoundedCornerShape(14.dp)).border(.5.dp, AntennaColors.glassStroke, RoundedCornerShape(14.dp)))
        if (barVisible || state.muted) {
            BarIcon(if (state.muted) Icons.AutoMirrored.Filled.VolumeOff else Icons.AutoMirrored.Filled.VolumeUp,
                if (state.muted) "Unmute" else "Mute", Color.White, { interact(onToggleMute) },
                Modifier.align(Alignment.BottomEnd)
                    .then(if (fullScreen) Modifier.windowInsetsPadding(WindowInsets.safeDrawing) else Modifier)
                    .padding(10.dp))
        }
        if (state.status != PlaybackStatus.Playing && !overlay) {
            Text(statusName, Modifier.align(Alignment.BottomStart).padding(10.dp)
                .clip(RoundedCornerShape(8.dp)).background(AntennaColors.material).padding(6.dp),
                color = AntennaColors.secondaryLabel, fontSize = spec.t(9f))
        }
        if (showSwipeHint && fullScreen) Text("Swipe up or down to change channel",
            Modifier.align(Alignment.BottomStart).padding(start = 10.dp, bottom = 48.dp)
                .clip(RoundedCornerShape(10.dp)).background(AntennaColors.material).padding(horizontal = 12.dp, vertical = 8.dp),
            color = Color.White, fontSize = spec.t(11f))
    }
}

@Composable
internal fun HoverBar(
    spec: Spec, current: Channel?, nowNextText: String?, channels: List<Channel>, isFavorite: Boolean, fullScreen: Boolean,
    onPlay: (Channel) -> Unit, onGuide: () -> Unit, onToggleFavorite: () -> Unit, onToggleFullScreen: () -> Unit, modifier: Modifier, onBatman: () -> Unit = {},
    pinned: List<Channel> = emptyList(), isPinned: Boolean = false, onTogglePin: (String) -> Unit = {}, onTouch: () -> Unit = {},
) {
    val all = pinned + channels
    Row(modifier.background(AntennaColors.material).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(current?.name.orEmpty(), Modifier.widthIn(max = if (fullScreen) 240.dp else 90.dp),
            color = Color.White, fontSize = spec.t(12f), fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        HoverMiddle(spec, all.map { it to it.name }, pinned.size, nowNextText, fullScreen, onPlay, onTogglePin, onTouch, Modifier.weight(1f))
        if (fullScreen) NativeButton(spec, "Guide", false, surfaceHeight = BAR_CONTROL_HEIGHT, onClick = onGuide)
        BarIcon(contentDescription = "Batman mode", onClick = onBatman, modifier = Modifier.testTag("bat-button-bar")) {
            BatSymbol(Modifier.size(spec.d(16f)))
        }
        BarIcon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder,
            if (isFavorite) "Remove from Favorites" else "Add to Favorites",
            if (isFavorite) AntennaColors.teal else Color.White, onToggleFavorite)
        if (current != null) BarIcon(if (isPinned) Icons.Filled.PushPin else Icons.Outlined.PushPin,
            if (isPinned) "Unpin from Bar" else "Pin to Bar",
            if (isPinned) AntennaColors.teal else Color.White, { onTogglePin(current.id) }, Modifier.testTag("pin-button"))
        BarIcon(if (fullScreen) Icons.Filled.CloseFullscreen else Icons.Filled.OpenInFull,
            if (fullScreen) "Exit full screen" else "Full screen", Color.White, onToggleFullScreen)
    }
}

@Composable
private fun RecentPill(spec: Spec, label: String, onClick: () -> Unit) {
    Box(Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Box(Modifier.height(BAR_CONTROL_HEIGHT).nativeSurface(strong = true).padding(horizontal = 7.dp), contentAlignment = Alignment.Center) {
            Text(label, color = Color.White, fontSize = spec.t(10.5f), fontWeight = FontWeight.Medium, maxLines = 1)
        }
    }
}

/** A pinned channel: the recent pill with a small teal pin before the name. Long-press offers Unpin. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PinnedPill(spec: Spec, channel: Channel, label: String, onClick: () -> Unit, onUnpin: () -> Unit, onTouch: () -> Unit) {
    var menu by remember(channel.id) { mutableStateOf(false) }
    Box(Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).testTag("pinned-pill-${channel.id}")
        .combinedClickable(onLongClickLabel = "Unpin", onLongClick = { onTouch(); menu = true }, onClick = onClick),
        contentAlignment = Alignment.Center) {
        Row(Modifier.height(BAR_CONTROL_HEIGHT).nativeSurface(strong = true).padding(horizontal = 7.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            Icon(Icons.Filled.PushPin, null, tint = AntennaColors.teal, modifier = Modifier.size(12.dp))
            Text(label, color = Color.White, fontSize = spec.t(10.5f), fontWeight = FontWeight.Medium, maxLines = 1)
        }
        DropdownMenu(menu, { menu = false }, containerColor = AntennaColors.secondaryBackground) {
            DropdownMenuItem(modifier = Modifier.heightIn(min = 48.dp).testTag("unpin"),
                text = { Text("Unpin", fontSize = spec.t(13f), color = Color.White) },
                onClick = { menu = false; onUnpin() })
        }
    }
}

@Composable
private fun BarIcon(icon: ImageVector, label: String, tint: Color, onClick: () -> Unit, modifier: Modifier = Modifier) {
    BarIcon(contentDescription = label, onClick = onClick, modifier = modifier) {
        Icon(icon, null, tint = tint, modifier = Modifier.size(18.dp))
    }
}

@Composable
private fun BarIcon(contentDescription: String, onClick: () -> Unit, modifier: Modifier = Modifier, icon: @Composable () -> Unit) {
    // A square chip the pills' height; the 48 dp touch target is invisible padding around it.
    Box(
        modifier
            .size(48.dp)
            .semantics { this.contentDescription = contentDescription }
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(BAR_CONTROL_HEIGHT).nativeSurface(), contentAlignment = Alignment.Center) {
            icon()
        }
    }
}

/** The visible height of every control on the player's bar (pills, Guide, icon chips, mute): one size, one center line. */
private val BAR_CONTROL_HEIGHT = 32.dp

/** Pinned pills (the first `pinnedCount` items), then recents. Measures whole pills and the ideal text width, then applies the Mac allocation plan. */
@Composable
private fun HoverMiddle(spec: Spec, items: List<Pair<Channel, String>>, pinnedCount: Int, text: String?, fullScreen: Boolean,
                        onPlay: (Channel) -> Unit, onUnpin: (String) -> Unit, onTouch: () -> Unit, modifier: Modifier) {
    Layout(modifier = modifier, content = {
        items.forEachIndexed { i, (channel, label) ->
            key(channel.id) {
                when {
                    i < pinnedCount -> PinnedPill(spec, channel, label, { onPlay(channel) }, { onUnpin(channel.id) }, onTouch)
                    // The divider belongs to the first recent pill, so it shows only between a pin and a recent.
                    i == pinnedCount && pinnedCount > 0 -> Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        Box(Modifier.size(1.dp, BAR_CONTROL_HEIGHT).background(Color.White.copy(alpha = .25f)).testTag("pin-divider"))
                        RecentPill(spec, label) { onPlay(channel) }
                    }
                    else -> RecentPill(spec, label) { onPlay(channel) }
                }
            }
        }
        Text(text.orEmpty(), Modifier.wrapContentHeight(Alignment.CenterVertically), color = AntennaColors.secondaryLabel, fontSize = spec.t(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
    }) { measurables, constraints ->
        val height = constraints.constrainHeight(48.dp.roundToPx())
        val pills = measurables.dropLast(1).map { it.measure(Constraints(maxHeight = height)) }
        val textNode = measurables.last()
        val ideal = if (text.isNullOrEmpty()) 0f else textNode.maxIntrinsicWidth(height).toDp().value
        val plan = HoverBarSpace.plan(constraints.maxWidth.toDp().value, pills.map { it.width.toDp().value },
            ideal, fullScreen, 4f, 10f, pinnedCount)
        val spacing = 4.dp.roundToPx()
        val gap = 10.dp.roundToPx()
        val shown = plan.shown.map { pills[it] }
        val pillsWidth = shown.sumOf { it.width } + maxOf(0, shown.size - 1) * spacing
        val textWidth = plan.textWidth.dp.roundToPx().coerceIn(0, (constraints.maxWidth - pillsWidth - if (shown.isEmpty()) 0 else gap).coerceAtLeast(0))
        val textBox = textNode.measure(Constraints.fixed(textWidth, height))
        layout(constraints.maxWidth, height) {
            var x = 0
            if (fullScreen && textWidth > 0) {
                textBox.placeRelative(0, 0)
                x = textWidth + if (shown.isEmpty()) 0 else gap
            }
            shown.forEach { it.placeRelative(x, (height - it.height) / 2); x += it.width + spacing }
            if (!fullScreen && textWidth > 0) textBox.placeRelative(if (shown.isEmpty()) 0 else pillsWidth + gap, 0)
        }
    }
}

internal fun playbackStatusName(status: PlaybackStatus): String = when (status) {
    PlaybackStatus.Idle -> "Idle"
    PlaybackStatus.Loading -> "Loading"
    PlaybackStatus.Playing -> "Playing"
    is PlaybackStatus.Connecting -> "Connecting"
    is PlaybackStatus.Unavailable -> "Unavailable"
}

/** Port of the Mac's RecentChannels.barItems (favorites fill a short history up to three; pinned channels have their own pills). */
internal fun barItems(recents: List<String>, favorites: List<String>, current: String?, limit: Int = 30,
                      pinned: List<String> = emptyList()): List<String> {
    val items = recents.distinct().filter { it != current && it !in pinned }.toMutableList()
    if (items.size < 3) {
        val seen = items.toMutableSet()
        for (id in favorites) {
            if (id == current || id in pinned || !seen.add(id)) continue
            items.add(id)
            if (items.size == 3) break
        }
    }
    return items.take(limit)
}
