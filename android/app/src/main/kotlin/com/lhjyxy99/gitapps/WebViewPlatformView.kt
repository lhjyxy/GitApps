package com.lhjyxy99.gitapps

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.view.View
import android.webkit.CookieManager
import android.webkit.SslErrorHandler
import android.webkit.URLUtil
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Toast
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream

/**
 * 内置浏览器原生封装（离线无 webview 插件，自研平台视图）：
 * 系统 WebView 内核 + 导航/下载拦截逻辑，界面由 Flutter UI2 层绘制。
 * 作者防盗标识：lhjyxy99（雪鉴憬潜）。
 *
 * 安全口径（3.2.7 审查修复）：
 * - WebView 内只加载 http/https；file/content/intent/javascript/data/
 *   blob/view-source 等 scheme 一律拦截拒绝，不回传 Dart 交系统乱开；
 * - tel/mailto/sms/geo/market 等明确的外部 scheme 才回传 Dart 交系统；
 * - 下载拦截只接受 http/https，且传给 Dart 前校验文件名无路径穿越；
 * - allowFileAccess/allowContentAccess 关、混合内容禁止、第三方
 *   Cookie 关、SSL 错误默认取消（不放行）。
 */
class WebViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val url = params?.get("url") as? String ?: "about:blank"
        return WebViewPlatformView(context, messenger, viewId, url)
    }
}

