// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// MethodChannel com.lhjyxy99.gitapps/platform 原生实现。
// 与 Dart lib/engine/platform.dart 既有方法名/返回形状对齐；
// iOS 新增方法在文件尾部账本注释列明，供 Dart 侧对接。
// 原则：做不到返回 false / 结构化错误，绝不假成功；剪贴板不主动读。
import Flutter
import UIKit
import Foundation
import Security
import UserNotifications
import LocalAuthentication
import QuickLook
import CoreSpotlight
import UniformTypeIdentifiers
import Network
import OSLog
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

final class GitAppsPlatformChannel: NSObject {
    static let shared = GitAppsPlatformChannel()
    static let channelName = "com.lhjyxy99.gitapps/platform"
    let logger = Logger(subsystem: "com.lhjyxy99.gitapps", category: "platform")

    private var channel: FlutterMethodChannel?
    private var pendingInitialUrl: String?
    private var pickerDelegate: DocumentPickerDelegate?
    private var previewDataSource: PreviewDataSource?
    private var pathMonitor: NWPathMonitor?
    private var lastNetworkStatus: [String: Any] = [:]
    private var currentActivity: NSUserActivity?

    private override init() { super.init() }

    func register(messenger: FlutterBinaryMessenger) {
        let ch = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
        channel = ch
        ch.setMethodCallHandler { [weak self] call, result in
            self?.handle(call, result: result)
        }
        startObservers()
    }

    // MARK: - 入站链接/文件（gitapps://、.ipa/.tipa 打开、分享扩展、Handoff）

    func handleIncoming(urlString: String, isInitial: Bool) {
        if isInitial || channel == nil {
            pendingInitialUrl = urlString
        }
        DispatchQueue.main.async { [weak self] in
            self?.channel?.invokeMethod("incomingUrl", arguments: urlString)
        }
    }

    /// 外部文件（安全作用域）复制进 Documents/Incoming 再交给 Dart，
    /// 避免作用域失效后 Dart 读不到。复制失败如实丢弃并记日志。
    func handleIncomingFile(_ url: URL, isInitial: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let dir = documentsDir.appendingPathComponent("Incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            handleIncoming(urlString: dest.absoluteString, isInitial: isInitial)
        } catch {
            logger.error("incoming file copy failed: \(error.localizedDescription)")
        }
    }

    // MARK: - 目录

