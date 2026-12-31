# Windows 优化清单第二批（鸿蒙教训对照 + 最新安卓对照）

## 最高优先：干净系统零依赖启动
- 根因：旧包缺 MSVCP140.dll，干净系统无 VC++ 运行库直接无法启动。`tools/check-windows-deps.py` 对旧包实测 MISSING msvcp140/vcruntime140/vcruntime140_1。
- 修复：windows/CMakeLists.txt 用 CMake 现成 InstallRequiredSystemLibraries 把 MSVC 运行库 app-local 随包（微软支持的部署方式），install 步自检三件 DLL 缺一构建失败。交付前用 check-windows-deps.py 核对产物 zip。

## 鸿蒙教训逐项销账
| 教训 | Windows 对照结果 |
|---|---|
| 图标蓝圈/不一致 | **真问题**：Windows ico 是 Flutter 默认蓝标。已用安卓 xxxhdpi 同源图重生 16–256 全尺寸 ico+b64，预览 docs/windows-icon-preview.png，无蓝圈 |
| 筛选假过滤/未知资产 | assetMatchesPlatform：exe/msi/msix 直认，压缩包须带 windows 词才进 Windows 列表，未知不冒充；详情文案此前误称 Windows 包仅下载，已改可下载安装 |
| 标签栏纯蓝胶囊/图标缺失 | 恒定侧边栏 prism 现成件，标签栏已删；托盘图标用同款 ico |
| 系统组件没搞来 | 原生全用 Win32 系统 API：托盘 Shell_NotifyIcon、拖拽 WM_DROPFILES、协议 WM_COPYDATA、注册表、UAC、任务栏进度；WebView2 仍未接（见待做） |
| 标题重叠/无数据空白 | 窗口记忆+最小 900x600+DPI 缩放；发现页数据链与安卓同代码，失败明示不空白冒充 |
| 自更新认错仓库平台 | **真问题**：自更新此前 pickAsset 挑 APK。已改 Windows 挑 Windows 包 |
| 应用库分型判定 | 注册表三处枚举+DisplayIcon 真图标（BMP）+打开/卸载入口 |
| 包体积 | 14.1MB zip，运行库随包约 +1MB 换零依赖，值得 |
| 侧载/安装选项矩阵/账号弹窗 | 安装矩阵 exe/msi/msix/zip/7z/portable 分流+Authenticode 明示+静默参数未知不猜；不签名用户定版，SmartScreen 明示；登录走系统浏览器不内嵌凭据弹窗 |

## 本批已做
- 图标同款重生；运行库随包+自检；托盘（双击恢复/右键打开退出）；拖拽文件（配置进导入预览、Windows 安装包进安装链）；协议深链冷启动 initialUrl + 单实例 WM_COPYDATA 转发；窗口位置/尺寸/最大化记忆、最小尺寸、DPI；注册表图标、应用库打开/卸载；分享改剪贴板；详情资产文案与下载按钮认 Windows 包；设置隐藏振动/电池行；引导页侧边栏/Windows 文案；自更新挑 Windows 包。

## 待做（证据/原因）
- WebView2 内置浏览器：需引入 webview_windows 现成包+WebView2 Runtime 依赖，与零依赖启动冲突，需评估随包 Evergreen 引导或固定版运行时体积后单批做；当前占位明示+系统浏览器打开。
- 右键菜单：卡片级右键需 prism PopupMenu 锚定改造，单批做不冒充。
- 后台自动更新：计划任务 schtasks 现成路线未接，设置开关当前同步返回 false 明示。
- 最新安卓 1.8.0.10/118 与 Windows 基线 115 的功能差：26 文件有差异，多为 Windows 适配与安卓新修复交织，需逐文件三方合并单批同步，不整包覆盖防回退 Windows 适配。
- 键盘导航：Ctrl+1..7/Ctrl+K 已有；Tab 焦点序与方向键列表导航待真机验。

## 验证
- flutter analyze lib：No issues。
- flutter test：1061 通过 1 失败（audit_p0 401 用例并行偶发，单跑全过）。
- CI 产物须过 tools/check-windows-deps.py 才交付。
