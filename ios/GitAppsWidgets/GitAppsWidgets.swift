// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// Widget 扩展：桌面/锁屏/StandBy 小组件（续签到期+热门+快捷搜索）、
// Live Activities 灵动岛/锁屏、iOS 18 控制中心控件。
// 数据只读 App Groups 快照，缺失显示空状态，不编造。
import SwiftUI
import WidgetKit
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(AppIntents)
import AppIntents
#endif

struct GitAppsEntry: TimelineEntry {
    let date: Date
    let snapshot: GitAppsWidgetSnapshot
}

struct GitAppsProvider: TimelineProvider {
    func placeholder(in context: Context) -> GitAppsEntry {
        GitAppsEntry(date: Date(), snapshot: GitAppsWidgetSnapshot())
    }
    func getSnapshot(in context: Context,
                     completion: @escaping (GitAppsEntry) -> Void) {
        completion(GitAppsEntry(date: Date(), snapshot: GitAppsWidgetSnapshot.load()))
    }
    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<GitAppsEntry>) -> Void) {
        let entry = GitAppsEntry(date: Date(), snapshot: GitAppsWidgetSnapshot.load())
        let next = Calendar.current.date(byAdding: .hour, value: 1, to: Date())
            ?? Date().addingTimeInterval(3600)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct GitAppsWidgetView: View {
    var entry: GitAppsEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("GitApps", systemImage: "shippingbox")
                .font(.headline)
            if let name = entry.snapshot.expiryAppName,
               let epoch = entry.snapshot.expiryDateEpoch {
                let expiry = Date(timeIntervalSince1970: epoch)
                Text("\(name) 签名到期")
                    .font(.subheadline)
                Text(expiry, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("暂无续签记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if family == .systemMedium || family == .systemLarge,
               let hot = entry.snapshot.hotRepos, !hot.isEmpty {
                Divider()
                ForEach(hot.prefix(3), id: \.self) { repo in
                    Text(repo).font(.caption).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Link(destination: URL(string: "gitapps://search")!) {
                Label("搜索应用", systemImage: "magnifyingglass")
                    .font(.caption)
            }
        }
        .padding(12)
        .widgetURL(URL(string: "gitapps://home"))
    }
}

struct GitAppsHomeWidget: Widget {
    let kind = "GitAppsHomeWidget"
    static var families: [WidgetFamily] {
        // 锁屏/StandBy accessory family 需 iOS 16，低版本只桌面。
        if #available(iOS 16.0, *) {
            return [.systemSmall, .systemMedium, .systemLarge,
                    .accessoryCircular, .accessoryRectangular, .accessoryInline]
        }
        return [.systemSmall, .systemMedium, .systemLarge]
    }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GitAppsProvider()) { entry in
            if #available(iOS 17.0, *) {
                GitAppsWidgetView(entry: entry)
                    .containerBackground(.fill.tertiary, for: .widget)
            } else {
                GitAppsWidgetView(entry: entry)
            }
        }
        .configurationDisplayName("GitApps")
        .description("续签到期、热门应用与快捷搜索")
        .supportedFamilies(Self.families)
    }
}

#if canImport(ActivityKit)
@available(iOS 16.1, *)
struct GitAppsLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GitAppsDownloadAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: context.attributes.kind == "renew"
                      ? "signature" : "arrow.down.circle")
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.state.statusText)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if context.state.progress >= 0 {
                        ProgressView(value: min(max(context.state.progress, 0), 1))
                    }
                }
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.85))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "shippingbox")
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if context.state.progress >= 0 {
                        ProgressView(value: min(max(context.state.progress, 0), 1))
                    } else {
                        Text(context.state.statusText).font(.caption)
                    }
                }
            } compactLeading: {
                Image(systemName: "arrow.down.circle")
            } compactTrailing: {
                if context.state.progress >= 0 {
                    Text("\(Int(context.state.progress * 100))%")
                        .font(.caption2)
                }
            } minimal: {
                Image(systemName: "shippingbox")
            }
        }
    }
}
#endif

#if canImport(AppIntents)
/// iOS 18 控制中心控件：点按打开 GitApps 搜索。
@available(iOS 18.0, *)
struct GitAppsControlWidget: ControlWidget {
    let kind = "GitAppsControlWidget"
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: GitAppsOpenSearchControlIntent()) {
                Label("GitApps 搜索", systemImage: "magnifyingglass")
            }
        }
        .displayName("GitApps 搜索")
        .description("打开 GitApps 搜索开源应用")
    }
}

@available(iOS 18.0, *)
struct GitAppsOpenSearchControlIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 GitApps 搜索"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { .result() }
}
#endif

@main
struct GitAppsWidgetBundle: WidgetBundle {
    var body: some Widget {
        GitAppsHomeWidget()
        #if canImport(ActivityKit)
        if #available(iOS 16.1, *) {
            GitAppsLiveActivityWidget()
        }
        #endif
        #if canImport(AppIntents)
        if #available(iOS 18.0, *) {
            GitAppsControlWidget()
        }
        #endif
    }
}