    var documentsDir: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
    var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documentsDir
        let dir = base.appendingPathComponent("GitApps", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        return dir
    }
    var downloadDir: URL {
        let dir = documentsDir.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 分发

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "supportDir": result(supportDir.path)
        case "downloadDir": result(downloadDir.path)
        case "initialUrl":
            let url = pendingInitialUrl
            pendingInitialUrl = nil
            result(url)
        case "openUrl", "openScheme":
            openExternal(args["url"] as? String ?? args["scheme"] as? String ?? "", result: result)
        case "openUrlChooser":
            // iOS 无系统浏览器选择器：打开默认浏览器，如实返回系统结果。
            openExternal(args["url"] as? String ?? "", result: result)
        case "canOpenScheme":
            let scheme = args["scheme"] as? String ?? ""
            DispatchQueue.main.async { [weak self] in
                result(self?.canOpen(scheme) ?? false)
            }
        case "shareText":
            share(items: [args["text"] as? String ?? ""], result: result)
        case "shareFile":
            shareFile(path: args["path"] as? String ?? "", airDropOnly: false, result: result)
        case "shareFileViaAirDrop":
            shareFile(path: args["path"] as? String ?? "", airDropOnly: true, result: result)
        case "openFile":
            openFile(path: args["path"] as? String ?? "",
                     preview: args["preview"] as? Bool ?? false, result: result)
        case "saveToFiles":
            saveToFiles(path: args["path"] as? String ?? "", result: result)
        case "ipaPackageInfo":
            // Dart 侧有 zip/Info.plist 解析兜底；原生不冒充解析成功。
            result(nil)
        case "exportBackup":
            exportBackup(fileName: args["fileName"] as? String ?? "gitapps-backup.json",
                         content: args["content"] as? String ?? "", result: result)
        case "importBackup":
            importBackup(result: result)
        case "secureStore":
            result(KeychainHelper.save(key: args["key"] as? String ?? "",
                                       value: args["value"] as? String ?? "",
                                       synchronizable: args["synchronizable"] as? Bool ?? false))
        case "secureRead":
            result(KeychainHelper.read(key: args["key"] as? String ?? ""))
        case "secureDelete":
            result(KeychainHelper.delete(key: args["key"] as? String ?? ""))
        case "deviceInfo": result(deviceInfo())
        case "requestNotificationPermission":
            requestNotificationPermission(result: result)
        case "scheduleExpiryNotification":
            scheduleExpiry(args: args, result: result)
        case "cancelNotification":
            let id = args["id"] as? String ?? ""
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: [id])
            result(true)
        case "haptic":
            haptic(style: args["style"] as? String ?? "selection")
            result(true)
        case "copyToClipboard":
            // 只写不读：通用剪贴板由系统同步，绝不主动读剪贴板。
            UIPasteboard.general.string = args["text"] as? String ?? ""
            result(true)
        case "authenticateBiometrics":
            authenticate(reason: args["reason"] as? String ?? "验证身份以继续", result: result)
        case "biometricsAvailable":
            result(biometricsInfo())
        case "setAlternateIcon":
            setAlternateIcon(name: args["name"] as? String, result: result)
        case "alternateIconName":
            DispatchQueue.main.async {
                result(UIApplication.shared.alternateIconName)
            }
        case "indexSpotlight":
            indexSpotlight(items: args["items"] as? [[String: Any]] ?? [], result: result)
        case "deleteSpotlight":
            CSSearchableIndex.default().deleteSearchableItems(
                withIdentifiers: args["ids"] as? [String] ?? []) { _ in }
            result(true)
        case "setCurrentActivity":
            setCurrentActivity(args: args)
            result(true)
        case "updateWidgetSnapshot":
            updateWidgetSnapshot(args: args)
            result(true)
        case "setLiveActivitiesEnabled":
            setLiveActivitiesEnabled(args["enabled"] as? Bool ?? false)
            result(true)
        case "liveActivitiesEnabled":
            result(GitAppsShared.liveActivitiesEnabled)
        case "startLiveActivity":
            startLiveActivity(args: args, result: result)
        case "updateLiveActivity":
            updateLiveActivity(args: args, result: result)
        case "endLiveActivity":
            endLiveActivity(args: args, result: result)
        case "accessibilitySettings": result(accessibilitySettings())
        case "powerState": result(powerState())
        case "networkStatus": result(lastNetworkStatus)
        case "openAppSettings":
            openExternal(UIApplication.openSettingsURLString, result: result)
        case "openDefaultLinkSettings":
            // iOS 无默认链接设置页：打开本应用设置，如实不假装。
            openExternal(UIApplication.openSettingsURLString, result: result)
        // iOS 系统不允许或无对应机制的方法：如实返回空/false。
        case "installedApps", "installerApps": result([])
        case "appIcon": result(nil)
        case "openApp", "uninstallApp", "openQqGroup", "preloadGithubWeb",
             "isBatteryExempt", "openBatterySettings":
            result(false)
        default:
            // 系统特性扩展方法（扫码/语音/OAuth/后台下载等）单独文件处理。
            if GitAppsSystemFeatures.shared.handle(call, args: args, result: result) {
                return
            }
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: - 打开/分享

    func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
        var vc = window?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    private func canOpen(_ scheme: String) -> Bool {
        let s = scheme.contains("://") ? scheme : "\(scheme)://"
        guard let url = URL(string: s) else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    private func openExternal(_ string: String, result: @escaping FlutterResult) {
        guard let url = URL(string: string), url.scheme != nil else {
            result(false); return
        }
        DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
        }
    }

