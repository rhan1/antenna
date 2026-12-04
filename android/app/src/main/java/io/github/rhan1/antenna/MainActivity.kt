package io.github.rhan1.antenna

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import io.github.rhan1.antenna.ui.theme.AntennaTheme

class MainActivity : ComponentActivity() {
    val forceMuted: Boolean
        get() = intent.getBooleanExtra("muted", false)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            AntennaTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    Text("Antenna")
                }
            }
        }
    }
}
