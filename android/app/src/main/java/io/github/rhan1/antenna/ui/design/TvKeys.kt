package io.github.rhan1.antenna.ui.design

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.input.InputMode
import androidx.compose.ui.input.InputModeManager
import androidx.compose.ui.input.key.*
import androidx.compose.ui.platform.LocalInputModeManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.SoftwareKeyboardController
import androidx.compose.ui.unit.dp
import io.github.rhan1.antenna.LocalIsTv
import kotlinx.coroutines.delay

/** OK on the remote, and Enter on a keyboard. */
internal fun isOk(key: Key) = key == Key.DirectionCenter || key == Key.Enter || key == Key.NumPadEnter

/** Tells a short press of OK from a held one. A held key repeats; a press that began on another control counts for nothing. */
internal class OkPress {
    enum class Result { NONE, CLICK, HOLD }
    private var down = false
    fun on(isDown: Boolean, repeat: Int): Result = when {
        isDown && repeat == 0 -> { down = true; Result.NONE }
        isDown && down -> { down = false; Result.HOLD }
        isDown -> Result.NONE
        down -> { down = false; Result.CLICK }
        else -> Result.NONE
    }
    fun reset() { down = false }
}

/** On a TV, OK does [onClick] when it is let go and [onHold] when it is held. Goes before the control's own clickable. */
@Composable
internal fun Modifier.tvPress(onClick: () -> Unit, onHold: () -> Unit): Modifier {
    if (!LocalIsTv.current) return this
    val press = remember { OkPress() }
    val click by rememberUpdatedState(onClick)
    val hold by rememberUpdatedState(onHold)
    return onFocusChanged { if (!it.hasFocus) press.reset() }.onPreviewKeyEvent { e ->
        if (!isOk(e.key) || e.type == KeyEventType.Unknown) return@onPreviewKeyEvent false
        when (press.on(e.type == KeyEventType.KeyDown, e.nativeKeyEvent.repeatCount)) {
            OkPress.Result.CLICK -> click()
            OkPress.Result.HOLD -> hold()
            OkPress.Result.NONE -> Unit
        }
        true
    }
}

/** Swallows an OK that was already held when its menu opened, so that letting go does not pick the first entry. */
internal class HeldOk {
    private var fresh = false
    fun swallows(isDown: Boolean, repeat: Int): Boolean { if (isDown && repeat == 0) fresh = true; return !fresh }
}

/** Goes on the outermost box of every menu and sheet. */
@Composable
internal fun Modifier.tvMenu(): Modifier {
    if (!LocalIsTv.current) return this
    val held = remember { HeldOk() }
    return onPreviewKeyEvent { isOk(it.key) && held.swallows(it.type == KeyEventType.KeyDown, it.nativeKeyEvent.repeatCount) }
}

/** Puts the keys on this control as soon as it is on the screen. False when it never could take them. */
internal suspend fun FocusRequester.take(input: InputModeManager): Boolean {
    repeat(30) {
        withFrameNanos { }
        // A box without a remote's first key still counts as touched, and then nothing can have the focus.
        if (input.inputMode != InputMode.Keyboard) input.requestInputMode(InputMode.Keyboard)
        if (runCatching { requestFocus(FocusDirection.Enter) }.getOrDefault(false)) return true
    }
    return false
}

/** On a TV the keys go to this control whenever [active] becomes true. */
@Composable
internal fun Modifier.tvStart(active: Boolean): Modifier {
    if (!LocalIsTv.current) return this
    val me = remember { FocusRequester() }
    val input = LocalInputModeManager.current
    LaunchedEffect(active) { if (active) me.take(input) }
    return focusRequester(me)
}

/**
 * A text field on a TV is one stop for the arrows: OK opens its keyboard, Done or Back closes it and stays on the field.
 * [tvFieldStop] goes on the visible surface around the text, [tvFieldText] on the BasicTextField itself; both leave a tablet's field alone.
 */
@Stable
internal class TvField {
    val stop = FocusRequester()
    val text = FocusRequester()
    var editing by mutableStateOf(false)
        private set
    internal var keyboard: SoftwareKeyboardController? = null
    /** Counts the openings: closed and opened again within one frame is still a new opening. */
    internal var opened by mutableIntStateOf(0)
        private set
    private var okInside = false

    /** The keyboard is asked to go; the keys leave the text only when it is gone. The TV keyboard goes on eating the arrows when it loses its text first. */
    internal var closing by mutableStateOf(false)
        private set

    fun open() { editing = true; closing = false; opened++ }

    fun close() {
        if (!editing) return
        closing = true
        keyboard?.hide()
    }

    internal fun closed() {
        if (!editing) return
        runCatching { stop.requestFocus() }
        left()
    }

    /** The keys went elsewhere by themselves. */
    internal fun left() { editing = false; closing = false }

    /** An OK or Enter that was pressed in the open field and closed it: its release must not open the field again. */
    internal fun onOk(isDown: Boolean): Boolean {
        if (isDown) { okInside = editing; return false }
        return (okInside && (closing || !editing)).also { okInside = false }
    }
}

@Composable
internal fun rememberTvField(): TvField {
    val field = remember { TvField() }
    field.keyboard = LocalSoftwareKeyboardController.current
    return field
}

@Composable
internal fun Modifier.tvFieldStop(field: TvField, shape: Shape = RoundedCornerShape(8.dp)): Modifier {
    if (!LocalIsTv.current) return this
    val source = remember { MutableInteractionSource() }
    // The keyboard gets its Back itself: taken away from it, the TV keyboard goes on eating the arrows although it is gone.
    BackHandler(field.editing) { field.close() }
    return tvFocus(source, shape, also = field.editing)
        .onPreviewKeyEvent { isOk(it.key) && field.onOk(it.type == KeyEventType.KeyDown) }
        .focusRequester(field.stop)
        .clickable(source, null) { if (!field.editing) field.open() }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun Modifier.tvFieldText(field: TvField): Modifier {
    if (!LocalIsTv.current) return this
    val input = LocalInputModeManager.current
    val keyboardUp = WindowInsets.isImeVisible
    var wasUp by remember { mutableStateOf(false) }
    LaunchedEffect(field.editing, field.opened) {
        wasUp = false
        if (field.editing && field.text.take(input)) field.keyboard?.show()
    }
    LaunchedEffect(field.editing, keyboardUp) {
        if (!field.editing) return@LaunchedEffect
        if (keyboardUp) wasUp = true else if (wasUp) field.closed()
    }
    LaunchedEffect(field.closing) {
        if (!field.closing) return@LaunchedEffect
        // Without a keyboard on the screen, or with one that does not say when it goes, a moment is enough.
        delay(if (keyboardUp) 1000 else 100)
        field.closed()
    }
    var had by remember { mutableStateOf(false) }
    return focusRequester(field.text).onFocusChanged {
        if (had && !it.isFocused && field.editing) field.left()
        had = it.isFocused
    }.focusProperties { canFocus = field.editing }
}
