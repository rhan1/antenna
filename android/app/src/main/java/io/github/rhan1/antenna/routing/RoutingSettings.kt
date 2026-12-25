package io.github.rhan1.antenna.routing

import kotlinx.serialization.Serializable

@Serializable enum class ProviderKind { NONE, NORD, CUSTOM }
@Serializable data class CustomProxyRow(val country: String, val host: String, val port: Int, @Serializable(with = ProxySchemeSerializer::class) val scheme: ProxyScheme, val username: String? = null, val password: String? = null) {
    override fun toString() = "CustomProxyRow(country=$country, host=$host, port=$port, scheme=$scheme, auth=${!username.isNullOrEmpty() && !password.isNullOrEmpty()})"
}
@Serializable data class RoutingSettings(val provider: ProviderKind = ProviderKind.NONE, val routeBlocked: Boolean = false, val nordUsername: String? = null, val nordPassword: String? = null, val customRows: List<CustomProxyRow> = emptyList()) {
    override fun toString() = "RoutingSettings(provider=$provider, routeBlocked=$routeBlocked, auth=${!nordUsername.isNullOrEmpty() && !nordPassword.isNullOrEmpty()}, customRows=$customRows)"
    val hasProvider: Boolean get() = when (provider) {
        ProviderKind.NONE -> false
        ProviderKind.NORD -> !nordUsername.isNullOrBlank() && !nordPassword.isNullOrBlank()
        ProviderKind.CUSTOM -> customRows.any { validate(it) == null }
    }
    /** A blocked channel of this country can play through the provider he chose. */
    fun canRoute(country: String?): Boolean =
        routeBlocked && hasProvider && !country.isNullOrBlank() && (provider != ProviderKind.CUSTOM || customRow(country) != null)
    fun customRow(country: String): CustomProxyRow? = customRows.firstOrNull { validate(it) == null && normalizedCountryCode(it.country) == normalizedCountryCode(country) }
}

object ProxySchemeSerializer : kotlinx.serialization.KSerializer<ProxyScheme> {
    override val descriptor = kotlinx.serialization.descriptors.PrimitiveSerialDescriptor("ProxyScheme", kotlinx.serialization.descriptors.PrimitiveKind.STRING)
    override fun serialize(encoder: kotlinx.serialization.encoding.Encoder, value: ProxyScheme) = encoder.encodeString(value.name)
    override fun deserialize(decoder: kotlinx.serialization.encoding.Decoder): ProxyScheme = ProxyScheme.valueOf(decoder.decodeString())
}
