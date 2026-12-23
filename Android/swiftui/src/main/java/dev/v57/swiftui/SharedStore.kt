package dev.v57.swiftui

import android.annotation.SuppressLint
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Log
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.util.UUID

/**
 * What the apps of one developer share on a device, where Apple platforms have keychain groups and an app group: one app
 * (the host) keeps it, the others ask it through a ContentProvider that answers only apps signed with the same key.
 *
 * Two things: secrets (`SecretStore`'s items) and mailboxes, which hold the latest of what each app sealed for the others.
 *
 * The host's manifest declares `SharedStoreProvider` and, as its meta-data, who may do what: `rules` for every app, or
 * `rules.<package>` for one, as `<access>:<service>/<start of the account>` separated by spaces. Access is `r`, `rw`, or
 * `a`: hand over an item that isn't there yet, never read one. What no rule names is each app's own, and stays with it.
 * Every app names the host's authority in its application's meta-data (`dev.v57.swiftui.shared`). Without the host on the
 * device an app keeps everything itself, and hands it over when the host arrives.
 */
internal class Rules(text: String) {
    private val rules = text.split(' ').filter { it.isNotBlank() }.map { it.substringBefore(':') to it.substringAfter(':') }
    val text = text
    fun access(service: String, account: String) = access("$service/$account")
    fun access(name: String): String = rules.firstOrNull { name.startsWith(it.second) }?.first ?: ""
    /** Whether an item of the service could be shared. */
    fun touches(service: String) = rules.any { it.first != "a" && ("$service/".startsWith(it.second) || it.second.startsWith("$service/")) }
}

/** This app's side: the host's items as if they were its own. Null while no host is on the device. */
@SuppressLint("StaticFieldLeak") // the application context
internal object SharedStore {
    private const val AUTHORITY = "dev.v57.swiftui.shared"
    private val context: Context get() = SecretStore.context
    private val preferences get() = context.getSharedPreferences("dev.v57.shared", Context.MODE_PRIVATE)

    class Link(val authority: String, val instance: String, val rules: Rules, val isHost: Boolean)

    /** Settled once per process: what an app may see doesn't change under it. */
    val link: Link? by lazy {
        try { connect() } catch (error: Exception) {
            Log.w(SwiftUIActivity.TAG, "The shared store didn't answer: $error")
            null
        }
    }

    private fun connect(): Link? {
        val packages = context.packageManager
        val info = packages.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
        val authority = info.metaData?.getString(AUTHORITY) ?: return null
        val provider = packages.resolveContentProvider(authority, 0) ?: return null
        val isHost = provider.packageName == context.packageName
        // Anyone could install an app under this authority: only ours gets anything.
        if (!isHost && packages.checkSignatures(provider.packageName, context.packageName) != PackageManager.SIGNATURE_MATCH) return null
        val answer = call(authority, "link") ?: return null
        val link = Link(authority, answer.getString("instance")!!, Rules(answer.getString("rules")!!), isHost)
        if (!isHost && preferences.getString("instance", null) != link.instance) {
            handOver(link)
            preferences.edit().putString("instance", link.instance).apply()
        }
        return link
    }

    /** What this app kept before it met this host goes there, unless the host has its own: then the host's counts. */
    private fun handOver(link: Link) {
        for ((service, account, data) in SecretStore.everything()) {
            val access = link.rules.access(service, account)
            if (access.isEmpty()) continue
            val kept = call(link.authority, "add", service, account, data)?.getByteArray("data")
            if (access == "a") {
                SecretStore.clearOwn(service, account)
            } else if (kept != null && !kept.contentEquals(data)) {
                SecretStore.storeOwn("replaced", "$service/$account", data)
                SecretStore.storeOwn(service, account, kept)
            }
        }
    }

