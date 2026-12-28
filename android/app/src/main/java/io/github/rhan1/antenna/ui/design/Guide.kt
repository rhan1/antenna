package io.github.rhan1.antenna.ui.design

import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.rememberScrollableState
import androidx.compose.foundation.gestures.scrollable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.lifecycle.compose.LifecycleStartEffect
import coil3.compose.AsyncImage
import java.util.concurrent.ConcurrentHashMap
import io.github.rhan1.antenna.LocalIsTv
import io.github.rhan1.antenna.core.LogoContrast
import coil3.toBitmap
import android.graphics.Bitmap
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.DirectoryFilter
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.core.naturalNameComparator
import io.github.rhan1.antenna.core.PopularityWatchRecord
import io.github.rhan1.antenna.core.QualityTier
import io.github.rhan1.antenna.core.effectiveLines
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSchedule
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.data.AvailabilityStore
import io.github.rhan1.antenna.data.CatalogStore
import io.github.rhan1.antenna.data.FilterOption
import io.github.rhan1.antenna.data.hidesRows
import io.github.rhan1.antenna.player.setImmersive
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.ui.channelCountry
import io.github.rhan1.antenna.ui.AntennaViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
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
    // What was picked is saved; everything below shows it with the default country added.
    val pickedFilter by model.prefs.filter.collectAsState()
    val filter = remember(pickedFilter) { pickedFilter.withDefaultCountry() }
    val favorites by model.prefs.favorites.collectAsState()
    val pinned by model.prefs.pins.pinned.collectAsState()
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    val index by repository.index.collectAsState()
    val availabilityRevision by repository.availability.updates.collectAsState()
    val routing by model.routingSettings.settings.collectAsState()
    val current by model.current.collectAsState()
    val showReload by model.showReload.collectAsState()
    val showLoading by model.showLoading.collectAsState()
    var fullScreen by rememberSaveable { mutableStateOf(false) }
    var wallOpen by remember { mutableStateOf(false) }
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    val guideOpen = !fullScreen && !wallOpen && !settingsOpen
    val keepsPlaces = LocalIsTv.current
    val listState = remember(repository) { GuideListState(repository, keepsPlaces) }
    val list = rememberLazyListState()
    val availabilityKey = if (filter.hidesRows || (filter.minQualityLines ?: 0) > 0) availabilityRevision else 0L
    val menuFilter = pickedFilter.copy(searchText = "").withDefaultCountry()
    val menuOptions by produceState(emptyList<FilterOption>() to emptyList<FilterOption>(),
        // The counts need not follow every check: a new count about twice a minute while channels are being checked.
        menuFilter, favorites.takeIf { filter.favoritesOnly }, catalog, directory, index, availabilityKey / 30) {
        value = guideMenuOptions(repository, menuFilter)
    }
    // The catalog the rows were last computed from: an empty list before that is not "no match".
    var rowsCatalog by remember(repository) { mutableStateOf<Any?>(null) }
    var hiddenRows by remember(repository) { mutableStateOf(emptyList<Channel>()) }
    val rows by produceState(emptyList<Channel>(), filter, favorites, catalog, directory, index, availabilityKey, routing, guideOpen) {
        val next = withContext(Dispatchers.Default) { listState.computeRows(filter, favorites, routing, guideOpen) }
        listState.showRows(filter, list)
        value = next
        hiddenRows = listState.hidden
        rowsCatalog = catalog
    }
    val noMatch = rows.isEmpty() && catalog.channels.isNotEmpty() && rowsCatalog === catalog
    val hidden by produceState(0, noMatch, filter, favorites, directory, index, availabilityKey, routing) {
        value = if (noMatch && filter.hidesRows) withContext(Dispatchers.Default) {
            repository.filtered(filter.copy(hideUnavailable = false), favorites, routing).size
        } else 0
    }
    LaunchedEffect(fullScreen) { listState.onFullScreen(fullScreen) }
    val enterWall = { model.enterWall(); wallOpen = true }
    val exitWall = { wallOpen = false; model.exitWall() }
    // Only when the whole screen leaves composition with the wall up; keyed on Unit so opening the wall never re-runs it.
    val wallOpenNow by rememberUpdatedState(wallOpen)
    DisposableEffect(Unit) { onDispose { if (wallOpenNow) model.exitWall() } }
    // Channel checks run only while the guide can be seen: not in full screen, not on the wall, not after the app is left.
    LifecycleStartEffect(fullScreen, wallOpen) {
        repository.availability.setGuideShown(!fullScreen && !wallOpen)
        onStopOrDispose { repository.availability.setGuideShown(false) }
    }
    val scope = rememberCoroutineScope()
    LifecycleStartEffect(repository) {
        repository.guideVisibility(true, scope)
        onStopOrDispose { repository.guideVisibility(false, scope) }
    }
    var showSwipeHint by rememberSaveable { mutableStateOf(false) }
    val tv = LocalIsTv.current
    LaunchedEffect(fullScreen) {
        showSwipeHint = fullScreen && !model.prefs.fullScreenSwipeHintShown
        if (showSwipeHint && !tv) {
            model.prefs.fullScreenSwipeHintShown = true
            delay(6000)
            showSwipeHint = false
        }
    }
    val recents by model.prefs.recents.recents.collectAsState()
    var visibleRows by remember { mutableStateOf(emptyList<Channel>()) }
    val programs = remember(repository) { mutableStateMapOf<String, List<GuideProgram>>() }
    val loadedAt = remember(repository) { mutableMapOf<String, Long>() }
    var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { delay(30_000); clock = System.currentTimeMillis() } }
    LaunchedEffect(list, rows, fullScreen, settingsOpen) {
        if (!fullScreen && !settingsOpen) {
            snapshotFlow { list.layoutInfo.visibleItemsInfo.map { it.index } }
                .distinctUntilChanged().debounce(350).collect { indices ->
                    visibleRows = indices.mapNotNull { rows.getOrNull(it) }
                }
        } else visibleRows = emptyList()
    }
    LaunchedEffect(repository, visibleRows, hiddenRows, guideOpen) {
        repository.availability.watch(if (guideOpen) visibleRows else emptyList(), if (guideOpen) hiddenRows else emptyList())
    }
    LaunchedEffect(filter, favorites, catalog, directory, index, routing, visibleRows) {
        if (filter.minQualityLines != null && filter.minQualityLines != 0) {
            delay(350)
            val onScreen = visibleRows
            model.prioritizeQuality(withContext(Dispatchers.Default) {
                val candidates = repository.filtered(filter.copy(minQualityLines = null), favorites, routing)
                val ids = candidates.map { it.id }.toHashSet()
                (onScreen.filter { it.id in ids } + candidates).distinctBy { it.id }.filter { repository.availability.verifiedLines(it) == null }
            })
        } else model.prioritizeQuality(emptyList())
    }
    LaunchedEffect(visibleRows, current, clock) {
        val requested = (listOfNotNull(current) + visibleRows).distinctBy { it.id }
        for (channel in requested) {
            if (!repository.hasGuide(channel) || clock - (loadedAt[channel.id] ?: 0) < 60_000) continue
            launch {
                try {
                    val loaded = repository.programs(channel, clock - HALF_HOUR, clock + AXIS_SPAN)
                    programs[channel.id] = loaded
                    if (loaded.isNotEmpty()) loadedAt[channel.id] = clock
                } catch (e: CancellationException) { throw e } catch (_: Exception) { }
            }
        }
    }
    DisposableEffect(activity, fullScreen, wallOpen) {
        setImmersive(activity, fullScreen || wallOpen)
        onDispose { setImmersive(activity, false) }
    }
    val closeSettings = { settingsOpen = false; model.closeRoutingForm() }
    BackHandler(!wallOpen && (settingsOpen || fullScreen)) { if (settingsOpen) closeSettings() else fullScreen = false }

    val currentPrograms = current?.let { programs[it.id] }.orEmpty()
    val (now, next) = GuideSchedule.nowNext(currentPrograms, clock)
    val nowNextText = now?.let { "Now: ${it.title}" + (next?.let { n -> " · Next: ${n.title} ${timeLabel(n.startMillis)}" } ?: "") }
    // A pin saved from the offline list can resolve to the catalog's id for the same channel: compare resolved ids, unpin the saved one.
    val pinnedChannels = pinned.mapNotNull { id -> repository.channel(id) }.distinctBy { it.id }
    val pinnedIds = pinnedChannels.map { it.id } + pinned
    val togglePin: (String) -> Unit = { id -> model.prefs.pins.toggle(pinned.firstOrNull { it == id || repository.channel(it)?.id == id } ?: id) { !repository.ready.value || repository.channel(it) != null } }
    val barChannels = barItems(recents, favorites, current?.id, 30, pinnedIds).mapNotNull { id -> repository.channel(id) }
    val adjacent: (Int) -> Unit = { delta ->
        listState.adjacent(current?.id, delta)?.let(model::play)
    }
    val picture: @Composable (Modifier, Boolean) -> Unit = { modifier, docked ->
        Player(spec, model.player, current, nowNextText, barChannels, current?.id in favorites, fullScreen, docked,
            onPlay = model::play, onGuide = { fullScreen = false }, onToggleFavorite = { current?.let { model.toggleFavorite(it.id) } },
            onToggleFullScreen = { fullScreen = !fullScreen }, onToggleMute = model::toggleMute,
            onBatman = enterWall, showReload = showReload, onReload = model::reload, showLoading = showLoading,
            pinnedChannels = pinnedChannels, isPinned = current?.id in pinnedIds, onTogglePin = togglePin,
            onPrevious = { adjacent(-1) }, onNext = { adjacent(1) }, modifier = modifier, showSwipeHint = showSwipeHint,
            onHintSeen = { model.prefs.fullScreenSwipeHintShown = true; showSwipeHint = false })
    }
    Surface(Modifier.fillMaxSize(), color = spec.windowColor, contentColor = Color.White) {
        when {
            wallOpen -> BatmanWall(model, activity, exitWall)
            settingsOpen -> Settings(spec, remember { model.routingForm() }, closeSettings)
            fullScreen -> picture(Modifier.fillMaxSize(), false)
            else -> BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
                val stackHeader = maxWidth < 1200.dp
                val pictureWidth = minOf(spec.pictureWidth, maxWidth - 40.dp)
                // New each time the guide comes back: the keys then start on the playing channel's row again.
                val focus = if (LocalIsTv.current) remember { GuideFocus() } else null
                val header: @Composable (Modifier) -> Unit = { modifier ->
                    GuideHeader(spec, repository, current, now, programs, clock, current?.id in favorites,
                        onFavorite = { current?.let { model.toggleFavorite(it.id) } }, onFullScreen = { fullScreen = true }, onBatman = enterWall, modifier.tvSpot(focus, null))
                }
                Column(Modifier.fillMaxSize().tvKeys(focus)) {
                    if (stackHeader) {
                        Column(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = 16.dp),
                            verticalArrangement = Arrangement.spacedBy(12.dp)) {
                            picture(Modifier.size(pictureWidth, pictureWidth * 9f / 16f).clip(RoundedCornerShape(12.dp)).tvSpot(focus, GuideFocus.Reload), true)
                            header(Modifier.fillMaxWidth().height(spec.pictureHeight))
                        }
                    } else {
                        Row(Modifier.padding(start = 20.dp, end = 20.dp, top = 16.dp).height(spec.pictureHeight)) {
                            picture(Modifier.size(spec.pictureWidth, spec.pictureHeight).clip(RoundedCornerShape(12.dp)).tvSpot(focus, GuideFocus.Reload), true)
                            Spacer(Modifier.width(24.dp))
                            header(Modifier.weight(1f).fillMaxHeight())
                        }
                    }
                    Spacer(Modifier.height(12.dp))
                    FilterBar(spec, repository, pickedFilter, menuOptions, model.prefs::setFilter, Modifier.tvSpot(focus, null)) { settingsOpen = true }
                    Spacer(Modifier.height(8.dp))
                    GuideGrid(spec, rows, current?.id, favorites, repository, routing, programs, clock, list, model::play, model::toggleFavorite, Modifier.weight(1f),
                        focus = focus, filter = filter, reloadShown = showReload || showLoading, onFullScreen = { fullScreen = true },
                        empty = if (!noMatch) null else { modifier ->
                            EmptyGuide(spec, filter.favoritesOnly && favorites.isEmpty(), hidden, modifier, focus) { model.prefs.setFilter(repository.clearedFilter(filter, routing)) }
                        })
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GuideHeader(spec: Spec, repository: AntennaRepository, current: Channel?, now: GuideProgram?, programs: Map<String, List<GuideProgram>>,
    clock: Long, isFavorite: Boolean, onFavorite: () -> Unit, onFullScreen: () -> Unit, onBatman: () -> Unit, modifier: Modifier) {
    val availabilityRevision by repository.availability.updates.collectAsState()
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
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
                            Text(it, color = Color.White.copy(alpha = .7f), fontSize = spec.t(13f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    val facts = remember(repository, current, availabilityRevision, catalog, directory) { factsLine(repository, current) }
                    if (facts.isNotEmpty()) Text(facts, color = Color.White.copy(alpha = .85f), fontSize = spec.t(13f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                } else Text("Nothing playing", color = Color.White.copy(alpha = .6f), fontSize = spec.t(20f), fontWeight = FontWeight.SemiBold)
                    FlowRow(Modifier.padding(top = spec.d(4f)), horizontalArrangement = Arrangement.spacedBy(spec.d(10f)), verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                        // Decision: the bat button stays reachable with nothing playing (the wall needs no channel); Favorite and Full screen do not.
                        if (current != null) {
                            HeaderButton(spec, if (isFavorite) "Favorited" else "Favorite", onFavorite, Modifier.testTag("header-favorite"), active = isFavorite, surfaceTag = "header-favorite-surface") {
                                Icon(if (isFavorite) Icons.Filled.Star else Icons.Filled.StarBorder, null, tint = if (isFavorite) Color.Black else Color.White, modifier = Modifier.size(spec.d(14f)))
                            }
                            HeaderButton(spec, "Full screen", onFullScreen, Modifier.testTag("header-fullscreen"), surfaceTag = "header-fullscreen-surface") {
                                Icon(Icons.Filled.OpenInFull, null, tint = Color.White, modifier = Modifier.size(spec.d(13f)))
                            }
                        }
                        HeaderButton(spec, null, onBatman, Modifier.testTag("bat-button"), contentDescription = "Batman mode", surfaceTag = "bat-button-surface") {
                            BatSymbol(Modifier.size(spec.d(16f)))
                        }
                    }
            }
            Column(Modifier.width(upNextWidth).fillMaxHeight().clip(RoundedCornerShape(spec.d(12f))).background(spec.panelColor).padding(spec.d(16f)),
                verticalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                Text("UP NEXT", color = Color.White.copy(alpha = .55f), fontSize = spec.t(12f), fontWeight = FontWeight.SemiBold)
                if (current != null && repository.hasGuide(current)) {
                    val upcoming = programs[current.id].orEmpty().filter { it.startMillis > clock }.sortedBy { it.startMillis }.take(3)
                    if (upcoming.isEmpty()) Text("No more programs listed", color = Color.White.copy(alpha = .5f), fontSize = spec.t(13f))
                    upcoming.forEach { p ->
                        Row(horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                            Text(timeLabel(p.startMillis), color = Color.White.copy(alpha = .85f), fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
                            Text(p.title, fontSize = spec.t(13f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                } else Text("No program guide for this channel", color = Color.White.copy(alpha = .5f), fontSize = spec.t(13f))
            }
        }
    }
}

@Composable
private fun HeaderButton(
    spec: Spec,
    label: String?,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    contentDescription: String? = null,
    surfaceTag: String? = null,
    icon: @Composable () -> Unit,
) {
    val focus = remember { MutableInteractionSource() }
    Box(
        modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .then(if (contentDescription != null) Modifier.semantics { this.contentDescription = contentDescription } else Modifier)
            .clickable(focus, LocalIndication.current, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier
                .then(if (surfaceTag != null) Modifier.testTag(surfaceTag) else Modifier)
                .tvFocus(focus).nativeSurface(active)
                .padding(horizontal = spec.d(12f), vertical = spec.d(8f)),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(if (label != null) spec.d(5f) else 0.dp),
        ) {
            if (label != null) {
                icon()
                Text(label, color = spec.buttonText(active), fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
            } else {
                // Keep the exact line height of labeled HeaderButtons without exposing placeholder text to semantics.
                Box(contentAlignment = Alignment.Center) {
                    Text("M", Modifier.clearAndSetSemantics {}, color = Color.Transparent, fontSize = spec.t(13f), fontWeight = FontWeight.Medium, maxLines = 1)
                    icon()
                }
            }
        }
    }
}

internal fun AntennaRepository.guideVisibility(started: Boolean, scope: CoroutineScope, now: Long = System.currentTimeMillis()) {
    if (!started) {
        availability.flush()
    } else if (!loading.value && now - (catalog.value.fetchedAtMillis ?: 0L) >= CatalogStore.REFRESH_MILLIS) {
        scope.launch { start() }
    }
}

/** As on the Mac: back to the default country; "Hide unavailable" stays on unless it alone empties that list. */
internal fun AntennaRepository.clearedFilter(filter: GuideFilterState, routing: RoutingSettings): GuideFilterState {
    val details = directory.value.details
    val rowsLeft = filter.hideUnavailable && catalog.value.channels.any {
        (details[it.id]?.country ?: it.country) == GuideFilterState.DEFAULT_COUNTRY && !availability.isUnavailable(it, routing)
    }
    return GuideFilterState(hideUnavailable = rowsLeft)
}

internal suspend fun guideMenuOptions(repository: AntennaRepository, filter: GuideFilterState) =
    withContext(Dispatchers.Default) {
        val catalog = repository.catalog.value
        val directory = repository.directory.value
        val channels = if (filter.favoritesOnly) repository.prefs.favorites.value.toSet().let { ids ->
            catalog.channels.filter { it.id in ids }
        } else catalog.channels
        val rows = DirectoryFilter.apply(channels,
            filter.copy(searchText = "", favoritesOnly = false, category = null, language = null),
            directory, repository.index.value, emptyList(), repository.availability::verifiedLines, repository::hasGuide)
        val categoryNames = catalog.categories.associate { it.id to it.name }
        val languageNames = mutableMapOf<String, String>()
        val categories = mutableMapOf<String, Int>()
        val languages = mutableMapOf<String, Int>()
        for (row in rows) {
            if (filter.hidesRows && repository.availability.isUnavailable(row, RoutingSettings())) continue
            val detail = directory.details[row.id]
            val codes = detail?.categories ?: row.categories
            val spoken = detail?.languages.orEmpty()
            if (filter.language == null || spoken.any { it.code == filter.language }) {
                for (code in codes) categories[code] = (categories[code] ?: 0) + 1
            }
            if (filter.category == null || filter.category in codes) {
                for (language in spoken.distinctBy { it.code }) {
                    languageNames[language.code] = language.name
                    languages[language.code] = (languages[language.code] ?: 0) + 1
                }
            }
        }
        fun options(counts: Map<String, Int>, names: Map<String, String>) = counts.map { (code, count) ->
            FilterOption(names[code] ?: code, code, count)
        }.sortedWith(compareBy(naturalNameComparator) { it.name })
        options(categories, categoryNames) to options(languages, languageNames)
    }

@Composable
private fun FilterBar(spec: Spec, repository: AntennaRepository, filter: GuideFilterState, menuOptions: Pair<List<FilterOption>, List<FilterOption>>, onChange: (GuideFilterState) -> Unit, modifier: Modifier = Modifier, onSettings: () -> Unit) {
    var countryOpen by remember { mutableStateOf(false) }
    val catalog by repository.catalog.collectAsState()
    val index by repository.index.collectAsState()
    val directory by repository.directory.collectAsState()
    val countries = remember(catalog, index, filter.region) { repository.countryOptions(filter) }
    val shownCountry = filter.withDefaultCountry().country
    val countryName = countries.firstOrNull { it.code == shownCountry }?.name ?: catalog.countries.firstOrNull { it.code == shownCountry }?.name ?: shownCountry
    // ONE row, always: search, buttons and gear draw the same UNIFORM_CONTROL_HEIGHT surface with the
    // same 8 dp corners on one center line, each inside a 48 dp touch area; the search field has a fixed width.
    // The channel count is in the grid's header ("Today · 12,229 channels"), not in this row.
    val uniform: Dp = UNIFORM_CONTROL_HEIGHT
    val buttons: @Composable () -> Unit = {
        NativeButton(spec, "Favorites", filter.favoritesOnly, surfaceHeight = uniform) { onChange(filter.copy(favoritesOnly = !filter.favoritesOnly)) }
        NativeButton(spec, "Has guide", filter.hasGuideOnly, surfaceHeight = uniform) { onChange(filter.copy(hasGuideOnly = !filter.hasGuideOnly)) }
        MenuPill(spec, "Region", filter.region, index.region(filter.region.orEmpty())?.name, "All Regions", { repository.regionOptions(filter) }, uniform) {
            onChange(filter.copy(region = it, country = null, subdivision = null, countryChosen = true))
        }
        Box {
            NativeButton(spec, menuTitle(countryName?.let { "Country: $it" } ?: "Country"), shownCountry != null, Modifier.testTag("pill-country").tvReturn(countryOpen)
                .semantics { contentDescription = "Country filter" }, chevron = true, surfaceHeight = uniform) { countryOpen = true }
            if (countryOpen) CountryPicker(spec, countries, shownCountry, onPick = {
                onChange(filter.copy(country = it, subdivision = null, countryChosen = true)); countryOpen = false
            }, onDismiss = { countryOpen = false }, startAtTop = shownCountry != filter.country)
        }
        MenuPill(spec, "Category", filter.category, catalog.categories.firstOrNull { it.id == filter.category }?.name, "All Categories", { menuOptions.first }, uniform) {
            onChange(filter.copy(category = it))
        }
        MenuPill(spec, "Language", filter.language, directory.languages.firstOrNull { it.code == filter.language }?.name, "All Languages", { menuOptions.second }, uniform) {
            onChange(filter.copy(language = it))
        }
        val tier = QualityTier.fromLines(filter.minQualityLines)
        MenuPill(spec, "Quality", tier.minLines.takeIf { it > 0 }?.toString(), tier.tierWord, "Any",
            { QualityTier.entries.filter { it != QualityTier.ANY }.map { FilterOption(it.menuTitle, it.minLines.toString(), 0) } },
            surfaceHeight = uniform, modifier = Modifier.testTag("pill-quality"), optionTagPrefix = "quality-option-", showCounts = false) {
            onChange(filter.copy(minQualityLines = it?.toIntOrNull()))
        }
        NativeButton(spec, "Hide unavailable", filter.hideUnavailable, surfaceHeight = uniform) { onChange(filter.copy(hideUnavailable = !filter.hideUnavailable)) }
    }
    val gear: @Composable () -> Unit = {
        val focus = remember { MutableInteractionSource() }
        Box(Modifier.size(spec.minTarget).clickable(focus, LocalIndication.current, onClick = onSettings).semantics { contentDescription = "Settings" }, contentAlignment = Alignment.Center) {
            Box(Modifier.size(uniform).tvFocus(focus).nativeSurface().testTag("filter-gear-surface"), contentAlignment = Alignment.Center) {
                Icon(Icons.Filled.Settings, null, tint = Color.White.copy(alpha = .7f), modifier = Modifier.size(spec.d(16f)))
            }
        }
    }
    Column(modifier.fillMaxWidth().background(spec.stripColor)) {
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
        Row(Modifier.fillMaxWidth().padding(start = spec.d(20f), end = spec.d(12f), top = spec.d(8f), bottom = spec.d(8f)),
            verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                UniformSearchField(spec, filter.searchText, Modifier.width(spec.d(200f))) { onChange(filter.copy(searchText = it)) }
                buttons()
            }
            Spacer(Modifier.width(spec.d(8f)))
            gear()
        }
        Box(Modifier.fillMaxWidth().height(0.5.dp).background(AntennaColors.separator))
    }
}

private fun menuTitle(title: String) = (if (title.length > 24) title.take(23) + "…" else title)

@Composable
internal fun NativeButton(spec: Spec, label: String, active: Boolean, modifier: Modifier = Modifier, chevron: Boolean = false, surfaceHeight: Dp? = null, onClick: () -> Unit) {
    val focus = remember { MutableInteractionSource() }
    Box(modifier.tvInView(focus, label).defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(interactionSource = focus, indication = null, onClick = onClick), contentAlignment = Alignment.Center) {
        Row((if (surfaceHeight != null) Modifier.height(surfaceHeight) else Modifier)
            .tvFocus(focus).nativeSurface(active)
            .padding(horizontal = spec.d(12f), vertical = if (surfaceHeight != null) 0.dp else spec.d(8f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(4f))) {
            Text(label, color = spec.buttonText(active), fontSize = spec.t(12.5f), fontWeight = FontWeight.Medium, maxLines = 1)
            if (chevron) Icon(Icons.Filled.UnfoldMore, null, tint = spec.buttonText(active), modifier = Modifier.size(spec.d(14f)))
        }
    }
}

/** On a TV the button the keys are on stays fully in view when its words grow. */
@Composable
private fun Modifier.tvInView(source: InteractionSource, label: String): Modifier {
    if (!LocalIsTv.current) return this
    val focused by source.collectIsFocusedAsState()
    val view = remember { BringIntoViewRequester() }
    LaunchedEffect(label) { withFrameNanos { }; if (focused) view.bringIntoView() }
    return bringIntoViewRequester(view)
}

/** On a TV the keys are on this button again once its menu is closed. */
@Composable
private fun Modifier.tvReturn(open: Boolean): Modifier {
    var opened by remember { mutableStateOf(false) }
    LaunchedEffect(open) { if (open) opened = true }
    return tvStart(opened && !open)
}

/** Where a menu starts: the selected entry, else the first one, which stands for all. */
internal fun menuStart(options: List<FilterOption>, selected: String?): Int = options.indexOfFirst { it.code == selected } + 1

@Composable
private fun MenuPill(spec: Spec, label: String, selected: String?, selectedName: String?, allLabel: String, options: () -> List<FilterOption>, surfaceHeight: Dp? = null, modifier: Modifier = Modifier, optionTagPrefix: String? = null, showCounts: Boolean = true, onSelect: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val rows = if (open) options() else emptyList()
    Box {
        NativeButton(spec, menuTitle(if (selected == null) label else "$label: ${selectedName ?: selected}"), selected != null, modifier.tvReturn(open), chevron = true, surfaceHeight = surfaceHeight) { open = true }
        if (open) Popup(offset = IntOffset(0, with(LocalDensity.current) { ((spec.minTarget + UNIFORM_CONTROL_HEIGHT) / 2 + 4.dp).roundToPx() }), onDismissRequest = { open = false }, properties = PopupProperties(focusable = true)) {
            val start = if (LocalIsTv.current) remember { menuStart(rows, selected) } else -1
            // Once: the entry must not take the keys again when it is scrolled back into view.
            var started by remember { mutableStateOf(false) }
            val first = Modifier.onFocusChanged { if (it.isFocused) started = true }
            val menuList = rememberLazyListState(start.coerceAtLeast(0))
            val tvList = rememberTvList(menuList)
            LazyColumn(Modifier.tvMenu().tvList(tvList).width(spec.d(260f)).heightIn(max = spec.d(380f)).clip(RoundedCornerShape(spec.d(8f))).background(spec.popoverColor)
                .border(1.dp, Color.White.copy(alpha = .1f), RoundedCornerShape(spec.d(8f))).padding(vertical = spec.d(5f)), state = menuList) {
                item { MenuRow(spec, allLabel, selected == null, (optionTagPrefix?.let { Modifier.testTag(it + "0") } ?: Modifier).then(if (start == 0) first else Modifier).tvListRow(tvList, 0), start = start == 0 && !started) { onSelect(null); open = false } }
                itemsIndexed(rows, key = { _, o -> o.code }) { i, option -> MenuRow(spec, if (showCounts) "${option.name} (${option.count})" else option.name, selected == option.code, (optionTagPrefix?.let { Modifier.testTag(it + option.code) } ?: Modifier).then(if (start == i + 1) first else Modifier).tvListRow(tvList, i + 1), start = start == i + 1 && !started) { onSelect(option.code); open = false } }
            }
        }
    }
}

@Composable
internal fun MenuRow(spec: Spec, label: String, selected: Boolean, modifier: Modifier = Modifier, start: Boolean = false, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Row(modifier.fillMaxWidth().heightIn(min = 48.dp).tvFocus(source).tvStart(start)
        .clickable(source, LocalIndication.current, onClick = onClick).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(label, Modifier.weight(1f), fontSize = spec.t(13f), color = Color.White, maxLines = 1)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = AntennaColors.teal, modifier = Modifier.size(14.dp))
    }
}

/** The visible height shared by the search field, the filter buttons and the gear. */
private val UNIFORM_CONTROL_HEIGHT = 36.dp

@Composable
private fun UniformSearchField(spec: Spec, text: String, modifier: Modifier, onChange: (String) -> Unit) {
    val focus = remember { FocusRequester() }
    val tv = LocalIsTv.current
    val field = rememberTvField()
    Box(modifier.defaultMinSize(minHeight = spec.minTarget).then(if (tv) Modifier else Modifier.clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) { focus.requestFocus() }),
        contentAlignment = Alignment.Center) {
        Row(Modifier.fillMaxWidth().height(UNIFORM_CONTROL_HEIGHT).tvFieldStop(field).nativeSurface().testTag("filter-search-surface").padding(horizontal = spec.d(10f)),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(6f))) {
            Icon(Icons.Filled.Search, null, tint = Color.White.copy(alpha = .5f), modifier = Modifier.size(spec.d(15f)))
            BasicTextField(text, onChange, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
                cursorBrush = SolidColor(AntennaColors.teal), keyboardOptions = if (tv) KeyboardOptions(imeAction = ImeAction.Done) else KeyboardOptions.Default,
                keyboardActions = if (tv) KeyboardActions(onDone = { field.close() }) else KeyboardActions.Default, modifier = Modifier.weight(1f).focusRequester(focus).tvFieldText(field).semantics { contentDescription = "Search channels" },
                decorationBox = { inner -> Box(contentAlignment = Alignment.CenterStart) {
                    if (text.isEmpty()) Text("Search channels", color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f), maxLines = 1)
                    inner()
                } })
        }
    }
}

internal fun guideOffset(offset: Float, slotPx: Float, viewportPx: Int): Float =
    offset.coerceIn(0f, (slotPx * (AXIS_SPAN / HALF_HOUR) - viewportPx).coerceAtLeast(0f))

@Composable
private fun EmptyGuide(spec: Spec, noFavorites: Boolean, hidden: Int, modifier: Modifier, focus: GuideFocus?, onClear: () -> Unit) {
    // The OK that took the last favorite away is still held when this appears: it must not press the button.
    Box(modifier.tvMenu(), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (noFavorites) "No favorites yet" else "No channels match", Modifier.testTag("guide-empty"), color = spec.secondaryText, fontSize = spec.t(13f))
                if (!noFavorites && hidden > 0) Text("$hidden hidden as unavailable", color = spec.secondaryText, fontSize = spec.t(13f))
            }
            NativeButton(spec, "Clear filters", false, if (focus == null) Modifier else Modifier.focusRequester(focus.requester).tvSpot(focus, GuideFocus.Clear), surfaceHeight = UNIFORM_CONTROL_HEIGHT, onClick = onClear)
        }
    }
}

@Composable
private fun GuideGrid(spec: Spec, rows: List<Channel>, playingId: String?, favorites: List<String>, repository: AntennaRepository, routing: RoutingSettings,
    programs: Map<String, List<GuideProgram>>, clock: Long, state: LazyListState, onPlay: (Channel) -> Unit, onFavorite: (String) -> Unit, modifier: Modifier,
    focus: GuideFocus?, filter: GuideFilterState, reloadShown: Boolean, onFullScreen: () -> Unit, empty: (@Composable (Modifier) -> Unit)? = null) {
    val axisStart = clock / HALF_HOUR * HALF_HOUR
    val density = LocalDensity.current
    val slotPx = with(density) { spec.slotWidth.toPx() }
    val columnPx = with(density) { spec.channelColumnWidth.roundToPx() }
    var viewportPx by remember { mutableIntStateOf(0) }
    var offsetX by remember { mutableFloatStateOf(0f) }
    val hScroll = rememberScrollableState { delta -> val old = offsetX; offsetX = guideOffset(offsetX - delta, slotPx, viewportPx); old - offsetX }
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    // Decided while the old rows are still there: when the focused one goes, Android puts the keys on some other control by itself.
    val to = if (focus == null) null else remember(focus, rows, empty == null, playingId, reloadShown) {
        focus.next(rows.map { it.id }, empty != null, playingId, reloadShown, filter)
    }
    if (focus != null) {
        val input = LocalInputModeManager.current
        LaunchedEffect(focus, rows, empty == null, playingId, reloadShown) {
            if (to == null) return@LaunchedEffect
            withFrameNanos { } // the new rows are laid out
            if (state.isScrollInProgress) snapshotFlow { state.isScrollInProgress }.first { !it }
            if (focus.at != to) return@LaunchedEffect
            if (to is GuideFocus.Row && !state.showsAllOf(to.id)) state.scrollToItem(rows.indexOfFirst { it.id == to.id })
            if (focus.moving) focus.requester.take(input)
        }
    }
    Column(modifier.fillMaxWidth().background(spec.gridColor).onSizeChanged {
        viewportPx = (it.width - columnPx).coerceAtLeast(0)
        offsetX = guideOffset(offsetX, slotPx, viewportPx)
    }.then(if (focus == null) Modifier.scrollable(hScroll, Orientation.Horizontal)
        else Modifier.scrollable(hScroll, Orientation.Horizontal, overscrollEffect = null, bringIntoViewSpec = StripStays))) {
        TimeAxis(spec, axisStart, clock, offsetX, slotPx, rows.size)
        if (empty != null) empty(Modifier.weight(1f).fillMaxWidth())
        else Box(Modifier.weight(1f)) {
            val tvList = rememberTvList(state)
            LazyColumn(Modifier.fillMaxSize().tvList(tvList).testTag("guide-list"), state = state) {
                itemsIndexed(rows, key = { _, c -> c.id }) { i, channel ->
                    val playing = channel.id == playingId
                    val interaction = remember { MutableInteractionSource() }
                    Row(Modifier.fillMaxWidth().height(spec.rowHeight).tvFocus(interaction, RectangleShape).tvListRow(tvList, i)
                        .tvRow(focus, channel.id, to, { hScroll.dispatchRawDelta(it) }, slotPx, onClick = { if (playing) onFullScreen() else onPlay(channel) }, onHold = { onFavorite(channel.id) })
                        .clickable(interactionSource = interaction, indication = null) { onPlay(channel) }
                        .testTag("guide-row-${channel.id}").semantics {
                            channelCountry = directory.details[channel.id]?.country ?: channel.country.orEmpty()
                        }) {
                        ChannelCell(spec, channel, playing, channel.id in favorites, repository, routing, catalog.countries.firstOrNull { it.code == (directory.details[channel.id]?.country ?: channel.country) }?.flag.orEmpty(),
                            catalog.categories.firstOrNull { it.id == channel.categories.firstOrNull() }?.name, onFavorite)
                        ProgramStrip(spec, repository.hasGuide(channel), programs[channel.id].orEmpty(), axisStart, clock, offsetX, slotPx, Modifier.weight(1f).fillMaxHeight())
                    }
                }
            }
            NowLine(spec, axisStart, clock, offsetX, slotPx)
        }
    }

}

/** On a TV every scroller moves the focused control to its own favorite place; the time strip moves only by Left and Right. */
private val StripStays = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float) = 0f
}

