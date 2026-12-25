package io.github.rhan1.antenna.core

import io.github.rhan1.antenna.core.guide.GuideDirectoryResolver
import org.junit.Assert.*
import org.junit.Test

class GuideDirectoryResolverTest {
    private val reference = "https://iptv-org.github.io/api/guides.json#directory-SG"
    @Test fun findsStreamedFolderAndCachesUntilFailure() {
        var opens = 0
        val resolver = GuideDirectoryResolver({
            opens++
            """[null, {"site":7}, {"site":"other","site_id":"wrong/x#GBBA3300033C2"}, {"site":"i.mjh.nz","site_id":"folder_1/channel#GBBA3300033C2"}, {"site":"i.mjh.nz","site_id":"later/x#GBBA3300033C2"}]""".byteInputStream()
        })
        assertEquals("https://i.mjh.nz/folder_1/SG.xml.gz", resolver.resolve(reference))
        assertEquals("https://i.mjh.nz/folder_1/SU.xml.gz", resolver.resolve(reference.replace("-SG", "-SU")))
        assertEquals(1, opens)
        resolver.resolve(reference)
        assertEquals(1, opens)
        val revision = resolver.revision
        resolver.resolve(reference, refreshIfRevision = revision)
        resolver.resolve(reference, refreshIfRevision = revision)
        assertEquals(2, opens)
    }
    @Test fun missingOrUnsafeDirectoryFailsAndDirectSourcesDoNotOpenInput() {
        for (fixture in listOf("[]", """[{"site":"i.mjh.nz","site_id":"../x#GBBA3300033C2"}]""")) {
            val resolver = GuideDirectoryResolver({ fixture.byteInputStream() })
            assertTrue(runCatching { resolver.resolve(reference) }.isFailure)
        }
        val resolver = GuideDirectoryResolver({ error("Unexpected directory read") })
        assertEquals("https://example.org/guide.xml", resolver.resolve("https://example.org/guide.xml"))
        assertTrue(runCatching { resolver.resolve(reference.replace("-SG", "-../SG")) }.isFailure)
    }
}
