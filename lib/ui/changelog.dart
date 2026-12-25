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
    version: '1.5.1.4',
    versionCode: 81,
    items: [
      (
        'iOS 开发者预览版5（测试版，非正式版）：同步安卓新功能并继续苹果原生迁移——多账号、授权码横幅、登录单通道与凭据页直连、下载包系统选择（默认 iOS）、详情版本筛选与统计校准、下载限流与慢启动、镜像扩池保留手动关闭；步进器/分段/操作表等原生控件继续替换。兼容性与基础功能优先，灵动岛仍默认关闭。未真机验证',
        'iOS developer preview 5 (test build, not stable): Android features synced with continued Apple-native migration — multi-account, sign-in code banner, single-channel polling and credential-page direct links, download platform selection (iOS by default), release filters and stats calibration, download rate-limit handling, expanded routes preserving manual off switches; native steppers, segmented controls and action sheets continue replacing custom controls. Compatibility and core features first, Live Activities off by default. Not yet verified on a real device',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4',
    versionCode: 80,
    items: [
      (
        'iOS 开发者预览版4（测试版，非正式版）：兼容优先、经典观感'
            '换库——界面底座迁苹果官方 Cupertino 组件，原生开关/'
            '滑杆/确认弹窗等系统控件逐步替换，旧系统回退经典形态、'
            '不做玻璃仿制；基础功能保持不变，灵动岛仍默认关闭。'
            '未真机验证，请按验收清单实测后反馈',
        'iOS developer preview 4 (test build, not stable): '
            'compatibility-first classic look — UI base moves to '
            'official Cupertino components with native switches, '
            'sliders and confirmation alerts replacing custom ones; '
            'older systems fall back to the classic form. Core '
            'features unchanged, Live Activities remain off by '
            'default. Not yet verified on a real device',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4',
    versionCode: 79,
    items: [
      (
        'iOS 开发者预览版3（测试版，非正式版）：以兼容性与闪退修复'
            '为先——大安装包解析/安装不再整包占内存，语音搜索、'
            '长列表、网页与登录等闪退源逐项修复并加全局错误兜底；'
            '深链、发热/低电量/减透明时玻璃自动降级、横屏形态、'
            '启动首帧与头像缓存优化。灵动岛仍默认关闭。'
            '未真机验证，请按验收清单实测后反馈',
        'iOS developer preview 3 (test build, not stable): '
            'compatibility and crash fixes first — large package '
            'parsing/install no longer loads whole files into '
            'memory, voice search, long lists, web view and '
            'sign-in crash sources fixed with a global error '
            'fallback; deep links, automatic glass downgrade on '
            'heat/low power/reduce transparency, landscape form, '
            'first-frame and avatar cache improvements. Live '
            'Activities remain off by default. Not yet verified '
            'on a real device',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4',
    versionCode: 78,
    items: [
      (
        'iOS 开发者预览版2（测试版，非正式版）：应用内安装与证书安装'
            '原生签名层接通（Apple ID 登录/双重认证、重签、配对直装、'
            '续签），失败明确报错不假成功；灵动岛仍默认关闭。'
            '未真机验证，请按验收清单实测后反馈',
        'iOS developer preview 2 (test build, not stable): native '
            'signing for in-app and certificate installation is now '
            'wired up (Apple ID sign-in, two-factor, re-signing, '
            'pairing install, renewal) with honest error reporting; '
            'Live Activities remain off by default. Not yet verified '
            'on a real device',
      ),
    ],
  ),
  ChangelogEntry(
    version: '1.5.1.4',
    versionCode: 77,
    items: [
      (
        'iOS 开发者预览版1（测试版，非正式版）：按 iOS 机制重构，'
            '只下载和安装 iOS 安装包（.ipa/.tipa），五种侧载安装方式'
            '（应用内/证书/巨魔越狱/容器/分享），安装与续签记录、'
            '到期提醒；灵动岛下载进度默认关闭，可在设置开启或关闭。'
            '应用内与证书重签原生层尚未接通时会明确报错，不假成功',
        'iOS developer preview 1 (test build, not stable): rebuilt '
            'for iOS, downloads and installs only iOS packages '
            '(.ipa/.tipa) with five sideload methods, install and '
            'renewal records and expiry reminders; Live Activities '
            'are off by default and can be enabled in Settings. '
            'Unfinished native signing paths report errors clearly',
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
        '能添加的 GitHub 相关域名全加：gist、docs、api、raw、'
            'codeload、Pages（*.github.io）、github.dev、github.blog 等'
            '几十个域名都可在系统默认打开页选为 GitApps；'
            'raw/codeload 仓库链接直达详情，其余页面在应用内打开。'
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
            '关闭）；安全档只加速公开搜索与下载，登录与 Token '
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
        '本身就是主仓库时不再显示主仓库与其他分支入口，只有核实为别人分支的仓库才显示',
        'The main-repository and other-forks entry is hidden for '
            'repositories that are themselves the main repository and '
            'shown only for verified forks',
      ),
      (
        '全部分支界面补齐图标与信息：顶部仓库头卡显示头像、分支数、默认分支与星标/Fork/下载量，每条分支带图标及默认、受保护、提交标签',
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
        '无 IPA 资产的 zip 更新单独一栏：不在应用库作更新提示，默认收缩列在可更新下方，有 zip 可直接下载保存',
        'ZIP updates without an IPA asset get their own collapsed '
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
            'mirrors on failure or 5 seconds with no data; mirror '
            'latency is measured silently on entry and sorted automatically',
      ),
      (
        '仓库详情页界面优化；点分支直接在仓库界面打开，不再跳浏览器',
        'Repository detail UI refined; branches open directly in the '
            'repository page instead of the browser',
      ),
      (
        '主仓库与其他分支列表显示星标、Fork 与下载量，与主页卡片一致',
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
        '仓库页新增分支、主仓库与其他分支、用到的开源项目查看',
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
/// 上次正式版 versionCode（v1.5.1.3=68）：更新版配置页对比基准，
/// 正式版之后的新功能全部列出，不因看过中间过渡版本而漏项。
const lastFormalVersionCode = 68;
const lastFormalVersion = '1.5.1.3';

/// 与上次正式版对比的汇总分组：(分组名, 条目)，条目与分组名
/// 均为 (中文, English)。只写现在版本相对正式版的最终状态：
/// 被后面版本改掉的中间做法不写、过渡版本号一律不出现。
/// 升版时同步维护：新功能并入对应分组，旧说法被取代就改写
/// 那一条，不要往下堆历史。
const formalComparisonSummary = <((String, String), List<(String, String)>)>[
  (
    ('标签栏', 'Tab bar'),
    [
      (
        '标签栏显示模式新增（默认全关，设置里打开）：仅选中标签'
            '显示文字、仅图标、滚动时收起（把手可点回）、紧凑显示',
        'New tab bar display modes (all off by default, in '
            'Settings): label only on selected, icon-only, '
            'collapse on scroll with a tap handle, and compact',
      ),
    ],
  ),
  (
    ('链接打开', 'Link opening'),
    [
      (
        'GitHub 链接可默认用 GitApps 打开：设置里可去系统默认打开页'
            '把能添加的 GitHub 相关域名都选为 GitApps，之后点链接直接跳进'
            '软件；仓库直达详情，作者/搜索/主题直达对应页，其他'
            '页面在应用内打开',
        'GitHub links can open in GitApps by default: choose GitApps '
            'for every addable GitHub-related domain in system settings, then '
            'GitHub links jump straight into the app; repositories, '
            'authors, search and topics go to matching pages, other '
            'pages open in-app',
      ),
    ],
  ),
  (
    ('引导页', 'Guide'),
    [
      (
        '引导页可关闭：顶栏关闭按钮、「跳过」与系统返回都可'
            '直接关闭进入软件，已改设置保留，同版本不再重弹',
        'The guide can be closed with the top-bar close button, '
            'Skip, or the system Back button; changed settings are '
            'kept and it does not reappear for the same version',
      ),
    ],
  ),
  (
    ('账号与登录', 'Account & sign-in'),
    [
      (
        '申请登录码直接走加速器路线：全部加速档下多条加速线路'
            '并行竞速，谁先真返回登录码谁赢，轮询走胜出的那一条；'
            '加速全失败才直连（含备用解析）兜底，失败如实显示'
            '哪几条通道没通',
        'Sign-in codes go straight through accelerator routes: '
            'routes race in parallel under full acceleration, the '
            'first real code wins and polling reuses that route; '
            'direct access (incl. backup resolution) is only a '
            'fallback and failures name the channels tried',
      ),
    ],
  ),
  (
    ('识别与应用库', 'Recognition & library'),
    [
      (
        'GitApps 自己确定性关联自家仓库，旧的已跳过/待确认'
            '记录自动覆盖，应用库里能看到自身版本与可更新状态',
        'GitApps links itself to its own repository '
            'deterministically, replacing old skipped or pending '
            'records, with its version and update state in the library',
      ),
      (
        '关联候选显示星标、下载量、最新版本号，并与当前已装'
            '版本对比；历史版本含当前版本且下载名称与应用名'
            '相同时可自动关联（开关默认关闭，关时只进待确认）',
        'Association candidates show stars, downloads and the '
            'latest version compared with the installed version; '
            'matching release history plus matching download name '
            'can link automatically (switch off by default)',
      ),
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
  (
    ('翻译', 'Translation'),
    [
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
];

/// 首次安装第 2 页「本版本亮点」：讲这个版本能做什么（最终状态），
/// 与更新版的正式版对比汇总分开维护，互不冒充。
const firstInstallHighlights = <((String, String), List<(String, String)>)>[
  (
    ('下载与网络', 'Downloads & network'),
    [
      (
        '新增 GitHub 加速（默认打开、全局模式，不占 VPN 通道，'
            '只加速本软件，引导页可关闭）：进软件自动测速直连与'
            '各条国内直连线路并自动选线、'
            '失败自动换线；免费免登录的稳定线路默认优先，也含需注册'
            '的服务，优先级可在设置里更改',
        'New GitHub acceleration (on by default in full mode, no VPN '
            'channel, only accelerates this app, can be turned off '
            'in onboarding): routes are tested on entry '
            'and picked automatically, switching on failure; stable '
            'free no-login routes come first, registration-based '
            'services are included, and priority is adjustable',
      ),
      (
        '加速分两档：安全档（默认）只加速公开搜索与下载，登录与 '
            'Token 永远直连；全部加速档连登录一起走加速线路，'
            '开启前会先确认风险',
        'Two acceleration modes: Full is the default and routes '
            'sign-in through acceleration too (can be turned off in '
            'onboarding); Safe accelerates only public search and '
            'downloads with login and token always direct, switchable '
            'in Settings',
      ),
      (
        '下载默认优先官方直连，失败或 5 秒未下到任何数据真切换'
            '镜像源；每次进软件后台静默测镜像延迟并自动排序',
        'Downloads use the official site first and truly switch to '
            'mirrors on failure or 5 seconds with no data; mirror '
            'latency is measured silently on entry and sorted',
      ),
      (
        '无 IPA 资产的 zip 更新单独一栏：不作更新提示，默认收缩'
            '列在可更新下方，有 zip 可直接下载保存',
        'ZIP updates without an IPA asset get their own collapsed '
            'section, do not count as update prompts, and can be '
            'downloaded directly',
      ),
    ],
  ),
  (
    ('识别与应用库', 'Recognition & library'),
    [
      (
        '识别率提高：包名、软件名与清单信息本地加权判定，后端没'
            '认出时自动用完整搜索引擎多路召回；待确认应用同样可以'
            '搜索仓库关联，点选即关联',
        'Better recognition: package, label and manifest hints are '
            'weighted locally, with full search-engine recall when '
            'the backend finds nothing; pending apps can also search '
            'associations and link with one tap',
      ),
      (
        '安装完成自动识别：装好后详情页变为已安装并自动关联收录'
            '到应用库，待确认安装包自动删除，同版本重装也能确认',
        'Install completion is detected automatically: the detail '
            'page switches to installed, the app is linked into the '
            'library and the pending package is removed',
      ),
      (
        '设置新增关闭所有更新提示开关：开启后只在应用库里显示'
            '可更新，顶栏、角标与关于页不再提示',
        'New setting to hide all update hints: updatable apps show '
            'only inside the library',
      ),
    ],
  ),
  (
    ('翻译与语言', 'Translation & language'),
    [
      (
        '翻译更快：会话缓存、预加载与自动换源；顶栏新增翻译按钮'
            '（默认关），详情、标签与网页翻译已译时可一键恢复原文',
        'Faster translation with session cache, preload and '
            'auto source switching; a top-bar translate button '
            '(off by default) and one-tap show-original everywhere',
      ),
      (
        '网页翻译修复并优化：译成设置语言、动态内容续译；'
            'GitHub 常用页面预下载，慢网打开只需加载内容',
        'Web page translation fixed: translates into the set '
            'language and keeps up with dynamic content; common '
            'GitHub pages are pre-downloaded for slow networks',
      ),
      (
        '浏览器底部翻译按钮改为刷新翻译：未开启点按直接翻译本页，'
            '已开启点按补译新界面与失败段落；界面变化后自动唤醒'
            '补译，恢复原文在菜单里',
        'The browser bottom translate button now refreshes '
            'translation: tap to translate, tap again to catch up '
            'with new content and failed passages; page changes '
            'wake translation automatically, show-original is in '
            'the menu',
      ),
    ],
  ),
  (
    ('界面与玻璃', 'Interface & glass'),
    [
      (
        '液态玻璃新增全局档：每个可点击的东西、卡片、列表行、'
            '搜索词条、输入框、二级菜单行全部玻璃，就是这么夸张；'
            '小列表用玻璃胶囊按住滑动选择，档位在设置里小列表选',
        'New global liquid-glass tier: every tappable element, '
            'card, list row, search chip, input and menu row becomes '
            'glass; small lists are glass capsules you slide to select',
      ),
      (
        '新增纯黑模式；二级菜单砍掉背景只用分割线；独立搜索按钮'
            '液态玻璃并可选左右位置；详情页板块与关于页更简洁',
        'Pure black mode; secondary menus use divider lines only; '
            'the standalone search button is glass and can sit left '
            'or right; detail and About pages are cleaner',
      ),
    ],
  ),
  (
    ('仓库与账号', 'Repositories & account'),
    [
      (
        '仓库页可看分支、用到的开源项目；本身是别人的分支时才'
            '显示主仓库与其他分支，点分支直接在仓库界面打开，'
            '列表带星标、Fork 与下载量',
        'Repository pages show branches and open source used; the '
            'main-repository entry appears only for forks, branches '
            'open in the repository page, and lists show stars, '
            'forks and downloads',
      ),
      (
        '登录后弹窗两页：手动给 GitApps 点星标、收藏一键加入'
            '星标；主页搜索与搜索页统一，结果少于 50 个自动模糊搜索',
        'Two-page sign-in prompt to star GitApps manually and star '
            'favorites at once; home search is unified with the '
            'search page and fuzzy search auto-enables under 50 results',
      ),
      (
        'GitHub 链接可默认用 GitApps 打开：设置里把能添加的域名都选为 GitApps '
            '默认打开方式后，点仓库链接直接进详情，作者/搜索/主题'
            '直达对应页，其他 GitHub 页面在应用内打开',
        'GitHub links can open in GitApps by default: after choosing '
            'GitApps for every addable domain in settings, repository links '
            'open details directly and other GitHub pages stay in-app',
      ),
      (
        '赞助与赞助名单单独成页并按金额排序；修复识别报错、'
            '酷安在 App 内打开被拦截等问题',
        'Sponsorship and the amount-sorted sponsor list get their '
            'own page; recognition errors and the Coolapk '
            'open-in-app block are fixed',
      ),
    ],
  ),
];

List<ChangelogEntry> changelogFor({
  required int lastSeenVersionCode,
  required int currentVersionCode,
}) {
  final pool = [
    for (final e in changelogEntries)
      if (e.versionCode <= currentVersionCode) e,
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
