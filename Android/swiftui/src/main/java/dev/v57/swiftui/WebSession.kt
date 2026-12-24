package dev.v57.swiftui

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Bitmap
import android.util.SparseArray
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient

/** The system's web view behind Swift's `AndroidWebPage`. Everything runs on the main thread. */
@SuppressLint("SetJavaScriptEnabled")
internal class WebSession private constructor(context: Context) {
    // Its menus and dialogs need the activity, which the node showing it puts in (PlatformViewNode).
    private val view = WebView(MutableContextWrapper(context))
    private val id = NativeViews.add(view)
    private var isLoading = false
    /** The view shows its own page about an error, whose title isn't the page's. */
    private var hasFailed = false
    /** The web view's own process never answered: some makers' systems stop it for apps not from the store. */
    private val silent = Runnable {
        Native.webEvent(id, FAILED, 0, "This device didn’t start the app’s web view. Its settings for apps that start on their own may be stopping it.")
    }

    init {
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            // A page's own zoom, by pinching and without the old buttons over it.
            builtInZoomControls = true
            displayZoomControls = false
            useWideViewPort = true
            loadWithOverviewMode = true
        }
        view.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val isLink = request.hasGesture() && !request.isRedirect
                return !Native.webDecide(id, request.url.toString(), request.isForMainFrame, isLink)
            }
            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                view.removeCallbacks(silent)
                isLoading = true
                hasFailed = false
                state()
            }
            override fun onPageFinished(view: WebView, url: String) { isLoading = false; state() }
            override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) = state()
            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                view.removeCallbacks(silent)
                if (!request.isForMainFrame) return
                hasFailed = true
                Native.webEvent(id, FAILED, 0, describe(error))
            }
        }
        view.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, progress: Int) = state()
            override fun onReceivedTitle(view: WebView, title: String?) = state()
            // A page's messages to the app come as prompts: unlike a JavaScript interface, which every frame gets, a
            // prompt says which address it's from.
            override fun onJsPrompt(
                view: WebView, url: String?, message: String?, defaultValue: String?, result: android.webkit.JsPromptResult,
            ): Boolean {
                if (message != BRIDGE) return super.onJsPrompt(view, url, message, defaultValue, result)
                result.confirm("")
                Native.webEvent(id, MESSAGE, 0, "${url.orEmpty()}\n${defaultValue.orEmpty()}")
                return true
            }
        }
    }

    /** The view's own words are Chromium's names ("net::ERR_CONNECTION_REFUSED"). */
    private fun describe(error: WebResourceError): String = when (error.errorCode) {
        WebViewClient.ERROR_HOST_LOOKUP -> "A server with this name can’t be found."
        WebViewClient.ERROR_CONNECT -> "Couldn’t connect to the server."
        WebViewClient.ERROR_TIMEOUT -> "The server didn’t answer in time."
        WebViewClient.ERROR_FAILED_SSL_HANDSHAKE -> "A secure connection to the server couldn’t be made."
        WebViewClient.ERROR_REDIRECT_LOOP -> "The page sends back to itself without end."
        else -> error.description.toString().removePrefix("net::")
    }

    /** Address and title on a line each; loading, back and forward as bits over the progress (0...100). */
    private fun state() {
        if (view.progress > 10) view.removeCallbacks(silent)
        val url = view.url.orEmpty()
        // Without a title the view gives the address.
        val title = view.title.orEmpty().takeIf { !hasFailed && it != url && !url.removeSuffix("/").endsWith("//$it") }.orEmpty().replace('\n', ' ')
        val bits = (if (isLoading) 1 else 0) or (if (view.canGoBack()) 2 else 0) or (if (view.canGoForward()) 4 else 0)
        Native.webEvent(id, STATE, view.progress or (bits shl 8), "$url\n$title")
    }

    private fun release() {
        (view.parent as? ViewGroup)?.removeView(view)
        view.removeCallbacks(silent)
        view.stopLoading()
        view.destroy()
        NativeViews.remove(id)
        sessions.remove(id)
    }

    companion object {
        private const val STATE = 1
        private const val FAILED = 2
        private const val RESULT = 3
        private const val MESSAGE = 4
        private const val BRIDGE = "dev.v57.bridge"

        private val sessions = SparseArray<WebSession>()

        @JvmStatic fun create(): Int = WebSession(SecretStore.context).let { sessions.put(it.id, it); it.id }

        /** An address, or HTML with the address its links are relative to. */
        @JvmStatic fun load(id: Int, address: String, html: String?) {
            val session = sessions[id] ?: return
            val view = session.view
            // Only a first page waits for the process.
            if (view.url == null) { view.removeCallbacks(session.silent); view.postDelayed(session.silent, 10_000) }
            if (html == null) view.loadUrl(address)
            else view.loadDataWithBaseURL(address.ifEmpty { null }, html, "text/html", "utf-8", address.ifEmpty { null })
        }

        @JvmStatic fun command(id: Int, command: Int) {
            val session = sessions[id] ?: return
            when (command) {
                1 -> session.view.reload()
                2 -> { session.view.stopLoading(); session.isLoading = false; session.state() }
                3 -> session.view.goBack()
                4 -> session.view.goForward()
                5 -> session.release()
            }
        }

        /** The script's value comes back as JSON, under `request`. */
        @JvmStatic fun evaluate(id: Int, request: Int, script: String) {
            val view = sessions[id]?.view ?: return Native.webEvent(id, RESULT, request, "null")
            view.evaluateJavascript(script) { Native.webEvent(id, RESULT, request, it ?: "null") }
        }
    }
}
