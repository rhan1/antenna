package io.github.rhan1.antenna.batman

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

@Serializable
internal data class BatmanFixtureChannel(
    val id: String,
    val language: String,
)

@Serializable
internal data class BatmanFixtureCountry(
    val name: String,
    val channels: List<BatmanFixtureChannel>,
)

@Serializable
internal data class BatmanFixtureLayoutCase(
    val name: String? = null,
    val width: Double,
    val height: Double,
    val pixelWidth: Int? = null,
    val pixelHeight: Int? = null,
    val columns: Int,
    val rows: Int,
)

@Serializable
internal data class BatmanLineupFixture(
    val coreCount: Int,
    val countries: List<BatmanFixtureCountry>,
    val layoutCases: List<BatmanFixtureLayoutCase>,
)

private val fixtureJson = Json { ignoreUnknownKeys = true }

internal fun loadBatmanFixture(): BatmanLineupFixture {
    val text = findSharedFixtureFile()?.readText()
        ?: BatmanLineupFixture::class.java.getResource("/batman-lineup.json")?.readText()
        ?: throw AssertionError("Shared fixture Resources/batman-lineup.json not found from ${System.getProperty("user.dir")}")
    return fixtureJson.decodeFromString<BatmanLineupFixture>(text)
}

private fun findSharedFixtureFile(): File? {
    var dir: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
    while (dir != null) {
        val candidate = File(dir, "Resources/batman-lineup.json")
        if (candidate.isFile) return candidate
        dir = dir.parentFile
    }
    return null
}
