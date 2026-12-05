package io.github.rhan1.antenna.player

import io.github.rhan1.antenna.routing.Route
import java.util.Locale

internal sealed interface PlaybackAction {
    data class PlayDirect(val index: Int) : PlaybackAction
    data class RouteThrough(val country: String) : PlaybackAction
    data object NextStream : PlaybackAction
    data class Unavailable(val message: String) : PlaybackAction
    data object RetryRouted : PlaybackAction
}

internal enum class FailureKind { NONE, HTTP, OTHER, ROUTED }

internal object PlaybackPolicy {
    const val REGION = "Not available in your region"
    const val STREAM = "Stream unavailable"

    fun decide(route: Route, status: Int?, kind: FailureKind, index: Int, count: Int, routedAttempts: Int): PlaybackAction = when {
        kind == FailureKind.ROUTED -> if (routedAttempts < 2) PlaybackAction.RetryRouted else PlaybackAction.Unavailable(REGION)
        kind == FailureKind.NONE -> if (route is Route.ViaProxy) PlaybackAction.RouteThrough(route.country) else PlaybackAction.PlayDirect(index)
        kind == FailureKind.HTTP && status in setOf(401, 403, 451) -> if (route is Route.ViaProxy) PlaybackAction.RouteThrough(route.country) else PlaybackAction.Unavailable(REGION)
        index + 1 < count -> PlaybackAction.NextStream
        else -> PlaybackAction.Unavailable(STREAM)
    }
}

internal fun countryDisplayName(code: String): String = Locale("", code).getDisplayCountry(Locale.US)
