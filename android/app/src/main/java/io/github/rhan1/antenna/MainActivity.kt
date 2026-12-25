package io.github.rhan1.antenna

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.design.AntennaApp
import io.github.rhan1.antenna.ui.theme.AntennaTheme
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private lateinit var model: AntennaViewModel
    val forceMuted: Boolean get() = intent.getBooleanExtra("muted", false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        model = ViewModelProvider(this)[AntennaViewModel::class.java]
        model.configureLaunch(forceMuted, intent.getStringExtra("channel"))
        lifecycleScope.launch { observeRoutingChanges(model) }
        setContent { AntennaTheme { AntennaApp(model, this) } }
    }

    override fun onStart() { super.onStart(); model.start() }
    override fun onStop() { model.stop(); super.onStop() }
    override fun onDestroy() {
        if (isFinishing) model.release()
        super.onDestroy()
    }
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
