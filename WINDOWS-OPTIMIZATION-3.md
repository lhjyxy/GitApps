# Windows 逐行审计覆盖证明（第一批）

审计方法：全部 lib Dart + windows/runner + installer 文件逐文件扫描行数与安卓残留关键词命中；命中含数据表/注释/资产筛选口径，不等于功能残留，功能删除逐项见下。

## 本批销账
- UI：Fluent 命令栏恒定48、侧栏默认展开、状态栏、主题四档命令栏切换、Ctrl+K/F/L/逗号快捷键、卡片右键菜单（prism PopupMenu）。
- 删除：Root/Shizuku/Dhizuku 安装分流与平台方法、振动实现与设置行、电池优化行与方法、APK提取文件/入口/进度、引导页安装方式选择、第三方安装器方法。设置存档字段保留兼容旧备份（不展示不执行）。
- 原生：schtasks 每日计划任务、托盘通知 showNotification。
- 现成选型18方案：prism唯一UI体系，fluent_ui借形态不引入，system_theme/desktop_drop/WebView2 fork为后续探针候选，证据见子代理报告汇总于本文件附注。
- 待做：WebView2探针、Mica DWM、系统强调色、分区拖放、最新安卓三方合并、hidden_apps包名识别库Windows化（注册表关联已替代部分）。

| 文件 | 行数 | 安卓关键词命中 |
|---|---:|---:|
| installer/ChineseSimplified-LICENSE.txt | 22 | 0 |
| installer/ChineseSimplified.isl | 418 | 0 |
| installer/gitapps.iss | 86 | 0 |
| lib/engine/accelerator.dart | 1249 | 0 |
| lib/engine/api.dart | 3354 | 25 |
| lib/engine/authorship.dart | 14 | 0 |
| lib/engine/avatar_cache.dart | 698 | 0 |
| lib/engine/cache_cleaner.dart | 84 | 1 |
| lib/engine/config_import.dart | 265 | 0 |
| lib/engine/crash_log.dart | 65 | 0 |
| lib/engine/dock_tabs.dart | 121 | 0 |
| lib/engine/downloader.dart | 3706 | 25 |
| lib/engine/fdroid_mirrors.dart | 169 | 0 |
| lib/engine/github_auth.dart | 2208 | 2 |
| lib/engine/github_models.dart | 320 | 0 |
| lib/engine/github_preload.dart | 244 | 1 |
| lib/engine/github_read.dart | 928 | 0 |
| lib/engine/haptics.dart | 14 | 2 |
| lib/engine/hidden_apps.dart | 8604 | 1348 |
| lib/engine/image_accel.dart | 230 | 0 |
| lib/engine/install_collect.dart | 406 | 51 |
| lib/engine/l10n.dart | 700 | 2 |
| lib/engine/l10n_core.dart | 1267 | 0 |
| lib/engine/link_parse.dart | 260 | 0 |
| lib/engine/mirrors.dart | 2636 | 3 |
| lib/engine/models.dart | 667 | 17 |
| lib/engine/network_qos.dart | 49 | 1 |
| lib/engine/obtainium_io.dart | 93 | 2 |
| lib/engine/package_cleanup.dart | 56 | 0 |
| lib/engine/perf.dart | 72 | 0 |
| lib/engine/platform.dart | 609 | 20 |
| lib/engine/qr_code.dart | 402 | 0 |
| lib/engine/recheck_cache.dart | 106 | 0 |
| lib/engine/recognition_db.dart | 180 | 0 |
| lib/engine/recognition_logic.dart | 980 | 15 |
| lib/engine/recommendation.dart | 178 | 1 |
| lib/engine/recommendation_adapter.dart | 287 | 14 |
| lib/engine/recommendation_v2.dart | 5881 | 31 |
| lib/engine/repo_explore.dart | 484 | 1 |
| lib/engine/search_logic.dart | 680 | 17 |
| lib/engine/settings.dart | 1587 | 60 |
| lib/engine/share_text.dart | 27 | 0 |
| lib/engine/state.dart | 9336 | 206 |
| lib/engine/support_developer.dart | 80 | 1 |
| lib/engine/swipe_feed_logic.dart | 138 | 7 |
| lib/engine/swipe_layout.dart | 183 | 0 |
| lib/engine/tag_taxonomy.dart | 3664 | 75 |
| lib/engine/tiers.dart | 219 | 0 |
| lib/engine/translate.dart | 2494 | 2 |
| lib/engine/university_mirrors.dart | 285 | 3 |
| lib/engine/update_logic.dart | 2954 | 105 |
| lib/engine/windows_install.dart | 326 | 0 |
| lib/main.dart | 1083 | 13 |
| lib/search/concept_dictionary.dart | 722 | 2 |
| lib/search/fuzzy_scorer.dart | 254 | 0 |
| lib/search/github_query_builder.dart | 448 | 0 |
| lib/search/search_filters.dart | 363 | 0 |
| lib/search/search_pipeline.dart | 852 | 0 |
| lib/search/translation_expander.dart | 900 | 15 |
| lib/ui/bar.dart | 92 | 0 |
| lib/ui/browser.dart | 2491 | 8 |
| lib/ui/changelog.dart | 1842 | 51 |
| lib/ui/common.dart | 3942 | 13 |
| lib/ui/detail.dart | 4224 | 37 |
| lib/ui/glyphs.dart | 438 | 0 |
| lib/ui/installed.dart | 2319 | 23 |
| lib/ui/l10n.dart | 158 | 0 |
| lib/ui/link_open.dart | 700 | 0 |
| lib/ui/markdown.dart | 1570 | 3 |
| lib/ui/metrics.dart | 42 | 0 |
| lib/ui/onboarding.dart | 1523 | 2 |
| lib/ui/pages.dart | 3097 | 36 |
| lib/ui/profile.dart | 2285 | 0 |
| lib/ui/repo_pages.dart | 2409 | 13 |
| lib/ui/repo_swipe_card.dart | 855 | 1 |
| lib/ui/settings_about.dart | 5403 | 9 |
| lib/ui/swipe_feed.dart | 338 | 4 |
| windows/runner/CMakeLists.txt | 42 | 0 |
| windows/runner/Runner.rc | 122 | 0 |
| windows/runner/flutter_window.cpp | 75 | 0 |
| windows/runner/flutter_window.h | 36 | 0 |
| windows/runner/main.cpp | 78 | 0 |
| windows/runner/platform_bridge.cpp | 1041 | 19 |
| windows/runner/platform_bridge.h | 32 | 6 |
| windows/runner/resource.h | 17 | 0 |
| windows/runner/runner.exe.manifest | 15 | 0 |
| windows/runner/utils.cpp | 70 | 0 |
| windows/runner/utils.h | 20 | 0 |
| windows/runner/win32_window.cpp | 369 | 0 |
| windows/runner/win32_window.h | 103 | 0 |

