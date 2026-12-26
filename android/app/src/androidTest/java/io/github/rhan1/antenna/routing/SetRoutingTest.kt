package io.github.rhan1.antenna.routing

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SetRoutingTest {
    @Test fun setRouting() {
        val arg = InstrumentationRegistry.getArguments().getString("routing")
        assumeTrue("helper: runs only with -e routing on|off", arg != null)
        require(arg == "on" || arg == "off") { "routing must be on or off" }
        RoutingSettingsStore(InstrumentationRegistry.getInstrumentation().targetContext).update { it.copy(routeBlocked = arg == "on") }
    }
}
