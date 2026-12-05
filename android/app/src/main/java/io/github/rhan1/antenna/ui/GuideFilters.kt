package io.github.rhan1.antenna.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import androidx.compose.ui.window.PopupPositionProvider
import io.github.rhan1.antenna.core.GuideFilterState
import io.github.rhan1.antenna.data.AntennaRepository
import io.github.rhan1.antenna.data.FilterOption
import java.text.NumberFormat
import java.util.Locale

@Composable
internal fun GuideFilters(repository: AntennaRepository, filter: GuideFilterState, count: Int, loading: Boolean, onChange: (GuideFilterState) -> Unit, onSettings: () -> Unit) {
    var countryOpen by remember { mutableStateOf(false) }
    val catalog by repository.catalog.collectAsState()
    val index by repository.index.collectAsState()
    val directory by repository.directory.collectAsState()
    val countries = remember(catalog, index, filter.region) { repository.countryOptions(filter) }
    Surface(color = MaterialTheme.colorScheme.surface) {
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            OutlinedTextField(filter.searchText, { onChange(filter.copy(searchText = it)) },
                placeholder = { Text("Search channels") }, singleLine = true,
                leadingIcon = { Icon(Icons.Filled.Search, null) },
                trailingIcon = { if (filter.searchText.isNotEmpty()) IconButton(onClick = { onChange(filter.copy(searchText = "")) }) { Icon(Icons.Filled.Clear, "Clear search") } },
                modifier = Modifier.width(240.dp))
            Pill("Favorites", filter.favoritesOnly, { onChange(filter.copy(favoritesOnly = !filter.favoritesOnly)) })
            Pill("Has guide", filter.hasGuideOnly, { onChange(filter.copy(hasGuideOnly = !filter.hasGuideOnly)) })
            Pill("Hide unavailable", filter.hideUnavailable, { onChange(filter.copy(hideUnavailable = !filter.hideUnavailable)) })
            OptionPill("Region", filter.region, index.region(filter.region.orEmpty())?.name, { repository.regionOptions(filter) }) { onChange(filter.copy(region = it, country = null, subdivision = null)) }
            val name = countries.firstOrNull { it.code == filter.country }?.name ?: catalog.countries.firstOrNull { it.code == filter.country }?.name ?: filter.country
            Pill(shortLabel(name?.let { "Country: $it" } ?: "Country") + " ▾", filter.country != null, { countryOpen = true }, Modifier.testTag("pill-country"))
            OptionPill("Category", filter.category, catalog.categories.firstOrNull { it.id == filter.category }?.name, { repository.categoryOptions(filter) }) { onChange(filter.copy(category = it)) }
            OptionPill("Language", filter.language, directory.languages.firstOrNull { it.code == filter.language }?.name, { repository.languageOptions(filter) }) { onChange(filter.copy(language = it)) }
            Text("${NumberFormat.getIntegerInstance(Locale.US).format(count)} channels", Modifier.testTag("channel-count").padding(horizontal = 4.dp), maxLines = 1)
            if (loading) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
            IconButton(onClick = onSettings) { Icon(Icons.Filled.Settings, "Settings") }
        }
    }
    if (countryOpen) CountryPicker(countries, filter.country, onPick = {
        onChange(filter.copy(country = it, subdivision = null)); countryOpen = false
    }, onDismiss = { countryOpen = false })
}

private fun shortLabel(text: String): String = if (text.length > 24) text.take(23) + "…" else text

@Composable
private fun Pill(label: String, active: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    Button(onClick, modifier.heightIn(min = 48.dp), shape = CircleShape,
        colors = ButtonDefaults.buttonColors(containerColor = if (active) MaterialTheme.colorScheme.primary else Color.White.copy(alpha = .1f),
            contentColor = if (active) MaterialTheme.colorScheme.onPrimary else Color.White),
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)) { Text(label, maxLines = 1) }
}

@Composable
private fun OptionPill(label: String, selected: String?, selectedName: String?, options: () -> List<FilterOption>, onSelect: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    // Compute counted options only while the menu is in use.
    val rows = if (open) options() else emptyList()
    Box {
        Pill(shortLabel(if (selected == null) label else "$label: ${selectedName ?: selected}") + " ▾", selected != null, { open = true })
        if (open) Popup(popupPositionProvider = FilterMenuPosition, onDismissRequest = { open = false }, properties = PopupProperties(focusable = true)) {
            Surface(shape = MaterialTheme.shapes.medium, shadowElevation = 8.dp) {
                LazyColumn(Modifier.width(280.dp).heightIn(max = 340.dp).background(MaterialTheme.colorScheme.surfaceContainer)) {
                    item { DropdownMenuItem(text = { Text("All ${if (label == "Category") "Categories" else label + "s"}") }, onClick = { onSelect(null); open = false }) }
                    items(rows, key = { it.code }) { option ->
                        DropdownMenuItem(text = { Text("${option.name} (${option.count})") }, onClick = { onSelect(option.code); open = false })
                    }
                }
            }
        }
    }
}

/** Keep counted menus inside the window even when their pills were scrolled to an edge. */
private object FilterMenuPosition : PopupPositionProvider {
    override fun calculatePosition(anchorBounds: IntRect, windowSize: IntSize, layoutDirection: LayoutDirection, popupContentSize: IntSize): IntOffset {
        val x = anchorBounds.left.coerceIn(0, (windowSize.width - popupContentSize.width).coerceAtLeast(0))
        val y = if (anchorBounds.bottom + popupContentSize.height <= windowSize.height) anchorBounds.bottom
            else (anchorBounds.top - popupContentSize.height).coerceAtLeast(0)
        return IntOffset(x, y)
    }
}
