# Windows 专属功能现成开源方案调研（2027-01-02）

> 范围：GitApps Flutter Windows 版的 Windows 专属功能逐项找现成开源方案——托盘、任务栏进度/跳转列表、协议深链、拖放、快捷键、右键菜单、窗口记忆、计划任务、注册表应用库、WebView2、安装器、单实例、通知，共 13 类、30+ 候选。
> 口径：组装厂模式——优先组装现成件，实在没有或组装代价高于自写才自写，并写明理由。本文件只做选型，不改代码。
> 核查方式：2027-01-02 以 pub.dev 包页/许可页、GitHub 仓库页、Microsoft Learn 检索结果为准；版本号与“最近更新”为检索时 pub.dev 显示值，引入前须在目标 Flutter 版本上再跑一次 `flutter pub add --dry-run` 复核解析结果。未做真机/模拟机验证的，一律标注未验证。

## 0. 先说清现状与约束（选型的前提）

- 现工程 `pubspec.yaml`：Flutter `>=3.47.0`、Dart `^3.14.4`，第三方依赖只有 `crypto`（BSD-3）与自包含的 `prism_ui`（GPL-3.0）。即当前 Windows 专属功能几乎全是自写原生桥：`windows/runner/platform_bridge.cpp`（1132 行）+ `main.cpp`（单实例/协议转发）+ `win32_window.cpp`，Dart 侧 `lib/engine/platform.dart`。
- 已自写实现（据源码盘点）：托盘图标与右键菜单、拖放（`dragHover`/`incomingFiles`）、`gitapps://` 协议注册（HKCU）与单实例转发、任务栏进度（`ITaskbarList3::SetProgressValue`）、注册表三处 Uninstall 枚举应用库 + 图标提取、Authenticode 校验、安装分流、DPAPI 安全存储、标题栏深色。安装器已用 Inno Setup（`installer/gitapps.iss`，见 `INSTALLER.md`）。
- 因此本调研的真实问题不是“从零选什么”，而是三选一：①保留自写（已跑通、零依赖）；②换现成包（少维护原生代码，但引入依赖链与 SDK 门槛）；③新功能直接组装（尚无自写实现处）。
- **关键门槛变化**：leanflutter 家族（tray_manager / window_manager / hotkey_manager / launch_at_startup / protocol_handler / local_notifier）2026 年底已整体迁移到统一 C++ 核心 `nativeapi`，最新版普遍要求 **Flutter 3.50 / Dart 3.14+**（如 tray_manager 0.9、window_manager 0.7、hotkey_manager 0.4、launch_at_startup 0.6）。本工程下限是 Flutter 3.47：要么升 Flutter 下限，要么锁旧版（0.5.x/0.2.x 线，维护已停在旧架构）。这是所有 leanflutter 候选共同的引入成本，必须整批评估，不能逐个零敲。
- 许可兼容：本项目 GPL-3.0。MIT / BSD-3 / Apache-2.0 均可单向并入 GPL-3.0；EUPL-1.2（contextmenu）与 GPL 兼容性需单独核，默认不用；WiX 的 MS-RL + v6 维护费（OSMF）与“不付费”口径有摩擦，默认不用（与 `INSTALLER.md` 既有结论一致）。

## 1. 托盘（系统托盘图标 + 菜单）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| tray_manager | https://pub.dev/packages/tray_manager ；https://github.com/leanflutter/tray_manager.git | 活跃：0.9.x，pub.dev 2026-12-01 更新；已转 nativeapi 核心 | MIT | 图标/tooltip/标题/右键菜单齐全，Win/macOS/Linux。0.9 要求 Flutter 3.50/Dart 3.14 |
| system_tray | https://pub.dev/packages/system_tray | **停滞**：2.0.3，2023-04-19 后无更新 | MIT | 老牌但已三年未发版，不选 |
| tray_core | https://pub.dev/packages/tray_core | 新包：1.0.1，2026 年底发布，纯 Dart+FFI（`Shell_NotifyIconW`） | Apache-2.0 | 无 C++/CMake 插件包装、x64+arm64；但太新、生态未验证，只作观察 |
| 现自写（platform_bridge.cpp） | 本仓 `windows/runner/platform_bridge.cpp` | 已实现并随包交付 | GPL-3.0（本项目） | Shell_NotifyIcon + HMENU，功能够用（打开/退出） |

