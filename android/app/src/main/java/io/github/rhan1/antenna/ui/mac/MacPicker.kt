package io.github.rhan1.antenna.ui.mac

import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import io.github.rhan1.antenna.core.CountryMatcher

/** The Mac country picker (type-to-filter list), shown as a popover (A), a bottom sheet (B) or a centered panel (C). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun MacCountryPicker(spec: MacSpec, options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit, onDismiss: () -> Unit) {
    when (spec.picker) {
        PickerStyle.Popover -> Popup(offset = IntOffset(0, with(LocalDensity.current) { spec.d(34f).roundToPx() }), onDismissRequest = onDismiss,
            properties = PopupProperties(focusable = true)) {
            Box(Modifier.size(spec.d(280f), spec.d(380f)).shadow(spec.d(12f), RoundedCornerShape(spec.d(10f))).clip(RoundedCornerShape(spec.d(10f)))
                .background(spec.popoverColor).border(1.dp1(), Color.White.copy(alpha = .12f), RoundedCornerShape(spec.d(10f))).padding(spec.d(10f))) {
                PickerBody(spec, options, selectedCode, onPick)
            }
        }
        PickerStyle.BottomSheet -> ModalBottomSheet(onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = spec.popoverColor, contentColor = Color.White, scrimColor = Color.Black.copy(alpha = .45f)) {
            Column(Modifier.fillMaxWidth().heightIn(max = spec.d(560f)).padding(horizontal = spec.d(20f)).padding(bottom = spec.d(16f))) {
                Text("Country", fontSize = spec.t(15f), color = Color.White, modifier = Modifier.padding(bottom = spec.d(10f)))
                PickerBody(spec, options, selectedCode, onPick)
            }
        }
        PickerStyle.Panel -> Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Box(Modifier.width(spec.d(if (spec.apple) 480f else 420f)).heightIn(max = spec.d(460f)).clip(RoundedCornerShape(spec.d(if (spec.apple) 14f else 10f))).background(spec.popoverColor)
                .border(1.dp1(), Color.White.copy(alpha = .12f), RoundedCornerShape(spec.d(10f))).padding(spec.d(10f))) {
                PickerBody(spec, options, selectedCode, onPick)
            }
        }
    }
}

private fun Int.dp1() = androidx.compose.ui.unit.Dp(this.toFloat())

@Composable
private fun PickerBody(spec: MacSpec, options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit) {
    var query by remember { mutableStateOf("") }
    var highlighted by remember { mutableIntStateOf(0) }
    val rows = remember(options, query) { CountryMatcher.rank(options, query) }
    val focus = remember { FocusRequester() }
    val list = rememberLazyListState()
    val submit = { rows.getOrNull(highlighted)?.let { onPick(it.code) } }
    Column(verticalArrangement = Arrangement.spacedBy(spec.d(6f))) {
        Row(Modifier.fillMaxWidth().heightIn(min = spec.minTarget).clip(RoundedCornerShape(spec.d(if (spec.apple) 10f else 6f))).background(if (spec.apple) AppleColors.fill else Color.White.copy(alpha = .07f))
            .padding(horizontal = spec.d(8f), vertical = spec.d(6f)), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(spec.d(6f))) {
            Icon(Icons.Filled.Search, null, tint = Color.White.copy(alpha = .5f), modifier = Modifier.size(spec.d(14f)))
            Box(Modifier.weight(1f)) {
                if (query.isEmpty()) Text("Type a country", color = Color.White.copy(alpha = .35f), fontSize = spec.t(13f))
                BasicTextField(query, { query = it; highlighted = 0 }, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
                    cursorBrush = SolidColor(MacColors.teal), keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { submit() }, onDone = { submit() }),
                    modifier = Modifier.fillMaxWidth().testTag("country-search").semantics { contentDescription = "Type a country" }.focusRequester(focus)
                        .onPreviewKeyEvent { e ->
                            if (e.type != KeyEventType.KeyDown) false else when (e.key) {
                                Key.DirectionDown -> { highlighted = (highlighted + 1).coerceAtMost((rows.size - 1).coerceAtLeast(0)); true }
                                Key.DirectionUp -> { highlighted = (highlighted - 1).coerceAtLeast(0); true }
                                Key.Enter, Key.NumPadEnter -> { submit(); true }
                                else -> false
                            }
                        })
            }
        }
        LazyColumn(Modifier.fillMaxWidth(), state = list) {
            if (query.isEmpty()) {
                item { PickerRow(spec, "All Countries", selectedCode == null, false) { onPick(null) } }
                item { HorizontalDivider(Modifier.padding(vertical = spec.d(3f)), color = Color.White.copy(alpha = .12f)) }
            }
            itemsIndexed(rows, key = { _, r -> r.code }) { i, r ->
                PickerRow(spec, "${r.flag} ${r.name} (${r.count})", selectedCode == r.code, i == highlighted) { onPick(r.code) }
            }
            if (rows.isEmpty()) item { Text("No country matches “$query”", Modifier.padding(spec.d(8f)), color = Color.White.copy(alpha = .5f), fontSize = spec.t(13f)) }
        }
    }
    LaunchedEffect(Unit) { withFrameNanos { }; runCatching { focus.requestFocus() } }
    LaunchedEffect(highlighted, rows) { if (rows.isNotEmpty()) list.animateScrollToItem(highlighted.coerceIn(rows.indices) + if (query.isEmpty()) 2 else 0) }
}

@Composable
private fun PickerRow(spec: MacSpec, label: String, selected: Boolean, highlighted: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = spec.minTarget).clip(RoundedCornerShape(spec.d(5f)))
        .background(if (highlighted) MacColors.teal.copy(alpha = if (spec.apple) .35f else .25f) else Color.Transparent)
        .then(if (spec.focusRings && highlighted) Modifier.border(spec.d(2f), MacColors.teal, RoundedCornerShape(spec.d(5f))) else Modifier)
        .clickable(onClick = onClick).padding(horizontal = spec.d(8f), vertical = spec.d(5f)), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), color = Color.White, fontSize = spec.t(13f), maxLines = 1)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = MacColors.teal, modifier = Modifier.size(spec.d(14f)))
    }
}
