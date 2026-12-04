package io.github.rhan1.antenna.routing

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.json.Json
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

interface SecretBox { fun seal(plain: ByteArray): ByteArray; fun open(sealed: ByteArray): ByteArray }

class KeystoreSecretBox : SecretBox {
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return (store.getKey("antenna-routing", null) as? SecretKey) ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder("antenna-routing", KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT).setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build()); generateKey()
        }
    }
    override fun seal(plain: ByteArray): ByteArray = Cipher.getInstance("AES/GCM/NoPadding").run { init(Cipher.ENCRYPT_MODE, key()); iv + doFinal(plain) }
    override fun open(sealed: ByteArray): ByteArray = Cipher.getInstance("AES/GCM/NoPadding").run { require(sealed.size >= 28); init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed.copyOfRange(0, 12))); doFinal(sealed.copyOfRange(12, sealed.size)) }
}

class RoutingSettingsStore(private val file: File, private val box: SecretBox) {
    constructor(context: Context) : this(File(context.filesDir, "routing.bin"), KeystoreSecretBox())
    private val json = Json { ignoreUnknownKeys = true }
    private val mutable = MutableStateFlow(if (file.exists()) json.decodeFromString<RoutingSettings>(box.open(file.readBytes()).decodeToString()) else RoutingSettings())
    val settings: StateFlow<RoutingSettings> = mutable
    @Synchronized fun update(transform: (RoutingSettings) -> RoutingSettings) {
        val next = transform(mutable.value)
        file.parentFile?.mkdirs()
        val tmp = File.createTempFile("routing-", ".tmp", file.parentFile)
        try {
            tmp.outputStream().use { it.write(box.seal(json.encodeToString(next).encodeToByteArray())); it.fd.sync() }
            check(tmp.renameTo(file)) { "Could not save routing settings" }
            mutable.value = next
        } finally { tmp.delete() }
    }
    fun importNord(username: String, password: String, routeBlocked: Boolean = true) = update { it.copy(provider = ProviderKind.NORD, nordUsername = username, nordPassword = password, routeBlocked = routeBlocked) }
}
