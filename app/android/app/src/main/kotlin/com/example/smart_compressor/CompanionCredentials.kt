package com.example.smart_compressor

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class CompanionCredentials(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "companion-v1"))
    private val alias = "smartcompressor-companion-v1"

    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(alias, null)
        if (existing is SecretKey) return existing
        check(create) { "Companion key is unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(
                    alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build(),
            )
            generateKey()
        }
    }

    fun read(): String? {
        if (!file.baseFile.exists()) return null
        val encrypted = file.readFully()
        require(encrypted.size in 29..4096)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, encrypted, 0, 12))
        return cipher.doFinal(encrypted, 12, encrypted.size - 12).decodeToString()
    }

    fun write(value: String) {
        val plain = value.encodeToByteArray()
        require(plain.size in 1..2048)
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key(true))
            check(cipher.iv.size == 12)
            val encrypted = cipher.iv + cipher.doFinal(plain)
            val output = file.startWrite()
            try {
                output.write(encrypted)
                file.finishWrite(output)
            } catch (error: Exception) {
                file.failWrite(output)
                throw error
            }
            check(file.readFully().contentEquals(encrypted)) { "Companion credentials were not committed" }
        } finally {
            plain.fill(0)
        }
    }

    fun remove() {
        file.delete()
        check(!file.baseFile.exists())
    }
}
