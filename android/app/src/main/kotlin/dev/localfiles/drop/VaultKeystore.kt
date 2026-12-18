package dev.localfiles.drop

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

/**
 * Hardware-backed Android Keystore AES-256-GCM protector for sealing the
 * local vault wrap key (RFC v2.4.2 §3.2).
 *
 * Sealed wire format: `[0x01][12-byte IV][ciphertext + 16-byte GCM tag]`.
 */
object VaultKeystore {
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val KEY_ALIAS = "yc_vault_local_master_v1"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val WIRE_VERSION: Byte = 0x01
    private const val IV_LENGTH = 12
    private const val GCM_TAG_BITS = 128
    private const val MIN_SEALED_LENGTH = 1 + IV_LENGTH + 16

    @Synchronized
    fun protect(plaintext: ByteArray): ByteArray {
        val key = getOrCreateKey()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        require(iv.size == IV_LENGTH) { "Unexpected Keystore GCM IV length: ${iv.size}" }
        val ciphertext = cipher.doFinal(plaintext)
        val out = ByteArray(1 + IV_LENGTH + ciphertext.size)
        out[0] = WIRE_VERSION
        System.arraycopy(iv, 0, out, 1, IV_LENGTH)
        System.arraycopy(ciphertext, 0, out, 1 + IV_LENGTH, ciphertext.size)
        return out
    }

    @Synchronized
    fun unprotect(sealed: ByteArray): ByteArray {
        if (sealed.size < MIN_SEALED_LENGTH || sealed[0] != WIRE_VERSION) {
            throw IllegalArgumentException("Invalid Keystore sealed blob")
        }
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val key = keyStore.getKey(KEY_ALIAS, null) as? SecretKey
            ?: throw IllegalStateException("AndroidKeyStore key missing or invalidated")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        val spec = GCMParameterSpec(GCM_TAG_BITS, sealed, 1, IV_LENGTH)
        cipher.init(Cipher.DECRYPT_MODE, key, spec)
        return cipher.doFinal(sealed, 1 + IV_LENGTH, sealed.size - (1 + IV_LENGTH))
    }

    @Synchronized
    fun deleteKey() {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        if (keyStore.containsAlias(KEY_ALIAS)) {
            keyStore.deleteEntry(KEY_ALIAS)
        }
    }

    @Synchronized
    fun isStrongBoxBacked(): Boolean {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val key = keyStore.getKey(KEY_ALIAS, null) as? SecretKey ?: return false
        return try {
            val factory = SecretKeyFactory.getInstance(key.algorithm, ANDROID_KEYSTORE)
            val info = factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                info.securityLevel == KeyProperties.SECURITY_LEVEL_STRONGBOX
            } else {
                @Suppress("DEPRECATION")
                info.isInsideSecureHardware
            }
        } catch (_: Throwable) {
            false
        }
    }

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                return generateKey(useStrongBox = true)
            } catch (_: StrongBoxUnavailableException) {
                // Fall back to TEE-backed Keystore on devices without StrongBox.
            } catch (_: Throwable) {
                // Some OEM ROMs throw ProviderException instead of StrongBoxUnavailableException.
            }
        }
        return generateKey(useStrongBox = false)
    }

    private fun generateKey(useStrongBox: Boolean): SecretKey {
        val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && useStrongBox) {
            builder.setIsStrongBoxBacked(true)
        }
        keyGen.init(builder.build())
        return keyGen.generateKey()
    }
}
