package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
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
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.routing.normalizedCountryCode
import io.github.rhan1.antenna.routing.validate
import kotlinx.coroutines.launch

internal const val APPROVED_SETTINGS_LOGIN_TEXT = false
internal const val APPROVED_CUSTOM_PROXY_TEXT = false
internal val SUPPORTED_PROXY_SCHEMES: List<ProxyScheme> = ProxyScheme.entries

internal fun customProxyHint(
    schemes: List<ProxyScheme> = SUPPORTED_PROXY_SCHEMES,
    approvedText: Boolean = APPROVED_CUSTOM_PROXY_TEXT,
): String {
    if (!approvedText) return "One HTTP or HTTPS proxy per country. SOCKS proxies are not supported."
    val names = schemes.map { it.name }
    val list = when (names.size) {
        0 -> ""
        1 -> names[0]
        else -> names.dropLast(1).joinToString(", ") + " or " + names.last()
    }
    return if (ProxyScheme.SOCKS5 in schemes) {
        "One $list proxy per country."
    } else {
        "One $list proxy per country. SOCKS proxies are not supported."
    }
}

internal class RoutingSettingsController(private val router: AppStreamRouter) {
    private val initial = router.store.settings.value
    var provider by mutableStateOf(initial.provider)
        private set
    var routeBlocked by mutableStateOf(initial.routeBlocked)
        private set
    var nordUsername by mutableStateOf(initial.nordUsername.orEmpty())
    var nordPassword by mutableStateOf(initial.nordPassword.orEmpty())
    var customRows by mutableStateOf(initial.customRows)
        private set
    var country by mutableStateOf("US")
    var status by mutableStateOf("")
        private set
    var busy by mutableStateOf(false)
        private set

    fun selectProvider(next: ProviderKind) {
        if (provider == ProviderKind.NONE && next != ProviderKind.NONE && !routeBlocked) {
            routeBlocked = true
        }
        provider = next
        status = ""
    }

    fun toggleRouteBlocked(enabled: Boolean) {
        routeBlocked = enabled
        status = ""
    }

    fun removeNord() {
        nordUsername = ""
        nordPassword = ""
        status = ""
        val stored = router.store.settings.value
        if (stored.nordUsername != null || stored.nordPassword != null) {
            router.store.update { it.copy(nordUsername = null, nordPassword = null) }
        }
    }

    fun updateCustomRow(index: Int, next: CustomProxyRow) {
        if (index !in customRows.indices) return
        customRows = customRows.toMutableList().apply { set(index, next) }
        status = ""
    }

    fun deleteCustomRow(index: Int) {
        if (index !in customRows.indices) return
        customRows = customRows.filterIndexed { i, _ -> i != index }
        status = ""
    }

    fun addCustomRow() {
        customRows = customRows + CustomProxyRow("", "", 0, ProxyScheme.HTTP)
        status = ""
    }

    fun draftSettings(): RoutingSettings = RoutingSettings(
        provider = provider,
        routeBlocked = routeBlocked,
        nordUsername = nordUsername.ifBlank { null },
        nordPassword = nordPassword.ifBlank { null },
        customRows = customRows,
    )

    suspend fun test(): String {
        if (busy) return status
        busy = true
        return try {
            router.test(country, draftSettings()).fold({ it }, { it.message ?: "Proxy check failed" }).also { status = it }
        } finally {
            busy = false
        }
    }

    fun save(showApprovedMessages: Boolean = APPROVED_SETTINGS_LOGIN_TEXT): Boolean {
        val error = validationError()
        if (error != null) {
            status = if (showApprovedMessages) error else ""
            return false
        }
        val normalizedRows = if (provider == ProviderKind.CUSTOM) {
            customRows.map { it.copy(country = normalizedCountryCode(it.country), host = it.host.trim()) }
        } else {
            customRows
        }
        val next = draftSettings().copy(customRows = normalizedRows)
        return runCatching { router.store.update { next } }
            .onSuccess {
                customRows = normalizedRows
                status = "Saved"
            }
            .onFailure { status = "" }
            .isSuccess
    }

