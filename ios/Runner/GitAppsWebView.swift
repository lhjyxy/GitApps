// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 系统 WKWebView 平台视图，viewType com.lhjyxy99.gitapps/webview，
// 每实例 MethodChannel com.lhjyxy99.gitapps/webview/<id>，
// 方法名与 Dart lib/ui/browser.dart 对齐（只读核对 2026-12-25）：
// Dart->原生 load/evalJs/setDesktopMode/reload/forward/stop/find/
// clearFind/setTextZoom/setBlockImages/scrollTop/clearCache/
// clearCookies/clearHistory/back/findNext
// 原生->Dart progress/page/findResult/download/external
// 注：browser.dart 当前用 AndroidView，Dart 侧须切 UiKitView（同 viewType）。
import Flutter
import UIKit
import WebKit
import Foundation

final class GitAppsWebViewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(messenger: FlutterBinaryMessenger) {
        self.messenger = messenger
        super.init()
    }
    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64,
                arguments args: Any?) -> FlutterPlatformView {
        let params = args as? [String: Any] ?? [:]
        return GitAppsWebView(frame: frame, viewId: viewId,
                              url: params["url"] as? String ?? "",
                              mirrorSpecs: params["mirrorSpecs"] as? [String] ?? [],
                              messenger: messenger)
    }
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
        FlutterStandardMessageCodec.sharedInstance()
    }
}

