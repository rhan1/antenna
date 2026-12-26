package io.github.rhan1.antenna

import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.hardware.display.DisplayManager
import android.util.DisplayMetrics
import android.view.Display
import android.view.InputDevice
import androidx.compose.runtime.staticCompositionLocalOf

/** True on a TV box, where a remote is all there is. */
internal val LocalIsTv = staticCompositionLocalOf { false }

/** Boxes that run plain Android call themselves neither television nor leanback, but no touchscreen is attached to them. */
internal fun isTv(television: Boolean, leanback: Boolean, touchscreen: Boolean): Boolean = television || leanback || !touchscreen

internal fun isTv(context: Context): Boolean = isTv(
    television = context.resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK == Configuration.UI_MODE_TYPE_TELEVISION,
    leanback = context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK),
    // The feature list of such a box may claim a touchscreen; the attached devices do not.
    touchscreen = InputDevice.getDeviceIds().any { InputDevice.getDevice(it)?.supportsSource(InputDevice.SOURCE_TOUCHSCREEN) == true },
)

private const val TV_WIDTH_DP = 1280

/** The density that makes the screen 1280 dp wide, so that a TV shows the guide as the tablet does. */
internal fun tvDensityDpi(widthPx: Int, heightPx: Int): Int =
    maxOf(widthPx, heightPx) * DisplayMetrics.DENSITY_DEFAULT / TV_WIDTH_DP

private fun tvDensityDpi(context: Context): Int? {
    // Through the application: the activity asking is only half attached, and its own resources must not be touched yet.
    val display = (context.applicationContext.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager).getDisplay(Display.DEFAULT_DISPLAY) ?: return null
    val screen = DisplayMetrics().also { @Suppress("DEPRECATION") display.getRealMetrics(it) }
    return tvDensityDpi(screen.widthPixels, screen.heightPixels).takeIf { it > 0 }
}

/** The box has switched to another picture size while the app runs. */
internal fun tvSizeChanged(activity: Activity): Boolean = tvDensityDpi(activity).let { it != null && it != activity.resources.configuration.densityDpi }

internal fun tvConfiguration(context: Context): Configuration? {
    val dpi = tvDensityDpi(context) ?: return null
    val now = context.resources.configuration
    fun scaled(dp: Int) = dp * now.densityDpi / dpi
    return Configuration().apply {
        fontScale = 0f // not set here: the box's own text size stays
        densityDpi = dpi
        screenWidthDp = scaled(now.screenWidthDp)
        screenHeightDp = scaled(now.screenHeightDp)
        smallestScreenWidthDp = scaled(now.smallestScreenWidthDp)
    }
}
