package io.github.rhan1.antenna.ui.mac

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.UnfoldMore
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.CustomProxyRow
import io.github.rhan1.antenna.routing.ProviderKind
import io.github.rhan1.antenna.routing.ProxyScheme
import kotlinx.coroutines.launch

/** The Mac "Regions" settings pane: title row, Provider / Mode rows, the provider's section, a footer with status and Save. */
@Composable
internal fun MacSettings(spec: MacSpec, router: AppStreamRouter, onClose: () -> Unit) {
    val settings by router.store.settings.collectAsState()
    val scope = rememberCoroutineScope()
    var provider by remember(settings.provider) { mutableStateOf(settings.provider) }
    var routeBlocked by remember(settings.routeBlocked) { mutableStateOf(settings.routeBlocked) }
    var user by remember(settings.nordUsername) { mutableStateOf(settings.nordUsername.orEmpty()) }
    var password by remember(settings.nordPassword) { mutableStateOf(settings.nordPassword.orEmpty()) }
    var status by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val secondary = Color.White.copy(alpha = .55f)
    Column(Modifier.fillMaxSize().background(if (spec.apple) AppleColors.background else MacColors.popover).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(spec.d(20f)), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
            Box(Modifier.sizeIn(minWidth = maxOf(spec.d(28f), spec.minTarget), minHeight = maxOf(spec.d(28f), spec.minTarget)).clip(RoundedCornerShape(spec.d(6f)))
                .clickable(onClick = onClose).semantics { contentDescription = "Back to guide" }, contentAlignment = Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, null, tint = Color.White, modifier = Modifier.size(spec.d(18f)))
            }
            Icon(Icons.Filled.Language, null, tint = Color.White, modifier = Modifier.size(spec.d(18f)))
            Text("Regions", fontSize = spec.t(17f), fontWeight = FontWeight.Bold, color = Color.White)
        }
        Divider()
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(spec.d(20f)), verticalArrangement = Arrangement.spacedBy(spec.d(18f))) {
            Column(Modifier.then(if (spec.apple) Modifier.clip(RoundedCornerShape(spec.d(10f))).background(AppleColors.secondaryBackground).padding(spec.d(16f)) else Modifier),
                verticalArrangement = Arrangement.spacedBy(spec.d(12f))) {
                FormRow(spec, "Provider") {
                    PopUp(spec, listOf(ProviderKind.NONE to "Off", ProviderKind.NORD to "NordVPN", ProviderKind.CUSTOM to "Custom proxies"), provider) { provider = it; status = "" }
                }
                FormRow(spec, "Route blocked channels") {
                    Switch(routeBlocked, { routeBlocked = it }, enabled = provider != ProviderKind.NONE,
                        colors = SwitchDefaults.colors(checkedTrackColor = MacColors.teal, checkedThumbColor = Color.White))
                }
            }
            Divider()
            when (provider) {
                ProviderKind.NONE -> Text("Region routing is off. Channels play through your current connection.", color = secondary, fontSize = spec.t(13f))
                ProviderKind.NORD -> Column(Modifier.then(if (spec.apple) Modifier.clip(RoundedCornerShape(spec.d(10f))).background(AppleColors.secondaryBackground).padding(spec.d(16f)) else Modifier),
                    verticalArrangement = Arrangement.spacedBy(spec.d(12f))) {
                    Text("Use the service credentials from your NordVPN account page under manual setup.", color = secondary, fontSize = spec.t(13f))
                    FormRow(spec, "Service username") { MacField(spec, user, "Leave blank to keep saved login", false) { user = it } }
                    FormRow(spec, "Service password") { MacField(spec, password, "Leave blank to keep saved password", true) { password = it } }
                    Text("Stored encrypted on this tablet. Only Antenna's video traffic uses the proxy.", color = secondary, fontSize = spec.t(12f))
                    Row(horizontalArrangement = Arrangement.spacedBy(spec.d(8f))) {
                        MacButton(spec, "Remove", enabled = !busy) { router.store.update { it.copy(nordUsername = null, nordPassword = null) }; user = ""; password = "" }
                        MacButton(spec, "Test", enabled = !busy) {
                            busy = true
                            scope.launch { status = router.test("US").fold({ it }, { it.message ?: "Proxy check failed" }); busy = false }
                        }
                    }
                    Text("Test resolves a United States proxy and checks its connection. Authentication is checked when a channel plays.", color = secondary, fontSize = spec.t(12f))
                }
                else -> Column(verticalArrangement = Arrangement.spacedBy(spec.d(12f))) {
                    Text("One HTTP or HTTPS proxy per country. SOCKS proxies are not supported.", color = secondary, fontSize = spec.t(13f))
                    settings.customRows.forEachIndexed { i, row -> Text("${row.country}  ${row.host}:${row.port}  ${row.scheme.name.lowercase()}", fontSize = spec.t(13f), color = Color.White, modifier = Modifier.semantics { contentDescription = "Proxy ${i + 1}" }) }
                    MacButton(spec, "Add", enabled = true) { router.store.update { it.copy(customRows = it.customRows + CustomProxyRow("", "", 0, ProxyScheme.HTTP)) } }
                }
            }
        }
        Divider()
        Row(Modifier.fillMaxWidth().padding(spec.d(20f)), verticalAlignment = Alignment.CenterVertically) {
            Text(status, Modifier.weight(1f), fontSize = spec.t(12f), color = Color.White)
            MacButton(spec, "Save", enabled = !busy, prominent = true) {
                if (provider == ProviderKind.NORD && user.isNotBlank() && password.isNotBlank()) router.store.importNord(user, password, routeBlocked)
                else router.store.update { it.copy(provider = provider, routeBlocked = routeBlocked) }
                status = "Saved"
            }
        }
    }
}

