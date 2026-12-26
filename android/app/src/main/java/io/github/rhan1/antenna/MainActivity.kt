package io.github.rhan1.antenna

import android.annotation.SuppressLint
import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color as AndroidColor
import android.os.Build
import android.os.Bundle
import android.util.Rational
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.LocalRippleConfiguration
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import coil3.ImageLoader
import coil3.SingletonImageLoader
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import io.github.rhan1.antenna.data.Http
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.PlayerState
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.design.AntennaApp
import io.github.rhan1.antenna.ui.design.PirateStartScreen
import io.github.rhan1.antenna.ui.theme.AntennaTheme
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

class MainActivity : ComponentActivity() {
    private lateinit var model: AntennaViewModel
    val forceMuted: Boolean get() = intent.getBooleanExtra("muted", false)
    private var inPictureInPicture by mutableStateOf(false)
    private var tv = false

    override fun attachBaseContext(newBase: Context) {
        tv = forcedTv ?: isTv(newBase)
        super.attachBaseContext(newBase)
        if (tv) tvConfiguration(newBase)?.let(::applyOverrideConfiguration)
    }

    @OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Before Android 11 only this tells the search field that the keyboard was closed.
        @Suppress("DEPRECATION") if (tv) window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        // Wikimedia, home of a thousand logos, refuses the image library's own client name.
        SingletonImageLoader.setSafe { ImageLoader.Builder(it).components { add(OkHttpNetworkFetcherFactory(callFactory = { Http.client })) }.build() }
        model = ViewModelProvider(this)[AntennaViewModel::class.java]
        model.configureLaunch(forceMuted, intent.getStringExtra("channel"))
        inPictureInPicture = isInPictureInPictureMode
        lifecycleScope.launch { observeRoutingChanges(model) }
        lifecycleScope.launch { observePictureInPicture(model) }
        setContent {
            AntennaTheme {
                // On a TV the white ring alone shows where the keys are, without Material's gray square behind it.
                // Lists scroll only as far as the focused control needs; Android's own TV rule would cut the first row.
                CompositionLocalProvider(*if (tv) arrayOf(LocalIsTv provides true, LocalRippleConfiguration provides null,
                    LocalBringIntoViewSpec provides object : BringIntoViewSpec {}) else emptyArray()) {
                    PipContent(inPictureInPicture, { PipVideoSurface(model) }) { AntennaApp(model, this) }
                    val start by model.startScreen.collectAsState()
                    val current by model.current.collectAsState()
                    PirateStartScreen(start, current?.name, model::startScreenShown, model::skipStartScreen)
                }
            }
        }
        // Tests choose with the extra "tv"; the intent is not known yet when the screen size is set.
        val forced = if (intent.hasExtra("tv")) intent.getBooleanExtra("tv", false) else null
        if (forced != forcedTv) { forcedTv = forced; if ((forced ?: isTv(applicationContext)) != tv) window.decorView.post { recreate() } }
    }

    /** A key skips the start screen and still does its work. */
    @SuppressLint("RestrictedApi") // Android's own method; only androidx's copy of it is marked as internal
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (event.action == KeyEvent.ACTION_DOWN && !event.isSystem) model.skipStartScreen()
        return super.dispatchKeyEvent(event)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        if (tv && tvSizeChanged(this)) recreate()
    }

    override fun onStart() { super.onStart(); model.start() }
    override fun onStop() { model.stop(); super.onStop() }
    override fun onDestroy() {
        if (isFinishing) model.release()
        super.onDestroy()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (shouldEnterPictureInPicture(model.player.state.value, supportsPip(), isInPictureInPictureMode)) {
            pictureInPicture { enterPictureInPictureMode(pictureInPictureParams(autoEnter = true)) }
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        inPictureInPicture = isInPictureInPictureMode
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && supportsPip()) {
            val allow = shouldEnterPictureInPicture(model.player.state.value, true, isInPictureInPictureMode)
            pictureInPicture { setPictureInPictureParams(pictureInPictureParams(allow)) }
        }
    }

    private fun supportsPip(): Boolean = !tv && packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private suspend fun observePictureInPicture(model: AntennaViewModel) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || !supportsPip()) return
        model.player.state.collect { state ->
            val allow = shouldEnterPictureInPicture(state, true, isInPictureInPictureMode || inPictureInPicture)
            pictureInPicture { setPictureInPictureParams(pictureInPictureParams(allow)) }
        }
    }

    private fun pictureInPictureParams(autoEnter: Boolean): PictureInPictureParams {
        val size = model.player.exoPlayer.videoSize
        val (num, den) = pipAspectRatio(size.width, size.height, size.pixelWidthHeightRatio)
        val builder = PictureInPictureParams.Builder().setAspectRatio(Rational(num, den))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(autoEnter)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private companion object { var forcedTv: Boolean? = null }
}

@Composable
internal fun PipContent(inPip: Boolean, video: @Composable () -> Unit, app: @Composable () -> Unit) {
    val screens = rememberSaveableStateHolder()
    if (inPip) video() else screens.SaveableStateProvider("antenna", app)
}

@androidx.annotation.OptIn(UnstableApi::class)
@Composable
private fun PipVideoSurface(model: AntennaViewModel) {
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        AndroidView(
            factory = { context ->
                PlayerView(context).apply {
                    player = model.player.exoPlayer
                    useController = false
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    setBackgroundColor(AndroidColor.BLACK)
                    keepScreenOn = true
                }
            },
            update = {
                if (it.player !== model.player.exoPlayer) it.player = model.player.exoPlayer
                it.keepScreenOn = true
            },
            onRelease = { it.player = null },
            modifier = Modifier.fillMaxSize(),
        )
    }
}

/** Runs a floating-window call unless the activity is ending; Android refuses the call once it has let the activity go. */
internal fun Activity.pictureInPicture(call: () -> Unit) {
    if (isFinishing || isDestroyed) return
    try { call() } catch (_: IllegalStateException) { }
}

internal fun shouldEnterPictureInPicture(
    state: PlayerState,
    supported: Boolean = true,
    alreadyInPip: Boolean = false,
): Boolean =
    supported && !alreadyInPip &&
        state.channel != null &&
        state.status == PlaybackStatus.Playing &&
        !state.pausedByOther

internal fun pipAspectRatio(width: Int, height: Int, pixelWidthHeightRatio: Float = 1f): Pair<Int, Int> {
    if (width <= 0 || height <= 0 || pixelWidthHeightRatio <= 0f) return 16 to 9
    val clamped = (width * pixelWidthHeightRatio / height).coerceIn(0.42f, 2.39f)
    return (clamped * 1000f).roundToInt() to 1000
}

internal suspend fun observeRoutingChanges(model: AntennaViewModel) {
    var previous = model.router.store.settings.value
    model.router.store.settings.collect { next ->
        if (next != previous) {
            previous = next
            model.reload()
        }
    }
}
