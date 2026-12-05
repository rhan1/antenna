package io.github.rhan1.antenna.routing

import org.junit.Assert.*
import org.junit.Test
import java.nio.file.Files

class RedactionTest {
    private val user = "user-example"
    private val pass = "pass-example"
    private val row = CustomProxyRow("US", "proxy.example.com", 8080, ProxyScheme.HTTP, user, pass)
    private val settings = RoutingSettings(ProviderKind.NORD, true, user, pass, listOf(row))
    @Test fun redactsCredentials() {
        listOf(settings.toString(), row.toString(), ProxyConfig("proxy.example.com", 80, ProxyScheme.HTTP, user, pass).toString()).forEach { assertFalse(it.contains(user)); assertFalse(it.contains(pass)) }
    }
    @Test fun storeRoundTripsAndEncrypts() {
        val dir = Files.createTempDirectory("routing-test").toFile()
        val xor = object : SecretBox { override fun seal(plain: ByteArray) = plain.map { (it.toInt() xor 0x5a).toByte() }.toByteArray(); override fun open(sealed: ByteArray) = seal(sealed) }
        val plain = object : SecretBox { override fun seal(plain: ByteArray) = plain; override fun open(sealed: ByteArray) = sealed }
        val encrypted = dir.resolve("encrypted"); RoutingSettingsStore(encrypted, xor).update { settings }
        assertFalse(encrypted.readBytes().decodeToString().contains(user)); assertFalse(encrypted.readBytes().decodeToString().contains(pass))
        val file = dir.resolve("plain"); RoutingSettingsStore(file, plain).update { settings }
        assertEquals(settings, RoutingSettingsStore(file, plain).settings.value)
        dir.deleteRecursively()
    }
}
