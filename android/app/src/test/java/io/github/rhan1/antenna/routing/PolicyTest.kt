package io.github.rhan1.antenna.routing
import io.github.rhan1.antenna.core.StreamAvailability
import io.github.rhan1.antenna.core.StreamStatus
import org.junit.Assert.*
import org.junit.Test
class PolicyTest {
    private val active = RoutingSettings(ProviderKind.NORD, true, "user-example", "pass-example")
    @Test fun policyTable() {
        val blocked = StreamAvailability(StreamStatus.BLOCKED)
        val ok = StreamAvailability(StreamStatus.OK)
        fun decide(list: List<StreamAvailability>, status: Int? = null) = routingDecision(active, "US", list, status, "GB").route
        assertEquals(Route.ViaProxy("US"), decide(listOf(blocked)))
        assertEquals(Route.Direct, decide(listOf(blocked, ok)))
        assertEquals(Route.ViaProxy("US"), decide(listOf(ok), 403))
        assertEquals(Route.Direct, decide(emptyList()))
        assertEquals(Route.ViaProxy("US"), decide(listOf(StreamAvailability(StreamStatus.UNKNOWN, listOf("Geo-blocked")))))
        assertEquals(Route.Direct, routingDecision(active, "US", listOf(blocked), null, "US").route)
        assertEquals(Route.Direct, routingDecision(active, null, listOf(blocked), null, null).route)
    }
    @Test fun ukMapsToGbAndNoProviderIsDirect() {
        assertEquals(Route.ViaProxy("GB"), routingDecision(active, "UK", listOf(StreamAvailability(StreamStatus.BLOCKED)), null, null).route)
        assertEquals(Route.Direct, routingDecision(RoutingSettings(routeBlocked = true), "US", listOf(StreamAvailability(StreamStatus.BLOCKED)), 403, null).route)
    }
}
