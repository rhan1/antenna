package io.github.rhan1.antenna

import android.util.Log

/** Test-facing logcat lines. NEVER pass credentials or stream URLs (they can carry tokens). */
object AntennaLog {
    fun play(id: String, height: Int?, codec: String?, posSeconds: Long) =
        Log.i("ANTENNA_PLAY", "id=$id height=${height ?: 0} codec=${codec ?: "unknown"} pos=$posSeconds")
    fun route(country: String, host: String, directStatus: Int?) =
        Log.i("ANTENNA_ROUTE", "country=$country host=$host direct=${directStatus ?: 0}")
    fun event(message: String) = Log.i("ANTENNA", message)
}
