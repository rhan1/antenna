package io.github.rhan1.antenna.routing

fun validate(row: CustomProxyRow): String? {
    val country = normalizedCountryCode(row.country)
    if (!country.matches(Regex("[A-Z]{2}"))) return "Enter a two-letter country code"
    if (row.host.isBlank() || row.host.any { it == '@' || it == '/' || it.isWhitespace() }) return "Enter a valid host"
    if (row.port !in 1..65535) return "Port must be between 1 and 65535"
    if (row.username.isNullOrEmpty() != row.password.isNullOrEmpty()) return "Enter both username and password"
    return null
}
