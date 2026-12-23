package dev.v57.swiftui

import android.app.Activity
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal

/** The person in front of the device, asked for with its fingerprint, face, PIN, pattern or password. */
internal object DeviceLock {
    private val context get() = SystemServices.context
    private val keyguard get() = context.getSystemService(KeyguardManager::class.java)

    fun register() {
        // "biometrics", "code" (a screen lock without them) or "none".
        SystemServices.register("lock.kind") { Answer(kind()) }
        // Fields: listener, title, reason. Event: "1", or "0" and why ("cancelled" or the system's message).
        SystemServices.register("lock.authenticate") { r ->
            SystemServices.main.post { authenticate(r.int(0), r[1], r[2]) }
            Answer()
        }
    }

    private fun kind(): String = when {
        !keyguard.isDeviceSecure -> "none"
        Build.VERSION.SDK_INT >= 30 &&
            context.getSystemService(BiometricManager::class.java).canAuthenticate(Authenticators.BIOMETRIC_WEAK) == BiometricManager.BIOMETRIC_SUCCESS -> "biometrics"
        else -> "code"
    }

    private fun authenticate(listener: Int, title: String, reason: String) {
        val activity = Activities.current
        if (activity == null || !keyguard.isDeviceSecure) return SystemServices.emit(listener, "0", "unavailable")
        if (Build.VERSION.SDK_INT < 30) {
            // The prompt with both came with Android 11.
            @Suppress("DEPRECATION")
            val intent = keyguard.createConfirmDeviceCredentialIntent(title, reason)
            val started = intent != null && Activities.startForResult(intent) { result, _ ->
                if (result == Activity.RESULT_OK) SystemServices.emit(listener, "1") else SystemServices.emit(listener, "0", "cancelled")
            }
            if (!started) SystemServices.emit(listener, "0", "unavailable")
            return
        }
        val prompt = BiometricPrompt.Builder(activity).setTitle(title).setSubtitle(reason)
            .setAllowedAuthenticators(Authenticators.BIOMETRIC_WEAK or Authenticators.DEVICE_CREDENTIAL).build()
        prompt.authenticate(CancellationSignal(), activity.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = SystemServices.emit(listener, "1")
            override fun onAuthenticationError(code: Int, message: CharSequence) {
                val cancelled = code == BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED || code == BiometricPrompt.BIOMETRIC_ERROR_CANCELED
                SystemServices.emit(listener, "0", if (cancelled) "cancelled" else message.toString())
            }
        })
    }
}
