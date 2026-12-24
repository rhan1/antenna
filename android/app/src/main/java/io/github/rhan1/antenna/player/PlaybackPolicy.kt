package io.github.rhan1.antenna.player

import io.github.rhan1.antenna.routing.Route
import java.util.Locale

internal sealed interface PlaybackAction {
    data class PlayDirect(val index: Int) : PlaybackAction
    data class RouteThrough(val country: String) : PlaybackAction
    data object NextStream : PlaybackAction
    data object SameStream : PlaybackAction
    data class Unavailable(val message: String) : PlaybackAction
    data object RetryRouted : PlaybackAction
}

internal enum class FailureKind { NONE, HTTP, OTHER, ROUTED, SILENT }

internal object PlaybackPolicy {
    const val REGION = "Not available in your region"
    const val STREAM = "Stream unavailable"

    val REFUSALS = setOf(401, 403, 451)
    /** The Mac's PlaybackStateMachine numbers. */
    const val MAX_RETRIES = 3
    const val RETRY_DELAY = 1_000L
    const val START_TIMEOUT = 20_000L
    /** So long without a break, and earlier failures no longer count. */
    const val GOOD_PLAY = 60_000L

    /**
     * A refusal counts for one address, not for the channel: every address is tried from here ([index] is the last one tried)
     * before a refused one goes through another country. [refused]: a refused address is still waiting for that.
     * An address that [played], or the last one, starts again up to [MAX_RETRIES] times ([retries] so far) before it is given up;
     * one that stayed SILENT for [START_TIMEOUT] does not.
     */
    fun decide(route: Route, status: Int?, kind: FailureKind, index: Int, count: Int, routedAttempts: Int, refused: Boolean = false, retries: Int = 0, played: Boolean = false): PlaybackAction = when {
        kind == FailureKind.ROUTED && routedAttempts < 2 -> PlaybackAction.RetryRouted
        kind == FailureKind.NONE -> if (route is Route.ViaProxy) PlaybackAction.RouteThrough(route.country) else PlaybackAction.PlayDirect(index)
        kind != FailureKind.ROUTED && kind != FailureKind.SILENT && played && retries < MAX_RETRIES -> PlaybackAction.SameStream
        index + 1 < count -> PlaybackAction.NextStream
        refused || (kind == FailureKind.HTTP && status in REFUSALS) -> if (route is Route.ViaProxy) PlaybackAction.RouteThrough(route.country) else PlaybackAction.Unavailable(REGION)
        kind == FailureKind.ROUTED -> PlaybackAction.Unavailable(REGION)
        kind != FailureKind.SILENT && retries < MAX_RETRIES -> PlaybackAction.SameStream
        else -> PlaybackAction.Unavailable(STREAM)
    }
}

internal fun countryDisplayName(code: String): String = Locale("", code).getDisplayCountry(Locale.US)