    private fun call(authority: String, method: String, service: String? = null, account: String? = null, data: ByteArray? = null, more: Bundle? = null): Bundle? {
        val extras = more ?: Bundle()
        service?.let { extras.putString("service", it) }
        account?.let { extras.putString("account", it) }
        data?.let { extras.putByteArray("data", it) }
        val answer = context.contentResolver.call(Uri.parse("content://$authority"), method, null, extras)
        answer?.getString("error")?.let { throw IllegalStateException(it) }
        return answer
    }

    // Secrets. The host's word counts; this app keeps a copy, which it goes on with if the host is removed.

    private val mirrored = HashMap<String, Int>()

    private fun keep(service: String, account: String, data: ByteArray?) = synchronized(mirrored) {
        val name = "$service/$account"
        val mark = data?.contentHashCode() ?: 0
        if (mirrored[name] == mark) return@synchronized
        if (data == null) SecretStore.clearOwn(service, account)
        else if (SecretStore.lookupOwn(service, account)?.contentEquals(data) != true) SecretStore.storeOwn(service, account, data)
        mirrored[name] = mark
    }

    /** The host, for an item it keeps for this app. */
    private fun keeper(service: String, account: String): Link? =
        link?.takeIf { !it.isHost && it.rules.access(service, account).let { access -> access == "r" || access == "rw" } }

    fun lookup(service: String, account: String): ByteArray? {
        val link = keeper(service, account) ?: return SecretStore.lookupOwn(service, account)
        val answer = reach { call(link.authority, "lookup", service, account) } ?: return SecretStore.lookupOwn(service, account)
        return answer.getByteArray("data").also { keep(service, account, it) }
    }

    fun store(service: String, account: String, data: ByteArray) {
        keeper(service, account)?.let { link ->
            // Where this app only reads, it can still be the first to have one.
            val adds = link.rules.access(service, account) == "r"
            val answer = call(link.authority, if (adds) "add" else "store", service, account, data) ?: throw IllegalStateException("The shared store didn't answer.")
            if (adds && !answer.getByteArray("data").contentEquals(data)) throw SecurityException("Only read here.")
            return keep(service, account, data)
        }
        SecretStore.storeOwn(service, account, data)
    }

    fun clear(service: String, account: String): Boolean {
        val link = keeper(service, account) ?: return SecretStore.clearOwn(service, account)
        val answer = call(link.authority, "clear", service, account) ?: throw IllegalStateException("The shared store didn't answer.")
        keep(service, account, null)
        return answer.getBoolean("done")
    }

    fun all(service: String): List<Pair<String, ByteArray>> {
        val own = SecretStore.allOwn(service)
        val link = link?.takeIf { !it.isHost && it.rules.touches(service) } ?: return own
        val answer = reach { call(link.authority, "all", service) } ?: return own
        val accounts = answer.getStringArrayList("accounts").orEmpty()
        val shared = accounts.mapIndexed { index, account -> account to answer.getByteArray("data$index")!! }
        for ((account, data) in shared) keep(service, account, data)
        val (copies, mine) = own.partition { keeper(service, it.first) != null }
        for ((account, _) in copies) if (account !in accounts) keep(service, account, null)
        return shared + mine
    }

    /** Nil when the host is out of reach (being updated, or just removed). */
    private fun reach(call: () -> Bundle?): Bundle? = try { call() } catch (error: Exception) {
        Log.w(SwiftUIActivity.TAG, "The shared store is out of reach: $error")
        null
    }

    // Mailboxes

    /** This installation, as the mailboxes' member: another one on a reinstall, which has to be sent everything. */
    private val member: String by lazy {
        val own = preferences.getString("member", null) ?: UUID.randomUUID().toString().take(8).also { preferences.edit().putString("member", it).apply() }
        "${context.packageName}@$own-${link!!.instance.take(8)}"
    }

    private fun file(name: String) = File.createTempFile(name, null, context.cacheDir)

