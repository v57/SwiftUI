package dev.v57.swiftui

import android.annotation.SuppressLint
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The app's secrets, where Apple platforms use the keychain (Swift's `SecretService`): generic passwords named by a
 * service and an account. Each is a file in the app's private storage, encrypted with AES-GCM under a key the Android
 * Keystore holds and never hands out. The folder is left out of backups: the key doesn't leave the device, so a
 * restored file couldn't be read. Called from any thread; failures throw, and secrets.c hands them to Swift.
 */
@SuppressLint("StaticFieldLeak") // the application context
object SecretStore {
    private const val ALIAS = "dev.v57.secrets"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val NONCE = 12

    /** The application context, set before the Swift library runs. */
    lateinit var context: Context

    private val folder get() = File(context.noBackupFilesDir, "secrets").apply { mkdirs() }

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as SecretKey?)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build())
        return generator.generateKey()
    }

    /** The item's file: a hash, so that names say nothing and any account fits. */
    private fun file(service: String, account: String): File {
        val digest = MessageDigest.getInstance("SHA-256")
        val name = service.toByteArray()
        digest.update(java.nio.ByteBuffer.allocate(4).putInt(name.size).array())
        digest.update(name)
        digest.update(account.toByteArray())
        return File(folder, digest.digest().joinToString("") { "%02x".format(it) })
    }

    private fun read(file: File): Triple<String, String, ByteArray> {
        val bytes = file.readBytes()
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, NONCE))
        // Bound to its name: a file can't stand in for another item's.
        cipher.updateAAD(file.name.toByteArray())
        val input = DataInputStream(ByteArrayInputStream(cipher.doFinal(bytes, NONCE, bytes.size - NONCE)))
        fun next() = ByteArray(input.readInt()).also(input::readFully)
        return Triple(String(next()), String(next()), next())
    }

    @JvmStatic @Synchronized
    fun store(service: String, account: String, data: ByteArray) {
        val plain = ByteArrayOutputStream()
        val output = DataOutputStream(plain)
        for (part in listOf(service.toByteArray(), account.toByteArray(), data)) {
            output.writeInt(part.size)
            output.write(part)
        }
        val target = file(service, account)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key())
        cipher.updateAAD(target.name.toByteArray())
        val sealed = cipher.iv + cipher.doFinal(plain.toByteArray())
        // Written beside it, then renamed: a crash leaves the old value or the new one.
        val temporary = File(folder, target.name + ".new")
        temporary.outputStream().use { it.write(sealed); it.fd.sync() }
        if (!temporary.renameTo(target)) throw java.io.IOException("Can't write the secret.")
    }

    @JvmStatic @Synchronized
    fun lookup(service: String, account: String): ByteArray? {
        val file = file(service, account)
        return if (file.exists()) read(file).third else null
    }

    @JvmStatic @Synchronized
    fun clear(service: String, account: String): Boolean = file(service, account).delete()

    /** account, bytes, account, bytes, … of every item of `service`. */
    @JvmStatic @Synchronized
    fun all(service: String): Array<Any> {
        val items = ArrayList<Any>()
        for (file in folder.listFiles().orEmpty().filter { !it.name.endsWith(".new") }.sortedBy { it.name }) {
            val (owner, account, data) = read(file)
            if (owner == service) { items += account; items += data }
        }
        return items.toTypedArray()
    }
}
