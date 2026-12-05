package io.github.rhan1.antenna.ui

import android.app.Activity
import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSchedule
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.PlayerPane
import io.github.rhan1.antenna.player.setImmersive
import io.github.rhan1.antenna.routing.SettingsScreen
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.withContext

@OptIn(kotlinx.coroutines.FlowPreview::class)
@Composable
fun AntennaApp(model: AntennaViewModel, activity: Activity) {
    val repository = model.repository
    val filter by model.prefs.filter.collectAsState()
    val favorites by model.prefs.favorites.collectAsState()
    val catalog by repository.catalog.collectAsState()
    val directory by repository.directory.collectAsState()
    val index by repository.index.collectAsState()
    val loading by repository.loading.collectAsState()
    val availabilityRevision by repository.availability.updates.collectAsState()
    val routing by model.routingSettings.settings.collectAsState()
    val current by model.current.collectAsState()
    val state by model.player.state.collectAsState()
    val routingActive = routing.hasProvider && routing.routeBlocked
    val rows by produceState(emptyList<Channel>(), filter, favorites, catalog, directory, index, availabilityRevision, routingActive) {
        value = withContext(Dispatchers.Default) { repository.filtered(filter, favorites, routingActive) }
    }
    var fullScreen by rememberSaveable { mutableStateOf(false) }
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
    val list = rememberLazyListState()
    var visibleRows by remember { mutableStateOf(emptyList<Channel>()) }
    val programs = remember(repository) { mutableStateMapOf<String, List<GuideProgram>>() }
    val loadedAt = remember(repository) { mutableMapOf<String, Long>() }
    val probedAt = remember(repository) { mutableMapOf<String, Long>() }
    var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) { delay(60_000); clock = System.currentTimeMillis() } }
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
                val schedule = repository.programs(channel, clock - 30 * 60_000, clock + 3 * 60 * 60_000)
                programs[channel.id] = schedule
                loadedAt[channel.id] = clock
            } catch (e: CancellationException) { throw e } catch (_: Exception) { /* Cached guide and playback remain usable offline. */ }
        }
    }
    DisposableEffect(activity, fullScreen) {
        setImmersive(activity, fullScreen)
        onDispose { setImmersive(activity, false) }
    }
    BackHandler(settingsOpen || fullScreen) {
        if (settingsOpen) settingsOpen = false else fullScreen = false
    }
    val nowNext = current?.let { GuideSchedule.nowNext(programs[it.id].orEmpty(), clock) }
    val pane: @Composable (Modifier) -> Unit = { modifier ->
        PlayerPane(model.player, current?.name ?: "Antenna", nowNext?.first?.title,
            current?.id in favorites, fullScreen,
            onToggleFavorite = { current?.let { model.toggleFavorite(it.id) } },
            onToggleFullScreen = { fullScreen = !fullScreen }, onToggleMute = model::toggleMute,
            onPrevious = { adjacentChannel(rows, current?.id, -1)?.let(model::play) },
            onNext = { adjacentChannel(rows, current?.id, 1)?.let(model::play) }, modifier = modifier)
    }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        when {
            settingsOpen -> Box(Modifier.fillMaxSize().safeDrawingPadding()) { SettingsScreen(model.router) { settingsOpen = false } }
            fullScreen -> pane(Modifier.fillMaxSize())
            else -> BoxWithConstraints(Modifier.fillMaxSize().safeDrawingPadding()) {
                val videoWidth = if (landscape) maxWidth * .45f else maxWidth
                val videoHeight = videoWidth * 9 / 16
                Column(Modifier.fillMaxSize()) {
                    val filters: @Composable () -> Unit = {
                        GuideFilters(repository, filter, rows.size, loading, model.prefs::setFilter, { settingsOpen = true })
                    }
                    if (landscape) filters()
                    Row(Modifier.fillMaxWidth().height(videoHeight + 28.dp)) {
                        Column(Modifier.width(videoWidth)) {
                            pane(Modifier.fillMaxWidth().height(videoHeight))
                            Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                                Text("Antenna", style = MaterialTheme.typography.labelSmall)
                                Text(playbackStatusName(state.status), Modifier.testTag("player-status"), style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.primary)
                            }
                        }
                        if (landscape) NowNextDetails(current, nowNext?.first, nowNext?.second, Modifier.weight(1f).fillMaxHeight())
                    }
                    if (!landscape) filters()
                    GuideList(rows, current?.id, favorites, directory, repository, routingActive, programs, clock,
                        landscape, list, model::play, model::toggleFavorite, Modifier.weight(1f))
                }
            }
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

private fun adjacentChannel(rows: List<Channel>, currentId: String?, delta: Int): Channel? {
    if (rows.isEmpty()) return null
    val index = rows.indexOfFirst { it.id == currentId }
    return rows[if (index < 0) { if (delta > 0) 0 else rows.lastIndex } else Math.floorMod(index + delta, rows.size)]
}
