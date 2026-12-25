package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.player.NetworkMonitor
import org.junit.Assert.*
import org.junit.Test

class FeedRecoveryPolicyTest {
    private val wifi = NetworkPathSnapshot(true, listOf("en0"))
    private val tunnel = NetworkPathSnapshot(true, listOf("en0", "utun4"))
    private val down = NetworkPathSnapshot(false, emptyList())
    private fun playing(p: FeedRecoveryPolicy, t: Long) { p.observe(FeedPhase.PLAYING, true, t) }
    private fun reload(after: Long) = listOf(FeedRecoveryPolicy.Action(after))
    @Test fun testPathChangeWhilePlayingReloadsOnceAfterSettle() {
        val p = FeedRecoveryPolicy(); playing(p, 0)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(wifi, 1000))
        assertEquals(reload(1500), p.pathChanged(tunnel, 2000))
    }
    @Test fun testTwoPathChangesWithinFiveSecondsReloadOnce() {
        val p = FeedRecoveryPolicy(); playing(p, 0); p.pathChanged(wifi, 1000)
        assertEquals(reload(1500), p.pathChanged(tunnel, 2000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(wifi, 5000))
        assertEquals(reload(1500), p.pathChanged(tunnel, 8000))
    }
    @Test fun testDownThenUpReloadsOnceOnTheUp() {
        val p = FeedRecoveryPolicy(); playing(p, 0); p.pathChanged(wifi, 1000)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(down, 2000))
        assertEquals(reload(1500), p.pathChanged(tunnel, 3000))
    }
    @Test fun testPathChangeWhileIdleDoesNothing() {
        val p = FeedRecoveryPolicy(); p.pathChanged(wifi, 1000)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(tunnel, 2000))
    }
    @Test fun testSamePathTwiceDoesNothing() {
        val p = FeedRecoveryPolicy(); playing(p, 0); p.pathChanged(wifi, 1000)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(wifi, 2000))
    }
    @Test fun testStallForEightSecondsReloadsOnce() {
        val p = FeedRecoveryPolicy(); playing(p, 0)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.STALLED, false, 10000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.STALLED, false, 17000))
        assertEquals(reload(0), p.observe(FeedPhase.STALLED, false, 18000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.STALLED, false, 19000))
    }
    @Test fun testPlayingWithoutAdvancingForEightSecondsReloads() {
        val p = FeedRecoveryPolicy()
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.PLAYING, false, 0))
        assertEquals(reload(0), p.observe(FeedPhase.PLAYING, false, 8000))
    }
    @Test fun testAutoReloadThenStallAgainShowsButtonWithoutSecondReload() {
        val p = FeedRecoveryPolicy(); p.observe(FeedPhase.STALLED, false, 0)
        assertEquals(reload(0), p.observe(FeedPhase.STALLED, false, 8000))
        p.automaticReloadRan(); p.observe(FeedPhase.LOADING, false, 8100); playing(p, 9000)
        p.observe(FeedPhase.STALLED, false, 10000)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.STALLED, false, 18000)); assertTrue(p.showsButton(18000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.STALLED, false, 30000)); assertTrue(p.showsButton(30000))
    }
    @Test fun testButtonHiddenWhilePlayingAndAfterRecovery() {
        val p = FeedRecoveryPolicy(); playing(p, 0); assertFalse(p.showsButton(0)); playing(p, 100000); assertFalse(p.showsButton(100000))
        p.observe(FeedPhase.STALLED, false, 101000); assertFalse(p.showsButton(103900)); assertTrue(p.showsButton(104000))
        playing(p, 105000); assertFalse(p.showsButton(105000))
    }
    @Test fun testUnavailableShowsButton() {
        val p = FeedRecoveryPolicy(); p.observe(FeedPhase.UNAVAILABLE, false, 0); assertTrue(p.showsButton(0))
    }
    @Test fun testHealthyPlayTenSecondsEarnsAnotherAutoReload() {
        val p = FeedRecoveryPolicy(); p.observe(FeedPhase.STALLED, false, 0); p.observe(FeedPhase.STALLED, false, 8000); p.automaticReloadRan()
        for (t in 9L..20L) playing(p, t * 1000)
        p.observe(FeedPhase.STALLED, false, 30000); assertEquals(reload(0), p.observe(FeedPhase.STALLED, false, 38000))
    }
    @Test fun testPausedByAnotherAppNeverReloadsButOffersTheButton() {
        val p = FeedRecoveryPolicy(); playing(p, 0); p.pathChanged(wifi, 1000)
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.PAUSED, false, 2000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.PAUSED, false, 60000)); assertTrue(p.showsButton(60000))
        assertEquals(emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(tunnel, 61000))
        assertEquals("the pause does not count as a freeze", emptyList<FeedRecoveryPolicy.Action>(), p.observe(FeedPhase.PLAYING, false, 62000))
        assertFalse(p.showsButton(62000))
    }
    @Test fun testUnavailableReloadsOnceWhenTheNetworkReturns() {
        val p = FeedRecoveryPolicy(); playing(p, 0); p.pathChanged(down, 1000)
        p.observe(FeedPhase.UNAVAILABLE, false, 9000)
        assertEquals(reload(1500), p.pathChanged(wifi, 10000))
        assertEquals("only a return counts, not a change", emptyList<FeedRecoveryPolicy.Action>(), p.pathChanged(tunnel, 20000))
    }
    @Test fun testFakeMonitorDeliversInjectedEvents() {
        val monitor = FakeNetworkMonitor(); val values = mutableListOf<NetworkPathSnapshot>()
        monitor.start { values.add(it) }; monitor.push(wifi); monitor.push(tunnel); assertEquals(listOf(wifi, tunnel), values)
    }
    private class FakeNetworkMonitor : NetworkMonitor {
        private var handler: ((NetworkPathSnapshot) -> Unit)? = null
        override fun start(onChange: (NetworkPathSnapshot) -> Unit) { handler = onChange }
        override fun stop() { handler = null }
        fun push(snapshot: NetworkPathSnapshot) { handler?.invoke(snapshot) }
    }
}
