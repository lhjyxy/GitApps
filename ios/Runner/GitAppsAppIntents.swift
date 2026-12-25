// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// App Intents：快捷指令/Siri/操作按钮/专注模式过滤（iOS 16+）。
// Intent 只负责打开应用并投递深链，真正搜索/查更新/续签在 Dart
// 完成，不在 Intent 里假装已执行。
import Foundation
#if canImport(AppIntents)
import AppIntents

@available(iOS 16.0, *)
struct GitAppsSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "在 GitApps 搜索"
    static var description = IntentDescription("打开 GitApps 搜索开源应用")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "关键词")
    var query: String?

    func perform() async throws -> some IntentResult {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let q = (query ?? "").addingPercentEncoding(
            withAllowedCharacters: allowed) ?? ""
        await MainActor.run {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: "gitapps://search?q=\(q)", isInitial: false)
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct GitAppsCheckUpdatesIntent: AppIntent {
    static var title: LocalizedStringResource = "检查应用更新"
    static var description = IntentDescription("打开 GitApps 检查已安装应用更新")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: "gitapps://check-updates", isInitial: false)
        }
        return .result()
    }
}

@available(iOS 16.0, *)
struct GitAppsRenewIntent: AppIntent {
    static var title: LocalizedStringResource = "续签应用"
    static var description = IntentDescription("打开 GitApps 续签即将到期的应用")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            GitAppsPlatformChannel.shared.handleIncoming(
                urlString: "gitapps://renew", isInitial: false)
        }
        return .result()
    }
}

/// 专注模式过滤：专注时静默续签提醒（标记供 Dart/通知逻辑读取）。
@available(iOS 16.0, *)
struct GitAppsFocusFilterIntent: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "GitApps 专注过滤"
    static var description = IntentDescription("专注模式下静默 GitApps 提醒")

    @Parameter(title: "静默提醒", default: true)
    var quiet: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "GitApps 专注过滤")
    }

    func perform() async throws -> some IntentResult {
        GitAppsShared.defaults.set(quiet, forKey: GitAppsShared.Key.focusFilterQuiet)
        return .result()
    }
}

@available(iOS 16.0, *)
struct GitAppsShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GitAppsSearchIntent(),
                    phrases: ["在 \(.applicationName) 搜索",
                              "用 \(.applicationName) 找应用"],
                    shortTitle: "搜索应用",
                    systemImageName: "magnifyingglass")
        AppShortcut(intent: GitAppsCheckUpdatesIntent(),
                    phrases: ["用 \(.applicationName) 检查更新"],
                    shortTitle: "检查更新",
                    systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(intent: GitAppsRenewIntent(),
                    phrases: ["用 \(.applicationName) 续签"],
                    shortTitle: "续签应用",
                    systemImageName: "signature")
    }
}
#endif