**结论：保留自写，暂不组装。** 理由：托盘需求只有图标+两三项菜单，自写已跑通；换 tray_manager 须连带升 Flutter 3.50 并引入 nativeapi 依赖链，收益（少维护 ~百行 C++）小于回归风险。若将来整批引入 leanflutter/nativeapi（见 §14），托盘随批切换到 tray_manager，删除自写段。

## 2. 任务栏进度 / 跳转列表（Jump List）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| ITaskbarList3（系统 COM API） | Microsoft Learn `ITaskbarList3::SetProgressState/SetProgressValue`（检索实证） | 系统 API，Win7+ | 系统组件 | 进度/覆盖图标/缩略图按钮的唯一正道；无成熟 Flutter 包封装 |
| ICustomDestinationList（系统 COM API） | https://learn.microsoft.com/en-us/windows/win32/api/shobjidl_core/nn-shobjidl_core-icustomdestinationlist | 系统 API，Win7+ | 系统组件 | 自定义跳转列表（任务/最近/常用/自定义类别），须设 AppUserModelID；系统不主动查询，应用须主动 CommitList |
| 现自写进度（platform_bridge.cpp `taskbarProgress`） | 本仓 | 已实现 | GPL-3.0 | 已用 ITaskbarList3，下载进度上任务栏 |
| 跳转列表现成 Flutter 包 | pub.dev 检索无成熟候选 | — | — | 只有 .NET 侧 Vanara 等封装（非 Flutter 生态），不可直接组装 |

**结论：进度保留自写；跳转列表如要做，自写 COM（无现成包）。** 理由：Flutter 生态无任务栏/跳转列表现成包，这是“实在找不到才自己做”的典型。跳转列表建议只做 Tasks（打开发现/搜索/应用库/检查更新，用 IShellLink 带启动参数），不做 Recent/Frequent（文件型应用才有意义）；前提是先定死 AppUserModelID 并与安装器快捷方式一致，否则列表挂不上。未验证：ARM64 仿真下任务栏行为。

## 3. 协议深链（gitapps:// 注册 + 接收）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| protocol_handler | https://pub.dev/packages/protocol_handler/license ；publisher 页 https://pub.dev/publishers/leanflutter.dev/packages | 活跃：0.3.1，2026-12-01 更新 | MIT | 注册+处理自定义协议，Win/Android/iOS/macOS；Windows 实现旧版依赖 win32_registry |
| app_links | https://pub.dev/packages/app_links | 活跃：7.2.2，2026-10-06 更新，下载量大 | Apache-2.0 | 深链全平台含 Windows 自定义 scheme；但 **Windows 注册表注册不代劳**，官方文档要求自己写注册（可用 win32_registry）+ 改 win32_window 转发 |
| 现自写 | 本仓 `main.cpp` + `platform_bridge.cpp` `registerProtocol` + Inno 写 HKLM | 已实现：HKCU 覆盖当前 exe 路径、单实例转发参数 | GPL-3.0 | 冷启动/热转发两路已通 |

**结论：保留自写。** 理由：app_links 在 Windows 上省掉的只是 Dart 侧 stream，注册表与转发（最易错的部分）仍须自写，组装收益低；protocol_handler 虽全包，但与单实例转发强耦合，换它等于重做冷/热两路并回归。若将来要支持 https App Links（域名验证那套），再评估 app_links。

## 4. 拖放（文件/文本/链接拖入）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| desktop_drop | https://pub.dev/packages/desktop_drop | 活跃：0.9.2，2026-10-20 更新；MixinNetwork 维护，LocalSend 等大项目在用 | Apache-2.0（vendored Dart API DL 为 BSD） | 文件/目录/文本/URL 拖入，逐目标接受判定；0.9 改 API，要求 Flutter 3.47.7/Dart 3.13.5+ |
| super_drag_and_drop | https://pub.dev/packages/super_drag_and_drop/license | 半停滞：最新 2025-06-11，长期 dev 版线 | MIT | 双向拖放（拖出到其他应用）最强，但版本线不稳、体积大 |
| 现自写 | 本仓 `dragHover`/`incomingFiles` | 已实现基础拖入 | GPL-3.0 | OLE 拖放自写，悬停反馈已有 |