    fun register() {
        // "host", "guest", or "" with no host on the device
        SystemServices.register("shared.role") { Answer(link?.let { if (it.isHost) "host" else "guest" } ?: "") }
        SystemServices.register("shared.access") { r -> Answer(link?.rules?.access(r[0]) ?: "") }
        SystemServices.register("shared.member") { if (link == null) null else Answer(member) }
        // This app's item that gave way to the host's, until `shared.replaced.forget`.
        SystemServices.register("shared.replaced") { r -> SecretStore.lookupOwn("replaced", r[0])?.let { Answer(emptyList(), it) } }
        SystemServices.register("shared.replaced.forget") {
            for ((name, _) in SecretStore.allOwn("replaced")) SecretStore.clearOwn("replaced", name)
            Answer()
        }
        SystemServices.register("shared.watch") { r ->
            val listener = r.int(0)
            val link = link ?: return@register null
            context.contentResolver.registerContentObserver(Uri.parse("content://${link.authority}/changed"), true, object : ContentObserver(SystemServices.main) {
                override fun onChange(selfChange: Boolean) = SystemServices.emit(listener)
            })
            Answer()
        }
        SystemServices.register("shared.ack") { r -> box("ack", r[0]) { putLong("seq", r[1].toLong()) }?.let { Answer() } }
        // The whole mailbox: what it was about is deleted.
        SystemServices.register("shared.drop") { r -> box("drop", r[0])?.let { Answer() } }
        // mailbox, and their count and the envelopes: id, what it's about, payload, each with its length before it → last
        SystemServices.register("shared.push") { r ->
            val file = file("push")
            try {
                file.writeBytes(r.byteArray() ?: ByteArray(0))
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
                    box("push", r[0]) { putParcelable("file", descriptor) }?.let { Answer(it.getLong("last").toString()) }
                }
            } finally { file.delete() }
        }
        // mailbox, after, limit → last, count; the envelopes: seq, id, from, payload
        SystemServices.register("shared.pull") { r ->
            val answer = box("pull", r[0]) { putLong("after", r[1].toLong()); putInt("limit", r.int(2)) } ?: return@register null
            @Suppress("DEPRECATION") val descriptor = answer.getParcelable<ParcelFileDescriptor>("file")!!
            val bytes = ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { it.readBytes() }
            Answer(listOf(answer.getLong("last").toString(), answer.getInt("count").toString()), bytes)
        }
    }

    private fun box(method: String, mailbox: String, fill: Bundle.() -> Unit = {}): Bundle? {
        val link = link ?: return null
        return call(link.authority, method, more = Bundle().apply { putString("mailbox", mailbox); putString("member", member); fill() })
    }
}

/** The host's side. It runs without the app's Swift library, so asking doesn't start the app. */
class SharedStoreProvider : ContentProvider() {
    private lateinit var boxes: Mailboxes
    private lateinit var metaData: Bundle
    private lateinit var authority: String

    override fun onCreate(): Boolean {
        val context = context!!
        SecretStore.context = context.applicationContext
        val info = context.packageManager.getProviderInfo(android.content.ComponentName(context, javaClass), PackageManager.GET_META_DATA)
        metaData = info.metaData ?: Bundle()
        authority = info.authority
        boxes = Mailboxes(File(context.noBackupFilesDir, "mailboxes"))
        return true
    }

    /** This installation of the host. */
    private val instance: String by lazy {
        val preferences = context!!.getSharedPreferences("dev.v57.shared.host", Context.MODE_PRIVATE)
        preferences.getString("instance", null) ?: UUID.randomUUID().toString().also { preferences.edit().putString("instance", it).commit() }
    }

    /** The package asking, once it's known to be one of ours. */
    private fun caller(): String {
        val uid = Binder.getCallingUid()
        if (uid == Process.myUid()) return context!!.packageName
        if (context!!.packageManager.checkSignatures(uid, Process.myUid()) != PackageManager.SIGNATURE_MATCH) {
            throw SecurityException("Only apps signed like this one may ask.")
        }
        return callingPackage ?: throw SecurityException("Who is asking?")
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val caller = caller()
        val rules = Rules(metaData.getString("rules.$caller") ?: metaData.getString("rules") ?: "")
        val identity = Binder.clearCallingIdentity()
        return try {
            answer(method, extras ?: Bundle(), caller, rules)
        } catch (error: SecurityException) {
            throw error
        } catch (error: Exception) {
            Log.w(SwiftUIActivity.TAG, "$method for $caller: $error")
            Bundle().apply { putString("error", error.toString()) }
        } finally {
            Binder.restoreCallingIdentity(identity)
        }
    }

