package dev.v57.swiftui

import android.app.PendingIntent
import android.app.assist.AssistStructure
import android.content.Intent
import android.os.Bundle
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import android.view.autofill.AutofillManager
import android.view.autofill.AutofillValue
import android.widget.RemoteViews

/**
 * An app that fills passwords and one-time codes into other apps and browsers, and keeps the ones typed there. The
 * service reads which fields a screen has and offers the app; its window opened with the scene `autofill`
 * ([AutofillActivity]) then asks the user which login, and only what they pick leaves the app. The app's manifest
 * declares both; the user picks the service in the system's settings.
 */
class AutofillProvider : AutofillService() {
    override fun onFillRequest(request: FillRequest, cancellation: CancellationSignal, callback: FillCallback) {
        val form = request.fillContexts.lastOrNull()?.let { SignInForm.read(it.structure) }
        // Its own fields aren't filled from itself.
        if (form == null || form.app == packageName || !form.asksForSomething) return callback.onSuccess(null)
        val response = FillResponse.Builder()
        val intent = Intent(this, AutofillActivity::class.java).putExtra(AutofillActivity.FORM, form.bundle(this))
        val pending = PendingIntent.getActivity(
            this, nextRequest++, intent, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_MUTABLE)
        val row = RemoteViews(packageName, android.R.layout.simple_list_item_2).apply {
            setTextViewText(android.R.id.text1, applicationInfo.loadLabel(packageManager))
            setTextViewText(android.R.id.text2, form.host ?: form.label(this@AutofillProvider))
        }
        val dataset = Dataset.Builder(row).setAuthentication(pending.intentSender)
        for (id in form.fillable) dataset.setValue(id, null)
        response.addDataset(dataset.build())
        if (form.password != null) {
            val kinds = SaveInfo.SAVE_DATA_TYPE_PASSWORD or if (form.username != null) SaveInfo.SAVE_DATA_TYPE_USERNAME else 0
            val save = SaveInfo.Builder(kinds, arrayOf(form.password))
            form.username?.let { save.setOptionalIds(arrayOf(it)) }
            response.setSaveInfo(save.build())
        }
        callback.onSuccess(response.build())
    }

    /** The user chose to keep what they typed: the app's window asks for the rest. */
    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val form = request.fillContexts.lastOrNull()?.let { SignInForm.read(it.structure) }
        val password = form?.passwordText
        if (password.isNullOrEmpty()) return callback.onSuccess()
        // In memory: an intent would leave the password with the system.
        AutofillActivity.typed = (form.usernameText ?: "") to password
        val intent = Intent(this, AutofillActivity::class.java).putExtra(AutofillActivity.FORM, form.bundle(this)).putExtra(AutofillActivity.SAVES, true)
        val pending = PendingIntent.getActivity(this, nextRequest++, intent, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        callback.onSuccess(pending.intentSender)
    }

    private companion object {
        var nextRequest = 1
    }
}

/** The app's window for one request: what the user picks goes back to the screen that asked. */
class AutofillActivity : SwiftUIActivity() {
    override val sceneName get() = "autofill"

    override fun onCreate(savedInstanceState: Bundle?) {
        current = this
        super.onCreate(savedInstanceState)
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }

    private fun form() = intent.getBundleExtra(FORM) ?: Bundle()

    @Suppress("DEPRECATION")
    private fun id(name: String): AutofillId? = form().getParcelable(name)

    private fun fill(values: Map<AutofillId?, String>) {
        val dataset = Dataset.Builder()
        for ((id, text) in values) if (id != null) dataset.setValue(id, AutofillValue.forText(text))
        setResult(RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset.build()))
        finish()
    }

    companion object {
        const val FORM = "form"
        const val SAVES = "saves"
        private var current: AutofillActivity? = null
        /** The username and password to keep, from the service to its window */
        internal var typed: Pair<String, String>? = null

        internal fun register() {
            // "fill", "code" or "save", the site ("" in an app), the app's name, and for "save" the username and password
            SystemServices.register("autofill.request") {
                val activity = current ?: return@register null
                val form = activity.form()
                val site = form.getString("host") ?: ""
                val app = form.getString("label") ?: ""
                if (activity.intent.getBooleanExtra(SAVES, false)) {
                    val (username, password) = typed ?: return@register null
                    typed = null
                    Answer("save", site, app, username, password)
                } else {
                    Answer(if (activity.id("password") == null && activity.id("code") != null) "code" else "fill", site, app)
                }
            }
            // Username, password
            SystemServices.register("autofill.fill") { r ->
                current?.let { it.fill(mapOf(it.id("username") to r[0], it.id("password") to r[1])) }
                Answer()
            }
            SystemServices.register("autofill.code") { r ->
                current?.let { it.fill(mapOf(it.id("code") to r[0])) }
                Answer()
            }
            SystemServices.register("autofill.finish") { current?.finish(); Answer() }
            // "1" while the user has picked this app to fill, "0" when another one, "" where there's no autofill
            SystemServices.register("autofill.isOn") {
                val manager = SystemServices.context.getSystemService(AutofillManager::class.java)
                Answer(if (manager?.isAutofillSupported != true) "" else if (manager.hasEnabledAutofillServices()) "1" else "0")
            }
            SystemServices.register("autofill.settings") {
                val context = SystemServices.context
                val intent = Intent(android.provider.Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE, android.net.Uri.parse("package:${context.packageName}"))
                Answer(if (runCatching { Activities.current?.startActivity(intent) }.getOrNull() != null) "1" else "0")
            }
        }
    }
}

