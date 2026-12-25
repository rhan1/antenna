package io.github.rhan1.antenna.player

import io.github.rhan1.antenna.routing.Route
import org.junit.Assert.assertEquals
import org.junit.Test

class PlaybackPolicyTest {
    @Test fun regionStatusesRouteOrFail() {
        for (status in listOf(401, 403, 451)) {
            assertEquals(PlaybackAction.NextStream, PlaybackPolicy.decide(Route.ViaProxy("US"), status, FailureKind.HTTP, 0, 2, 0))
            assertEquals(PlaybackAction.NextStream, PlaybackPolicy.decide(Route.Direct, status, FailureKind.HTTP, 0, 2, 0))
            assertEquals(PlaybackAction.RouteThrough("US"), PlaybackPolicy.decide(Route.ViaProxy("US"), status, FailureKind.HTTP, 1, 2, 0))
            assertEquals(PlaybackAction.Unavailable(PlaybackPolicy.REGION), PlaybackPolicy.decide(Route.Direct, status, FailureKind.HTTP, 1, 2, 0))
        }
    }
    @Test fun ordinaryFailuresAdvanceOrFail() {
        for ((status, kind) in listOf(404 to FailureKind.HTTP, null to FailureKind.OTHER)) {
            assertEquals(PlaybackAction.NextStream, PlaybackPolicy.decide(Route.Direct, status, kind, 0, 2, 0))
            assertEquals(PlaybackAction.SameStream, PlaybackPolicy.decide(Route.Direct, status, kind, 1, 2, 0, retries = 2))
            assertEquals(PlaybackAction.SameStream, PlaybackPolicy.decide(Route.Direct, status, kind, 0, 2, 0, played = true))
            assertEquals(PlaybackAction.Unavailable(PlaybackPolicy.STREAM), PlaybackPolicy.decide(Route.Direct, status, kind, 1, 2, 0, retries = 3))
        }
    }
    @Test fun routedFailuresRetryOnce() {
        assertEquals(PlaybackAction.RetryRouted, PlaybackPolicy.decide(Route.Direct, null, FailureKind.ROUTED, 0, 1, 1))
        assertEquals(PlaybackAction.Unavailable(PlaybackPolicy.REGION), PlaybackPolicy.decide(Route.Direct, null, FailureKind.ROUTED, 0, 1, 2))
    }
    @Test fun initialRouting() {
        assertEquals(PlaybackAction.RouteThrough("GB"), PlaybackPolicy.decide(Route.ViaProxy("GB"), null, FailureKind.NONE, 0, 1, 0))
        assertEquals(PlaybackAction.PlayDirect(0), PlaybackPolicy.decide(Route.Direct, null, FailureKind.NONE, 0, 1, 0))
    }
    @Test fun englishCountryNames() {
        assertEquals("United Kingdom", countryDisplayName("GB"))
        assertEquals("United States", countryDisplayName("US"))
    }
}
