// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// TipKit 提示定义（iOS 17+）。Flutter 界面无 SwiftUI 宿主时
// 提示不自动弹出；定义先行，Dart 侧决定是否经原生浮层展示，
// 不做假入口。
import Foundation
import SwiftUI
#if canImport(TipKit)
import TipKit

@available(iOS 17.0, *)
struct GitAppsRenewTip: Tip {
    var title: Text { Text("签名快到期了") }
    var message: Text? { Text("在安装记录里一键续签，数据不会丢。") }
    var image: Image? { Image(systemName: "signature") }
}

@available(iOS 17.0, *)
enum GitAppsTips {
    static func configure() {
        try? Tips.configure([
            .displayFrequency(.weekly),
            .datastoreLocation(.applicationDefault),
        ])
    }
}
#endif
