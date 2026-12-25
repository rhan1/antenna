package io.github.rhan1.antenna.core

import java.text.Normalizer
import java.util.Locale

object CountryMatcher {
    private val combiningMarks = Regex("\\p{Mn}")
    data class Option(val code: String, val name: String, val flag: String, val count: Int)
    private val aliases = mapOf(
        "GB" to "UK", "USA" to "US", "AMERICA" to "US", "BRITAIN" to "UK", "ENGLAND" to "UK",
        "UAE" to "AE", "KOREA" to "KR", "HOLLAND" to "NL", "RUSSIA" to "RU", "VIETNAM" to "VN",
        "TURKEY" to "TR", "MACAU" to "MO", "BURMA" to "MM",
    )
    private fun fold(value: String) = Normalizer.normalize(value, Normalizer.Form.NFD)
        .replace(combiningMarks, "").lowercase(Locale.ROOT)
    /** The list's country code when `query` is one of the shortcuts, for the channel searches. */
    fun shortcutCode(query: String): String? = aliases[fold(query.trim()).uppercase(Locale.ROOT)]
    fun rank(options: List<Option>, query: String): List<Option> {
        val q = fold(query.trim())
        if (q.isEmpty()) return options
        val upper = q.uppercase(Locale.ROOT)
        val aliasPrefixCodes = if (upper.length >= 2) {
            aliases.entries.filter { it.key.length > 2 && it.key.startsWith(upper) }.map { it.value }.toSet()
        } else emptySet()
        return options.mapIndexedNotNull { index, option ->
            val name = fold(option.name)
            val code = option.code.uppercase(Locale.ROOT)
            val score = when {
                code == upper || code == aliases[upper] -> 0
                name.startsWith(q) -> 1
                name.split(' ', '-', '(').any { it.startsWith(q) } || code in aliasPrefixCodes -> 2
                name.contains(q) -> 3
                else -> return@mapIndexedNotNull null
            }
            Triple(score, index, option)
        }.sortedWith(compareBy({ it.first }, { it.second })).map { it.third }
    }
}
