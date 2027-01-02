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
