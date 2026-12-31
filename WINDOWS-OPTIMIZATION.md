# Windows 专属优化改动清单（逐文件覆盖证明）

审计范围：lib 全部 Dart + windows/runner 全部 C++，共 85 文件 100142 行，逐文件扫描 Windows 适配点（平台通道/资产/安装/文案/导航/桌面特性）。安卓基线未改。排版照安卓不变，三主题统一，不签名（用户定版）。

## 改动逐项（改什么/为什么/Windows 等价/风险/验证）

| 项 | 改什么 | 为什么 | Windows 等价 | 风险 | 验证 |
|---|---|---|---|---|---|
| 导航 | 标签栏代码全删，恒定侧边栏，窄窗折叠图标 | 用户定版固定侧边栏 | NavigationSidebar 整块贴边 | 设置旧字段保留兼容存档 | analyze 零问题，模拟机复验 |
| 挑包 | Windows 资产默认开启，架构→类型分组排序 | 默认下载包已是 Windows，排序补 portable 分档 | exe/msi>msix>zip/7z>portable，x64 本机优先 | arm64 本机未实测 | windows_install_test |
| 安装链 | 下载后按类型分流进安装 | 此前 Windows 包只下载不安装 | UAC 提权安装器/msix 应用安装程序/zip 解压/7z 系统打开/portable 直跑 | UAC 取消回退普通打开 | 模拟机逐类型复验 |
| 静默参数 | 只认 msi/nsis/inno/squirrel 确证参数 | 未知不猜 | 其余交互向导 | 文件名误标家族 | 单测 |
| Authenticode | WinVerifyTrust+签名者明示，无效停装 | 未签名包 SmartScreen 明示 | signed/unsigned/invalid/unknown | 证书链异常归 signed 待真机 | 模拟机复验 |
| 应用库 | 注册表三处枚举 Uninstall | 此前恒空 | HKLM64/WOW6432/HKCU，DisplayName/Version/Publisher/UninstallString | 条目多性能 | 模拟机复验 |
| 卸载 | 注册表 UninstallString 提权拉起+轮询消失 | 此前无入口 | 系统卸载向导 | 卸载串格式各异 | 模拟机复验 |
| 更新判定 | 卡片更新挑 Windows 包，版本比较纯函数 | 此前强制挑 APK | windowsHasUpdate | tag 格式各异 | 单测 |
| 文案设置 | 删安装方式安卓行/上滑隐藏/锁竖屏/底栏样式/仅安卓行，标签栏改侧边栏 | 安卓残留 | Windows 安装方式说明行 | 旧存档字段保留 | analyze |
| 桌面 | 单实例/gitapps 协议/Ctrl+1..7/Ctrl+K/任务栏进度 | 桌面习惯 | Mutex+HKCU 协议+ITaskbarList3 | 协议参数转发未接深链处理 | 模拟机复验 |
| 死代码 | _foot/_searchCircle/_pickInstallMethod/_installPrioritySheet 删 | 标签栏与安卓安装方式已删 | — | — | analyze 零问题 |

未接：托盘、拖拽、右键菜单、WebView2 内置浏览器、appIcon 注册表图标、协议参数深链转发。明示未做，不冒充。

## 逐文件覆盖

