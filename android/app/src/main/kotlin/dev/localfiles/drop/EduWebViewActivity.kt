package dev.localfiles.drop

import android.app.Activity
import android.content.Intent
import android.graphics.Color
import android.os.Bundle
import android.view.Gravity
import android.view.ViewGroup
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import org.json.JSONTokener

/// 教务网站内置 WebView：用户亲自登录/扫码后，点「抓取当前页」在同源会话内
/// 执行只读 DOM 提取脚本并把识别到的课表/考试/成绩 JSON 回传给 Flutter。
class EduWebViewActivity : Activity() {
    private lateinit var webView: WebView
    private var capturing = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.WHITE)
        }
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(8), dp(8), dp(8))
        }
        val hint = TextView(this).apply {
            text = "请先登录并打开课表 / 考试 / 成绩页面"
            textSize = 13f
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f)
        }
        val capture = Button(this).apply {
            text = "抓取当前页"
            setOnClickListener { capturePage() }
        }
        val close = Button(this).apply {
            text = "关闭"
            setOnClickListener { finish() }
        }
        bar.addView(hint)
        bar.addView(capture)
        bar.addView(close)
        webView = WebView(this)
        webView.settings.javaScriptEnabled = true
        webView.settings.domStorageEnabled = true
        webView.settings.databaseEnabled = true
        webView.settings.allowFileAccess = true
        webView.settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
        webView.webViewClient = WebViewClient()
        root.addView(bar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        root.addView(webView, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
        setContentView(root)
        val url = intent.getStringExtra("url") ?: "https://jwglxt.haut.edu.cn"
        webView.loadUrl(url)
    }

    private fun capturePage() {
        if (capturing) return
        capturing = true
        val script = intent.getStringExtra("script") ?: ""
        if (script.isEmpty()) {
            capturing = false
            Toast.makeText(this, "缺少抓取脚本", Toast.LENGTH_SHORT).show()
            return
        }
        webView.evaluateJavascript(script) { raw ->
            capturing = false
            val decoded = decodeJsString(raw)
            if (decoded == null || decoded.isEmpty() || isNoData(decoded)) {
                Toast.makeText(this, "未抓到表格：请先打开课表/考试/成绩页面并等它加载完", Toast.LENGTH_LONG).show()
            } else {
                val data = Intent().putExtra("json", decoded)
                setResult(RESULT_OK, data)
                finish()
            }
        }
    }

    private fun isNoData(text: String): Boolean {
        return try {
            val obj = JSONObject(text)
            obj.has("error")
        } catch (_: Throwable) {
            false
        }
    }

    private fun decodeJsString(raw: String?): String? {
        if (raw == null || raw == "null") return null
        return try {
            when (val value = JSONTokener(raw).nextValue()) {
                is String -> value
                is JSONObject -> value.toString()
                else -> null
            }
        } catch (_: Throwable) {
            null
        }
    }
}
