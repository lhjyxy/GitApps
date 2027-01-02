# Windows 版按新打法重同步审计（2027-01-02）

基线：安卓 1.8.0.33+141（lib 81 文件 108,174 行）→ Windows 0.4.0 / pubspec +115（75 文件 97,841 行）。方法：分层依赖审计、逐文件 diff、keep/adapt/drop 矩阵、测试友好化（纯判断随安卓测试搬入）、熔断台账、视觉对齐常量、包大小先测（Setup 13M / 文件夹 15M，引擎占大头，不删功能凑指标）。

## 本批 P0 已合并
- 引擎整文件（keep）：web_data、progressive_loading、display_logic、models、concept_dictionary、downloader（尾块64KB/停滞5s/ETag）、search_logic（错拼/预算登录24匿名8/无上限续载/有界星标分）
- 引擎 adapt：api（渐进回调/网页兜底/配额换线，UA 回贴 Windows）、github_read（403 网页兜底）、mirrors（UA 回贴）、translate（死线引擎移除/auto 跟随界面语言，AI 默认关未接线）、update_logic（更新规则 + hostIsWindows 回贴）、github_auth（refresh 凭据束文件层，state 调度未接线见下）、accelerator 只摘 dataWebAttemptUrls（webUrl 保留 Windows 镜像改写，安卓恒等化 drop）
- UI：metrics 视觉对齐常量（边距12/光学偏移）、ShrinkingTitle 长标题缩字摘取（右键/左滑禁用保留）
- 图标：安卓同源黑底白猫 ico 16/24/32/48/64/128/256 重生成 + b64 同步；Runner.rc/SetupIconFile/UninstallDisplayIcon 同源
- 安装程序：24 种语言（官方17 compiler:Languages + 非官方7 vendored lang/，印地/孟加拉旧版译文）、条款逐语言 LicenseFile（中文说明版/其余译文，GPL 英文原文效力注明）、ShowLanguageDialog=yes。根因：原 [Setup] 全局 LicenseFile=..\LICENSE 且 Languages 未分语言
- 软件内语言：l10n.dart 与安卓逐字一致，24 种全支持（zh/zh-TW/en/ja/ko/de/fr/es/pt/ru/ar/hi/id/vi/th/it/nl/pl/tr/uk/fa/ur/bn/ms）

## 未合并（下一批，逐项销账）
1. state 凭据刷新调度接线（账号老掉根治生效需此步，单独一批验登录/401/覆盖保登录）
2. settings schema：motion/AI翻译/parallelDownloads/search三开关/swipeShownBlocks 迁移（保留 sidebarExpanded）
3. motion.dart 低风险子集 + panel_edit 15 板块 + swipe 渲染同批
4. progressive UI 接线（pages/detail/swipe_feed）、detail/pages/installed 增量逐 hunk
5. browser 只合外壳，WebView2 单独探针
6. changelog Windows 自有条目、版本号递增
Drop：标签栏/dock、左滑、Root/Shizuku/Dhizuku、APK提取、振动、电池优化、doubleBackToHome、安卓 WebView 拦截。

## 截图评审清单
整窗口多状态：宽719/720/900/1100/1440、浅/深/纯黑、字号1.0/1.3/2.0、发现/搜索/详情/应用库/刷项目/设置/引导/浏览器外壳/命令栏状态栏/右键/拖放。golden 组件图随安卓搬入 visual_alignment_test。真机截图待用户模拟机，本地无 Windows 不冒充。

## 熔断台账
- 安装条款英文：根因全局 LicenseFile，已分语言（第1轮）
- ARM64 安装被拒：x64→x64compatible 已修（0.3.1）
- 缺 MSVCP140：运行库随包已修（0.3.0）

## 下一批已合并（2027-01-02 晚，Windows 0.5.0+116，安卓基线 1.8.0+142）
1. state 凭据刷新调度：restore/switch/refreshProfile 临过期刷新、401 强制刷新重试一次、失败保留凭据不切号、corrupt 三态明示重登不切号（platform.secureReadStatus，Windows 通道异常按 corrupt）；profile 改 pollCredential 完整束落盘，completeGithubLogin 存束；旧存档无 refresh 明示重新登录一次。
2. settings schema：motion 15 项/AI 翻译/parallelDownloads/search 三开关/swipeShownBlocks 15 板块/schemaVersion/unknownKeys 保留回写/repoTagRegex+repoForcePrerelease 迁移；保留 sidebarExpanded 与 Windows 默认（玻璃 0、downloadPlatform=windows、onlyAndroidApk 默认关）；doubleBackToHome/tabBarAnimation 不迁且旧键清除。search 三开关与 AI 翻译已接引擎（密钥只存安全存储）。
3. motion.dart 低风险子集（翻牌/果冻/按压回弹/点赞弹跳/骨架淡化/空态入场/长按确认/叠卡阈值，prism 现成件）+ panel_edit 15 板块仪表盘 + swipe 渲染（repo_swipe_card/swipe_feed/swipe_layout 取安卓版，右键菜单实现保留在 common SwipeRevealActions，左滑不进 Windows）；设置外观区动效开关只列已接线项。未搬：波浪边/雷达/墨滴/果冻下拉/重力/加载样式（自绘 painter，字段保留）。
4. progressive UI：pages 发现核实渐进上屏、detail 相关预取+渐进、swipe_feed 缓存种子先显+双路并行追加冻结合并；detail/pages/installed/repo_pages 逐 hunk 取安卓增量并回贴 Windows（资产排序/可安装判定/注册表卸载/右键/分享链接，APK 提取删干净）；common 补 MinTouchTarget/gridColumnsForPage/骨架列数/downloadLatestRepoAsset（Windows 安装链口径）；state 补更新规则应用与删单条搜索历史。
5. browser 只合外壳：看门狗 8s、登录词典扩充、加载完成首帧翻译触发；保留 Windows 镜像改写与 WebView2 占位，不冒充已接入。
6. changelog Windows 自有条目 0.5.0/116；pubspec/selfVersion/安装程序默认 AppVersion 统一 0.5.0+116（旧 0.2.0 默认值清除），lastFormalVersion=0.4.0/115。
- 未接线入账：parallelDownloads 仅字段迁移+钳制，Windows 下载仍串行队列（并行引擎未合，设置页不放假滑杆）；AI 翻译设置 UI 入口未加（引擎与字段已通）；motion 未搬项见上。
- 验证：flutter analyze lib 零问题；全量 flutter test 见本批报告。真机/模拟机未验（登录刷新隔时、右键菜单、板块编辑拖动、渐进上屏观感、安装程序）。
- 测试失败 22 项已销账（2027-01-02 晚单独一批）：全量 flutter test 1128 全过、flutter analyze lib 零问题。改测试口径（Windows 定版）：installLocalApk×2（校验放行后明示不装 APK）、beta13/p1_route webUrl 保留镜像改写+dataWebAttemptUrls 替代 browserProxyTemplates、侧边栏默认展开持久化、config_import youdao 死线过滤、hidden_apps 右键菜单、home_filter/swipe_reveal 右键无左滑、package_cleanup 删 apk_extract 安卓专属项、振动恒关、侧边栏源码锁、两页断点 900、卸载注册表 UninstallString 无安卓权限/通知、红点 tag 按 0.5.0、veto 无振动、home_single_block 固定侧边栏无悬浮层。真回归修代码×2：UA 版号 1.8.0.33→0.5.0 (Windows)（api+mirrors 探针同值）；渐进通知接线（refreshInstalled 列表到手立即通知、checkAllUpdates 增量结果 800ms 节流通知）。
