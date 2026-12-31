package local.srihari.flick.phone

import android.content.Context
import android.util.Base64
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
/** API keys are encrypted with a non-exportable AES key held by Android Keystore. */
class KeyVault {
    private val alias = "flick-phone-provider-v1"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val current = store.getKey(alias, null) as? SecretKey
        if (current != null) return current
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(false).build(),
        )
        return generator.generateKey()
    }

    fun encrypt(value: String): String {
        if (value.isEmpty()) return ""
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return Base64.encodeToString(cipher.iv + cipher.doFinal(value.toByteArray(StandardCharsets.UTF_8)), Base64.NO_WRAP)
    }

    fun decrypt(value: String): String {
        if (value.isEmpty()) return ""
        val bytes = Base64.decode(value, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        return String(cipher.doFinal(bytes.copyOfRange(12, bytes.size)), StandardCharsets.UTF_8)
    }
}

class ProviderConfigStore(context: Context) {
    private val prefs = context.getSharedPreferences("provider", Context.MODE_PRIVATE)
    private val vault = KeyVault()

    fun load() = ProviderConfig(
        ProviderKind.entries.firstOrNull { it.name == prefs.getString("screenModel", null) } ?: ProviderKind.LOCAL,
        prefs.getString("url", "").orEmpty(), prefs.getString("model", "").orEmpty(),
    )

    fun save(config: ProviderConfig, apiKey: String) {
        if (config.kind != ProviderKind.LOCAL) {
            config.url()
            require(config.url().isHttps || apiKey.isBlank()) { "Home HTTP servers cannot store a key" }
        }
        val old = load()
        val ciphertext = when {
            config.kind == ProviderKind.LOCAL || !config.url().isHttps -> ""
            apiKey.isNotBlank() -> vault.encrypt(apiKey.trim())
            config.endpoint == old.endpoint && config.kind == old.kind -> prefs.getString("secret", "")
            else -> ""
        }
        prefs.edit().putString("screenModel", config.kind.name).putString("url", config.endpoint)
            .putString("model", config.model).putString("secret", ciphertext).apply()
    }

    fun key(config: ProviderConfig): String {
        check(config == load())
        return vault.decrypt(prefs.getString("secret", "").orEmpty())
    }
}
