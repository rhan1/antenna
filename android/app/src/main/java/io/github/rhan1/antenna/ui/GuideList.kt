package io.github.rhan1.antenna.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.StarBorder
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.SemanticsPropertyReceiver
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import io.github.rhan1.antenna.core.Channel
import io.github.rhan1.antenna.core.DirectoryData
import io.github.rhan1.antenna.core.guide.GuideProgram
import io.github.rhan1.antenna.core.guide.GuideSchedule
import io.github.rhan1.antenna.data.AntennaRepository
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

val ChannelCountry = SemanticsPropertyKey<String>("ChannelCountry")
var SemanticsPropertyReceiver.channelCountry by ChannelCountry
private const val HALF_HOUR = 30 * 60_000L
private const val WINDOW = 3 * 60 * 60_000L

@Composable
internal fun GuideList(rows: List<Channel>, playingId: String?, favorites: List<String>, directory: DirectoryData,
    repository: AntennaRepository, routingActive: Boolean, programs: Map<String, List<GuideProgram>>, clock: Long,
    landscape: Boolean, state: LazyListState, onPlay: (Channel) -> Unit, onFavorite: (String) -> Unit, modifier: Modifier = Modifier) {
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val columnWidth = if (landscape) (maxWidth * .28f).coerceIn(220.dp, 360.dp) else maxWidth
        val start = clock / HALF_HOUR * HALF_HOUR
        Column {
            if (landscape) Row(Modifier.fillMaxWidth().height(36.dp).background(MaterialTheme.colorScheme.surfaceVariant), verticalAlignment = Alignment.CenterVertically) {
                Text("Channels", Modifier.width(columnWidth).padding(start = 16.dp), style = MaterialTheme.typography.labelLarge)
                Row(Modifier.weight(1f)) {
                    repeat(6) { slot -> Text(timeLabel(start + slot * HALF_HOUR), Modifier.weight(1f).padding(start = 8.dp), style = MaterialTheme.typography.labelMedium) }
                }
            }
            Box(Modifier.weight(1f)) {
                LazyColumn(Modifier.fillMaxSize().testTag("guide-list"), state = state) {
                    items(rows, key = { it.id }, contentType = { "channel" }) { channel ->
                        val hasGuide = repository.hasGuide(channel)
                        val unavailable = repository.availability.isUnavailable(channel, routingActive)
                        val playing = channel.id == playingId
                        val country = directory.details[channel.id]?.country ?: channel.country.orEmpty()
                        val schedule = programs[channel.id].orEmpty()
                        val (now, _) = GuideSchedule.nowNext(schedule, clock)
                        val color = when {
                            playing -> MaterialTheme.colorScheme.primary.copy(alpha = .23f)
                            hasGuide -> MaterialTheme.colorScheme.primary.copy(alpha = .07f)
                            else -> Color.Transparent
                        }
                        Row(Modifier.fillMaxWidth().testTag("guide-row-${channel.id}")
                            .semantics { channelCountry = country; contentDescription = "Country: $country"; selected = playing }
                            .background(color).clickable { onPlay(channel) }.height(if (landscape) 80.dp else 76.dp)
                            .alpha(if (unavailable) .55f else 1f), verticalAlignment = Alignment.CenterVertically) {
                            if (playing) Box(Modifier.width(3.dp).fillMaxHeight().background(MaterialTheme.colorScheme.primary))
                            Row(Modifier.width(if (playing) columnWidth - 3.dp else columnWidth).padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                                ChannelLogo(channel)
                                Column(Modifier.weight(1f).padding(horizontal = 10.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Text(channel.name, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                                    if (unavailable) Text("Unavailable", style = MaterialTheme.typography.labelSmall)
                                    else if (!landscape && now != null) Text(now.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                                IconButton(onClick = { onFavorite(channel.id) }) {
                                    Icon(if (channel.id in favorites) Icons.Filled.Star else Icons.Filled.StarBorder,
                                        if (channel.id in favorites) "Remove ${channel.name} from favorites" else "Add ${channel.name} to favorites",
                                        tint = if (channel.id in favorites) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                                }
                            }
                            if (landscape && hasGuide) ProgramTimeline(schedule, start, clock, Modifier.weight(1f).fillMaxHeight())
                        }
                        HorizontalDivider(color = Color.White.copy(alpha = .07f))
                    }
                }
                if (rows.isEmpty()) Text("No channels match your filters", Modifier.align(Alignment.Center).padding(24.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun ProgramTimeline(programs: List<GuideProgram>, start: Long, clock: Long, modifier: Modifier) {
    BoxWithConstraints(modifier.clipToBounds()) {
        val width = maxWidth
        programs.filter { it.stopMillis > start && it.startMillis < start + WINDOW }.forEach { program ->
            val left = (program.startMillis.coerceAtLeast(start) - start).toFloat() / WINDOW
            val right = (program.stopMillis.coerceAtMost(start + WINDOW) - start).toFloat() / WINDOW
            val live = clock >= program.startMillis && clock < program.stopMillis
            if (right > left) Column(Modifier.offset(x = width * left).width(width * (right - left)).fillMaxHeight().padding(3.dp)
                .clip(RoundedCornerShape(6.dp)).background(if (live) MaterialTheme.colorScheme.primary.copy(alpha = .2f) else Color.White.copy(alpha = .06f)).padding(8.dp), verticalArrangement = Arrangement.Center) {
                Text(program.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium)
                Text("${if (live) "Now · " else ""}${timeLabel(program.startMillis)} – ${timeLabel(program.stopMillis)}", maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        val fraction = (clock - start).toFloat() / WINDOW
        if (fraction in 0f..1f) Box(Modifier.offset(x = width * fraction).width(1.dp).fillMaxHeight().background(MaterialTheme.colorScheme.primary))
    }
}

@Composable
internal fun ChannelLogo(channel: Channel, size: Dp = 40.dp) {
    var logoLoaded by remember(channel.logoUrl) { mutableStateOf(false) }
    Box(Modifier.size(size).clip(RoundedCornerShape(7.dp)).background(Color.White.copy(alpha = .12f)), contentAlignment = Alignment.Center) {
        if (!logoLoaded) Text(channel.name.firstOrNull()?.uppercaseChar()?.toString().orEmpty(), color = Color.White, style = MaterialTheme.typography.titleMedium)
        AsyncImage(channel.logoUrl, contentDescription = null, modifier = Modifier.fillMaxSize().padding(3.dp), contentScale = ContentScale.Fit, onSuccess = { logoLoaded = true }, onError = { logoLoaded = false })
    }
}

@Composable
internal fun NowNextDetails(channel: Channel?, now: GuideProgram?, next: GuideProgram?, modifier: Modifier) {
    LazyColumn(modifier.padding(horizontal = 24.dp, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                if (channel != null) ChannelLogo(channel, 48.dp)
                Text(channel?.name ?: "Choose a channel", style = MaterialTheme.typography.headlineSmall)
            }
        }
        if (now != null) {
            item {
                Text("NOW · ${timeLabel(now.startMillis)} – ${timeLabel(now.stopMillis)}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
                Text(now.title, style = MaterialTheme.typography.titleLarge)
            }
            now.description?.takeIf { it.isNotBlank() }?.let { description -> item { Text(description, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) } }
        } else item { Text("Program details are unavailable", color = MaterialTheme.colorScheme.onSurfaceVariant) }
        if (next != null) item {
            HorizontalDivider(Modifier.padding(bottom = 12.dp))
            Text("NEXT · ${timeLabel(next.startMillis)}", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
            Text(next.title, style = MaterialTheme.typography.titleMedium)
        }
    }
}

private fun timeLabel(millis: Long): String = SimpleDateFormat("h:mm a", Locale.US).format(Date(millis))