合计 90 文件。

## P0 下一批销账
- 顶栏三份重复删：只留命令栏，删悬浮层与发现页头部副本，删侧栏已有的搜索/设置顶栏按钮。
- 标题栏主题同步：Dart 按浅/深/纯黑/跟随系统调用 setTitleBarDark，原生 DWM immersive dark + Win11 caption/text 色，旧系统忽略失败。
- 设置搜索双栏修复：搜索结果在双栏时左结果右分类，不再整页单栏。
- 侧栏角标/折叠持久化：prism SidebarDestination.badgeCount，应用库更新数角标；sidebarExpanded 设置持久化。
- 快捷键全修：输入框聚焦不抢键；Ctrl+1..7/K/F/L/逗号/B/Tab/Shift+Tab/Esc。
- 右键扩：卡片加收藏/点赞/复制仓库名/复制链接/浏览器；行动作右键菜单。
- 左滑禁用：SwipeRevealActions 删除横拖状态机，改右键菜单，提示文案改右键。
- SelectionArea：全应用文本可选。
- Windows 设置分类：侧边栏展开、标题栏主题、托盘任务栏、快捷键与拖放说明，搜索可达。
- 拖放反馈：原生 IDropTarget DragEnter/Leave 通知 Dart，蓝色边框遮罩提示，Drop 走原 incomingFiles；注册失败回退 DragAcceptFiles。
- 断点统一：WindowsBreakpoints compact 720/twoPane 900/expanded 1100，主界面与双栏判定共用。
- 安卓残留继续删：引导振动开关、质感振动文案、原生 installApk/openApkWith/extractApk 方法名删除；远端 apk_extract 文件若存在需 delete_file 单独删（push_files 不能删）。