    private fun validationError(): String? {
        if (provider == ProviderKind.NORD) {
            val userBlank = nordUsername.isBlank()
            val passBlank = nordPassword.isBlank()
            if (userBlank && passBlank) return "Enter service credentials before saving NordVPN."
            if (userBlank != passBlank) return "Enter both the service username and password."
        }
        if (provider == ProviderKind.CUSTOM) {
            val seenCountries = HashSet<String>(customRows.size)
            for (row in customRows) {
                validate(row)?.let { return it }
                if (!seenCountries.add(normalizedCountryCode(row.country))) {
                    return "Use a unique two-letter country for each proxy."
                }
            }
        }
        return null
    }
}

/** The complete routing form, presented in grouped Apple-style panels. */
@Composable
internal fun Settings(spec: Spec, router: AppStreamRouter, onClose: () -> Unit) {
    val controller = remember(router) { RoutingSettingsController(router) }
    val scope = rememberCoroutineScope()
    Column(Modifier.fillMaxSize().background(AntennaColors.background).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(48.dp).nativeSurface().clickable(onClick = onClose), contentAlignment = Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back to guide", tint = Color.White, modifier = Modifier.size(20.dp))
            }
            Text("Settings", fontSize = spec.t(17f), fontWeight = FontWeight.Bold, color = Color.White)
        }
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Column(Modifier.widthIn(max = 920.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                SettingsGroup(spec, "REGION ROUTING") {
                    FormRow(spec, "Provider") {
                        DropdownChoice(spec, listOf(ProviderKind.NONE to "Off", ProviderKind.NORD to "NordVPN", ProviderKind.CUSTOM to "Custom proxies"), controller.provider) { provider ->
                            controller.selectProvider(provider)
                        }
                    }
                    InsetDivider()
                    FormRow(spec, "Route blocked channels") {
                        Switch(controller.routeBlocked, { enabled -> controller.toggleRouteBlocked(enabled) },
                            modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                            colors = SwitchDefaults.colors(checkedTrackColor = AntennaColors.teal, checkedThumbColor = Color.White,
                                // Apple's dark-mode switch when off: gray track, white thumb, no outline.
                                uncheckedTrackColor = Color(0xFF39393D), uncheckedThumbColor = Color.White,
                                uncheckedBorderColor = Color.Transparent))
                    }
                }
                when (controller.provider) {
                    ProviderKind.NONE -> Text("Region routing is off. Channels play through your current connection.", color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                    ProviderKind.NORD -> SettingsGroup(spec, "NORDVPN SERVICE CREDENTIALS") {
                        Text("Use the service credentials from your NordVPN account page under manual setup.", color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                        FormRow(spec, "Service username") { SettingsField(spec, controller.nordUsername, "Username") { controller.nordUsername = it } }
                        InsetDivider()
                        FormRow(spec, "Service password") { SettingsField(spec, controller.nordPassword, "Password", secret = true) { controller.nordPassword = it } }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            SettingsButton(spec, "Remove", enabled = !controller.busy) {
                                controller.removeNord()
                            }
                        }
                    }
                    ProviderKind.CUSTOM -> {
                        Text(customProxyHint(), color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                        controller.customRows.forEachIndexed { index, row ->
                            key(index) {
                                SettingsGroup(spec, "PROXY ${index + 1}") {
                                    ProxyRowEditor(spec, row, onChange = { next ->
                                        controller.updateCustomRow(index, next)
                                    }, onDelete = {
                                        controller.deleteCustomRow(index)
                                    })
                                }
                            }
                        }
                        SettingsButton(spec, "Add") { controller.addCustomRow() }
                    }
                }
                SettingsGroup(spec, "CONNECTION TEST") {
                    FormRow(spec, "Country") { SettingsField(spec, controller.country, "Two-letter country code") { controller.country = it } }
                    InsetDivider()
                    SettingsButton(spec, if (controller.busy) "Testing…" else "Test", enabled = !controller.busy) {
                        scope.launch { controller.test() }
                    }
                    Text("Test resolves a proxy for this country and checks its connection. Authentication is checked when a channel plays.", color = AntennaColors.secondaryLabel, fontSize = spec.t(12f))
                }
                Text("Stored encrypted on this tablet. Only Antenna's video traffic uses the proxy.", color = AntennaColors.secondaryLabel, fontSize = spec.t(12f))
            }
        }
        Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(controller.status, Modifier.weight(1f), fontSize = spec.t(12f), color = AntennaColors.secondaryLabel)
            SettingsButton(spec, "Save", enabled = !controller.busy, prominent = true) {
                controller.save()
            }
        }
    }
}

