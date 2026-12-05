package io.github.rhan1.antenna.core

import org.junit.Assert.*
import org.junit.Test

class LaunchResolverTest {
    private val target = Seed.channels.first().copy(id = "CNN.us@SD")
    private val firstLaunch = target.copy(id = Seed.FIRST_LAUNCH_CHANNEL_ID)
    private val userChannel = Seed.channels[1]
    private fun lookup(vararg rows: Channel): (String) -> Channel? = { id -> rows.firstOrNull { it.id == id } }

    @Test fun extraWinsOverLastChannel() {
        assertEquals("CNN.us@SD", LaunchResolver.targetId("CNN.us@SD", "bloomberg-us"))
    }

    @Test fun lastChannelWinsWithoutAnExtra() {
        assertEquals("CNN.us@SD", LaunchResolver.targetId(null, "CNN.us@SD"))
    }

    @Test fun firstLaunchUsesDeclaredFirstLaunchId() {
        assertEquals(Seed.FIRST_LAUNCH_CHANNEL_ID, LaunchResolver.targetId(null, null))
    }

    @Test fun loadedTargetPlaysImmediatelyBeforeFullCatalogIsReady() {
        val resolver = LaunchResolver(target.id)
        assertEquals(target, resolver.update(false, lookup(target))?.channel)
        assertEquals(LaunchResolver.Resolution(target.id, true, null), resolver.resolution)
        assertNull(resolver.update(true, lookup(target)))
    }

    @Test fun missingTargetPlaysProvisionalAndSwitchesWhenReady() {
        val resolver = LaunchResolver(target.id)
        assertEquals(LaunchResolver.Selection(Seed.channels.first(), true), resolver.update(false, lookup()))
        assertNull(resolver.resolution)
        assertNull(resolver.update(false, lookup()))
        assertEquals(target, resolver.update(true, lookup(target))?.channel)
        assertEquals(LaunchResolver.Resolution(target.id, true, "bloomberg-us"), resolver.resolution)
    }

    @Test fun userSelectionPreventsLateTargetSwitch() {
        val resolver = LaunchResolver(target.id)
        resolver.update(false, lookup())
        resolver.choose(userChannel)
        assertNull(resolver.update(true, lookup(target)))
        assertEquals(userChannel, resolver.selection?.channel)
        assertTrue(resolver.resolution!!.resolved)
    }

    @Test fun userSelectionPreventsMissingTargetFallback() {
        val resolver = LaunchResolver(target.id)
        resolver.choose(userChannel)
        assertNull(resolver.update(true, lookup(firstLaunch)))
        assertEquals(userChannel, resolver.selection?.channel)
        assertFalse(resolver.resolution!!.resolved)
    }

    @Test fun unresolvedReadyTargetUsesFirstLaunchFallback() {
        val resolver = LaunchResolver("missing")
        assertEquals(firstLaunch, resolver.update(true, lookup(firstLaunch))?.channel)
        assertFalse(resolver.resolution!!.resolved)
    }

    @Test fun missingFirstLaunchFallbackUsesFirstSeed() {
        val resolver = LaunchResolver("missing")
        assertEquals(Seed.channels.first(), resolver.update(true, lookup())?.channel)
        assertFalse(resolver.selection!!.provisional)
    }

    @Test fun provisionalIsNeverRecordedAndTargetPlayingIsRecorded() {
        val resolver = LaunchResolver(target.id)
        resolver.update(false, lookup())
        assertFalse(resolver.shouldRecordPlaying("bloomberg-us"))
        resolver.update(true, lookup(target))
        assertFalse(resolver.shouldRecordPlaying("bloomberg-us"))
        assertTrue(resolver.shouldRecordPlaying(target.id))
        resolver.choose(userChannel)
        assertTrue(resolver.shouldRecordPlaying(userChannel.id))
        assertFalse(resolver.shouldRecordPlaying(target.id))
    }

    @Test fun selectingTheProvisionalChannelExplicitlyAllowsRecordingIt() {
        val resolver = LaunchResolver(target.id)
        resolver.update(false, lookup())
        resolver.choose(Seed.channels.first())
        assertTrue(resolver.shouldRecordPlaying("bloomberg-us"))
        assertNull(resolver.update(true, lookup(target)))
    }
}