final class GitAppsWebView: NSObject, FlutterPlatformView, WKNavigationDelegate,
                            WKUIDelegate {
    private let webView: WKWebView
    private let channel: FlutterMethodChannel
    private var progressObservation: NSKeyValueObservation?
    private let mirrorSpecs: [(host: String, prefix: String)]
    private var desktopMode = false
    private var textZoom = 100

    private static let downloadExtensions: Set<String> = [
        "ipa", "tipa", "zip", "tar", "gz", "xz", "7z",
    ]

    init(frame: CGRect, viewId: Int64, url: String,
         mirrorSpecs: [String], messenger: FlutterBinaryMessenger) {
        self.mirrorSpecs = mirrorSpecs.compactMap { encoded in
            let parts = encoded.split(separator: "|", maxSplits: 1,
                                      omittingEmptySubsequences: false)
            guard let host = parts.first, !host.isEmpty else { return nil }
            return (host: String(host).lowercased(),
                    prefix: parts.count > 1 ? String(parts[1]).lowercased() : "")
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: frame, configuration: config)
        channel = FlutterMethodChannel(
            name: "com.lhjyxy99.gitapps/webview/\(viewId)", binaryMessenger: messenger)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) {
            [weak self] _, change in
            let value = Int((change.newValue ?? 0) * 100)
            DispatchQueue.main.async {
                self?.channel.invokeMethod("progress", arguments: value)
            }
        }
        if let initial = URL(string: url) {
            webView.load(URLRequest(url: initial))
        }
    }

    func view() -> UIView { webView }

    deinit {
        progressObservation?.invalidate()
        channel.setMethodCallHandler(nil)
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "load":
            if let string = call.arguments as? String, let url = URL(string: string) {
                webView.load(URLRequest(url: url))
            }
            result(nil)
        case "evalJs":
            evalJs(script: call.arguments as? String ?? "", result: result)
        case "setDesktopMode":
            desktopMode = call.arguments as? Bool ?? false
            webView.customUserAgent = desktopMode
                ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                    + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
                : nil
            webView.reload()
            result(nil)
        case "reload": webView.reload(); result(nil)
        case "stop": webView.stopLoading(); result(nil)
        case "back":
            if webView.canGoBack { webView.goBack() }
            result(nil)
        case "forward":
            if webView.canGoForward { webView.goForward() }
            result(nil)
        case "find":
            find(text: call.arguments as? String ?? "", forward: true, result: result)
        case "findNext":
            find(text: lastFindText, forward: call.arguments as? Bool ?? true,
                 result: result)
        case "clearFind":
            lastFindText = ""
            channel.invokeMethod("findResult", arguments: ["active": 0, "total": 0])
            result(nil)
        case "setTextZoom":
            textZoom = (call.arguments as? NSNumber)?.intValue ?? 100
            let script = "document.documentElement.style.webkitTextSizeAdjust='\(textZoom)%'"
            webView.evaluateJavaScript(script) { _, _ in }
            result(textZoom)
        case "setBlockImages":
            setBlockImages(call.arguments as? Bool ?? false)
            result(nil)
        case "scrollTop":
            webView.evaluateJavaScript("window.scrollTo(0,0)") { _, _ in }
            result(nil)
        case "clearCache":
            WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                modifiedSince: .distantPast) { result(nil) }
        case "clearCookies":
            WKWebsiteDataStore.default().removeData(
                ofTypes: [WKWebsiteDataTypeCookies],
                modifiedSince: .distantPast) { result(nil) }
        case "clearHistory":
            // WKWebView 无清历史 API：清全部网站数据如实执行，
            // 不假装只清历史（Dart 文案需知悉）。
            WKWebsiteDataStore.default().removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast) { result(nil) }
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private var lastFindText = ""

    private func find(text: String, forward: Bool, result: @escaping FlutterResult) {
        guard !text.isEmpty else { result(nil); return }
        lastFindText = text
        if #available(iOS 16.0, *) {
            let config = WKFindConfiguration()
            config.backwards = !forward
            config.caseSensitive = false
            config.wraps = true
            webView.find(text, configuration: config) { [weak self] found in
                // WKFindResult 只给是否找到，不给计数：total 如实报
                // 1/0，不编造匹配总数。
                self?.channel.invokeMethod("findResult", arguments: [
                    "active": found.matchFound ? 1 : 0,
                    "total": found.matchFound ? 1 : 0,
                ])
                result(nil)
            }
        } else {
            // iOS 15 无 WKWebView.find：JS window.find 兜底，
            // 必回 findResult，不永久「查找中」。
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            let script = "window.find('\(escaped)', false, \(!forward), true)"
            webView.evaluateJavaScript(script) { [weak self] value, _ in
                let found = (value as? Bool) ?? false
                self?.channel.invokeMethod("findResult", arguments: [
                    "active": found ? 1 : 0,
                    "total": found ? 1 : 0,
                ])
                result(nil)
            }
        }
    }

    private func evalJs(script: String, result: @escaping FlutterResult) {
        // Dart 期望 JSON 编码字符串：把脚本包进函数取 return 值再
        // JSON.stringify，与安卓 evalJs 形状对齐。
        let wrapped = """
        (function(){ try { var v = (function(){ \(script) })(); \
        return JSON.stringify(v === undefined ? null : v); } \
        catch(e) { return JSON.stringify(null); } })()
        """
        // 脚本本身可能已是表达式/IIFE return 形态；先直评，失败再包裹。
        webView.evaluateJavaScript(script) { [weak self] value, error in
            if error == nil {
                result(Self.jsonString(value))
                return
            }
            self?.webView.evaluateJavaScript(wrapped) { wrappedValue, _ in
                result(Self.jsonString(wrappedValue))
            }
        }
    }

    private static func jsonString(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if value == nil || value is NSNull { return "null" }
        if let data = try? JSONSerialization.data(withJSONObject: value as Any),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "null"
    }

    private func setBlockImages(_ block: Bool) {
        let rules = block
            ? "[{\"trigger\":{\"url-filter\":\".*\",\"resource-type\":[\"image\"]},"
                + "\"action\":{\"type\":\"block\"}}]"
            : "[]"
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "gitapps-block-images",
            encodedContentRuleList: rules) { [weak self] list, _ in
            guard let self else { return }
            self.webView.configuration.userContentController
                .removeAllContentRuleLists()
            if let list {
                self.webView.configuration.userContentController.add(list)
            }
            self.webView.reload()
        }
    }

    // MARK: - WKNavigationDelegate

    // 凭据页原生预拦截：镜像域名下登录/会话/设置等路径在请求
    // 发出前改回 github.com 直连；POST 本体不重放，改开官方
    // GET 页。与 Dart Accelerator.credentialDirectUrl 同口径。
    private func credentialDirectURL(for request: URLRequest) -> URL? {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host != "github.com" else { return nil }
        let matched = mirrorSpecs.filter {
            host == $0.host || host == "www.\($0.host)"
        }
        guard !matched.isEmpty else { return nil }
        var candidates: [String] = [url.path]
        for spec in matched where !spec.prefix.isEmpty {
            let lower = url.path.lowercased()
            if lower == spec.prefix || lower.hasPrefix(spec.prefix + "/") {
                candidates.append(String(url.path.dropFirst(spec.prefix.count)))
            }
        }
        for candidate in candidates {
            let normalized = Self.normalizeWebPath(candidate)
            if let range = normalized.range(
                of: #"^/(?:https?:/+)?github\.com(/.*)?$"#,
                options: .regularExpression) {
                _ = range
                let suffix = normalized
                    .replacingOccurrences(
                        of: #"^/(?:https?:/+)?github\.com"#,
                        with: "", options: .regularExpression)
                candidates.append(suffix.isEmpty ? "/" : suffix)
            }
        }
        for candidate in candidates where Self.isCredentialWebPath(candidate) {
            var path = Self.normalizeWebPath(candidate)
            if (request.httpMethod ?? "GET").uppercased() == "POST" {
                if path == "/session" || path.hasPrefix("/session/")
                    || path == "/sessions" || path.hasPrefix("/sessions/") {
                    path = "/login"
                } else if path == "/logout" || path.hasPrefix("/logout/") {
                    path = "/"
                }
            }
            var components = URLComponents()
            components.scheme = "https"
            components.host = "github.com"
            components.path = path
            components.percentEncodedQuery = url.query
            components.percentEncodedFragment = url.fragment
            return components.url
        }
        return nil
    }

    private static func normalizeWebPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<3 {
            guard let decoded = path.removingPercentEncoding,
                  decoded != path else { break }
            path = decoded
        }
        path = path.lowercased().replacingOccurrences(of: "\\", with: "/")
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        var segments: [String] = []
        for segment in path.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." { continue }
            if segment == ".." {
                if !segments.isEmpty { segments.removeLast() }
                continue
            }
            segments.append(String(segment))
        }
        return "/" + segments.joined(separator: "/")
    }

    private static func isCredentialWebPath(_ raw: String) -> Bool {
        let path = normalizeWebPath(raw)
        let roots = ["/login", "/session", "/sessions", "/settings",
                     "/join", "/signup", "/password_reset",
                     "/account_recovery", "/logout", "/two-factor",
                     "/webauthn", "/u2f"]
        if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return true
        }
        return path.range(
            of: #"^/(orgs|organizations|enterprises)/[^/]+/settings(/|$)"#,
            options: .regularExpression) != nil
    }


    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow); return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme != "http" && scheme != "https" && scheme != "about" {
            channel.invokeMethod("external", arguments: url.absoluteString)
            decisionHandler(.cancel)
            return
        }
        if let direct = credentialDirectURL(for: navigationAction.request) {
            decisionHandler(.cancel)
            webView.load(URLRequest(url: direct))
            return
        }
        let ext = url.pathExtension.lowercased()
        if Self.downloadExtensions.contains(ext) {
            channel.invokeMethod("download", arguments: url.absoluteString)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType,
           let url = navigationResponse.response.url {
            channel.invokeMethod("download", arguments: url.absoluteString)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    /// WebContent 进程被系统杀（内存压力）：自恢复重载当前页，
    /// 不留白屏。
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView.url != nil {
            webView.reload()
        } else if let url = URL(string: "about:blank") {
            webView.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        reportPage()
        if textZoom != 100 {
            webView.evaluateJavaScript(
                "document.documentElement.style.webkitTextSizeAdjust='\(textZoom)%'") { _, _ in }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        reportPage()
    }

    private func reportPage() {
        channel.invokeMethod("page", arguments: [
            "url": webView.url?.absoluteString ?? "",
            "title": webView.title ?? "",
            "canBack": webView.canGoBack,
            "canForward": webView.canGoForward,
        ])
    }

    // MARK: - WKUIDelegate（新窗口链接同页打开，不丢）

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}