private fun LazyListState.showsAllOf(id: String): Boolean = layoutInfo.run {
    visibleItemsInfo.any { it.key == id && it.offset >= viewportStartOffset && it.offset + it.size <= viewportEndOffset }
}

/** Left and Right on a row move the time strip by one slot; null for every other key. */
internal fun stripDelta(key: Key, slotPx: Float): Float? = when (key) {
    Key.DirectionLeft -> slotPx
    Key.DirectionRight -> -slotPx
    else -> null
}

/** A guide row on a TV: OK, held OK and the time strip. Left and Right never leave the row, also at the strip's end. */
@Composable
private fun Modifier.tvRow(focus: GuideFocus?, id: String, to: GuideFocus.Spot?, scrollStrip: (Float) -> Unit, slotPx: Float, onClick: () -> Unit, onHold: () -> Unit): Modifier {
    if (focus == null) return this
    return then(if (to == GuideFocus.Row(id)) Modifier.focusRequester(focus.requester) else Modifier)
        .tvSpot(focus, GuideFocus.Row(id))
        .onPreviewKeyEvent { e ->
            val delta = stripDelta(e.key, slotPx) ?: return@onPreviewKeyEvent false
            if (e.type == KeyEventType.KeyDown) scrollStrip(delta)
            true
        }.tvPress(onClick, onHold)
}

