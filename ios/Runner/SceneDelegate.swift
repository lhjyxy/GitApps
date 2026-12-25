// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 场景入口：gitapps:// 深链、.ipa/.tipa 文件打开、Handoff、
// Spotlight 点选，统一转 platform 通道 incomingUrl。
import Flutter
import UIKit
import CoreSpotlight

class SceneDelegate: FlutterSceneDelegate {
    override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                        options connectionOptions: UIScene.ConnectionOptions) {
        super.scene(scene, willConnectTo: session, options: connectionOptions)
        for context in connectionOptions.urlContexts {
            handle(url: context.url, isInitial: true)
        }
        for activity in connectionOptions.userActivities {
            handle(activity: activity, isInitial: true)
        }
    }

    override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        super.scene(scene, openURLContexts: URLContexts)
        for context in URLContexts {
            handle(url: context.url, isInitial: false)
        }
    }

    override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        super.scene(scene, continue: userActivity)
        handle(activity: userActivity, isInitial: false)
    }

    private func handle(url: URL, isInitial: Bool) {
        if url.isFileURL {
            GitAppsPlatformChannel.shared.handleIncomingFile(url, isInitial: isInitial)
        } else {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: url.absoluteString, isInitial: isInitial)
        }
    }

    private func handle(activity: NSUserActivity, isInitial: Bool) {
        if activity.activityType == CSSearchableItemActionType,
           let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: "gitapps://repo/\(id)", isInitial: isInitial)
            return
        }
        if let url = activity.webpageURL {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: url.absoluteString, isInitial: isInitial)
        } else if let urlString = activity.userInfo?["url"] as? String {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: urlString, isInitial: isInitial)
        }
    }
}