@Composable private fun Divider() = Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = .1f)))

@Composable
private fun FormRow(spec: MacSpec, label: String, content: @Composable () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.width(spec.d(170f) + (spec.typeDelta * 14f).dp), fontSize = spec.t(13f), color = Color.White)
        content()
    }
}

@Composable
private fun PopUp(spec: MacSpec, options: List<Pair<ProviderKind, String>>, selected: ProviderKind, onSelect: (ProviderKind) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.width(spec.d(240f)).heightIn(min = maxOf(spec.d(24f), spec.minTarget)).clip(RoundedCornerShape(spec.d(5f))).background(Color.White.copy(alpha = .1f))
            .border(0.5.dp, Color.White.copy(alpha = .15f), RoundedCornerShape(spec.d(5f))).clickable { open = true }.padding(horizontal = spec.d(8f)),
            verticalAlignment = Alignment.CenterVertically) {
            Text(options.first { it.first == selected }.second, Modifier.weight(1f), fontSize = spec.t(13f), color = Color.White)
            Icon(Icons.Filled.UnfoldMore, null, tint = Color.White.copy(alpha = .7f), modifier = Modifier.size(spec.d(14f)))
        }
        DropdownMenu(open, { open = false }, containerColor = MacColors.popover) {
            options.forEach { (kind, label) -> DropdownMenuItem(text = { Text(label, fontSize = spec.t(13f), color = Color.White) }, onClick = { onSelect(kind); open = false }) }
        }
    }
}

@Composable
private fun MacField(spec: MacSpec, value: String, placeholder: String, secret: Boolean, onChange: (String) -> Unit) {
    Box(Modifier.width(spec.d(330f)).heightIn(min = maxOf(spec.d(24f), spec.minTarget)).clip(RoundedCornerShape(spec.d(5f))).background(Color.White.copy(alpha = .06f))
        .border(0.5.dp, Color.White.copy(alpha = .2f), RoundedCornerShape(spec.d(5f))).padding(horizontal = spec.d(6f)), contentAlignment = Alignment.CenterStart) {
        if (value.isEmpty()) Text(placeholder, fontSize = spec.t(13f), color = Color.White.copy(alpha = .3f), maxLines = 1)
        BasicTextField(value, onChange, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)), cursorBrush = SolidColor(MacColors.teal),
            visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None, modifier = Modifier.fillMaxWidth().semantics { contentDescription = placeholder })
    }
}

@Composable
private fun MacButton(spec: MacSpec, label: String, enabled: Boolean, prominent: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.heightIn(min = maxOf(spec.d(24f), spec.minTarget)).clickable(enabled = enabled, onClick = onClick), contentAlignment = Alignment.Center) {
        Text(label, Modifier.clip(RoundedCornerShape(spec.d(if (spec.apple) 8f else 5f))).background(if (prominent) MacColors.teal else if (spec.apple) AppleColors.fill else Color.White.copy(alpha = .14f))
            .padding(horizontal = spec.d(14f), vertical = spec.d(if (spec.apple) 10f else 4f)), fontSize = spec.t(13f), fontWeight = FontWeight.Medium,
            color = if (prominent && !spec.apple) Color.Black else Color.White.copy(alpha = if (enabled) 1f else .4f))
    }
}
