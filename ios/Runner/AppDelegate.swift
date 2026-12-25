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
        engineBridge.pluginRegistry.registrar(forPlugin: "GitAppsWebView")?
            .register(GitAppsWebViewFactory(messenger: messenger),
                      withId: "com.lhjyxy99.gitapps/webview")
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
        if let url = response.notification.request.content.userInfo["url"] as? String {
            GitAppsPlatformChannel.shared.handleIncoming(urlString: url, isInitial: false)
        }
        completionHandler()
    }
}
