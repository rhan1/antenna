package io.github.rhan1.antenna

import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.util.Rational
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import io.github.rhan1.antenna.player.PlaybackStatus
import io.github.rhan1.antenna.player.PlayerState
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.design.AntennaApp
import io.github.rhan1.antenna.ui.theme.AntennaTheme
import kotlinx.coroutines.launch
import kotlin.math.roundToInt

/** Off until the floating-window picture for tablet-35 is approved. */
internal const val PICTURE_IN_PICTURE_ENABLED = false

class MainActivity : ComponentActivity() {
    private lateinit var model: AntennaViewModel
    val forceMuted: Boolean get() = intent.getBooleanExtra("muted", false)
    private var inPictureInPicture = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        model = ViewModelProvider(this)[AntennaViewModel::class.java]
        model.configureLaunch(forceMuted, intent.getStringExtra("channel"))
        lifecycleScope.launch { observeRoutingChanges(model) }
        lifecycleScope.launch { observePictureInPicture(model) }
        setContent { AntennaTheme { AntennaApp(model, this) } }
    }

    override fun onStart() { super.onStart(); model.start() }
    override fun onStop() { model.stop(); super.onStop() }
    override fun onDestroy() {
        if (isFinishing) model.release()
        super.onDestroy()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (shouldEnterPictureInPicture(model.player.state.value, PICTURE_IN_PICTURE_ENABLED, supportsPip(), isInPictureInPictureMode)) {
            enterPictureInPictureMode(pictureInPictureParams(autoEnter = true))
        }
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        inPictureInPicture = isInPictureInPictureMode
        if (PICTURE_IN_PICTURE_ENABLED && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && supportsPip()) {
            val allow = shouldEnterPictureInPicture(model.player.state.value, PICTURE_IN_PICTURE_ENABLED, true, isInPictureInPictureMode)
            setPictureInPictureParams(pictureInPictureParams(allow))
        }
    }

    private fun supportsPip(): Boolean = packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private suspend fun observePictureInPicture(model: AntennaViewModel) {
        if (!PICTURE_IN_PICTURE_ENABLED || Build.VERSION.SDK_INT < Build.VERSION_CODES.S || !supportsPip()) return
        model.player.state.collect { state ->
            val allow = shouldEnterPictureInPicture(state, PICTURE_IN_PICTURE_ENABLED, true, isInPictureInPictureMode || inPictureInPicture)
            setPictureInPictureParams(pictureInPictureParams(allow))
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
}

internal fun shouldEnterPictureInPicture(
    state: PlayerState,
    enabled: Boolean = PICTURE_IN_PICTURE_ENABLED,
    supported: Boolean = true,
    alreadyInPip: Boolean = false,
): Boolean =
    enabled && supported && !alreadyInPip &&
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
