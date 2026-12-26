package io.github.rhan1.antenna.ui.design

import androidx.compose.foundation.LocalIndication
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.LocalIsTv
import io.github.rhan1.antenna.routing.AppStreamRouter
import io.github.rhan1.antenna.routing.CustomProxyRow
import io.github.rhan1.antenna.routing.ProviderKind
import io.github.rhan1.antenna.routing.ProxyScheme
import io.github.rhan1.antenna.routing.RoutingSettings
import io.github.rhan1.antenna.routing.normalizedCountryCode
import io.github.rhan1.antenna.routing.validate
import kotlinx.coroutines.launch

internal val SUPPORTED_PROXY_SCHEMES: List<ProxyScheme> = ProxyScheme.entries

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

    fun save(): Boolean {
        val error = validationError()
        if (error != null) {
            status = error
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
            if (nordUsername.isBlank() || nordPassword.isBlank()) return "Enter both the username and the password."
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

/** Nothing below can take the keys: on Save, and on the last field while a test runs and Test and Save are dead. Down would start over at the top. */
internal fun settingsEnd(onSave: Boolean, onCountry: Boolean, busy: Boolean): Boolean = onSave || onCountry && busy

/** The line under the form that says where the credentials are kept. */
internal fun storedNote(tv: Boolean): String =
    "Stored encrypted on this ${if (tv) "TV" else "tablet"}. Only Antenna's video traffic uses the proxy."

/** The complete routing form, presented in grouped Apple-style panels. */
@Composable
internal fun Settings(spec: Spec, controller: RoutingSettingsController, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val tv = LocalIsTv.current
    val scroll = rememberScrollState()
    // Where the keys go when the button they are on goes dead or away.
    val countryField = rememberTvField()
    val add = remember { FocusRequester() }
    var onTest by remember { mutableStateOf(false) }
    var onSave by remember { mutableStateOf(false) }
    var onBack by remember { mutableStateOf(false) }
    var onCountry by remember { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    // Under the last control there is still the ship, so there the page stands at its end.
    LaunchedEffect(onTest || onSave, scroll.maxValue) {
        if (tv && (onTest || onSave)) {
            withFrameNanos { } // after the scroll that only brings the control itself into view
            scroll.animateScrollTo(scroll.maxValue)
        }
    }
    // Up and Down go through every control in reading order; by their place alone the arrows would pass the wide fields by.
    val arrows = if (!tv) Modifier else Modifier.onPreviewKeyEvent { e ->
        val up = e.key == Key.DirectionUp
        if (!up && e.key != Key.DirectionDown) return@onPreviewKeyEvent false
        if (e.type == KeyEventType.KeyDown && !(if (up) onBack else settingsEnd(onSave, onCountry, controller.busy))) focus.moveFocus(if (up) FocusDirection.Previous else FocusDirection.Next)
        true
    }
    Column(arrows.fillMaxSize().background(AntennaColors.background).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            val back = remember { MutableInteractionSource() }
            Box(Modifier.onFocusChanged { onBack = it.hasFocus }.size(48.dp).tvFocus(back).nativeSurface().clickable(back, LocalIndication.current, onClick = onClose), contentAlignment = Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back to guide", tint = Color.White, modifier = Modifier.size(20.dp))
            }
            Text("Settings", fontSize = spec.t(17f), fontWeight = FontWeight.Bold, color = Color.White)
        }
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) { val page = maxHeight
        // On a short page the pirate stands right above the Save row, on a long one at its end.
        Column(Modifier.fillMaxWidth().verticalScroll(scroll).heightIn(min = page),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.SpaceBetween) {
            Column(Modifier.padding(20.dp).widthIn(max = 920.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                SettingsGroup(spec, "REGION ROUTING") {
                    FormRow(spec, "Provider") {
                        DropdownChoice(spec, listOf(ProviderKind.NONE to "Off", ProviderKind.NORD to "NordVPN", ProviderKind.CUSTOM to "Custom proxies"), controller.provider, start = true) { provider ->
                            controller.selectProvider(provider)
                        }
                    }
                    InsetDivider()
                    FormRow(spec, "Route blocked channels") {
                        val source = remember { MutableInteractionSource() }
                        Box(contentAlignment = Alignment.Center) {
                            Switch(controller.routeBlocked, { enabled -> controller.toggleRouteBlocked(enabled) },
                                modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp),
                                colors = SwitchDefaults.colors(checkedTrackColor = AntennaColors.teal, checkedThumbColor = Color.White,
                                    // Apple's dark-mode switch when off: gray track, white thumb, no outline.
                                    uncheckedTrackColor = Color(0xFF39393D), uncheckedThumbColor = Color.White,
                                    uncheckedBorderColor = Color.Transparent),
                                interactionSource = source)
                            // The ring goes around the switch as it is seen, not around its 48 dp hit area.
                            Box(Modifier.size(52.dp, 32.dp).tvFocus(source, CircleShape))
                        }
                    }
                }
                when (controller.provider) {
                    ProviderKind.NONE -> Text("Region routing is off. Channels play through your current connection.", color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                    ProviderKind.NORD -> SettingsGroup(spec, "NORDVPN SERVICE CREDENTIALS") {
                        Text("Use the service credentials from your NordVPN account page under manual setup.", color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                        FormRow(spec, "Service username") { SettingsField(spec, controller.nordUsername, "Username") { controller.nordUsername = it } }
                        InsetDivider()
                        FormRow(spec, "Service password") {
                            SettingsField(spec, controller.nordPassword, "Password", secret = true) { controller.nordPassword = it }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            SettingsButton(spec, "Remove", enabled = !controller.busy) {
                                controller.removeNord()
                            }
                        }
                    }
                    ProviderKind.CUSTOM -> {
                        Text("One HTTP, HTTPS or SOCKS5 proxy per country.", color = AntennaColors.secondaryLabel, fontSize = spec.t(13f))
                        controller.customRows.forEachIndexed { index, row ->
                            key(index) {
                                SettingsGroup(spec, "PROXY ${index + 1}") {
                                    ProxyRowEditor(spec, row, onChange = { next ->
                                        controller.updateCustomRow(index, next)
                                    }, onDelete = {
                                        // The last group goes away with its button; an earlier one hands its place to the next.
                                        if (tv && index == controller.customRows.lastIndex) add.requestFocus()
                                        controller.deleteCustomRow(index)
                                    })
                                }
                            }
                        }
                        SettingsButton(spec, "Add", Modifier.focusRequester(add)) { controller.addCustomRow() }
                    }
                }
                SettingsGroup(spec, "CONNECTION TEST") {
                    FormRow(spec, "Country", Modifier.onFocusChanged { onCountry = it.hasFocus }) { SettingsField(spec, controller.country, "Two-letter country code", field = countryField) { controller.country = it } }
                    InsetDivider()
                    SettingsButton(spec, if (controller.busy) "Testing…" else "Test",
                        Modifier.onFocusChanged { onTest = it.hasFocus },
                        enabled = !controller.busy) {
                        // The button goes dead while it runs; the keys wait on the field above it.
                        if (tv) countryField.stop.requestFocus()
                        scope.launch { controller.test() }
                    }
                    Text("Test resolves a proxy for this country and checks its connection. Authentication is checked when a channel plays.", color = AntennaColors.secondaryLabel, fontSize = spec.t(12f))
                }
                Text(storedNote(tv), color = AntennaColors.secondaryLabel, fontSize = spec.t(12f))
            }
            PirateSea()
        }
        }
        Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(controller.status, Modifier.weight(1f), fontSize = spec.t(12f), color = AntennaColors.secondaryLabel)
            SettingsButton(spec, "Save",
                Modifier.onFocusChanged { onSave = it.hasFocus },
                enabled = !controller.busy, prominent = true) {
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
private fun FormRow(spec: Spec, label: String, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    BoxWithConstraints(modifier.fillMaxWidth().heightIn(min = 48.dp)) {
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
private fun <T> DropdownChoice(spec: Spec, options: List<Pair<T, String>>, selected: T, start: Boolean = false, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        NativeButton(spec, options.first { it.first == selected }.second, false,
            if (start) Modifier.tvStart(true) else Modifier, chevron = true) { open = true }
        DropdownMenu(open, { open = false }, modifier = if (open) Modifier.tvMenu() else Modifier,
            containerColor = AntennaColors.secondaryBackground) {
            options.forEach { (kind, label) ->
                val source = remember { MutableInteractionSource() }
                DropdownMenuItem(modifier = Modifier.heightIn(min = 48.dp).tvFocus(source).tvStart(kind == selected),
                    interactionSource = source,
                    text = { Text(label, fontSize = spec.t(13f), color = Color.White) },
                    trailingIcon = { if (kind == selected) Icon(Icons.Filled.Check, "Selected", tint = AntennaColors.teal, modifier = Modifier.size(14.dp)) },
                    onClick = { onSelect(kind); open = false })
            }
        }
    }
}

@Composable
private fun SettingsField(spec: Spec, value: String, placeholder: String, secret: Boolean = false, field: TvField = rememberTvField(),
    onChange: (String) -> Unit) {
    var show by remember { mutableStateOf(false) }
    val tv = LocalIsTv.current
    // On a TV the field is one stop: the whole surface, or beside Show only the text, so that the button is a stop of its own.
    Row((if (secret) Modifier else Modifier.tvFieldStop(field)).fillMaxWidth().nativeSurface()
        .padding(start = if (secret) 0.dp else 8.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f).then(if (secret) Modifier.tvFieldStop(field) else Modifier).padding(start = if (secret) 8.dp else 0.dp),
            propagateMinConstraints = true) {
            BasicTextField(value, onChange, singleLine = true, textStyle = TextStyle(color = Color.White, fontSize = spec.t(13f)),
                cursorBrush = SolidColor(AntennaColors.teal),
                visualTransformation = if (secret && !show) PasswordVisualTransformation() else VisualTransformation.None,
                keyboardOptions = if (tv) KeyboardOptions(imeAction = ImeAction.Done) else KeyboardOptions.Default,
                keyboardActions = if (tv) KeyboardActions(onDone = { field.close() }) else KeyboardActions.Default,
                modifier = Modifier.heightIn(min = 48.dp).tvFieldText(field).semantics { contentDescription = placeholder }, decorationBox = { inner ->
                    Box(contentAlignment = Alignment.CenterStart) {
                        if (value.isEmpty()) Text(placeholder, color = AntennaColors.tertiaryLabel, fontSize = spec.t(13f), maxLines = 1)
                        inner()
                    }
                })
        }
        if (secret) SettingsButton(spec, if (show) "Hide" else "Show") { show = !show }
    }
}

@Composable
private fun SettingsButton(spec: Spec, label: String, modifier: Modifier = Modifier, enabled: Boolean = true, prominent: Boolean = false, onClick: () -> Unit) {
    val source = remember { MutableInteractionSource() }
    Box(modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp).clickable(source, LocalIndication.current, enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center) {
        Text(label, Modifier.alpha(if (enabled) 1f else .4f).tvFocus(source).nativeSurface(prominent).padding(horizontal = 14.dp, vertical = 10.dp),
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
