package io.github.rhan1.antenna.ui.mac

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.rememberScrollableState
import androidx.compose.foundation.gestures.scrollable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import coil3.compose.AsyncImage
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSchedule
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.data.FilterOption
import io.github.rhan1.antenna.player.setImmersive
import io.github.rhan1.antenna.ui.AntennaViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.withContext
import java.text.NumberFormat
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

private const val HALF_HOUR = 30 * 60_000L
private const val AXIS_SPAN = 12 * 60 * 60_000L

/** The Mac guide window, rebuilt for the tablet: picture top-left, header + UP NEXT beside it, filter strip, grid. */
@OptIn(FlowPreview::class)
@Composable
fun MacAntennaApp(model: AntennaViewModel, activity: Activity, spec: MacSpec) {
    val repository = model.repository
    val filter by model.prefs.filter.collectAsState()
    val favorites by model.prefs.favorites.collectAsState()
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    val index by repository.index.collectAsState()
    val availabilityRevision by repository.availability.updates.collectAsState()
    val routing by model.routingSettings.settings.collectAsState()
    val current by model.current.collectAsState()
    val routingActive = routing.hasProvider && routing.routeBlocked
    val rows by produceState(emptyList<Channel>(), filter, favorites, catalog, directory, index, availabilityRevision, routingActive) {
        value = withContext(Dispatchers.Default) { repository.filtered(filter, favorites, routingActive) }
    }
    var fullScreen by rememberSaveable { mutableStateOf(false) }
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    val recents = remember { mutableStateListOf<String>() }
    LaunchedEffect(current?.id) { current?.id?.let { id -> recents.remove(id); recents.add(0, id) } }
    val list = rememberLazyListState()
    var visibleRows by remember { mutableStateOf(emptyList<Channel>()) }
    val programs = remember(repository) { mutableStateMapOf<String, List<GuideProgram>>() }
    val loadedAt = remember(repository) { mutableMapOf<String, Long>() }
    val probedAt = remember(repository) { mutableMapOf<String, Long>() }
    var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { delay(30_000); clock = System.currentTimeMillis() } }
    LaunchedEffect(list, rows, fullScreen, settingsOpen) {
        if (!fullScreen && !settingsOpen) {
            snapshotFlow { list.layoutInfo.visibleItemsInfo.map { it.index } }
                .distinctUntilChanged().debounce(350).collect { indices ->
                    visibleRows = indices.mapNotNull { rows.getOrNull(it) }
                    val now = System.currentTimeMillis()
                    val candidates = visibleRows.filter { now - (probedAt[it.id] ?: 0) > 30_000 }
                    candidates.forEach { probedAt[it.id] = now }
                    repository.availability.probe(candidates)
                }
        } else visibleRows = emptyList()
    }
    LaunchedEffect(visibleRows, current, clock) {
        val requested = (listOfNotNull(current) + visibleRows).distinctBy { it.id }
        for (channel in requested) {
            if (!repository.hasGuide(channel) || clock - (loadedAt[channel.id] ?: 0) < 60_000) continue
            try {
                programs[channel.id] = repository.programs(channel, clock - HALF_HOUR, clock + AXIS_SPAN)
                loadedAt[channel.id] = clock
            } catch (e: CancellationException) { throw e } catch (_: Exception) { }
        }
    }
    DisposableEffect(activity, fullScreen) {
        setImmersive(activity, fullScreen)
        onDispose { setImmersive(activity, false) }
    }
    BackHandler(settingsOpen || fullScreen) { if (settingsOpen) settingsOpen = false else fullScreen = false }

    val currentPrograms = current?.let { programs[it.id] }.orEmpty()
    val (now, next) = GuideSchedule.nowNext(currentPrograms, clock)
    val nowNextText = now?.let { "Now: ${it.title}" + (next?.let { n -> " · Next: ${n.title} ${timeLabel(n.startMillis)}" } ?: "") }
    val barChannels = barItems(recents, favorites, current?.id, 30).mapNotNull { id -> repository.channel(id) }
    val adjacent: (Int) -> Unit = { delta ->
        if (rows.isNotEmpty()) {
            val i = rows.indexOfFirst { it.id == current?.id }
            model.play(rows[if (i < 0) 0 else Math.floorMod(i + delta, rows.size)])
        }
    }
    val picture: @Composable (Modifier, Boolean) -> Unit = { modifier, docked ->
        MacPlayer(spec, model.player, current, nowNextText, barChannels, current?.id in favorites, fullScreen, docked,
            onPlay = model::play, onGuide = { fullScreen = false }, onToggleFavorite = { current?.let { model.toggleFavorite(it.id) } },
            onToggleFullScreen = { fullScreen = !fullScreen }, onToggleMute = model::toggleMute,
            onPrevious = { adjacent(-1) }, onNext = { adjacent(1) }, modifier = modifier)
    }
    Surface(Modifier.fillMaxSize(), color = spec.windowColor, contentColor = Color.White) {
        when {
            settingsOpen -> MacSettings(spec, model.router) { settingsOpen = false }
            fullScreen -> picture(Modifier.fillMaxSize(), false)
            else -> Box(Modifier.fillMaxSize()) {
              if (spec.apple) AppleBackdrop(current, Modifier.fillMaxWidth().height(spec.pictureHeight + spec.d(140f)))
              Column(Modifier.fillMaxSize().safeDrawingPadding()) {
                val m = spec.d(20f)
                Row(Modifier.padding(start = m, end = m, top = spec.d(16f)).height(spec.pictureHeight)) {
                    picture(Modifier.size(spec.pictureWidth, spec.pictureHeight).clip(RoundedCornerShape(spec.d(if (spec.apple) 12f else 8f))), true)
                    Spacer(Modifier.width(spec.d(24f)))
                    MacHeader(spec, repository, current, now, programs, clock, current?.id in favorites,
                        onFavorite = { current?.let { model.toggleFavorite(it.id) } }, onFullScreen = { fullScreen = true }, Modifier.weight(1f).fillMaxHeight())
                }
                Spacer(Modifier.height(spec.d(12f)))
                MacFilterBar(spec, repository, filter, rows.size, model.prefs::setFilter) { settingsOpen = true }
                Spacer(Modifier.height(spec.d(8f)))
                MacGrid(spec, rows, current?.id, favorites, repository, routingActive, programs, clock, list, model::play, model::toggleFavorite, Modifier.weight(1f))
            }
            }
        }
    }
}

