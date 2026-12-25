// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// iOS 特殊功能原生实现：ASWebAuthenticationSession、VisionKit 扫码、
// 语音识别、后台 URLSession 下载、BGTaskScheduler、Secure Enclave、
// MetricKit、数据保护。做不到返回结构化错误，不做假入口。
import Flutter
import UIKit
import Foundation
import AuthenticationServices
import AVFoundation
import Speech
import BackgroundTasks
import CryptoKit
import OSLog
import UserNotifications
#if canImport(VisionKit)
import VisionKit
#endif
#if canImport(MetricKit)
import MetricKit
#endif

final class GitAppsSystemFeatures: NSObject {
    static let shared = GitAppsSystemFeatures()
    private let logger = Logger(subsystem: "com.lhjyxy99.gitapps", category: "system")
    private var webAuthSession: ASWebAuthenticationSession?
    // 类型擦除：ScannerDelegate 仅 iOS 16+ 可用，存储属性不能标 @available
    private var scannerDelegate: NSObject?
    private var speechEngine: AVAudioEngine?
    private var speechTask: SFSpeechRecognitionTask?
    private var bgSession: URLSession?
    private var bgDownloads: [Int: (dest: URL, result: FlutterResult)] = [:]
    private var metricSummary: [String: Any] = [:]

    private override init() { super.init() }

    func handle(_ call: FlutterMethodCall, args: [String: Any],
                result: @escaping FlutterResult) -> Bool {
        switch call.method {
        case "startWebAuth":
            startWebAuth(args: args, result: result)
        case "scanCode":
            scanCode(result: result)
        case "speechRecognize":
            speechRecognize(args: args, result: result)
        case "startBackgroundDownload":
            startBackgroundDownload(args: args, result: result)
        case "scheduleBackgroundRefresh":
            result(scheduleBackgroundRefresh(
                enabled: args["enabled"] as? Bool ?? true))
        case "secureEnclaveInfo":
            result(secureEnclaveInfo())
        case "secureEnclaveSign":
            result(secureEnclaveSign(data: args["data"] as? String ?? ""))
        case "metricKitSummary":
            result(metricSummary)
        case "setFileProtection":
            result(setFileProtection(path: args["path"] as? String ?? "",
                                     level: args["level"] as? String ?? "complete"))
        case "translationAvailable":
            // Translation 框架仅 SwiftUI translationTask 形态（iOS 17.4+），
            // Flutter 宿主无 SwiftUI 层时不假装可用；顺延见报告。
            result(["available": false, "code": "needs_swiftui_host",
                    "error": "系统翻译需 SwiftUI 宿主层，当前未接入"])
        default:
            return false
        }
        return true
    }

    // MARK: - ASWebAuthenticationSession（GitHub OAuth）

