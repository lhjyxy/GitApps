// GitApps iOS · 作者 lhjyxy99 —— 顺延源码，未加入工程、不编译。
// Translation API（iOS 17.4+）只有 SwiftUI translationTask 形态，
// 接入需在 Flutter 宿主叠加不可见 SwiftUI 层 + 语言包下载状态处理。
import SwiftUI
#if canImport(Translation)
import Translation

@available(iOS 17.4, *)
struct GitAppsTranslationHost: View {
    @State private var configuration: TranslationSession.Configuration?
    var text: String
    var onTranslated: (String?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                do {
                    let response = try await session.translate(text)
                    onTranslated(response.targetText)
                } catch {
                    onTranslated(nil)
                }
            }
            .onAppear {
                configuration = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "en"),
                    target: Locale.Language(identifier: "zh-Hans"))
            }
    }
}
#endif
