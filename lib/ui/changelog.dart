// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 版本更新内容（lhj 2026-12-24 定版）：每次软件更新，新功能都要
/// 写进这里。更新版启动配置页「已更新」拿现在的版本和之前的
/// 正式版对比，只讲最终状态的变化；中间的过渡版本不介绍、
/// 不提版本号（lhj 2026-12-24 晚定版）。首次版第 2 页讲
/// 本版本亮点，同样只讲最终状态。
///
/// 发版规矩：升版本号时必须在本表最上方加一条新版本条目
/// （version/versionCode 与 AppState.selfVersion/selfVersionCode
/// 一致），并同步更新 [formalComparisonSummary] 汇总；
/// test/changelog_test.dart 会断言最新条目就是当前版本、
/// 汇总不提过渡版本，忘了加测试直接红，不许带着空更新页发版。
library;

import 'l10n.dart';

class ChangelogEntry {
  const ChangelogEntry({
    required this.version,
    required this.versionCode,
    required this.items,
  });

  /// 版本名（不带 v 前缀，与 selfVersion 同口径）。
  final String version;
  final int versionCode;

  /// 更新条目（中文, English），界面按当前语言取，运行时翻译
  /// 再覆盖其它语种，与全软件 tr() 口径一致。
  final List<(String, String)> items;

  List<String> get localizedItems => [for (final i in items) tr(i.$1, i.$2)];
}