| 文件 | 行数 | 处置 |
|---|---|---|
| lib/main.dart | 961 | 恒定侧边栏删标签栏/快捷键/任务栏进度/协议注册 |
| lib/engine/accelerator.dart | 1248 | 审计无 Windows 适配点，原样保留 |
| lib/engine/api.dart | 3353 | 审计无 Windows 适配点，原样保留 |
| lib/engine/apk_extract.dart | 83 | 审计无 Windows 适配点，原样保留 |
| lib/engine/authorship.dart | 13 | 审计无 Windows 适配点，原样保留 |
| lib/engine/avatar_cache.dart | 697 | 审计无 Windows 适配点，原样保留 |
| lib/engine/cache_cleaner.dart | 83 | 审计无 Windows 适配点，原样保留 |
| lib/engine/config_import.dart | 264 | 审计无 Windows 适配点，原样保留 |
| lib/engine/crash_log.dart | 64 | 审计无 Windows 适配点，原样保留 |
| lib/engine/dock_tabs.dart | 120 | 审计无 Windows 适配点，原样保留 |
| lib/engine/downloader.dart | 3705 | 审计无 Windows 适配点，原样保留 |
| lib/engine/fdroid_mirrors.dart | 168 | 审计无 Windows 适配点，原样保留 |
| lib/engine/github_auth.dart | 2207 | 审计无 Windows 适配点，原样保留 |
| lib/engine/github_models.dart | 319 | 审计无 Windows 适配点，原样保留 |
| lib/engine/github_preload.dart | 243 | 审计无 Windows 适配点，原样保留 |
| lib/engine/github_read.dart | 927 | 审计无 Windows 适配点，原样保留 |
| lib/engine/haptics.dart | 87 | 审计无 Windows 适配点，原样保留 |
| lib/engine/hidden_apps.dart | 8603 | 审计无 Windows 适配点，原样保留 |
| lib/engine/image_accel.dart | 229 | 审计无 Windows 适配点，原样保留 |
| lib/engine/install_collect.dart | 405 | 审计无 Windows 适配点，原样保留 |
| lib/engine/l10n.dart | 699 | 审计无 Windows 适配点，原样保留 |
| lib/engine/l10n_core.dart | 1266 | 审计无 Windows 适配点，原样保留 |
| lib/engine/link_parse.dart | 259 | 审计无 Windows 适配点，原样保留 |
| lib/engine/mirrors.dart | 2635 | 审计无 Windows 适配点，原样保留 |
| lib/engine/models.dart | 666 | 审计无 Windows 适配点，原样保留 |
| lib/engine/network_qos.dart | 48 | 审计无 Windows 适配点，原样保留 |
| lib/engine/obtainium_io.dart | 92 | 审计无 Windows 适配点，原样保留 |
| lib/engine/package_cleanup.dart | 55 | 审计无 Windows 适配点，原样保留 |
| lib/engine/perf.dart | 71 | 审计无 Windows 适配点，原样保留 |
| lib/engine/platform.dart | 870 | Windows 通道方法 |
| lib/engine/qr_code.dart | 401 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recheck_cache.dart | 105 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recognition_db.dart | 179 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recognition_logic.dart | 979 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recommendation.dart | 177 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recommendation_adapter.dart | 286 | 审计无 Windows 适配点，原样保留 |
| lib/engine/recommendation_v2.dart | 5880 | 审计无 Windows 适配点，原样保留 |
| lib/engine/repo_explore.dart | 483 | 审计无 Windows 适配点，原样保留 |
| lib/engine/search_logic.dart | 679 | 审计无 Windows 适配点，原样保留 |
| lib/engine/settings.dart | 1586 | 审计无 Windows 适配点，原样保留 |
| lib/engine/share_text.dart | 26 | 审计无 Windows 适配点，原样保留 |
| lib/engine/state.dart | 9632 | Windows 安装分流/卸载/待安装 |
| lib/engine/support_developer.dart | 79 | 审计无 Windows 适配点，原样保留 |
| lib/engine/swipe_feed_logic.dart | 137 | 审计无 Windows 适配点，原样保留 |
| lib/engine/swipe_layout.dart | 182 | 审计无 Windows 适配点，原样保留 |
| lib/engine/tag_taxonomy.dart | 3663 | 审计无 Windows 适配点，原样保留 |
| lib/engine/tiers.dart | 218 | 审计无 Windows 适配点，原样保留 |
| lib/engine/translate.dart | 2493 | 审计无 Windows 适配点，原样保留 |
| lib/engine/university_mirrors.dart | 284 | 审计无 Windows 适配点，原样保留 |
| lib/engine/update_logic.dart | 2953 | 更新挑 Windows 包/文案 |
| lib/engine/windows_install.dart | 325 | 新增 Windows 安装链纯逻辑 |
| lib/search/concept_dictionary.dart | 721 | 审计无 Windows 适配点，原样保留 |
| lib/search/fuzzy_scorer.dart | 253 | 审计无 Windows 适配点，原样保留 |
| lib/search/github_query_builder.dart | 447 | 审计无 Windows 适配点，原样保留 |
| lib/search/search_filters.dart | 362 | 审计无 Windows 适配点，原样保留 |
| lib/search/search_pipeline.dart | 851 | 审计无 Windows 适配点，原样保留 |
| lib/search/translation_expander.dart | 899 | 审计无 Windows 适配点，原样保留 |
| lib/ui/bar.dart | 91 | 审计无 Windows 适配点，原样保留 |
| lib/ui/browser.dart | 2490 | 审计无 Windows 适配点，原样保留 |
| lib/ui/changelog.dart | 1841 | 审计无 Windows 适配点，原样保留 |
| lib/ui/common.dart | 3899 | 卡片下载 Windows 安装链 |
| lib/ui/detail.dart | 4223 | 资产分组排序/卸载分流 |
| lib/ui/glyphs.dart | 437 | 审计无 Windows 适配点，原样保留 |
| lib/ui/installed.dart | 2523 | 审计无 Windows 适配点，原样保留 |
| lib/ui/l10n.dart | 157 | 审计无 Windows 适配点，原样保留 |
| lib/ui/link_open.dart | 699 | 审计无 Windows 适配点，原样保留 |
| lib/ui/markdown.dart | 1569 | 审计无 Windows 适配点，原样保留 |
| lib/ui/metrics.dart | 41 | 审计无 Windows 适配点，原样保留 |
| lib/ui/onboarding.dart | 1585 | 审计无 Windows 适配点，原样保留 |
| lib/ui/pages.dart | 3096 | 筛选文案去安卓 |
| lib/ui/profile.dart | 2284 | 审计无 Windows 适配点，原样保留 |
| lib/ui/repo_pages.dart | 2408 | 审计无 Windows 适配点，原样保留 |
| lib/ui/repo_swipe_card.dart | 854 | 审计无 Windows 适配点，原样保留 |
| lib/ui/settings_about.dart | 5490 | 删安卓设置行/侧边栏文案/安装方式行 |
| lib/ui/swipe_feed.dart | 337 | 审计无 Windows 适配点，原样保留 |
| windows/runner/flutter_window.cpp | 74 | 传 HWND |
| windows/runner/flutter_window.h | 35 | 审计无 Windows 适配点，原样保留 |
| windows/runner/main.cpp | 56 | 单实例 |
| windows/runner/platform_bridge.cpp | 713 | 注册表枚举/Authenticode/UAC/卸载/解压/协议/任务栏 |
| windows/runner/platform_bridge.h | 26 | 持 HWND |
| windows/runner/resource.h | 16 | 审计无 Windows 适配点，原样保留 |
| windows/runner/utils.cpp | 69 | 审计无 Windows 适配点，原样保留 |
| windows/runner/utils.h | 19 | 审计无 Windows 适配点，原样保留 |
| windows/runner/win32_window.cpp | 288 | 审计无 Windows 适配点，原样保留 |
| windows/runner/win32_window.h | 102 | 审计无 Windows 适配点，原样保留 |