    private func share(items: [Any], result: @escaping FlutterResult) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else { result(false); return }
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            self.configurePopover(sheet, source: vc.view)
            var completed = false
            sheet.completionWithItemsHandler = { _, done, _, _ in
                completed = done
                result(done)
            }
            vc.present(sheet, animated: true) {
                if sheet.presentingViewController == nil && !completed { /* 已由 completion 回报 */ }
            }
        }
    }

    private func shareFile(path: String, airDropOnly: Bool, result: @escaping FlutterResult) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { result(false); return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else { result(false); return }
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if airDropOnly {
                sheet.excludedActivityTypes = [
                    .postToFacebook, .postToTwitter, .postToWeibo, .message, .mail,
                    .print, .copyToPasteboard, .assignToContact, .saveToCameraRoll,
                    .addToReadingList, .postToFlickr, .postToVimeo, .postToTencentWeibo,
                    .openInIBooks, .markupAsPDF,
                ]
            }
            self.configurePopover(sheet, source: vc.view)
            sheet.completionWithItemsHandler = { _, done, _, _ in result(done) }
            vc.present(sheet, animated: true)
        }
    }

    func configurePopover(_ vc: UIViewController, source: UIView) {
        if let pop = vc.popoverPresentationController {
            pop.sourceView = source
            pop.sourceRect = CGRect(x: source.bounds.midX, y: source.bounds.midY,
                                    width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
    }

    private func openFile(path: String, preview: Bool, result: @escaping FlutterResult) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { result(false); return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else { result(false); return }
            if preview && QLPreviewController.canPreview(url as NSURL) {
                let ql = QLPreviewController()
                let ds = PreviewDataSource(url: url)
                self.previewDataSource = ds
                ql.dataSource = ds
                vc.present(ql, animated: true) { result(true) }
            } else {
                // 分享面板即 iOS 的「用其他应用打开」。
                let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
                self.configurePopover(sheet, source: vc.view)
                sheet.completionWithItemsHandler = { _, done, _, _ in result(done) }
                vc.present(sheet, animated: true)
            }
        }
    }

    // MARK: - 备份导入导出（UIDocumentPicker）

    private func exportBackup(fileName: String, content: String,
                              result: @escaping FlutterResult) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            try content.write(to: tmp, atomically: true, encoding: .utf8)
        } catch { result(false); return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else { result(false); return }
            let picker = UIDocumentPickerViewController(forExporting: [tmp], asCopy: true)
            let delegate = DocumentPickerDelegate { urls in result(!urls.isEmpty) }
            self.pickerDelegate = delegate
            picker.delegate = delegate
            vc.present(picker, animated: true)
        }
    }

    private func saveToFiles(path: String, result: @escaping FlutterResult) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            result(false)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else {
                result(false)
                return
            }
            let picker = UIDocumentPickerViewController(
                forExporting: [url], asCopy: true)
            let delegate = DocumentPickerDelegate { urls in
                result(!urls.isEmpty)
            }
            self.pickerDelegate = delegate
            picker.delegate = delegate
            vc.present(picker, animated: true)
        }
    }

    private func importBackup(result: @escaping FlutterResult) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let vc = self.topViewController() else { result(nil); return }
            let picker = UIDocumentPickerViewController(
                forOpeningContentTypes: [.json, .plainText, .data], asCopy: true)
            let delegate = DocumentPickerDelegate { urls in
                guard let url = urls.first else { result(nil); return }
                // 先查大小再读入：超大文件整读是闪退源，上限 8MB。
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
                    .intValue ?? 0
                guard size > 0, size <= 8 * 1024 * 1024,
                      let text = try? String(contentsOf: url, encoding: .utf8)
                else { result(nil); return }
                result(text)
            }
            self.pickerDelegate = delegate
            picker.delegate = delegate
            vc.present(picker, animated: true)
        }
    }

    // MARK: - 设备信息

    private func deviceInfo() -> [String: Any] {
        var system = utsname()
        uname(&system)
        let model = withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        let values = try? documentsDir.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ])
        return [
            "platform": "ios",
            "systemVersion": UIDevice.current.systemVersion,
            "model": model,
            "deviceName": UIDevice.current.name,
            "isIPad": UIDevice.current.userInterfaceIdiom == .pad,
            "locale": Locale.current.identifier,
            "totalStorageBytes": values?.volumeTotalCapacity ?? 0,
            "freeStorageBytes": values?.volumeAvailableCapacityForImportantUsage ?? 0,
            "freeBytes": values?.volumeAvailableCapacityForImportantUsage ?? 0,
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "",
            "bundleId": Bundle.main.bundleIdentifier ?? "",
        ]
    }

    // MARK: - 通知

    private func requestNotificationPermission(result: @escaping FlutterResult) {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                DispatchQueue.main.async { result(granted) }
            }
    }

    private func scheduleExpiry(args: [String: Any], result: @escaping FlutterResult) {
        let id = args["id"] as? String ?? "expiry"
        let title = args["title"] as? String ?? "签名即将到期"
        let body = args["body"] as? String ?? ""
        let epoch = (args["fireAtEpoch"] as? NSNumber)?.doubleValue
            ?? (args["atMs"] as? NSNumber).map { $0.doubleValue / 1000 }
            ?? Date().addingTimeInterval(3600).timeIntervalSince1970
        let fireDate = Date(timeIntervalSince1970: epoch)
        guard fireDate > Date() else { result(false); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        // 「打开续签」action 类别 + 深链，点通知直达记录页。
        content.categoryIdentifier = "gitapps.expiry"
        content.userInfo = ["url": args["url"] as? String ?? "gitapps://renew"]
        if args["timeSensitive"] as? Bool == true {
            // 无 time-sensitive entitlement 时系统自动降级，不假装。
            content.interruptionLevel = .timeSensitive
        }
        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { error in
            DispatchQueue.main.async { result(error == nil) }
        }
    }

    // MARK: - 触感 / 生物识别 / 图标

    private func haptic(style: String) {
        DispatchQueue.main.async {
            switch style {
            case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
            case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
            default: UISelectionFeedbackGenerator().selectionChanged()
            }
        }
    }

    private func biometricsInfo() -> [String: Any] {
        let context = LAContext()
        var error: NSError?
        let ok = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        let kind: String
        switch context.biometryType {
        case .faceID: kind = "faceId"
        case .touchID: kind = "touchId"
        default: kind = "none"
        }
        return ["available": ok, "type": kind]
    }

    private func authenticate(reason: String, result: @escaping FlutterResult) {
        let context = LAContext()
        context.localizedFallbackTitle = "输入密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            result(["ok": false, "code": "unavailable",
                    "error": error?.localizedDescription ?? "设备未设置密码/生物识别"])
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, err in
            DispatchQueue.main.async {
                if ok { result(["ok": true]) }
                else {
                    result(["ok": false, "code": "auth_failed",
                            "error": err?.localizedDescription ?? "验证未通过"])
                }
            }
        }
    }

    private func setAlternateIcon(name: String?, result: @escaping FlutterResult) {
        DispatchQueue.main.async {
            guard UIApplication.shared.supportsAlternateIcons else {
                result(false); return
            }
            UIApplication.shared.setAlternateIconName(name) { error in
                result(error == nil)
            }
        }
    }

    // MARK: - Spotlight / Handoff / 小组件快照

    private func indexSpotlight(items: [[String: Any]], result: @escaping FlutterResult) {
        let searchable = items.compactMap { item -> CSSearchableItem? in
            guard let id = item["id"] as? String, let title = item["title"] as? String
            else { return nil }
            let attrs = CSSearchableItemAttributeSet(contentType: .text)
            attrs.title = title
            attrs.contentDescription = item["description"] as? String
            attrs.keywords = item["keywords"] as? [String]
            return CSSearchableItem(uniqueIdentifier: id,
                                    domainIdentifier: "com.lhjyxy99.gitapps.repos",
                                    attributeSet: attrs)
        }
        CSSearchableIndex.default().indexSearchableItems(searchable) { error in
            DispatchQueue.main.async { result(error == nil) }
        }
    }

    private func setCurrentActivity(args: [String: Any]) {
        currentActivity?.invalidate()
        let type = args["type"] as? String ?? "com.lhjyxy99.gitapps.viewRepo"
        let activity = NSUserActivity(activityType: type)
        activity.title = args["title"] as? String
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = true
        if let urlString = args["url"] as? String, let url = URL(string: urlString) {
            activity.webpageURL = url
            activity.userInfo = ["url": urlString]
        }
        activity.becomeCurrent()
        currentActivity = activity
    }

    private func updateWidgetSnapshot(args: [String: Any]) {
        var snapshot = GitAppsWidgetSnapshot()
        snapshot.expiryAppName = args["expiryAppName"] as? String
        snapshot.expiryDateEpoch = (args["expiryDateEpoch"] as? NSNumber)?.doubleValue
        snapshot.hotRepos = args["hotRepos"] as? [String]
        snapshot.updatedAtEpoch = Date().timeIntervalSince1970
        snapshot.save()
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    // MARK: - Live Activities（默认关闭，定版）

    private func setLiveActivitiesEnabled(_ enabled: Bool) {
        GitAppsShared.defaults.set(enabled, forKey: GitAppsShared.Key.liveActivitiesEnabled)
        if !enabled { endAllLiveActivities() }
    }

    private func startLiveActivity(args: [String: Any], result: @escaping FlutterResult) {
        // Dart 设置 liveActivities 默认 false 并经通道传入；原生再查
        // 持久化开关双保险，关闭时绝不启动。
        let dartEnabled = args["enabled"] as? Bool ?? false
        guard dartEnabled, GitAppsShared.liveActivitiesEnabled else {
            result(["ok": false, "code": "live_activities_disabled",
                    "error": "灵动岛未开启（设置中可开启）"])
            return
        }
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else {
            result(["ok": false, "code": "unsupported_os",
                    "error": "Live Activities 需要 iOS 16.2 或更高版本"])
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            result(["ok": false, "code": "system_disabled",
                    "error": "系统设置中已关闭实时活动"])
            return
        }
        let attributes = GitAppsDownloadAttributes(
            kind: args["kind"] as? String ?? "download",
            bundleId: args["bundleId"] as? String ?? "")
        let state = GitAppsDownloadAttributes.ContentState(
            title: args["title"] as? String ?? "GitApps",
            progress: (args["progress"] as? NSNumber)?.doubleValue ?? -1,
            statusText: args["statusText"] as? String ?? "",
            expiryDateEpoch: (args["expiryDateEpoch"] as? NSNumber)?.doubleValue)
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: nil))
            result(["ok": true, "id": activity.id])
        } catch {
            result(["ok": false, "code": "activity_failed",
                    "error": error.localizedDescription])
        }
        #else
        result(["ok": false, "code": "unsupported_os", "error": "当前系统不支持实时活动"])
        #endif
    }

    private func updateLiveActivity(args: [String: Any], result: @escaping FlutterResult) {
        guard GitAppsShared.liveActivitiesEnabled else {
            endAllLiveActivities()
            result(["ok": false, "code": "live_activities_disabled",
                    "error": "灵动岛未开启，已结束现有活动"])
            return
        }
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else {
            result(["ok": false, "code": "unsupported_os", "error": "需要 iOS 16.2+"])
            return
        }
        let id = args["id"] as? String ?? ""
        let state = GitAppsDownloadAttributes.ContentState(
            title: args["title"] as? String ?? "GitApps",
            progress: (args["progress"] as? NSNumber)?.doubleValue ?? -1,
            statusText: args["statusText"] as? String ?? "",
            expiryDateEpoch: (args["expiryDateEpoch"] as? NSNumber)?.doubleValue)
        Task {
            var found = false
            for activity in Activity<GitAppsDownloadAttributes>.activities
            where id.isEmpty || activity.id == id {
                await activity.update(ActivityContent(state: state, staleDate: nil))
                found = true
            }
            DispatchQueue.main.async {
                result(found ? ["ok": true]
                             : ["ok": false, "code": "not_found", "error": "活动不存在"])
            }
        }
        #else
        result(["ok": false, "code": "unsupported_os", "error": "当前系统不支持实时活动"])
        #endif
    }

    private func endLiveActivity(args: [String: Any], result: @escaping FlutterResult) {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { result(["ok": true]); return }
        let id = args["id"] as? String ?? ""
        Task {
            for activity in Activity<GitAppsDownloadAttributes>.activities
            where id.isEmpty || activity.id == id {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            DispatchQueue.main.async { result(["ok": true]) }
        }
        #else
        result(["ok": true])
        #endif
    }

    func endAllLiveActivities() {
        #if canImport(ActivityKit)
        guard #available(iOS 16.2, *) else { return }
        Task {
            for activity in Activity<GitAppsDownloadAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #endif
    }

    // MARK: - 无障碍/电源/网络（供 Dart 降级：减透明/对比/粗体/低电量/发热/常亮调暗）

    private func accessibilitySettings() -> [String: Any] {
        [
            "reduceTransparency": UIAccessibility.isReduceTransparencyEnabled,
            "increaseContrast": UIAccessibility.isDarkerSystemColorsEnabled,
            "boldText": UIAccessibility.isBoldTextEnabled,
            "reduceMotion": UIAccessibility.isReduceMotionEnabled,
            "voiceOver": UIAccessibility.isVoiceOverRunning,
            "differentiateWithoutColor": UIAccessibility.shouldDifferentiateWithoutColor,
        ]
    }

    private func powerState() -> [String: Any] {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "nominal"
        case .fair: thermal = "fair"
        case .serious: thermal = "serious"
        case .critical: thermal = "critical"
        @unknown default: thermal = "unknown"
        }
        return [
            "lowPowerMode": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "thermalState": thermal,
            "batteryLevel": UIDevice.current.batteryLevel,
            "screenBrightness": Double(UIScreen.main.brightness),
        ]
    }

    // 注：常亮显示调暗状态 UIKit 无公开 API（isLuminanceReduced 仅
    // SwiftUI 环境值），不编造；以真实亮度+热状态+低电量供 Dart 降级。

    private func startObservers() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            UIAccessibility.darkerSystemColorsStatusDidChangeNotification,
            UIAccessibility.boldTextStatusDidChangeNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
            ProcessInfo.thermalStateDidChangeNotification,
        ]
        var allNames = names
        allNames.append(UIScreen.brightnessDidChangeNotification)
        for name in allNames {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.channel?.invokeMethod("systemStateChanged", arguments: [
                    "accessibility": self.accessibilitySettings(),
                    "power": self.powerState(),
                ])
            }
        }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let status: [String: Any] = [
                "satisfied": path.status == .satisfied,
                "isExpensive": path.isExpensive,
                "isConstrained": path.isConstrained,
                "usesWiFi": path.usesInterfaceType(.wifi),
                "usesCellular": path.usesInterfaceType(.cellular),
            ]
            DispatchQueue.main.async {
                self?.lastNetworkStatus = status
                self?.channel?.invokeMethod("networkChanged", arguments: status)
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.lhjyxy99.gitapps.network"))
    }

    func notifyShake() {
        channel?.invokeMethod("shake", arguments: nil)
    }
    func notifyKeyCommand(_ command: String) {
        channel?.invokeMethod("keyCommand", arguments: command)
    }
}