**结论：拖入保留自写；若要“拖出”（如把安装包拖到资源管理器/聊天窗口），组装 super_drag_and_drop 或等 desktop_drop 补拖出。** 理由：当前需求是拖入导入/安装，自写已覆盖；desktop_drop 是本类最值得的组装候选（维护与采用度双高、许可干净），但与自写功能重叠，切换须整批回归悬停/多文件/目录/文本四路。列为“可组装、非必须”，优先级低于 WebView2 与通知。

## 5. 快捷键（应用内 + 全局热键）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| hotkey_manager | https://pub.dev/packages/hotkey_manager | 活跃：0.4.1，2026-11-22 更新，转 nativeapi/FFI | MIT | 系统级+应用内热键；Windows 只报 key-down、保留自动重复；要求 Flutter 3.50/Dart 3.14 |
| Flutter 框架 Shortcuts/Actions + HardwareKeyboard | Flutter SDK 内置 | 官方 | BSD-3 | 应用内快捷键正道，零依赖 |
| 现自写/框架内实现 | 本仓设置页已有快捷键说明 | 应用内已做 | GPL-3.0 | 全局热键未做（也未见强需求） |

**结论：应用内用框架 Shortcuts（组装官方件）；全局热键暂不做，要做则组装 hotkey_manager。** 理由：全局热键是侵入性功能（与系统/其他软件冲突、须可关可改键），没有明确需求前不引入；真要做时 hotkey_manager 是唯一成熟候选，不自写 RegisterHotKey 轮子。

## 6. 右键菜单（应用内上下文菜单 / 原生菜单）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| contextual_menu（leanflutter） | https://pub.dev/packages/contextual_menu | **已 discontinued**，官方标注迁移 nativeapi；0.1.3，2025-11-01 | MIT | 原生上下文菜单；停更，不新引入 |
| nativeapi（菜单能力） | https://pub.dev/publishers/leanflutter.dev/packages （nativeapi 0.6.4，2026-12 更新） | 活跃 | MIT | leanflutter 新统一核心，含菜单/托盘/窗口/热键/通知；是 contextual_menu 的继任路线 |
| flutter_context_menu | https://pub.dev/packages/flutter_context_menu | 活跃度中：0.4.x，2025-08 更新 | BSD-3 | 纯 Flutter 绘制菜单，跨平台；与 prism 视觉体系冲突风险 |
| context_menus | https://pub.dev/packages/context_menus | 停滞：1.2.0，约 2024 年后无更新 | MIT | 纯 Flutter，右键/长按 |
| contextmenu | https://pub.dev/packages/contextmenu/versions | 停滞：3.0.0，2022-03 | EUPL-1.2 | 许可与 GPL 兼容性需核 + 停更，双淘汰 |
| prism_ui 现有菜单件 + 自写触发 | 本仓 third_party/prism_ui | 现行 UI 体系 | GPL-3.0 | 用户定版“不用自己做的 UI、用组件库现成件” |

**结论：应用内右键菜单用 prism 现成件（组装组件库），不引入第三方菜单包；原生菜单（托盘/任务栏）维持自写 HMENU。** 理由：第三方纯 Flutter 菜单与 prism 液态玻璃视觉不一致，等于自绘一套 UI，违反定版；原生菜单需求已被托盘自写覆盖。contextual_menu 已停更更不能新引入，其继任 nativeapi 只在整批迁移时考虑。