    private func startWebAuth(args: [String: Any], result: @escaping FlutterResult) {
        guard let urlString = args["url"] as? String, let url = URL(string: urlString),
              let scheme = args["callbackScheme"] as? String, !scheme.isEmpty else {
            result(["ok": false, "code": "invalid_argument", "error": "url/callbackScheme 缺失"])
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let session = ASWebAuthenticationSession(
                url: url, callbackURLScheme: scheme) { callbackURL, error in
                if let callbackURL {
                    result(["ok": true, "url": callbackURL.absoluteString])
                } else {
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    result(["ok": false,
                            "code": cancelled ? "cancelled" : "web_auth_failed",
                            "error": error?.localizedDescription ?? "登录未完成"])
                }
                self.webAuthSession = nil
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession =
                args["ephemeral"] as? Bool ?? false
            self.webAuthSession = session
            if !session.start() {
                result(["ok": false, "code": "web_auth_failed", "error": "无法启动登录会话"])
                self.webAuthSession = nil
            }
        }
    }

    // MARK: - VisionKit 扫码（iOS 16+）

    private func scanCode(result: @escaping FlutterResult) {
        #if canImport(VisionKit)
        // isSupported/isAvailable 为 MainActor 隔离，必须主线程检查。
        DispatchQueue.main.async { [weak self] in
            guard #available(iOS 16.0, *),
                  DataScannerViewController.isSupported,
                  DataScannerViewController.isAvailable else {
                result(["ok": false, "code": "unsupported_os",
                        "error": "扫码需要 iOS 16+ 且设备支持"])
                return
            }
            guard let self, let vc = GitAppsPlatformChannel.shared.topViewController() else {
                result(["ok": false, "code": "no_presenter", "error": "无可用界面"])
                return
            }
            let scanner = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.qr])],
                qualityLevel: .balanced, recognizesMultipleItems: false,
                isHighFrameRateTrackingEnabled: false,
                isPinchToZoomEnabled: true, isGuidanceEnabled: true,
                isHighlightingEnabled: true)
            let delegate = ScannerDelegate { [weak scanner] value in
                scanner?.dismiss(animated: true)
                if let value {
                    result(["ok": true, "value": value])
                } else {
                    result(["ok": false, "code": "cancelled", "error": "已取消扫码"])
                }
            }
            self.scannerDelegate = delegate
            scanner.delegate = delegate
            vc.present(scanner, animated: true) {
                try? scanner.startScanning()
            }
        }
        #else
        result(["ok": false, "code": "unsupported_os", "error": "当前系统不支持扫码"])
        #endif
    }

    // MARK: - 语音识别（一次识别，超时/最终结果返回）

    private func speechRecognize(args: [String: Any], result: @escaping FlutterResult) {
        let localeId = args["locale"] as? String ?? "zh-CN"
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else {
                DispatchQueue.main.async {
                    result(["ok": false, "code": "permission_denied",
                            "error": "语音识别未授权"])
                }
                return
            }
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                guard granted else {
                    DispatchQueue.main.async {
                        result(["ok": false, "code": "permission_denied",
                                "error": "麦克风未授权"])
                    }
                    return
                }
                DispatchQueue.main.async { self?.beginSpeech(localeId: localeId, result: result) }
            }
        }
    }

    private func beginSpeech(localeId: String, result: @escaping FlutterResult) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: localeId)),
              recognizer.isAvailable else {
            result(["ok": false, "code": "unavailable", "error": "语音识别服务不可用"])
            return
        }
        // 先配音频会话再取 format 装 tap：顺序反了在部分机型
        // format 为 0 采样率，installTap 抛 NSException 闪退。
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement,
                                    options: .duckOthers)
            try session.setActive(true,
                                  options: .notifyOthersOnDeactivation)
        } catch {
            result(["ok": false, "code": "audio_failed",
                    "error": error.localizedDescription])
            return
        }
        let engine = AVAudioEngine()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        if #available(iOS 16.0, *) { request.addsPunctuation = true }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            result(["ok": false, "code": "audio_failed",
                    "error": "麦克风音频格式不可用"])
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        var finished = false
        let finish: ([String: Any]) -> Void = { [weak self] payload in
            guard !finished else { return }
            finished = true
            engine.stop()
            input.removeTap(onBus: 0)
            self?.speechTask?.cancel()
            self?.speechEngine = nil
            self?.speechTask = nil
            result(payload)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            finish(["ok": false, "code": "audio_failed",
                    "error": error.localizedDescription])
            return
        }
        speechEngine = engine
        speechTask = recognizer.recognitionTask(with: request) { recognition, error in
            if let recognition, recognition.isFinal {
                finish(["ok": true, "text": recognition.bestTranscription.formattedString])
            } else if let error {
                finish(["ok": false, "code": "speech_failed",
                        "error": error.localizedDescription])
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            finish(["ok": false, "code": "timeout", "error": "语音识别超时"])
        }
    }

    // MARK: - 后台 URLSession 下载

    private func backgroundSession() -> URLSession {
        if let bgSession { return bgSession }
        let config = URLSessionConfiguration.background(
            withIdentifier: "com.lhjyxy99.gitapps.background-download")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        let session = URLSession(configuration: config, delegate: self,
                                 delegateQueue: nil)
        bgSession = session
        return session
    }

    private func startBackgroundDownload(args: [String: Any],
                                         result: @escaping FlutterResult) {
        guard let urlString = args["url"] as? String, let url = URL(string: urlString),
              let destPath = args["destPath"] as? String, !destPath.isEmpty else {
            result(["ok": false, "code": "invalid_argument", "error": "url/destPath 缺失"])
            return
        }
        let task = backgroundSession().downloadTask(with: url)
        bgDownloads[task.taskIdentifier] = (URL(fileURLWithPath: destPath), result)
        task.resume()
        // 结果在下载完成/失败时回调；Dart 侧 await 即等完成。
    }

    // MARK: - BGTaskScheduler

    static func registerBackgroundTasks() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.lhjyxy99.gitapps.refresh",
            using: nil) { task in
            // 后台只做轻量到期检查标记，真正检查在前台/Dart 完成，
            // 不在后台假装已续签。
            GitAppsShared.defaults.set(Date().timeIntervalSince1970,
                                       forKey: "gitapps.lastBackgroundRefresh")
            GitAppsSystemFeatures.shared.scheduleBackgroundRefresh()
            task.setTaskCompleted(success: true)
        }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.lhjyxy99.gitapps.expiry-check",
            using: nil) { task in
            // 任务体只读 App Groups 快照判断到期并发本地通知，
            // 不唤醒 Dart、不假装已续签；完事续排下一次。
            GitAppsShared.defaults.set(Date().timeIntervalSince1970,
                                       forKey: "gitapps.lastExpiryCheck")
            GitAppsSystemFeatures.shared.checkExpiryFromSnapshot()
            GitAppsSystemFeatures.shared.scheduleBackgroundRefresh()
            task.setTaskCompleted(success: true)
        }
    }

    @discardableResult
    func scheduleBackgroundRefresh(enabled: Bool = true) -> Bool {
        guard enabled else {
            BGTaskScheduler.shared.cancel(
                taskRequestWithIdentifier: "com.lhjyxy99.gitapps.refresh")
            BGTaskScheduler.shared.cancel(
                taskRequestWithIdentifier: "com.lhjyxy99.gitapps.expiry-check")
            return true
        }
        let request = BGAppRefreshTaskRequest(
            identifier: "com.lhjyxy99.gitapps.refresh")
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        let expiry = BGAppRefreshTaskRequest(
            identifier: "com.lhjyxy99.gitapps.expiry-check")
        expiry.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
            try BGTaskScheduler.shared.submit(expiry)
            return true
        } catch {
            logger.error("BGTask submit failed: \(error.localizedDescription)")
            return false
        }
    }

    /// 后台到期检查：读小组件快照（最近到期应用），48 小时内
    /// 到期发本地通知（带「打开续签」action），已过期也提醒。
    func checkExpiryFromSnapshot() {
        let snapshot = GitAppsWidgetSnapshot.load()
        guard let expiryEpoch = snapshot.expiryDateEpoch,
              let name = snapshot.expiryAppName, !name.isEmpty else { return }
        let expiry = Date(timeIntervalSince1970: expiryEpoch)
        let remain = expiry.timeIntervalSinceNow
        guard remain < 48 * 3600 else { return }
        let content = UNMutableNotificationContent()
        content.title = "签名快到期"
        content.body = remain <= 0
            ? "\(name) 的签名已到期，打开 GitApps 一键续签"
            : "\(name) 的签名快到期，打开 GitApps 一键续签"
        content.sound = .default
        content.categoryIdentifier = "gitapps.expiry"
        content.userInfo = ["url": "gitapps://renew"]
        let request = UNNotificationRequest(
            identifier: "expiry-background-\(Int(expiryEpoch))",
            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    // MARK: - Secure Enclave

    private func secureEnclaveInfo() -> [String: Any] {
        ["available": SecureEnclave.isAvailable]
    }

    /// 在 Secure Enclave 生成/复用 P-256 密钥对给定字符串签名，
    /// 返回 base64 签名+公钥。私钥不出 Enclave。
    private func secureEnclaveSign(data: String) -> [String: Any] {
        guard SecureEnclave.isAvailable else {
            return ["ok": false, "code": "unavailable",
                    "error": "此设备无 Secure Enclave"]
        }
        do {
            let key: SecureEnclave.P256.Signing.PrivateKey
            if let stored = KeychainHelper.read(key: "seclave.key"),
               let raw = Data(base64Encoded: stored) {
                key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: raw)
            } else {
                key = try SecureEnclave.P256.Signing.PrivateKey()
                _ = KeychainHelper.save(
                    key: "seclave.key",
                    value: key.dataRepresentation.base64EncodedString(),
                    synchronizable: false)
            }
            let signature = try key.signature(for: Data(data.utf8))
            return ["ok": true,
                    "signature": signature.derRepresentation.base64EncodedString(),
                    "publicKey": key.publicKey.derRepresentation.base64EncodedString()]
        } catch {
            return ["ok": false, "code": "seclave_failed",
                    "error": error.localizedDescription]
        }
    }

    // MARK: - MetricKit / 数据保护

    func startMetricKit() {
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
    }

    private func setFileProtection(path: String, level: String) -> Bool {
        let protection: FileProtectionType = level == "complete"
            ? .complete : .completeUntilFirstUserAuthentication
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: protection], ofItemAtPath: path)
            return true
        } catch { return false }
    }
}

