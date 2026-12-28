package io.github.rhan1.antenna.ui.design

import android.app.Activity
import android.graphics.Color as AndroidColor
import android.graphics.Typeface
import android.os.SystemClock
import android.util.Log
import android.view.View
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.changedToDownIgnoreConsumed
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import androidx.media3.common.util.UnstableApi
import io.github.rhan1.antenna.LocalIsTv
import io.github.rhan1.antenna.MainActivity
import io.github.rhan1.antenna.core.BatmanLayout
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.player.DecoderBudgets
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.BatmanSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private const val TILE_CAPTION_TEXT_SIZE_FRACTION = 0.06f

@androidx.annotation.OptIn(UnstableApi::class)
private fun tileCaptionStyle() = CaptionStyleCompat(
    AndroidColor.WHITE,
    AndroidColor.argb(178, 0, 0, 0),
    AndroidColor.TRANSPARENT,
    CaptionStyleCompat.EDGE_TYPE_OUTLINE,
    AndroidColor.BLACK,
    Typeface.DEFAULT_BOLD,
)

internal fun AntennaViewModel.closeWall(onExit: () -> Unit) {
    onExit()
    if (player.state.value.status == PlaybackStatus.Idle) reload()
}

internal enum class WallOk { SOUND, LARGE, WALL }

/** OK on a tile of a TV: its sound first, then the large picture, and from there the wall again. */
internal fun wallOk(heard: Boolean, large: Boolean): WallOk = if (large) WallOk.WALL else if (heard) WallOk.LARGE else WallOk.SOUND

/** Where Up leads from the top row: CC, above the tiles. */
internal const val WALL_BUTTONS = -1

/** The tile an arrow leads to, [WALL_BUTTONS], or the same tile at the other edges; null for every other key. A large tile is alone. */
internal fun wallArrow(key: Key, tile: Int, columns: Int, tiles: Int, large: Boolean): Int? = when (key) {
    Key.DirectionUp -> if (large || tile < columns) WALL_BUTTONS else tile - columns
    Key.DirectionDown -> if (large || tile + columns >= tiles) tile else tile + columns
    Key.DirectionLeft -> if (large || tile % columns == 0) tile else tile - 1
    Key.DirectionRight -> if (large || tile % columns == columns - 1) tile else tile + 1
    else -> null
}

/** The tile that gets the keys: the one that had them, else the one that is heard, else the first; a smaller grid has fewer. */
internal fun wallStart(last: Int?, heard: Int?, tiles: Int): Int = (last ?: heard ?: 0).coerceIn(0, (tiles - 1).coerceAtLeast(0))

/** CC and the bat: six seconds when the wall opens, three after every tap. */
internal class WallButtonsTimer(private val scope: CoroutineScope, private val now: () -> Long = SystemClock::elapsedRealtime) {
    var visible by mutableStateOf(true)
        private set
    private var until = 0L
    private var hide: Job? = null
    init { show(6000) }
    fun show(ms: Long = 3000) {
        until = maxOf(until, now() + ms)
        visible = true
        hide?.cancel()
        hide = scope.launch { delay(until - now()); visible = false }
    }
}

/** The players belong to the number of tiles: a turn or a new size keeps them, another number takes over from the wall before it. */
@Composable
internal fun rememberWallSession(tiles: Int, tileWidth: Int, tileHeight: Int, create: (from: BatmanSession?) -> BatmanSession): BatmanSession {
    val latest = remember { arrayOfNulls<BatmanSession>(1) }
    val session = remember(tiles) { create(latest[0]).also { latest[0] = it } }
    SideEffect { session.resize(tileWidth, tileHeight) }
    DisposableEffect(session) { onDispose { session.release() } }
    return session
}