## 7. 窗口记忆（位置/大小/最大化恢复）与窗口控制

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| window_manager | https://github.com/leanflutter/window_manager ；publisher 页同上 | 活跃：0.7.2，2026-12 更新，851 stars | MIT | 尺寸/位置/显隐/关闭拦截/事件全包；0.7 要求 Flutter 3.50/Dart 3.14，转 nativeapi |
| bitsdojo_window | leanflutter awesome 清单收录（https://github.com/leanflutter/awesome-flutter-desktop ） | 长期低维护 | MIT（以仓库为准，引入前复核） | 自定义边框/标题栏按钮；与现自写标题栏重叠 |
| 现自写 win32_window + Dart 侧存档 | 本仓 `windows/runner/win32_window.cpp` | 已实现窗口创建/标题栏深色 | GPL-3.0 | 窗口记忆（恢复上次位置大小）逻辑简单：存档 + 启动 SetWindowPos + 多屏/缩放校验 |

**结论：窗口记忆自写（小逻辑）；窗口控制整体保留自写，不引入 window_manager。** 理由：window_manager 与现自写 win32_window/标题栏/单实例/托盘关闭拦截全线重叠，引入等于换窗口层地基，回归面最大；窗口记忆本身只是存档读写+边界钳制（显示器拔掉后坐标失效须钳回可见区），自写可控且可单测。若将来整批 nativeapi 化，window_manager 是批内第一候选。

## 8. 计划任务（后台定时检查更新等）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| schtasks（系统命令行） | Microsoft 官方工具；用法见检索 https://vmheaven.io/blog/guides/windows-task-scheduler （转述 Microsoft Learn） | 系统组件 Win10/11 | 系统组件 | `/create /tn /tr /sc /mo /f`，用户级任务免管理员；`/query` 查状态 |
| PowerShell ScheduledTasks 模块 | 系统组件 | 系统组件 | 系统组件 | Register-ScheduledTask 等，表达力强但要起 PowerShell 进程、执行策略风险 |
| Task Scheduler COM（ITaskService） | Microsoft Learn | 系统 API | 系统组件 | 最正规，但 COM 样板多 |
| launch_at_startup（登录自启，非计划任务） | https://pub.dev/packages/launch_at_startup | 活跃：0.6.0，2026-12-04 | MIT | 写 HKCU Run / MSIX 快捷方式；只解决“登录启动”，不解决“每 N 小时” |
| Flutter 现成计划任务包 | pub.dev 无成熟 Windows 计划任务包（workmanager 为移动端） | — | — | 无可组装件 |

**结论：自写 schtasks 调用（组装系统件）。** 理由：无 Flutter 现成包；schtasks 是系统现成件，参数面小、可单测命令拼装、失败可读回 `/query` 明示。纪律：任务名固定带应用标识、`/f` 覆盖重建、只建当前用户级任务不提权、卸载时由安装器或应用清理、设置页明示任务状态（现设置页已有计划任务状态文案位）。登录自启若要做，优先 launch_at_startup 或自写 HKCU Run（二选一，与 nativeapi 整批决策绑定）。

## 9. 注册表应用库（已装应用枚举/图标/卸载）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| win32_registry | publisher 页 https://pub-web.flutter-io.cn/publishers/halildurmus.dev/packages （3.0.3） | 维护中：约 8 个月前发版 | BSD-3 | 类型安全注册表 API，基于 win32 FFI；halildurmus 维护 |
| win32（FFI 绑定全集） | https://pub.dev/packages/win32/versions/5.15.0 （6.4.0 为新线） | 活跃，Flutter Favorite | BSD-3 | 几乎全 Win32/COM 的 Dart FFI 绑定；引入即大依赖面 |
| 现自写枚举 | 本仓 platform_bridge.cpp 三处 Uninstall（HKLM 64/32 + HKCU）+ DisplayIcon 提取 | 已实现并交付 | GPL-3.0 | 含 SystemComponent 过滤、卸载串、版本/发布者/安装日期 |

**结论：保留自写。** 理由：应用库枚举不是“读一个键”，而是三视图合并、去重、过滤、图标提取、卸载串解析的业务逻辑，现成包只省 RegOpenKey 样板；为此引入 win32 FFI 全集（或 win32_registry+win32 传递依赖）不划算，且 Dart 侧枚举大注册表有性能与异常隔离问题（现 C++ 侧已处理）。win32_registry 仅在将来 Dart 侧需要零星注册表读写（如协议注册改 Dart 实现）时再评估。

