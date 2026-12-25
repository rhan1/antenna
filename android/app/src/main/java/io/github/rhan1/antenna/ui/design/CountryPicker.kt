package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.core.CountryMatcher

/** Searchable country sheet; matching and alias ordering stay in CountryMatcher. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CountryPicker(spec: Spec, options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit, onDismiss: () -> Unit) {
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val keyboard = LocalSoftwareKeyboardController.current
    val pick: (String?) -> Unit = { keyboard?.hide(); onPick(it) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheet,
        shape = RoundedCornerShape(topStart = 14.dp, topEnd = 14.dp),
        containerColor = AntennaColors.secondaryBackground, contentColor = Color.White,
        scrimColor = Color.Black.copy(alpha = .45f)) {
        Column(Modifier.fillMaxWidth().heightIn(max = 520.dp).padding(horizontal = 20.dp).padding(bottom = 16.dp)) {
            Text("Country", fontSize = spec.t(15f), color = Color.White, modifier = Modifier.padding(bottom = 10.dp))
            PickerBody(spec, options, selectedCode, pick,
                sheet.currentValue == SheetValue.Expanded && !sheet.isAnimationRunning)
        }
    }
}

@Composable
private fun PickerBody(spec: Spec, options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit, sheetShown: Boolean) {
    var query by remember { mutableStateOf("") }
    val initial = remember { options.indexOfFirst { it.code == selectedCode } }
    var highlighted by remember { mutableIntStateOf(initial) }
    val rows = remember(options, query) { CountryMatcher.rank(options, query) }
    val focus = remember { FocusRequester() }
    var searchFocused by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    val window = LocalWindowInfo.current
    val list = rememberLazyListState(initialFirstVisibleItemIndex = initial + 1)
    val submit: () -> Unit = {
        if (query.isEmpty() && highlighted < 0) onPick(null)
        else rows.getOrNull(highlighted)?.let { onPick(it.code) }
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(AntennaColors.fill).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Filled.Search, null, tint = AntennaColors.secondaryLabel, modifier = Modifier.size(14.dp))
            BasicTextField(query, { query = it; highlighted = if (it.isEmpty()) -1 else 0 }, singleLine = true,
                textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)), cursorBrush = SolidColor(AntennaColors.teal),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submit() }, onGo = { submit() }, onSearch = { submit() }),
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("country-search")
                    .semantics { contentDescription = "Type a country" }.focusRequester(focus)
                    .onFocusChanged { searchFocused = it.isFocused }
                    .onPreviewKeyEvent { e ->
                        if (e.type != KeyEventType.KeyDown) false else when (e.key) {
                            Key.DirectionDown -> { highlighted = (highlighted + 1).coerceAtMost((rows.size - 1).coerceAtLeast(0)); true }
                            Key.DirectionUp -> { highlighted = (highlighted - 1).coerceAtLeast(if (query.isEmpty()) -1 else 0); true }
                            Key.Enter, Key.NumPadEnter -> { submit(); true }
                            else -> false
                        }
                    },
                decorationBox = { inner ->
                    Box(contentAlignment = Alignment.CenterStart) {
                        if (query.isEmpty()) Text("Type a country", color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f))
                        inner()
                    }
                })
        }
        LazyColumn(Modifier.fillMaxWidth().weight(1f).testTag("country-list"), state = list) {
            if (query.isEmpty()) item {
                PickerRow(spec, "Any country", selectedCode == null, highlighted < 0, "ANY") { onPick(null) }
            }
            itemsIndexed(rows, key = { _, r -> r.code }) { i, r ->
                PickerRow(spec, "${r.flag} ${r.name} (${r.count})", selectedCode == r.code, i == highlighted, r.code) { onPick(r.code) }
            }
            if (rows.isEmpty()) item {
                Text("No country matches “$query”", Modifier.padding(8.dp), color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
            }
        }
    }
    LaunchedEffect(sheetShown, window.isWindowFocused) {
        if (!sheetShown || !window.isWindowFocused) return@LaunchedEffect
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
    LaunchedEffect(highlighted, rows) {
        if (rows.isNotEmpty()) list.animateScrollToItem((highlighted + if (query.isEmpty()) 1 else 0).coerceAtLeast(0))
    }
}

@Composable
private fun PickerRow(spec: Spec, label: String, selected: Boolean, highlighted: Boolean, code: String, onClick: () -> Unit) {
    val active = highlighted
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("country-row-$code").clip(RoundedCornerShape(8.dp))
        .background(if (active) AntennaColors.teal else Color.Transparent).clickable(onClick = onClick)
        .padding(horizontal = 8.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), color = if (active) Color.Black else Color.White, fontSize = spec.t(13f), maxLines = 1)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = if (active) Color.Black else AntennaColors.teal, modifier = Modifier.size(14.dp))
    }
}
