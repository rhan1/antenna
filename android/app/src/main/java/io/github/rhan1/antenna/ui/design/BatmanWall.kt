package io.github.rhan1.antenna.ui.design

import android.app.Activity
import android.util.Log
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import androidx.media3.common.util.UnstableApi
import io.github.rhan1.antenna.MainActivity
import io.github.rhan1.antenna.core.BatmanLayout
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.player.DecoderBudgets
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.BatmanSession
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

@androidx.annotation.OptIn(UnstableApi::class)
@Composable
internal fun BatmanWall(model: AntennaViewModel, activity: Activity, onExit: () -> Unit) {
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    var budget by remember { mutableStateOf<io.github.rhan1.antenna.player.DecoderBudget?>(null) }
    var enlarged by remember { mutableStateOf<Int?>(null) }
    var audible by remember { mutableStateOf<Int?>(null) }
    var captions by remember { mutableStateOf(model.prefs.batmanCaptions) }
    var picker by remember { mutableStateOf<Int?>(null) }
    val owner = LocalLifecycleOwner.current
    BackHandler { if (enlarged != null) enlarged = null else onExit() }
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val widthPx = with(density) { maxWidth.roundToPx() }
        val heightPx = with(density) { maxHeight.roundToPx() }
        val base = BatmanLayout.grid(maxWidth.value.toDouble(), maxHeight.value.toDouble())
        LaunchedEffect(Unit) {
            budget = withContext(Dispatchers.Default) { DecoderBudgets.measure((widthPx / base.columns).coerceAtLeast(1), (heightPx / base.rows).coerceAtLeast(1)) }
        }
        val measured = budget
        if (measured != null) {
            val grid = BatmanLayout.gridForBudget(maxWidth.value.toDouble(), maxHeight.value.toDouble(), measured.budget)
            val rects = BatmanLayout.tileRects(grid.columns, grid.rows, widthPx.toDouble(), heightPx.toDouble())
            val session = remember(grid.columns, grid.rows, widthPx, heightPx) { BatmanSession(activity, model, scope, rects.size,
                (widthPx / grid.columns).coerceAtLeast(1), (heightPx / grid.rows).coerceAtLeast(1), (activity as? MainActivity)?.forceMuted == true) }
            LaunchedEffect(session) {
                audible = null
                Log.i("ANTENNA_BATMAN", "budget=${measured.budget} grid=${grid.columns}x${grid.rows} tiles=${rects.size} reason=${measured.reason}")
            }
            LaunchedEffect(session, enlarged) {
                if ((enlarged ?: 0) !in rects.indices) enlarged = null
                session.enlarge(enlarged)
            }
            DisposableEffect(session, owner) {
                val observer = LifecycleEventObserver { _, event ->
                    if (event == Lifecycle.Event.ON_STOP) session.stop()
                    if (event == Lifecycle.Event.ON_START) session.start()
                }
                owner.lifecycle.addObserver(observer)
                onDispose { owner.lifecycle.removeObserver(observer); session.release() }
            }
            val states = session.players.map { it.state.collectAsState().value }
            val playing = states.count { it.isPlaying }
            Box(Modifier.fillMaxSize().testTag("batman-wall").semantics { text = AnnotatedString("tiles=${rects.size} playing=$playing") }) {
                rects.forEachIndexed { i, rect ->
                    if (enlarged == null || enlarged == i) {
                        val x = if (enlarged == i) 0 else rect.x.toInt()
                        val y = if (enlarged == i) 0 else rect.y.toInt()
                        val w = if (enlarged == i) widthPx else rect.width.toInt()
                        val h = if (enlarged == i) heightPx else rect.height.toInt()
                        var menu by remember { mutableStateOf(false) }
                        val state = states[i]
                        val status = if (session.slots[i] == null && state.status == PlaybackStatus.Idle) {
                            if (session.resolved) "Unavailable" else "Loading"
                        } else if (state.status == PlaybackStatus.Playing && !state.isPlaying) "Loading" else playbackStatusName(state.status)
                        Box(Modifier.offset { IntOffset(x, y) }.size(with(density) { w.toDp() }, with(density) { h.toDp() })
                            .testTag("batman-tile-$i").semantics {
                                text = AnnotatedString(status)
                                stateDescription = listOfNotNull(if (audible == i) "audible" else null, if (enlarged == i) "enlarged" else null).joinToString(" ")
                            }) {
                            AndroidView(factory = { context -> PlayerView(context).apply {
                                player = session.players[i].exoPlayer; useController = false; resizeMode = AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                                subtitleView?.setFractionalTextSize(.035f)
                            } }, modifier = Modifier.fillMaxSize())
                            Box(Modifier.fillMaxSize().pointerInput(i, enlarged, audible) { detectTapGestures(
                                onTap = { audible = if (session.sound(i)) i else null },
                                onDoubleTap = { enlarged = if (enlarged == i) null else i }, onLongPress = { menu = true }) })
                            if (audible == i) Box(Modifier.fillMaxSize().border(2.dp, AntennaColors.teal))
                            if (status == "Loading") CircularProgressIndicator(Modifier.align(Alignment.Center).size(24.dp), color = AntennaColors.teal)
                            if (status == "Unavailable" || status == "Connecting") Text(status, Modifier.align(Alignment.Center), color = Color.White, fontSize = 12.sp)
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(text = { Text("Replace channel…") }, onClick = { menu = false; picker = i })
                                DropdownMenuItem(text = { Text(if (captions) "✓ Show captions" else "Show captions") }, onClick = { captions = !captions; session.captions(captions); menu = false })
                                DropdownMenuItem(text = { Text("Reset lineup") }, onClick = { session.reset(); menu = false })
                            }
                        }
                    }
                }
                Row(Modifier.align(Alignment.TopEnd).padding(8.dp), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Box(Modifier.size(48.dp).testTag("batman-cc").semantics { selected = captions }.clickable { captions = !captions; session.captions(captions) }, contentAlignment = Alignment.Center) {
                        Box(Modifier.size(32.dp).nativeSurface(captions), contentAlignment = Alignment.Center) { Text("CC", color = if (captions) Color.Black else Color.White) }
                    }
                    Box(Modifier.size(48.dp).testTag("batman-exit").semantics { contentDescription = "Batman mode" }.clickable(onClick = onExit), contentAlignment = Alignment.Center) {
                        Box(Modifier.size(32.dp).nativeSurface(), contentAlignment = Alignment.Center) { BatSymbol(Modifier.size(16.dp)) }
                    }
                }
            }
            picker?.let { index ->
                var search by remember { mutableStateOf("") }
                val favorites by model.prefs.favorites.collectAsState()
                val routing by model.routingSettings.settings.collectAsState()
                val channels = remember(search, favorites, routing) { model.repository.filtered(GuideFilterState(searchText = search), favorites, routing.hasProvider && routing.routeBlocked).take(200) }
                AlertDialog(onDismissRequest = { picker = null }, title = { Text("Replace channel…") }, text = {
                    Column(Modifier.testTag("batman-picker")) {
                        TextField(value = search, onValueChange = { search = it }, singleLine = true)
                        LazyColumn(Modifier.heightIn(max = 400.dp)) { items(channels, key = { it.id }) { channel ->
                            val flag = model.repository.catalog.value.countries.firstOrNull { it.code == channel.country }?.flag.orEmpty()
                            Text("$flag ${channel.name}".trim(), Modifier.fillMaxWidth().clickable { session.choose(index, channel.id); picker = null }.padding(12.dp))
                        } }
                    }
                }, confirmButton = { TextButton(onClick = { picker = null }) { Text("Cancel") } })
            }
        }
    }
}