/// 全部版本更新内容，最新在前。只写用户能感知到的真变化，
/// 不写内部重构、不夸大未验证的功能。
const changelogEntries = <ChangelogEntry>[
  ChangelogEntry(
    version: '0.6.1',
    versionCode: 119,
    items: [
      ('自 v0.4.0 以来的更新（Windows 版）', 'Since v0.4.0 (Windows)'),
      ('自更新只认 Windows 包（Setup 优先，其次 msi/msix、windows zip），绝不下载安卓包冒充更新；无 Windows 包明示', 'Self-update only uses Windows packages (Setup first, then msi/msix, windows zip) and never downloads an Android package as an update; missing Windows package is stated explicitly'),
      ('应用库按 Windows 识别：注册表卸载项、开始菜单/桌面快捷方式、便携记录合并去重，更新判定只认 Windows 资产', 'Library recognition is Windows-based: registry uninstall entries, Start Menu/Desktop shortcuts and portable records merged and de-duplicated; update checks only consider Windows assets'),
      ('桌面操作：Alt+左右前进后退、右键菜单为主路径、快捷键与多选逻辑', 'Desktop operation: Alt+Left/Right back/forward, context menus as the primary path, shortcuts and multi-select logic'),
      ('内容页桌面化、任务栏跳转列表、内置浏览器、真并行下载、AI 翻译设置入口', 'Desktop content pages, taskbar Jump List, built-in browser, true parallel downloads, AI translation settings'),
    ],
  ),
  ChangelogEntry(
    version: '0.5.1',
    versionCode: 117,
    items: [
      ('自 v0.4.0 以来的更新（Windows 版）', 'Since v0.4.0 (Windows)'),
      ('侧边栏默认在左边（设置可改右）；目标架构默认自动按电脑实际架构选包，手动可覆盖',
       'Sidebar defaults to the left (changeable in Settings); target architecture defaults to Auto, picking packages for this PC, with manual override'),
    ],
  ),
  ChangelogEntry(
    version: '0.5.0',
    versionCode: 116,
    items: [
      ('自 v0.4.0 以来的更新（Windows 版）', 'Since v0.4.0 (Windows)'),
      (
        '账号不再老掉：登录凭据完整保存并在过期前自动刷新，401 时自动刷新重试一次，刷新失败保留账号与凭据；旧登录需重新登录一次后才自动刷新',
        'Sign-in no longer expires silently: the full credential is saved and refreshed before expiry, a 401 triggers one refresh-and-retry, and failures keep your account and credential; older sign-ins need one fresh sign-in before auto-refresh applies',
      ),
      (
        '刷项目 15 个板块仪表盘编辑：长按拖排序、增删板块即时生效；动效设置（翻牌计数、果冻颤动、按压回弹、骨架淡化、长按确认等）统一在外观设置',
        'Swipe feed 15-panel dashboard editing with drag reorder and instant add/remove; motion settings (flip counter, jelly, press bounce, skeleton fade, hold-to-confirm) live in Appearance',
      ),
      (
        '渐进加载：发现、搜索、详情、相关推荐与刷项目加载多少显示多少，先到的先上屏、后到的追加不跳版；搜索词库/多语种/模糊纠错三开关、每应用更新规则（tag 正则与强制预览版）、自定义 AI 翻译（默认关，密钥只存本机）',
        'Progressive loading across Discover, Search, details, Related and swipe feed: whatever arrives first shows first and later results append without jumping; thesaurus/multilingual/fuzzy search toggles, per-app update rules (tag regex and force pre-release), and optional custom AI translation (off by default, key stays on-device)',
      ),
      (
        '设置存档升级不丢数据：新设置项自动迁移，侧边栏展开状态保留；安装程序与软件内版本号统一为 0.5.0',
        'Settings upgrade without data loss: new options migrate automatically and sidebar state is kept; installer and in-app version are unified at 0.5.0',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.8.0.7',
    versionCode: 115,
    items: [
      ('自 v0.4.0 以来的更新', 'Since v0.4.0'),
      (
        '下载排队：同时点多个下载自动按先后排队（FIFO），显示排在第几个，可取消排队；同一安装包不重复排队，详情页下载按钮不再禁用',
        'Download queue: starting several downloads queues them FIFO with your position shown and cancellation; the same package never queues twice and the detail-page download button stays enabled',
      ),
      (
        '搜索页置顶按钮统一液态玻璃样式，与其他界面一致',
        'The search back-to-top button now uses the same liquid-glass style as the rest of the app',
      ),
      (
        '长应用名按钮不再超边界，刷项目侧边按钮等比缩小不超显示区，卡片留白收紧',
        'Long app-name buttons no longer overflow, swipe-feed side buttons scale to fit, and card whitespace is tightened',
      ),
      (
        '一键全部更新改为串行加队列，逐个更新不再互相打架',
        'Update-all now runs serially through the download queue instead of competing with itself',
      ),
      (
        '登录后 GitHub 主页可正常下滑',
        'The signed-in GitHub home page scrolls normally again',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.8.0.6',
    versionCode: 114,
    items: [
      ('自 v1.6.3.0 以来的更新', 'Since v1.6.3.0'),
      (
        '全球多语言：界面多语言、用母语搜外语应用、全界面自动翻译；搜索多路召回，链接回车直跳仓库或作者主页，说明文档截图整宽显示、点按全屏放大',
        'Global multilingual: multilingual UI, search foreign apps in your mother tongue, full-UI auto-translation; multi-route search recall, pasted links jump straight to the repo or author, README screenshots are full-width and tap to zoom full-screen',
      ),
      (
        '刷项目与个性化推荐：一页一个软件看星标/提交曲线、版本下载、语言占比与贡献者，下载与星标为强信号，已看沉后、未看优先，画像只存本机可暂停清除；相关推荐与详情共用卡片，点赞、收藏、星标分开',
        'Swipe feed and personalization: one app per page with star/commit charts, release downloads, language share and contributors; downloads and stars are strong signals, seen items sink and unseen come first, profile stays on-device and can be paused or cleared; Related shares the detail card, likes, favorites and stars are separate',
      ),
      (
        '应用库与识别：识别库扩至开源 13231 个、闭源 8388 个，识别失败自动重试换线，版本与下载名称相同自动关联默认开；一键更新全部可一键取消，后台自动更新默认关；检查失败点按定位高亮，安装包左滑删除并真删文件',
        'Library and recognition: database expanded to 13,231 open-source and 8,388 closed-source entries, failed recognition retries on another route, matching version and download name auto-links by default; update-all can be cancelled in one tap, background auto-update is off by default; failed checks tap to locate and highlight, packages swipe to really delete',
      ),
      (
        '下载与安装：150 条镜像默认开、直连优先自适应选线，固定 16 线程真跑、只留总进度与可展开线程明细，下载给界面留带宽；自动选正式安装包不误选辅助包，装好自动删包默认开，签名不一致可卸载原应用后重装',
        'Downloads and install: 150 mirrors on by default with direct-first adaptive routing, a fixed 16 real threads with only total progress and expandable thread details, bandwidth reserved for the UI; the stable package is auto-picked over helper packages, cleanup after install is on by default, signature mismatch can uninstall the original and reinstall',
      ),
      (
        '账号与数据：登录授权码自动填、升级后账号保持登录、校验失败不删账号；获取不到的信息自动用网站数据兜底；备份恢复覆盖全部用户数据不含凭据',
        'Account and data: sign-in code auto-fills, sign-in is kept across upgrades and a failed check never deletes the account; missing data falls back to website data automatically; backup/restore covers all user data without credentials',
      ),
      (
        '界面：液态玻璃导航可拖动、横屏贴边侧栏默认收起，列数自动适配，文字占满少省略，左滑菜单点选执行，设置黑白线条图标；不申请通知、短信、使用情况与外部存储权限',
        'Interface: draggable liquid-glass navigation, landscape flush sidebar collapsed by default, automatic column count, text fills its width instead of truncating, swipe menus act on tap, monochrome line icons in Settings; no notification, SMS, usage-access or external-storage permission',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.8.0.1',
    versionCode: 109,
    items: [
      (
        '修复点底栏标题变了内容不切换、图标长时间空占位：切页内容真切换，头像多路并行加载',
        'Fixed tab taps changing the title but not the content and icons staying as empty placeholders: pages now really switch and avatars load in parallel',
      ),
      (
        '横屏开启全部标签可用，侧边栏整块贴边全项一屏排下、图标文字正常显示；下载只留总进度条与文字，线程明细点按键展开，竞速/多线程小条已砍；默认 16 线程真跑 16，不再按文件大小降到 8',
        'Landscape works with all tabs enabled; the sidebar is a full-height flush block with all items on one screen and normal icons and labels; downloads keep only the total bar and text, thread details expand by button, race/multi-thread mini bars removed; the default 16 threads really run 16, no longer scaled down to 8 by file size',
      ),
      (
        '修复版本识别让升旧版：结合发版时间与真实版本号判定，旧发版数字再大也不报更新，检查更新重读已装信息',
        'Fixed update detection offering older releases: release time and real versionCode decide, older releases are never offered however large their numbers, and update checks re-read installed info',
      ),
      (
        '应用库删除安装包真删包与记录，下次重新下载不再直接安装；卸载等系统真完成再报结果',
        'Deleting a package in the Library now really deletes the file and record so the next download is fresh; uninstall reports only after the system finishes',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.8.0.0',
    versionCode: 108,
    items: [
      ('自 v1.6.3.0 以来的更新', 'Since v1.6.3.0'),
      (
        '下载：150 条镜像默认开启、直连优先自适应选线，10 线竞速选最快做多线程主力，竞速字节复用到多线程、下次下载清空竞速缓存；下载只留总进度条与文字、线程明细点开展开',
        'Downloads: 150 mirrors on by default with direct-first adaptive routing; 10 lines race and the fastest becomes the multi-thread main line, race bytes are reused and race cache clears before the next download; only the total progress bar and text remain, thread details expand by button',
      ),
      (
        '安装：装好自动删包默认开、失败保留重试，签名不一致可卸载原应用后重装；下载默认进 Downloads/GitApps 并显示完整路径可打开/安装/分享，不申请外部存储、通知、短信、使用情况权限，网络状态与电池优化豁免用于弱网判断与后台保活',
        'Install: automatic package cleanup on by default with failures kept for retry; signature mismatch can uninstall the original and reinstall; downloads go to Downloads/GitApps with the full path shown for open/install/share, no external-storage, notification, SMS or usage-access permission, while network-state and battery-optimization exemption support weak-network detection and background keep-alive',
      ),
      (
        '识别与推荐：识别库扩至开源 13231 个、闭源 8388 个；个性化已看沉后、未看优先、近尾续载，下载与星标为强信号，不感兴趣可隐藏这个作者/这类软件，画像只存本机可暂停与清除',
        'Recognition & recommendations: database expanded to 13,231 open-source and 8,388 closed-source entries; seen items sink, unseen come first and more loads near the end, downloads and stars are strong signals, Not interested can hide this author/category, and the on-device profile can be paused or cleared',
      ),
      (
        '刷项目与相关推荐：一页一个共用卡片、骨架占位原地填入，曲线加载失败换最新更新公告（个性化可完全显示），接口限流时网站数据兜底语言占比、星标者与提交曲线，详细格显示首选安装包大小',
        'Swipe & Related: one shared card per page with skeletons filled in place; failed charts fall back to the latest release notes (always-on in Personalization), website data fills languages, stargazers and commit charts when rate-limited, and detail cells show the preferred package size',
      ),
      (
        '界面：并排默认开、平板 4 列大屏 3 列，详情左右滑进相关推荐；横屏主页与收藏一个板块、无顶栏贴状态栏，我的信息与按键在第一板块、列表在第二板块，收藏/点赞分段切换；振动分级，备份/恢复覆盖全部用户数据不含凭据',
        'Interface: two columns by default, 4 on tablets and 3 on large screens; swipe from details to Related; landscape Home and Favorites are one block with no top bar, Profile keeps info/buttons first and lists second, Favorites/Likes switch by segment; graded vibration, and backup/restore covers all user data without credentials',
      ),
      (
        '账号与稳定：登录默认安全档不加速，全局加速含登录界面且开启先弹窗警告，登录选项移入设置二级页，登录页预翻译并加刷新登录状态按钮，升级账号保持登录；修复运行中闪退与卸载拉不起，删自定义安装栏与背景功能',
        'Account & stability: Safe mode keeps sign-in unaccelerated, Full acceleration includes sign-in with a warning first, sign-in options moved to a Settings subpage, sign-in page pre-translated with a refresh-status button, and sign-in is kept on upgrade; fixed mid-run exits and system uninstall, removed the custom-install row and background feature',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.7.0.0',
    versionCode: 107,
    items: [
      ('自 v1.6.6.0 以来的更新', 'Since v1.6.6.0'),
      (
        '推荐算法升级 v2.1：首页精选与相关推荐按类别满足度排序——装了同类并长期用就少推替代品转推互补类，专业/收藏型同类照推；探索位防信息茧房，理由标签说明为什么推，画像只存本机；设置可回退旧排序、暂停学习、清除画像',
        'Recommendation algorithm v2.1: home and Related rank by category satisfaction — long-used apps suppress alternatives in favor of complements, professionals/collectors still get same-category picks; exploration slots, reason labels, on-device profile; rollback, pause learning and clear in Settings',
      ),
      (
        '相关推荐卡填满一页：说明文档截图/预览图、星标、派生、下载量语言许可证话题、最新版本与安装包大小、更新时间、作者、推荐理由与简介翻译；下载/收藏/分享/不感兴趣在侧边中下竖排悬浮，左右可切换；不感兴趣可选原因；标题行「个性化数据」看画像推断/使用时长/安装卸载记录',
        'Related cards fill the page: README screenshots, stars/forks/downloads/language/license/topics, latest version and package size, update time, author, reasons and translated description; download/favorite/share/not-interested float vertically at mid-lower side, left/right switchable; not-interested asks why; Personalization data in the title row shows inference/usage/records',
      ),
      (
        '预翻译加量：发现/搜索/详情预取与推荐后续卡片的简介和理由全部提前翻译，量随预加载档位放大、慢网自动降档，截图同批预加载，滚动不抽动',
        'More pre-translation: descriptions and reasons for Discover/search/detail prefetch and upcoming recommendation cards are translated ahead, scaled by preload tier and reduced on slow networks; screenshots preload in the same batch',
      ),
      (
        '全界面振动反馈分级：点击/切换/下载完成/安装成功/失败不同波形，原生检测马达，线性马达默认开、转子马达默认关，设置可开关与调强度；滑动返回不振动',
        'Graded vibration across the app: distinct patterns for tap/switch/download done/install success/failure, native motor detection, linear motors on by default and rotor motors off, toggle and intensity in Settings; swipe-back does not vibrate',
      ),
      (
        '备份/恢复同步全部数据：设置/推荐画像/安装卸载记录/收藏/镜像翻译配置/识别关联/振动与按钮侧一并备份，不含凭据令牌；恢复先预览可选合并或替换，恢复错了可回退',
        'Backup/restore syncs everything: settings, recommendation profile, install/uninstall records, favorites, mirror/translation config, recognition links, haptics and button side — no credentials or tokens; preview before merge/replace restore, with rollback',
      ),
      (
        '修复卸载误伤：卸载只影响该软件自己的类别，不再给全部话题减分；重装同理只恢复自己类别',
        'Fixed uninstall side effects: uninstalling only affects that app own category instead of penalizing every topic; reinstall likewise only restores its own category',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.6.6.0',
    versionCode: 106,
    items: [
      ('自 v1.6.5.0 以来的更新', 'Since v1.6.5.0'),
      (
        '个性化推荐主动申请安卓「使用情况访问」权限：弹窗说明只读使用时长与最近使用、只存本机不上传云端，同意后跳转系统授权页，返回自动检测读取；设置「外观与个性化」可手动申请/查看状态，拒绝不反复弹窗',
        'Personalized recommendations now actively request Android Usage Access: the dialog explains usage time and last-used are read on-device only and never uploaded, Allow opens system settings, and returning auto-detects and loads it; request or check status in Settings > Appearance & personalization, declining does not nag',
      ),
      (
        '识别库扩容：已收录开源 13231 个包名自动/待确认关联，闭源 8388 个加 101 条大厂前缀屏蔽隐藏不再识别，开源精确命中优先于屏蔽防误杀，开关副标题显示实际收录数，关联不看版本号',
        'Recognition database expanded: 13,231 open-source packages for automatic or pending linking, 8,388 closed-source entries plus 101 vendor prefix rules hidden from recognition, exact open-source hits win over blocking to avoid false kills, the switch subtitle shows live counts, and linking ignores version numbers',
      ),
      (
        '相关推荐页新增设置按钮，本地画像、关闭个性化与清除画像挪到设置「外观与个性化」；个性化推荐优化：兴趣权重衰减、下载/星标强信号、停留中信号、快速跳过负反馈、探索位防信息茧房、新鲜度与已看去重、冷启动热门兜底，画像只在本机不外发',
        'Related page gains a settings button; local profile, personalization toggle and clear-profile moved to Settings > Appearance & personalization. Personalization improved: interest decay, strong download/star signals, dwell signals, skip negative feedback, exploration slots, freshness, seen de-duplication and cold-start popularity, all on-device',
      ),
      (
        '相关推荐页新增设置按钮，本地画像、关闭个性化与清除画像挪到设置「外观与个性化」；个性化推荐优化：兴趣权重衰减、下载/星标强信号、停留中信号、快速跳过负反馈、探索位防信息茧房、新鲜度与已看去重、冷启动热门兜底，画像只在本机不外发',
        'Related page gains a settings button; local profile, personalization toggle and clear-profile moved to Settings > Appearance & personalization. Personalization improved: interest decay, strong download/star signals, dwell signals, skip negative feedback, exploration slots, freshness, seen de-duplication and cold-start popularity, all on-device',
      ),
      (
        '下载竞速选线：直连加镜像共 10 条同时下 128KB 真实分片测速，2.5 秒内选最快做多线程主力、其余作备选，胜出分片复用不浪费；所有下载界面统一分节条显示竞速线路速度、选中线路、总进度、线程数、分段色块与每线程明细',
        'Download line racing: direct plus mirrors, 10 lines fetch a real 128KB chunk at once, fastest picked within 2.5s as the multi-thread main line with the rest as backups, winning chunk reused; every download surface shows segmented race bars, picked line, total progress, thread count, segment blocks and per-thread details',
      ),
      (
        '平板与横屏优化：平板直接 4 列、大屏 3 列、手机并排 2 列不变，设置可调列数；默认锁定竖屏，设置关闭后手机与平板横屏列数随宽度适配',
        'Tablet and landscape: 4 columns on tablets, 3 on large screens, phone stays 2, columns adjustable in Settings; portrait locked by default, turning it off adapts columns to landscape width on phone and tablet',
      ),
      (
        '设置首页镜像与加速单独成项：150 镜像、竞速选线、加速线路、探活与导入导出集中独立页面，下载页去掉重复入口；分节进度条颜色与高光默认关闭，设置个性化可开启',
        'Mirrors & acceleration is now its own Settings entry: 150 mirrors, line racing, accel routes, probing and import/export in one page, duplicates removed from Downloads; segmented progress color/highlight off by default, enable in personalization',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.6.5.0',
    versionCode: 105,
    items: [
      ('自 v1.6.4.0 以来的更新', 'Since v1.6.4.0'),
      (
        '并排显示默认开启：发现、搜索、收藏等主要列表一行显示两个，设置里可关闭，手动关过的不被顶回',
        'Two-column layout is now on by default: Discover, search, favorites and other main lists show two per row; it can be turned off in Settings and a manual off is kept',
      ),
      (
        '仓库详情新增左右滑三屏：中间是详情，一侧滑返回，另一侧滑到相关推荐（同话题、同作者与同语言仓库），点推荐进其详情可继续左右滑',
        'Repository details gain three swipe screens: details in the middle, swipe one way to go back, the other way for related repositories (same topics, author and language); opening a recommendation continues the same swiping',
      ),
      (
        '仓库页去重：统计区与关于区重复的语言、许可证、最新发布、默认分支、创建时间与最近推送只保留一处；打不开的星标者、贡献者、关注者与安全公告入口去掉箭头不再假装可点',
        'Repository page de-duplicated: language, license, latest release, default branch, created and last-push dates now appear once instead of in both Statistics and About; unopenable stargazer, contributor, watcher and advisory entries no longer pretend to be tappable',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.6.4.0',
    versionCode: 104,
    items: [
      ('自 v1.6.3.0 以来的更新', 'Since v1.6.3.0'),
      (
        '新增安装包自动清理（设置「数据管理」里，默认开启可关闭）：更新与下载安装确认装好后自动删除下载包，静默安装与系统安装器都适用；安装失败、取消或只下载不安装时保留可重试，老版本存量包不追溯删除，数据管理可见保留包数量与大小并可手动清理',
        'New automatic package cleanup (in Settings > Data management, on by default, can be turned off): downloaded packages are deleted after a confirmed install, for updates and downloads, silent and system installers alike; failures, cancellations and download-only keep the package for retry, packages left by older versions are not deleted retroactively, and Data management shows kept count and size with manual cleaning',
      ),
      (
        '下载复核提速：安装包内部版本号未知时先下载、装前才复核拦截，不再卡在 0% 等复核；选线不等后端镜像列表与高校探测（短超时先下、后台刷新），每条镜像零数据等待 15 秒、直连优先且等待 30 秒，进度显示真实阶段',
        'Faster download verification: unknown package versionCode downloads first and is verified before install instead of stalling at 0%; route selection no longer waits for the backend mirror list or university probes (short timeout, download first, refresh in background), each mirror waits 15 seconds with no data, direct connection is preferred and waits 30 seconds, and progress shows the real stage',
      ),
      (
        '签名不一致弹窗新增「卸载原应用后重新安装」：与无视风险继续安装、取消并列，确认时明示卸载会清除原应用全部数据、需在系统界面确认卸载，卸载完成自动继续安装新包；卸载取消或失败保留安装包可重试',
        'Signature-mismatch dialog gains Uninstall original and reinstall, alongside Install at my own risk and Cancel; it warns that uninstalling erases all original app data and needs system confirmation, then installation continues automatically; cancelled or failed uninstall keeps the package for retry',
      ),
      (
        '不自动安装时下载完成明确提示保存路径（Download/GitApps/文件名），弹窗可打开下载目录、安装或分享；数据管理也可打开下载目录，打不开时复制路径。弹窗长文换行显示、膨胀到屏幕上限后正文内部滚动，关键文案不省略，路径可选中复制',
        'With automatic installation off, download completion now shows the exact saved path (Download/GitApps/file name) with Open download folder, Install and Share actions; Data management can open the folder too, copying the path if it cannot. Long dialog text wraps, grows to the screen limit, then scrolls internally without truncating key text, and paths are selectable',
      ),
      (
        '150 个内置镜像全部默认开启（含初始 14 条，启动只测靠前线路、其余懒测不抢带宽，设置里可逐条关闭，导入自定义线路保留）；下载优先直连且等待更长（直连零数据等 30 秒、每条镜像等 15 秒，探针通后正文再等 60/30 秒），慢线不早放弃，进度显示当前线路与等待上限',
        'All 150 built-in mirrors are on by default (including the initial 14; only top lines are probed at startup, the rest lazily, each can be turned off in Settings, imported custom lines kept); downloads prefer direct connection with a longer wait (30s zero-data for direct, 15s per mirror, then 60/30s for body after probe), slow lines are not abandoned early, and progress shows the current line and wait limit',
      ),
      (
        '分享提取的临时安装包自动清理：分享面板完成或取消后宽限 1 小时再清（系统分享没有对方读完的可靠回调，防误删导致分享失败），保存到下载目录的文件是用户文件不删；与安装包清理共用同一选项',
        'Temporary share extracts are cleaned automatically after a 1-hour grace period following share completion or cancellation (system sharing has no reliable read-complete callback, so this avoids breaking shares); files saved to Downloads are kept, and the same option controls both',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.6.3.0',
    versionCode: 103,
    items: [
      ('自 v1.6.2.0 以来的更新', 'Since v1.6.2.0'),
      (
        '修复签名识别：下载包与已装应用的签名指纹改组合读取并回退旧签名数组，v1-only 签名包与部分机型不再误报无法获取签名；已装指纹直查不到时回退已装清单',
        'Fixed signature recognition: package and installed-app fingerprints are now read with combined flags and a legacy-signature fallback, so v1-only signed packages and some devices no longer falsely report an unavailable signature; installed fingerprints also fall back to the installed-app list',
      ),
      (
        '已安装应用更新时无法获取签名不再阻断、不弹窗，直接通过签名检验继续下载安装；此前被签名校验否决而停下的更新恢复显示，点更新即可继续',
        'When updating an installed app, an unavailable signature no longer blocks or prompts — the update passes the signature check and continues downloading and installing; updates previously stopped by signature vetoes show again and can be continued by tapping update',
      ),
      (
        '签名不一致（标注可能是误判，如签名轮换/多渠道签名/指纹读取不全）、文件与发布校验值不一致、自更新校验失败，全部弹风险弹窗说明原因与风险等级并展示来源仓库与版本，点「无视风险继续安装」才放行，取消不安装并保留安装包；静默安装同样先弹窗确认',
        'Signature mismatches (noted as possibly a false alarm from key rotation, channel signatures or incomplete reading), file/release digest mismatches and self-update failures now all show a risk dialog explaining the cause and risk level with the source repository and version; only tapping Install at my own risk proceeds, cancelling keeps the package, and silent installs ask first too',
      ),
      (
        '首次安装无法验证签名时直接放行（默认功能，无开关）；签名不一致、文件与发布不一致、自更新失败恒弹窗确认',
        'Unverified first installs pass directly (default behaviour, no switch); signature mismatches, file/release mismatches and self-update failures always ask',
      ),
      (
        '设置高级与诊断新增最近签名校验记录：显示时间、包名、判定与具体原因（已装指纹读不到/下载包指纹读不到/不一致/无校验信息），不含敏感信息',
        'Advanced & diagnostics now shows the latest signature check with time, package, verdict and the specific cause (installed fingerprint unreadable, package fingerprint unreadable, mismatch, or no verification data), without sensitive information',
      ),
      (
        '多线程下载进度做真：显示真实线程数、速度与剩余时间，分段色块为真实小块完成图，点「线程明细」展开每线程状态（下载中/重试/等待帮工）、当前块进度与累计字节；单连接明示单连接，不再假装多线程',
        'Multi-thread download progress is now real: actual thread count, speed and time remaining, a segment strip showing true chunk completion, and expandable per-thread details with status (downloading/retrying/waiting to help), current-chunk progress and cumulative bytes; single connections are labelled as such',
      ),
      (
        '修复下载到最后卡进度：尾部慢块由空闲线程再切分并行补齐，滴漏慢尾限时重开，合并/校验/准备安装阶段显示真实阶段状态不再假卡 100%，换线进度不回退',
        'Fixed progress stalling at the end of downloads: slow tail chunks are split to idle threads to finish in parallel, trickling tails restart within a time limit, merging/verifying/preparing stages show their real status instead of appearing stuck at 100%, and progress no longer goes backwards when switching lines',
      ),
      (
        '应用识别合并为一个开关并默认开启：应用库识别与本地识别库一起开，本地离线匹配立即生效，外发后端识别仍需首次同意；修复应用库开关双触发点不动的问题，切换即时生效不需重启，关掉停新识别、已关联保留',
        'App recognition is now one switch, on by default: library recognition and the local database together, with local offline matching effective immediately and backend recognition still requiring first consent; fixed the library switch not responding due to double triggering, changes apply instantly without restarting, and turning it off stops new recognition while keeping existing links',
      ),
      (
        '识别库扩至 v3：已收录开源 8821 个包名自动/待确认关联，闭源 4241 个加 101 条大厂前缀屏蔽隐藏不再识别，开源精确命中优先于屏蔽，开关副标题显示收录数，关联不看版本号',
        'Recognition database v3: 8,821 open-source packages catalogued for auto/pending linking, 4,241 closed-source apps plus 101 vendor-prefix rules hidden and no longer recognised, exact open-source matches take priority over blocking, the switch subtitle shows catalogue counts, and linking ignores version numbers',
      ),
      (
        '应用库新增分享/提取 APK：每项点分享图标，三项选择分享 APK 文件/分享仓库链接/保存到下载目录，把已装应用提取到 Downloads/GitApps，单包为 .apk、有分包的打包为 .apks，带真实进度，完成可打开或分享；详情页新增分享按钮分享应用名、简介与仓库链接',
        'Extract APK from the library: tap the download icon on any installed app to save it to Downloads/GitApps as .apk, or .apks bundle when splits exist, with real progress and open/share on completion; detail pages gain a share button for name, description and repository link',
      ),
      (
        '镜像/加速/翻译配置导入导出重做：设置与镜像/翻译页均有入口，文件、粘贴、把配置文件分享到 GitApps 打开三路导入，预览域名清单与冲突/坏条目明细后合并或替换，导入前自动备份可回退并探活新线路，导出可存文件或分享文本；初始 14 条线路一直保留',
        'Mirror/accel/translation config import/export reworked: entries in Settings and on the mirror/translation pages, import via file, paste, or sharing a config file to GitApps, preview with domain list, conflicts and bad entries, then merge or replace, with automatic backup, rollback and route probing; export as a file or shared text; the initial 14 routes are always kept',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.6.2.0',
    versionCode: 102,
    items: [
      ('自 v1.6.1.0 以来的更新', 'Since v1.6.1.0'),
      (
        '已装应用识别率优化：完整包名搜索召回、最佳匹配排序、二轮轮转重试，待确认候选与名称显示更清楚，宁可待确认不误关联',
        'Better installed-app recognition: full package-name search recall, best-match ranking and rotating retries, with clearer pending candidates and names; never mis-links to fill the list',
      ),
      (
        '新增本地识别库（默认关闭）：内置 7462 个包名到仓库的离线映射，引导页、应用库横幅或设置可开启，包名在本机匹配不外发已装清单；同包名多仓库进待确认',
        'New local recognition database (off by default): 7,462 package-to-repository mappings matched on-device without sending your app list; enable it in onboarding, from the library banner, or in Settings; shared package names go to pending confirmation',
      ),
      (
        '新增不检测系统软件（默认开启，设置可关闭）：系统预装应用不再进入应用库识别，列表更干净',
        'New skip-system-apps option (on by default, can be turned off in Settings): preinstalled system apps no longer enter library recognition',
      ),
      (
        '翻译多节点并行优化：不同板块分到不同翻译节点同时翻译，翻译前先短连通性测试选快节点，失败节点自动跳过',
        'Parallel multi-node translation: sections translate on different nodes at once, with a short connectivity check first to pick fast nodes and skip failing ones',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta34',
    versionCode: 101,
    items: [
      (
        '连接层加速：连接复用更久、备用解析新增 360 与阿里 IP 直连、选线按运营商与 WiFi/蜂窝分别记忆，优质方案默认打开',
        'Connection-layer acceleration: longer connection reuse, backup resolution adds 360 and Aliyun IP-direct, route selection remembered per carrier and Wi-Fi/cellular, quality options on by default',
      ),
      (
        '默认开启镜像再扩容：新增约 19 条观察镜像默认入池，探活与内容校验连续通过自动转正参与选线，失败自动降回观察',
        'More mirrors on by default: about 19 watch-pool mirrors join by default and are promoted into route selection after consecutive probe and content checks pass, demoted back on failure',
      ),
      (
        '下载新增高校镜像定向（清华/南大，命中才走）与私人 DNS 引导（设置→下载与更新，明示全系统影响）',
        'Downloads add university mirror targeting (Tsinghua/Nanjing, only when hit) and a Private DNS guide (Settings → Downloads & updates, system-wide effect stated)',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta33',
    versionCode: 101,
    items: [
      (
        '镜像加速扩容：新增约 40 条优质下载线路与 接口专用线路、原始文件 CDN 国内主力轮换，验证通过的全部默认打开；已失效线路降级，广告页域名永不入池',
        'Mirror acceleration expanded: about 40 new quality download routes plus an API-only route and domestic raw CDN rotation, verified routes all on by default; dead routes demoted and ad-page domains never pooled',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta32',
    versionCode: 101,
    items: [
      (
        '界面秩序校准：圆角统一为柔和的超椭圆、间距与图标头像尺寸归档、列表标题左线对齐，整体更整齐克制',
        'Interface order calibration: corners unified as soft superellipses, spacing and icon/avatar sizes snapped to fixed tiers, and list titles aligned on a shared left line',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta31',
    versionCode: 101,
    items: [
      (
        '修复底部标签栏选中项左右相邻标签文字消失，全部标签图标与文字始终完整显示',
        'Fixed the labels beside the selected tab disappearing in the bottom tab bar; every tab icon and label is now always fully shown',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta30',
    versionCode: 101,
    items: [
      (
        'UI 按 UI2 口径优化：标签栏收起不重挂页面、主题实例缓存减少玻璃重画、种子色去透明通道',
        'UI refined per UI2: hiding the tab bar no longer remounts pages, theme instances are cached to cut glass redraws, seed color alpha is stripped',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta29',
    versionCode: 101,
    items: [
      (
        '底部标签栏恢复正式版实现：prism NavigationDock 与原有接线，定版四项、登录收藏换我的、开关增减、独立搜索、徽标红点不变',
        'Bottom tab bar restored to the release implementation: prism NavigationDock with the original wiring; the four default tabs, sign-in tab swap, tab switches, standalone search, badges and dots are unchanged',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta28',
    versionCode: 101,
    items: [
      (
        '底部标签栏重写：等宽格、图标与文字恒显、选中胶囊平滑滑动，修复部分标签文字偶发消失；定版四项与开关增减、独立搜索、徽标红点不变',
        'Bottom tab bar rewritten: equal-width cells with icons and labels always visible and a smoothly sliding selection pill, fixing labels occasionally disappearing; the four default tabs, tab switches, standalone search, badges and dots are unchanged',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta26',
    versionCode: 101,
    items: [
      (
        '预加载改四档：关闭/省流/均衡（默认，弱网可用）/极速，替代旧开关与页数，旧设置自动迁移；启动测速、翻译测速与网页预热错峰延后不抢首屏，均衡档只预热登录与设备码页，计费/弱网自动降档，下载与登录时暂停预取，预取可取消，头像共享连接池',
        'Preloading is now four tiers — Off / Data saver / Balanced (default, weak-network ready) / Turbo — replacing the old switch and page count with automatic migration; startup probing, translation probing and web warm-up are staggered behind the first screen, Balanced warms only sign-in and device-code pages, metered/weak networks drop a tier, downloads and sign-in pause prefetching, prefetch is cancellable, and avatars share one connection pool',
      ),
      (
        '液态玻璃重新分级：关闭真关、轻盈（默认，仅悬浮层）、浓郁（加独立控件）、全局实验（加卡片面，有上限与滚动冻结）；列表行与装饰小件不再逐行玻璃，旧档位自动迁移',
        'Liquid glass re-graded: Off is truly off, Light (default, floating layers only), Rich (adds standalone controls), Global experimental (adds card surfaces with a cap and scroll freeze); list rows and decorative items no longer glass per row, and old tiers migrate automatically',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta25',
    versionCode: 101,
    items: [
      (
        'GitHub 功能增强：详情页统计格子可点进星标者、贡献者、关注者、问题、安全公告、许可证、语言占比、下载明细与话题，探索区新增说明文档、问题、安全公告入口；正文可手动翻译，设置「高级与诊断」可关总开关恢复旧详情页',
        'GitHub enhancements: detail statistics now open stargazers, contributors, watchers, Issues, security advisories, license, language breakdown, download details and topics, with README, Issues and advisories added to the explore section; bodies can be translated manually, and a master switch in Advanced settings restores the old detail page',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta23',
    versionCode: 101,
    items: [
      (
        '大陆慢网优化：连接复用、线路延迟竞速、启动测速瘦身，慢网下打开与搜索更快',
        'Slow-network improvements: connection reuse, hedged route racing and lighter startup probing for faster loading and search',
      ),
      (
        '标签栏定版：默认发现、应用库、收藏、设置，登录后收藏位换成「我的」不新增项，收藏页仍可从设置主页打开；最多 5 项，超出先收起关于、再把搜索改独立按钮',
        'Tab bar finalized: Discover, Library, Favorites, Settings by default; signed in, Favorites becomes "Me" in the same slot and Favorites opens from the Settings home; capped at 5 tabs, About tucks first, then Search becomes a standalone button',
      ),
      (
        '登录与账号修复：同账号重复登录不重复显示、切换账号途中星标不串号、授权码横幅回前台立即撤下',
        'Sign-in fixes: duplicate sign-ins no longer duplicate accounts, stars do not cross accounts while switching, and the authorization-code banner dismisses on return',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta22',
    versionCode: 101,
    items: [
      (
        '软件图标底部加一点微微高光：黑色梯形下部略偏白、高光自底部向上短距离渐隐，梯形、白色小弧与猫的形状位置都不变',
        'A faint highlight now rises a short way from the bottom of the app icon, lightening the black trapezoid slightly at its base and fading upward; the trapezoid, white arc and cat shapes and positions are unchanged',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta21',
    versionCode: 100,
    items: [
      (
        '登录授权码横幅关闭浏览器后自动消失：软件内授权页关闭时顶部授权码通知立即收起且不再重发，回到登录页仍可看大号授权码或点按复制；重新打开授权页会再次显示',
        'The sign-in code banner now disappears when the in-app authorization browser closes and is not re-sent; the large code remains on the sign-in sheet to read or tap to copy, and reopening the authorization page shows the banner again',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta20',
    versionCode: 99,
    items: [
      (
        '标签栏恢复稳定全显示：移除仅选中/仅图标、滚动收起与紧凑等新显示模式及设置入口，旧开启状态升级后自动归一关闭；所有标签图标与文字始终完整显示，不再出现相邻标签文字消失',
        'Tab bar restored to stable full display: removed label-on-selected, icon-only, collapse-on-scroll and compact modes and their settings; previously enabled states are reset on upgrade, and every tab icon and label is always fully shown',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta19',
    versionCode: 98,
    items: [
      (
        '挑包不再挑错产品：同一版本有安装包与模块包两个 zip 时选安装包更新，不再按最小体积误选模块包导致提示旧版本；APK 同理，更新跟随上次装的那个包，主包不被 lite 等小包冒充，多个变体无法确定时明示手动选择不乱下',
        'Package picking no longer picks the wrong product: when a release has both an installer ZIP and a module ZIP, the installer is chosen for the update instead of the smaller module package that prompted an old-version error; the same applies to APKs, updates follow the previously installed package, the main package is not displaced by lite variants, and ambiguous variants ask for manual selection instead of downloading the wrong one',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta18',
    versionCode: 97,
    items: [
      (
        '桌面包架构挑包修正：带 64bit/win64 字样的 ARM 包不再被当 x64 挑中，ppc64le 等其他架构排最后并明示，挑包理由按实际架构写；macOS 通用包优先',
        'Desktop package architecture picking fixed: ARM packages labelled 64bit/win64 are no longer mistaken for x64, other architectures such as ppc64le rank last with a clear note, pick reasons state the actual architecture, and macOS universal packages come first',
      ),
      (
        '详情页已装最新版时主按钮正确显示已安装并可打开；非安卓包下载完成后下载卡可直接打开或分享，完成提示也可分享',
        'Detail page now correctly shows installed-and-open when the latest version is installed; downloaded non-Android packages can be opened or shared right from the download card and the completion banner',
      ),
      (
        '后台更新可靠性：待安装包文件被清理后会自动重新下载（反复丢失则停自动并通知手动更新）；被否决的更新不再回前台复活角标，同版号热修复在角标、红点与关于页一致提示',
        'Background update reliability: a cleaned-up pending package is re-downloaded automatically (repeated loss stops automation with a manual-update notice); vetoed updates no longer revive badges on resume, and same-tag hotfixes prompt consistently across badge, red dot and About',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta17',
    versionCode: 96,
    items: [
      (
        '界面优化：修复设置「数据管理 / 翻译 / 标签栏与首页」页分组标题与上一组说明文字重叠、分组间距被吃掉的问题，各分组恢复正常间距；标签栏「选中及相邻标签显示文字」开启时当前标签展开成宽胶囊、左右相邻标签也保留文字，其余收缩为居中图标，切换时平滑跟随，旁边标签不再看不出名字（默认关，与仅图标互斥）',
        'UI polish: fixed section headers overlapping the previous section footnote and losing their spacing on the Data management, Translation and Tab bar & home settings pages; with Labels on selected and neighbouring tabs on, the current tab expands into a wide pill and its immediate neighbours keep their labels while the rest contract to centered icons, gliding on switching, so neighbouring tabs stay readable (off by default, mutually exclusive with icon-only)',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta16',
    versionCode: 95,
    items: [
      (
        '修复同版本误报可更新：已装版本与最新版相同时不再列入可更新、不再亮角标（此前同版本资产指纹变化会被当疑似热修复整排误报）；只有包内内部版本号 真高于已装才报更新，旧误报缓存自动清除',
        'Fixed same-version false update reports: when the installed version equals the latest, it no longer appears as updatable or badges (a same-version asset fingerprint change was treated as a suspected hotfix); only a package versionCode proven newer reports an update, and stale false entries are cleared automatically',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta15',
    versionCode: 94,
    items: [
      (
        '标签栏两种显示模式做成真效果：仅选中时当前标签展开成宽胶囊显示图标与文字、其余收缩为居中图标，切换标签时展开格、文字淡入与选中镜头一起平滑跟随；仅图标时标签栏整体收缩变矮、图标居中，不再只是把文字藏掉留一排等宽空格；应用库更新徽标与新版红点改由标签栏按真实位置绘制，收缩展开时跟随不飘',
        'Both tab-bar display modes are now real effects: label-on-selected expands the current tab into a wide pill with icon and label while others contract to centered icons, and switching glides the wide cell, label fade and selection lens together; icon-only contracts the whole bar shorter with centered icons instead of merely hiding labels in equal empty cells; the library update badge and new-version dot are drawn by the tab bar at real cell positions and follow contraction and expansion',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta14',
    versionCode: 93,
    items: [
      (
        '修复桌面包挑包与卡片更新：Windows/macOS/Linux 包默认优先 x64（amd64/x86_64/win64/linux64 等），不再沿用安卓 arm64 把 ARM 版下给普通电脑，通用包与无标记包次之、ARM 仅无其他可选时才挑；卡片标「更新」时始终下载 APK 真更新本机应用，不再被下载包系统设置带偏去下桌面包',
        'Desktop package picking and card updates fixed: Windows/macOS/Linux packages prefer x64 (amd64/x86_64/win64/linux64) instead of inheriting the Android arm64 default, with universal/unmarked next and ARM only when nothing else exists; a card button labelled Update always downloads the APK and really updates the installed app, never a desktop package',
      ),
      (
        '修复镜像页内登录洞：全部加速打开 GitHub 页后，页内点登录等凭据路径（登录/注册/改密/二次验证等）一律改回 GitHub 官方地址直连，凭据提交本体不经镜像、不重放；登录轮询改为跟随登录码有效期退避重试，弱网不再几次失败就放弃，码过期才停',
        'Mirror in-page sign-in hole closed: after opening a GitHub page through full acceleration, in-page credential paths (sign-in, join, password reset, 2FA) always go back to official GitHub direct, and credential submissions never pass through or replay via a mirror; sign-in polling now backs off and retries until the code itself expires instead of giving up after a few network failures',
      ),
      (
        '此前迁移曾重开手动关闭线路的用户，本版更新引导首位一次性明示并请逐条复查重新关闭（无法自动还原）；更新判定对包内版本未知的同名重发/tag 新包旧改明示未知态并按资产身份复核，不再假报已最新或误报；后台校验失败/降级的包记持久否决，同一资产不再每 6 小时重复下载，资产变更后自动重新复核',
        'Users whose manually disabled routes were re-enabled by an earlier migration get a one-time notice at the top of the update onboarding asking them to review and turn routes off again (it cannot be auto-restored); update detection now shows an explicit unknown state and re-checks asset identity for same-name re-releases and newer-tag-older-package cases instead of claiming up-to-date or a false update; background packages that fail verification or are downgrades get a persistent veto so the same asset is not re-downloaded every 6 hours, and a changed asset is re-checked automatically',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta13',
    versionCode: 92,
    items: [
      (
        '新增下载包系统选择：设置「下载与更新 → 下载包系统」可选 Android、HarmonyOS NEXT 纯血鸿蒙、Windows、macOS、Linux、iOS 或全部资产；详情页最新版、资源、版本筛选、最新发布与下载量统计、卡片下载都按所选系统挑包，资源选择器仍可手动改选其他包，非安卓包仅下载保存不在本机误装',
        'New download package platform setting (Downloads & updates): Android, HarmonyOS NEXT, Windows, macOS, Linux, iOS or all assets. Detail latest version, resources, release filter, latest/download stats and card downloads all follow the chosen platform; other assets can still be selected manually, and non-Android packages are download-only',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta12',
    versionCode: 91,
    items: [
      (
        '登录授权码改顶部通知显示：申请到代码后用组件库通知横幅在顶部持续显示授权码，打开软件内授权页也看得到，点通知可复制；等待授权期间自动保持，授权完成/取消/失败即停，不再来回切页抄代码',
        'The sign-in code now shows in a top notification banner from the component library and stays visible while the in-app authorization page is open; tap it to copy. It stops on success, cancel or failure, so there is no switching back and forth to read the code',
      ),
      (
        '账号退出入口前移：「我的 → 账号管理」添加账号下方直接显示退出当前账号（多账号时还有退出全部账号），不用滑到星标列表最底部找；退出仍先确认，只删本机凭据，本地收藏保留',
        'Sign-out moved up: My → Accounts now shows Sign out of current account right under Add account (plus Sign out of all accounts with several saved), instead of at the very bottom of the star list; it still confirms first, removes only local credentials, and keeps local favorites',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta11',
    versionCode: 90,
    items: [
      (
        '登录轮询改单通道：申请码胜出的通道单独轮询，不再多通道同时发同一登录码触发限速，失败按间隔串行轮换；多账号新增退出全部账号，添加已存在的账号会明示未新增已切换，取消添加不再误删原账号',
        'Sign-in polling now uses the single winning channel instead of sending the same code on several channels at once; multi-account gains sign-out-all, adding an existing account says so, and cancelling an add no longer removes the saved account',
      ),
      (
        '下载与配置修复：改无关设置不再清空翻译缓存重译；长中文文件名按字节截断不超系统上限；校验信息畸形下载前就明示拒绝；线路测速只认真响应，拦截页不再排前列；未知总长的分段响应逐段校验续请，不再截断包假成功；合并校验阶段明示状态',
        'Download/config fixes: unrelated setting changes no longer clear the translation cache; long CJK file names truncate by bytes; malformed digests are rejected before downloading; route probes only count real responses; unknown-length ranged responses are validated and continued; merge/verify stages show their status',
      ),
      (
        '界面与数据修复：设置页翻译分项拨开联动开总开关；头像只从 GitHub 官方域名加载；仓库详情校验身份、缺失数值不再被 0 覆盖；镜像列表失败短时负缓存不反复等待；发现页隐藏已安装后全隐藏时显示空态可继续加载，不再骨架死转',
        'UI/data fixes: translation sub-switches turn the master switch on; avatars load only from official GitHub hosts; repo detail validates identity and missing numbers no longer overwrite real values with 0; mirror-list failures are briefly negative-cached; Discover shows an empty state with load-more when everything loaded is hidden as installed',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta10',
    versionCode: 89,
    items: [
      (
        '修复加速超时口径：加速单线路总预算 12 秒、总截止 45 秒真生效，超时真取消连接，响应过大自动换线，不再分阶段叠加等待',
        'Acceleration timeouts now really hold: 12s total budget per route and a 45s overall deadline, timed-out connections are truly cancelled, and oversized responses switch routes instead of stacking stage waits',
      ),
      (
        '授权页（输密码/二次验证码）永远直连 GitHub 官方地址，不经加速线路；全部加速下申请码与轮询经线路的风险已在登录页/设置/引导明示，安全档全直连；切安全档/关加速/禁用线路后登录不再复用旧胜出线路',
        'The authorization page (password / 2FA) always goes direct to official GitHub, never through an acceleration route; full-mode code/polling route risk is disclosed in sign-in/settings/onboarding and Safe mode is fully direct; switching to Safe, turning acceleration off or disabling a route stops login reusing the old winning route',
      ),
      (
        '线路延迟改单一数据源，选线不再用旧延迟；更新不再自动重开你手动关闭的加速/镜像线路（此前版本若已重开过，可在设置里重新关闭，新增默认开启线路可在设置逐条开启）',
        'Route latency uses a single source so selection no longer uses stale values; updates no longer re-enable acceleration/mirror routes you turned off yourself (if an earlier version already re-enabled some, turn them off again in Settings; newly default-on routes can be enabled there)',
      ),
      (
        '更新判定纳入包内内部版本号 并覆盖全部入口：已知包内版本时 tag 新但包更旧不误报、同名热修复不漏报，未知时明示待复核，同主版本修订号参与比较；卡片/详情/自更新/待确认/zip 更新都有降级防线，手动选旧版仍可降级；后台更新与前台同口径，无正式版不再静默装预发布',
        'Update detection now uses the APK versionCode across every entry: a newer tag with an older package is not reported or re-downloaded, same-name hotfixes are not missed, revision numbers take part in comparison, and cards/detail/self-update/pending/zip updates all have downgrade guards (manual downgrade still allowed); background updates match the foreground and no longer silently install a pre-release when no stable exists',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta9',
    versionCode: 88,
    items: [
      (
        '修复版本识别把降级误报更新：单整数主版带修订/哈希后缀（如 oss-98.r530.哈希）以前把修订号当主版本，已装更高版也报有新版；现在按真实主版本比较，应用库/卡片/详情/角标同口径，旧误报缓存自动清掉；一键更新下载后再按包内内部版本号 复核，下载包比已装旧就停装明示（手动选旧版仍可降级）',
        'Fixed version detection reporting a downgrade as an update: single-number versions with revision/hash suffixes (e.g. oss-98.r530.hash) used to treat the revision as the main version; library/cards/detail/badges now compare the real version and stale false prompts clear themselves. One-tap updates also re-check the downloaded APK versionCode and stop if it is older than installed (manual downgrade still allowed)',
      ),
      (
        '数值调节改精确调节：下载线程数、加载失败等待、大字号封顶去掉滑动条，改加减步进加点数值输入任意值；引导页下载线程同样步进加输入，不再只能选档位',
        'Precise numeric controls: download threads, load-failure wait and large-font cap drop sliders for +/- steppers plus tap-to-type any value; onboarding download threads work the same instead of fixed tiers',
      ),
      (
        '加速线路扩池去卡：核实存活的国内加速线路全部默认开启进池（新增 githubproxy.cc 等），已死/需注册 Key/未核实不安全的默认关闭，老用户一次性迁移开池后尊重自选开关；API 请求单线路至多等 12 秒、代理不支持 API 返回错误码自动换线不再整链失败',
        'Acceleration pool expanded and de-lagged: verified-alive domestic routes are all on by default (including new githubproxy.cc), dead/key-required/unverified ones stay off, existing users are migrated once then their switches are respected; API requests wait at most 12s per route and a proxy that cannot serve API no longer fails the whole chain',
      ),
      (
        '登录页增加连不上提示：申请登录码等待与失败时按当前加速状态明示怎么办——没开加速提示开启全部加速、安全档提示切全部加速、已开全部加速提示换线路靠前或换网络，不再无响应干等',
        'Sign-in page now explains connection trouble: while requesting a code or after failure it says what to do for the current acceleration state — enable Full, switch from Safe to Full, or move another route first / change network',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta8',
    versionCode: 87,
    items: [
      (
        '新增多账号：可添加多个 GitHub 账号、点按切换、移除非当前账号、退出当前账号（有其它账号自动切换过去）；旧单账号登录自动迁移，添加账号不用先退出，切换后星标按新账号同步，本地收藏不丢',
        'Multi-account: add several GitHub accounts, tap to switch, remove non-current accounts, and sign out of the current one (another saved account becomes active); the old single login migrates automatically, adding does not require signing out first, stars resync per account, and local favorites are kept',
      ),
      (
        '修复登录后星标弹窗不出现：显式登录或添加账号成功后必弹（已星标时显示已星标状态），启动恢复登录与切换账号不重复打扰；仍手动点星标，绝不自动星标',
        'Fixed the star sheet not appearing after sign-in: explicit login or adding an account always shows it (with already-starred state when applicable), while launch restore and account switching do not repeat it; starring stays manual, never automatic',
      ),
      (
        '登录加速修复：申请登录码时加速线路、直连与备用解析同时竞速，不再等加速线路全部失败才直连；登录半屏显示阶段进度，授权页走申请码胜出通道，失败自动重试退避；全部加速为默认档口径已修正',
        'Login acceleration fixed: accelerator routes, direct and backup resolution race at once when requesting a sign-in code instead of waiting for routes to fail first; the login sheet shows stage progress, the authorization page uses the winning channel, and polling backs off on failure; full-acceleration default wording corrected',
      ),
      (
        '自动安装自动识别：只用已授权的超级权限/Shizuku/Dhizuku（超级权限优先），未授权不弹窗静默跳过，失败自动切下一种；无权限且未配置第三方安装器直接系统安装，正常用户不受影响；显式选静默方式仍可申请授权后同次安装',
        'Automatic install recognition: uses only already-authorized Root/Shizuku/Dhizuku (Root first), skips unauthorized channels without prompts, and falls through on failure; with no permission and no third-party installer configured it opens the system installer directly; explicitly choosing a silent method can still request authorization and install in the same tap',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta7',
    versionCode: 86,
    items: [
      (
        '修复跟随系统语言识别：系统语言是中文时打开软件却成'
            '英文界面的问题。以前只读引擎上报的单个语言，部分'
            '系统/单应用语言设置下它会报英文；现在改读设备系统'
            '语言列表为准（不受单应用语言覆盖影响），按偏好顺序'
            '取首个支持语种，原生选择器/通知与翻译目标同步同'
            '口径，回前台与系统语言变化时自动重读跟随',
        'Fixed follow-system language detection: the app could '
            'open in English while the system language was '
            'Chinese. It used to read a single engine-reported '
            'locale, which some ROMs / per-app language settings '
            'report as English; it now reads the device system '
            'language list (unaffected by per-app overrides), '
            'picks the first supported language in preference '
            'order, keeps native pickers/notifications and the '
            'translation target in sync, and re-reads on resume '
            'and system language changes',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta6',
    versionCode: 85,
    items: [
      (
        '安装即关联：从仓库页、搜索/首页卡片、应用库或浏览器'
            '安装的软件，包名在发起安装时就直接关联到该仓库，'
            '完全不靠应用库识别猜；装好后搜索页、详情页与各处'
            '卡片立刻显示已安装。关自动安装或仅下载后手动安装'
            '的，也按已下载记录对证关联；以前只下载后手动装、'
            '识别又认不出的，打开软件刷新时会自动补关联。'
            '识别结果不再覆盖安装关联，解除关联仍被尊重',
        'Install-to-link: apps installed from a repository page, '
            'search/home cards, the library or the browser are '
            'linked to that repository the moment installation '
            'starts, without relying on library recognition; '
            'once installed, search, detail and cards show '
            'Installed right away. Manual installs after '
            'download-only are linked from the download record, '
            'and earlier manual installs that recognition missed '
            'are linked on refresh. Recognition no longer '
            'overwrites install links, and unlinking is still '
            'respected',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta5',
    versionCode: 84,
    items: [
      (
        '超级权限/Shizuku/Dhizuku 静默安装引擎换成现成 Ackpine：'
            '不再用自写命令安装，授权后静默安装更稳；失败原因'
            '明示，不再无声改系统安装器。系统安装与第三方安装'
            '保持不变',
        'Root/Shizuku/Dhizuku silent installs now use the '
            'ready-made Ackpine engine instead of home-grown '
            'commands: steadier silent installs after '
            'authorization, with failure reasons shown instead '
            'of silently falling back to the system installer. '
            'System and third-party installs are unchanged',
      ),
      (
        '仓库详情页版本列表展开到最近 100 个版本，新增小筛选'
            '按钮，可按全部/稳定版/预发布/有安装包筛选（带计数）；'
            '下载连接数默认改为 16（上限仍 128），仍为旧默认 32 '
            '的自动迁到 16，自己改过的连接数保留；修复更新红点/'
            '应用库角标偶尔残留：应用卸载、解除关联或已升级到'
            '最新版后，旧更新提示会同步清掉',
        'Repository detail now lists up to the latest 100 '
            'releases with a small filter button for all / stable '
            '/ pre-release / with-APK (with counts); download '
            'connections now default to 16 (max still 128), '
            'users still on the old default 32 move to 16 while '
            'manually chosen values are kept; fixed update dots '
            'and library badges occasionally lingering after an '
            'app is uninstalled, unlinked or already updated',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta4',
    versionCode: 83,
    items: [
      (
        '极限审查修复：下载尝试线路从 8 个镜像扩到 12 个，'
            '加速候选也作兜底，已开启镜像全部参与测速；探针被拒'
            '带网页内容不再被误判镜像错误页，限流时真降并发，'
            '关 gzip 防分片错位，写盘背压防内存堆积。自动安装'
            '静默通道失败后停下明示原因，不再无声改系统安装器；'
            'Shizuku binder 监听、第三方安装器口径、当前用户安装'
            '一并修复。识别失败不再落盘为未识别，手动关联优先于'
            '旧安装记录，已装列表读取失败不清空应用库',
        'Extreme-audit fixes: download attempts now cover 12 '
            'mirrors with accelerator candidates as fallback and '
            'all enabled mirrors speed-tested; rejected probes '
            'with web-page bodies are no longer mistaken for '
            'mirror error pages, rate limits truly reduce '
            'concurrency, gzip is disabled to protect chunk '
            'offsets, and writes use backpressure. Automatic '
            'install now stops with the reason when a silent '
            'channel fails instead of silently opening the '
            'system installer; Shizuku binder listening, '
            'third-party installer matching and current-user '
            'installs are fixed. Recognition failures are no '
            'longer saved as unrecognized, manual links win '
            'over old install records, and a failed installed-'
            'apps read no longer clears the library',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta3',
    versionCode: 82,
    items: [
      (
        '下载 0 字节就换线审查修复：探针已通但正文首字节慢'
            '（冷镜像回源大文件）时给足 45 秒，不再与探针共用'
            '20 秒被看门狗截断；多线程改为慢启动（首批至多 8 条'
            '连接，成功后逐步加到设置线程数），撞并发限流'
            '（403/429 等）时降并发、回队尾冷却重试，一块被拒'
            '不再判整线死亡；探针被镜像拒绝时退单连接真试一次；'
            '换线状态明示失败原因与当前线路，0 字节换线不再'
            '只能猜；整线零进展连续失败有预算，不轮流打爆镜像',
        'Fixed downloads switching lines at 0 bytes: after a '
            'successful probe the body now gets 45 seconds for the '
            'first byte (cold mirrors fetching large files) instead '
            'of sharing the 20-second probe limit; multi-connection '
            'downloads slow-start with at most 8 connections and '
            'ramp up to the set thread count, rate-limit rejections '
            '(403/429) reduce concurrency and requeue the chunk '
            'instead of killing the whole line; a rejected probe '
            'falls back to a real single-connection attempt; line '
            'switches now show the failure reason and current line; '
            'zero-progress failures are budgeted so mirrors are '
            'not hammered chunk by chunk',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta2',
    versionCode: 81,
    items: [
      (
        '五种安装方式全面审查修复：自动模式不再无声跳过已授权的 '
            'Shizuku/Dhizuku（只看运行/激活，不卡管理器包名），跳过或'
            '失败的原因会明示，已授权通道在时未授权超级权限不再先弹窗'
            '挡路；显式选超级权限/Shizuku/Dhizuku 先申请授权并等待，'
            '授权后同一次点按直接装；自定义安装与引导页选第三方可'
            '就地选择安装器，安装器列表排除系统安装器并锁定组件，'
            '浏览器下载确认后也按设置方式安装；系统安装锁定系统包'
            '安装器，GitApps 自身更新固定系统安装器时会明示；后台'
            'Dhizuku 真静默、第三方通知真打开所选安装器、自身永不'
            '后台静默替换',
        'All five install methods audited and fixed: automatic mode '
            'no longer silently skips authorized Shizuku/Dhizuku, '
            'skip/failure reasons are shown, and unauthorized Root '
            'no longer blocks an authorized channel; explicit '
            'Root/Shizuku/Dhizuku request permission and install in '
            'the same tap; custom install and onboarding can pick a '
            'third-party installer in place, the list excludes the '
            'system installer and locks the component, and browser '
            'downloads follow the install setting; system install '
            'locks to the system package installer, GitApps '
            'self-update explains its system-installer rule, and '
            'background Dhizuku/third-party/self handling now match '
            'the setting',
      ),
      (
        '全功能核验修复：下载镜像开关关掉后真只走直连（加速线路'
            '单独组装，不再借镜像兜底），镜像禁用列表对加速同样生效；'
            '隐藏已安装、卡片翻译等设置改完立即刷新；数据保存失败'
            '会明示；引导页后台自动更新登记失败会回滚开关；恢复'
            '个性化默认会明示加速一并恢复默认',
        'Full-function audit fixes: turning the download-mirror '
            'switch off now truly means direct only, disabled '
            'mirrors are honored by acceleration too, hide-installed '
            'and card-translation settings refresh immediately, '
            'data save failures are shown, onboarding background '
            'update failures roll the switch back, and restoring '
            'personalization defaults discloses the acceleration '
            'reset',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5beta1',
    versionCode: 80,
    items: [
      (
        '多线程下载换节点放宽：好线路短暂未响应不再频繁换节点——'
            '开头 20 秒没下到数据才换线，中途整线 45 秒无新数据才换线，'
            '持续 60 秒平均低于 8KB/s 才判低速假活；单个分块 35 秒'
            '（尾块 15 秒）无数据只重开本块，单块失败先回队尾重试，'
            '其他连接仍在下载时不拖垮整线。真卡死仍会自动换线',
        'Multi-connection downloads switch lines less eagerly: '
            'a good line that briefly stops responding is given more '
            'time — 20 seconds with no data at the start, 45 seconds '
            'with no new data mid-download, or 60 seconds averaging '
            'under 8KB/s before switching; one stalled chunk only '
            'reopens itself and a failed chunk goes back to the queue '
            'instead of killing the whole line while other connections '
            'are still downloading. A truly dead line still switches',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.5',
    versionCode: 79,
    items: [
      (
        '正式版：和上一个正式版 v1.5.1.4 相比，仓库详情的星标、'
            '简介、最新发布、下载量改以 GitHub 官方实时数据为准，'
            '后端索引滞后不再显示旧数值；同类旧数据一并校准——'
            '关联候选最新版取更高者、打开候选列表强制补拉、'
            '分支/派生/依赖/安装包核实缓存 10 分钟过期、'
            '收藏下拉刷新不再被旧文件顶回、派生卡片星标简介同步校准。'
            '这一版经新验证工具检查，检查无问题后升正式版',
        'Stable release: compared with the previous stable release '
            'v1.5.1.4, stars, description, latest release and '
            'download count now follow live GitHub data instead of a '
            'lagging backend index; similar stale data is corrected '
            'too — association candidates keep the newer latest '
            'version and refresh when opened, branch/fork/dependency/'
            'installer caches expire after 10 minutes, favorites '
            'pull-to-refresh is no longer overwritten by the old '
            'file, and fork cards sync stars and descriptions. '
            'Promoted to stable after the verification stack passed',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4beta1',
    versionCode: 78,
    items: [
      (
        '显示数据校准：仓库详情的星标、简介、最新发布、下载量'
            '改以 GitHub 官方实时数据为准，后端索引滞后时不再'
            '显示旧数值，卡片与详情页口径一致',
        'Display data corrected: stars, description, latest '
            'release and download count on the repository page now '
            'follow live GitHub data, so a lagging backend index no '
            'longer shows stale numbers and cards match the detail '
            'page',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4',
    versionCode: 77,
    items: [
      (
        '正式版：和上一个正式版 v1.5.1.3 相比的新东西都在启动配置页'
            '第 1 页分组汇总，只讲最终状态；这一版经新验证工具检查'
            '（密钥扫描、定版规则、依赖漏洞、死链、全量测试），'
            '检查无问题后升正式版',
        'Stable release: everything new compared with the previous '
            'stable release v1.5.1.3 is summarized on the first '
            'onboarding page in final-state groups; promoted to '
            'stable after the verification stack passed '
            '(secret scan, settled rules, dependency vulnerabilities, '
            'dead links, full tests)',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta8',
    versionCode: 76,
    items: [
      (
        '已安装识别优化：打开软件立即后台读已装列表并识别，'
            '主页、搜索、收藏等卡片识别完成后原地切「已安装」'
            '不再显示下载，不必进仓库页才提示；包名尾段带 '
            '_app 等通用后缀（如 LocalSend）且作者段、应用名'
            '与仓库名精确一致时自动关联，旧待确认记录也会'
            '本地重判自动认回',
        'Installed detection improved: the installed list is read '
            'and recognized in the background on launch, and home, '
            'search and favorites cards switch to Installed in place '
            'instead of showing Download until the repository page; '
            'packages whose tail carries a generic suffix like _app '
            '(e.g. LocalSend) link automatically when owner segment '
            'and label match the repository exactly, and old pending '
            'records are re-judged locally',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta7',
    versionCode: 75,
    items: [
      (
        '标签栏显示模式（设置「标签栏与首页」里打开，默认全关）：'
            '仅选中标签显示文字、仅图标标签栏、滚动时收起标签栏'
            '（向上滚动/回到顶部/点底部把手展开）、紧凑标签栏；'
            '仅选中与仅图标互斥，隐藏文字时读屏名称仍保留',
        'Tab bar display modes (in Settings, all off by default): '
            'label only on the selected tab, icon-only tab bar, '
            'collapse on scroll (expand by scrolling up, returning '
            'to top, or tapping the bottom handle), and compact '
            'tab bar; label-on-selected and icon-only are mutually '
            'exclusive and screen-reader names are kept',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta6',
    versionCode: 74,
    items: [
      (
        '浏览器翻译优化：底部翻译按钮不再是开关，未开启点按直接'
            '翻译本页，已开启点按刷新翻译补译新界面与失败段落；'
            '界面变化后翻译自动唤醒补译，失败段落也会自动重试，'
            '恢复原文在菜单里',
        'Browser translation improved: the bottom translate button '
            'is no longer a toggle — tap to translate the page, or '
            'tap again to refresh and catch up with new content and '
            'failed passages; translation also wakes up on page '
            'changes and retries failures automatically, with '
            'show-original in the menu',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta5',
    versionCode: 73,
    items: [
      (
        '版本号往后推一版，用于验证覆盖更新后 GitHub 账号登录状态'
            '是否保留；本版无功能改动，更新后请确认账号仍在登录状态',
        'Version bumped to verify that the GitHub sign-in state '
            'survives an in-place update; no functional changes, '
            'please confirm the account is still signed in after updating',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta4',
    versionCode: 72,
    items: [
      (
        '能添加的 GitHub 相关域名全加：代码片段、文档、接口、原始文件、'
            'codeload、Pages（*.github.io）、github.dev、github.blog 等'
            '几十个域名都可在系统默认打开页选为 GitApps；'
            '原始文件/源码包仓库链接直达详情，其余页面在应用内打开。'
            'github.com 已被官方应用验证时系统可能不让添加，'
            '其余域名仍可添加',
        'Every addable GitHub-related domain is now declared: '
            'gist, docs, api, raw, codeload, Pages (*.github.io), '
            'github.dev, github.blog and dozens more can be added '
            'to GitApps in system settings; raw/codeload repository '
            'links open details directly, other pages open in-app. '
            'github.com itself may stay with the official app where '
            'it is verified, the rest remain addable',
      ),
      (
        '引导页可关闭：顶栏有关闭按钮，「跳过」与系统返回也都'
            '直接关闭引导页进入软件，已改设置保留，同版本不再重弹',
        'The guide can be closed: use the close button in the top '
            'bar, Skip, or the system Back button to enter the app '
            'directly; changed settings are kept and the guide does '
            'not reappear for the same version',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta3',
    versionCode: 71,
    items: [
      (
        'GitHub 链接可默认用 GitApps 打开：设置里可去系统默认打开页'
            '把 github.com 选为 GitApps；仓库链接直达详情，作者/搜索/'
            '主题直达对应页，其他 GitHub 页面在应用内打开',
        'GitHub links can open in GitApps by default: choose GitApps '
            'for github.com in system settings; repositories, '
            'authors, search and topics go to matching pages, other '
            'GitHub pages open in-app',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta2',
    versionCode: 70,
    items: [
      (
        '申请登录码直接走加速器路线：全部加速档下多条加速线路'
            '并行竞速，谁先真返回登录码谁赢，轮询走胜出的那一条；'
            '加速全失败才直连兜底，不再先等直连转圈',
        'Sign-in codes now go straight through accelerator routes: '
            'routes race in parallel under full acceleration, the '
            'first real code wins and polling reuses that route; '
            'direct access is only a fallback',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3beta1',
    versionCode: 69,
    items: [
      (
        '登录再修：申请登录码直连、备用解析直连与可用线路并行'
            '竞速，下载代理等做不了登录的通道不再参与；失败会'
            '如实显示哪几条通道没通，不再长时间转圈后只报网络失败',
        'Sign-in fixed further: code requests race direct, '
            'backup-resolution direct and usable routes in parallel, '
            'excluding channels that cannot do sign-in; failures '
            'name the channels that did not get through',
      ),
      (
        '应用库自关联堵死回写：GitApps 自己确定性关联自家仓库，'
            '旧的已跳过/待确认记录升级后自动覆盖（明确解除关联'
            '仍尊重），不再停在待确认里',
        'Self-linking is now write-protected: GitApps links itself '
            'to its own repository deterministically and old skipped '
            'or pending records are replaced on upgrade, while an '
            'explicit unlink is still respected',
      ),
      (
        '关联候选列表增加星标、下载量、最新版本号与当前版本'
            '对比；历史版本含当前版本且下载名称与应用名相同时'
            '可自动关联（设置开关，默认关闭，关时只进待确认），'
            '辅助判断不再只看置信度',
        'Association candidates now show stars, downloads, the '
            'latest version and a comparison with the installed '
            'version; matching release history plus matching '
            'download name can link automatically (settings '
            'switch, off by default; pending while off)',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.3',
    versionCode: 68,
    items: [
      (
        '正式版：和上一个正式版相比的新东西都在启动配置页第 1 页'
            '分组汇总，只讲最终状态；这一版经新验证工具检查'
            '（密钥扫描、定版规则、依赖漏洞、死链、全量测试），'
            '发现的问题已修复并复验通过',
        'Stable release: everything new compared with the previous '
            'stable release is summarized on the first onboarding page '
            'in final-state groups; this build passed the new '
            'verification stack (secret scan, settled rules, dependency '
            'vulnerabilities, dead links, full tests) after fixes',
      ),
      (
        '引导页最后一页新增「帮忙宣传」二级菜单（首次安装与更新'
            '都有）：现成文案可直接复制；宣传效果好，在「关于」页'
            '加群艾特作者，新版本引导页宣传贡献里会增加你的名字',
        'New Help spread the word entry on the last onboarding '
            'page (both first install and update) with copy-ready '
            'text; if it spreads well, join the group from About '
            'and mention the author to be named next version',
      ),
      (
        '登录优化：申请登录码改多线路与直连并行竞速、建连全程'
            '计时，不再逐条串行等线路导致请求一直发不出去；'
            '轮询仍只走胜出线路',
        'Sign-in optimized: requesting a code now races routes '
            'and direct connection in parallel with full connect '
            'timeouts instead of waiting route by route',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.2beta3',
    versionCode: 67,
    items: [
      (
        '打开软件后台测速各类翻译：已开启引擎并发短句真翻译计时，'
            '之后优先用测速最快的（手动调过引擎顺序则按你的顺序），'
            '设置翻译页能看到各引擎上次测速毫秒',
        'Translation engines are speed-tested in the background on '
            'opening the app and the fastest is preferred (your '
            'manual engine order still wins); last measured '
            'milliseconds show in Translation settings',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.2beta2',
    versionCode: 66,
    items: [
      (
        '已安装应用显示优化：首页、搜索页、收藏等列表卡片统一'
            '标记「✓ 已安装 版本号」，有新版会提示；已安装且无新版'
            '时下载按钮变为「已安装 · 打开」，点按直接打开应用',
        'Installed apps are now marked on home, search, favorites '
            'and other list cards with the installed version and '
            'update availability; when up to date the download '
            'button becomes Installed · Open',
      ),
      (
        '设置新增两个单独开关：首页隐藏已安装应用、搜索页隐藏'
            '已安装应用，默认关、互不影响，开启后对应列表不显示'
            '已安装的应用',
        'Two new separate settings switches hide installed apps '
            'on the home list and in search results, both off by '
            'default and independent of each other',
      ),
      (
        '下载尾部优化：小块队列领取下载，快连接多下、慢连接少下，'
            '最后一点不再被一条慢连接拖住等半天；合并与校验同遍'
            '完成',
        'Download tail optimized with a small-chunk work queue '
            'so the last bit is no longer dragged by one slow '
            'connection; merging and verification in a single pass',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.2beta1',
    versionCode: 65,
    items: [
      (
        '应用库把 GitApps 自己关联到自家仓库：不再靠识别猜，'
            '库里能看到自身版本与可更新状态，点更新走系统安装器',
        'The library now links GitApps itself to its own repository '
            'deterministically instead of relying on recognition; its '
            'version and update state show in the library and updating '
            'uses the system installer',
      ),
      (
        '再修自己更新自己卡死：检查更新整体限时、下载限连接数、'
            '关于页实时显示下载与校验进度且不再自动跳仓库详情页，'
            '任何入口装自身都强制系统安装器，不走静默替换',
        'Self-update freezing fixed further: update checks are '
            'time-boxed, downloads use fewer connections, the About '
            'page shows live download/verification progress without '
            'jumping to the repository page, and installing GitApps '
            'itself always uses the system installer',
      ),
      (
        '下载停滞自动换新线路：中途无新数据或速度持续过低就'
            '放弃该线路、保留已下进度换镜像继续下，不再进度条'
            '卡住不动；下载镜像默认打开，多线程默认 32、'
            '上限 128',
        'Stalled downloads switch lines automatically: no new '
            'data or persistently low speed abandons the line and '
            'continues on a mirror keeping downloaded progress, '
            'instead of freezing; download mirrors are on by '
            'default, threads default to 32 with a 128 maximum',
      ),
      (
        '下载尾部优化：文件切成小块由连接排队领取，快连接多下、'
            '慢连接少下，最后一点不再被一条慢连接拖住等半天；'
            '下载完合并与校验同遍完成，不再重复读文件干等',
        'Download tail optimized: files are split into small '
            'chunks claimed by connections from a queue, so fast '
            'connections do more and the last bit is no longer '
            'dragged by one slow connection; merging and '
            'verification finish in a single pass',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.2',
    versionCode: 64,
    items: [
      (
        '正式版：修复自己更新自己卡死——下载完成后的文件校验不再'
            '卡住界面，自更新固定走系统安装器完成替换，检查更新的'
            '网络请求全程带超时，不再无限等待',
        'Stable release: fixed self-update freezing — post-download '
            'verification no longer blocks the UI, self-update always '
            'uses the system installer, and update checks time out '
            'instead of waiting forever',
      ),
      (
        '关于页版本号改为实时读取当前版本，不再停留在旧版本号；'
            '更新引导页拿现在的版本和之前的正式版对比，只讲最终'
            '状态',
        'The About page now reads the current version live instead '
            'of showing a stale version number; the update onboarding '
            'compares this version with the previous stable release '
            'in final-state terms',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.1beta1',
    versionCode: 63,
    items: [
      (
        '修复自己更新自己卡死：下载完成后的文件校验不再卡住界面，'
            '自更新固定走系统安装器完成替换（静默安装替换自身会'
            '杀掉本进程导致悬空卡死），检查更新的网络请求全程带'
            '超时，不再无限等待',
        'Fixed self-update freezing: post-download verification no '
            'longer blocks the UI, self-update always uses the system '
            'installer to replace the app (silent self-replacement '
            'kills this process and hangs), and update checks time '
            'out instead of waiting forever',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.1',
    versionCode: 62,
    items: [
      (
        'GitHub 加速改为默认打开、全局模式（全部加速，含登录）：'
            '新装与升级后自动开启并测速选线，启动配置页里可以关闭，'
            '设置里也可改安全档（登录直连）或关掉；关掉后不会被'
            '默认值顶回来',
        'GitHub acceleration is now on by default in full mode '
            '(including sign-in): fresh installs and upgrades enable '
            'it automatically with route testing, it can be turned '
            'off in onboarding, or switched to Safe mode (direct '
            'sign-in) or off in Settings; turning it off sticks',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1',
    versionCode: 61,
    items: [
      (
        '正式版：和上一个正式版相比的新东西都在启动配置页第 1 页'
            '分组汇总，只讲最终状态；这一版经新验证工具全量检查'
            '（密钥扫描、定版规则、依赖漏洞、死链、全量测试），'
            '发现的问题已修复并复验通过',
        'Stable release: everything new compared with the previous '
            'stable release is summarized on the first onboarding page '
            'in final-state groups; this build passed the new '
            'verification stack (secret scan, settled rules, dependency '
            'vulnerabilities, dead links, full tests) after fixes',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta24',
    versionCode: 60,
    items: [
      (
        '启动配置页重新设计：首次安装与更新两种都重做；更新版'
            '第 1 页拿现在的版本和之前的正式版对比，分组汇总只讲'
            '最终状态的变化，中间的过渡版本不介绍',
        'Onboarding redesigned for both first install and updates; '
            'the update flow compares this version with the previous '
            'stable release in grouped final-state summaries, without '
            'introducing the transitional versions in between',
      ),
      (
        '全软件检查修复一轮：版本号与请求标识全处同步，镜像目录'
            '与引导页细节修正',
        'A full check-and-fix pass: version strings and the request '
            'identifier are in sync everywhere, mirror catalogue and '
            'onboarding details corrected',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta23',
    versionCode: 59,
    items: [
      (
        '「全局液态玻璃」档位再夸张一档：不只按钮，每个可点击的'
            '东西、卡片、列表行、搜索词条、输入框、二级菜单行全部'
            '换成玻璃效果，就是这么夸张；全部用组件库现有效果，'
            '最吃性能，低端机可能掉帧，默认仍是标准档',
        'The Global liquid glass tier goes further: not just buttons, '
            'every tappable element, card, list row, search chip, '
            'input field and menu row becomes glass, all using the '
            'component library effects; it is the most demanding tier '
            'and may drop frames on low-end devices, Standard remains '
            'the default',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta22',
    versionCode: 58,
    items: [
      (
        '液态玻璃新增「全局液态玻璃」档位：所有按钮全部换成玻璃效果，'
            '在设置或启动引导的外观里用小列表选择；最吃性能，'
            '低端机可能掉帧，默认仍是标准档',
        'New Global liquid glass tier: every button becomes glass, '
            'selectable from the small list in Settings or onboarding '
            'appearance; it is the most demanding tier and may drop '
            'frames on low-end devices, Standard remains the default',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta21',
    versionCode: 57,
    items: [
      (
        '新增 GitHub 加速（默认关闭，不占 VPN 通道，只加速本软件）：'
            '开启后进软件自动测速直连与各条国内直连线路并自动选线，'
            '失败自动换线；免费免登录的稳定线路默认优先，'
            '也含需注册的服务，优先级可在设置里更改',
        'New GitHub acceleration (off by default, no VPN channel, '
            'only accelerates this app): when on, it tests direct and '
            'domestically reachable routes on entry and picks one '
            'automatically, switching on failure; stable free '
            'no-login routes come first by default, registration-based '
            'services are included, and priority can be changed in '
            'settings',
      ),
      (
        '加速分两档：默认全部加速连登录一起走加速线路（引导页可'
            '关闭）；安全档只加速公开搜索与下载，登录与令牌'
            '永远直连，在设置里切换',
        'Two acceleration modes: Safe mode (default) only accelerates '
            'public search and downloads, login and token always go '
            'direct; Full mode also routes login through acceleration, '
            'with a risk confirmation before enabling',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta20',
    versionCode: 56,
    items: [
      (
        '二级菜单统一砍掉分组卡片背景，只用分割线分隔，界面更干净',
        'Secondary menus no longer use grouped card backgrounds; '
            'items are separated by divider lines only',
      ),
      (
        '独立搜索圆形按钮本体改为液态玻璃，与标签栏同材质',
        'The standalone search round button is now liquid glass, '
            'matching the tab bar material',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta19',
    versionCode: 55,
    items: [
      (
        '翻译按钮移到顶栏右侧小按钮（默认关，开启后卡片简介翻译、再点恢复原文），不再压住标签栏',
        'The translate button moved to a small button at the top-right '
            '(off by default; turn it on to translate card summaries, '
            'tap again to show the original) and no longer covers the '
            'tab bar',
      ),
      (
        '独立搜索按钮新增左右位置选项：可在设置与启动引导中选放在标签栏左边或右边，默认右边',
        'The standalone search button can now be placed on the left or '
            'right of the tab bar, chosen in Settings or onboarding, '
            'defaulting to the right',
      ),
      (
        '小列表按钮本身改为液态玻璃胶囊，说明文字在按钮外；发现页排序与搜索页排序等小列表从胶囊形变长出、按住滑动松手选中',
        'Small-list buttons are now liquid-glass capsules with the '
            'label outside the button; sort menus grow out of the '
            'capsule, slide while holding and release to select',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta18',
    versionCode: 54,
    items: [
      (
        '小列表滑动选择：发现页排序与搜索页排序等小列表从按钮处形变长出，按住滑动到选项松手即选中，关闭时缩回按钮',
        'Small-list slide selection: sort menus on Discover and Search '
            'grow out of their button, slide while holding to an option '
            'and release to select, then shrink back into the button',
      ),
      (
        '本身就是主仓库时不再显示主仓库与其他派生入口，只有核实为别人分支的仓库才显示',
        'The main-repository and other-forks entry is hidden for '
            'repositories that are themselves the main repository and '
            'shown only for verified forks',
      ),
      (
        '全部分支界面补齐图标与信息：顶部仓库头卡显示头像、分支数、默认分支与星标/派生/下载量，每条分支带图标及默认、受保护、提交标签',
        'All-branches sheet completed with icons and info: a repository '
            'header card shows avatar, branch count, default branch and '
            'stars/forks/downloads, and each branch has an icon with '
            'default, protected and commit labels',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta17',
    versionCode: 53,
    items: [
      (
        '翻译按钮补齐：标签栏旁新增翻译按钮（默认关，点按开启卡片简介翻译、再点恢复原文），详情简介、更新内容、标签与网页翻译已译时按钮变为恢复原文',
        'Translation buttons completed: a translate button beside the '
            'tab bar (off by default; tap to translate card summaries, '
            'tap again to show the original), and detail, release-note, '
            'tag and web-page translation buttons switch to show the '
            'original once translated',
      ),
      (
        '设置新增关闭所有更新提示开关：开启后角标与各处更新提示全部关闭，只在应用库内显示可更新',
        'New setting to hide all update hints: badges and update '
            'prompts everywhere are turned off, and updatable apps are '
            'shown only inside the library',
      ),
      (
        '详情页下半区板块优化：关于此应用、分支与开源项目、关联应用与全部版本标题层级、卡片底色圆角和间距统一，衔接更自然',
        'Detail page lower sections refined: headings, card surfaces, '
            'corner radii and spacing are unified across about, '
            'branches and open source, related apps and all versions '
            'for a more natural flow',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta16',
    versionCode: 52,
    items: [
      (
        '安装完成自动识别：装好后详情页变为已安装并自动关联收录到应用库，待确认安装包自动删除，同版本重装也能确认',
        'Install completion is detected automatically: the detail page '
            'switches to installed, the app is linked into the library '
            'and the pending package is removed; same-version reinstalls '
            'are confirmed too',
      ),
      (
        '自己更新自己不再卡死：下载校验不卡界面，自更新走系统'
            '安装器完成替换，检查更新全程带超时',
        'Self-update no longer freezes: verification does not block '
            'the UI, the system installer performs the replacement, '
            'and update checks always time out',
      ),
      (
        '无 APK 资产的 zip 更新单独一栏：不在应用库作更新提示，默认收缩列在可更新下方，有 zip 可直接下载保存',
        'ZIP updates without an APK asset get their own collapsed '
            'section below updatable apps, do not count as update '
            'prompts, and can be downloaded directly',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta15',
    versionCode: 51,
    items: [
      (
        '应用库识别优化：包名、软件名与清单信息本地加权判定，后端没认出时自动用完整搜索引擎多路召回，提高识别率且不乱关联',
        'Library recognition improved: package name, app label and '
            'manifest hints are weighted locally, and when the backend '
            'finds nothing the full search engine recalls candidates '
            'through several routes without false links',
      ),
      (
        '待确认应用同样可以搜索仓库关联，候选都不对时自动搜索软件名与包名，点选即关联',
        'Pending-confirmation apps can also search repository '
            'associations; when no candidate matches, the app name and '
            'package are searched automatically and a tap links it',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta14',
    versionCode: 50,
    items: [
      (
        '下载默认优先官方直连，失败或 5 秒未下到任何数据真切换镜像源；每次进软件后台静默测镜像连接延迟并自动排序',
        'Downloads use the official site first and truly switch to '
            'mirrors on failure or prolonged no-data; a good line '
            'that briefly stalls is given time to recover; mirror '
            'latency is measured silently on entry and sorted automatically',
      ),
      (
        '仓库详情页界面优化；点分支直接在仓库界面打开，不再跳浏览器',
        'Repository detail UI refined; branches open directly in the '
            'repository page instead of the browser',
      ),
      (
        '主仓库与其他派生列表显示星标、派生与下载量，与主页卡片一致',
        'Main repository and fork lists show stars, forks and download '
            'counts, matching home cards',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta13',
    versionCode: 49,
    items: [
      (
        '关于页去掉两段说明小字，界面更简洁',
        'Removed two small explanatory notes from the About page '
            'for a cleaner interface',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta12',
    versionCode: 48,
    items: [
      (
        '启动配置页赞助功能与赞助名单单独成页：更新版第 3 页，首次版最后一页，不再与星标同页',
        'Sponsorship and the sponsor list get their own setup page: '
            'page 3 after updates and the last page on first launch, '
            'no longer sharing the star page',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta11',
    versionCode: 47,
    items: [
      (
        '下载修复：连接失败更快切换镜像源，探针瞬时失败自动重试',
        'Download fixes: faster mirror switching on connection '
            'failure and automatic probe retries on transient errors',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta10',
    versionCode: 46,
    items: [
      (
        '仓库页新增分支、主仓库与其他派生、用到的开源项目查看',
        'Repository pages can show branches, the main repository and '
            'other forks, and open source projects used',
      ),
      (
        '搜索仓库关联点按即自动搜索软件名称',
        'Repository association search starts automatically with the app name',
      ),
      (
        '应用库长名称时版本号换行显示',
        'Long app names wrap the version onto its own line in the library',
      ),
      (
        '登录弹窗两页：星标 GitApps 与收藏一键加入星标，仅下一页/完成',
        'Two-page sign-in prompt: star GitApps and star favorites at '
            'once, with only Next and Done navigation',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta9',
    versionCode: 45,
    items: [
      (
        '两种启动配置页：首次版全套配置，更新版只看更新内容与更新选项（对比上次正式版）',
        'Two startup setup flows: full setup on first launch; '
            'updates show only what changed since the last stable '
            'release plus update options',
      ),
      (
        '翻译预加载：启动后提前预热翻译会话',
        'Translation preload: warm up translation sessions after launch',
      ),
      (
        '下载 5 秒未下到任何数据自动切换镜像源',
        'Downloads switch mirror if no data arrives within 5 seconds',
      ),
      (
        '登录后弹窗邀请给 GitApps 点星标（手动点按，不自动加）',
        'After signing in, a prompt invites you to star GitApps '
            '(manual tap only, never automatic)',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta8',
    versionCode: 44,
    items: [
      (
        '翻译提速：会话缓存与预热、6 路并行、重复文案跨页秒出',
        'Faster translation: session cache and warm-up, 6-way '
            'parallel, repeated text reused across pages',
      ),
      (
        '启动配置最后一页增加赞助入口与赞助名单（按金额排序）',
        'Sponsor entry and sponsor list (sorted by amount) on the '
            'last onboarding page',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta7',
    versionCode: 43,
    items: [
      ('新增纯黑模式（主题第四档）', 'Pure black mode (fourth theme option)'),
      (
        '翻译自动换源：失败或超时立即切下一个引擎',
        'Translation auto-switches source on failure or timeout',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta6',
    versionCode: 42,
    items: [
      (
        '网页翻译修复并优化：译成设置语言、动态内容续译',
        'Web page translation fixed and improved: translates into '
            'the set language, keeps translating dynamic content',
      ),
      (
        'GitHub 常用页面预下载，慢网打开只需加载内容',
        'Common GitHub pages pre-downloaded, so slow networks only '
            'load the content',
      ),
      ('多语言优化，无需二次翻译', 'Multi-language improvements, no re-translation'),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta5',
    versionCode: 41,
    items: [
      (
        '修复 beta 版误报正式版更新',
        'Beta builds no longer falsely report the stable release '
            'as an update',
      ),
      ('关于页删掉重复的更新入口', 'Removed the duplicate update entry on the About page'),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta4',
    versionCode: 40,
    items: [
      (
        '赞助与赞助排行榜移到关于页图标板块下方',
        'Support and sponsor ranking moved below the icon card on '
            'the About page',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta3',
    versionCode: 39,
    items: [
      (
        '修复应用库自动识别 HTTP 400，识别不设超时',
        'Fixed library auto-recognition HTTP 400; recognition has '
            'no timeout',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta2',
    versionCode: 38,
    items: [
      ('关于页增加支持开发者与赞助排行榜', 'Support entry and sponsor ranking on About'),
      ('修复酷安「在 App 内打开」被拦截', 'Fixed Coolapk "open in app" being blocked'),
    ],
  ),
  ChangelogEntry(
    version: '1.5.0beta1',
    versionCode: 37,
    items: [
      (
        '引导页登录立即打开，不再等联网',
        'Onboarding sign-in opens immediately instead of waiting '
            'for the network',
      ),
      (
        '主页搜索与搜索页统一；结果少于 50 个自动模糊搜索',
        'Home search unified with the search page; fuzzy search '
            'auto-enables under 50 results',
      ),
    ],
  ),
];

/// 第 2 页「已更新」要展示的条目：对比上次看过的版本
/// （[lastSeenVersionCode]），列出其后到当前版本
/// （[currentVersionCode]）之间的全部更新，最新在前。
///
/// - 全新安装/重装（lastSeen 为 0）：只列当前版本，不把历史
///   全部倒出来。
/// - 设置里重新打开（lastSeen 已是当前版本）或降级安装：
///   只列当前版本，页面不空白、也不冒充有新更新。
/// - 跳过多个版本更新：中间各版逐版列出，不漏。
/// - 当前版本忘了写条目时退回最近一条（测试会先拦下发版）。
/// 上次正式版 versionCode（v1.8.0.6=114）：更新版配置页对比基准，
/// 只讲本版相对上个正式版的增量，不重复已发布内容。
const lastFormalVersionCode = 115;
const lastFormalVersion = '0.4.0';

/// 与上次正式版对比的汇总分组：(分组名, 条目)，条目与分组名
/// 均为 (中文, English)。只写现在版本相对正式版的最终状态：
/// 被后面版本改掉的中间做法不写、过渡版本号一律不出现。
/// 升版时同步维护：新功能并入对应分组，旧说法被取代就改写
/// 那一条，不要往下堆历史。
const formalComparisonSummary = <((String, String), List<(String, String)>)>[
  (
    ('自 v0.4.0 以来的更新', 'Since v0.4.0'),
    [
      (
        '账号保持登录：凭据完整保存、过期前自动刷新、401 自动刷新重试一次，失败保留账号',
        'Sign-in kept: full credential saved, refreshed before expiry, one refresh-and-retry on 401, account kept on failure',
      ),
      (
        '应用库与刷项目：15 板块仪表盘编辑、每应用更新规则；发现/搜索/详情渐进加载不跳版',
        'Library and swipe feed: 15-panel dashboard editing and per-app update rules; progressive loading without layout jumps',
      ),
      (
        '下载排队：同时点多个下载自动按先后排队，显示排在第几个，可取消；一键全部更新串行加队列，逐个更新不打架',
        'Download queue: several downloads queue FIFO with position shown and cancellation; update-all runs serially through the queue',
      ),
      (
        '搜索页置顶按钮统一液态玻璃样式；长应用名按钮不超边界，刷项目侧边按钮等比缩小不超显示区',
        'Search back-to-top unified to liquid glass; long app-name buttons fit their bounds and swipe-feed side buttons scale to fit',
      ),
      (
        '应用库一键更新与下载共用同一队列；登录后 GitHub 主页可正常下滑，账号保持登录',
        'Library update-all shares the download queue; the signed-in GitHub home page scrolls normally and sign-in is kept',
      ),
    ],
  ),
];

/// 首次安装第 2 页「本版本亮点」：讲这个版本能做什么（最终状态），
/// 与更新版的正式版对比汇总分开维护，互不冒充。
const firstInstallHighlights = <((String, String), List<(String, String)>)>[
  (
    ('下载与网络', 'Downloads & network'),
    [
      (
        '加速默认安全档：公开搜索与下载走线路、登录不加速；全局加速含登录，开启先弹窗警告。下载默认进 Downloads/GitApps，设置可改保存位置',
        'Safe acceleration by default: public search and downloads use routes, sign-in stays direct; Full acceleration includes sign-in with a warning first. Downloads go to Downloads/GitApps by default, location changeable in Settings',
      ),
      (
        '竞速选线后固定 16 线程下载，只留总进度与可展开线程明细；接口限流时网站数据兜底语言、星标与提交曲线',
        'route racing then a fixed 16-thread download with total progress and expandable thread details; website data fills languages, stargazers and commit charts when the API is rate-limited',
      ),
    ],
  ),
  (
    ('发现与推荐', 'Discover & recommendations'),
    [
      (
        '用母语搜外语应用，界面与介绍自动翻译；刷项目一页一个，下载与星标为强信号，已看沉后、未看优先',
        'Search foreign apps in your mother tongue with automatic translation; Swipe shows one app per page, downloads and stars are strong signals, seen items sink and unseen come first',
      ),
      (
        '应用识别单开关默认开：开源 13231 个、闭源 8388 个，离线按包名匹配，系统软件默认不检测',
        'App recognition on by default: 13,231 open-source and 8,388 closed-source entries matched offline by package name, system apps excluded by default',
      ),
    ],
  ),
  (
    ('界面与账号', 'Interface & account'),
    [
      (
        '液态玻璃分档可调，横屏主页与收藏一个板块、无顶栏；加载界面骨架占位，数据到达原地填入',
        'Adjustable liquid-glass tiers; landscape Home and Favorites are one block with no top bar; loading screens use skeletons filled in place',
      ),
      (
        '不登录可用基础功能；登录后收藏与星标同步，登录页有刷新登录状态按钮，升级账号保持登录',
        'Basic features work signed out; favorites sync with stars after sign-in, the sign-in page has a refresh-status button, and sign-in is kept on upgrade',
      ),
    ],
  ),
];

List<ChangelogEntry> changelogFor({
  required int lastSeenVersionCode,
  required int currentVersionCode,
}) {
  // 正式版更新页不出现过渡版本流水：只列正式版条目，
  // 过渡条目保留在数据中作历史，不向正式版用户展示。
  final pool = [
    for (final e in changelogEntries)
      if (e.versionCode <= currentVersionCode && !e.version.contains('beta')) e,
  ]..sort((a, b) => b.versionCode.compareTo(a.versionCode));
  if (pool.isEmpty) return const [];
  if (lastSeenVersionCode <= 0 || lastSeenVersionCode >= currentVersionCode) {
    return [pool.first];
  }
  final newer = [
    for (final e in pool)
      if (e.versionCode > lastSeenVersionCode) e,
  ];
  return newer.isEmpty ? [pool.first] : newer;
}
