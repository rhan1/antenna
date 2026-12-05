package io.github.rhan1.antenna.core

import java.text.Normalizer
import java.util.Locale

object CountryMatcher {
    private val combiningMarks = Regex("\\p{Mn}")
    data class Option(val code: String, val name: String, val flag: String, val count: Int)
    private val aliases = mapOf(
        "UK" to "GB", "USA" to "US", "AMERICA" to "US", "BRITAIN" to "GB", "ENGLAND" to "GB",
        "UAE" to "AE", "KOREA" to "KR", "HOLLAND" to "NL", "RUSSIA" to "RU", "VIETNAM" to "VN",
    )
    private fun fold(value: String) = Normalizer.normalize(value, Normalizer.Form.NFD)
        .replace(combiningMarks, "").lowercase(Locale.ROOT)
    fun rank(options: List<Option>, query: String): List<Option> {
        val q = fold(query.trim())
        if (q.isEmpty()) return options
        val upper = q.uppercase(Locale.ROOT)
        return options.mapIndexedNotNull { index, option ->
            val name = fold(option.name)
            val score = when {
                option.code.uppercase(Locale.ROOT) == upper || option.code == aliases[upper] -> 0
                name.startsWith(q) -> 1
                name.split(' ', '-', '(').any { it.startsWith(q) } -> 2
                name.contains(q) -> 3
                else -> return@mapIndexedNotNull null
            }
            Triple(score, index, option)
        }.sortedWith(compareBy({ it.first }, { it.second })).map { it.third }
    }
}