@SuppressLint("SetJavaScriptEnabled")
class WebViewPlatformView(
    context: Context,
    messenger: BinaryMessenger,
    viewId: Int,
    initialUrl: String,
) : PlatformView {
    private val webView = WebView(context)
    private val channel = MethodChannel(
        messenger, "com.lhjyxy99.gitapps/webview/$viewId"
    )

    // 内核由系统 WebView 决定（鸿蒙 4.2 内核偏旧，应用内无法升级）；
    // UA 改报现代移动版 Chrome（去掉 wv 标记与旧版本号），
    // 避免 GitHub 等站点按旧内核下发无样式/降级页面。
    private val mobileUserAgent =
        "Mozilla/5.0 (Linux; Android ${android.os.Build.VERSION.RELEASE}; " +
            "${android.os.Build.MODEL}) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    private val desktopUserAgent =
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private val downloadExtensions = setOf(
        "apk", "aab", "zip", "tar", "gz", "xz", "7z", "rar",
        "json", "bin", "dmg", "exe", "msi", "deb", "rpm", "jar",
    )

    /** 允许交系统处理的外链 scheme（其余非 http/https 一律拒绝）。 */
    private val externalSchemes = setOf(
        "tel", "mailto", "sms", "smsto", "geo", "market",
    )

    init {
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            databaseEnabled = true
            // 手机版：宽视口按页面 viewport meta 排版，概览模式适配宽度。
            loadWithOverviewMode = true
            useWideViewPort = true
            layoutAlgorithm = WebSettings.LayoutAlgorithm.TEXT_AUTOSIZING
            builtInZoomControls = true
            displayZoomControls = false
            setSupportZoom(true)
            javaScriptCanOpenWindowsAutomatically = true
            setSupportMultipleWindows(false)
            mediaPlaybackRequiresUserGesture = false
            // 安全收紧：不读本地文件/content、禁止混合内容、安全浏览开。
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            allowFileAccessFromFileURLs = false
            @Suppress("DEPRECATION")
            allowUniversalAccessFromFileURLs = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            safeBrowsingEnabled = true
            userAgentString = mobileUserAgent
        }
        webView.setInitialScale(0)
        // 第一方 Cookie 开（GitHub 登录态需要），第三方 Cookie 关。
        CookieManager.getInstance().setAcceptCookie(true)
        CookieManager.getInstance().setAcceptThirdPartyCookies(webView, false)

        webView.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView, request: WebResourceRequest,
            ): Boolean {
                return intercept(request.url.toString())
            }

            @Deprecated("旧版回调")
            override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean {
                return intercept(url)
            }

            /**
             * 服务端重定向不走 shouldOverrideUrlLoading，这里兜底主框架：
             * 主文档若被重定向到非 http/https，直接返回空响应拦截，
             * 不让危险 scheme 落地。子资源（图片等 data:/blob:）不拦。
             */
            override fun shouldInterceptRequest(
                view: WebView, request: WebResourceRequest,
            ): WebResourceResponse? {
                if (request.isForMainFrame) {
                    val scheme = request.url.scheme?.lowercase()
                    if (scheme != "http" && scheme != "https" &&
                        request.url.toString() != "about:blank"
                    ) {
                        return WebResourceResponse(
                            "text/plain", "utf-8",
                            ByteArrayInputStream(ByteArray(0)),
                        )
                    }
                }
                return null
            }

            private fun intercept(url: String): Boolean {
                val uri = Uri.parse(url)
                val scheme = uri.scheme?.lowercase()
                if (scheme == "http" || scheme == "https") {
                    if (isDownloadUrl(uri)) {
                        forwardDownload(url, null, null)
                        return true
                    }
                    return false
                }
                if (scheme != null && scheme in externalSchemes) {
                    channel.invokeMethod("external", url)
                    return true
                }
                // file/content/intent/javascript/data/blob/view-source 等：
                // 拒绝并提示，绝不回传 Dart 交系统打开。
                channel.invokeMethod("blocked", url)
                Toast.makeText(
                    webView.context, "已拦截不安全的链接", Toast.LENGTH_SHORT,
                ).show()
                return true
            }

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                // 兜底：危险 scheme 万一已开始加载，立即停掉。
                val scheme = Uri.parse(url).scheme?.lowercase()
                if (scheme != "http" && scheme != "https" && url != "about:blank") {
                    view.stopLoading()
                }
                reportPage()
            }

            override fun onPageFinished(view: WebView, url: String) {
                reportPage()
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
                reportPage()
            }

            override fun onReceivedSslError(
                view: WebView, handler: SslErrorHandler,
                error: android.net.http.SslError,
            ) {
                // 证书错误一律取消，不放行（防中间人下发假页面/假包）。
                handler.cancel()
                Toast.makeText(
                    webView.context, "证书校验失败，已停止加载", Toast.LENGTH_SHORT,
                ).show()
            }
        }
        webView.webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                channel.invokeMethod("progress", newProgress)
                if (newProgress >= 100) reportPage()
            }

            override fun onReceivedTitle(view: WebView, title: String?) {
                reportPage()
            }
        }
        webView.setDownloadListener { url, _, contentDisposition, mimeType, _ ->
            forwardDownload(url, contentDisposition, mimeType)
        }

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "load" -> {
                    val url = call.arguments as? String ?: ""
                    result.success(loadChecked(url))
                }
                "back" -> {
                    if (webView.canGoBack()) webView.goBack()
                    result.success(webView.canGoBack())
                }
                "forward" -> {
                    if (webView.canGoForward()) webView.goForward()
                    result.success(webView.canGoForward())
                }
                "reload" -> {
                    webView.reload()
                    result.success(true)
                }
                "stop" -> {
                    webView.stopLoading()
                    result.success(true)
                }
                "setDesktopMode" -> {
                    // 电脑版/手机版真切换：换 UA + 宽视口，重新加载当前页。
                    val desktop = call.arguments as? Boolean ?: false
                    webView.settings.apply {
                        userAgentString =
                            if (desktop) desktopUserAgent else mobileUserAgent
                        loadWithOverviewMode = true
                        useWideViewPort = true
                    }
                    val current = webView.url
                    if (!current.isNullOrEmpty()) loadChecked(current)
                    result.success(desktop)
                }
                "find" -> {
                    // 页内查找：结果经 findResult 回报（当前/总数）。
                    val text = call.arguments as? String ?: ""
                    webView.setFindListener { active, total, _ ->
                        channel.invokeMethod(
                            "findResult",
                            mapOf("active" to active, "total" to total),
                        )
                    }
                    webView.findAllAsync(text)
                    result.success(true)
                }
                "findNext" -> {
                    webView.findNext(call.arguments as? Boolean ?: true)
                    result.success(true)
                }
                "clearFind" -> {
                    webView.clearMatches()
                    result.success(true)
                }
                "setTextZoom" -> {
                    val zoom = (call.arguments as? Number)?.toInt() ?: 100
                    webView.settings.textZoom = zoom.coerceIn(50, 300)
                    result.success(webView.settings.textZoom)
                }
                "setBlockImages" -> {
                    val block = call.arguments as? Boolean ?: false
                    webView.settings.blockNetworkImage = block
                    webView.reload()
                    result.success(block)
                }
                "clearCache" -> {
                    webView.clearCache(true)
                    result.success(true)
                }
                "clearCookies" -> {
                    CookieManager.getInstance().removeAllCookies(null)
                    CookieManager.getInstance().flush()
                    result.success(true)
                }
                "clearHistory" -> {
                    webView.clearHistory()
                    reportPage()
                    result.success(true)
                }
                "scrollTop" -> {
                    webView.scrollTo(0, 0)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        // 初始地址同样过白名单：下载链接走下载引擎，危险 scheme 不加载。
        val initialUri = Uri.parse(initialUrl)
        val initialScheme = initialUri.scheme?.lowercase()
        when {
            (initialScheme == "http" || initialScheme == "https") &&
                isDownloadUrl(initialUri) -> forwardDownload(initialUrl, null, null)
            initialScheme == "http" || initialScheme == "https" ->
                webView.loadUrl(initialUrl)
            initialUrl == "about:blank" -> webView.loadUrl(initialUrl)
            else -> {
                channel.invokeMethod("blocked", initialUrl)
                webView.loadUrl("about:blank")
            }
        }
    }

    /** Dart 侧 load 也过白名单：只加载 http/https，下载链接转下载引擎。 */
    private fun loadChecked(url: String): Boolean {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") {
            if (url == "about:blank") {
                webView.loadUrl(url)
                return true
            }
            channel.invokeMethod("blocked", url)
            Toast.makeText(
                webView.context, "已拦截不安全的链接", Toast.LENGTH_SHORT,
            ).show()
            return false
        }
        if (isDownloadUrl(uri)) {
            forwardDownload(url, null, null)
            return true
        }
        webView.loadUrl(url)
        return true
    }

    /**
     * 下载转发给 Dart 前净化：只接受 http/https；文件名（URL 末段解码后
     * 或 Content-Disposition 猜测名）含路径分隔符/穿越/控制字符时拒绝，
     * 防 Dart 侧拼路径时穿越下载目录。Dart 侧另有同口径净化。
     */
    private fun forwardDownload(
        url: String, contentDisposition: String?, mimeType: String?,
    ) {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") {
            channel.invokeMethod("blocked", url)
            Toast.makeText(
                webView.context, "已拦截不安全的下载链接", Toast.LENGTH_SHORT,
            ).show()
            return
        }
        val guessed = try {
            URLUtil.guessFileName(url, contentDisposition, mimeType)
        } catch (e: Exception) {
            ""
        }
        val lastSegment = uri.lastPathSegment ?: ""
        if (isUnsafeFileName(guessed) || isUnsafeFileName(lastSegment)) {
            channel.invokeMethod("blocked", url)
            Toast.makeText(
                webView.context, "下载文件名不安全，已拦截", Toast.LENGTH_SHORT,
            ).show()
            return
        }
        channel.invokeMethod("download", url)
    }

    private fun isUnsafeFileName(name: String): Boolean {
        if (name.isEmpty()) return false
        if (name == "." || name == "..") return true
        return name.any { it == '/' || it == '\\' || it.code < 0x20 || it.code == 0x7f }
    }

    private fun isDownloadUrl(uri: Uri): Boolean {
        val path = uri.path?.lowercase() ?: return false
        val ext = path.substringAfterLast('.', "")
        if (ext in downloadExtensions) return true
        val host = uri.host?.lowercase() ?: ""
        return host == "release-assets.githubusercontent.com" ||
            (host == "github.com" && path.contains("/releases/download/"))
    }

    private fun reportPage() {
        channel.invokeMethod(
            "page",
            mapOf(
                "url" to (webView.url ?: ""),
                "title" to (webView.title ?: ""),
                "canBack" to webView.canGoBack(),
                "canForward" to webView.canGoForward(),
            ),
        )
    }

    override fun getView(): View = webView

    override fun dispose() {
        channel.setMethodCallHandler(null)
        webView.stopLoading()
        webView.destroy()
    }
}