    private fun answer(method: String, extras: Bundle, caller: String, rules: Rules): Bundle {
        val answer = Bundle()
        when (method) {
            "link" -> { answer.putString("instance", instance); answer.putString("rules", rules.text) }
            "lookup", "store", "clear", "add" -> {
                val service = extras.getString("service")!!
                val account = extras.getString("account")!!
                val access = rules.access(service, account)
                val allowed = when (method) { "lookup" -> access == "r" || access == "rw"; "add" -> access.isNotEmpty(); else -> access == "rw" }
                if (!allowed) throw SecurityException("$caller can't $method $service.")
                when (method) {
                    "lookup" -> answer.putByteArray("data", SecretStore.lookupOwn(service, account))
                    "store" -> SecretStore.storeOwn(service, account, extras.getByteArray("data")!!)
                    "clear" -> answer.putBoolean("done", SecretStore.clearOwn(service, account))
                    "add" -> {
                        val there = SecretStore.addOwn(service, account, extras.getByteArray("data")!!)
                        if (access != "a") answer.putByteArray("data", there)
                    }
                }
            }
            "all" -> {
                val service = extras.getString("service")!!
                val items = SecretStore.allOwn(service).filter { rules.access(service, it.first).let { access -> access == "r" || access == "rw" } }
                answer.putStringArrayList("accounts", ArrayList(items.map { it.first }))
                items.forEachIndexed { index, item -> answer.putByteArray("data$index", item.second) }
            }
            else -> {
                val member = extras.getString("member")!!
                if (member.substringBefore('@') != caller) throw SecurityException("$member isn't $caller.")
                mail(method, extras.getString("mailbox")!!, member, extras, answer)
            }
        }
        return answer
    }

    @Suppress("DEPRECATION")
    private fun mail(method: String, mailbox: String, member: String, extras: Bundle, answer: Bundle) {
        when (method) {
            "push" -> {
                val descriptor = extras.getParcelable<ParcelFileDescriptor>("file")!!
                DataInputStream(ParcelFileDescriptor.AutoCloseInputStream(descriptor).buffered()).use { boxes.push(mailbox, member, it) }
                    .also { answer.putLong("last", boxes.last(mailbox)) }
                    .let { if (it) context!!.contentResolver.notifyChange(Uri.parse("content://$authority/changed"), null) }
            }
            "pull" -> {
                val file = File.createTempFile("pull", null, context!!.cacheDir)
                try {
                    answer.putInt("count", DataOutputStream(file.outputStream().buffered()).use { boxes.pull(mailbox, member, extras.getLong("after"), extras.getInt("limit"), it) })
                    answer.putParcelable("file", ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY))
                } finally { file.delete() } // read through the descriptor
                answer.putLong("last", boxes.last(mailbox))
            }
            "ack" -> boxes.ack(mailbox, member, extras.getLong("seq"))
            "drop" -> boxes.drop(mailbox)
            else -> throw IllegalArgumentException(method)
        }
    }

    override fun query(uri: Uri, projection: Array<String>?, selection: String?, arguments: Array<String>?, order: String?): Cursor? = null
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, arguments: Array<String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, arguments: Array<String>?) = 0
}

/**
 * Per mailbox, the latest sealed envelope of each thing, so an app that comes later gets everything with no other app
 * running. The contents are the apps' own; each is a file named by its number.
 */
internal class Mailboxes(private val folder: File) {
    private val database: SQLiteDatabase

