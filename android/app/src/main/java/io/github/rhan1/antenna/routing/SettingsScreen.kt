package io.github.rhan1.antenna.routing

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable fun SettingsScreen(router: AppStreamRouter, onClose: () -> Unit) {
    val settings by router.store.settings.collectAsState()
    val scope = rememberCoroutineScope()
    var user by remember(settings.nordUsername) { mutableStateOf(settings.nordUsername.orEmpty()) }
    var password by remember(settings.nordPassword) { mutableStateOf(settings.nordPassword.orEmpty()) }
    var show by remember { mutableStateOf(false) }
    var country by remember { mutableStateOf("US") }
    var result by remember { mutableStateOf("") }
    var testing by remember { mutableStateOf(false) }
    MaterialTheme(colorScheme = darkColorScheme(primary = Color(0xFF2EB8B0))) {
        Scaffold(topBar = { TopAppBar(title = { Text("Settings") }, navigationIcon = { IconButton(onClick = onClose) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back") } }) }) { padding ->
            Column(Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.fillMaxWidth().widthIn(max = 720.dp).padding(24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("Region routing", style = MaterialTheme.typography.headlineSmall)
                    ProviderSelector(settings.provider) { p -> router.store.update { it.copy(provider = p) } }
                    if (settings.provider == ProviderKind.NORD) {
                        OutlinedTextField(user, { user = it }, label = { Text("Username") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
                        OutlinedTextField(password, { password = it }, label = { Text("Password") }, modifier = Modifier.fillMaxWidth(), singleLine = true, visualTransformation = if (show) VisualTransformation.None else PasswordVisualTransformation(), trailingIcon = { TextButton(onClick = { show = !show }) { Text(if (show) "Hide" else "Show") } })
                        Text("Use your NordVPN service credentials (Nord Account → Manual setup), not your email login.")
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(onClick = { router.store.importNord(user, password, settings.routeBlocked) }, enabled = user.isNotBlank() && password.isNotBlank()) { Text("Save") }
                            OutlinedButton(onClick = { router.store.update { it.copy(nordUsername = null, nordPassword = null) }; user = ""; password = "" }) { Text("Remove") }
                        }
                    }
                    if (settings.provider == ProviderKind.CUSTOM) {
                        settings.customRows.forEachIndexed { index, row ->
                            key(index) { ProxyRowEditor(row, onChange = { next -> router.store.update { s -> s.copy(customRows = s.customRows.toMutableList().apply { set(index, next) }) } }, onDelete = { router.store.update { s -> s.copy(customRows = s.customRows.filterIndexed { i, _ -> i != index }) } }) }
                        }
                        OutlinedButton(onClick = { router.store.update { it.copy(customRows = it.customRows + CustomProxyRow("", "", 0, ProxyScheme.HTTP)) } }) { Text("Add") }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) { Text("Route blocked channels", Modifier.weight(1f)); Switch(settings.routeBlocked, { enabled -> router.store.update { it.copy(routeBlocked = enabled) } }) }
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedTextField(country, { country = it }, label = { Text("Country") }, modifier = Modifier.weight(1f), singleLine = true)
                        Button(enabled = !testing, onClick = { testing = true; scope.launch { result = router.test(country).fold({ it }, { it.message ?: "Proxy check failed" }); testing = false } }) { Text("Test") }
                    }
                    if (result.isNotEmpty()) Text(result)
                    Text("Stored encrypted on this tablet. Only Antenna's video traffic uses the proxy.")
                }
            }
        }
    }
}
@Composable private fun ProviderSelector(selected: ProviderKind, onSelect: (ProviderKind) -> Unit) {
    Row { listOf(ProviderKind.NONE to "None", ProviderKind.NORD to "NordVPN", ProviderKind.CUSTOM to "Custom proxies").forEach { (kind, label) -> Row(verticalAlignment = Alignment.CenterVertically) { RadioButton(selected == kind, onClick = { onSelect(kind) }); Text(label) } } }
}
@OptIn(ExperimentalMaterial3Api::class)
@Composable private fun ProxyRowEditor(row: CustomProxyRow, onChange: (CustomProxyRow) -> Unit, onDelete: () -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    var port by remember(row.port) { mutableStateOf(row.port.takeIf { it != 0 }?.toString().orEmpty()) }
    var show by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedTextField(row.country, { onChange(row.copy(country = it)) }, label = { Text("Country") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        OutlinedTextField(row.host, { onChange(row.copy(host = it)) }, label = { Text("Host") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        OutlinedTextField(port, { port = it; onChange(row.copy(port = it.toIntOrNull() ?: 0)) }, label = { Text("Port") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        Box { OutlinedButton(onClick = { expanded = true }) { Text(row.scheme.name) }; DropdownMenu(expanded, onDismissRequest = { expanded = false }) { ProxyScheme.entries.forEach { scheme -> DropdownMenuItem(text = { Text(scheme.name) }, onClick = { onChange(row.copy(scheme = scheme)); expanded = false }) } } }
        OutlinedTextField(row.username.orEmpty(), { onChange(row.copy(username = it.ifEmpty { null })) }, label = { Text("Username (optional)") }, modifier = Modifier.fillMaxWidth(), singleLine = true)
        OutlinedTextField(row.password.orEmpty(), { onChange(row.copy(password = it.ifEmpty { null })) }, label = { Text("Password (optional)") }, modifier = Modifier.fillMaxWidth(), singleLine = true, visualTransformation = if (show) VisualTransformation.None else PasswordVisualTransformation(), trailingIcon = { TextButton(onClick = { show = !show }) { Text(if (show) "Hide" else "Show") } })
        validate(row)?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        TextButton(onClick = onDelete) { Text("Delete") }
        HorizontalDivider()
    }
}
