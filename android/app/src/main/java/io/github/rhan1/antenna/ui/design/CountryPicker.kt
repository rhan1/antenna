package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.InteractionSource
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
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
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.LocalIsTv
import io.github.rhan1.antenna.core.CountryMatcher
import kotlinx.coroutines.delay

/** The row that has the keys after a sheet's list changed: the same entry, else the one now in its place; null when none is left. */
internal fun tvRowAfter(ids: List<String>, id: String?, place: Int): Int? =
    ids.indexOf(id).takeIf { it >= 0 } ?: place.coerceAtMost(ids.lastIndex).takeIf { it >= 0 }

/** In the open search field of a sheet on a TV, Enter closes the keyboard as Done does and Up stays; picking is for the rows. */
internal fun TvField.onSheetKey(key: Key, type: KeyEventType): Boolean {
    if (isOk(key) && type == KeyEventType.KeyUp) close()
    return isOk(key) || key == Key.DirectionUp
}

/** The keys in a searchable sheet on a TV: they start on the chosen row and are always on a row or on the field, whatever the list does. */
internal class TvRows(private val list: LazyListState, val field: TvField, val byNumber: TvList) {
    private val stops = mutableMapOf<String, FocusRequester>()
    /** The row that has the keys; null while the field has them. */
    private var last: String? = null
    private var place = 0
    var inSheet by mutableStateOf(false)

    fun stop(id: String) = stops.getOrPut(id) { FocusRequester() }
    fun onRow(id: String, index: Int) { last = id; place = index }
    fun onField() { last = null; place = 0 }

    suspend fun settle(ids: List<String>, chosen: String?, input: InputModeManager) {
        withFrameNanos { } // the changed list is laid out
        if (inSheet && last == null) { list.scrollToItem(0); return } // typing: the best match is on top
        val row = tvRowAfter(ids, last ?: chosen, place)
        if (row == null) {
            if (last == null) delay(3000) // the list may still be loading
            field.stop.take(input)
            return
        }
        val seen = list.layoutInfo.visibleItemsInfo.any { it.index == row }
        if (inSheet && seen && ids[row] == last) { place = row; return }
        if (!seen) list.scrollToItem(row)
        stop(ids[row]).take(input)
    }
}

@Composable
internal fun rememberTvRows(list: LazyListState, field: TvField): TvRows {
    val byNumber = rememberTvList(list)
    return remember { TvRows(list, field, byNumber) }
}

@Composable
internal fun TvRows.Follow(ids: List<String>, chosen: String?, shown: Boolean) {
    val input = LocalInputModeManager.current
    LaunchedEffect(ids, inSheet, shown) { if (shown) settle(ids, chosen, input) }
}

/** The visible surface of the search field. The sheet's handle above it is no stop, so Up stays here. */
@Composable
internal fun Modifier.tvSheetField(rows: TvRows): Modifier {
    if (!LocalIsTv.current) return this
    return onFocusChanged { if (it.hasFocus) rows.onField() }.focusProperties { up = FocusRequester.Cancel }
        .tvFieldStop(rows.field, RoundedCornerShape(10.dp))
}

/** One row of the list; Up from the first one leads to the field. */
@Composable
internal fun Modifier.tvSheetRow(rows: TvRows, id: String, index: Int, source: InteractionSource): Modifier {
    if (!LocalIsTv.current) return this
    return tvFocus(source).tvListRow(rows.byNumber, index).focusRequester(rows.stop(id)).onFocusChanged { if (it.isFocused) rows.onRow(id, index) }
        .focusProperties { if (index == 0) up = rows.field.stop }
}