extension GitAppsSystemFeatures: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        GitAppsPlatformChannel.shared.topViewController()?.view.window
            ?? ASPresentationAnchor()
    }
}

extension GitAppsSystemFeatures: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let entry = bgDownloads.removeValue(forKey: downloadTask.taskIdentifier)
        else { return }
        do {
            try FileManager.default.createDirectory(
                at: entry.dest.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: entry.dest)
            try FileManager.default.moveItem(at: location, to: entry.dest)
            DispatchQueue.main.async {
                entry.result(["ok": true, "path": entry.dest.path])
            }
        } catch {
            DispatchQueue.main.async {
                entry.result(["ok": false, "code": "download_failed",
                              "error": error.localizedDescription])
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let error,
              let entry = bgDownloads.removeValue(forKey: task.taskIdentifier)
        else { return }
        DispatchQueue.main.async {
            entry.result(["ok": false, "code": "download_failed",
                          "error": error.localizedDescription])
        }
    }
}

#if canImport(MetricKit)
extension GitAppsSystemFeatures: MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXMetricPayload]) {
        metricSummary = ["payloadCount": payloads.count,
                         "receivedAtEpoch": Date().timeIntervalSince1970]
        logger.info("MetricKit payloads: \(payloads.count)")
    }
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        metricSummary["diagnosticCount"] = payloads.count
    }
}
#endif

