package io.github.rhan1.antenna

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModelProvider
import io.github.rhan1.antenna.ui.AntennaApp
import io.github.rhan1.antenna.ui.AntennaViewModel
import io.github.rhan1.antenna.ui.mac.Design
import io.github.rhan1.antenna.ui.mac.MacAntennaApp
import io.github.rhan1.antenna.ui.mac.MacSpec
import io.github.rhan1.antenna.ui.theme.AntennaTheme

class MainActivity : ComponentActivity() {
    private lateinit var model: AntennaViewModel
    val forceMuted: Boolean get() = intent.getBooleanExtra("muted", false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        model = ViewModelProvider(this)[AntennaViewModel::class.java]
        model.configureLaunch(forceMuted, intent.getStringExtra("channel"))
        // Review-round design options; without the extra the app is unchanged.
        val design = Design.parse(intent.getStringExtra("design"))
        setContent { AntennaTheme { if (design == Design.Default) AntennaApp(model, this) else MacAntennaApp(model, this, MacSpec.of(design)) } }
    }

    override fun onStart() { super.onStart(); model.start() }
    override fun onStop() { model.stop(); super.onStop() }
    override fun onDestroy() {
        if (isFinishing) model.release()
        super.onDestroy()
    }
}
