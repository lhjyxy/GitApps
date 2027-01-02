# 逐文件移植覆盖表（复制时刻快照，cmp逐字节验证）

| 文件 | 行数 | 状态 |
|---|---|---|
| lib/engine/accelerator.dart | 1248 | 原样复用 |
| lib/engine/api.dart | 3353 | 原样复用 |
| lib/engine/apk_extract.dart | 83 | 原样复用 |
| lib/engine/authorship.dart | 13 | 原样复用 |
| lib/engine/avatar_cache.dart | 697 | 原样复用 |
| lib/engine/cache_cleaner.dart | 83 | 原样复用 |
| lib/engine/config_import.dart | 264 | 原样复用 |
| lib/engine/crash_log.dart | 64 | 原样复用 |
| lib/engine/dock_tabs.dart | 120 | 原样复用 |
| lib/engine/downloader.dart | 3705 | 原样复用 |
| lib/engine/fdroid_mirrors.dart | 168 | 原样复用 |
| lib/engine/github_auth.dart | 2207 | 原样复用 |
| lib/engine/github_models.dart | 319 | 原样复用 |
| lib/engine/github_preload.dart | 243 | 原样复用 |
| lib/engine/github_read.dart | 927 | 原样复用 |
| lib/engine/haptics.dart | 87 | 原样复用 |
| lib/engine/hidden_apps.dart | 8603 | 原样复用 |
| lib/engine/image_accel.dart | 229 | 原样复用 |
| lib/engine/install_collect.dart | 405 | 原样复用 |
| lib/engine/l10n.dart | 699 | 原样复用 |
| lib/engine/l10n_core.dart | 1266 | 原样复用 |
| lib/engine/link_parse.dart | 259 | 原样复用 |
| lib/engine/mirrors.dart | 2635 | 原样复用 |
| lib/engine/models.dart | 666 | 原样复用 |
| lib/engine/network_qos.dart | 48 | 原样复用 |
| lib/engine/obtainium_io.dart | 92 | 原样复用 |
| lib/engine/package_cleanup.dart | 55 | 原样复用 |
| lib/engine/perf.dart | 71 | 原样复用 |
| lib/engine/platform.dart | 805 | 原样复用 |
| lib/engine/qr_code.dart | 401 | 原样复用 |
| lib/engine/recheck_cache.dart | 105 | 原样复用 |
| lib/engine/recognition_db.dart | 179 | 原样复用 |
| lib/engine/recognition_logic.dart | 979 | 原样复用 |
| lib/engine/recommendation.dart | 177 | 原样复用 |
| lib/engine/recommendation_adapter.dart | 286 | 原样复用 |
| lib/engine/recommendation_v2.dart | 5880 | 原样复用 |
| lib/engine/repo_explore.dart | 483 | 原样复用 |
| lib/engine/search_logic.dart | 678 | 原样复用 |
| lib/engine/settings.dart | 1586 | 改动适配（Windows默认：玻璃0实色/下载包Windows/仅APK关，diff 18行） |
| lib/engine/share_text.dart | 26 | 原样复用 |
| lib/engine/state.dart | 9562 | 原样复用 |
| lib/engine/support_developer.dart | 79 | 原样复用 |
| lib/engine/swipe_feed_logic.dart | 137 | 原样复用 |
| lib/engine/swipe_layout.dart | 182 | 原样复用 |
| lib/engine/tag_taxonomy.dart | 3662 | 原样复用 |
| lib/engine/tiers.dart | 218 | 原样复用 |
| lib/engine/translate.dart | 2493 | 原样复用 |
| lib/engine/university_mirrors.dart | 284 | 原样复用 |
| lib/engine/update_logic.dart | 2947 | 原样复用 |
| lib/main.dart | 1340 | 原样复用 |
| lib/search/concept_dictionary.dart | 721 | 原样复用 |
| lib/search/fuzzy_scorer.dart | 253 | 原样复用 |
| lib/search/github_query_builder.dart | 447 | 原样复用 |
| lib/search/search_filters.dart | 362 | 原样复用 |
| lib/search/search_pipeline.dart | 851 | 原样复用 |
| lib/search/translation_expander.dart | 899 | 原样复用 |
| lib/ui/bar.dart | 91 | 原样复用 |
| lib/ui/browser.dart | 2490 | 改动适配（Windows 走 WebView2 适配层 browser_windows.dart，选型见 WINDOWS-WEBVIEW2-SELECTION.md；未真机验证） |
| lib/ui/changelog.dart | 1841 | 原样复用 |
| lib/ui/common.dart | 3885 | 原样复用 |
| lib/ui/detail.dart | 4217 | 原样复用 |
| lib/ui/glyphs.dart | 437 | 原样复用 |
| lib/ui/installed.dart | 2523 | 原样复用 |
| lib/ui/l10n.dart | 157 | 原样复用 |
| lib/ui/link_open.dart | 699 | 原样复用 |
| lib/ui/markdown.dart | 1569 | 原样复用 |
| lib/ui/metrics.dart | 41 | 原样复用 |
| lib/ui/onboarding.dart | 1585 | 原样复用 |
| lib/ui/pages.dart | 3096 | 原样复用 |
| lib/ui/profile.dart | 2284 | 原样复用 |
| lib/ui/repo_pages.dart | 2408 | 原样复用 |
| lib/ui/repo_swipe_card.dart | 854 | 原样复用 |
| lib/ui/settings_about.dart | 5826 | 原样复用 |
| lib/ui/swipe_feed.dart | 337 | 原样复用 |

合计 74 文件 98971 行；原样 72，适配 2，删除 0。
prism_ui third_party 156 Dart 文件 52049 行原样；assets/test 原样。
Kotlin 5 文件 5900 行不移植，替代见 FLUTTER-PROBE-REPORT.md 插件缺口节。
注：复制后安卓主线继续改动，同步增量列批E。
