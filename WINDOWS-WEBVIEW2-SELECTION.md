# Windows 内置浏览器选型（WebView2 fork 探针，2027-01-02 批 B）

> 结论先行：**组装 `webview_flutter_windows` 1.4.0（omar-hanafy 维护 fork，BSD-3）**，
> 已接线 `lib/ui/browser.dart` 外壳（适配层 `lib/ui/browser_windows.dart`），
> `flutter analyze` 改动文件零问题、相关单测全过。
> **未验证**：本机 Linux 无 MSVC，C++/插件原生编译、CI Windows 构建、
> ARM64 模拟机与真机行为全部未跑——接线成立 ≠ 已可用，见文末清单。

## 需求口径（对照安卓 WebViewPlatformView 既有协议）

外壳 `browser.dart` 已有完整协议，选型必须能对位，不为插件重写外壳：

- 方法：`load/reload/back/forward/stop/evalJs/setDesktopMode/find/findNext/
  clearFind/setTextZoom/setBlockImages/scrollTop/clearCache/clearCookies/clearHistory`
- 事件：`progress/page/pageStarted/pageFinished/loadError/findResult/download/external`
- 硬约束：网页必须嵌进 Flutter 界面（液态玻璃工具栏/看门狗遮罩要压在网页上，
  独立窗口或原生子窗口 airspace 都不合格）；JS 执行+返回值（翻译抽取/回填、
  登录词典、设备码填入）；下载拦截确认（不静默落盘）；凭据页不抽取翻译；
  免费、不注册、许可与 GPL-3.0 兼容；Flutter ≥3.47 / Dart ^3.14.4 现工程下限；
  安装包体积敏感（CEF 全量打包出局，除非别无选择）。

## 候选对比（17 个）