/** Searchable country sheet; matching and alias ordering stay in CountryMatcher. [startAtTop]: [selectedCode] is only the default, so the list opens at its top and not far down on that country. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CountryPicker(spec: Spec, options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit, onDismiss: () -> Unit, startAtTop: Boolean = false) {
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val keyboard = LocalSoftwareKeyboardController.current
    val pick: (String?) -> Unit = { keyboard?.hide(); onPick(it) }
    ModalBottomSheet(onDismissRequest = onDismiss, sheetState = sheet,
        shape = RoundedCornerShape(topStart = 14.dp, topEnd = 14.dp),
        containerColor = AntennaColors.secondaryBackground, contentColor = Color.White,
        scrimColor = Color.Black.copy(alpha = .45f)) {
        Column(Modifier.tvMenu().fillMaxWidth().heightIn(max = 520.dp).padding(horizontal = 20.dp).padding(bottom = 16.dp)) {
            Text("Country", fontSize = spec.t(15f), color = Color.White, modifier = Modifier.padding(bottom = 10.dp))
            PickerBody(spec, options, selectedCode, startAtTop, pick,
                sheet.currentValue == SheetValue.Expanded && !sheet.isAnimationRunning)
        }
    }
}

@Composable
private fun PickerBody(spec: Spec, options: List<CountryMatcher.Option>, selectedCode: String?, startAtTop: Boolean, onPick: (String?) -> Unit, sheetShown: Boolean) {
    var query by remember { mutableStateOf("") }
    val startCode = selectedCode.takeUnless { startAtTop }
    val initial = remember { options.indexOfFirst { it.code == startCode } }
    var highlighted by remember { mutableIntStateOf(initial) }
    val rows = remember(options, query) { CountryMatcher.rank(options, query) }
    val focus = remember { FocusRequester() }
    var searchFocused by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    val window = LocalWindowInfo.current
    val list = rememberLazyListState(initialFirstVisibleItemIndex = initial + 1)
    val isTv = LocalIsTv.current
    val field = rememberTvField()
    val tvRows = rememberTvRows(list, field)
    val above = if (query.isEmpty()) 1 else 0
    val submit: () -> Unit = {
        if (isTv) field.close()
        else if (query.isEmpty() && highlighted < 0) onPick(null)
        else rows.getOrNull(highlighted)?.let { onPick(it.code) }
    }
    Column(if (isTv) Modifier.onFocusChanged { tvRows.inSheet = it.hasFocus } else Modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(Modifier.fillMaxWidth().tvSheetField(tvRows).clip(RoundedCornerShape(10.dp)).background(AntennaColors.fill).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Filled.Search, null, tint = AntennaColors.secondaryLabel, modifier = Modifier.size(14.dp))
            BasicTextField(query, { query = it; highlighted = if (it.isEmpty()) -1 else 0 }, singleLine = true,
                textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)), cursorBrush = SolidColor(AntennaColors.teal),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                keyboardActions = KeyboardActions(onDone = { submit() }, onGo = { submit() }, onSearch = { submit() }),
                modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("country-search")
                    .semantics { contentDescription = "Type a country" }.focusRequester(focus).tvFieldText(field)
                    .onFocusChanged { searchFocused = it.isFocused }
                    .onPreviewKeyEvent { e ->
                        if (isTv) field.onSheetKey(e.key, e.type) else if (e.type != KeyEventType.KeyDown) false else when (e.key) {
                            Key.DirectionDown -> { highlighted = (highlighted + 1).coerceAtMost((rows.size - 1).coerceAtLeast(0)); true }
                            Key.DirectionUp -> { highlighted = (highlighted - 1).coerceAtLeast(if (query.isEmpty()) -1 else 0); true }
                            else -> if (isOk(e.key)) { submit(); true } else false
                        }
                    },
                decorationBox = { inner ->
                    Box(contentAlignment = Alignment.CenterStart) {
                        if (query.isEmpty()) Text("Type a country", color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f))
                        inner()
                    }
                })
        }
        LazyColumn(Modifier.fillMaxWidth().weight(1f).tvList(tvRows.byNumber).testTag("country-list"), state = list) {
            if (query.isEmpty()) item {
                PickerRow(spec, "Any country", selectedCode == null, highlighted < 0, "ANY", tvRows, 0) { onPick(null) }
            }
            itemsIndexed(rows, key = { _, r -> r.code }) { i, r ->
                PickerRow(spec, "${r.flag} ${r.name} (${r.count})", selectedCode == r.code, i == highlighted, r.code, tvRows, i + above) { onPick(r.code) }
            }
            if (rows.isEmpty()) item {
                Text("No country matches “$query”", Modifier.padding(8.dp), color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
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
    if (isTv) tvRows.Follow(remember(rows, above) { List(above) { "ANY" } + rows.map { it.code } }, startCode ?: "ANY", sheetShown && window.isWindowFocused)
    LaunchedEffect(highlighted, rows) {
        if (!isTv && rows.isNotEmpty()) list.animateScrollToItem((highlighted + if (query.isEmpty()) 1 else 0).coerceAtLeast(0))
    }
}

@Composable
private fun PickerRow(spec: Spec, label: String, selected: Boolean, highlighted: Boolean, code: String, tvRows: TvRows, index: Int, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    val focused by source.collectIsFocusedAsState()
    val active = if (LocalIsTv.current) focused else highlighted
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("country-row-$code").tvSheetRow(tvRows, code, index, source).clip(RoundedCornerShape(8.dp))
        .background(if (active) AntennaColors.teal else Color.Transparent).clickable(source, LocalIndication.current, onClick = onClick)
        .padding(horizontal = 8.dp, vertical = 5.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), color = if (active) Color.Black else Color.White, fontSize = spec.t(13f), maxLines = 1)
        if (selected) Icon(Icons.Filled.Check, "Selected", tint = if (active) Color.Black else AntennaColors.teal, modifier = Modifier.size(14.dp))
    }
}