#if canImport(VisionKit)
@available(iOS 16.0, *)
final class ScannerDelegate: NSObject, DataScannerViewControllerDelegate {
    private let completion: (String?) -> Void
    private var finished = false
    init(completion: @escaping (String?) -> Void) { self.completion = completion }
    private func finish(_ value: String?) {
        guard !finished else { return }
        finished = true
        completion(value)
    }
    func dataScanner(_ dataScanner: DataScannerViewController,
                     didTapOn item: RecognizedItem) {
        if case .barcode(let barcode) = item {
            finish(barcode.payloadStringValue)
        }
    }
    func dataScanner(_ dataScanner: DataScannerViewController,
                     didAdd addedItems: [RecognizedItem],
                     allItems: [RecognizedItem]) {
        for item in addedItems {
            if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                finish(value)
                return
            }
        }
    }
}
#endif

// 系统特性方法账本（Dart 对接，作者 lhjyxy99）：
// startWebAuth{url,callbackScheme,ephemeral?}->{ok,url?,code?,error?}
// scanCode->{ok,value?,code?,error?}（iOS16+ VisionKit）
// speechRecognize{locale?}->{ok,text?,code?,error?}
// startBackgroundDownload{url,destPath}->{ok,path?,code?,error?}（完成才回调）
// scheduleBackgroundRefresh->Bool
// secureEnclaveInfo->{available} secureEnclaveSign{data}->{ok,signature,publicKey}
// metricKitSummary->Map setFileProtection{path,level}->Bool
// translationAvailable->{available:false,code:needs_swiftui_host}（顺延）