/** Tells [focus] when the keys arrive here. */
private fun Modifier.tvSpot(focus: GuideFocus?, spot: GuideFocus.Spot?): Modifier =
    if (focus == null) this else onFocusChanged { if (it.hasFocus) focus.took(spot) }

/** Tells [focus] about every new arrow or OK. An OK still held while the keys move on must not press what is on their way. */
private fun Modifier.tvKeys(focus: GuideFocus?): Modifier = if (focus == null) this else onPreviewKeyEvent { e ->
    val moves = isOk(e.key) || e.key == Key.DirectionUp || e.key == Key.DirectionDown || e.key == Key.DirectionLeft || e.key == Key.DirectionRight
    if (moves && e.type == KeyEventType.KeyDown && e.nativeKeyEvent.repeatCount == 0) focus.key()
    isOk(e.key) && focus.moving
}

@Composable
private fun ChannelCell(spec: Spec, channel: Channel, playing: Boolean, favorite: Boolean, repository: AntennaRepository, routing: RoutingSettings,
    flag: String, category: String?, onFavorite: (String) -> Unit) {
    val availabilityRevision by repository.availability.updates.collectAsState()
    val unavailable = repository.availability.isUnavailable(channel, routing)
    Box(Modifier.width(spec.channelColumnWidth).fillMaxHeight().background(spec.columnColor)
        .drawBehind {
            val inset = spec.d(88f).toPx()
            drawRect(spec.separatorColor, Offset(inset, size.height - .5.dp.toPx()), Size(size.width - inset, .5.dp.toPx()))
        }) {
        Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(48.dp).fillMaxHeight().then(if (LocalIsTv.current) Modifier.focusProperties { canFocus = false } else Modifier).clickable { onFavorite(channel.id) }.semantics {
                contentDescription = if (favorite) "Remove ${channel.name} from favorites" else "Add ${channel.name} to favorites"
            }, contentAlignment = Alignment.Center) {
                Text(if (favorite) "★" else "☆", color = if (favorite) AntennaColors.teal else Color.White.copy(alpha = .6f), fontSize = spec.t(15f))
            }
            ChannelLogo(spec, channel)
            Column(Modifier.weight(1f).padding(start = spec.d(10f), end = spec.d(18f)), verticalArrangement = Arrangement.spacedBy(spec.d(2f))) {
                Text(channel.name, color = if (unavailable) Color.White.copy(alpha = .6f) else Color.White, fontSize = if (unavailable) spec.t(11f) else spec.t(13f),
                    fontWeight = if (unavailable) FontWeight.Normal else FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                val quality = remember(channel, availabilityRevision) { effectiveLines(channel, repository.availability::verifiedLines).takeIf { it > 0 }?.let { "${it}p" } }
                val sub = listOf(flag, if (unavailable) "Unavailable" else listOfNotNull(category, quality).joinToString(" · ")).filter { it.isNotEmpty() }.joinToString(" ")
                Text(sub, Modifier.testTag("quality-text-${channel.id}"), color = spec.secondaryText, fontSize = spec.t(11f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (playing) Box(Modifier.align(Alignment.CenterEnd).padding(end = spec.d(8f)).size(spec.d(6f)).drawBehind { drawCircle(AntennaColors.teal) })
    }
}

/** Which logos would vanish on the light square, by address; judged once, when the picture first loads. */
private val logosLostOnLight = ConcurrentHashMap<String, Boolean>()

private fun lostOnLight(image: coil3.Image): Boolean {
    var bitmap = image.toBitmap()
    if (bitmap.config == Bitmap.Config.HARDWARE) bitmap = bitmap.copy(Bitmap.Config.ARGB_8888, false) ?: return false
    val scale = minOf(1f, 64f / maxOf(bitmap.width, bitmap.height))
    val small = Bitmap.createScaledBitmap(bitmap, maxOf(1, (bitmap.width * scale).toInt()), maxOf(1, (bitmap.height * scale).toInt()), true)
    val pixels = IntArray(small.width * small.height)
    small.getPixels(pixels, 0, small.width, 0, 0, small.width, small.height)
    return LogoContrast.isLost(pixels, LogoContrast.LIGHT_SQUARE)
}

@Composable
private fun ChannelLogo(spec: Spec, channel: Channel) {
    var loaded by remember(channel.logoUrl) { mutableStateOf(false) }
    var picture by remember(channel.logoUrl) { mutableStateOf<coil3.Image?>(null) }
    var dark by remember(channel.logoUrl) { mutableStateOf(channel.logoUrl?.let { logosLostOnLight[it] } == true) }
    LaunchedEffect(picture) {
        val image = picture ?: return@LaunchedEffect
        val url = channel.logoUrl ?: return@LaunchedEffect
        dark = logosLostOnLight[url] ?: withContext(Dispatchers.Default) { lostOnLight(image) }.also { logosLostOnLight[url] = it }
    }
    val backing = when {
        !loaded -> Color.White.copy(alpha = .16f)
        dark -> AntennaColors.secondaryBackground
        else -> Color.White.copy(alpha = .92f)
    }
    Box(Modifier.size(spec.logoSize).clip(RoundedCornerShape(spec.d(9f))).background(backing),
        contentAlignment = Alignment.Center) {
        if (!loaded) Text(channel.name.firstOrNull()?.uppercaseChar()?.toString().orEmpty(), color = Color.White, fontSize = spec.t(15f), fontWeight = FontWeight.Bold)
        AsyncImage(channel.logoUrl, null, Modifier.fillMaxSize().padding(spec.d(3f)), contentScale = ContentScale.Fit, onSuccess = { loaded = true; picture = it.result.image }, onError = { loaded = false })
    }
}

@Composable
internal fun ProgramStrip(spec: Spec, hasGuide: Boolean, programs: List<GuideProgram>, axisStart: Long, clock: Long, offsetX: Float, slotPx: Float, modifier: Modifier) {
    val density = LocalDensity.current
    BoxWithConstraints(modifier.clipToBounds().background(AntennaColors.background).drawBehind {
        drawRect(AntennaColors.separator, Offset(0f, size.height - .5.dp.toPx()), Size(size.width, .5.dp.toPx()))
    }) {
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
            val textStart = with(density) { (-x0).coerceAtLeast(0f).toDp() } + spec.d(10f)
            val textEnd = spec.d(8f)
            val textRoom = minOf(width, maxWidth - left) - textStart - textEnd
            Column(Modifier.offset(x = left).width(width).fillMaxHeight().padding(vertical = spec.d(4f)).clip(RoundedCornerShape(spec.d(spec.cellRadius)))
                .background(if (live) AntennaColors.teal.copy(alpha = .24f) else spec.cellColor)
                .padding(start = textStart, end = textEnd),
                verticalArrangement = Arrangement.Center) {
                if (textRoom < spec.d(28f)) return@Column
                Text(p.title, color = Color.White, fontSize = spec.t(13f), fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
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
            val today = "Today · ${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels"
            Text(today, Modifier.testTag("channel-count").padding(start = spec.d(16f), top = spec.d(8f)), color = Color.White.copy(alpha = .7f), fontSize = spec.t(12f), fontWeight = FontWeight.Medium)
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
    effectiveLines(c, repository.availability::verifiedLines).takeIf { it > 0 }?.let { parts += "${it}p" }
    return parts.joinToString(" · ")
}

private fun isNoonOrMidnight(t: Long): Boolean {
    val cal = Calendar.getInstance().apply { timeInMillis = t }
    return cal.get(Calendar.MINUTE) == 0 && cal.get(Calendar.HOUR_OF_DAY) % 12 == 0
}

internal fun timeLabel(millis: Long): String = SimpleDateFormat("h:mm a", Locale.US).format(Date(millis))
private fun shortTime(millis: Long): String = SimpleDateFormat("h:mm", Locale.US).format(Date(millis))

/**
 * Where the keys are in the guide on a TV, and where they go when its rows change. Until the first arrow or OK they follow
 * the playing channel's row; after that they move by themselves only when the control they are on is gone.
 */
internal class GuideFocus {
    sealed interface Spot
    data class Row(val id: String) : Spot
    /** The "Clear filters" button of an empty guide. */
    data object Clear : Spot
    /** The small picture's Reload button. */
    data object Reload : Spot

    /** Sits on the row or button that [next] named. */
    val requester = FocusRequester()
    private var follow = true
    /** What took the keys last; null is the header or the filter bar, which are always there. */
    private var last: Spot? = null
    /** Where the keys are to go, until they are there. What Android focuses by itself in the meantime counts for nothing. */
    private var goal: Spot? = null
    private var shown: List<String> = emptyList()
    private var shownFilter: Any? = null
    val at: Spot? get() = goal ?: last
    val moving: Boolean get() = goal != null

    fun took(spot: Spot?) {
        last = spot
        if (spot == goal) goal = null
    }

    fun key() {
        follow = false
        goal = null
    }

    /**
     * The guide's rows are now [rows]; [empty] shows "Clear filters". Null leaves the keys where they are. A row that went by
     * itself gives the keys to the one in its place, one that a new [filter] took away to the first.
     */
    fun next(rows: List<String>, empty: Boolean, playing: String?, reload: Boolean, filter: Any? = null): Spot? {
        val from = at
        val place = if (filter == shownFilter) (from as? Row)?.let { shown.indexOf(it.id) } ?: -1 else -1
        if (rows.isNotEmpty() || empty) { shown = rows; shownFilter = filter }
        if (!follow && (from == null || from == Reload && reload)) return null
        val playingRow = playing?.takeIf { (follow || from == Reload) && it in rows }
        val sameRow = (from as? Row)?.id?.takeIf { !follow && it in rows }
        val to = when {
            rows.isNotEmpty() -> Row(playingRow ?: sameRow ?: rows[place.coerceIn(0, rows.lastIndex)])
            empty -> Clear
            // Not computed yet: remember what is gone.
            else -> { if (!follow) goal = from; return null }
        }
        if (moving || to != last) goal = to
        return to
    }
}

/** [keepsPlaces]: a new favorite stays where it is until the guide opens again or the filter changes; on a TV the keys are on it. */
internal class GuideListState(private val repository: AntennaRepository, private val keepsPlaces: Boolean = false) {
    private var placedFavorites: List<String> = emptyList()
    private var watched: Map<String, PopularityWatchRecord> = repository.prefs.history.snapshot()
    private var lastFilter: GuideFilterState? = null
    private var shownFilter: GuideFilterState? = null
    private var wasGuideOpen = false
    private var fullScreen = false
    private var fullScreenOrder: List<Channel> = emptyList()
    var rows: List<Channel> = emptyList()
        private set
    /** The first rows that "Hide unavailable" took out of [rows], in the list's order. */
    var hidden: List<Channel> = emptyList()
        private set

    fun computeRows(
        filter: GuideFilterState,
        favorites: List<String>,
        routing: RoutingSettings,
        guideOpen: Boolean,
    ): List<Channel> {
        val (snapshot, places) = synchronized(this) {
            if ((guideOpen && !wasGuideOpen) || lastFilter != filter) {
                watched = repository.prefs.history.snapshot()
                placedFavorites = favorites
                lastFilter = filter
            }
            wasGuideOpen = guideOpen
            watched to if (keepsPlaces && !filter.favoritesOnly) placedFavorites else favorites
        }
        var gone = emptyList<Channel>()
        val next = repository.filtered(filter, places, routing, snapshot) { gone = it.take(AvailabilityStore.HIDDEN_ROWS) }
        synchronized(this) {
            rows = next
            hidden = gone
            if (fullScreen && fullScreenOrder.isEmpty() && next.isNotEmpty()) {
                fullScreenOrder = next
            }
        }
        return next
    }

    /** Called with the new rows, not with the key press: a new search or filter starts at the top; "Hide unavailable" keeps the place. */
    fun showRows(filter: GuideFilterState, list: LazyListState) {
        val next = filter.copy(hideUnavailable = false)
        if (shownFilter != null && shownFilter != next) list.requestScrollToItem(0)
        shownFilter = next
    }

    fun onFullScreen(active: Boolean) = synchronized(this) {
        fullScreen = active
        fullScreenOrder = if (active) rows else emptyList()
    }

    fun adjacent(currentId: String?, delta: Int): Channel? {
        val list = synchronized(this) { if (fullScreen && fullScreenOrder.isNotEmpty()) fullScreenOrder else rows }
        if (list.isEmpty()) return null
        val i = list.indexOfFirst { it.id == currentId }
        return list[if (i < 0) 0 else Math.floorMod(i + delta, list.size)]
    }
}