| # | 候选 | 形态 | 维护/版本（2027-01-02 核查） | 许可 | 判定 |
|---|---|---|---|---|---|
| 1 | **webview_flutter_windows**（omar-hanafy fork） | WebView2 离屏合成 Flutter Texture，无 airspace | 活跃：1.4.0（pub 解析实证），WebView2 SDK 1.0.3967.48、WIL 1.0.260126.7、C++23（PRIVATE 不抬应用语言级）；修上游焦点丢失 #230；自带 Dart+C++ 测试 | BSD-3 | **选定**：唯一同时满足嵌入合成+焦点修复+活跃维护+API 对位（见下映射） |
| 2 | webview_windows（jnschulze 原版） | 同上（fork 上游） | 停滞：0.4.0，2024-02 后无更新，焦点丢失等已知问题未修 | BSD-3 | 淘汰：fork 已全面取代 |
| 3 | zikzak_webview_windows | WebView2，带 DevTools 协议 API | 新：2026-11 首发、12 月更新，生态小 | BSD-3 | 观察：太新、无采用度证据 |
| 4 | flutter_inappwebview + flutter_inappwebview_windows | WebView2，API 最全（拦截请求/进度/下载） | 主包 6.1.5 稳定线、6.2.0-beta.3；Windows 实现 0.6.0（beta 线 0.7.0-beta.3） | Apache-2.0 | 次选：功能最全但引入全平台大依赖链（Android/iOS/macOS 实现一并进包与构建），Windows 实现仍 beta；本工程安卓已有自研 WebView，不需要它跨平台 |
| 5 | telosnex_inappwebview（fork） | 同 4 | 2026-11 首发 fork，Windows 1.0.x 活跃更新，VS2026/WebView2 SDK 1.0.4078.44 | Apache-2.0（随上游） | 观察：fork 动因与长期维护未明 |
| 6 | generic_inappwebview_windows | 同 4 的 Windows 实现变体（扩展请求头） | 2026-12 首发 | 随上游 | 淘汰：单点变体，无独立价值 |
| 7 | webview_all / webview_all_windows | 实现 webview_flutter 接口，全平台 | 1.1.2（2026-06），Windows Win10 1809+ WebView2 | 未逐项核 | 观察：接口层多一层，Windows 实现成熟度证据弱于 #1 |
| 8 | webview_flutter（官方） | Android/iOS/macOS | 官方维护 | BSD-3 | 不可用：无 Windows 实现 |
| 9 | desktop_webview_window | **独立原生窗口**（非嵌入） | 活跃：0.4.x，WebView2 SDK 1.0.4258.31，支持 ARM64 | Apache-2.0 | 淘汰：独立窗口丢外壳（地址栏/翻译/看门狗全没），只适合外开场景 |
| 10 | webview_cef（hlwhl） | CEF 149 离屏 Texture，GPU 零拷贝 | 活跃，0.5 大改版，Win10 x64 | 未逐项核 | 淘汰：CEF 二进制 ~100MB+ 随包、构建下载大包，与体积口径冲突；WebView2 系统自带零体积 |
| 11 | flutter_chromium_webview | CEF OSR Texture | 0.5.x，Win x64，软件合成、IME/拖放未完 | 未逐项核 | 淘汰：同 #10 且更不成熟 |
| 12 | webview_cef（SinyimZhi 旧版） | CEF，Win7+ | API 不稳定、重开发中 | 未逐项核 | 淘汰 |
| 13 | WebView2 SDK 直写 runner C++ | 自研离屏捕获+Texture 桥 | 微软官方 SDK 免费 | 微软 SDK 条款 | 淘汰：等于重造 #1（Graphics.Capture 合成/焦点/输入法全是深水区），组装厂口径明确不自写 |
| 14 | webview/webview（C 库）FFI | 独立窗口 WebView2 | 活跃小库 | MIT | 淘汰：独立窗口+FFI 自维护桥 |
| 15 | wry（Tauri Rust）FFI | 独立窗口/子窗口 | 活跃 | MIT/Apache-2.0 | 淘汰：同 #14 且引入 Rust 工具链 |
| 16 | Electron/CEF 换壳 | 整应用换运行时 | — | MIT/CEF 条款 | 淘汰：与 Flutter 主线冲突 |
| 17 | 系统浏览器外开（现状） | ShellExecute | 已实现 | — | 保留为兜底：Runtime 缺失/初始化失败时占位引导，登录授权码路径不变 |
| 18 | flutter_html 等 HTML 渲染 | Dart 渲染子集 | — | 各种 | 淘汰：不是浏览器，GitHub 页面/登录不可用 |

分布形态（非控件，附带决策）：WebView2 Runtime 走 **Evergreen**——Win11 预装、
Win10 1803+ 多数已推送；不随包 Fixed Version（>250MB）。Runtime 缺失时
`initialize()` 抛 `environment_creation_failed`，外壳占位明示并引导系统浏览器；
是否随安装器带 ~2MB Evergreen Bootstrapper 待真机确认缺失率后再定，本批不加。

## 接线映射（已落地）

- 依赖：`pubspec.yaml` 加 `webview_flutter_windows: ^1.4.0`（`flutter pub add`
  实证解析 1.4.0）；`windows/flutter/generated_plugin_registrant.cc` 已自动
  注册插件。构建时插件 CMake 经 NuGet 下载 WebView2 SDK/WIL（CI 有网可过，
  离线构建会失败——已知代价）。
