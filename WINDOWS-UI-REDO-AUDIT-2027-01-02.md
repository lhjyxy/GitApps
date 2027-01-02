# Windows UI 重做与鸿蒙经验排查销账（2027-01-02）

备份/回退：旧 UI 在 git 分支 windows-flutter-ci 上一提交（0.5.0 dd1e00e）完整保留，清单即 lib/ui/*.dart 18 文件 36929 行 + lib/main.dart 1096 行；回退=checkout 该提交 UI 目录。引擎/逻辑/数据层保留复用不删。

## 本批已改
- 侧边栏默认左：根因 landscapeDockSide 默认 right（安卓横屏残留）。改默认 left；旧存档无 sidebarLeftDefaultApplied 标记一次性迁左，之后手动改右保留。设置可调。
- 架构自动挡：根因 targetArch 默认 arm64-v8a（安卓残留），Windows 电脑默认挑 ARM 包。新增 TargetArch.auto 为默认，按 Abi.current() 进程实际架构解析（x64 电脑→x86_64，ARM64 原生→arm64；x64 版在 ARM64 仿真下进程 x64→挑 x64 保证能装，手动可覆盖 arm64）。设置单选含自动档。
- UI 重做第一批（外壳层）：恒定左侧边栏（prism NavigationSidebar 现成件）+48 命令栏+状态栏+右键菜单+快捷键 Ctrl+1..7/K/F/L/B/Tab/Esc 已在外壳；内容页 UI（pages/detail/settings 等）逐批重做，未删功能冒充完成，见下清单。

## 鸿蒙经验逐项销账
| 项 | 状态 |
|---|---|
| 图标同源黑猫 | 已做 0.5.0，待模拟机卸载重装验缓存 |
| 资产筛选真过滤 | onlyAndroidApk Windows 默认关、Windows 包排序 sortWindowsAssets；详情默认 Windows 资产 |
| 自更新挑 Windows 包 | 已做，hostIsWindows 回贴 |
| 应用库分类 | 注册表三处枚举+真图标+卸载入口已做 |
| 包体积 | Setup 13M，引擎占大头，不删功能凑指标 |
| 导航图标齐全 | 侧栏 7 项 glyph 齐全 |
| 二级页侧栏残留 | 恒定侧栏为桌面形态，二级页在内容区内，非残留 |
| 筛选点不开/滑不动点不动 | 桌面右键+点击，左滑已删；待模拟机验 |
| 条款语言 | 24 语言 vendored 随选切换已做 |
| 架构默认 | 本批自动挡 |

## Windows 专属功能销账
已做：任务栏进度、托盘+通知、gitapps:// 协议深链、拖放悬停/落入、快捷键、右键菜单、窗口记忆、schtasks 后台检查、注册表应用库、单实例、标题栏主题、SelectionArea。
待补：跳转列表 JumpList（桥内未见）、WebView2 内置浏览器（现外壳+系统浏览器兜底，不冒充）。

## 安卓特有已删明示
Root/Shizuku/Dhizuku、振动、电池优化、APK 提取、左滑横拖、标签栏形态。保留字段仅旧存档兼容不显示不执行。

## 功能清单验收
引擎功能（搜索/详情/下载16线程镜像/翻译/推荐/收藏点赞星标/登录刷新/更新规则/并行字段）保留复用；缺项：parallelDownloads 串行队列、AI 翻译设置入口、JumpList、WebView2——入账未交付项，不冒充全有。模拟机未验：侧栏左、架构自动挑包、右键、拖放、托盘。

## 内容页 UI 重做批 A（pages/detail/installed）
- pages：发现/收藏头部按窗口宽分档（≥900 单行命令头，不按横竖屏），搜索框限宽 560 左对齐、筛选靠右；收藏分段限宽 420 与标题同行；三页显式刷新按钮替代下拉手势依赖；搜索宽窗顶部命令区固定（限宽 760）+ 结果整宽网格（删左栏固定挤六成宽），窄窗保留上滑收起头部；历史词右键删除（长按保留）；瀑布流卡边补 4 与页面边距 12 同线（alignedRepoMasonrySliver，单列不叠加）。
- detail：相关推荐/回详情显式顶栏按钮（滑动翻页保留）；双栏外边距统一 12、栏沟 12（删 16/8 漂移）；统计格按栏宽 2/3/4 列响应式；分支卡/关于行内边距 16→12、版本标题左线与卡边齐平。
- installed：右键提示行移出双倍 padding（左线 24→12 与搜索/卡片共线，_topBar 嵌套重排）；搜索行加显式刷新按钮；行右键菜单（SwipeRevealActions）原样保留。
- 引擎未改；功能未删（刷新/筛选/分段/相关推荐/历史删除/右键菜单全保留）。analyze 三文件零问题；新增 test/windows_content_pages_batch_a_test.dart，相关 UI 测试全过。模拟机观感未验。
