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
import javax.crypto.spec.SecretKeySpec

/**
 * The app's secrets, where Apple platforms use the keychain (Swift's `SecretService`): generic passwords named by a
 * service and an account. Each is a file in the app's private storage, encrypted with AES-GCM under a random key, which
 * is itself kept only encrypted under a key the Android Keystore holds and never hands out. (One key in between, as the
 * Keystore's hardware takes tens of milliseconds a time, and a start reads every item more than once.) The folder is left
 * out of backups: the Keystore's key doesn't leave the device, so a restored file couldn't be read. Called from any
 * thread; failures throw, and secrets.c hands them to Swift.
 *
 * Items the developer's apps share go through `SharedStore`; the `…Own` functions are this app's files alone.
 */
@SuppressLint("StaticFieldLeak") // the application context
object SecretStore {
    private const val ALIAS = "dev.v57.secrets"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val NONCE = 12

    /** The application context, set before the Swift library runs. */
    lateinit var context: Context

    private val folder get() = File(context.noBackupFilesDir, "secrets").apply { mkdirs() }

    /** What the items are sealed with, open in this process's memory once an item is asked for. */
    private val key: SecretKey by lazy(this) {
        val file = File(context.noBackupFilesDir, "secrets.key")
        val name = file.name.toByteArray()
        val bytes = if (file.exists()) unseal(file.readBytes(), name, keystoreKey()) else {
            ByteArray(32).also { java.security.SecureRandom().nextBytes(it); write(seal(it, name, keystoreKey()), file) }
        }
        SecretKeySpec(bytes, "AES")
    }

    private fun seal(plain: ByteArray, name: ByteArray, key: SecretKey): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        // Bound to its name: a file can't stand in for another item's.
        cipher.updateAAD(name)
        return cipher.iv + cipher.doFinal(plain)
    }

    private fun unseal(sealed: ByteArray, name: ByteArray, key: SecretKey): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, sealed, 0, NONCE))
        cipher.updateAAD(name)
        return cipher.doFinal(sealed, NONCE, sealed.size - NONCE)
    }

    /** Written beside it, then renamed: a crash leaves the old value or the new one. */
    private fun write(bytes: ByteArray, target: File) {
        val temporary = File(target.path + ".new")
        temporary.outputStream().use { it.write(bytes); it.fd.sync() }
        if (!temporary.renameTo(target)) throw java.io.IOException("Can't write the secret.")
    }

    private fun keystoreKey(): SecretKey {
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
        val sealed = file.readBytes()
        val name = file.name.toByteArray()
        val plain = try { unseal(sealed, name, key) } catch (error: javax.crypto.AEADBadTagException) {
            // Sealed by the Keystore's key itself, as every item was at first.
            unseal(sealed, name, keystoreKey()).also { write(seal(it, name, key), file) }
        }
        val input = DataInputStream(ByteArrayInputStream(plain))
        fun next() = ByteArray(input.readInt()).also(input::readFully)
        return Triple(String(next()), String(next()), next())
    }

    @JvmStatic fun store(service: String, account: String, data: ByteArray) =
        Stalls.watch({ "store $service/$account" }) { SharedStore.store(service, account, data) }
    @JvmStatic fun lookup(service: String, account: String): ByteArray? =
        Stalls.watch({ "lookup $service/$account" }) { SharedStore.lookup(service, account) }
    @JvmStatic fun clear(service: String, account: String): Boolean =
        Stalls.watch({ "clear $service/$account" }) { SharedStore.clear(service, account) }

    /** account, bytes, account, bytes, … of every item of `service`. */
    @JvmStatic fun all(service: String): Array<Any> =
        Stalls.watch({ "all $service" }) { SharedStore.all(service).flatMap { listOf<Any>(it.first, it.second) }.toTypedArray() }

    @Synchronized
    fun storeOwn(service: String, account: String, data: ByteArray) {
        val plain = ByteArrayOutputStream()
        val output = DataOutputStream(plain)
        for (part in listOf(service.toByteArray(), account.toByteArray(), data)) {
            output.writeInt(part.size)
            output.write(part)
        }
        val target = file(service, account)
        write(seal(plain.toByteArray(), target.name.toByteArray(), key), target)
    }

    /** The item there, or `data` once it's kept. */
    @Synchronized
    fun addOwn(service: String, account: String, data: ByteArray): ByteArray =
        lookupOwn(service, account) ?: data.also { storeOwn(service, account, it) }

    @Synchronized
    fun lookupOwn(service: String, account: String): ByteArray? {
        val file = file(service, account)
        return if (file.exists()) read(file).third else null
    }

    @Synchronized
    fun clearOwn(service: String, account: String): Boolean = file(service, account).delete()

    /** Every item: service, account, bytes. */
    @Synchronized
    fun everything(): List<Triple<String, String, ByteArray>> =
        folder.listFiles().orEmpty().filter { !it.name.endsWith(".new") }.sortedBy { it.name }.map(::read)

    fun allOwn(service: String): List<Pair<String, ByteArray>> =
        everything().filter { it.first == service }.map { it.second to it.third }
}
