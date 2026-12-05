package com.guardnest.kid

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebView

/**
 * Full-screen "website blocked" page shown when the child's browser reaches an
 * unsafe site. It renders a styled HTML page ([assets/blocked.html]) in a
 * WebView — a real designed page rather than a floating overlay — with a
 * "Go back" button. The accessibility service has already sent the browser back
 * off the unsafe page before launching this, so closing this returns the child
 * to the previous, safe page.
 */
class BlockActivity : Activity() {

    private lateinit var web: WebView

    @SuppressLint("SetJavaScriptEnabled", "AddJavascriptInterface")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        web = WebView(this).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = false
            isVerticalScrollBarEnabled = false
            addJavascriptInterface(Bridge(), "Android")
        }
        setContentView(
            web,
            ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        showReason(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        showReason(intent)
    }

    private fun showReason(intent: Intent) {
        val params = listOf(
            "site" to EXTRA_HOST, "msg" to EXTRA_MESSAGE,
            "title" to EXTRA_TITLE,
        ).mapNotNull { (parameter, extra) ->
            intent.getStringExtra(extra)?.takeIf { it.isNotEmpty() }?.let { "$parameter=${Uri.encode(it)}" }
        }
        val query = if (params.isEmpty()) "" else "?" + params.joinToString("&")
        web.loadUrl("file:///android_asset/blocked.html$query")
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        finish()
    }

    private inner class Bridge {
        @JavascriptInterface
        fun goBack() {
            runOnUiThread { finish() }
        }

        @JavascriptInterface
        fun goHome() {
            runOnUiThread {
                try {
                    startActivity(
                        Intent(Intent.ACTION_MAIN)
                            .addCategory(Intent.CATEGORY_HOME)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                } catch (_: Exception) {
                }
                finish()
            }
        }
    }

    companion object {
        const val EXTRA_HOST = "host"
        const val EXTRA_MESSAGE = "message"
        const val EXTRA_TITLE = "title"
        const val EXTRA_REASON = "reason"
    }
}