/** Option D: the channel's logo, heavily blurred (RenderEffect via Modifier.blur), under a translucent material. */
@Composable
private fun AppleBackdrop(current: Channel?, modifier: Modifier) {
    Box(modifier.clipToBounds()) {
        AsyncImage(current?.logoUrl, null, Modifier.fillMaxSize().blur(80.dp).alpha(.55f), contentScale = ContentScale.Crop)
        Box(Modifier.fillMaxSize().background(androidx.compose.ui.graphics.Brush.verticalGradient(listOf(AppleColors.material, AppleColors.background))))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MacHeader(spec: MacSpec, repository: AntennaRepository, current: Channel?, now: GuideProgram?, programs: Map<String, List<GuideProgram>>,
    clock: Long, isFavorite: Boolean, onFavorite: () -> Unit, onFullScreen: () -> Unit, modifier: Modifier) {
    BoxWithConstraints(modifier) {
        val upNextWidth = (maxWidth * .34f).coerceIn(spec.d(170f), spec.d(250f))
        Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(spec.d(20f))) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                if (current != null) {
                    Text(current.name, fontSize = spec.t(24f), fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (now != null) {
                        Text("${now.title} · ${timeLabel(now.startMillis)} – ${timeLabel(now.stopMillis)}", color = MacColors.teal,
                            fontSize = spec.t(15f), fontWeight = FontWeight.Medium, maxLines = 2)
                        now.description?.takeIf { it.isNotBlank() }?.let {
                            Text(it, color = Color.White.copy(alpha = .7f), fontSize = spec.t(13f), maxLines = 3, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    val facts = factsLine(repository, current)
                    if (facts.isNotEmpty()) Text(facts, color = Color.White.copy(alpha = .85f), fontSize = spec.t(13f), maxLines = 2)
                    FlowRow(Modifier.padding(top = spec.d(4f)), horizontalArrangement = Arrangement.spacedBy(spec.d(10f)), verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                        HeaderButton(spec, if (isFavorite) "Favorited" else "Favorite", onFavorite) {
                            Icon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder, null, tint = if (isFavorite) MacColors.teal else Color.White, modifier = Modifier.size(spec.d(14f)))
                        }
                        HeaderButton(spec, "Full screen", onFullScreen) { Icon(Icons.Filled.OpenInFull, null, tint = Color.White, modifier = Modifier.size(spec.d(13f))) }
                        HeaderButton(spec, "Cast", {}) { Icon(Icons.Filled.Cast, null, tint = Color.White, modifier = Modifier.size(spec.d(14f))) }
                        HeaderButton(spec, "Batman", {}) { BatGlyph(Modifier.size(spec.d(24.2f), spec.d(11f)), Color.White) }
                    }
                } else Text("Nothing playing", color = Color.White.copy(alpha = .6f), fontSize = spec.t(20f), fontWeight = FontWeight.SemiBold)
            }
            Column(Modifier.width(upNextWidth).fillMaxHeight().clip(RoundedCornerShape(spec.d(if (spec.apple) 12f else 10f))).background(spec.panelColor).padding(spec.d(16f)),
                verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                Text("UP NEXT", color = Color.White.copy(alpha = .55f), fontSize = spec.t(12f), fontWeight = FontWeight.SemiBold)
                if (current != null && repository.hasGuide(current)) {
                    val upcoming = programs[current.id].orEmpty().filter { it.startMillis > clock }.sortedBy { it.startMillis }.take(3)
                    if (upcoming.isEmpty()) Text("No more programs listed", color = Color.White.copy(alpha = .5f), fontSize = spec.t(13f))
                    upcoming.forEach { p ->
                        Row(horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                            Text(timeLabel(p.startMillis), color = Color.White.copy(alpha = .85f), fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
                            Text(p.title, fontSize = spec.t(13f))
                        }
                    }
                } else Text("No program guide for this channel", color = Color.White.copy(alpha = .5f), fontSize = spec.t(13f))
            }
        }
    }
}

@Composable
private fun HeaderButton(spec: MacSpec, label: String, onClick: () -> Unit, icon: @Composable () -> Unit) {
    Box(Modifier.heightIn(min = spec.minTarget).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Row(Modifier.clip(spec.buttonShape()).background(spec.buttonFill(false)).padding(horizontal = spec.d(12f), vertical = spec.d(if (spec.apple) 8f else 6f)),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(5f))) {
            icon()
            Text(label, fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
        }
    }
}

@Composable
private fun MacFilterBar(spec: MacSpec, repository: AntennaRepository, filter: GuideFilterState, count: Int, onChange: (GuideFilterState) -> Unit, onSettings: () -> Unit) {
    var countryOpen by remember { mutableStateOf(false) }
    val catalog by repository.catalog.collectAsState()
    val index by repository.index.collectAsState()
    val directory by repository.directory.collectAsState()
    val countries = remember(catalog, index, filter.region) { repository.countryOptions(filter) }
    val countryName = countries.firstOrNull { it.code == filter.country }?.name ?: catalog.countries.firstOrNull { it.code == filter.country }?.name ?: filter.country
    Column(Modifier.fillMaxWidth().background(spec.stripColor)) {
        Box(Modifier.fillMaxWidth().height(if (spec.apple) 0.5.dp else 1.dp).background(if (spec.apple) AppleColors.separator else MacColors.hairline))
        val rowModifier = if (spec.filterRowScrolls) Modifier.horizontalScroll(rememberScrollState()) else Modifier.fillMaxWidth()
        Row(rowModifier.padding(horizontal = spec.d(20f), vertical = spec.d(8f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
            MacSearchField(spec, filter.searchText) { onChange(filter.copy(searchText = it)) }
            MacPill(spec, "Favorites", filter.favoritesOnly) { onChange(filter.copy(favoritesOnly = !filter.favoritesOnly)) }
            MacPill(spec, "Has guide", filter.hasGuideOnly) { onChange(filter.copy(hasGuideOnly = !filter.hasGuideOnly)) }
            MacMenuPill(spec, "Region", filter.region, index.region(filter.region.orEmpty())?.name, "All Regions", { repository.regionOptions(filter) }) {
                onChange(filter.copy(region = it, country = null, subdivision = null))
            }
            Box {
                MacPill(spec, menuTitle(spec, countryName?.let { "Country: $it" } ?: "Country"), filter.country != null, Modifier.testTag("pill-country")
                    .semantics { contentDescription = "Country filter" }, chevron = true) { countryOpen = true }
                if (countryOpen) MacCountryPicker(spec, countries, filter.country, onPick = {
                    onChange(filter.copy(country = it, subdivision = null)); countryOpen = false
                }, onDismiss = { countryOpen = false })
            }
            MacMenuPill(spec, "Category", filter.category, catalog.categories.firstOrNull { it.id == filter.category }?.name, "All Categories", { repository.categoryOptions(filter) }) {
                onChange(filter.copy(category = it))
            }
            MacMenuPill(spec, "Language", filter.language, directory.languages.firstOrNull { it.code == filter.language }?.name, "All Languages", { repository.languageOptions(filter) }) {
                onChange(filter.copy(language = it))
            }
            MacPill(spec, "Hide unavailable", filter.hideUnavailable) { onChange(filter.copy(hideUnavailable = !filter.hideUnavailable)) }
            if (!spec.filterRowScrolls) Spacer(Modifier.weight(1f)) else Spacer(Modifier.width(spec.d(6f)))
            Text("${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels", color = Color.White.copy(alpha = .6f), fontSize = spec.t(12.5f), maxLines = 1)
            Box(Modifier.sizeIn(minWidth = maxOf(spec.d(28f), spec.minTarget), minHeight = maxOf(spec.d(28f), spec.minTarget)).clip(CircleShape).clickable(onClick = onSettings)
                .semantics { contentDescription = "Settings" }, contentAlignment = Alignment.Center) {
                Icon(Icons.Filled.Settings, null, tint = Color.White.copy(alpha = .7f), modifier = Modifier.size(spec.d(16f)))
            }
        }
        Box(Modifier.fillMaxWidth().height(if (spec.apple) 0.5.dp else 1.dp).background(if (spec.apple) AppleColors.separator else MacColors.hairline))
    }
}

private fun menuTitle(spec: MacSpec, title: String) = (if (title.length > 24) title.take(23) + "…" else title) + if (spec.apple) "" else " ▾"

@Composable
internal fun MacPill(spec: MacSpec, label: String, active: Boolean, modifier: Modifier = Modifier, chevron: Boolean = false, onClick: () -> Unit) {
    val focus = remember { MutableInteractionSource() }
    val focused by focus.collectIsFocusedAsState()
    Box(modifier.heightIn(min = spec.minTarget).clickable(interactionSource = focus, indication = null, onClick = onClick), contentAlignment = Alignment.Center) {
        Row(Modifier.then(if (spec.focusRings && focused) Modifier.border(spec.d(2f), MacColors.teal, CircleShape) else Modifier)
            .clip(spec.buttonShape()).background(spec.buttonFill(active))
            .padding(horizontal = spec.d(12f), vertical = spec.d(if (spec.apple) 8f else 6f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(4f))) {
            if (spec.apple && active && !chevron) Icon(Icons.Filled.Check, null, tint = Color.White, modifier = Modifier.size(spec.d(14f)))
            Text(label, color = spec.buttonText(active), fontSize = spec.t(12.5f), fontWeight = FontWeight.Medium, maxLines = 1)
            if (spec.apple && chevron) Icon(Icons.Filled.UnfoldMore, null, tint = Color.White.copy(alpha = .7f), modifier = Modifier.size(spec.d(14f)))
        }
    }
}

@Composable
private fun MacMenuPill(spec: MacSpec, label: String, selected: String?, selectedName: String?, allLabel: String, options: () -> List<FilterOption>, onSelect: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val rows = if (open) options() else emptyList()
    Box {
        MacPill(spec, menuTitle(spec, if (selected == null) label else "$label: ${selectedName ?: selected}"), selected != null, chevron = true) { open = true }
        if (open) Popup(offset = IntOffset(0, with(LocalDensity.current) { spec.d(34f).roundToPx() }), onDismissRequest = { open = false }, properties = PopupProperties(focusable = true)) {
            LazyColumn(Modifier.width(spec.d(260f)).heightIn(max = spec.d(380f)).clip(RoundedCornerShape(spec.d(8f))).background(spec.popoverColor)
                .border(1.dp, Color.White.copy(alpha = .1f), RoundedCornerShape(spec.d(8f))).padding(vertical = spec.d(5f))) {
                item { MenuRow(spec, allLabel) { onSelect(null); open = false } }
                itemsIndexed(rows, key = { _, o -> o.code }) { _, option -> MenuRow(spec, "${option.name} (${option.count})") { onSelect(option.code); open = false } }
            }
        }
    }
}

@Composable
private fun MenuRow(spec: MacSpec, label: String, onClick: () -> Unit) {
    Text(label, Modifier.fillMaxWidth().heightIn(min = spec.minTarget).clickable(onClick = onClick).padding(horizontal = spec.d(12f), vertical = spec.d(4f)),
        fontSize = spec.t(13f), color = Color.White, maxLines = 1)
}

@Composable
private fun MacSearchField(spec: MacSpec, text: String, onChange: (String) -> Unit) {
    Row(Modifier.widthIn(min = spec.d(180f), max = spec.d(300f)).width(spec.d(300f)).heightIn(min = maxOf(spec.d(30f), spec.minTarget))
        .clip(RoundedCornerShape(spec.d(if (spec.apple) 10f else 8f))).background(if (spec.apple) AppleColors.fill else MacColors.searchFill).padding(horizontal = spec.d(10f)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(6f))) {
        Icon(Icons.Filled.Search, null, tint = Color.White.copy(alpha = .5f), modifier = Modifier.size(spec.d(15f)))
        Box(Modifier.weight(1f)) {
            if (text.isEmpty()) Text("Search channels", color = Color.White.copy(alpha = .35f), fontSize = spec.t(13f), maxLines = 1)
            BasicTextField(text, onChange, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
                cursorBrush = SolidColor(MacColors.teal), modifier = Modifier.fillMaxWidth().semantics { contentDescription = "Search channels" })
        }
    }
}

@Composable
private fun MacGrid(spec: MacSpec, rows: List<Channel>, playingId: String?, favorites: List<String>, repository: AntennaRepository, routingActive: Boolean,
    programs: Map<String, List<GuideProgram>>, clock: Long, state: LazyListState, onPlay: (Channel) -> Unit, onFavorite: (String) -> Unit, modifier: Modifier) {
    val axisStart = clock / HALF_HOUR * HALF_HOUR
    val density = LocalDensity.current
    val slotPx = with(density) { spec.slotWidth.toPx() }
    var offsetX by remember { mutableFloatStateOf(0f) }
    val maxOffset = slotPx * (AXIS_SPAN / HALF_HOUR)
    val hScroll = rememberScrollableState { delta -> val old = offsetX; offsetX = (offsetX - delta).coerceIn(0f, maxOffset); old - offsetX }
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    val focusFirst = remember { FocusRequester() }
    Column(modifier.fillMaxWidth().background(spec.gridColor).scrollable(hScroll, Orientation.Horizontal)) {
        TimeAxis(spec, axisStart, clock, offsetX, slotPx)
        Box(Modifier.weight(1f)) {
            LazyColumn(Modifier.fillMaxSize().testTag("guide-list"), state = state) {
                itemsIndexed(rows, key = { _, c -> c.id }) { i, channel ->
                    val playing = channel.id == playingId
                    val interaction = remember { MutableInteractionSource() }
                    val focused by interaction.collectIsFocusedAsState()
                    Row(Modifier.fillMaxWidth().height(spec.rowHeight)
                        .then(if (spec.focusRings && playing) Modifier.focusRequester(focusFirst) else Modifier)
                        .then(if (spec.focusRings) Modifier.focusable(interactionSource = interaction) else Modifier)
                        .clickable(interactionSource = interaction, indication = null) { onPlay(channel) }
                        .then(if (spec.focusRings && focused) Modifier.border(spec.d(2f), MacColors.teal, RoundedCornerShape(spec.d(6f))) else Modifier)
                        .testTag("guide-row-${channel.id}")) {
                        ChannelCell(spec, channel, playing, channel.id in favorites, repository, routingActive, catalog.countries.firstOrNull { it.code == (directory.details[channel.id]?.country ?: channel.country) }?.flag.orEmpty(),
                            catalog.categories.firstOrNull { it.id == channel.categories.firstOrNull() }?.name, onFavorite)
                        ProgramStrip(spec, i, repository.hasGuide(channel), programs[channel.id].orEmpty(), axisStart, clock, offsetX, slotPx, Modifier.weight(1f).fillMaxHeight())
                    }
                }
            }
            NowLine(spec, axisStart, clock, offsetX, slotPx)
        }
    }
    if (spec.focusRings) LaunchedEffect(rows.isNotEmpty(), playingId) {
        if (rows.any { it.id == playingId }) { delay(400); runCatching { focusFirst.requestFocus() } }
    }
}

@Composable
private fun ChannelCell(spec: MacSpec, channel: Channel, playing: Boolean, favorite: Boolean, repository: AntennaRepository, routingActive: Boolean,
    flag: String, category: String?, onFavorite: (String) -> Unit) {
    val unavailable = repository.availability.isUnavailable(channel, routingActive)
    Box(Modifier.width(spec.channelColumnWidth).fillMaxHeight().background(spec.columnColor)
        .drawBehind {
            val inset = if (spec.apple) spec.d(88f).toPx() else 0f
            drawRect(spec.separatorColor, Offset(inset, size.height - 1.dp.toPx()), Size(size.width - inset, if (spec.apple) .5.dp.toPx() else 1.dp.toPx()))
            if (!spec.apple) drawRect(Color.White.copy(alpha = .1f), Offset(size.width - 1.dp.toPx(), 0f), Size(1.dp.toPx(), size.height))
        }) {
        Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(spec.d(38f)).fillMaxHeight().clickable { onFavorite(channel.id) }.semantics {
                contentDescription = if (favorite) "Remove ${channel.name} from favorites" else "Add ${channel.name} to favorites"
            }, contentAlignment = Alignment.Center) {
                Text(if (favorite) "★" else "☆", color = if (favorite) MacColors.teal else Color.White.copy(alpha = .6f), fontSize = spec.t(15f))
            }
            MacLogo(spec, channel)
            Column(Modifier.weight(1f).padding(start = spec.d(10f), end = spec.d(18f)), verticalArrangement = Arrangement.spacedBy(spec.d(2f))) {
                Text(channel.name, color = if (unavailable) Color.White.copy(alpha = .6f) else Color.White, fontSize = if (unavailable) spec.t(11f) else spec.t(13f),
                    fontWeight = if (unavailable) FontWeight.Normal else FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val quality = channel.streams.maxOfOrNull { it.qualityLines }?.takeIf { it > 0 }?.let { "${it}p" }
                val sub = listOf(flag, if (unavailable) "Unavailable" else listOfNotNull(category, quality).joinToString(" · ")).filter { it.isNotEmpty() }.joinToString(" ")
                Text(sub, color = spec.secondaryText, fontSize = spec.t(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (playing) Box(Modifier.align(Alignment.CenterEnd).padding(end = spec.d(8f)).size(spec.d(6f)).clip(CircleShape).background(MacColors.teal))
    }
}

@Composable
private fun MacLogo(spec: MacSpec, channel: Channel) {
    var loaded by remember(channel.logoUrl) { mutableStateOf(false) }
    Box(Modifier.size(spec.logoSize).clip(RoundedCornerShape(spec.d(if (spec.apple) 9f else 6f))).background(if (loaded) Color.White.copy(alpha = .92f) else Color.White.copy(alpha = .16f)),
        contentAlignment = Alignment.Center) {
        if (!loaded) Text(channel.name.firstOrNull()?.uppercaseChar()?.toString().orEmpty(), color = Color.White, fontSize = spec.t(15f), fontWeight = FontWeight.Bold)
        AsyncImage(channel.logoUrl, null, Modifier.fillMaxSize().padding(spec.d(3f)), contentScale = ContentScale.Fit, onSuccess = { loaded = true }, onError = { loaded = false })
    }
}

@Composable
private fun ProgramStrip(spec: MacSpec, row: Int, hasGuide: Boolean, programs: List<GuideProgram>, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float, modifier: Modifier) {
    val density = LocalDensity.current
    BoxWithConstraints(modifier.clipToBounds().background(if (row % 2 == 1) spec.alternateColor else Color.Transparent)
        .drawBehind { if (!spec.apple) drawRect(spec.separatorColor, Offset(0f, size.height - 1.dp.toPx()), Size(size.width, 1.dp.toPx())) }) {
        val widthPx = with(density) { maxWidth.toPx() }
        fun x(t: Long) = (t - axisStart).toFloat() / HALF_HOUR * slotPx - offsetX
        val visible = programs.filter { x(it.stopMillis) > 0 && x(it.startMillis) < widthPx }
        val emptyStyle = Modifier.align(Alignment.CenterStart).padding(start = spec.d(16f))
        if (!hasGuide) Text("No program guide for this channel", emptyStyle, color = Color.White.copy(alpha = .46f), fontSize = spec.t(12f), fontStyle = FontStyle.Italic)
        else if (visible.isEmpty()) Text("No programs listed for this time", emptyStyle, color = Color.White.copy(alpha = .46f), fontSize = spec.t(12f), fontStyle = FontStyle.Italic)
        visible.forEach { p ->
            val x0 = maxOf(x(p.startMillis), with(density) { -8.dp.toPx() })
            val x1 = minOf(x(p.stopMillis), widthPx + with(density) { 8.dp.toPx() })
            if (x1 - x0 <= 2) return@forEach
            val live = clock >= p.startMillis && clock < p.stopMillis
            val left = with(density) { x0.toDp() } + spec.d(2f)
            val width = with(density) { (x1 - x0).toDp() } - spec.d(4f)
            Column(Modifier.offset(x = left).width(width).fillMaxHeight().padding(vertical = spec.d(4f)).clip(RoundedCornerShape(spec.d(spec.cellRadius)))
                .background(if (live) MacColors.teal.copy(alpha = .24f) else spec.cellColor)
                .padding(start = (with(density) { (-x0).coerceAtLeast(0f).toDp() }) + spec.d(10f), end = spec.d(8f)),
                verticalArrangement = Arrangement.Center) {
                Text(p.title, color = Color.White, fontSize = spec.t(13f), fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val startsBefore = p.startMillis < axisStart
                val label = if (live && startsBefore) "${shortTime(p.startMillis)} – ${timeLabel(p.stopMillis)}"
                    else if (startsBefore || isNoonOrMidnight(p.startMillis)) timeLabel(p.startMillis) else shortTime(p.startMillis)
                Text(label, color = spec.secondaryText, fontSize = spec.t(11f), maxLines = 1)
            }
        }
    }
}

@Composable
private fun TimeAxis(spec: MacSpec, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float) {
    val density = LocalDensity.current
    Row(Modifier.fillMaxWidth().height(spec.axisHeight).background(spec.axisColor)
        .drawBehind { drawRect(Color.White.copy(alpha = .1f), Offset(0f, size.height - 1.dp.toPx()), Size(size.width, 1.dp.toPx())) }) {
        Box(Modifier.width(spec.channelColumnWidth).fillMaxHeight()) {
            Text("Today", Modifier.padding(start = spec.d(16f), top = spec.d(8f)), color = Color.White.copy(alpha = .7f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxHeight().clipToBounds()) {
            val widthPx = with(density) { maxWidth.toPx() }
            val first = (offsetX / slotPx).toInt()
            val last = ((offsetX + widthPx) / slotPx).toInt() + 1
            for (s in first..last) {
                val t = axisStart + s * HALF_HOUR
                val x = with(density) { (s * slotPx - offsetX).toDp() }
                val label = if (s == 0 || isNoonOrMidnight(t)) timeLabel(t) else shortTime(t)
                Text(label, Modifier.offset(x = x + spec.d(8f), y = spec.d(8f)), color = Color.White.copy(alpha = .7f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
                Box(Modifier.offset(x = x).align(Alignment.BottomStart).width(1.dp).height(spec.d(8f)).background(Color.White.copy(alpha = .12f)))
            }
            val nx = with(density) { ((clock - axisStart).toFloat() / HALF_HOUR * slotPx - offsetX).toDp() }
            if (nx >= 0.dp) Box(Modifier.align(Alignment.BottomStart).offset(x = nx - spec.d(4f)).size(spec.d(8f)).clip(CircleShape).background(spec.nowColor))
        }
    }
}

@Composable
private fun NowLine(spec: MacSpec, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float) {
    val density = LocalDensity.current
    val nx = with(density) { ((clock - axisStart).toFloat() / HALF_HOUR * slotPx - offsetX).toDp() }
    if (nx >= 0.dp) Box(Modifier.fillMaxHeight().offset(x = spec.channelColumnWidth + nx - 1.dp).width(2.dp).background(spec.nowColor))
}

private fun factsLine(repository: AntennaRepository, c: Channel): String {
    val catalog = repository.catalog.value
    val details = repository.directory.value.details[c.id]
    val code = details?.country ?: c.country
    val parts = mutableListOf<String>()
    val country = catalog.countries.firstOrNull { it.code == code }
    if (country != null) parts += "${country.flag} ${country.name}".trim() else if (code != null) parts += code
    catalog.categories.firstOrNull { it.id == c.categories.firstOrNull() }?.name?.let { parts += it }
    details?.languages?.takeIf { it.isNotEmpty() }?.let { langs -> parts += langs.take(2).joinToString(", ") { it.name } }
    c.streams.maxOfOrNull { it.qualityLines }?.takeIf { it > 0 }?.let { parts += "${it}p" }
    return parts.joinToString(" · ")
}

private fun isNoonOrMidnight(t: Long): Boolean {
    val cal = Calendar.getInstance().apply { timeInMillis = t }
    return cal.get(Calendar.MINUTE) == 0 && cal.get(Calendar.HOUR_OF_DAY) % 12 == 0
}

internal fun timeLabel(millis: Long): String = SimpleDateFormat("h:mm a", Locale.US).format(Date(millis))
private fun shortTime(millis: Long): String = SimpleDateFormat("h:mm", Locale.US).format(Date(millis))
