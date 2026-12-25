// swift-tools-version: 5.9
// GitApps iOS · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
//
// 上游锁版（2026-12-25 一手 clone 核实 Package.swift/源码/许可）：
// - SideSign：github.com/SideStore/SideSign，产品 SideSign（静态库），
//   最低 iOS 15（Package.swift platforms .iOS(.v15)），GPL-3.0
//   （README License 节明示，根目录无 LICENSE 文件）。
//   锁 revision 752d1ef602aa792a432ffa1e71646dc1ecf7363c（main）。
//   传递依赖 CodeSignKit/GSACryptoKit/AnisetteKit/libdeflate 由其
//   Package.swift 以 branch 引入，解析时随锁版快照走，升级须复核。
// - Minimuxer：github.com/SideStore/minimuxer，产品 Minimuxer，
//   最低 iOS 14，AGPL-3.0（LICENSE 原文核实）。其 Package.swift
//   含本地 path 依赖（Common/DeviceGateway），SPM 不允许远程
//   引入含本地包依赖的包：revision 与 branch 要求均报
//   "required using a revision-based requirement and it depends
//   on local package 'common'"（CI run 51739637987、
//   51747678117 实证；工程内无 Package.resolved、pbxproj 无
//   远程包引用，branch 同样被拒）。故与 SideStore 官方
//   .gitmodules 子模块本地引入一致，将 develop 头
//   f7799c48a95a09ec4c94a8df58b0a55e0d8bb2bb 原样 vendoring
//   到 Vendor/minimuxer 以本地 path 引入（37 个文本文件，含
//   LICENSE，源码未改）。升级须整目录替换并复核。
//   内含 EMProxy.xcframework 二进制 target（em_proxy v0.9.3，AGPL-3.0），
//   回环应答由 minimuxer .emproxy 分面封装，不单独引入 em_proxy。
// - Zsign：github.com/claration/zsign 的 package 分支（Feather 子模块
//   现地址），产品 Zsign，最低 iOS 12，MIT，锁
//   c4ba9da4283031c07efa03bce42c4b8602d22e73。原远程 revision 引入
//   与 minimuxer→DeviceGateway→RemotePairingKit 冲突：zsign 依赖
//   krzyzanowskim/OpenSSL、RemotePairingKit 自带 OpenSSL binary
//   target（同一上游 OpenSSL.xcframework），两包同名 target 被
//   SPM 拒绝（CI run 51750630798）。故 vendoring 到 Vendor/zsign
//   （src/swift 未改，含 LICENSE），仅改其 Package.swift 改用
//   RemotePairingKit 的 OpenSSL 产品，全图只剩一个 OpenSSL target。
//   升级须整目录替换并复核此改动。
// 许可后果：链接 AGPL-3.0 的 Minimuxer 后，GitApps iOS 版整体按
// AGPL-3.0 开源并公开对应源码。
import PackageDescription

let package = Package(
    name: "GitAppsSideload",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "GitAppsSideload", targets: ["GitAppsSideload"])
    ],
    dependencies: [
        .package(url: "https://github.com/SideStore/SideSign.git",
                 revision: "752d1ef602aa792a432ffa1e71646dc1ecf7363c"),
        .package(name: "minimuxer", path: "Vendor/minimuxer"),
        .package(name: "zsign", path: "Vendor/zsign"),
    ],
    targets: [
        .target(
            name: "GitAppsSideload",
            dependencies: [
                .product(name: "SideSign", package: "SideSign"),
                .product(name: "Minimuxer", package: "minimuxer"),
                .product(name: "Zsign", package: "zsign"),
            ]
        )
    ]
)