- 适配层 `lib/ui/browser_windows.dart`：`WindowsWebview.invoke()` 与安卓通道
  同名方法分发；事件同名同形回调 `browser.dart._handleWebEvent`，外壳零分叉。
  - `load/reload/back/forward/stop` → `loadUrl/reload/goBack/goForward/stop`；
    镜像域名凭据路径改官方直连（`Accelerator.credentialDirectUrl`，与安卓
    原生拦截同口径）在 load 与 URL 变化两处都做。
  - `evalJs` → `executeScript`，结果重新 JSON 编码保持安卓协议；
    现有脚本全是 IIFE 表达式，与 WebView2 ExecuteScript 语义兼容。
  - `setDesktopMode` → `setUserAgent`（桌面/移动 UA）+ reload。
  - `setTextZoom` → `setZoomFactor`；`clearCache/clearCookies` 直达；
    profile 目录固定 `%APPDATA%\GitApps\WebView2`（supportDir 下），
    环境引用计数归零后下次打开重新配置，防 Cookie 像丢失。
  - 弹窗 `sameWindow`（target=_blank 不丢页）；右键菜单用 WebView2 原生；
    DevTools 用户入口关；网页权限（摄像头/麦克风/定位/通知/剪贴板读）一律拒绝。
  - 页内点击守卫脚本（document-created 注入）：下载链接与非 http(s) 外链
    拦下回报 Dart，走既有下载确认/外链白名单。
  - 诊断页 `webViewInfo()` 改读 `WebviewController.getWebViewVersion()` 真实
    Runtime 版本，缺失回空如实显示未知（原生 `webViewVersion` 通道不再被调用）。

## 已知差异（如实入账，不冒充等价）

1. **下载无法取消**：插件 DownloadStarting 只回报不拦截（已核插件原生源码
   `put_Handled(TRUE)` 后下载照常落系统下载目录）。点击触发已被页内脚本
   拦截走应用内确认；脚本主动触发（location 跳转等）仍落系统下载目录，
   外壳弹提示明示路径。根治需插件加取消 API 或 fork，上游议题候选。
2. **无加载百分比**：`loadingState` 只有 loading/completed，progress 映射
   10/100。看门狗/早译阈值照常工作，进度条不假装精确。
3. **清除历史无 API**：清缓存+Cookie 后如实报错，不假装已清。
4. **无图模式只隐藏不省流量**：页内 CSS 隐藏图片，图片照常下载
   （安卓是原生拦截）。省流量需请求拦截 API，插件未暴露。
5. **页内查找计数为估算**：按正文 innerText 计数，隐藏文本不计；
   高亮滚动用 `window.find`。
6. **系统下限 Win10 1809+**（Graphics.Capture）；安装器 MinVersion 已是
   10.0，与此兼容但 1809 前小版本会初始化失败走占位兜底。
7. **构建期联网**：插件 CMake 下载 NuGet 包；CI 可过，离线/内网构建失败。

## 未验证清单（下一批真机/CI 逐项过）

- [ ] CI `flutter build windows --release` 编译通过（插件 C++23/NuGet 拉取）
- [ ] ARM64 Win11 模拟机（x64 仿真）打开内置浏览器：GitHub 仓库页/登录页
      渲染、输入法、焦点切换（点网页↔点外壳）、右键菜单、缩放
- [ ] 登录闭环：设备码自动填入、登录词典翻译、凭据页不抽取、看门狗三出口
- [ ] 网页翻译抽取/回填/增量续译在 WebView2 DOM 上行为与安卓一致
- [ ] 下载链接点击确认→下载引擎；脚本触发下载提示路径真实
- [ ] Runtime 缺失机器（或改名模拟）占位引导成立
- [ ] 玻璃工具栏/遮罩压在 Texture 上合成无闪烁、滚动帧率可接受
- [ ] 关闭再开浏览器 Cookie 保持（profile 目录复用）

## 附：同批 JumpList

任务栏右键任务（发现/搜索/应用库/设置）走原生 `ICustomDestinationList`
（Flutter 生态无现成包，见 WINDOWS-EXISTING-SOLUTIONS-2027-01-02.md §2），
AUMID `lhjyxy99.GitApps` 三处一致（main.cpp 进程/安装器快捷方式/跳转列表），
任务参数 `--tab=name` 经单实例转发或冷启动 initialUrl 规范成
`gitapps://tab/name`，Dart 切标签（隐藏标签走独立页入口）；用户移除的任务
不重复添加；全部失败静默。同样未真机验证（右键任务栏实际显示与点击）。
