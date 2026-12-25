package io.github.rhan1.antenna.routing

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class ImportCredentialsTest {
    @Test fun importCredentials() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val automation = instrumentation.uiAutomation
        try {
            val text = automation.executeShellCommand("cat /data/local/tmp/antenna-nord.json").use { android.os.ParcelFileDescriptor.AutoCloseInputStream(it).bufferedReader().readText() }
            assumeTrue("helper: runs only with /data/local/tmp/antenna-nord.json", text.isNotBlank())
            val json = JSONObject(text)
            val store = RoutingSettingsStore(instrumentation.targetContext)
            store.importNord(json.getString("username"), json.getString("password"), true)
            assertTrue(store.settings.value.provider == ProviderKind.NORD && store.settings.value.hasProvider)
        } finally { automation.executeShellCommand("rm -f /data/local/tmp/antenna-nord.json").close() }
    }
}
