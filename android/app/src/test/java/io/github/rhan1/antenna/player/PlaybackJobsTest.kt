package io.github.rhan1.antenna.player

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class PlaybackJobsTest {
    @Test fun stopCancelsCatalogWatchdogAndTickerAndRestartCreatesOneScope() = runTest {
        val jobs = PlaybackJobs(this)
        assertTrue(jobs.start())
        val first = jobs.scope!!
        var events = 0
        val children = List(3) { first.launch { delay(5_000); events++ } }
        runCurrent()
        assertFalse(jobs.start())
        jobs.stop()
        assertTrue(children.all { it.isCancelled })
        assertFalse(first.isActive)
        assertTrue(isActive)
        advanceTimeBy(30_000); runCurrent()
        assertEquals(0, events)
        assertTrue(jobs.start())
        assertNotSame(first, jobs.scope)
        jobs.scope!!.launch { delay(5_000); events++ }
        advanceTimeBy(5_000); runCurrent()
        assertEquals(1, events)
        jobs.release()
        runCurrent()
        assertTrue(coroutineContext[Job]!!.children.none())
    }

    @Test fun releaseIsIdempotentAndPreventsRestart() = runTest {
        val jobs = PlaybackJobs(this)
        jobs.start()
        val child = jobs.scope!!.launch { awaitCancellation() }
        runCurrent()
        assertTrue(jobs.release())
        assertTrue(child.isCancelled)
        assertFalse(jobs.release())
        jobs.stop()
        assertFalse(jobs.start())
        assertFalse(jobs.active)
        assertNull(jobs.scope)
        assertTrue(isActive)
    }

    @Test fun parentCancellationCancelsOwnedJobs() = runTest {
        val parent = kotlinx.coroutines.CoroutineScope(coroutineContext + Job())
        val jobs = PlaybackJobs(parent)
        jobs.start()
        val child = jobs.scope!!.launch { awaitCancellation() }
        runCurrent()
        parent.cancel()
        assertTrue(child.isCancelled)
        assertFalse(jobs.active)
        assertFalse(jobs.start())
        jobs.release()
    }
}
