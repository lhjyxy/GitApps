// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = GitAppsNotificationDelegate.shared
        // 到期通知「打开续签」action。
        let renewAction = UNNotificationAction(
            identifier: "gitapps.openRenew", title: "打开续签",
            options: [.foreground])
        let expiryCategory = UNNotificationCategory(
            identifier: "gitapps.expiry", actions: [renewAction],
            intentIdentifiers: [], options: [])
        UNUserNotificationCenter.current()
            .setNotificationCategories([expiryCategory])
        GitAppsSystemFeatures.registerBackgroundTasks()
        GitAppsSystemFeatures.shared.startMetricKit()
        // 灵动岛默认关：若开关为关，清掉历史遗留活动（定版）。
        if !GitAppsShared.liveActivitiesEnabled {
            GitAppsPlatformChannel.shared.endAllLiveActivities()
        }
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        let messenger = engineBridge.applicationRegistrar.messenger()
        GitAppsPlatformChannel.shared.register(messenger: messenger)
        GitAppsSideloadChannel.shared.register(messenger: messenger)
        // registrar 必须非 nil 才注册 WebView 工厂；可选链静默
        // 跳过会让浏览器页永远空白。取不到时用 applicationRegistrar
        // 强制注册路径兜底。
        let webViewFactory = GitAppsWebViewFactory(messenger: messenger)
        if let registrar = engineBridge.pluginRegistry
            .registrar(forPlugin: "GitAppsWebView") {
            registrar.register(webViewFactory,
                               withId: "com.lhjyxy99.gitapps/webview")
        } else {
            engineBridge.applicationRegistrar.register(
                webViewFactory, withId: "com.lhjyxy99.gitapps/webview")
        }
        // 分享扩展经 App Groups 暂存的链接/文件，启动时取走。
        consumePendingShared()
    }

    private func consumePendingShared() {
        let defaults = GitAppsShared.defaults
        if let url = defaults.string(forKey: GitAppsShared.Key.pendingSharedURL),
           !url.isEmpty {
            defaults.removeObject(forKey: GitAppsShared.Key.pendingSharedURL)
            GitAppsPlatformChannel.shared.handleIncoming(urlString: url, isInitial: true)
        }
        if let path = defaults.string(forKey: GitAppsShared.Key.pendingSharedFile),
           !path.isEmpty {
            defaults.removeObject(forKey: GitAppsShared.Key.pendingSharedFile)
            GitAppsPlatformChannel.shared.handleIncomingFile(
                URL(fileURLWithPath: path), isInitial: true)
        }
    }

    // 后台 URLSession 唤醒（下载完成事件）。
    override func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}

final class GitAppsNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = GitAppsNotificationDelegate()
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // 「打开续签」action 与点通知本体都走 userInfo 深链。
        if response.actionIdentifier == "gitapps.openRenew"
            || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let url = response.notification.request.content
                .userInfo["url"] as? String ?? "gitapps://renew"
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: url, isInitial: false)
        }
        completionHandler()
    }
}