@androidx.annotation.OptIn(UnstableApi::class)
@Composable
internal fun BatmanWall(model: AntennaViewModel, activity: Activity, onExit: () -> Unit) {
    val spec = remember { Spec() }
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    var budget by remember { mutableStateOf<io.github.rhan1.antenna.player.DecoderBudget?>(null) }
    // Stepping down to a smaller complete grid; a newly opened wall starts full again.
    var limit by remember { mutableIntStateOf(BatmanLayout.WALL_TILES) }
    val failed = remember { mutableSetOf<String>() }
    val replaced = remember { mutableMapOf<Int, String>() }
    var enlarged by remember { mutableStateOf<Int?>(null) }
    var captions by remember { mutableStateOf(model.prefs.batmanCaptions) }
    var picker by remember { mutableStateOf<Int?>(null) }
    var namedTile by remember { mutableStateOf<Int?>(null) }
    var nameNonce by remember { mutableIntStateOf(0) }
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(namedTile, nameNonce) {
        if (namedTile != null) {
            delay(3000)
            namedTile = null
        }
    }
    LaunchedEffect(enlarged) {
        if (enlarged != null) {
            namedTile = enlarged
            nameNonce++
        } else {
            namedTile = null
        }
    }
    BackHandler { if (enlarged != null) enlarged = null else model.closeWall(onExit) }
    BoxWithConstraints(Modifier.fillMaxSize().background(Color.Black)) {
        val widthPx = with(density) { maxWidth.roundToPx() }
        val heightPx = with(density) { maxHeight.roundToPx() }
        val base = BatmanLayout.wallGrid(maxWidth.value.toDouble(), maxHeight.value.toDouble(), BatmanLayout.WALL_TILES)
        LaunchedEffect(Unit) {
            budget = withContext(Dispatchers.Default) { DecoderBudgets.measure((widthPx / base.columns).coerceAtLeast(1), (heightPx / base.rows).coerceAtLeast(1)) }
        }
        val measured = budget
        if (measured != null) {
            val wallWidth = maxWidth.value.toDouble()
            val wallHeight = maxHeight.value.toDouble()
            val grid = BatmanLayout.wallGrid(wallWidth, wallHeight, minOf(measured.budget, limit))
            val rects = BatmanLayout.tileRects(grid.columns, grid.rows, widthPx.toDouble(), heightPx.toDouble())
            val gridSize by rememberUpdatedState { limit: Int -> BatmanLayout.wallGrid(wallWidth, wallHeight, limit).tiles.size }
            val tileWidth = (widthPx / grid.columns).coerceAtLeast(1)
            val tileHeight = (heightPx / grid.rows).coerceAtLeast(1)
            val session = rememberWallSession(rects.size, tileWidth, tileHeight) { from ->
                BatmanSession(activity, model, scope, rects.size, tileWidth, tileHeight, (activity as? MainActivity)?.forceMuted == true,
                    gridSize = { gridSize(it) }, failed = failed, replaced = replaced, from = from).also { next ->
                    if (from != null) {
                        enlarged = next.enlarged
                        picker = picker?.let { next.tileFrom(from, it) }
                    }
                }
            }
            LaunchedEffect(session) {
                namedTile = null
                Log.i("ANTENNA_BATMAN", "budget=${measured.budget} grid=${grid.columns}x${grid.rows} tiles=${rects.size} reason=${measured.reason}")
            }
            LaunchedEffect(session, enlarged) {
                if ((enlarged ?: 0) !in rects.indices) enlarged = null
                session.enlarge(enlarged)
            }
            // Wait while a tile is enlarged or being replaced: the wall never changes under the user's hand.
            LaunchedEffect(session, session.shrinkTo, enlarged, picker) {
                val next = session.shrinkTo
                if (next != null && enlarged == null && picker == null) limit = next
            }
            DisposableEffect(session, owner) {
                val observer = LifecycleEventObserver { _, event ->
                    if (event == Lifecycle.Event.ON_STOP) session.stop()
                    if (event == Lifecycle.Event.ON_START) session.start()
                }
                owner.lifecycle.addObserver(observer)
                onDispose { owner.lifecycle.removeObserver(observer) }
            }
            val catalog by model.repository.catalog.collectAsState()
            val directory by model.repository.directory.collectAsState()
            val flagsByCode = remember(catalog) { catalog.countries.associate { it.code to it.flag } }
            val states = session.players.map { it.state.collectAsState().value }
            val playing = states.count { it.isPlaying }
            val buttons = remember { WallButtonsTimer(scope) }
            val isTv = LocalIsTv.current
            val input = LocalInputModeManager.current
            val windowFocused = LocalWindowInfo.current.isWindowFocused
            val stops = remember { List(BatmanLayout.WALL_TILES) { FocusRequester() } }
            val cc = remember { FocusRequester() }
            val bat = remember { FocusRequester() }
            var last by remember { mutableStateOf<Int?>(null) }
            var onWall by remember { mutableStateOf(false) }
            var onButtons by remember { mutableStateOf(false) }
            suspend fun toTile() {
                val tile = wallStart(enlarged ?: last, session.audible, rects.size)
                last = tile
                stops[tile].take(input)
            }
            if (isTv) {
                // At the start, after the large picture, a menu, the sheet or a smaller grid: never without a place for the keys.
                LaunchedEffect(session, enlarged, windowFocused, onWall) { if (windowFocused && !(onWall && onButtons)) toTile() }
                LaunchedEffect(buttons.visible) { if (!buttons.visible && onButtons) toTile() }
            }
            Box((if (!isTv) Modifier else Modifier.onFocusChanged { onWall = it.hasFocus }.onPreviewKeyEvent { e ->
                if (e.type == KeyEventType.KeyDown) buttons.show()
                false
            }).fillMaxSize().pointerInput(buttons) {
                // Sees every touch first and takes none, so the tile under it still gets its tap.
                awaitPointerEventScope {
                    while (true) if (awaitPointerEvent(PointerEventPass.Initial).changes.any { it.changedToDownIgnoreConsumed() }) buttons.show()
                }
            }.testTag("batman-wall").semantics { text = AnnotatedString("tiles=${rects.size} playing=$playing") }) {
                rects.forEachIndexed { i, rect ->
                    key(i) {
                    if (enlarged == null || enlarged == i) {
                        val x = if (enlarged == i) 0 else rect.x.toInt()
                        val y = if (enlarged == i) 0 else rect.y.toInt()
                        val w = if (enlarged == i) widthPx else rect.width.toInt()
                        val h = if (enlarged == i) heightPx else rect.height.toInt()
                        var menu by remember { mutableStateOf(false) }
                        val state = states[i]
                        val status = if (state.status == PlaybackStatus.Idle) {
                            if (session.resolved) "Unavailable" else "Loading"
                        } else if (state.status == PlaybackStatus.Playing && !state.isPlaying) "Loading" else playbackStatusName(state.status)
                        val slotChannel = session.slots[i]?.let { slot -> model.repository.channel(slot.id) }
                        val tileLabel = slotChannel?.let { channel ->
                            val countryCode = directory.details[channel.id]?.country ?: channel.country
                            val flag = flagsByCode[countryCode].orEmpty()
                            listOf(flag, channel.name).filter { it.isNotEmpty() }.joinToString(" ")
                        }.orEmpty()
                        val isEnlarged = enlarged == i
                        val source = remember { MutableInteractionSource() }
                        val focused by source.collectIsFocusedAsState()
                        val listen = {
                            session.sound(i)
                            namedTile = i
                            nameNonce++
                        }
                        val keys = if (!isTv) Modifier else Modifier.tvPress(
                            onClick = {
                                last = i
                                when (wallOk(session.audible == i, isEnlarged)) {
                                    WallOk.SOUND -> listen()
                                    WallOk.LARGE -> enlarged = i
                                    WallOk.WALL -> enlarged = null
                                }
                            },
                            onHold = { menu = true },
                        ).onPreviewKeyEvent { e ->
                            val next = (if (e.type == KeyEventType.KeyDown) wallArrow(e.key, i, grid.columns, rects.size, isEnlarged) else null)
                                ?: return@onPreviewKeyEvent false
                            last = if (next == WALL_BUTTONS) i else next
                            // CC may only just be appearing.
                            if (next == WALL_BUTTONS) scope.launch { cc.take(input) } else stops[next].requestFocus()
                            true
                        }.focusRequester(stops[i]).focusable(interactionSource = source)
                        Box(Modifier.offset { IntOffset(x, y) }.size(with(density) { w.toDp() }, with(density) { h.toDp() })
                            .testTag("batman-tile-$i").semantics {
                                text = AnnotatedString(status)
                                stateDescription = listOfNotNull(if (session.audible == i) "audible" else null, if (isEnlarged) "enlarged" else null).joinToString(" ")
                            }) {
                            AndroidView(
                                factory = { context ->
                                    PlayerView(context).apply {
                                        player = session.players[i].exoPlayer
                                        keepScreenOn = true
                                        useController = false
                                        // The view is exactly the tile; the player crops the picture. ZOOM would spill over the neighbors.
                                        resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FILL
                                        subtitleView?.apply {
                                            setApplyEmbeddedStyles(false)
                                            setApplyEmbeddedFontSizes(false)
                                            setStyle(tileCaptionStyle())
                                            setFractionalTextSize(if (isEnlarged) SubtitleView.DEFAULT_TEXT_SIZE_FRACTION else TILE_CAPTION_TEXT_SIZE_FRACTION)
                                            visibility = if (captions) View.VISIBLE else View.GONE
                                        }
                                    }
                                },
                                update = { view ->
                                    val target = session.players[i].exoPlayer
                                    if (view.player !== target) view.player = target
                                    view.subtitleView?.apply {
                                        setFractionalTextSize(
                                            if (isEnlarged) SubtitleView.DEFAULT_TEXT_SIZE_FRACTION else TILE_CAPTION_TEXT_SIZE_FRACTION,
                                        )
                                        visibility = if (captions) View.VISIBLE else View.GONE
                                    }
                                },
                                onRelease = { it.player = null },
                                modifier = Modifier.fillMaxSize(),
                            )
                            Box(Modifier.fillMaxSize().then(keys).pointerInput(session, i, enlarged) { detectTapGestures(
                                onTap = { listen() },
                                onDoubleTap = { enlarged = if (enlarged == i) null else i }, onLongPress = { menu = true }) })
                            if (captions && session.liveCaptionIndex == i && session.liveCaption.isNotEmpty()) {
                                // On-device live captions for the audible tile without broadcast captions (subtitle look).
                                Text(session.liveCaption, Modifier.align(Alignment.BottomCenter).padding(horizontal = 8.dp, vertical = 10.dp)
                                    .background(Color.Black.copy(alpha = .7f)).padding(horizontal = 6.dp, vertical = 2.dp).testTag("batman-live-caption-$i"),
                                    color = Color.White, fontSize = if (isEnlarged) 20.sp else 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            }
                            // The ring of the keys lies outside, the teal of the heard tile inside it; the large picture is alone and needs none.
                            if (session.audible == i) Box(Modifier.fillMaxSize().padding(if (isTv && !isEnlarged && focused && windowFocused) 3.dp else 0.dp).border(2.dp, AntennaColors.teal))
                            if (isTv && !isEnlarged) Box(Modifier.fillMaxSize().tvFocus(source, RectangleShape))
                            if (status == "Loading") CircularProgressIndicator(Modifier.align(Alignment.Center).size(24.dp), color = AntennaColors.teal)
                            if (status == "Unavailable" || status == "Connecting") Text(status, Modifier.align(Alignment.Center), color = Color.White, fontSize = 12.sp)
                            if (namedTile == i && tileLabel.isNotEmpty()) {
                                Box(
                                    Modifier
                                        .align(Alignment.BottomStart)
                                        .padding(8.dp)
                                        .clip(RoundedCornerShape(8.dp))
                                        .background(AntennaColors.material)
                                        .nativeSurface()
                                        .padding(horizontal = spec.d(8f), vertical = spec.d(4f))
                                        .testTag("batman-tile-label-$i"),
                                ) {
                                    Text(
                                        tileLabel,
                                        color = Color.White,
                                        fontSize = spec.t(11f),
                                        fontWeight = FontWeight.Medium,
                                        maxLines = 1,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                }
                            }
                            if (menu) {
                                val menuShape = RoundedCornerShape(spec.d(8f))
                                Popup(
                                    alignment = Alignment.Center,
                                    onDismissRequest = { menu = false },
                                    properties = PopupProperties(focusable = true),
                                ) {
                                    Column(
                                        Modifier
                                            .tvMenu()
                                            .width(spec.d(240f))
                                            .clip(menuShape)
                                            .background(spec.popoverColor)
                                            .border(1.dp, Color.White.copy(alpha = .1f), menuShape)
                                            .padding(vertical = spec.d(5f))
                                            .testTag("batman-tile-menu"),
                                    ) {
                                        MenuRow(spec, "Replace channel…", false, start = true) { menu = false; picker = i }
                                        MenuRow(spec, "Show captions", captions) { captions = !captions; session.captions(captions); menu = false }
                                        Box(
                                            Modifier
                                                .fillMaxWidth()
                                                .padding(horizontal = 12.dp, vertical = spec.d(4f))
                                                .height(0.5.dp)
                                                .background(AntennaColors.separator),
                                        )
                                        MenuRow(spec, "Reset lineup", false) { session.reset(); menu = false }
                                    }
                                }
                            }
                        }
                    }
                    }
                }
                val buttonKeys = if (!isTv) Modifier else Modifier.onFocusChanged { onButtons = it.hasFocus }.onPreviewKeyEvent { e ->
                    if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                    when (e.key) {
                        Key.DirectionLeft -> cc.requestFocus()
                        Key.DirectionRight -> bat.requestFocus()
                        Key.DirectionDown -> (enlarged ?: (grid.columns - 1)).let { last = it; stops[it].requestFocus() }
                        Key.DirectionUp -> Unit
                        else -> return@onPreviewKeyEvent false
                    }
                    true
                }
                WallControls(spec, captions, { model.closeWall(onExit) }, buttons.visible, buttonKeys, cc, bat) {
                    captions = !captions
                    session.captions(captions)
                }
            }
            picker?.let { index ->
                BatmanChannelPicker(
                    spec = spec,
                    model = model,
                    flagsByCode = flagsByCode,
                    selectedId = session.slots.getOrNull(index)?.id,
                    onPick = { id -> session.choose(index, id); picker = null },
                    onDismiss = { picker = null },
                )
            }
        }
    }
}

@Composable
internal fun BoxScope.WallControls(
    spec: Spec, captions: Boolean, onExit: () -> Unit, visible: Boolean, keys: Modifier, cc: FocusRequester, bat: FocusRequester, onCaptions: () -> Unit,
) {
    AnimatedVisibility(visible, Modifier.align(Alignment.TopEnd), enter = fadeIn(), exit = fadeOut()) {
        WallButtons(spec, captions, onExit, keys, cc, bat, onCaptions)
    }
}

@Composable
private fun WallButtons(spec: Spec, captions: Boolean, onExit: () -> Unit, keys: Modifier, cc: FocusRequester, bat: FocusRequester, onCaptions: () -> Unit) {
    val ccSource = remember { MutableInteractionSource() }
    val batSource = remember { MutableInteractionSource() }
    Row(
        keys.padding(8.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            Modifier
                .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                .testTag("batman-cc")
                .semantics { selected = captions; contentDescription = "Show captions" }
                .focusRequester(cc)
                .clickable(ccSource, LocalIndication.current, onClick = onCaptions),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier
                    .height(32.dp)
                    .widthIn(min = 32.dp)
                    .testTag("batman-cc-surface")
                    .tvFocus(ccSource)
                    .clip(RoundedCornerShape(8.dp))
                    .then(if (!captions) Modifier.background(AntennaColors.material) else Modifier)
                    .nativeSurface(captions)
                    .padding(horizontal = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    "CC",
                    color = spec.buttonText(captions),
                    fontSize = spec.t(11f),
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                )
            }
        }
        Box(
            Modifier
                .size(48.dp)
                .testTag("batman-exit")
                .semantics { contentDescription = "Batman mode" }
                .focusRequester(bat)
                .clickable(batSource, LocalIndication.current, onClick = onExit),
            contentAlignment = Alignment.Center,
        ) {
            Box(
                Modifier
                    .size(32.dp)
                    .testTag("batman-exit-surface")
                    .tvFocus(batSource)
                    .clip(RoundedCornerShape(8.dp))
                    .background(AntennaColors.material)
                    .nativeSurface(),
                contentAlignment = Alignment.Center,
            ) {
                BatSymbol(Modifier.size(16.dp))
            }
        }
    }
}

/** Searchable replacement channel sheet styled to match CountryPicker. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun BatmanChannelPicker(
    spec: Spec,
    model: AntennaViewModel,
    flagsByCode: Map<String, String>,
    selectedId: String?,
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val keyboard = LocalSoftwareKeyboardController.current
    val pick: (String) -> Unit = { id -> keyboard?.hide(); onPick(id) }
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheet,
        shape = RoundedCornerShape(topStart = 14.dp, topEnd = 14.dp),
        containerColor = AntennaColors.secondaryBackground,
        contentColor = Color.White,
        scrimColor = Color.Black.copy(alpha = .45f),
    ) {
        Column(
            Modifier
                .tvMenu()
                .fillMaxWidth()
                .heightIn(max = 520.dp)
                .padding(horizontal = 20.dp)
                .padding(bottom = 16.dp)
                .testTag("batman-picker"),
        ) {
            Text("Replace channel", fontSize = spec.t(15f), color = Color.White, modifier = Modifier.padding(bottom = 10.dp))
            BatmanChannelPickerBody(
                spec = spec,
                model = model,
                flagsByCode = flagsByCode,
                selectedId = selectedId,
                onPick = pick,
                sheetShown = sheet.currentValue == SheetValue.Expanded && !sheet.isAnimationRunning,
            )
        }
    }
}

@Composable
private fun BatmanChannelPickerBody(
    spec: Spec,
    model: AntennaViewModel,
    flagsByCode: Map<String, String>,
    selectedId: String?,
    onPick: (String) -> Unit,
    sheetShown: Boolean,
) {
    var query by remember { mutableStateOf("") }
    var highlighted by remember { mutableIntStateOf(-1) }
    val favorites by model.prefs.favorites.collectAsState()
    val routing by model.routingSettings.settings.collectAsState()
    val catalog by model.repository.catalog.collectAsState()
    val directory by model.repository.directory.collectAsState()
    val availabilityRevision by model.repository.availability.updates.collectAsState()
    val channels by produceState(
        emptyList<Channel>(),
        query, favorites, routing, catalog, directory, availabilityRevision,
    ) {
        value = withContext(Dispatchers.Default) {
            model.repository.filtered(GuideFilterState(searchText = query), favorites, routing).take(200)
        }
    }
    val focus = remember { FocusRequester() }
    var searchFocused by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    val window = LocalWindowInfo.current
    val list = rememberLazyListState()
    val isTv = LocalIsTv.current
    val field = rememberTvField()
    val tvRows = rememberTvRows(list, field)
    val submit: () -> Unit = {
        val target = channels.getOrNull(highlighted) ?: channels.firstOrNull()
        if (isTv) field.close() else target?.let { onPick(it.id) }
    }
    Column(if (isTv) Modifier.onFocusChanged { tvRows.inSheet = it.hasFocus } else Modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier
                .fillMaxWidth()
                .tvSheetField(tvRows)
                .clip(RoundedCornerShape(10.dp))
                .background(AntennaColors.fill)
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(Icons.Filled.Search, null, tint = AntennaColors.secondaryLabel, modifier = Modifier.size(14.dp))
            BasicTextField(
                value = query,
                onValueChange = { query = it; highlighted = if (it.isEmpty()) -1 else 0 },
                singleLine = true,
                textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
                cursorBrush = SolidColor(AntennaColors.teal),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submit() }, onGo = { submit() }, onSearch = { submit() }),
                modifier = Modifier
                    .weight(1f)
                    .heightIn(min = 48.dp)
                    .testTag("batman-picker-search")
                    .semantics { contentDescription = "Search channels" }
                    .focusRequester(focus)
                    .tvFieldText(field)
                    .onFocusChanged { searchFocused = it.isFocused }
                    .onPreviewKeyEvent { e ->
                        if (isTv) field.onSheetKey(e.key, e.type) else if (e.type != KeyEventType.KeyDown) false else when (e.key) {
                            Key.DirectionDown -> {
                                if (channels.isNotEmpty()) highlighted = (highlighted + 1).coerceAtMost(channels.size - 1)
                                true
                            }
                            Key.DirectionUp -> {
                                if (channels.isNotEmpty()) highlighted = (highlighted - 1).coerceAtLeast(0)
                                true
                            }
                            else -> if (isOk(e.key)) { submit(); true } else false
                        }
                    },
                decorationBox = { inner ->
                    Box(contentAlignment = Alignment.CenterStart) {
                        if (query.isEmpty()) Text("Search channels", color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f))
                        inner()
                    }
                },
            )
        }
        LazyColumn(Modifier.fillMaxWidth().weight(1f).tvList(tvRows.byNumber).testTag("batman-picker-list"), state = list) {
            itemsIndexed(channels, key = { _, c -> c.id }) { i, channel ->
                val countryCode = directory.details[channel.id]?.country ?: channel.country
                val flag = flagsByCode[countryCode].orEmpty()
                val label = listOf(flag, channel.name).filter { it.isNotEmpty() }.joinToString(" ")
                BatmanPickerRow(spec, label, channel.id == selectedId, i == highlighted, channel.id, tvRows, i) { onPick(channel.id) }
            }
            if (channels.isEmpty() && query.isNotEmpty()) item {
                Text("No channel matches “$query”", Modifier.padding(8.dp), color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
            }
        }
    }
    LaunchedEffect(sheetShown, window.isWindowFocused) {
        if (isTv || !sheetShown || !window.isWindowFocused) return@LaunchedEffect
        // Frame waits keep retries tied to composition/layout rather than a fixed animation delay.
        repeat(8) {
            withFrameNanos { }
            try { focus.requestFocus() } catch (_: IllegalStateException) { /* Retry after attachment. */ }
            if (searchFocused) {
                keyboard?.show()
                return@LaunchedEffect
            }
        }
    }
    if (isTv) tvRows.Follow(remember(channels) { channels.map { it.id } }, selectedId, sheetShown && window.isWindowFocused)
    var opened by remember { mutableStateOf(false) }
    LaunchedEffect(channels) {
        if (!opened && channels.isNotEmpty()) {
            opened = true
            if (query.isEmpty()) highlighted = channels.indexOfFirst { it.id == selectedId }
        }
    }
    LaunchedEffect(highlighted, channels) {
        if (!isTv && highlighted in channels.indices) list.animateScrollToItem(highlighted)
    }
}

@Composable
private fun BatmanPickerRow(spec: Spec, label: String, selected: Boolean, highlighted: Boolean, id: String, tvRows: TvRows, index: Int, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val active = if (LocalIsTv.current) focused else highlighted
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .testTag("batman-picker-row-$id")
            .tvSheetRow(tvRows, id, index, source)
            .clip(RoundedCornerShape(8.dp))
            .background(if (active) AntennaColors.teal else Color.Transparent)
            .clickable(source, LocalIndication.current, onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f), color = if (active) Color.Black else Color.White, fontSize = spec.t(13f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = if (active) Color.Black else AntennaColors.teal, modifier = Modifier.size(14.dp))
    }
}
