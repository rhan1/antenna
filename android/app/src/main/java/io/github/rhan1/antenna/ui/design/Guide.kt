package io.github.rhan1.antenna.ui.design

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.rememberScrollableState
import androidx.compose.foundation.gestures.scrollable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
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
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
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
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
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
import io.github.rhan1.antenna.ui.channelCountry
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
fun AntennaApp(model: AntennaViewModel, activity: Activity) {
    val spec = remember { Spec() }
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
    var showSwipeHint by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(fullScreen) {
        showSwipeHint = fullScreen && !model.prefs.fullScreenSwipeHintShown
        if (showSwipeHint) {
            model.prefs.fullScreenSwipeHintShown = true
            delay(6000)
            showSwipeHint = false
        }
    }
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
        Player(spec, model.player, current, nowNextText, barChannels, current?.id in favorites, fullScreen, docked,
            onPlay = model::play, onGuide = { fullScreen = false }, onToggleFavorite = { current?.let { model.toggleFavorite(it.id) } },
            onToggleFullScreen = { fullScreen = !fullScreen }, onToggleMute = model::toggleMute,
            onPrevious = { adjacent(-1) }, onNext = { adjacent(1) }, modifier = modifier, showSwipeHint = showSwipeHint)
    }
    Surface(Modifier.fillMaxSize(), color = spec.windowColor, contentColor = AntennaColors.white) {
    CompositionLocalProvider(LocalTextStyle provides LocalTextStyle.current.copy(fontFamily = if (Terminal.on) FontFamily.Monospace else LocalTextStyle.current.fontFamily)) {
        when {
            settingsOpen -> Settings(spec, model.router) { settingsOpen = false }
            fullScreen -> picture(Modifier.fillMaxSize(), false)
            else -> BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
                val stackHeader = maxWidth < 1200.dp
                val pictureWidth = minOf(spec.pictureWidth, maxWidth - 40.dp)
                val header: @Composable (Modifier) -> Unit = { modifier ->
                    GuideHeader(spec, repository, current, now, programs, clock, current?.id in favorites,
                        onFavorite = { current?.let { model.toggleFavorite(it.id) } }, onFullScreen = { fullScreen = true }, modifier)
                }
                Column(Modifier.fillMaxSize()) {
                    if (stackHeader) {
                        Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            picture(Modifier.size(pictureWidth, pictureWidth * 9f / 16f).clip(cornerShape(12.dp)), true)
                            header(Modifier.fillMaxWidth().height(spec.pictureHeight))
                        }
                    } else {
                        Row(Modifier.padding(start = 20.dp, end = 20.dp, top = 16.dp).height(spec.pictureHeight)) {
                            picture(Modifier.size(spec.pictureWidth, spec.pictureHeight).clip(cornerShape(12.dp)), true)
                            Spacer(Modifier.width(24.dp))
                            header(Modifier.weight(1f).fillMaxHeight())
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    FilterBar(spec, repository, filter, rows.size, model.prefs::setFilter) { settingsOpen = true }
                    Spacer(Modifier.height(8.dp))
                    GuideGrid(spec, rows, current?.id, favorites, repository, routingActive, programs, clock, list, model::play, model::toggleFavorite, Modifier.weight(1f))
                }
            }
        }
    }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GuideHeader(spec: Spec, repository: AntennaRepository, current: Channel?, now: GuideProgram?, programs: Map<String, List<GuideProgram>>,
    clock: Long, isFavorite: Boolean, onFavorite: () -> Unit, onFullScreen: () -> Unit, modifier: Modifier) {
    BoxWithConstraints(modifier) {
        val upNextWidth = (maxWidth * .34f).coerceIn(spec.d(170f), spec.d(250f))
        Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.spacedBy(spec.d(20f))) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                if (current != null) {
                    Text(current.name, fontSize = spec.t(24f), fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (now != null) {
                        Text("${now.title} · ${timeLabel(now.startMillis)} – ${timeLabel(now.stopMillis)}", color = AntennaColors.teal,
                            fontSize = spec.t(15f), fontWeight = FontWeight.Medium, maxLines = 2)
                        now.description?.takeIf { it.isNotBlank() }?.let {
                            Text(it, color = AntennaColors.white.copy(alpha = .7f), fontSize = spec.t(13f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    val facts = factsLine(repository, current)
                    if (facts.isNotEmpty()) Text(facts, color = AntennaColors.white.copy(alpha = .85f), fontSize = spec.t(13f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    FlowRow(Modifier.padding(top = spec.d(4f)), horizontalArrangement = Arrangement.spacedBy(spec.d(10f)), verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                        HeaderButton(spec, if (isFavorite) "Favorited" else "Favorite", onFavorite, active = isFavorite) {
                            Icon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder, null, tint = if (isFavorite) Color.Black else AntennaColors.white, modifier = Modifier.size(spec.d(14f)))
                        }
                        HeaderButton(spec, "Full screen", onFullScreen) { Icon(Icons.Filled.OpenInFull, null, tint = AntennaColors.white, modifier = Modifier.size(spec.d(13f))) }
                    }
                } else Text("Nothing playing", color = AntennaColors.white.copy(alpha = .6f), fontSize = spec.t(20f), fontWeight = FontWeight.SemiBold)
            }
            Column(Modifier.width(upNextWidth).fillMaxHeight().clip(cornerShape(spec.d(12f))).background(spec.panelColor).padding(spec.d(16f)),
                verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                Text("UP NEXT", color = AntennaColors.white.copy(alpha = .55f), fontSize = spec.t(12f), fontWeight = FontWeight.SemiBold)
                if (current != null && repository.hasGuide(current)) {
                    val upcoming = programs[current.id].orEmpty().filter { it.startMillis > clock }.sortedBy { it.startMillis }.take(3)
                    if (upcoming.isEmpty()) Text("No more programs listed", color = AntennaColors.white.copy(alpha = .5f), fontSize = spec.t(13f))
                    upcoming.forEach { p ->
                        Row(horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                            Text(timeLabel(p.startMillis), color = AntennaColors.white.copy(alpha = .85f), fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
                            Text(p.title, fontSize = spec.t(13f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                } else Text("No program guide for this channel", color = AntennaColors.white.copy(alpha = .5f), fontSize = spec.t(13f))
            }
        }
    }
}

@Composable
private fun HeaderButton(spec: Spec, label: String, onClick: () -> Unit, active: Boolean = false, icon: @Composable () -> Unit) {
    Box(Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(onClick = onClick), contentAlignment = Alignment.Center) {
        Row(Modifier.nativeSurface(active).padding(horizontal = spec.d(12f), vertical = spec.d(8f)),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(5f))) {
            icon()
            Text(spec.label(label), color = spec.buttonText(active), fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
        }
    }
}

@Composable
private fun FilterBar(spec: Spec, repository: AntennaRepository, filter: GuideFilterState, count: Int, onChange: (GuideFilterState) -> Unit, onSettings: () -> Unit) {
    var countryOpen by remember { mutableStateOf(false) }
    val catalog by repository.catalog.collectAsState()
    val index by repository.index.collectAsState()
    val directory by repository.directory.collectAsState()
    val countries = remember(catalog, index, filter.region) { repository.countryOptions(filter) }
    val countryName = countries.firstOrNull { it.code == filter.country }?.name ?: catalog.countries.firstOrNull { it.code == filter.country }?.name ?: filter.country
    val option = FilterBarOption.style
    val countText = "${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels"
    if (option != null) {
        // Options A–C: every control (search, buttons, gear) draws the same UNIFORM_CONTROL_HEIGHT surface with the
        // same 8 dp corners, centered on one line; each keeps a 48 dp touch area around it.
        val uniform: Dp = UNIFORM_CONTROL_HEIGHT
        val buttons: @Composable () -> Unit = {
                NativeButton(spec, "Favorites", filter.favoritesOnly, surfaceHeight = uniform) { onChange(filter.copy(favoritesOnly = !filter.favoritesOnly)) }
                NativeButton(spec, "Has guide", filter.hasGuideOnly, surfaceHeight = uniform) { onChange(filter.copy(hasGuideOnly = !filter.hasGuideOnly)) }
                MenuPill(spec, "Region", filter.region, index.region(filter.region.orEmpty())?.name, "All Regions", { repository.regionOptions(filter) }, uniform) {
                    onChange(filter.copy(region = it, country = null, subdivision = null))
                }
                Box {
                    NativeButton(spec, menuTitle(countryName?.let { "Country: $it" } ?: "Country"), filter.country != null, Modifier.testTag("pill-country")
                        .semantics { contentDescription = "Country filter" }, chevron = true, surfaceHeight = uniform) { countryOpen = true }
                    if (countryOpen) CountryPicker(spec, countries, filter.country, onPick = {
                        onChange(filter.copy(country = it, subdivision = null)); countryOpen = false
                    }, onDismiss = { countryOpen = false })
                }
                MenuPill(spec, "Category", filter.category, catalog.categories.firstOrNull { it.id == filter.category }?.name, "All Categories", { repository.categoryOptions(filter) }, uniform) {
                    onChange(filter.copy(category = it))
                }
                MenuPill(spec, "Language", filter.language, directory.languages.firstOrNull { it.code == filter.language }?.name, "All Languages", { repository.languageOptions(filter) }, uniform) {
                    onChange(filter.copy(language = it))
                }
                NativeButton(spec, "Hide unavailable", filter.hideUnavailable, surfaceHeight = uniform) { onChange(filter.copy(hideUnavailable = !filter.hideUnavailable)) }
        }
        val gear: @Composable () -> Unit = {
            Box(Modifier.size(spec.minTarget).clickable(onClick = onSettings).semantics { contentDescription = "Settings" }, contentAlignment = Alignment.Center) {
                Box(Modifier.size(uniform).nativeSurface().testTag("filter-gear-surface"), contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.Settings, null, tint = AntennaColors.white.copy(alpha = .7f), modifier = Modifier.size(spec.d(16f)))
                }
            }
        }
        val countLabel: @Composable () -> Unit = {
            Text(countText, Modifier.testTag("channel-count"), color = AntennaColors.white.copy(alpha = .6f), fontSize = spec.t(12.5f), maxLines = 1)
        }
        Column(Modifier.fillMaxWidth().background(spec.stripColor)) {
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
            if (option == 'C') {
                Row(Modifier.fillMaxWidth().padding(start = spec.d(20f), end = spec.d(12f), top = spec.d(4f)), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                    UniformSearchField(spec, filter.searchText, "Search channels", null, Modifier.weight(1f)) { onChange(filter.copy(searchText = it)) }
                    countLabel()
                    gear()
                }
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(start = spec.d(20f), end = spec.d(20f), bottom = spec.d(4f)),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) { buttons() }
            } else {
                Row(Modifier.fillMaxWidth().padding(start = spec.d(20f), end = spec.d(12f), top = spec.d(8f), bottom = spec.d(8f)),
                    verticalAlignment = Alignment.CenterVertically) {
                    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                        // A: the count is the search field's placeholder (and its trailing note while typing). B: it is in the grid header.
                        UniformSearchField(spec, filter.searchText, if (option == 'A') "Search $countText" else "Search channels",
                            if (option == 'A') countText else null, Modifier.width(spec.d(300f))) { onChange(filter.copy(searchText = it)) }
                        buttons()
                    }
                    Spacer(Modifier.width(spec.d(8f)))
                    gear()
                }
            }
            Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
        }
        return
    }
    Column(Modifier.fillMaxWidth().background(spec.stripColor)) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
        val rowModifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
        Row(rowModifier.padding(horizontal = spec.d(20f), vertical = spec.d(8f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
            SearchField(spec, filter.searchText) { onChange(filter.copy(searchText = it)) }
            NativeButton(spec, "Favorites", filter.favoritesOnly) { onChange(filter.copy(favoritesOnly = !filter.favoritesOnly)) }
            NativeButton(spec, "Has guide", filter.hasGuideOnly) { onChange(filter.copy(hasGuideOnly = !filter.hasGuideOnly)) }
            MenuPill(spec, "Region", filter.region, index.region(filter.region.orEmpty())?.name, "All Regions", { repository.regionOptions(filter) }) {
                onChange(filter.copy(region = it, country = null, subdivision = null))
            }
            Box {
                NativeButton(spec, menuTitle(countryName?.let { "Country: $it" } ?: "Country"), filter.country != null, Modifier.testTag("pill-country")
                    .semantics { contentDescription = "Country filter" }, chevron = true) { countryOpen = true }
                if (countryOpen) CountryPicker(spec, countries, filter.country, onPick = {
                    onChange(filter.copy(country = it, subdivision = null)); countryOpen = false
                }, onDismiss = { countryOpen = false })
            }
            MenuPill(spec, "Category", filter.category, catalog.categories.firstOrNull { it.id == filter.category }?.name, "All Categories", { repository.categoryOptions(filter) }) {
                onChange(filter.copy(category = it))
            }
            MenuPill(spec, "Language", filter.language, directory.languages.firstOrNull { it.code == filter.language }?.name, "All Languages", { repository.languageOptions(filter) }) {
                onChange(filter.copy(language = it))
            }
            NativeButton(spec, "Hide unavailable", filter.hideUnavailable) { onChange(filter.copy(hideUnavailable = !filter.hideUnavailable)) }
            Spacer(Modifier.width(spec.d(6f)))
            Text("${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels", Modifier.testTag("channel-count"), color = AntennaColors.white.copy(alpha = .6f), fontSize = spec.t(12.5f), maxLines = 1)
            Box(Modifier.sizeIn(minWidth = maxOf(spec.d(28f), spec.minTarget), minHeight = maxOf(spec.d(28f), spec.minTarget)).nativeSurface().clickable(onClick = onSettings)
                .semantics { contentDescription = "Settings" }, contentAlignment = Alignment.Center) {
                Icon(Icons.Filled.Settings, null, tint = AntennaColors.white.copy(alpha = .7f), modifier = Modifier.size(spec.d(16f)))
            }
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
    }
}

private fun menuTitle(title: String) = (if (title.length > 24) title.take(23) + "…" else title)

@Composable
internal fun NativeButton(spec: Spec, label: String, active: Boolean, modifier: Modifier = Modifier, chevron: Boolean = false, surfaceHeight: Dp? = null, onClick: () -> Unit) {
    val focus = remember { MutableInteractionSource() }
    Box(modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(interactionSource = focus, indication = null, onClick = onClick), contentAlignment = Alignment.Center) {
        Row((if (surfaceHeight != null) Modifier.height(surfaceHeight) else Modifier)
            .nativeSurface(active)
            .padding(horizontal = spec.d(12f), vertical = if (surfaceHeight != null) 0.dp else spec.d(8f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(4f))) {
            Text(spec.label(label), color = spec.buttonText(active), fontSize = spec.t(12.5f), fontWeight = FontWeight.Medium, maxLines = 1)
            if (chevron) Icon(Icons.Filled.UnfoldMore, null, tint = spec.buttonText(active), modifier = Modifier.size(spec.d(14f)))
        }
    }
}

@Composable
private fun MenuPill(spec: Spec, label: String, selected: String?, selectedName: String?, allLabel: String, options: () -> List<FilterOption>, surfaceHeight: Dp? = null, onSelect: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val rows = if (open) options() else emptyList()
    Box {
        NativeButton(spec, menuTitle(if (selected == null) label else "$label: ${selectedName ?: selected}"), selected != null, chevron = true, surfaceHeight = surfaceHeight) { open = true }
        if (open) Popup(offset = IntOffset(0, with(LocalDensity.current) { spec.d(34f).roundToPx() }), onDismissRequest = { open = false }, properties = PopupProperties(focusable = true)) {
            LazyColumn(Modifier.width(spec.d(260f)).heightIn(max = spec.d(380f)).clip(cornerShape(spec.d(8f))).background(spec.popoverColor)
                .border(1.dp, AntennaColors.white.copy(alpha = .1f), cornerShape(spec.d(8f))).padding(vertical = spec.d(5f))) {
                item { MenuRow(spec, allLabel, selected == null) { onSelect(null); open = false } }
                itemsIndexed(rows, key = { _, o -> o.code }) { _, option -> MenuRow(spec, "${option.name} (${option.count})", selected == option.code) { onSelect(option.code); open = false } }
            }
        }
    }
}

@Composable
private fun MenuRow(spec: Spec, label: String, selected: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(onClick = onClick).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(label, Modifier.weight(1f), fontSize = spec.t(13f), color = AntennaColors.white, maxLines = 1)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = AntennaColors.teal, modifier = Modifier.size(14.dp))
    }
}

@Composable
private fun SearchField(spec: Spec, text: String, onChange: (String) -> Unit) {
    Row(Modifier.widthIn(min = spec.d(180f), max = spec.d(300f)).width(spec.d(300f)).heightIn(min = maxOf(spec.d(30f), spec.minTarget))
        .clip(cornerShape(spec.d(10f))).background(AntennaColors.fill).padding(horizontal = spec.d(10f)),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(6f))) {
        Icon(Icons.Filled.Search, null, tint = AntennaColors.white.copy(alpha = .5f), modifier = Modifier.size(spec.d(15f)))
        Box(Modifier.weight(1f)) {
            BasicTextField(text, onChange, singleLine = true, textStyle = TextStyle(color = AntennaColors.white, fontSize = spec.t(13f), fontFamily = if (Terminal.on) FontFamily.Monospace else null),
                cursorBrush = SolidColor(AntennaColors.teal), modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp).semantics { contentDescription = "Search channels" },
                decorationBox = { inner -> Box(contentAlignment = Alignment.CenterStart) {
                    if (text.isEmpty()) Text("Search channels", color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f), maxLines = 1)
                    inner()
                } })
        }
    }
}

/** Review option for the filter row (`--es filterbar A|B|C`); null = today's row. */
internal object FilterBarOption { var style: Char? = null }

/** The visible height shared by the search field, the filter buttons and the gear in options A–C. */
private val UNIFORM_CONTROL_HEIGHT = 36.dp

@Composable
private fun UniformSearchField(spec: Spec, text: String, placeholder: String, trailing: String?, modifier: Modifier, onChange: (String) -> Unit) {
    val focus = remember { FocusRequester() }
    Box(modifier.defaultMinSize(minHeight = spec.minTarget).clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { focus.requestFocus() },
        contentAlignment = Alignment.Center) {
        Row(Modifier.fillMaxWidth().height(UNIFORM_CONTROL_HEIGHT).nativeSurface().testTag("filter-search-surface").padding(horizontal = spec.d(10f)),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(6f))) {
            Icon(Icons.Filled.Search, null, tint = AntennaColors.white.copy(alpha = .5f), modifier = Modifier.size(spec.d(15f)))
            BasicTextField(text, onChange, singleLine = true, textStyle = TextStyle(color = AntennaColors.white, fontSize = spec.t(13f), fontFamily = if (Terminal.on) FontFamily.Monospace else null),
                cursorBrush = SolidColor(AntennaColors.teal), modifier = Modifier.weight(1f).focusRequester(focus).semantics { contentDescription = "Search channels" },
                decorationBox = { inner -> Box(contentAlignment = Alignment.CenterStart) {
                    if (text.isEmpty()) Text(placeholder, color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f), maxLines = 1)
                    inner()
                } })
            if (trailing != null && text.isNotEmpty()) Text(trailing, color = AntennaColors.tertiaryLabel, fontSize = spec.t(12f), maxLines = 1)
        }
    }
}

@Composable
private fun GuideGrid(spec: Spec, rows: List<Channel>, playingId: String?, favorites: List<String>, repository: AntennaRepository, routingActive: Boolean,
    programs: Map<String, List<GuideProgram>>, clock: Long, state: LazyListState, onPlay: (Channel) -> Unit, onFavorite: (String) -> Unit, modifier: Modifier) {
    val axisStart = clock / HALF_HOUR * HALF_HOUR
    val density = LocalDensity.current
    val slotPx = with(density) { spec.slotWidth.toPx() }
    var offsetX by remember { mutableFloatStateOf(0f) }
    val maxOffset = slotPx * (AXIS_SPAN / HALF_HOUR)
    val hScroll = rememberScrollableState { delta -> val old = offsetX; offsetX = (offsetX - delta).coerceIn(0f, maxOffset); old - offsetX }
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    Column(modifier.fillMaxWidth().background(spec.gridColor).scrollable(hScroll, Orientation.Horizontal)) {
        TimeAxis(spec, axisStart, clock, offsetX, slotPx, rows.size)
        Box(Modifier.weight(1f)) {
            LazyColumn(Modifier.fillMaxSize().testTag("guide-list"), state = state) {
                itemsIndexed(rows, key = { _, c -> c.id }) { _, channel ->
                    val playing = channel.id == playingId
                    val interaction = remember { MutableInteractionSource() }
                    Row(Modifier.fillMaxWidth().height(spec.rowHeight)
                        .clickable(interactionSource = interaction, indication = null) { onPlay(channel) }
                        .testTag("guide-row-${channel.id}").semantics {
                            channelCountry = directory.details[channel.id]?.country ?: channel.country.orEmpty()
                        }) {
                        ChannelCell(spec, channel, playing, channel.id in favorites, repository, routingActive, catalog.countries.firstOrNull { it.code == (directory.details[channel.id]?.country ?: channel.country) }?.flag.orEmpty(),
                            catalog.categories.firstOrNull { it.id == channel.categories.firstOrNull() }?.name, onFavorite)
                        ProgramStrip(spec, repository.hasGuide(channel), programs[channel.id].orEmpty(), axisStart, clock, offsetX, slotPx, Modifier.weight(1f).fillMaxHeight())
                    }
                }
            }
            NowLine(spec, axisStart, clock, offsetX, slotPx)
        }
    }

}

@Composable
private fun ChannelCell(spec: Spec, channel: Channel, playing: Boolean, favorite: Boolean, repository: AntennaRepository, routingActive: Boolean,
    flag: String, category: String?, onFavorite: (String) -> Unit) {
    val unavailable = repository.availability.isUnavailable(channel, routingActive)
    Box(Modifier.width(spec.channelColumnWidth).fillMaxHeight().background(spec.columnColor)
        .drawBehind {
            val inset = spec.d(88f).toPx()
            drawRect(spec.separatorColor, Offset(inset, size.height - .5.dp.toPx()), Size(size.width - inset, .5.dp.toPx()))
        }) {
        Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(48.dp).fillMaxHeight().clickable { onFavorite(channel.id) }.semantics {
                contentDescription = if (favorite) "Remove ${channel.name} from favorites" else "Add ${channel.name} to favorites"
            }, contentAlignment = Alignment.Center) {
                Text(if (favorite) "★" else "☆", color = if (favorite) AntennaColors.teal else AntennaColors.white.copy(alpha = .6f), fontSize = spec.t(15f))
            }
            ChannelLogo(spec, channel)
            Column(Modifier.weight(1f).padding(start = spec.d(10f), end = spec.d(18f)), verticalArrangement = Arrangement.spacedBy(spec.d(2f))) {
                Text(channel.name, color = if (unavailable) AntennaColors.white.copy(alpha = .6f) else AntennaColors.white, fontSize = if (unavailable) spec.t(11f) else spec.t(13f),
                    fontWeight = if (unavailable) FontWeight.Normal else FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val quality = channel.streams.maxOfOrNull { it.qualityLines }?.takeIf { it > 0 }?.let { "${it}p" }
                val sub = listOf(flag, if (unavailable) "Unavailable" else listOfNotNull(category, quality).joinToString(" · ")).filter { it.isNotEmpty() }.joinToString(" ")
                Text(sub, color = spec.secondaryText, fontSize = spec.t(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (playing) Box(Modifier.align(Alignment.CenterEnd).padding(end = spec.d(8f)).size(spec.d(6f)).drawBehind { drawCircle(AntennaColors.teal) })
    }
}

/** Three-letter call sign for the terminal look: the initials of the name's words, else its first letters. */
internal fun callSign(name: String): String {
    val words = name.split(' ', '-', '_').filter { w -> w.firstOrNull()?.isLetterOrDigit() == true }
    val initials = words.joinToString("") { it.first().uppercase() }
    return (if (initials.length >= 3) initials else name.filter { it.isLetterOrDigit() }.uppercase()).take(3)
}

@Composable
private fun ChannelLogo(spec: Spec, channel: Channel) {
    if (Terminal.on) {
        Box(Modifier.size(spec.logoSize).border(1.dp, Terminal.dimGreen), contentAlignment = Alignment.Center) {
            Text(callSign(channel.name), color = Terminal.green, fontSize = spec.t(10f), fontWeight = FontWeight.Bold, maxLines = 1)
        }
        return
    }
    var loaded by remember(channel.logoUrl) { mutableStateOf(false) }
    Box(Modifier.size(spec.logoSize).clip(cornerShape(spec.d(9f))).background(if (loaded) AntennaColors.white.copy(alpha = .92f) else AntennaColors.white.copy(alpha = .16f)),
        contentAlignment = Alignment.Center) {
        if (!loaded) Text(channel.name.firstOrNull()?.uppercaseChar()?.toString().orEmpty(), color = AntennaColors.white, fontSize = spec.t(15f), fontWeight = FontWeight.Bold)
        AsyncImage(channel.logoUrl, null, Modifier.fillMaxSize().padding(spec.d(3f)), contentScale = ContentScale.Fit, onSuccess = { loaded = true }, onError = { loaded = false })
    }
}

@Composable
private fun ProgramStrip(spec: Spec, hasGuide: Boolean, programs: List<GuideProgram>, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float, modifier: Modifier) {
    val density = LocalDensity.current
    BoxWithConstraints(modifier.clipToBounds().background(AntennaColors.background).drawBehind {
        drawRect(AntennaColors.separator, Offset(0f, size.height - .5.dp.toPx()), Size(size.width, .5.dp.toPx()))
    }) {
        val widthPx = with(density) { maxWidth.toPx() }
        fun x(t: Long) = (t - axisStart).toFloat() / HALF_HOUR * slotPx - offsetX
        val visible = programs.filter { x(it.stopMillis) > 0 && x(it.startMillis) < widthPx }
        val emptyStyle = Modifier.align(Alignment.CenterStart).padding(start = spec.d(16f))
        if (!hasGuide) Text("No program guide for this channel", emptyStyle, color = AntennaColors.white.copy(alpha = .46f), fontSize = spec.t(12f), fontStyle = FontStyle.Italic)
        else if (visible.isEmpty()) Text("No programs listed for this time", emptyStyle, color = AntennaColors.white.copy(alpha = .46f), fontSize = spec.t(12f), fontStyle = FontStyle.Italic)
        visible.forEach { p ->
            val x0 = maxOf(x(p.startMillis), with(density) { -8.dp.toPx() })
            val x1 = minOf(x(p.stopMillis), widthPx + with(density) { 8.dp.toPx() })
            if (x1 - x0 <= 2) return@forEach
            val live = clock >= p.startMillis && clock < p.stopMillis
            val left = with(density) { x0.toDp() } + spec.d(2f)
            val width = with(density) { (x1 - x0).toDp() } - spec.d(4f)
            Column(Modifier.offset(x = left).width(width).fillMaxHeight().padding(vertical = spec.d(4f)).clip(cornerShape(spec.d(spec.cellRadius)))
                .background(if (live) AntennaColors.teal.copy(alpha = .24f) else spec.cellColor)
                .then(if (Terminal.on) Modifier.drawBehind { drawRect(Terminal.dimGreen, Offset.Zero, Size(1.dp.toPx(), size.height)) } else Modifier)
                .padding(start = (with(density) { (-x0).coerceAtLeast(0f).toDp() }) + spec.d(10f), end = spec.d(8f)),
                verticalArrangement = Arrangement.Center) {
                Text(p.title, color = AntennaColors.white, fontSize = spec.t(13f), fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val startsBefore = p.startMillis < axisStart
                val label = if (live && startsBefore) "${shortTime(p.startMillis)} – ${timeLabel(p.stopMillis)}"
                    // As on the Mac: AM/PM on the first program of the axis (starting at or before it) and at noon/midnight.
                    else if (p.startMillis <= axisStart || isNoonOrMidnight(p.startMillis)) timeLabel(p.startMillis) else shortTime(p.startMillis)
                Text(label, color = spec.secondaryText, fontSize = spec.t(11f), maxLines = 1)
            }
        }
    }
}

@Composable
private fun TimeAxis(spec: Spec, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float, count: Int) {
    val density = LocalDensity.current
    Row(Modifier.fillMaxWidth().height(spec.axisHeight).background(spec.axisColor)
        .drawBehind { drawRect(AntennaColors.separator, Offset(0f, size.height - .5.dp.toPx()), Size(size.width, .5.dp.toPx())) }) {
        Box(Modifier.width(spec.channelColumnWidth).fillMaxHeight()) {
            val today = if (FilterBarOption.style == 'B') "Today · ${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels" else "Today"
            Text(today, Modifier.padding(start = spec.d(16f), top = spec.d(8f)), color = AntennaColors.white.copy(alpha = .7f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxHeight().clipToBounds()) {
            val widthPx = with(density) { maxWidth.toPx() }
            val first = (offsetX / slotPx).toInt()
            val last = ((offsetX + widthPx) / slotPx).toInt() + 1
            for (s in first..last) {
                val t = axisStart + s * HALF_HOUR
                val x = with(density) { (s * slotPx - offsetX).toDp() }
                val label = if (s == 0 || isNoonOrMidnight(t)) timeLabel(t) else shortTime(t)
                Text(label, Modifier.offset(x = x + spec.d(8f), y = spec.d(8f)), color = AntennaColors.white.copy(alpha = .7f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
                Box(Modifier.offset(x = x).align(Alignment.BottomStart).width(1.dp).height(spec.d(8f)).background(AntennaColors.separator))
            }
            val nx = with(density) { ((clock - axisStart).toFloat() / HALF_HOUR * slotPx - offsetX).toDp() }
            if (nx >= 0.dp) Box(Modifier.align(Alignment.BottomStart).offset(x = nx - spec.d(4f)).size(spec.d(8f)).drawBehind { drawCircle(spec.nowColor) })
        }
    }
}

@Composable
private fun NowLine(spec: Spec, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float) {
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
