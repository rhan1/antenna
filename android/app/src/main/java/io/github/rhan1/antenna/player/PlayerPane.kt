package io.github.rhan1.antenna.player

import android.app.Activity
import android.graphics.Color as AndroidColor
import android.view.View
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import kotlinx.coroutines.delay
import kotlin.math.abs

@androidx.annotation.OptIn(UnstableApi::class)
@Composable
fun PlayerPane(player: AntennaPlayer, title: String, nowNext: String?, isFavorite: Boolean, fullScreen: Boolean, onToggleFavorite: () -> Unit, onToggleFullScreen: () -> Unit, onToggleMute: () -> Unit, onPrevious: () -> Unit, onNext: () -> Unit, modifier: Modifier = Modifier) {
    val state by player.state.collectAsState()
    var barVisible by remember { mutableStateOf(true) }
    var barVersion by remember { mutableIntStateOf(0) }
    val threshold = with(LocalDensity.current) { 80.dp.toPx() }
    LaunchedEffect(barVisible, barVersion) { if (barVisible) { delay(4000); barVisible = false } }
    Box(modifier.background(Color.Black)) {
        AndroidView(factory = { context -> PlayerView(context).apply { this.player = player.exoPlayer; useController = false; resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT; setBackgroundColor(AndroidColor.BLACK) } }, update = { it.player = player.exoPlayer; it.keepScreenOn = state.status == PlaybackStatus.Playing || state.status == PlaybackStatus.Loading || state.status is PlaybackStatus.Connecting }, modifier = Modifier.fillMaxSize())
        Box(Modifier.fillMaxSize().pointerInput(Unit) { detectTapGestures { barVisible = !barVisible; barVersion++ } }.pointerInput(fullScreen, threshold, onNext, onPrevious) {
            if (fullScreen) {
                var distance = 0f
                detectVerticalDragGestures(onDragStart = { distance = 0f }, onVerticalDrag = { _, amount -> distance += amount }, onDragEnd = { if (abs(distance) >= threshold) { if (distance < 0) onNext() else onPrevious() } })
            }
        })
        when (val status = state.status) {
            PlaybackStatus.Loading -> CircularProgressIndicator(Modifier.align(Alignment.Center), color = Color(0xFF2EB8B0))
            is PlaybackStatus.Connecting -> Text("Connecting via ${status.countryName}…", Modifier.align(Alignment.Center), color = Color.White)
            is PlaybackStatus.Unavailable -> Text(status.message, Modifier.align(Alignment.Center), color = Color.White)
            else -> Unit
        }
        if (barVisible) {
            Row(Modifier.fillMaxWidth().align(Alignment.TopCenter).background(Color.Black.copy(alpha = .8f)).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).padding(8.dp)) {
                    Text(title, color = Color.White, style = MaterialTheme.typography.titleMedium, maxLines = 1)
                    if (nowNext != null) Text(nowNext, color = Color.LightGray, style = MaterialTheme.typography.bodySmall, maxLines = 1)
                }
                IconButton(onClick = onToggleFavorite) { Icon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder, "Favorite", tint = if (isFavorite) Color(0xFF2EB8B0) else Color.White) }
                IconButton(onClick = onToggleMute) { Icon(if (state.muted) Icons.Filled.VolumeOff else Icons.Filled.VolumeUp, "Mute", tint = Color.White) }
                IconButton(onClick = onToggleFullScreen) { Icon(if (fullScreen) Icons.Filled.FullscreenExit else Icons.Filled.Fullscreen, "Full screen", tint = Color.White) }
            }
        }
    }
}

fun setImmersive(activity: Activity, on: Boolean) {
    val controller = WindowCompat.getInsetsController(activity.window, activity.window.decorView)
    controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
    if (on) controller.hide(WindowInsetsCompat.Type.systemBars()) else controller.show(WindowInsetsCompat.Type.systemBars())
}
