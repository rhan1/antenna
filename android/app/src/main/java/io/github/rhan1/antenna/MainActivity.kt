package io.github.rhan1.antenna

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.design.AntennaApp
import io.github.rhan1.antenna.ui.design.FilterBarOption
import io.github.rhan1.antenna.ui.design.Terminal
import io.github.rhan1.antenna.ui.theme.AntennaTheme

class MainActivity : ComponentActivity() {
    private lateinit var model: AntennaViewModel
    val forceMuted: Boolean get() = intent.getBooleanExtra("muted", false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        model = ViewModelProvider(this)[AntennaViewModel::class.java]
        FilterBarOption.style = intent.getStringExtra("filterbar")?.uppercase()?.firstOrNull()?.takeIf { it in "ABC" }
        Terminal.on = intent.getStringExtra("theme") == "terminal"
        model.configureLaunch(forceMuted, intent.getStringExtra("channel"))
        setContent { AntennaTheme { AntennaApp(model, this) } }
    }

    override fun onStart() { super.onStart(); model.start() }
    override fun onStop() { model.stop(); super.onStop() }
    override fun onDestroy() {
        if (isFinishing) model.release()
        super.onDestroy()
    }
}