## 10. WebView2（内置浏览器）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| webview_windows（原版） | https://pub.dev/packages/webview_windows | **停滞**：0.4.0，2024-02-17 后无更新 | BSD-3 | jnschulze 原作，WebView2 离屏合成；Win10 1809+，须 WebView2 Runtime |
| webview_flutter_windows（维护 fork） | https://pub.dev/packages/webview_flutter_windows ；https://github.com/omar-hanafy/webview_flutter_windows.git | 活跃：1.3.2，2026-11/12 仍更新 | BSD-3 | fork 修复焦点丢失等问题，更新 WebView2 SDK/WIL，Flutter 3.44+/Dart 3.12+；与官方 webview_flutter 无关、沿用 webview_windows API |
| zikzak_webview_windows（另一 fork） | https://pub.dev/packages/zikzak_webview_windows | 新：2026-11-16 首发，2026-12-26 更新 | BSD-3 | 带 DevTools 协议 API；为其 inappwebview 配套，生态小 |
| 现状：无内置 WebView，系统浏览器打开 | 本仓 `WINDOWS-OPTIMIZATION-2.md` 已记录此缺口 | 占位明示 | — | 登录走系统浏览器（安全口径），README/仓库页浏览体验受限 |

**结论：组装 webview_flutter_windows（本调研最明确的“该组装”项），单批探针先行。** 理由：WebView2 离屏合成（Windows.Graphics.Capture）是深水区，自写等于重造一个浏览器控件，绝不自写；原版已停滞两年，fork 是唯一活跃路线。探针必须先验证：①WebView2 Runtime 缺失时引导安装/回退系统浏览器（Evergreen 引导器随包或下载，二选一并明示体积）；②ARM64 仿真下可用性；③与 prism 玻璃层叠加时的合成与输入法、右键菜单、下载拦截；④登录页仍走系统浏览器不内嵌凭据（既有安全定版不破）。未验证前不默认开启。

## 11. 安装器

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| Inno Setup | 本仓 `INSTALLER.md` 已选型；官方翻译 https://jrsoftware.org/inno-setup/translations | 活跃 | 改 BSD，商用请购授权（本项目开源免费） | 现行方案：中文向导、卸载项、协议注册、AppMutex、x64compatible 覆盖 ARM64 Win11 仿真 |
| NSIS | 对比见 https://omnihorn.com/blog/windows-installer-software-compared | 活跃 | zlib | 脚本全手写，中文向导不如 Inno 现成；备选 |
| WiX | 同上对比 | 活跃，v6 起 OSMF 维护费 | MS-RL + 维护费 | MSI 企业场景；与不付费口径摩擦，不用 |
| msix（Flutter 打包工具） | https://github.com/YehudaKremer/msix ；3.18.0，2026-06-27 | 维护中 | MIT | 生成 MSIX：包身份、干净卸载、通知/跳转列表更正规；但须签名证书，侧载分发门槛高 |
| Velopack | 对比见上 | 活跃 | MIT | 安装+增量更新一体；自更新立项时再评估 |

**结论：维持 Inno Setup（已组装、已交付）；MSIX 只作远期备选。** 理由：与 `INSTALLER.md` 既有选型一致，本调研无新证据推翻。MSIX 的包身份对通知（§13）、跳转列表（§2）有加成，但签名与分发成本与当前“不签名、直链下载”定版冲突，用户改口前不推进。

## 12. 单实例

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| windows_single_instance | https://pub.dev/packages/windows_single_instance | 维护中：1.2.0，2026-06-16（跟进 win32 v6） | MIT | Dart 侧 ensureSingleInstance + 回调带启动参数、拉前台；依赖 ffi+win32 |
| windows_single_launch | https://pub.dev/packages/windows_single_launch/versions/0.0.4/license | 停滞：2023 年后无更新 | MIT | 小包，已停更 |
| 现自写 | 本仓 `main.cpp` 命名互斥 + 协议参数转发 + AppMutex 与安装器联动 | 已实现 | GPL-3.0 | 与 Inno AppMutex 同名联动是现成包给不了的 |