    init {
        folder.mkdirs()
        database = SQLiteDatabase.openOrCreateDatabase(File(folder, "mail.db"), null)
        database.execSQL("CREATE TABLE IF NOT EXISTS members (box TEXT, name TEXT, acked INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (box, name))")
        database.execSQL("CREATE TABLE IF NOT EXISTS mail (seq INTEGER PRIMARY KEY AUTOINCREMENT, box TEXT, id TEXT, about TEXT, sender TEXT, UNIQUE (box, id))")
        database.execSQL("CREATE INDEX IF NOT EXISTS mail_about ON mail (box, about)")
    }

    private fun <T> rows(sql: String, vararg arguments: String, read: (Cursor) -> T): List<T> =
        database.rawQuery(sql, arguments).use { cursor -> buildList { while (cursor.moveToNext()) add(read(cursor)) } }

    private fun payload(seq: Long) = File(folder, seq.toString())

    @Synchronized fun last(box: String) = rows("SELECT coalesce(max(seq), 0) FROM mail WHERE box = ?", box) { it.getLong(0) }.first()

    /** Whether anything was new. */
    @Synchronized fun push(box: String, member: String, input: DataInputStream): Boolean {
        fun next() = ByteArray(input.readInt()).also(input::readFully)
        var isNew = false
        repeat(input.readInt()) {
            val id = String(next())
            val about = String(next())
            val bytes = next()
            if (rows("SELECT seq FROM mail WHERE box = ? AND id = ?", box, id) { it.getLong(0) }.isNotEmpty()) return@repeat
            // Its older one, and the others' that it had read and merged when it wrote this.
            val acked = rows("SELECT acked FROM members WHERE box = ? AND name = ?", box, member) { it.getLong(0) }.firstOrNull() ?: 0
            val replaced = rows("SELECT seq FROM mail WHERE box = ? AND about = ? AND (sender = ? OR seq <= $acked)", box, about, member) { it.getLong(0) }
            database.beginTransaction()
            try {
                val statement = database.compileStatement("INSERT INTO mail (box, id, about, sender) VALUES (?, ?, ?, ?)")
                statement.bindAllArgsAsStrings(arrayOf(box, id, about, member))
                payload(statement.executeInsert()).writeBytes(bytes)
                for (old in replaced) database.execSQL("DELETE FROM mail WHERE seq = $old")
                database.setTransactionSuccessful()
            } finally { database.endTransaction() }
            for (old in replaced) payload(old).delete()
            isNew = true
        }
        return isNew
    }

    @Synchronized fun pull(box: String, member: String, after: Long, limit: Int, output: DataOutputStream): Int {
        fun put(bytes: ByteArray) { output.writeInt(bytes.size); output.write(bytes) }
        val mail = rows("SELECT seq, id, sender FROM mail WHERE box = ? AND seq > $after AND sender != ? ORDER BY seq LIMIT $limit", box, member) {
            Triple(it.getLong(0), it.getString(1), it.getString(2))
        }
        for ((seq, id, sender) in mail) {
            output.writeLong(seq)
            put(id.toByteArray())
            put(sender.toByteArray())
            put(payload(seq).takeIf { it.exists() }?.readBytes() ?: ByteArray(0))
        }
        return mail.size
    }

    @Synchronized fun ack(box: String, member: String, seq: Long) {
        database.execSQL("INSERT OR IGNORE INTO members (box, name) VALUES (?, ?)", arrayOf(box, member))
        database.execSQL("UPDATE members SET acked = max(acked, $seq) WHERE box = ? AND name = ?", arrayOf(box, member))
    }

    @Synchronized fun drop(box: String) {
        val all = rows("SELECT seq FROM mail WHERE box = ?", box) { it.getLong(0) }
        database.execSQL("DELETE FROM mail WHERE box = ?", arrayOf(box))
        database.execSQL("DELETE FROM members WHERE box = ?", arrayOf(box))
        for (seq in all) payload(seq).delete()
    }
}
