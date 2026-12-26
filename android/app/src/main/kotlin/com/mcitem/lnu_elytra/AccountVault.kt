package com.mcitem.lnu_elytra

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** One encrypted document per installation. No key or plaintext is written to disk. */
internal class AccountVault(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, "accounts.bin"))
    private var snapshot: ByteArray? = null
    private lateinit var key: SecretKey

    fun register(messenger: BinaryMessenger) {
        // The default background queue is serial. Keystore and fsync must not block frames.
        MethodChannel(
            messenger, "lnu_elytra/vault", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "read" -> {
                        val plain = synchronized(lock) { read() }
                        try {
                            // StandardMethodCodec encodes the reply before success returns.
                            result.success(plain)
                        } finally {
                            plain?.fill(0)
                        }
                    }
                    "write" -> {
                        val plain = call.arguments as ByteArray
                        try {
                            synchronized(lock) { write(plain) }
                        } finally {
                            plain.fill(0)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("vault", "本机加密存储不可用", null)
            }
        }
    }

    private fun loadKey(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create)
        val spec = KeyGenParameterSpec.Builder(
            alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
    }

    private fun current(): ByteArray? =
        if (file.baseFile.exists() || File(file.baseFile.path + ".bak").exists()) file.readFully()
        else null

    private fun read(): ByteArray? {
        val bytes = current()
        key = loadKey(create = bytes == null)
        val plain = bytes?.let {
            require(it.size >= ivSize + 16)
            Cipher.getInstance(transformation).run {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, it, 0, ivSize))
                doFinal(it, ivSize, it.size - ivSize)
            }
        }
        snapshot = bytes
        return plain
    }

    private fun write(plain: ByteArray) {
        // A replacement Flutter engine can open while an old one is shutting down.
        check(snapshot.contentEquals(current()))
        val bytes = Cipher.getInstance(transformation).run {
            init(Cipher.ENCRYPT_MODE, key)
            check(iv.size == ivSize)
            iv + doFinal(plain)
        }
        val output = file.startWrite()
        try {
            output.write(bytes)
            output.fd.sync()
            file.finishWrite(output)
        } catch (e: Exception) {
            file.failWrite(output)
            throw e
        }
        check(bytes.contentEquals(current()))
        snapshot = bytes
    }

    private companion object {
        val lock = Any()
        const val alias = "lnuElytra.multi.v1"
        const val transformation = "AES/GCM/NoPadding"
        const val ivSize = 12
    }
}
