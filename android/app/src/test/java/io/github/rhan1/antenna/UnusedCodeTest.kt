package io.github.rhan1.antenna

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** What nothing called is gone from the built classes and resources. */
class UnusedCodeTest {
    private fun loads(name: String) = runCatching { Class.forName("io.github.rhan1.antenna.$name", false, javaClass.classLoader) }.getOrNull()
    private fun has(type: String, member: String) = loads(type)!!.declaredMethods.any { it.name == member }

    @Test fun theUnusedPartsAreGone() {
        val classes = listOf("core.guide.GuideSourceMap", "core.guide.GuideSourceMapRow", "routing.NoRouting", "data.NowNext")
        val members = listOf("data.AntennaRepository" to "nowNext", "data.AntennaRepository" to "getCachedLoaded",
            "core.DirectoryIndex" to "regionsContaining", "core.QualityTier" to "getPillTitle", "core.PopularityHistoryStore" to "removeAll")
        val left = classes.filter { loads(it) != null } + members.filter { (type, name) -> loads(type) == null || has(type, name) }.map { "${it.first}.${it.second}" } +
            listOf("src/main/res/drawable/ic_antenna.xml").filter { File(it).exists() }
        assertEquals(emptyList<String>(), left)
    }
}
