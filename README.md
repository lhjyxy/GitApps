# GitApps iOS 开发者预览版1（测试版，非正式版）

作者 lhjyxy99（雪鉴憬潜）· GitHub `lhjyxy`

这是 GitApps 的 iOS 重构版，不是把其他平台版本机械搬过来：界面与纯业务逻辑复用可复用部分，下载、安装、存储、权限、浏览器、分享、通知与后台等平台层按 iOS 原生机制重写。功能与原软件类似，但以 iOS 真实机制为准。

## 当前状态

- 版本：iOS 开发者预览版1，测试版、非正式版；`selfVersion=1.5.1.4`，`selfIsPreview=true`，build 77，pubspec `1.5.1+77`。
- Bundle ID：`com.lhjyxy99.gitapps`；显示名 GitApps；图标沿用纯黑梯形白猫，并提供 iOS 全尺寸、深色/染色变体与备用图标文件。
- 最低系统：iOS 15.0。原计划尝试 iOS 14.0，但当前 Flutter 3.50.4 工具链与生成工程下限为 15.0，不假承诺 14。
- 下载与安装只认 iOS 文件：`.ipa` / `.tipa`。仓库只有不兼容文件时明确提示没有 iOS 安装包，不下错文件。
- 五种安装方式：应用内安装、证书安装、巨魔/越狱安装、容器运行、分享/下载；默认自动，可手动选择，失败降级并说明原因。
- 灵动岛 Live Activities **默认关闭**。设置里可开启、开启后可随时关闭；关闭时不启动，已启动的立即结束。
- 本机 Linux 无 Xcode：原生 Swift 未编译验证、未真机验证；本轮不推送 GitHub、不发布、不运行 CI，等 lhj 批准。

## 重要卡点（如实标注）

应用内安装、证书重签安装与一键续签的原生签名层尚未接通上游 SideSign / minimuxer / em_proxy / ZsignSwift。当前已落码真实接口、证书/配对文件导入与安全存储、状态查询、设置与决策链；未接通操作返回结构化错误并说明原因，绝不假成功。巨魔、容器、SideStore、AltStore、Feather 跳转与分享/存文件路径已落码，但协议与真机行为仍需 iPhone 验证。

上游依赖未写进工程的原因：SideSign/minimuxer 多为 branch/develop 或二进制 target，产品名、最低 iOS、确切 API 与锁版 revision 尚未一手复核完成；直接写入可能让 CI 解析失败。接入时必须锁 revision，并重新核对许可：集成 minimuxer/em_proxy 等 AGPL 组件后，iOS 版整体按 AGPL-3.0 开源并公开对应源码。当前工程沿用 GPL-3.0 与 NOTICE 口径，未集成 AGPL 上游代码。

## 功能概览

- 发现、搜索、详情、星标/收藏、GitHub Device Flow 登录、翻译、24 种界面语言、镜像/加速、多连接断点续传下载、液态玻璃、WKWebView 内置浏览器、引导、赞助、设置、关于、自更新、配置导入导出。
- 应用库改形为安装/续签记录：来源仓库、版本、方式、bundle ID、到期倒计时、一键续签入口、滑动删记录；不冒充能读取已装应用列表。
- iOS 特殊功能：WidgetKit 小组件、Live Activities（默认关）、iOS 18 控制中心控件、分享扩展、Spotlight、App Intents/快捷指令、备用图标、Face ID/Touch ID 锁、扫码、语音搜索、Handoff、本地通知、后台检查、钥匙串、隐私清单等。逐项状态见上级目录 `LEDGER.md` 与交付说明。

## CI 出未签名 IPA（需 lhj 批准后执行）

工作流：`.github/workflows/ios.yml`

1. 经 lhj 批准后，把本工程推到 GitHub 的 `ios-preview` 分支，或在 Actions 页面手动运行 `iOS unsigned IPA`。
2. macOS runner 使用 Flutter 3.50.4，依次执行 `flutter pub get`、`flutter analyze`、`flutter test`、`flutter build ios --release --no-codesign`。
3. 工作流把 `Runner.app` 打包为 `GitApps-ios-preview1-unsigned.ipa` 并上传 artifact。
4. 下载 artifact 后，用用户自己的侧载方式签名安装；未签名 IPA 不能直接在普通 iPhone 上安装。
5. 若 CI 原生编译失败，先看 Swift/扩展 target 报错逐项修，不把未编译代码写成已完成。

## 本机验证

```sh
~/workspace/toolchain/flutter/bin/flutter analyze
~/workspace/toolchain/flutter/bin/flutter test
```

本轮结果写在交付说明中。原生 Swift 只能在 macOS/Xcode 或 CI 中编译验证，功能需 lhj 真机验收。

## 许可

GPL-3.0，见 `LICENSE` 与 `NOTICE`。后续若集成 AGPL 上游组件，iOS 版整体改按 AGPL-3.0 并公开对应源码。
