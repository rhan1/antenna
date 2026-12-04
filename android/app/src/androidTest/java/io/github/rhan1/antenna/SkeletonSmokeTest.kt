package io.github.rhan1.antenna

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Compiles the release instrumentation pipeline; run on a device in a later lane. */
@RunWith(AndroidJUnit4::class)
class SkeletonSmokeTest {
    @get:Rule val compose = createAndroidComposeRule<MainActivity>()

    @Test fun showsAppName() {
        compose.onNodeWithText("Antenna").assertIsDisplayed()
    }
}
