package io.github.rhan1.antenna.ui

import android.content.Intent
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.lifecycle.ViewModelProvider
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.platform.app.InstrumentationRegistry
import io.github.rhan1.antenna.MainActivity

/** Equivalent to createAndroidComposeRule, with the session mute extra set before launch. */
internal fun mutedComposeRule(channel: String? = null): AndroidComposeTestRule<ActivityScenarioRule<MainActivity>, MainActivity> {
    val intent = Intent(InstrumentationRegistry.getInstrumentation().targetContext, MainActivity::class.java)
        .putExtra("muted", true)
        .apply { if (channel != null) putExtra("channel", channel) }
    val scenario = ActivityScenarioRule<MainActivity>(intent)
    return AndroidComposeTestRule(scenario) { rule ->
        var activity: MainActivity? = null
        rule.scenario.onActivity { activity = it }
        // The tests touch the screens behind the start screen.
        checkNotNull(activity).also { ViewModelProvider(it)[AntennaViewModel::class.java].skipStartScreen() }
    }
}
