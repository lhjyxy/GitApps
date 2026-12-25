// swift-tools-version: 5.9
// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
//
// 账本（2026-12-25 一手核实，未真机/未编译验证）：
// - SideSign：github.com/SideStore/SideSign，README 明示 SwiftPM
//   .package(url: "https://github.com/SideStore/SideSign.git", branch: "main")
//   产品名 SideSign（另有 SideSign-Dynamic），GPL-3.0。branch 未锁版、
//   最低 iOS 未在 README 明示，故本版【不】把远程依赖写进工程，
//   避免 CI 解析失败拖垮最小验证包；接入时在此处启用并锁 revision。
// - minimuxer：github.com/SideStore/minimuxer（默认分支 develop，
//   AGPL-3.0，Package.swift 存在，README 明示 Minimuxer.shared(backend:)
//   API），但产品名未在 README 明示，不乱写 product 依赖。
// - Feather 签名层：claration/Feather 的 ZsignSwift 来自子模块
//   khcrysalis/Zsign-Package（package 分支），仅二手来源核实，
//   一手 README 未核，不写依赖。
// 结论：本包先做真实状态机接口 + 证书/配对文件安全存储 +
// 结构化报错；上游接通后只换实现不换 Dart 接口。绝不假成功。
import PackageDescription

let package = Package(
    name: "GitAppsSideload",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "GitAppsSideload", targets: ["GitAppsSideload"])
    ],
    dependencies: [
        // 接入时启用（见上账本，启用前锁 revision 并核最低 iOS）：
        // .package(url: "https://github.com/SideStore/SideSign.git", branch: "main"),
        // .package(url: "https://github.com/SideStore/minimuxer.git", branch: "develop"),
    ],
    targets: [
        .target(name: "GitAppsSideload", dependencies: [])
    ]
)
