# GitApps iOS 原生顺延账本（作者 lhjyxy99）

本目录源码**未加入 Xcode 工程、不编译**，是明确顺延项，不做假入口。
未真机验证、未编译验证（本机 Linux 无 Xcode）。

## 文件 App 文档提供者扩展（File Provider）— 顺延
- 源码：`GitAppsFileProvider.swift`（NSFileProviderReplicatedExtension 骨架）
- 卡点：需独立 target + App Groups + 域注册（NSFileProviderManager.add），
  且侧载重签剥离 App Groups 时域不可用；当前 UIFileSharingEnabled +
  LSSupportsOpeningDocumentsInPlace 已让文件 App 直接看到 Documents，
  收益有限。等真机验证分享/小组件扩展签名存活后再加 target。

## Translation API 系统翻译 — 顺延
- 源码：`GitAppsTranslationHost.swift`（SwiftUI translationTask 宿主骨架，iOS 17.4+）
- 卡点：Translation 框架只有 SwiftUI `.translationTask` 形态，
  Flutter 宿主需叠加不可见 SwiftUI 层并处理语言包下载状态；
  通道 `translationAvailable` 当前如实返回 needs_swiftui_host。
  现有翻译引擎链不受影响，系统翻译只作可选引擎后加。

## App Clip — 只评估，不做
- 需独立 target + 关联域名（apple-app-site-association 托管在自有域名）
  + App Store Connect 配置；GitApps 无自有域名、侧载分发为主，
  App Clip 在侧载场景不可用。结论：不适用，顺延到有官网域名+
  上架精简版时再评估。

## Mac 版 / visionOS / watchOS — 只评估
- Mac（Designed for iPad）：Flutter iOS 包在 Apple Silicon Mac 可运行，
  但侧载/配对/证书逻辑在 Mac 沙盒无意义；真 Mac 版应走桌面工程，顺延。
- visionOS：Flutter 支持有限、玻璃效果与侧载均不适用，不做。
- watchOS：续签提醒可由 iPhone 通知镜像到手表；独立表盘复杂功能
  顺延（需 watch target + WatchConnectivity）。

## CloudKit / APNs — 只评估
- CloudKit：需 iCloud 容器 entitlement + 付费开发者账号，
  侧载免费账号不可用；备份先走文件导入导出+iCloud 钥匙串（已落）。
- APNs：需推送证书/密钥 + 服务器；续签提醒用本地通知（已落），
  远程推送顺延到有服务器与付费账号时。

## 排除（一句话）
CarPlay、HealthKit、HomeKit、GameCenter 与 GitHub 应用商店无关，不做。