// MARK: - 钥匙串（通用，支持 iCloud 钥匙串同步开关）

enum KeychainHelper {
    static let service = "com.lhjyxy99.gitapps"

    static func save(key: String, value: String, synchronizable: Bool) -> Bool {
        guard !key.isEmpty else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
        var add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecValueData as String: Data(value.utf8),
        ]
        if synchronizable {
            add[kSecAttrSynchronizable as String] = true
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        } else {
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func read(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - 文档选择器 / Quick Look

final class DocumentPickerDelegate: NSObject, UIDocumentPickerDelegate {
    private let completion: ([URL]) -> Void
    private var finished = false
    init(completion: @escaping ([URL]) -> Void) { self.completion = completion }
    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        guard !finished else { return }
        finished = true
        completion(urls)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard !finished else { return }
        finished = true
        completion([])
    }
}

final class PreviewDataSource: NSObject, QLPreviewControllerDataSource {
    private let url: URL
    init(url: URL) { self.url = url }
    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
    func previewController(_ controller: QLPreviewController,
                           previewItemAt index: Int) -> QLPreviewItem {
        url as NSURL
    }
}

// iOS 新增 platform 方法账本（Dart 对接用，作者 lhjyxy99）：
// canOpenScheme{scheme}->Bool（弱检测） openScheme{url}->Bool
// shareFileViaAirDrop{path}->Bool  openFile{path,preview}->Bool
// deviceInfo->Map  requestNotificationPermission->Bool
// scheduleExpiryNotification{id,title,body,fireAtEpoch,timeSensitive}->Bool
// cancelNotification{id}->Bool  haptic{style}->Bool
// copyToClipboard{text}->Bool（只写不读）
// authenticateBiometrics{reason}->{ok,code?,error?}  biometricsAvailable->{available,type}
// setAlternateIcon{name?}->Bool  alternateIconName->String?
// indexSpotlight{items:[{id,title,description,keywords}]}->Bool deleteSpotlight{ids}->Bool
// setCurrentActivity{type,title,url}->Bool  updateWidgetSnapshot{...}->Bool
// setLiveActivitiesEnabled{enabled}->Bool（默认关；关即结束全部）
// startLiveActivity{enabled(必传 Dart 设置),kind,title,progress,statusText,bundleId,expiryDateEpoch}->{ok,id?,code?,error?}
// updateLiveActivity{id,title,progress,statusText}->{ok,...} endLiveActivity{id?}->{ok}
// accessibilitySettings/powerState/networkStatus->Map
// 原生->Dart 回调：incomingUrl(String) systemStateChanged(Map)
// networkChanged(Map) shake keyCommand(String: search/refresh/back/forward)