@Composable
private fun SettingsGroup(spec: Spec, title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(title, Modifier.padding(start = 16.dp), color = AntennaColors.secondaryLabel, fontSize = spec.t(11f), fontWeight = FontWeight.Medium)
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(AntennaColors.secondaryBackground).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
    }
}

@Composable
private fun InsetDivider() = Box(Modifier.fillMaxWidth().padding(start = 16.dp).height(.5.dp).background(AntennaColors.separator))

@Composable
private fun FormRow(spec: Spec, label: String, content: @Composable () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxWidth().heightIn(min = 48.dp)) {
        if (maxWidth < 600.dp) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(label, fontSize = spec.t(13f), color = Color.White)
            content()
        } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(label, Modifier.width(212.dp), fontSize = spec.t(13f), color = Color.White)
            Box(Modifier.weight(1f)) { content() }
        }
    }
}

@Composable
private fun <T> DropdownChoice(spec: Spec, options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        NativeButton(spec, options.first { it.first == selected }.second, false, chevron = true) { open = true }
        DropdownMenu(open, { open = false }, containerColor = AntennaColors.secondaryBackground) {
            options.forEach { (kind, label) ->
                DropdownMenuItem(modifier = Modifier.heightIn(min = 48.dp),
                    text = { Text(label, fontSize = spec.t(13f), color = Color.White) },
                    trailingIcon = { if (kind == selected) Icon(Icons.Filled.Check, "Selected", tint = AntennaColors.teal, modifier = Modifier.size(14.dp)) },
                    onClick = { onSelect(kind); open = false })
            }
        }
    }
}

@Composable
private fun SettingsField(spec: Spec, value: String, placeholder: String, secret: Boolean = false, onChange: (String) -> Unit) {
    var show by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().nativeSurface().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        BasicTextField(value, onChange, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
            cursorBrush = SolidColor(AntennaColors.teal),
            visualTransformation = if (secret && !show) PasswordVisualTransformation() else VisualTransformation.None,
            modifier = Modifier.weight(1f).heightIn(min = 48.dp).semantics { contentDescription = placeholder }, decorationBox = { inner ->
                Box(contentAlignment = Alignment.CenterStart) {
                    if (value.isEmpty()) Text(placeholder, color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f), maxLines = 1)
                    inner()
                }
            })
        if (secret) SettingsButton(spec, if (show) "Hide" else "Show") { show = !show }
    }
}

@Composable
private fun SettingsButton(spec: Spec, label: String, enabled: Boolean = true, prominent: Boolean = false, onClick: () -> Unit) {
    Box(Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(enabled = enabled, onClick = onClick), contentAlignment = Alignment.Center) {
        Text(label, Modifier.alpha(if (enabled) 1f else .4f).nativeSurface(prominent).padding(horizontal = 14.dp, vertical = 10.dp),
            fontSize = spec.t(13f), fontWeight = FontWeight.Medium, color = if (prominent) Color.Black else Color.White)
    }
}

@Composable
private fun ProxyRowEditor(spec: Spec, row: CustomProxyRow, onChange: (CustomProxyRow) -> Unit, onDelete: () -> Unit) {
    var port by remember(row.port) { mutableStateOf(row.port.takeIf { it != 0 }?.toString().orEmpty()) }
    FormRow(spec, "Country") { SettingsField(spec, row.country, "Country") { onChange(row.copy(country = it)) } }
    InsetDivider()
    FormRow(spec, "Host") { SettingsField(spec, row.host, "Host") { onChange(row.copy(host = it)) } }
    InsetDivider()
    FormRow(spec, "Port") { SettingsField(spec, port, "Port") { port = it; onChange(row.copy(port = it.toIntOrNull() ?: 0)) } }
    InsetDivider()
    FormRow(spec, "Scheme") { DropdownChoice(spec, SUPPORTED_PROXY_SCHEMES.map { it to it.name }, row.scheme) { onChange(row.copy(scheme = it)) } }
    InsetDivider()
    FormRow(spec, "Username (optional)") { SettingsField(spec, row.username.orEmpty(), "Username") { onChange(row.copy(username = it.ifEmpty { null })) } }
    InsetDivider()
    FormRow(spec, "Password (optional)") { SettingsField(spec, row.password.orEmpty(), "Password", secret = true) { onChange(row.copy(password = it.ifEmpty { null })) } }
    validate(row)?.let { Text(it, color = AntennaColors.red, fontSize = spec.t(12f)) }
    SettingsButton(spec, "Delete", onClick = onDelete)
}
