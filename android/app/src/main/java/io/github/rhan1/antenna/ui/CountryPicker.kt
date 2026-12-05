package io.github.rhan1.antenna.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import io.github.rhan1.antenna.core.CountryMatcher

@Composable
fun CountryPicker(options: List<CountryMatcher.Option>, selectedCode: String?, onPick: (String?) -> Unit, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    var highlighted by remember { mutableIntStateOf(0) }
    val matches = remember(options, query) { CountryMatcher.rank(options, query) }
    val rows = remember(matches, query) { if (query.isBlank()) listOf<CountryMatcher.Option?>(null) + matches else matches }
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    val list = rememberLazyListState()
    val pick: (String?) -> Unit = { keyboard?.hide(); onPick(it) }
    val submit = { if (rows.isNotEmpty()) pick(rows[highlighted.coerceIn(rows.indices)]?.code) }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(Modifier.widthIn(max = 440.dp).fillMaxWidth(.92f).heightIn(max = 520.dp), shape = RoundedCornerShape(20.dp)) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text("Choose a country", style = MaterialTheme.typography.titleLarge)
                OutlinedTextField(query, onValueChange = { query = it; highlighted = 0 },
                    label = { Text("Type a country") }, singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                    keyboardActions = KeyboardActions(onSearch = { submit() }, onDone = { submit() }),
                    modifier = Modifier.fillMaxWidth().testTag("country-search").focusRequester(focus).onPreviewKeyEvent { event ->
                        if (event.type != KeyEventType.KeyDown) false else when (event.key) {
                            Key.DirectionDown -> { highlighted = (highlighted + 1).coerceAtMost((rows.size - 1).coerceAtLeast(0)); true }
                            Key.DirectionUp -> { highlighted = (highlighted - 1).coerceAtLeast(0); true }
                            Key.Enter, Key.NumPadEnter -> { submit(); true }
                            else -> false
                        }
                    })
                LazyColumn(Modifier.fillMaxWidth().weight(1f).testTag("country-list"), state = list) {
                    itemsIndexed(rows, key = { _, row -> row?.code ?: "ALL" }) { index, row ->
                        val isSelected = selectedCode == row?.code
                        Row(Modifier.fillMaxWidth().testTag("country-row-${row?.code ?: "ALL"}")
                            .semantics { selected = isSelected }
                            .background(if (index == highlighted) MaterialTheme.colorScheme.primary.copy(alpha = .22f) else androidx.compose.ui.graphics.Color.Transparent, RoundedCornerShape(8.dp))
                            .clickable { pick(row?.code) }.heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 10.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text(row?.let { "${it.flag} ${it.name} (${it.count})" } ?: "All Countries", Modifier.weight(1f))
                            if (isSelected) Icon(Icons.Filled.Check, "Selected", tint = MaterialTheme.colorScheme.primary)
                        }
                    }
                    if (matches.isEmpty() && query.isNotBlank()) item { Text("No country matches “$query”", Modifier.padding(12.dp)) }
                }
                TextButton(onClick = onDismiss, modifier = Modifier.align(Alignment.End)) { Text("Close") }
            }
        }
        LaunchedEffect(Unit) { withFrameNanos { }; focus.requestFocus(); keyboard?.show() }
        LaunchedEffect(highlighted, query) { if (rows.isNotEmpty()) list.animateScrollToItem(highlighted.coerceIn(rows.indices)) }
    }
}
