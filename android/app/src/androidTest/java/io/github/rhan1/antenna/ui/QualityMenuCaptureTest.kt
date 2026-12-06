package io.github.rhan1.antenna.ui

import android.graphics.Bitmap
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.github.rhan1.antenna.core.GuideFilterState
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Writes a screenshot of the guide with the Quality pop-up open (Movies + Full HD). Runs only with `-e captureQuality <file name>`. */
@RunWith(AndroidJUnit4::class)
class QualityMenuCaptureTest {
    @get:Rule val compose = mutedComposeRule(channel = "France24.fr@English")
    @Test fun captureQualityMenu() {
        val name = InstrumentationRegistry.getArguments().getString("captureQuality")
        assumeTrue(name != null)
        lateinit var model: AntennaViewModel
        compose.runOnUiThread { model = ViewModelProvider(compose.activity)[AntennaViewModel::class.java] }
        compose.waitUntil(120_000) { model.repository.ready.value }
        model.repository.availability.setPaused(true)
        try {
            compose.runOnUiThread { model.prefs.setFilter(GuideFilterState(category = "movies", minQualityLines = 1080)) }
            compose.waitForIdle()
            Thread.sleep(3000)
            compose.onNodeWithTag("pill-quality").performScrollTo().performClick()
            compose.waitUntil(20_000) { compose.onAllNodesWithTagCount("quality-option-1080") > 0 }
            Thread.sleep(1500)
            val shot = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
            val dir = compose.activity.getExternalFilesDir(null)!!
            File(dir, name!!).outputStream().use { shot.compress(Bitmap.CompressFormat.PNG, 100, it) }
        } finally {
            model.repository.availability.setPaused(false)
            compose.runOnUiThread { model.prefs.setFilter(GuideFilterState()) }
        }
    }
    private fun androidx.compose.ui.test.junit4.ComposeTestRule.onAllNodesWithTagCount(tag: String) =
        onAllNodes(androidx.compose.ui.test.hasTestTag(tag)).fetchSemanticsNodes().size
}