/** The fields of a sign-in screen, found by what the app or page says of them, else by their kind and names. */
internal class SignInForm private constructor(val app: String) {
    var host: String? = null
    var username: AutofillId? = null
    var password: AutofillId? = null
    var code: AutofillId? = null
    var usernameText: String? = null
    var passwordText: String? = null
    private var newPassword = false

    val asksForSomething get() = (password != null && !newPassword) || code != null || username != null
    val fillable get() = listOfNotNull(username, password, code.takeIf { password == null })

    fun label(context: android.content.Context): String =
        runCatching { context.packageManager.run { getApplicationLabel(getApplicationInfo(app, 0)).toString() } }.getOrDefault(app)

    fun bundle(context: android.content.Context) = Bundle().apply {
        putString("host", host)
        putString("label", label(context))
        putParcelable("username", username)
        putParcelable("password", password)
        putParcelable("code", code)
    }

    private class Field(val node: AssistStructure.ViewNode, val id: AutofillId) {
        private val attributes = node.htmlInfo?.attributes.orEmpty().associate { it.first.lowercase() to it.second.lowercase() }
        val hints = node.autofillHints.orEmpty().map { it.lowercase() } + attributes["autocomplete"].orEmpty().split(" ").filter { it.isNotEmpty() }
        private val type = attributes["type"]
        private val names = listOfNotNull(attributes["name"], attributes["id"], node.idEntry?.lowercase(), node.hint?.lowercase())
        private val variation = node.inputType and InputType.TYPE_MASK_VARIATION
        private val inputClass = node.inputType and InputType.TYPE_MASK_CLASS

        fun hinted(vararg words: String) = hints.any { it in words }
        fun named(vararg words: String) = names.any { name -> words.any { it in name } }

        val isNewPassword = hinted("newpassword", "new-password")
        val isPassword = isNewPassword || hinted("password", "current-password") || type == "password" ||
            (type == null && inputClass == InputType.TYPE_CLASS_TEXT && variation in PASSWORDS) ||
            (type == null && inputClass == InputType.TYPE_CLASS_NUMBER && variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD)
        val isCode = hinted("smsotpcode", "one-time-code", "2fappotpcode") || (!isPassword && named("otp", "one-time", "2fa", "verification_code"))
        val isUsername = !isPassword && !isCode &&
            (hinted("username", "emailaddress", "email", "phone", "phonenumber", "tel") || type == "email" || named("username", "user_name", "login", "email"))
        val isText = !isPassword && (type == null && inputClass == InputType.TYPE_CLASS_TEXT || type in listOf("text", "email", "tel"))
    }

    companion object {
        private val PASSWORDS = setOf(
            InputType.TYPE_TEXT_VARIATION_PASSWORD, InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD, InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD)

        fun read(structure: AssistStructure): SignInForm {
            val form = SignInForm(structure.activityComponent.packageName)
            val fields = ArrayList<Field>()
            val sites = LinkedHashSet<String>()
            fun visit(node: AssistStructure.ViewNode) {
                node.webDomain?.takeIf { it.isNotEmpty() }?.let { sites += it }
                val id = node.autofillId
                val takesText = node.autofillType == View.AUTOFILL_TYPE_TEXT || node.htmlInfo?.tag.equals("input", ignoreCase = true)
                if (id != null && takesText && node.visibility == View.VISIBLE) fields += Field(node, id)
                for (index in 0 until node.childCount) visit(node.getChildAt(index))
            }
            for (index in 0 until structure.windowNodeCount) visit(structure.getWindowNodeAt(index).rootViewNode)
            // A page made of several sites' frames: which one asks isn't certain, so none is named.
            form.host = sites.singleOrNull()
            val password = fields.firstOrNull { it.isPassword && !it.isNewPassword } ?: fields.firstOrNull { it.isPassword }
            val username = fields.firstOrNull { it.isUsername } ?: password?.let { fields.take(fields.indexOf(it)).lastOrNull { field -> field.isText && !field.isCode } }
            form.password = password?.id
            form.newPassword = password?.isNewPassword == true
            form.username = username?.id
            form.code = fields.firstOrNull { it.isCode }?.id
            form.usernameText = username?.node?.text()
            form.passwordText = password?.node?.text()
            return form
        }

        private fun AssistStructure.ViewNode.text(): String? = autofillValue?.takeIf { it.isText }?.textValue?.toString()
    }
}
