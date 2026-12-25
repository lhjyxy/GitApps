// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 主应用与 Widget 扩展共享：App Groups 键、Live Activity 属性、
// 小组件快照。侧载重签可能剥离 App Groups：group 不可用时回退
// 标准 UserDefaults，共享数据读不到就显示空状态，绝不编造。
import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif

enum GitAppsShared {
    static let appGroup = "group.com.lhjyxy99.gitapps"
    static let authorMark = "lhjyxy99"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroup) ?? .standard
    }

    static var groupContainerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    enum Key {
        static let liveActivitiesEnabled = "gitapps.liveActivitiesEnabled" // 默认 false
        static let widgetSnapshot = "gitapps.widgetSnapshot.v1"
        static let pendingSharedURL = "gitapps.pendingSharedURL"
        static let pendingSharedFile = "gitapps.pendingSharedFile"
        static let focusFilterQuiet = "gitapps.focusFilterQuiet"
    }

    /// 灵动岛开关：未设置即 false（定版默认关闭）。
    static var liveActivitiesEnabled: Bool {
        defaults.bool(forKey: Key.liveActivitiesEnabled)
    }
}

/// 小组件快照：Dart 侧经 platform 通道 updateWidgetSnapshot 写入，
/// Widget 只读。字段全可选，缺失显示空状态不假装有数据。
struct GitAppsWidgetSnapshot: Codable {
    var expiryAppName: String?
    var expiryDateEpoch: Double?
    var hotRepos: [String]?
    var updatedAtEpoch: Double?

    static func load() -> GitAppsWidgetSnapshot {
        guard let data = GitAppsShared.defaults.data(forKey: GitAppsShared.Key.widgetSnapshot),
              let decoded = try? JSONDecoder().decode(GitAppsWidgetSnapshot.self, from: data)
        else { return GitAppsWidgetSnapshot() }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            GitAppsShared.defaults.set(data, forKey: GitAppsShared.Key.widgetSnapshot)
        }
    }
}

#if canImport(ActivityKit)
/// 下载/续签 Live Activity。iOS 16.1+ 才有 ActivityKit 运行时，
/// 低版本主应用侧不启动（通道返回结构化错误）。
@available(iOS 16.1, *)
struct GitAppsDownloadAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var progress: Double // 0...1，-1 表示不确定
        var statusText: String
        var expiryDateEpoch: Double?
    }
    var kind: String // download | renew
    var bundleId: String
}
#endif