**结论：保留自写。** 理由：自写已与安装器升级提示、协议热转发三方联动；换包要引入 win32 FFI 依赖且丢 AppMutex 联动，纯负收益。

## 13. 通知（Windows Toast）

| 候选 | 链接 | 维护状态 | 许可 | 说明 |
|---|---|---|---|---|
| flutter_local_notifications | 文档 https://pub.dev/documentation/flutter_local_notifications/23.1.0/ ；23.2.0 | 活跃，Flutter Favorite，dexterx.dev | BSD-3 | 全平台；Windows 走 C++/WinRT Toast；**无包身份时 cancel/getActive 不可用**，周期通知 Windows 不支持 |
| local_notifier | https://pub.dev/packages/local_notifier | pub 版停滞：0.1.6，2024-04-05；仓库已转 nativeapi 开发线未发版 | MIT | 桌面专用，WinToast 路线，shortcutPolicy 建开始菜单快捷方式 |
| 现状：无系统通知（应用内提示） | 本仓 | — | — | 更新提醒靠应用内徽标 |

**结论：要做系统通知则组装 flutter_local_notifications，单批探针；不自写 Toast。** 理由：Toast 涉及 AppUserModelID、开始菜单快捷方式、激活回调、包身份差异，自写坑多；flutter_local_notifications 维护与采用度碾压 local_notifier。探针须验证：非 MSIX（Inno 安装）下通知显示/点击拉起/图标、与单实例转发衔接、专注助手/勿扰时行为。local_notifier 的 nativeapi 新线若发版且整批引入 nativeapi，可再比一次。

## 14. 总选型表与落地顺序

| 类别 | 结论 | 一句话理由 |
|---|---|---|
| 托盘 | 保留自写 | 已跑通，换包须升 Flutter+引 nativeapi |
| 任务栏进度 | 保留自写 | 无现成包，系统 COM 已用对 |
| 跳转列表 | 自写 COM（如做） | 无 Flutter 现成包 |
| 协议深链 | 保留自写 | 现成包在 Windows 仍要自写注册与转发 |
| 拖放 | 拖入保留自写；拖出组装 super_drag_and_drop | desktop_drop 为可组装备选 |
| 快捷键 | 框架 Shortcuts；全局热键组装 hotkey_manager（如做） | 不自写 RegisterHotKey |
| 右键菜单 | prism 现成件；原生菜单自写 | 第三方菜单破视觉体系/已停更 |
| 窗口记忆/控制 | 自写 | window_manager 等于换地基 |
| 计划任务 | 自写 schtasks（系统件） | 无现成包 |
| 注册表应用库 | 保留自写 | 现成包只省样板，业务逻辑仍自写 |
| WebView2 | **组装 webview_flutter_windows** | 离屏合成绝不自写，原版停滞用 fork |
| 安装器 | 维持 Inno Setup | 既有选型无新证据推翻 |
| 单实例 | 保留自写 | 与安装器/协议三方联动 |
| 通知 | **组装 flutter_local_notifications**（如做） | Toast 自写坑多 |

落地顺序建议（每批独立验证、带开关回退）：
1. **WebView2 探针批**：webview_flutter_windows 最小接入 + Runtime 缺失回退 + ARM64 模拟机验证，默认关。
2. **通知探针批**：flutter_local_notifications + AppUserModelID/快捷方式对齐 + 点击拉起走单实例转发，默认关。
3. **nativeapi 整批决策**（托盘/窗口/热键/自启/菜单五类绑定）：先决定是否升 Flutter 3.50 下限；升则整批换 leanflutter 新线并删自写对应段，不升则全部维持自写，不做半套。
4. 跳转列表、拖出、全局热键：有明确需求再立项，方案已在本文件定版。

未验证声明：本文件为静态选型（pub.dev/GitHub 页面与本仓源码盘点），所有候选均未在本机/模拟机实际接入编译运行；版本号、维护状态以 2027-01-02 检索显示为准，引入批次开工时须复核 pub 解析与许可原文。
