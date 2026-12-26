package io.github.rhan1.antenna

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class TvTest {
    @Test fun aTabletIsNoTv() = assertFalse(isTv(television = false, leanback = false, touchscreen = true))

    @Test fun eachSignAloneMakesATv() {
        assertTrue(isTv(television = true, leanback = false, touchscreen = true))
        assertTrue(isTv(television = false, leanback = true, touchscreen = true))
        assertTrue("a box with plain Android has no touchscreen attached", isTv(television = false, leanback = false, touchscreen = false))
    }

    @Test fun everyScreenBecomes1280Wide() {
        assertEquals(240, tvDensityDpi(1920, 1080))
        assertEquals(160, tvDensityDpi(1280, 720))
        assertEquals(480, tvDensityDpi(3840, 2160))
        for (width in listOf(1024, 1366, 1440, 2560)) assertTrue(width * 160f / tvDensityDpi(width, width * 9 / 16) >= 1280f)
    }

    @Test fun theManifestOffersTheAppToTvs() {
        val manifest = File("src/main/AndroidManifest.xml").readText()
        assertTrue(manifest.contains("android.intent.category.LEANBACK_LAUNCHER"))
        assertTrue(manifest.contains("android.intent.category.LAUNCHER"))
        for (feature in listOf("android.hardware.touchscreen", "android.software.leanback"))
            assertTrue(feature, manifest.contains("""<uses-feature android:name="$feature" android:required="false" />"""))
    }

    @Test fun aBoxWithLittleMemoryPerAppCanLoadAllChannels() =
        assertTrue(File("src/main/AndroidManifest.xml").readText().contains("android:largeHeap=\"true\""))

    @Test fun oneAntennaRunsHoweverItIsStartedAndASleepingRemoteDoesNotRestartIt() {
        val manifest = File("src/main/AndroidManifest.xml").readText()
        assertTrue(manifest.contains("android:launchMode=\"singleTop\""))
        assertTrue(Regex("android:configChanges=\"[^\"]*\\bnavigation\\b").containsMatchIn(manifest))
    }
}
