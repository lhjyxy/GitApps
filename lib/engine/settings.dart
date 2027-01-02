// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps 设置模型（持久化 JSON，全部做实、即时生效、无假开关）。
///
/// 个性化映射（预览版2 九项 → UI2 真参数，逐项核过）：
/// - 标签栏高度：应用层标签栏固定高度 → 砍（不留假滑杆）
/// - 标签栏上滑收起：Dock 无 collapse 参数 → 砍
/// - 配色算法四档：ColorStyle vivid/tinted/soft/monochrome → 真映射保留
/// - 动画速度：库无全局 durationScale → 改为「减动画」开关真拦截
///   （MediaQuery.disableAnimations，见 notes-round2 更正）
/// - 启动默认页：保留（Dock 选中下标）
/// - 发现默认分类：保留
/// - 自动检查更新 / 下载完成自动安装：保留
/// - 恢复个性化默认：保留
/// 另加：目标架构（自动更新挑包）、液态玻璃档位（显式传 standard，
/// 无 scope 缺省 ultra 是坑，必须显式）、种子色、大字号封顶、触感开关。
library;

import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'accelerator.dart';
import 'l10n.dart';

import 'mirrors.dart';
import 'models.dart' show safeBool, safeDouble, safeInt, safeStr;
import 'tiers.dart';
import 'translate.dart'
    show
        allTranslateEngines,
        defaultTranslateEngineOrder,
        isLegacyDefaultTranslateOrder,
        translateTargetOptions;
import 'update_logic.dart';

/// 刷项目板块全集（1.8.0.21 拆分）：原 chart 数据板块
/// 内部 7 路拆为 activity/downloads/languages/
/// contributors/health（+notes 独立），补 reason/author/
/// assets/watchers，共 15 块可添加（相关推荐迷你行与
/// 翻页手势冲突，首批不做）。默认序前段与旧卡面视觉
/// 一致（标签、关键数字、原数据板块展开、详细格），
/// 新增块排在后面且默认关，老用户视觉不变。
const allSwipeBlockIds = [
  'topics',
  'stats',
  'activity',
  'downloads',
  'languages',
  'contributors',
  'health',
  'detail',
  'notes',
  'reason',
  'author',
  'assets',
  'watchers',
  'webstats',
  'community',
];
const defaultSwipeBlockOrder = allSwipeBlockIds;

/// 原 chart 展开的默认开子块（旧视觉：曲线+各版本下载+
/// 语言+贡献者+完整度同在数据板块内）。
const swipeChartExpandedBlocks = [
  'activity',
  'downloads',
  'languages',
  'contributors',
  'health',
];

/// 默认启用集：原四板块展开，新增块默认关。
const defaultSwipeShownBlocks = {
  'topics',
  'stats',
  'activity',
  'downloads',
  'languages',
  'contributors',
  'health',
  'detail',
};
const legacyDefaultSwipeBlockOrder = ['stats', 'chart', 'detail', 'topics'];
const legacySwipeBlockOrderV20 = ['topics', 'stats', 'chart', 'detail'];

List<String> normalizeSwipeBlockOrder(List<String>? order) {
  if (order == null || order.isEmpty) return List.of(defaultSwipeBlockOrder);
  bool sameAs(List<String> a) =>
      order.length == a.length &&
      List.generate(a.length, (i) => order[i] == a[i]).every((e) => e);
  // 旧默认序（1.8.0.19 前 / 1.8.0.20）迁移到新默认序保视觉。
  if (sameAs(legacyDefaultSwipeBlockOrder) ||
      sameAs(legacySwipeBlockOrderV20)) {
    return List.of(defaultSwipeBlockOrder);
  }
  // 自定义序：chart 原地展开为 5 子块，其余原样，缺项补尾。
  final expanded = <String>[];
  for (final id in order) {
    if (id == 'chart') {
      expanded.addAll(swipeChartExpandedBlocks);
    } else if (allSwipeBlockIds.contains(id)) {
      expanded.add(id);
    }
  }
  final valid = [
    ...{...expanded},
    ...defaultSwipeBlockOrder.where((c) => !expanded.contains(c)),
  ];
  return valid;
}

/// 旧 bool 显隐迁移到 shown set：chart 开且模式 notes 时
/// 只开 notes（旧视觉整块换公告），curve 时展开 5 子块；
/// 新增块默认关。旧字段保留落盘供降级读取，不丢。
Set<String> migrateSwipeShownBlocks({
  required bool stats,
  required bool chart,
  required bool detail,
  required bool topics,
  required String chartMode,
}) => {
  if (topics) 'topics',
  if (stats) 'stats',
  if (chart && chartMode == 'notes') 'notes',
  if (chart && chartMode != 'notes') ...swipeChartExpandedBlocks,
  if (detail) 'detail',
};

/// 设置存档 schema 版本：toJson 落盘，fromJson 读入后原样
/// 回写（更高版本存档降级打开再保存不丢版本标记）。
const settingsSchemaVersion = 1;

/// 已删除设置键：未知键保留回写时排除，删掉的功能不因
/// 旧存档键残留而复活（签名直通开关、处理器分档）。
const removedSettingsKeys = <String>{
  'signatureUnverifiedAllowFirstInstall',
  'perfTierOverride',
  // 全屏背景已删除（用户定版）：旧存档背景键忽略不回写。
  'backgroundPath',
  'backgroundKind',
  'backgroundBlur',
  'backgroundDim',
  'backgroundEnabled',
  // Windows 无标签栏/再按返回桌面：旧存档键忽略不回写。
  'doubleBackToHome',
  'tabBarAnimation',
};

/// recoAssetHints 上限（LRU）：插入序即最近使用序，超限
/// 丢最旧。旧实现无上限，长期刷项目提示表无限膨胀进
/// settings.json 拖慢每次落盘。
const recoAssetHintsCap = 300;

Map<String, String> capRecoAssetHints(Map<String, String>? hints) {
  if (hints == null || hints.isEmpty) return {};
  final entries = hints.entries.toList();
  final kept = entries.length > recoAssetHintsCap
      ? entries.sublist(entries.length - recoAssetHintsCap)
      : entries;
  return {for (final e in kept) e.key: e.value};
}

class AppSettings {
  AppSettings({
    this.themeMode = 'system', // system / light / dark / pureBlack（纯黑）
    this.seedColor = 0xFF0A84FF,
    this.colorStyle = 'vivid', // vivid / tinted / soft / monochrome
    int? glass, // 玻璃四档：0 关闭(真关) / 1 轻盈(默认,仅悬浮层) / 2 浓郁(+独立控件) / 3 全局实验(+卡片面,护栏)
    this.glassSchema = 2, // 玻璃语义版本：旧存档缺失=1(旧语义),读入按 0/1/2/3 同序迁移到新语义并写 2
    this.reduceMotion = false,
    this.pageTransition = 'slide', // slide滑入(默认)/fade淡入
    this.maxTextScale = 1.5,
    this.haptics = true,
    this.hapticIntensity = 2, // 振动强度 1轻/2中/3强
    this.hapticsExplicit = false, // 用户显式开关过（转子马达默认关靠它区分）
    this.motionFlipCounter = true,
    this.motionJellyDone = true,
    this.motionPressBounce = true,
    this.motionLikeBounce = true,
    this.motionDockTiming = true,
    this.motionSkeletonFade = true,
    this.motionSwipeThreshold = true,
    this.motionLongPressConfirm = false, // 危险长按确认默认关（1.8.0.19 新装）；老用户存量尊重
    this.motionGlassWave = false,
    this.motionRadarLoading = false,
    this.motionInkIndicator = false,
    this.motionJellyRefresh = false,
    this.motionEmptyGuide = false,
    this.motionGravityLevel = 0, // 0关/1轻/2强，默认关
    this.motionLoadingStyle = 0, // 0默认/1流光圆环/2弹跳三点，默认关
    this.separateSearchButton = false, // 搜索独立圆形按钮在 Dock 旁
    this.separateSearchSide = 'right', // 独立搜索按钮位置 left/right，默认右
    this.defaultTab = 0, // 0发现 1搜索 2已装 3收藏 4设置
    this.defaultCategory = 0, // 0推荐 1趋势 2最新 3最受欢迎
    this.targetArch = TargetArch.auto, // 架构自动挡默认：按电脑实际架构选包，手动可覆盖
    DownloadPlatform? downloadPlatform, // Windows 版默认挑 Windows 包，安卓默认 Android
    this.appRecognition = true, // 应用识别单开关默认开（用户定版：应用库识别+本地库合并，新装/升级/引导跳过均开）
    this.autoRecognize = true, // 镜像字段（旧备份兼容），与 appRecognition 同步
    this.autoRecognizeConsent = false, // 外发已装清单首次同意标记，未同意只跑本地离线识别
    this.localRecognitionDb = true, // 镜像字段（旧备份兼容），与 appRecognition 同步
    this.localDbBannerDismissed = false, // 本地库横幅不再提示标记
    this.skipSystemApps = true, // 不检测系统软件默认开（用户定版，设置可关）
    this.versionNameAutoAssociate =
        true, // 版本+下载名称双相同自动关联，默认开（用户 2026-12-30 定版）
    this.versionNameAutoDefaultApplied = true, // 默认开一次性迁移标记
    this.autoCheckUpdates = true,
    this.allowPrereleaseUpdates = false, // 预发布更新默认不推送（宁漏不误升旧版），设置可开
    Map<String, String>? ignoredUpdateTags,
    Map<String, String>? repoTagRegex,
    Map<String, bool>? repoForcePrerelease,
    this.parallelDownloads = 3,
    this.hideUpdateHints = false, // 关闭所有更新提示（只在应用库显示可更新），默认关
    this.autoInstall = true,
    this.installMethod = 'auto', // auto/system/root/shizuku/dhizuku/thirdParty
    List<String>? installPriority,
    this.thirdPartyInstallerPackage = '',
    this.thirdPartyInstallerLabel = '',
    this.thirdPartyInstallerActivity = '',
    this._mirrorEnabled = true, // 下载镜像默认打开（lhj 2026-12-25 定版，设置/引导页可关；关=真直连）
    this.mirrorDefaultApplied = true, // 镜像默认开一次性迁移标记，防关后被顶回
    this.threadsDefaultApplied = true, // 旧默认 32 线程一次性迁移标记
    this.threadsDefault16Applied = true, // 默认改 16 一次性迁移标记
    this.mirrorId = '',
    this.mirrorName = '',
    this.mirrorTemplate = '',
    List<String>? mirrorOrder,
    List<String>? mirrorDisabled,
    List<String>? mirrorUserDisabled,
    List<CustomMirror>? customMirrors,
    this.frameDiagnostics = false, // 帧率诊断开关，默认关（关时零采集）
    this.showSearchTab = false, // 搜索标签默认关（lhj 定版），首页搜索框承担搜索入口
    this.showHomeSearchBox = true, // 首页上方搜索框，默认开可关
    this.hideInstalledHome = false, // 首页隐藏已安装应用，默认关（lhj 2026-12-25）
    this.hideInstalledSearch = false, // 搜索页隐藏已安装应用，默认关，与首页单独开关
    this.searchSort = 'relevance', // 搜索排序记忆（Issue #5）：记住上次选择
    this.showLibraryTab = true, // 应用库标签默认开（lhj 定版）
    this.showFavoritesTab = true, // 收藏标签默认开（lhj 定版）
    this.showAboutTab = false, // 关于标签默认关（lhj 定版，设置主页可进）
    this.showSwipeTab = false, // 刷项目标签默认关（用户定版，老用户默认关）
    this.tabDefaultsV2Applied = true, // 标签栏定版默认一次性迁移标记；旧存档缺字段时迁移一次
    this.mirrorAutoSwitch = true, // 镜像失败自动切换，默认开
    this.accelEnabled = true, // GitHub 加速总开关，默认开（lhj v1.5.1.1 定版，引导页可关）
    this.accelMode = accelModeSafe, // 默认安全档：全部加速须用户显式确认风险后才开（审计 P0）
    this.accelFullAck = false, // 未确认：构造/缺字段绝不替用户确认全部加速风险
    this.accelDefaultApplied = true, // v1.5.1.1 默认开+全局一次性迁移标记，防重复强制
    this.accelPoolV2Applied = true, // 旧扩池迁移标记（清关闭名单口径，已被 V3 取代，保留兼容）
    this.accelPoolV3Applied = true, // 扩池保留用户关闭名单迁移标记（找茬 P1-5）
    this.accelPoolV4Applied = true, // beta33 镜像扩容+死线降级迁移标记
    this.accelPoolV5Applied = true, // beta34 观察池默认开启迁移标记
    this.mirrorPool150Applied = true, // 150镜像默认开启迁移标记
    this.accelReopenNoticeShown =
        true, // beta9 迁移重开线路一次性明示已看标记（找茬 P1-4）；全新安装默认已看不打扰，旧存档缺字段待明示
    this.accelCustomTemplate = '', // 自填加速地址模板（https）
    this.accelManualRouteId = '', // 手动指定线路，空=自动选线
    List<String>? accelRouteOrder,
    List<String>? accelRouteDisabled,
    List<String>? accelRouteUserDisabled,
    this.accelServiceAddresses = const {},
    this.searchMirrorAuto = true, // 搜索无结果/联网失败自动切镜像，默认开
    this.privateDnsGuideShown = true, // 私人 DNS 引导卡片默认展示，可关闭
    this.loadFailureWaitSeconds = 5, // 加载瞬时失败先重试，至少等这么久再报失败
    this.githubFeaturesEnabled =
        true, // GitHub 功能增强总开关（P1 只读子页面/统计可点），默认开；关=恢复旧详情页
    this.loginCodePrefill = true, // 授权页预填 user_code，默认开
    this.loginQrCode = true, // 登录半屏显示跨设备授权二维码，默认开
    this.loginPatImport = true, // 令牌粘贴导入入口，默认开
    int? preloadTier, // 预加载六档 0关闭/1省流/2均衡(默认)/3极速/4超速/5全速
    bool? preloadEnabled, // 旧开关(兼容构造/旧备份):与 preloadPages 一起迁移
    int? preloadPages,
    this.downloadThreads = 16, // 下载连接数 1~128，默认 16（lhj 定版，上限 128）
    this.backgroundAutoUpdate = false, // 后台自动下载安装，默认关
    this.updateNotifications = false, // 后台更新通知，默认关，设置手动开才请求通知权限
    this.useBuiltInBrowser = true, // 内置浏览器默认开，关则跳系统浏览器
    this.translationSearch = true, // 翻译搜索（自动翻译分项，默认开）
    this.browserTranslate = true, // 浏览器网页自动翻译（默认开，菜单可关）
    this.twoColumnLayout = true, // 并排显示一行两个（默认开，设置可关）
    bool? onlyAndroidApk, // 仅显示有安卓 APK（安卓默认开；Windows 默认关，否则发现页全被过滤）
    this.searchThesaurus = true, // 词库近义词扩展（默认开）
    this.searchMultilingual = true, // 多语种扩展搜索（默认开）
    this.searchFuzzy = true, // 模糊/纠错变体召回（默认开）
    this.personalizedRecommend = true,
    this.fullReleaseNotesInReco = false, // 更新公告完全显示，默认省略
    this.swipeChartMode = 'curve',
    bool? swipeShowStats,
    bool? swipeShowChart,
    bool? swipeShowDetail,
    bool? swipeShowTopics,
    List<String>? swipeShownBlocks,
    List<String>? swipeBlockOrder, // 刷项目板块顺序（15 块全序）
    this.sidebarExpanded = true, // Windows 固定侧边栏展开态
    this.showFloatingTopButtons = false, // 横屏悬浮个性化/翻译按钮显示，默认关（用户定版），设置可开
    this.floatingTopButtonsDefaultOffApplied =
        true, // 默认关一次性迁移标记，防旧存档 true 继续显示、手动开后不顶回
    this.recommendV2Enabled = true, // 推荐算法 v2.2 默认开；关走旧排序且停记录保留画像数据
    this.recoActionSide = 'right', // 推荐页侧边操作栏 left/right（左右撇子），个性化数据页可切换
    this.landscapeDockSide = 'left', // 侧边栏位置 left/right，默认左边（用户定版），设置可调节
    this.sidebarLeftDefaultApplied = true, // 侧栏默认左一次性迁移标记
    this.landscapeDockMode = 'side', // 横屏标签栏形态 side侧边栏/bottom底部悬浮（测试）
    this.dockStyle = 'floating', // 底栏/侧边栏 floating悬浮(默认)/flush贴边，设置可选
    Map<String, Object?>? recommendProfileV2,
    Map<String, Object?>? recoRepoCache,
    Map<String, String>? recoAssetHints,
    this.gridColumns = 0,
    this.lockPortrait = false,
    this.hideTabBarOnScroll = false, // 上滑隐藏标签栏默认关，设置可开；老用户已存值保留
    List<String>? installRecords,
    List<String>? uninstallRecords,
    this.installRecordLimit = 100,
    this.installRecordDays = 90, // 上滑隐藏标签栏默认关，设置可开 // 默认锁定竖屏，设置可关闭横屏优化 // 0自动(手机2/平板4) 1-4手动 // 个性化推荐默认开，设置外观与个性化可关
    Map<String, double>? recommendTopicWeights,
    List<String>? recommendSeen,
    this.twoColumnDefaultApplied = true, // 并排默认开一次性迁移标记
    this.hideBuiltinCommonApps = true, // 内置大陆常见软件名单隐藏（默认开，可关恢复）
    List<String>? hiddenPackages,
    this.autoTranslate = true, // 自动翻译总开关（默认开）
    this.autoTranslateCards = true, // 列表卡片简介自动翻译
    this.autoTranslateDetail = true, // 详情简介自动翻译
    this.autoTranslateNotes = true, // 更新内容自动翻译
    this.autoTranslateTopics = true, // 主题标签翻译默认开（用户定版，含相关推荐界面）
    this.pretranslateEnabled = true, // 预翻译默认开，范围随预加载档位
    this.cacheLimitMb = 500, // 自动清缓存上限 MB，0=关闭，默认500
    this.downloadLocation = 'public', // 下载保存位置 public下载文件夹内软件自己的 Downloads/GitApps(默认,MediaStore 写入不申请外部存储权限)/local应用本地/custom自定义文件夹
    this.downloadLocationSchema = 1, // 1=默认已切 Downloads/GitApps，旧存档 local 一次迁移
    this.downloadCustomTreeUri = '', // 自定义文件夹 SAF tree Uri（持久授权）
    this.downloadCustomLabel = '', // 自定义文件夹显示名
    this.deletePackageAfterInstall = true, // 安装完成后删除安装包，默认开，数据管理可关；分享临时包同此选项
    this.tabBarTranslate = true, // 卡片简介翻译：默认开（1.8.0.19）；老用户存量值尊重，手动关保留
    List<String>? translateEngineOrder,
    List<String>? translateEngineDisabled,
    this.language = 'system', // system + uiLanguageSettingValues 全部语种
    this.translateTarget =
        'auto', // auto=跟随母语/系统；zh-CN/en/ja/… 见 translateTargetOptions
    this.aiTranslateEnabled = false, // 自定义AI翻译默认关，需密钥（Issue #9）
    this.aiBaseUrl = '',
    this.aiModel = '',
    this.onboardingDone = false, // 启动引导5页完成标记
    this.iconFrameMode = 1, // 图标框 0关闭 1默认 2极其明显
    this.iconFrameColor = 0, // 0跟随主题，其余 ARGB
    List<String>? pickOrder,
    Map<String, Object?>? unknownKeys,
    this.schemaVersion = settingsSchemaVersion,
  }) : glass = glass ?? (Platform.isWindows ? 0 : 1),
       downloadPlatform =
           downloadPlatform ??
           (Platform.isWindows
               ? DownloadPlatform.windows
               : DownloadPlatform.android),
       onlyAndroidApk = onlyAndroidApk ?? !Platform.isWindows,
       unknownKeys = {...?unknownKeys},
       // shown set 为唯一状态源：新存档直读；旧存档只有
       // 四个 bool+模式时迁移展开，新增块默认关。
       _swipeShownBlocks = swipeShownBlocks != null
           ? {...swipeShownBlocks.where(allSwipeBlockIds.contains)}
           : migrateSwipeShownBlocks(
               stats: swipeShowStats ?? true,
               chart: swipeShowChart ?? true,
               detail: swipeShowDetail ?? true,
               topics: swipeShowTopics ?? true,
               chartMode: swipeChartMode,
             ),
       swipeBlockOrder = normalizeSwipeBlockOrder(swipeBlockOrder),
       recommendProfileV2 = {...?recommendProfileV2},
       recoRepoCache = {...?recoRepoCache},
       recoAssetHints = capRecoAssetHints(recoAssetHints),
       ignoredUpdateTags = {...?ignoredUpdateTags},
       repoTagRegex = {...?repoTagRegex},
       repoForcePrerelease = {...?repoForcePrerelease},
       recommendTopicWeights = {...?recommendTopicWeights},
       recommendSeen = [
         ...{...?recommendSeen},
       ],
       installRecords = [...?installRecords],
       uninstallRecords = [...?uninstallRecords],
       hiddenPackages = [
         ...{...?hiddenPackages},
       ],
       preloadTier =
           (preloadTier ??
                   (preloadEnabled == null && preloadPages == null
                       ? preloadTierBalanced
                       : migratePreloadTier(
                           enabled: preloadEnabled ?? true,
                           pages: preloadPages ?? 1,
                         )))
               .clamp(0, 5),
       mirrorOrder = _normalizeMirrorOrder(mirrorOrder, mirrorId),
       customMirrors = customMirrors ?? const [],
       _mirrorDisabled = mirrorDisabled == null
           ? List.of(defaultMirrorDisabled)
           : [
               ...{...mirrorDisabled.where(defaultMirrorOrder.contains)},
             ],
       installPriority = (installPriority == null || installPriority.isEmpty)
           ? List.of(defaultInstallPriority)
           : [
               ...{...installPriority.where(defaultInstallPriority.contains)},
               ...defaultInstallPriority.where(
                 (c) => !installPriority.contains(c),
               ),
             ],
       // 旧默认顺序（含已失效有道/微软）视为未手动调过，
       // 迁到新默认链；手动排过的顺序原样保留（含死线，
       // 用户显式排了才尝试），只补齐默认链缺项。
       translateEngineOrder =
           (translateEngineOrder == null ||
               translateEngineOrder.isEmpty ||
               isLegacyDefaultTranslateOrder(translateEngineOrder))
           ? List.of(defaultTranslateEngineOrder)
           : [
               ...{...translateEngineOrder.where(allTranslateEngines.contains)},
               ...defaultTranslateEngineOrder.where(
                 (c) => !translateEngineOrder.contains(c),
               ),
             ],
       translateEngineDisabled = [
         ...{
           ...(translateEngineDisabled ?? const <String>[]).where(
             allTranslateEngines.contains,
           ),
         },
       ],
       pickOrder = (pickOrder == null || pickOrder.isEmpty)
           ? List.of(defaultPickOrder)
           : [
               ...{...pickOrder.where(pickCriteria.containsKey)},
               ...defaultPickOrder.where((c) => !pickOrder.contains(c)),
             ],
       accelRouteOrder = _normalizeAccelOrder(accelRouteOrder),
       _accelRouteDisabled = accelRouteDisabled == null
           ? List.of(defaultAccelRouteDisabled)
           : [
               ...{...accelRouteDisabled},
             ],
       _mirrorUserDisabled = [
         ...{
           ...(mirrorUserDisabled ?? const <String>[]).where(
             defaultMirrorOrder.contains,
           ),
         },
       ],
       _accelRouteUserDisabled = [
         ...{...(accelRouteUserDisabled ?? const <String>[])},
       ];

  String themeMode;
  int seedColor;
  String colorStyle;
  int glass;
  int glassSchema;
  bool reduceMotion;
  String pageTransition;
  double maxTextScale;
  bool haptics;
  int hapticIntensity;
  bool hapticsExplicit;
  bool motionFlipCounter;
  bool motionJellyDone;
  bool motionPressBounce;
  bool motionLikeBounce;
  bool motionDockTiming;
  bool motionSkeletonFade;
  bool motionSwipeThreshold;
  bool motionLongPressConfirm;
  bool motionGlassWave;
  bool motionRadarLoading;
  bool motionInkIndicator;
  bool motionJellyRefresh;
  bool motionEmptyGuide;
  int motionGravityLevel;
  int motionLoadingStyle;
  bool separateSearchButton;
  String separateSearchSide; // left / right
  int defaultTab;
  int defaultCategory;
  TargetArch targetArch;

  /// 实际挑包架构：自动挡按本机进程架构解析，手动档原样。
  TargetArch get effectiveTargetArch =>
      targetArch.resolve(Abi.current().toString());
  DownloadPlatform downloadPlatform; // 下载包系统，默认 Android
  /// 应用识别单开关（唯一状态源）：开=本地识别库离线
  /// 匹配 + 应用库识别一起；外发逐包查询另需
  /// [autoRecognizeConsent] 同意，未同意不外发。
  bool appRecognition;
  bool autoRecognize; // 镜像，勿直接读作门控
  bool autoRecognizeConsent; // 已同意把已装清单发后端自动识别
  bool localRecognitionDb; // 镜像，勿直接读作门控
  bool localDbBannerDismissed; // 横幅关闭后不再打扰
  bool skipSystemApps; // 不检测系统软件，默认开
  bool versionNameAutoAssociate; // 历史/最新版本与已装相同且下载详情名称相同时自动关联，默认开
  bool versionNameAutoDefaultApplied;
  bool autoCheckUpdates;
  bool allowPrereleaseUpdates; // 预发布版也推送更新，默认关
  Map<String, String> ignoredUpdateTags; // 包名->忽略的 tag，该版不再提示
  Map<String, String> repoTagRegex; // 包名->tag/名称正则，只认匹配的发布分支
  Map<String, bool> repoForcePrerelease; // 包名->强制只走预发布通道
  int parallelDownloads; // 同时下载应用数 1~5，默认 3
  bool hideUpdateHints;
  bool autoInstall;

  /// 首装无法验证签名（指纹读不到/无 digest 无锚点）时
  String
  installMethod; // 安装方式：auto 自动（按优先级）/system/root/shizuku/dhizuku/thirdParty
  List<String> installPriority; // 自动安装优先级，默认 Root→Shizuku→Dhizuku→系统→第三方
  String thirdPartyInstallerPackage;
  String thirdPartyInstallerLabel;
  String thirdPartyInstallerActivity; // 第三方安装器组件名（多 Activity 时锁定）
  bool _mirrorEnabled;

  /// 镜像总开关：关=真直连。切换时同步到加速选线层，
  /// 内置镜像/CDN 线路立即退出加速候选（下载自动模式
  /// 本就受此开关约束），不借加速漏用镜像。构造默认
  /// 不触发同步（恢复个性化默认等临时构造不得顶掉
  /// 用户当前总开关），存档载入由 fromJson 同步。
  bool get mirrorEnabled => _mirrorEnabled;
  set mirrorEnabled(bool v) {
    _mirrorEnabled = v;
    Accelerator.instance.setMirrorMasterEnabled(v);
  }

  bool mirrorDefaultApplied;
  bool threadsDefaultApplied;
  bool threadsDefault16Applied;
  String mirrorId;
  String mirrorName;
  String mirrorTemplate;
  List<String> mirrorOrder; // 镜像优先级（下载+搜索共用，点按上移）
  List<CustomMirror> customMirrors; // 用户导入/自定义线路（初始14条与内置池保留）
  List<String> _mirrorDisabled;
  List<String> _mirrorUserDisabled;

  /// 已关闭的镜像 id（下载+搜索镜像池共用）。赋值即
  /// 手动启停：新关的自动记入 [mirrorUserDisabled]、
  /// 新开的自动移除，任何调用方漏记都不会被更新/迁移
  /// 重开用户关掉的线路（P1-5）。
  List<String> get mirrorDisabled => _mirrorDisabled;
  set mirrorDisabled(List<String> v) {
    final next = [
      ...{...v},
    ];
    final added = next.where((id) => !_mirrorDisabled.contains(id)).toList();
    final removed = _mirrorDisabled.where((id) => !next.contains(id)).toSet();
    _mirrorDisabled = next;
    _mirrorUserDisabled = [
      ...{
        ..._mirrorUserDisabled.where((id) => !removed.contains(id)),
        ...added,
      },
    ];
  }

  /// 用户手动关闭的镜像 id（迁移永不重开，P1-5）。
  List<String> get mirrorUserDisabled => _mirrorUserDisabled;
  set mirrorUserDisabled(List<String> v) => _mirrorUserDisabled = [
    ...{...v},
  ];
  bool frameDiagnostics;
  bool showSearchTab;
  bool showHomeSearchBox;
  bool hideInstalledHome;
  bool hideInstalledSearch;
  String searchSort;
  bool showLibraryTab;
  bool showFavoritesTab;
  bool showAboutTab;
  bool showSwipeTab;
  bool tabDefaultsV2Applied;
  bool mirrorAutoSwitch;
  bool accelEnabled;
  String accelMode;
  bool accelFullAck;
  bool accelDefaultApplied;
  bool accelPoolV2Applied;
  bool accelPoolV3Applied;
  bool accelPoolV4Applied;
  bool accelPoolV5Applied;
  bool mirrorPool150Applied;
  bool accelReopenNoticeShown; // 迁移重开线路明示已看（一次性，P1-4）
  String accelCustomTemplate;
  String accelManualRouteId;
  List<String> accelRouteOrder; // 加速优先级，默认免注册稳定组在前
  List<String> _accelRouteDisabled;
  List<String> _accelRouteUserDisabled;

  /// 加速线路单独关闭名单。赋值即手动启停：新关的自动
  /// 记入 [accelRouteUserDisabled]、新开的自动移除，
  /// 与镜像池同口径，迁移永不重开（P1-5）。
  List<String> get accelRouteDisabled => _accelRouteDisabled;
  set accelRouteDisabled(List<String> v) {
    final next = [
      ...{...v},
    ];
    final added = next
        .where((id) => !_accelRouteDisabled.contains(id))
        .toList();
    final removed = _accelRouteDisabled
        .where((id) => !next.contains(id))
        .toSet();
    _accelRouteDisabled = next;
    _accelRouteUserDisabled = [
      ...{
        ..._accelRouteUserDisabled.where((id) => !removed.contains(id)),
        ...added,
      },
    ];
  }

  /// 用户手动关闭的加速线路 id（迁移永不重开，P1-5）。
  List<String> get accelRouteUserDisabled => _accelRouteUserDisabled;
  set accelRouteUserDisabled(List<String> v) => _accelRouteUserDisabled = [
    ...{...v},
  ];
  Map<String, String> accelServiceAddresses; // 需注册自建服务地址
  bool searchMirrorAuto;
  bool privateDnsGuideShown;
  int loadFailureWaitSeconds; // 0~30 秒，默认 5；0=失败立即显示

  /// GitHub 功能增强总开关（P1）：开=详情统计格子可点进
  /// 星标者/Issues/安全公告/README 等只读子页面，探索区
  /// 多三行；关=统计恢复不可点、探索区恢复原三行，等于
  /// 回到旧版本行为（回滚保险，关掉不删任何数据）。
  bool githubFeaturesEnabled;
  bool loginCodePrefill;
  bool loginQrCode;
  bool loginPatImport;

  /// 预加载六档（tiers.dart）：0关闭/1省流/2均衡默认/3极速/4超速/5全速。
  int preloadTier;

  /// 旧口径兼容读：开关=档位非关闭。写入走档位（开→均衡、
  /// 关→关闭），仅供旧调用点/旧备份迁移过渡，新代码读档位。
  bool get preloadEnabled => preloadTier != preloadTierOff;
  set preloadEnabled(bool v) =>
      preloadTier = v ? preloadTierBalanced : preloadTierOff;

  /// 旧口径兼容读：页数由档位派生（极速 3，其余 1）。
  int get preloadPages => legacyPreloadOf(preloadTier).pages;
  set preloadPages(int v) =>
      preloadTier = migratePreloadTier(enabled: preloadEnabled, pages: v);
  int downloadThreads;
  bool backgroundAutoUpdate;
  bool updateNotifications;
  bool useBuiltInBrowser;
  bool translationSearch;
  bool browserTranslate;
  bool twoColumnLayout;
  bool onlyAndroidApk;
  bool searchThesaurus;
  bool searchMultilingual;
  bool searchFuzzy;
  bool personalizedRecommend;
  bool fullReleaseNotesInReco;
  String swipeChartMode;
  Set<String> _swipeShownBlocks;

  /// 已启用板块集合（唯一状态源，仪表盘编辑增删只走这里）。
  Set<String> get swipeShownBlocks => _swipeShownBlocks;
  set swipeShownBlocks(Set<String> v) =>
      _swipeShownBlocks = {...v.where(allSwipeBlockIds.contains)};

  // 旧四个 bool 保留为镜像访问器：落盘双写供旧版降级
  // 读取，读写都映射到 shown set，不再有第二状态源。
  bool get swipeShowStats => _swipeShownBlocks.contains('stats');
  set swipeShowStats(bool v) =>
      v ? _swipeShownBlocks.add('stats') : _swipeShownBlocks.remove('stats');
  bool get swipeShowChart =>
      swipeChartExpandedBlocks.any(_swipeShownBlocks.contains);
  set swipeShowChart(bool v) => v
      ? _swipeShownBlocks.addAll(swipeChartExpandedBlocks)
      : _swipeShownBlocks.removeAll(swipeChartExpandedBlocks);
  bool get swipeShowDetail => _swipeShownBlocks.contains('detail');
  set swipeShowDetail(bool v) =>
      v ? _swipeShownBlocks.add('detail') : _swipeShownBlocks.remove('detail');
  bool get swipeShowTopics => _swipeShownBlocks.contains('topics');
  set swipeShowTopics(bool v) =>
      v ? _swipeShownBlocks.add('topics') : _swipeShownBlocks.remove('topics');
  List<String> swipeBlockOrder;
  bool sidebarExpanded; // Windows 专属：侧边栏展开/收起
  bool showFloatingTopButtons;
  bool floatingTopButtonsDefaultOffApplied;
  bool recommendV2Enabled;
  String recoActionSide;
  String landscapeDockSide; // 侧边栏 left/right，默认左
  bool sidebarLeftDefaultApplied;
  String landscapeDockMode; // 横屏标签栏 side/bottom
  String dockStyle; // floating悬浮/flush贴边
  Map<String, Object?> recommendProfileV2; // RecoProfile.toMap()，只存本机不外发
  Map<String, Object?> recoRepoCache; // fullName小写->Repo缓存JSON，卸载/安装事件带类别用
  Map<String, String> recoAssetHints; // fullName小写->'size|arch,arch|package'
  int gridColumns;
  bool lockPortrait;
  bool hideTabBarOnScroll;
  List<String> installRecords; // 时间|软件|版本|来源|结果
  int installRecordLimit;
  int installRecordDays;
  List<String> uninstallRecords;

  /// 安装/卸载记录自动清理：超条数或超天数删旧。
  List<String> pruneRecords(List<String> records) {
    final cutoff = DateTime.now().subtract(Duration(days: installRecordDays));
    final kept = records.where((r) {
      final t = DateTime.tryParse(r.split('|').first);
      return t == null || t.isAfter(cutoff);
    }).toList();
    return kept.take(installRecordLimit).toList();
  }

  void addInstallRecord(
    String app,
    String version,
    String source,
    String result,
  ) {
    // v2.1 修复旧 bug：安装不再给全部负权重加分（与具体
    // 软件无关的全话题污染）；重装信号由推荐 v2 画像按
    // 该软件自身类别记录，旧权重不迁移也不再被增减。
    installRecords = pruneRecords([
      '${DateTime.now().toIso8601String()}|$app|$version|$source|$result',
      ...installRecords,
    ]);
  }

  void addUninstallRecord(String app) {
    uninstallRecords = pruneRecords([
      '${DateTime.now().toIso8601String()}|$app',
      ...uninstallRecords,
    ]);
    // v2.1 修复旧 bug：卸载不再给全部话题减分；卸载事件
    // 带该软件类别进推荐 v2 画像，只动它自己的类别。
  }

  Map<String, double> recommendTopicWeights; // 本地画像，不外发
  List<String> recommendSeen; // 已看推荐去重（上限500，刷过即记）
  bool twoColumnDefaultApplied;
  bool hideBuiltinCommonApps;
  List<String> hiddenPackages; // 用户手动隐藏的应用包名
  bool autoTranslate;
  bool autoTranslateCards;
  bool autoTranslateDetail;
  bool autoTranslateNotes;
  bool autoTranslateTopics;
  bool pretranslateEnabled;
  int cacheLimitMb;
  String downloadLocation;
  int downloadLocationSchema;
  String downloadCustomTreeUri;
  String downloadCustomLabel;
  bool deletePackageAfterInstall;
  bool tabBarTranslate;
  List<String> translateEngineOrder; // 翻译引擎顺序，默认必应→有道→微软→Google→…
  List<String> translateEngineDisabled; // 已关闭的翻译引擎
  String language;
  String translateTarget; // 翻译目标语种，auto=跟随母语/系统（不译母语）
  bool aiTranslateEnabled;
  String aiBaseUrl; // 密钥只存Keystore不进设置/备份
  String aiModel;
  bool onboardingDone;
  int iconFrameMode;
  int iconFrameColor;
  List<String> pickOrder; // 安装选择顺序，默认自动

  /// 未知键保留回写：新版存档/备份被旧版打开再保存时，
  /// 本版不认识的键原样保留不丢（降级不丢数据）。已知键
  /// 以本版字段为准，unknownKeys 里同名键不覆盖。
  Map<String, Object?> unknownKeys;

  /// 存档 schema 版本（见 [settingsSchemaVersion]）：读入
  /// 更高版本时原样回写，不冒充已降级迁移。
  int schemaVersion;

  static List<String> _normalizeAccelOrder(List<String>? order) {
    final defaults = defaultAccelRouteOrder(const []);
    final valid = <String>[
      ...{...(order ?? const <String>[]).where(defaults.contains)},
    ];
    return [...valid, ...defaults.where((id) => !valid.contains(id))];
  }

  /// 镜像顺序归一：去重补齐；旧版单选镜像（mirrorId 在目录内）
  /// 且无新顺序时把旧选择提到最前，不丢用户原选择。
  static List<String> _normalizeMirrorOrder(
    List<String>? order,
    String legacyMirrorId,
  ) {
    final valid = <String>[
      ...{...(order ?? const <String>[]).where(defaultMirrorOrder.contains)},
    ];
    if (valid.isEmpty && defaultMirrorOrder.contains(legacyMirrorId)) {
      valid.add(legacyMirrorId);
    }
    return [...valid, ...defaultMirrorOrder.where((id) => !valid.contains(id))];
  }

  /// 恢复个性化默认（不动收藏/识别等数据；加速配置全部排除，
  /// 模式/开关/自填模板/服务地址/线路启停与顺序保持用户现状）。
  void resetPersonalization() {
    final fresh = AppSettings();
    themeMode = fresh.themeMode;
    seedColor = fresh.seedColor;
    colorStyle = fresh.colorStyle;
    glass = fresh.glass;
    glassSchema = fresh.glassSchema;
    reduceMotion = fresh.reduceMotion;
    pageTransition = fresh.pageTransition;
    maxTextScale = fresh.maxTextScale;
    haptics = fresh.haptics;
    hapticIntensity = fresh.hapticIntensity;
    hapticsExplicit = fresh.hapticsExplicit;
    motionFlipCounter = fresh.motionFlipCounter;
    motionJellyDone = fresh.motionJellyDone;
    motionPressBounce = fresh.motionPressBounce;
    motionLikeBounce = fresh.motionLikeBounce;
    motionDockTiming = fresh.motionDockTiming;
    motionSkeletonFade = fresh.motionSkeletonFade;
    motionSwipeThreshold = fresh.motionSwipeThreshold;
    motionLongPressConfirm = fresh.motionLongPressConfirm;
    motionGlassWave = fresh.motionGlassWave;
    motionRadarLoading = fresh.motionRadarLoading;
    motionInkIndicator = fresh.motionInkIndicator;
    motionJellyRefresh = fresh.motionJellyRefresh;
    motionEmptyGuide = fresh.motionEmptyGuide;
    motionGravityLevel = fresh.motionGravityLevel;
    motionLoadingStyle = fresh.motionLoadingStyle;
    separateSearchButton = fresh.separateSearchButton;
    separateSearchSide = fresh.separateSearchSide;
    showSearchTab = fresh.showSearchTab;
    showHomeSearchBox = fresh.showHomeSearchBox;
    hideInstalledHome = fresh.hideInstalledHome;
    hideInstalledSearch = fresh.hideInstalledSearch;
    searchSort = fresh.searchSort;
    showLibraryTab = fresh.showLibraryTab;
    showFavoritesTab = fresh.showFavoritesTab;
    showAboutTab = fresh.showAboutTab;
    showSwipeTab = fresh.showSwipeTab;
    tabDefaultsV2Applied = fresh.tabDefaultsV2Applied;
    defaultTab = fresh.defaultTab;
    defaultCategory = fresh.defaultCategory;
    iconFrameMode = fresh.iconFrameMode;
    iconFrameColor = fresh.iconFrameColor;
    preloadTier = fresh.preloadTier;
  }

  /// 动效板块恢复默认：只动动效项（含减动画/转场/振动刻度），
  /// 玻璃档位等质感项不动。
  void resetMotion() {
    final fresh = AppSettings();
    reduceMotion = fresh.reduceMotion;
    pageTransition = fresh.pageTransition;
    haptics = fresh.haptics;
    hapticIntensity = fresh.hapticIntensity;
    motionFlipCounter = fresh.motionFlipCounter;
    motionJellyDone = fresh.motionJellyDone;
    motionPressBounce = fresh.motionPressBounce;
    motionLikeBounce = fresh.motionLikeBounce;
    motionDockTiming = fresh.motionDockTiming;
    motionSkeletonFade = fresh.motionSkeletonFade;
    motionSwipeThreshold = fresh.motionSwipeThreshold;
    motionLongPressConfirm = fresh.motionLongPressConfirm;
    motionGlassWave = fresh.motionGlassWave;
    motionRadarLoading = fresh.motionRadarLoading;
    motionInkIndicator = fresh.motionInkIndicator;
    motionJellyRefresh = fresh.motionJellyRefresh;
    motionEmptyGuide = fresh.motionEmptyGuide;
    motionGravityLevel = fresh.motionGravityLevel;
    motionLoadingStyle = fresh.motionLoadingStyle;
  }

  Map<String, Object?> toJson() => {
    ...unknownKeys,
    ..._knownToJson(),
    'schemaVersion': schemaVersion,
  };

  Map<String, Object?> _knownToJson() => {
    'themeMode': themeMode,
    'seedColor': seedColor,
    'colorStyle': colorStyle,
    'glass': glass,
    'glassSchema': glassSchema,
    'reduceMotion': reduceMotion,
    'pageTransition': pageTransition,
    'maxTextScale': maxTextScale,
    'haptics': haptics,
    'hapticIntensity': hapticIntensity,
    'hapticsExplicit': hapticsExplicit,
    'motionFlipCounter': motionFlipCounter,
    'motionJellyDone': motionJellyDone,
    'motionPressBounce': motionPressBounce,
    'motionLikeBounce': motionLikeBounce,
    'motionDockTiming': motionDockTiming,
    'motionSkeletonFade': motionSkeletonFade,
    'motionSwipeThreshold': motionSwipeThreshold,
    'motionLongPressConfirm': motionLongPressConfirm,
    'motionGlassWave': motionGlassWave,
    'motionRadarLoading': motionRadarLoading,
    'motionInkIndicator': motionInkIndicator,
    'motionJellyRefresh': motionJellyRefresh,
    'motionEmptyGuide': motionEmptyGuide,
    'motionGravityLevel': motionGravityLevel,
    'motionLoadingStyle': motionLoadingStyle,
    'separateSearchButton': separateSearchButton,
    'separateSearchSide': separateSearchSide,
    'defaultTab': defaultTab,
    'defaultCategory': defaultCategory,
    'targetArch': targetArch.id,
    'downloadPlatform': downloadPlatform.id,
    'appRecognition': appRecognition,
    'autoRecognize': autoRecognize,
    'autoRecognizeConsent': autoRecognizeConsent,
    'localRecognitionDb': localRecognitionDb,
    'localDbBannerDismissed': localDbBannerDismissed,
    'skipSystemApps': skipSystemApps,
    'versionNameAutoAssociate': versionNameAutoAssociate,
    'versionNameAutoDefaultApplied': versionNameAutoDefaultApplied,
    'autoCheckUpdates': autoCheckUpdates,
    'allowPrereleaseUpdates': allowPrereleaseUpdates,
    'ignoredUpdateTags': Map.of(ignoredUpdateTags),
    'repoTagRegex': Map.of(repoTagRegex),
    'repoForcePrerelease': Map.of(repoForcePrerelease),
    'parallelDownloads': parallelDownloads,
    'hideUpdateHints': hideUpdateHints,
    'autoInstall': autoInstall,
    'installMethod': installMethod,
    'installPriority': installPriority,
    'thirdPartyInstallerPackage': thirdPartyInstallerPackage,
    'thirdPartyInstallerLabel': thirdPartyInstallerLabel,
    'thirdPartyInstallerActivity': thirdPartyInstallerActivity,
    'mirrorEnabled': mirrorEnabled,
    'mirrorDefaultApplied': mirrorDefaultApplied,
    'threadsDefaultApplied': threadsDefaultApplied,
    'threadsDefault16Applied': threadsDefault16Applied,
    'mirrorId': mirrorId,
    'mirrorName': mirrorName,
    'mirrorTemplate': mirrorTemplate,
    'mirrorOrder': mirrorOrder,
    'mirrorDisabled': mirrorDisabled,
    'mirrorUserDisabled': mirrorUserDisabled,
    'customMirrors': [for (final m in customMirrors) m.toJson()],
    'frameDiagnostics': frameDiagnostics,
    'showSearchTab': showSearchTab,
    'showHomeSearchBox': showHomeSearchBox,
    'hideInstalledHome': hideInstalledHome,
    'hideInstalledSearch': hideInstalledSearch,
    'searchSort': searchSort,
    'showLibraryTab': showLibraryTab,
    'showFavoritesTab': showFavoritesTab,
    'showAboutTab': showAboutTab,
    'showSwipeTab': showSwipeTab,
    'tabDefaultsV2Applied': tabDefaultsV2Applied,
    'mirrorAutoSwitch': mirrorAutoSwitch,
    'accelEnabled': accelEnabled,
    'accelMode': accelMode,
    'accelFullAck': accelFullAck,
    'accelDefaultApplied': accelDefaultApplied,
    'accelPoolV2Applied': accelPoolV2Applied,
    'accelPoolV3Applied': accelPoolV3Applied,
    'accelPoolV4Applied': accelPoolV4Applied,
    'accelPoolV5Applied': accelPoolV5Applied,
    'mirrorPool150Applied': mirrorPool150Applied,
    'accelReopenNoticeShown': accelReopenNoticeShown,
    'accelCustomTemplate': accelCustomTemplate,
    'accelManualRouteId': accelManualRouteId,
    'accelRouteOrder': accelRouteOrder,
    'accelRouteDisabled': accelRouteDisabled,
    'accelRouteUserDisabled': accelRouteUserDisabled,
    'accelServiceAddresses': accelServiceAddresses,
    'searchMirrorAuto': searchMirrorAuto,
    'privateDnsGuideShown': privateDnsGuideShown,
    'loadFailureWaitSeconds': loadFailureWaitSeconds,
    'githubFeaturesEnabled': githubFeaturesEnabled,
    'loginCodePrefill': loginCodePrefill,
    'loginQrCode': loginQrCode,
    'loginPatImport': loginPatImport,
    'preloadTier': preloadTier,
    'preloadSchema': 2,
    // 旧字段双写：新备份导入旧版时旧版读开关/页数近似生效，
    // 不因未知字段崩；新版读入以 preloadTier 为准。
    'preloadEnabled': preloadEnabled,
    'preloadPages': preloadPages,
    'downloadThreads': downloadThreads,
    'backgroundAutoUpdate': backgroundAutoUpdate,
    'updateNotifications': updateNotifications,
    'useBuiltInBrowser': useBuiltInBrowser,
    'translationSearch': translationSearch,
    'browserTranslate': browserTranslate,
    'twoColumnLayout': twoColumnLayout,
    'onlyAndroidApk': onlyAndroidApk,
    'searchThesaurus': searchThesaurus,
    'searchMultilingual': searchMultilingual,
    'searchFuzzy': searchFuzzy,
    'personalizedRecommend': personalizedRecommend,
    'fullReleaseNotesInReco': fullReleaseNotesInReco,
    'swipeChartMode': swipeChartMode,
    'swipeShowStats': swipeShowStats,
    'swipeShowChart': swipeShowChart,
    'swipeShowDetail': swipeShowDetail,
    'swipeShowTopics': swipeShowTopics,
    // 新状态源落盘（按全序排列）；旧 bool 上面双写保留。
    'swipeShownBlocks': [
      for (final id in swipeBlockOrder)
        if (swipeShownBlocks.contains(id)) id,
    ],
    'swipeBlockOrder': swipeBlockOrder,
    'sidebarExpanded': sidebarExpanded,
    'showFloatingTopButtons': showFloatingTopButtons,
    'floatingTopButtonsDefaultOffApplied': floatingTopButtonsDefaultOffApplied,
    'gridColumns': gridColumns,
    'lockPortrait': lockPortrait,
    'hideTabBarOnScroll': hideTabBarOnScroll,
    'installRecords': installRecords,
    'uninstallRecords': uninstallRecords,
    'installRecordLimit': installRecordLimit,
    'installRecordDays': installRecordDays,
    'recommendTopicWeights': recommendTopicWeights,
    'recommendV2Enabled': recommendV2Enabled,
    'recoActionSide': recoActionSide,
    'landscapeDockSide': landscapeDockSide,
    'sidebarLeftDefaultApplied': sidebarLeftDefaultApplied,
    'landscapeDockMode': landscapeDockMode,
    'dockStyle': dockStyle,
    'recommendProfileV2': Map.of(recommendProfileV2),
    'recoRepoCache': Map.of(recoRepoCache),
    'recoAssetHints': Map.of(recoAssetHints),
    'recommendSeen': recommendSeen,
    'twoColumnDefaultApplied': twoColumnDefaultApplied,
    'hideBuiltinCommonApps': hideBuiltinCommonApps,
    'hiddenPackages': hiddenPackages,
    'autoTranslate': autoTranslate,
    'autoTranslateCards': autoTranslateCards,
    'autoTranslateDetail': autoTranslateDetail,
    'autoTranslateNotes': autoTranslateNotes,
    'autoTranslateTopics': autoTranslateTopics,
    'pretranslateEnabled': pretranslateEnabled,
    'cacheLimitMb': cacheLimitMb,
    'downloadLocation': downloadLocation,
    'downloadLocationSchema': downloadLocationSchema,
    'downloadCustomTreeUri': downloadCustomTreeUri,
    'downloadCustomLabel': downloadCustomLabel,
    'deletePackageAfterInstall': deletePackageAfterInstall,
    'tabBarTranslate': tabBarTranslate,
    'translateEngineOrder': translateEngineOrder,
    'translateEngineDisabled': translateEngineDisabled,
    'language': language,
    'translateTarget': translateTarget,
    'aiTranslateEnabled': aiTranslateEnabled,
    'aiBaseUrl': aiBaseUrl,
    'aiModel': aiModel,
    'onboardingDone': onboardingDone,
    'iconFrameMode': iconFrameMode,
    'iconFrameColor': iconFrameColor,
    'pickOrder': pickOrder,
  };

  static AppSettings fromJson(Map<String, dynamic> j) {
    String enumOr(String key, List<String> allowed, String fallback) {
      final v = safeStr(j[key]);
      return allowed.contains(v) ? v : fallback;
    }

    final mirrorTemplate = safeStr(j['mirrorTemplate']);
    // 审计 P1：http 明文模板与广告黑名单（含子域）一律拒绝，
    // 旧存档/导入里的明文镜像不静默生效（备份导入另明示报错）。
    final mirrorValid =
        isValidMirrorTemplate(mirrorTemplate) &&
        !isBannedMirrorTemplate(mirrorTemplate);
    // 更新新增线路不自动开：存档顺序表是旧版目录全量，
    // 目录里有、存档顺序表里没有的线路即更新后新增，
    // 无论其新默认开/关都先记入关闭+手动关闭名单（与
    // seedUserClosedFromDisabled 同保守口径，迁移永不
    // 重开），用户在设置里逐条开启或恢复默认才开。
    // 顺序表缺失/为空（更旧数据/全新安装）无法区分
    // 新增与默认，不套此规则，按默认启停。
    List<String> storedIds(String key) =>
        (j[key] is List ? j[key] as List : const [])
            .whereType<String>()
            .toList();
    final storedMirrorOrder = storedIds('mirrorOrder')
        .where(defaultMirrorOrder.contains)
        .toList();
    // 更新新增线路口径（beta33 优质默认打开）：新增且默认
    // 开的优质线路老用户升级后直接开启入池（用户从未见过、
    // 无手动关闭记录）；新增默认关的观察线路才并入关闭
    // 名单。旧口径把全部新线路塞进关闭名单，优质线路升级
    // 后实际是关的，与默认打开定版冲突。
    final newMirrorIds = storedMirrorOrder.isEmpty
        ? const <String>[]
        : defaultMirrorOrder
              .where(
                (id) =>
                    !storedMirrorOrder.contains(id) &&
                    defaultMirrorDisabled.contains(id),
              )
              .toList();
    final accelCatalog = defaultAccelRouteOrder(const []);
    final storedAccelOrder = storedIds('accelRouteOrder')
        .where(accelCatalog.contains)
        .toList();
    final newAccelIds = storedAccelOrder.isEmpty
        ? const <String>[]
        : accelCatalog
              .where(
                (id) =>
                    !storedAccelOrder.contains(id) &&
                    defaultAccelRouteDisabled.contains(id),
              )
              .toList();
    final settings = AppSettings(
      themeMode: enumOr('themeMode', const [
        'system',
        'light',
        'dark',
        'pureBlack',
      ], 'system'),
      seedColor: safeInt(j['seedColor']) == 0
          ? 0xFF0A84FF
          : safeInt(j['seedColor']) & 0xffffffff,
      colorStyle: enumOr('colorStyle', const [
        'vivid',
        'tinted',
        'soft',
        'monochrome',
      ], 'vivid'),
      // 玻璃旧值 0/1/2/3 同序迁移到新语义（关/轻盈/浓郁/全局
      // 实验），数值不变；glassSchema 缺失即旧存档/旧备份，
      // 读入后统一写 2。坏值钳 0~3、缺字段默认轻盈 1。
      glass: (j['glass'] is num ? safeInt(j['glass']) : 1).clamp(0, 3),
      glassSchema: 2,
      reduceMotion: safeBool(j['reduceMotion']),
      pageTransition: j['pageTransition'] == 'fade' ? 'fade' : 'slide',
      maxTextScale:
          (j['maxTextScale'] is num ? safeDouble(j['maxTextScale']) : 1.5)
              .clamp(1.0, 2.0),
      haptics: j['haptics'] is bool ? safeBool(j['haptics']) : true,
      hapticIntensity:
          (j['hapticIntensity'] is num
                  ? (j['hapticIntensity'] as num).toInt()
                  : 2)
              .clamp(1, 3),
      hapticsExplicit: safeBool(j['hapticsExplicit']),
      motionFlipCounter: j['motionFlipCounter'] is bool
          ? safeBool(j['motionFlipCounter'])
          : true,
      motionJellyDone: j['motionJellyDone'] is bool
          ? safeBool(j['motionJellyDone'])
          : true,
      motionPressBounce: j['motionPressBounce'] is bool
          ? safeBool(j['motionPressBounce'])
          : true,
      motionLikeBounce: j['motionLikeBounce'] is bool
          ? safeBool(j['motionLikeBounce'])
          : true,
      motionDockTiming: j['motionDockTiming'] is bool
          ? safeBool(j['motionDockTiming'])
          : true,
      motionSkeletonFade: j['motionSkeletonFade'] is bool
          ? safeBool(j['motionSkeletonFade'])
          : true,
      motionSwipeThreshold: j['motionSwipeThreshold'] is bool
          ? safeBool(j['motionSwipeThreshold'])
          : true,
      motionLongPressConfirm: j['motionLongPressConfirm'] is bool
          ? safeBool(j['motionLongPressConfirm'])
          : false,
      motionGlassWave: j['motionGlassWave'] is bool
          ? safeBool(j['motionGlassWave'])
          : false,
      motionRadarLoading: j['motionRadarLoading'] is bool
          ? safeBool(j['motionRadarLoading'])
          : false,
      motionInkIndicator: j['motionInkIndicator'] is bool
          ? safeBool(j['motionInkIndicator'])
          : false,
      motionJellyRefresh: j['motionJellyRefresh'] is bool
          ? safeBool(j['motionJellyRefresh'])
          : false,
      motionEmptyGuide: j['motionEmptyGuide'] is bool
          ? safeBool(j['motionEmptyGuide'])
          : false,
      motionGravityLevel:
          (j['motionGravityLevel'] is num
                  ? (j['motionGravityLevel'] as num).toInt()
                  : 0)
              .clamp(0, 2),
      motionLoadingStyle:
          (j['motionLoadingStyle'] is num
                  ? (j['motionLoadingStyle'] as num).toInt()
                  : 0)
              .clamp(0, 2),
      separateSearchButton: safeBool(j['separateSearchButton']),
      // 旧数据无字段/坏值一律默认右侧（原固定位置），不丢原布局。
      separateSearchSide: enumOr('separateSearchSide', const [
        'left',
        'right',
      ], 'right'),
      defaultTab: safeInt(j['defaultTab']).clamp(0, 4),
      defaultCategory: safeInt(j['defaultCategory']).clamp(0, 4),
      targetArch: TargetArch.fromId(safeStr(j['targetArch'])),
      downloadPlatform: DownloadPlatform.fromId(safeStr(j['downloadPlatform'])),
      // 应用识别单开关默认开：新字段缺失（升级/引导跳过）
      // 默认开；字段存在尊重用户选择。外发同意单独判定，
      // 无同意只跑本地离线识别，绝不因默认开就外发。
      appRecognition: j['appRecognition'] is bool
          ? safeBool(j['appRecognition'])
          : true,
      autoRecognize: j['appRecognition'] is bool
          ? safeBool(j['appRecognition'])
          : true,
      autoRecognizeConsent: safeBool(j['autoRecognizeConsent']),
      localRecognitionDb: j['appRecognition'] is bool
          ? safeBool(j['appRecognition'])
          : true,
      localDbBannerDismissed: safeBool(j['localDbBannerDismissed']),
      // 不检测系统软件默认开：缺字段/老用户升级默认开启。
      skipSystemApps: j['skipSystemApps'] is bool
          ? safeBool(j['skipSystemApps'])
          : true,
      // 版本+下载名称自动关联默认开：无迁移标记的旧存档
      // 一次性强制开（旧默认关落盘无法区分主动关），
      // 有标记后尊重用户选择不顶回。
      versionNameAutoAssociate: safeBool(j['versionNameAutoDefaultApplied'])
          ? (j['versionNameAutoAssociate'] is bool
                ? safeBool(j['versionNameAutoAssociate'])
                : true)
          : true,
      versionNameAutoDefaultApplied: true,
      autoCheckUpdates: j['autoCheckUpdates'] is bool
          ? safeBool(j['autoCheckUpdates'])
          : true,
      allowPrereleaseUpdates: safeBool(j['allowPrereleaseUpdates']),
      ignoredUpdateTags: j['ignoredUpdateTags'] is Map
          ? {
              for (final e in (j['ignoredUpdateTags'] as Map).entries)
                '${e.key}': '${e.value}',
            }
          : const {},
      repoTagRegex: j['repoTagRegex'] is Map
          ? {
              for (final e in (j['repoTagRegex'] as Map).entries)
                if ('${e.value}'.trim().isNotEmpty)
                  '${e.key}': '${e.value}'.trim(),
            }
          : const {},
      repoForcePrerelease: j['repoForcePrerelease'] is Map
          ? {
              for (final e in (j['repoForcePrerelease'] as Map).entries)
                if (e.value == true) '${e.key}': true,
            }
          : const {},
      parallelDownloads: safeInt(j['parallelDownloads']) == 0
          ? 3
          : safeInt(j['parallelDownloads']).clamp(1, 5),
      hideUpdateHints: safeBool(j['hideUpdateHints']),
      autoInstall: j['autoInstall'] is bool ? safeBool(j['autoInstall']) : true,
      // 旧字段 signatureUnverifiedAllowFirstInstall 已删除：首装无法验证直接放行是默认功能，无开关，旧值忽略。
      installMethod: enumOr('installMethod', const [
        'auto',
        'system',
        'root',
        'shizuku',
        'dhizuku',
        'thirdParty',
      ], 'auto'),
      installPriority: migrateInstallPriority(
        (j['installPriority'] is List ? j['installPriority'] as List : const [])
            .whereType<String>()
            .where(defaultInstallPriority.contains)
            .toList(),
      ),
      thirdPartyInstallerPackage: safeStr(j['thirdPartyInstallerPackage']),
      thirdPartyInstallerLabel: safeStr(j['thirdPartyInstallerLabel']),
      thirdPartyInstallerActivity: safeStr(j['thirdPartyInstallerActivity']),
      // 下载镜像默认打开：字段缺失（旧版/全新）按开；
      // 显式关过尊重选择。模板为空时由首个已开启镜像
      // 填充（_applyMirrorConfig），模板畸形才判关。
      mirrorEnabled: j['mirrorEnabled'] is bool
          ? safeBool(j['mirrorEnabled']) &&
                (mirrorValid || mirrorTemplate.isEmpty)
          : true,
      mirrorDefaultApplied: safeBool(j['mirrorDefaultApplied']),
      threadsDefaultApplied: safeBool(j['threadsDefaultApplied']),
      threadsDefault16Applied: safeBool(j['threadsDefault16Applied']),
      mirrorId: safeStr(j['mirrorId']),
      mirrorName: safeStr(j['mirrorName']),
      mirrorTemplate: mirrorValid ? mirrorTemplate : '',
      mirrorOrder: storedMirrorOrder,
      customMirrors: j['customMirrors'] is List
          ? [
              for (final e in (j['customMirrors'] as List).take(256))
                CustomMirror.fromJson(e),
            ].whereType<CustomMirror>().toList()
          : const [],
      // 缺字段（旧数据）走默认关闭组；显式空数组=全部开启；
      // 更新新增线路并入关闭名单不自动开（见上）。
      mirrorDisabled: [
        ...(j['mirrorDisabled'] is List
            ? storedIds('mirrorDisabled').where(defaultMirrorOrder.contains)
            : defaultMirrorDisabled),
        ...newMirrorIds,
      ],
      frameDiagnostics: safeBool(j['frameDiagnostics']),
      // 标签栏默认定版：发现/应用库/收藏/设置开，搜索/关于关。
      // 缺字段（全新/更旧数据）按定版默认；已存值尊重老用户
      // 选择不强制改，溢出靠 Dock 收纳。
      // 定版默认一次性迁移：旧存档无标记时强制到定版
      // （搜索/关于关，应用库/收藏开），迁移后尊重用户再改。
      showSearchTab: safeBool(j['tabDefaultsV2Applied'])
          ? (j['showSearchTab'] is bool ? safeBool(j['showSearchTab']) : false)
          : false,
      showHomeSearchBox: j['showHomeSearchBox'] is bool
          ? safeBool(j['showHomeSearchBox'])
          : true,
      hideInstalledHome: safeBool(j['hideInstalledHome']),
      hideInstalledSearch: safeBool(j['hideInstalledSearch']),
      searchSort:
          const {
            'relevance',
            'stars',
            'updated',
            'downloads',
          }.contains(j['searchSort'])
          ? j['searchSort'] as String
          : 'relevance',
      showLibraryTab: safeBool(j['tabDefaultsV2Applied'])
          ? (j['showLibraryTab'] is bool ? safeBool(j['showLibraryTab']) : true)
          : true,
      showFavoritesTab: safeBool(j['tabDefaultsV2Applied'])
          ? (j['showFavoritesTab'] is bool
                ? safeBool(j['showFavoritesTab'])
                : true)
          : true,
      showAboutTab: safeBool(j['tabDefaultsV2Applied'])
          ? (j['showAboutTab'] is bool ? safeBool(j['showAboutTab']) : false)
          : false,
      // 刷项目默认关：无字段按关，用户开过持久化保留。
      showSwipeTab: j['showSwipeTab'] is bool
          ? safeBool(j['showSwipeTab'])
          : false,
      tabDefaultsV2Applied: true,
      // 标签栏显示模式默认全关：旧数据无字段/坏值一律关；
      // 仅图标与仅选中同时为真（导入/手改）时仅图标优先，
      // 仅选中归一为关，避免两个开关互相打架。
      mirrorAutoSwitch: j['mirrorAutoSwitch'] is bool
          ? safeBool(j['mirrorAutoSwitch'])
          : true,
      // 审计 P0：缺字段按安全档+未确认，绝不替用户确认
      // 全部加速风险；只有显式 full 且显式确认标记为真
      // （用户此前真确认过）才保留全部加速。加速总开关
      // 缺字段仍默认开（安全档只加速公开匿名请求）。
      accelEnabled: j['accelEnabled'] is bool
          ? safeBool(j['accelEnabled'])
          : true,
      accelMode:
          (safeStr(j['accelMode']) == accelModeFull &&
              j['accelFullAck'] == true)
          ? accelModeFull
          : accelModeSafe,
      accelFullAck: j['accelFullAck'] == true,
      accelDefaultApplied: safeBool(j['accelDefaultApplied']),
      accelPoolV2Applied: safeBool(j['accelPoolV2Applied']),
      accelPoolV3Applied: safeBool(j['accelPoolV3Applied']),
      accelPoolV4Applied: safeBool(j['accelPoolV4Applied']),
      accelPoolV5Applied: safeBool(j['accelPoolV5Applied']),
      mirrorPool150Applied: safeBool(j['mirrorPool150Applied']),
      // 迁移重开明示（P1-4）：旧存档/旧备份缺字段=还没看过，
      // 更新引导页一次性明示；全新安装空存档不打扰；已看过
      // 以显式字段持久化，之后不再重复弹。
      accelReopenNoticeShown: j['accelReopenNoticeShown'] is bool
          ? safeBool(j['accelReopenNoticeShown'])
          : j.isEmpty,
      mirrorUserDisabled: [...storedIds('mirrorUserDisabled'), ...newMirrorIds],
      accelRouteUserDisabled: [
        ...storedIds('accelRouteUserDisabled'),
        ...newAccelIds,
      ],
      accelCustomTemplate:
          isValidAccelTemplate(safeStr(j['accelCustomTemplate'])) &&
              !isBannedMirrorTemplate(safeStr(j['accelCustomTemplate']))
          ? safeStr(j['accelCustomTemplate']).trim()
          : '',
      accelManualRouteId: safeStr(j['accelManualRouteId']),
      accelRouteOrder: storedAccelOrder,
      accelRouteDisabled: [
        ...(j['accelRouteDisabled'] is List
            ? storedIds('accelRouteDisabled')
            : defaultAccelRouteDisabled),
        ...newAccelIds,
      ],
      accelServiceAddresses: {
        for (final e
            in (j['accelServiceAddresses'] is Map
                    ? (j['accelServiceAddresses'] as Map)
                    : const {})
                .entries)
          if (e.key is String &&
              e.value is String &&
              isValidAccelTemplate(e.value as String) &&
              !isBannedMirrorTemplate(e.value as String))
            e.key as String: (e.value as String).trim(),
      },
      searchMirrorAuto: j['searchMirrorAuto'] is bool
          ? safeBool(j['searchMirrorAuto'])
          : true,
      privateDnsGuideShown: j['privateDnsGuideShown'] is bool
          ? safeBool(j['privateDnsGuideShown'])
          : true,
      loadFailureWaitSeconds:
          (j['loadFailureWaitSeconds'] is num
                  ? safeInt(j['loadFailureWaitSeconds'])
                  : 5)
              .clamp(0, 30),
      // GitHub 功能增强默认开：旧存档/旧备份缺字段（或坏值）
      // 一律按开，升级无感；用户关过会以显式 false 持久化，
      // 导入旧备份不把关过的顶回开。新备份导入旧版本时旧版
      // 忽略未知字段，不崩。
      githubFeaturesEnabled: j['githubFeaturesEnabled'] is bool
          ? safeBool(j['githubFeaturesEnabled'])
          : true,
      loginCodePrefill: j['loginCodePrefill'] is bool
          ? safeBool(j['loginCodePrefill'])
          : true,
      loginQrCode: j['loginQrCode'] is bool ? safeBool(j['loginQrCode']) : true,
      loginPatImport: j['loginPatImport'] is bool
          ? safeBool(j['loginPatImport'])
          : true,
      // 预加载六档：新字段优先；旧存档/旧备份只有开关+页数
      // 时按 关→关闭、开+1→均衡、开+2/3→极速 迁移，不丢
      // 用户选择；全缺字段（全新/更旧）默认均衡。
      preloadTier: j['preloadTier'] is num
          ? migratePreloadTierV2(
              safeInt(j['preloadTier']),
              schema: j['preloadSchema'] is num
                  ? safeInt(j['preloadSchema'])
                  : 1,
            )
          : (j['preloadEnabled'] is bool || j['preloadPages'] is num)
          ? migratePreloadTier(
              enabled: j['preloadEnabled'] is bool
                  ? safeBool(j['preloadEnabled'])
                  : true,
              pages: (j['preloadPages'] is num ? safeInt(j['preloadPages']) : 1)
                  .clamp(1, 3),
            )
          : preloadTierBalanced,
      downloadThreads:
          (j['downloadThreads'] is num ? safeInt(j['downloadThreads']) : 16)
              .clamp(1, 128),
      backgroundAutoUpdate: safeBool(j['backgroundAutoUpdate']),
      updateNotifications: safeBool(j['updateNotifications']),
      useBuiltInBrowser: j['useBuiltInBrowser'] is bool
          ? safeBool(j['useBuiltInBrowser'])
          : true,
      // 自动翻译默认全开：旧数据无新字段时分项全开，浏览器/翻译搜索
      // 一并按新默认开（用户之后在设置里关会以新字段持久化）。
      translationSearch: j['translationSearch'] is bool
          ? safeBool(j['translationSearch'])
          : true,
      browserTranslate: j['browserTranslate'] is bool
          ? safeBool(j['browserTranslate'])
          : true,
      // 并排默认开一次性迁移：旧存档无标记时开一次，之后
      // 用户在设置里手动关以标记+显式值持久化，永不顶回。
      twoColumnLayout: safeBool(j['twoColumnDefaultApplied'])
          ? (j['twoColumnLayout'] is bool
                ? safeBool(j['twoColumnLayout'])
                : true)
          : true,
      twoColumnDefaultApplied: true,
      onlyAndroidApk: j['onlyAndroidApk'] is bool
          ? safeBool(j['onlyAndroidApk'])
          : !Platform.isWindows,
      searchThesaurus: j['searchThesaurus'] is bool
          ? safeBool(j['searchThesaurus'])
          : true,
      searchMultilingual: j['searchMultilingual'] is bool
          ? safeBool(j['searchMultilingual'])
          : true,
      searchFuzzy: j['searchFuzzy'] is bool ? safeBool(j['searchFuzzy']) : true,
      lockPortrait: j['lockPortrait'] is bool
          ? safeBool(j['lockPortrait'])
          : false,
      hideTabBarOnScroll: j['hideTabBarOnScroll'] is bool
          ? safeBool(j['hideTabBarOnScroll'])
          : false,
      installRecords:
          (j['installRecords'] is List ? j['installRecords'] as List : const [])
              .whereType<String>()
              .take(500)
              .toList(),
      uninstallRecords:
          (j['uninstallRecords'] is List
                  ? j['uninstallRecords'] as List
                  : const [])
              .whereType<String>()
              .take(500)
              .toList(),
      installRecordLimit:
          (j['installRecordLimit'] is num
                  ? (j['installRecordLimit'] as num).toInt()
                  : 100)
              .clamp(10, 500),
      installRecordDays:
          (j['installRecordDays'] is num
                  ? (j['installRecordDays'] as num).toInt()
                  : 90)
              .clamp(7, 365),
      // 并排与列数合并（186）：只留列数一个控制。旧存档
      // 手动关过并排（标记+显式 false）且列数仍自动时
      // 迁移为 1 列，保留一行一个的原意；列数已手动选过
      // 的以列数为准。twoColumnLayout 字段保留落盘供旧版
      // 回退读取，设置页改列数时同步（1 列=false）。
      gridColumns: () {
        final stored =
            (j['gridColumns'] is num ? (j['gridColumns'] as num).toInt() : 0)
                .clamp(0, 8);
        if (stored == 0 &&
            safeBool(j['twoColumnDefaultApplied']) &&
            j['twoColumnLayout'] == false) {
          return 1;
        }
        return stored;
      }(),
      personalizedRecommend: j['personalizedRecommend'] is bool
          ? safeBool(j['personalizedRecommend'])
          : true,
      fullReleaseNotesInReco: j['fullReleaseNotesInReco'] is bool
          ? safeBool(j['fullReleaseNotesInReco'])
          : false,
      swipeChartMode: j['swipeChartMode'] == 'notes' ? 'notes' : 'curve',
      swipeShowStats: j['swipeShowStats'] is bool
          ? safeBool(j['swipeShowStats'])
          : true,
      swipeShowChart: j['swipeShowChart'] is bool
          ? safeBool(j['swipeShowChart'])
          : true,
      swipeShowDetail: j['swipeShowDetail'] is bool
          ? safeBool(j['swipeShowDetail'])
          : true,
      // toJson 一直落盘这两项，fromJson 此前漏读：用户关掉
      // 主题标签/调整板块顺序后重启即被默认值顶回。缺字段
      // （旧存档）按默认开/默认顺序；顺序表过滤未知项、去重、
      // 补齐缺项由构造器统一归一，空表回默认顺序。
      swipeShowTopics: j['swipeShowTopics'] is bool
          ? safeBool(j['swipeShowTopics'])
          : true,
      // 新存档有 shown set 直读为准；旧存档缺失走上面
      // 四 bool+模式迁移（构造器内），旧字段不丢。
      swipeShownBlocks: j['swipeShownBlocks'] is List
          ? storedIds('swipeShownBlocks')
          : null,
      swipeBlockOrder: storedIds('swipeBlockOrder'),
      sidebarExpanded: j['sidebarExpanded'] is bool
          ? safeBool(j['sidebarExpanded'])
          : true,
      // 默认关一次性迁移：旧存档无标记时强制关（旧默认 true
      // 已落盘、只改构造默认值对老用户不生效）；标记落盘后
      // 用户在设置手动开以显式值持久化，永不顶回。
      showFloatingTopButtons:
          safeBool(j['floatingTopButtonsDefaultOffApplied']) &&
              j['showFloatingTopButtons'] is bool
          ? safeBool(j['showFloatingTopButtons'])
          : false,
      floatingTopButtonsDefaultOffApplied: true,
      recommendTopicWeights: j['recommendTopicWeights'] is Map
          ? {
              for (final e in (j['recommendTopicWeights'] as Map).entries)
                if (e.key is String && e.value is num)
                  e.key as String: (e.value as num).toDouble(),
            }
          : const {},
      recommendV2Enabled: j['recommendV2Enabled'] is bool
          ? safeBool(j['recommendV2Enabled'])
          : true,
      recoActionSide: j['recoActionSide'] == 'left' ? 'left' : 'right',
      // 新键缺失（旧存档）默认左侧，不动其它已存值。
      landscapeDockSide: j['sidebarLeftDefaultApplied'] == true
          ? (j['landscapeDockSide'] == 'right' ? 'right' : 'left')
          : 'left', // 旧存档默认右非用户选择，一次性迁到左；之后手动改右保留
      sidebarLeftDefaultApplied: true,
      landscapeDockMode: j['landscapeDockMode'] == 'bottom' ? 'bottom' : 'side',
      // 新键缺失默认悬浮（用户定版），老数据不丢。
      dockStyle: j['dockStyle'] == 'flush' ? 'flush' : 'floating',
      // 全屏背景已删除（用户定版）：旧存档背景键忽略，其余数据不丢。
      recommendProfileV2: j['recommendProfileV2'] is Map
          ? {
              for (final e in (j['recommendProfileV2'] as Map).entries)
                if (e.key is String) e.key as String: e.value,
            }
          : const {},
      recoRepoCache: j['recoRepoCache'] is Map
          ? {
              for (final e in (j['recoRepoCache'] as Map).entries)
                if (e.key is String && e.value is Map) e.key as String: e.value,
            }
          : const {},
      recoAssetHints: j['recoAssetHints'] is Map
          ? {
              for (final e in (j['recoAssetHints'] as Map).entries)
                if (e.key is String && e.value is String)
                  e.key as String: e.value as String,
            }
          : const {},
      // 已看名单最近的在末尾（appendRecommendSeen 追加口径）、
      // 上限 500：超限取尾 500 丢最旧。此前 take(200) 取的是
      // 头部最旧 200 条，重启后最近看过的反而全丢、会重复推荐。
      recommendSeen: () {
        final seen = storedIds('recommendSeen');
        return seen.length > 500 ? seen.sublist(seen.length - 500) : seen;
      }(),
      hideBuiltinCommonApps: j['hideBuiltinCommonApps'] is bool
          ? safeBool(j['hideBuiltinCommonApps'])
          : true,
      hiddenPackages:
          (j['hiddenPackages'] is List ? j['hiddenPackages'] as List : const [])
              .whereType<String>()
              .where((e) => e.isNotEmpty)
              .toSet()
              .toList(),
      autoTranslate: j['autoTranslate'] is bool
          ? safeBool(j['autoTranslate'])
          : true,
      autoTranslateCards: j['autoTranslateCards'] is bool
          ? safeBool(j['autoTranslateCards'])
          : true,
      autoTranslateDetail: j['autoTranslateDetail'] is bool
          ? safeBool(j['autoTranslateDetail'])
          : true,
      autoTranslateNotes: j['autoTranslateNotes'] is bool
          ? safeBool(j['autoTranslateNotes'])
          : true,
      // 标签翻译默认开：旧数据无字段按开，老用户手动关过
      // 以字段持久化保留，不顶回。
      autoTranslateTopics: j['autoTranslateTopics'] is bool
          ? safeBool(j['autoTranslateTopics'])
          : true,
      pretranslateEnabled: j['pretranslateEnabled'] is bool
          ? safeBool(j['pretranslateEnabled'])
          : true,
      cacheLimitMb:
          (j['cacheLimitMb'] is num ? safeInt(j['cacheLimitMb']) : 500).clamp(
            0,
            4096,
          ),
      // 下载位置：默认下载文件夹内软件自己的 Downloads/GitApps
      // （MediaStore 写入不申请外部存储权限，像浏览器下载）；
      // 旧存档 local 一次迁移到 public，迁移后用户改回 local 保留；
      // 自定义文件夹不迁移。非法值回 public。
      downloadLocation: () {
        final loc = enumOr('downloadLocation', const [
          'local',
          'public',
          'custom',
        ], 'public');
        final schema = j['downloadLocationSchema'] is num
            ? safeInt(j['downloadLocationSchema'])
            : 0;
        return schema < 1 && loc == 'local' ? 'public' : loc;
      }(),
      downloadLocationSchema: 1,
      downloadCustomTreeUri: safeStr(j['downloadCustomTreeUri']),
      downloadCustomLabel: safeStr(j['downloadCustomLabel']),
      // 旧数据无字段按默认开（用户定版）；关过会以字段持久化。
      deletePackageAfterInstall: j['deletePackageAfterInstall'] is bool
          ? safeBool(j['deletePackageAfterInstall'])
          : true,
      tabBarTranslate: j['tabBarTranslate'] is bool
          ? safeBool(j['tabBarTranslate'])
          : true, // 缺字段默认开；存量显式值（含手动关）原样尊重
      translateEngineOrder:
          (j['translateEngineOrder'] is List
                  ? j['translateEngineOrder'] as List
                  : const [])
              .whereType<String>()
              .where(allTranslateEngines.contains)
              .toList(),
      translateEngineDisabled:
          (j['translateEngineDisabled'] is List
                  ? j['translateEngineDisabled'] as List
                  : const [])
              .whereType<String>()
              .where(allTranslateEngines.contains)
              .toList(),
      language: enumOr('language', uiLanguageSettingValues, 'system'),
      translateTarget: enumOr(
        'translateTarget',
        translateTargetOptions.keys.toList(),
        'auto',
      ),
      // 缺字段不跳过引导（审计 P0）：只有显式完成标记才算
      // 看过；全新/旧数据/导入缺字段都走引导页明示风险。
      aiTranslateEnabled: j['aiTranslateEnabled'] == true,
      aiBaseUrl: safeStr(j['aiBaseUrl']),
      aiModel: safeStr(j['aiModel']),
      onboardingDone: j['onboardingDone'] == true,
      iconFrameMode:
          (j['iconFrameMode'] is num ? safeInt(j['iconFrameMode']) : 1).clamp(
            0,
            2,
          ),
      iconFrameColor: safeInt(j['iconFrameColor']) & 0xffffffff,
      pickOrder: (j['pickOrder'] is List ? j['pickOrder'] as List : const [])
          .whereType<String>()
          .where(pickCriteria.containsKey)
          .toList(),
    );
    // 未知键保留：本版不认识的键（新版新增设置）原样存下
    // 回写，降级打开再保存不丢；上限 128 键防坏备份塞爆。
    final knownKeys = settings._knownToJson().keys.toSet();
    settings.unknownKeys = {
      for (final e in j.entries.take(512))
        if (!knownKeys.contains(e.key) &&
            e.key != 'schemaVersion' &&
            !removedSettingsKeys.contains(e.key))
          e.key: e.value,
    };
    if (settings.unknownKeys.length > 128) {
      settings.unknownKeys = Map.fromEntries(
        settings.unknownKeys.entries.take(128),
      );
    }
    final storedSchema = j['schemaVersion'];
    settings.schemaVersion = storedSchema is num && storedSchema > 0
        ? storedSchema.toInt()
        : settingsSchemaVersion;
    // 存档载入/备份导入即同步镜像总开关到加速选线层：
    // 总开关关时加速不得漏用内置镜像（真直连）。
    Accelerator.instance.setMirrorMasterEnabled(settings.mirrorEnabled);
    return settings;
  }
}

/// 种子色预设（设置页色点；默认克制蓝）。
List<({int color, String name})> get seedColorPresets =>
    <({int color, String name})>[
      (color: 0xFF0A84FF, name: tr('蓝', 'Blue')),
      (color: 0xFF5E9BD6, name: tr('雾蓝', 'Mist blue')),
      (color: 0xFF30D158, name: tr('绿', 'Green')),
      (color: 0xFFFF9F0A, name: tr('橙', 'Orange')),
      (color: 0xFFFF375F, name: tr('玫红', 'Rose')),
      (color: 0xFFBF5AF2, name: tr('紫', 'Purple')),
      (color: 0xFF64D2FF, name: tr('天蓝', 'Sky blue')),
      (color: 0xFF8E8E93, name: tr('灰', 'Gray')),
      (color: 0xFF0040DD, name: tr('深蓝', 'Deep blue')),
      (color: 0xFF00B4D8, name: tr('海蓝', 'Ocean blue')),
      (color: 0xFF5856D6, name: tr('靛蓝', 'Indigo')),
      (color: 0xFF00A8A8, name: tr('青绿', 'Teal')),
      (color: 0xFF2EC4B6, name: tr('青碧', 'Turquoise')),
      (color: 0xFF00C7BE, name: tr('薄荷青', 'Mint teal')),
      (color: 0xFF00A651, name: tr('翡翠绿', 'Emerald')),
      (color: 0xFFA6E22E, name: tr('青柠', 'Lime')),
      (color: 0xFFFFD60A, name: tr('黄', 'Yellow')),
      (color: 0xFFFFCC00, name: tr('琥珀黄', 'Amber')),
      (color: 0xFFFF6B35, name: tr('珊瑚橙', 'Coral orange')),
      (color: 0xFFFF3B30, name: tr('红', 'Red')),
      (color: 0xFFD70015, name: tr('深红', 'Dark red')),
      (color: 0xFFFF2D95, name: tr('亮粉', 'Bright pink')),
      (color: 0xFFFFB6C1, name: tr('浅粉', 'Light pink')),
      (color: 0xFFAF52DE, name: tr('紫罗兰', 'Violet')),
      (color: 0xFFA2845E, name: tr('驼色', 'Camel')),
      (color: 0xFF8B5A2B, name: tr('深棕', 'Dark brown')),
      (color: 0xFF48484A, name: tr('炭灰', 'Charcoal')),
      (color: 0xFFC7C7CC, name: tr('银灰', 'Silver gray')),
    ];

/// 自动安装默认优先级（lhj 定）：Root → Shizuku → Dhizuku → 第三方（已配置）→ 系统安装器。
const defaultInstallPriority = <String>[
  'root',
  'shizuku',
  'dhizuku',
  'thirdParty',
  'system',
];

/// 旧默认（系统在第三方前）一次性迁移到新默认；
/// 用户自定义过的顺序原样保留。
List<String> migrateInstallPriority(List<String> priority) =>
    priority.join(',') == 'root,shizuku,dhizuku,system,thirdParty'
    ? List.of(defaultInstallPriority)
    : priority;

Map<String, String> get installMethodLabels => <String, String>{
  'auto': tr('自动（按优先级）', 'Auto (by priority)'),
  'root': tr('超级权限静默（测试）', 'Root (silent) (Test)'),
  'shizuku': tr('Shizuku 静默（测试）', 'Shizuku (silent) (Test)'),
  'dhizuku': tr('Dhizuku 静默（测试）', 'Dhizuku (silent) (Test)'),
  'system': tr('系统安装器', 'System installer'),
  'thirdParty': tr('第三方安装器（测试）', 'Third-party installer (Test)'),
};

/// 自动安装计划（纯判定，lhj 2026-12-25）：按用户优先级，
/// 只把**已授权/已配置**的通道排进计划——Root 须已授权
/// root shell、Shizuku 须运行且已授权、Dhizuku 须激活且
/// 已授权、第三方须已选择安装器；未授权通道静默跳过、
/// 绝不在自动模式弹授权窗挡普通用户（显式选某方式或
/// 设置里点「自动申请安装权限」才申请）。系统安装器
/// 永远在计划内兜底：无任何权限且未配置第三方时计划
/// 就只有系统安装器，直接拉起不弹窗。
List<String> autoInstallPlan({
  required List<String> priority,
  required bool rootAuthorized,
  required bool shizukuReady,
  required bool dhizukuReady,
  required bool thirdPartyConfigured,
}) {
  final order = <String>[
    ...{...priority.where(defaultInstallPriority.contains)},
    ...defaultInstallPriority.where((m) => !priority.contains(m)),
  ];
  bool usable(String m) => switch (m) {
    'root' => rootAuthorized,
    'shizuku' => shizukuReady,
    'dhizuku' => dhizukuReady,
    'thirdParty' => thirdPartyConfigured,
    _ => true, // system 永远兜底
  };
  final plan = order.where(usable).toList();
  if (!plan.contains('system')) plan.add('system');
  return plan;
}

/// 下载连接数默认值迁移（纯逻辑，load 时调用并落盘）：
/// - 更老用户（无 32 迁移标记）：先按旧定版迁到 32，再由
///   16 迁移收口，最终落新默认 16，不停在中间值；
/// - 已迁过 32 的老用户：仍为旧默认 32 的迁到 16，用户手动
///   改过的值（64/8 等）原样保留；手动恰好改成 32 与旧默认
///   无从区分，按旧默认迁 16（之后再改 32 会被标记尊重）；
/// - 全新安装（无存档）：构造默认已是 16，只补标记，
///   之后用户改任何值都不再被迁移顶回。
/// 返回是否改动（需落盘）。
bool migrateDownloadThreadsDefault(
  AppSettings settings, {
  required bool hadStoredSettings,
}) {
  var changed = false;
  if (!settings.threadsDefaultApplied) {
    if (hadStoredSettings) settings.downloadThreads = 32;
    settings.threadsDefaultApplied = true;
    changed = true;
  }
  if (!settings.threadsDefault16Applied) {
    if (hadStoredSettings && settings.downloadThreads == 32) {
      settings.downloadThreads = 16;
    }
    settings.threadsDefault16Applied = true;
    changed = true;
  }
  return changed;
}

/// 扩池迁移只开启「现在默认开且用户没手动关过」的线路
/// （纯逻辑可单测，找茬 P1-5）：关闭名单里属于当前默认关
/// 的保留、用户手动关过的保留，其余（旧默认关、新默认开、
/// 且无手动关闭记录）才从关闭名单移除即开启。下载/搜索
/// 镜像池与加速线路池共用同一口径。
List<String> reopenDefaultOpenOnly({
  required List<String> disabled,
  required List<String> userDisabled,
  required List<String> defaultDisabled,
}) {
  final user = userDisabled.toSet();
  final defaults = defaultDisabled.toSet();
  return [
    for (final id in disabled)
      if (defaults.contains(id) || user.contains(id)) id,
  ];
}

/// 把当前关闭名单里「现在默认开却关着」的条目记为用户手动
/// 关闭（导入备份/历史数据无手动记录时的保守口径）：宁可
/// 不自动开启，也绝不静默重开用户因不信任关掉的线路；
/// 用户想开可在设置里逐条开启或恢复默认优先级。
void seedUserClosedFromDisabled(AppSettings settings) {
  for (final id in settings.mirrorDisabled) {
    if (!defaultMirrorDisabled.contains(id) &&
        !settings.mirrorUserDisabled.contains(id)) {
      settings.mirrorUserDisabled.add(id);
    }
  }
  for (final id in settings.accelRouteDisabled) {
    if (!defaultAccelRouteDisabled.contains(id) &&
        !settings.accelRouteUserDisabled.contains(id)) {
      settings.accelRouteUserDisabled.add(id);
    }
  }
}

/// 加速扩池迁移 V3（纯逻辑，load 时调用并落盘，找茬 P1-5）：
/// 取代 V2「把两层关闭名单清到只剩默认关」的口径——那会把
/// 用户手动关掉的线路无提示重开，且波及下载/搜索镜像池。
/// - 未迁过 V3 的老用户：先把现有「默认开却关着」保守记为
///   用户手动关闭（历史无记录、无法区分旧默认与手动关闭，
///   按保留关闭名单处理），再按 [reopenDefaultOpenOnly]
///   只开启新增默认开且无手动关闭记录的线路；目录新增的
///   线路本就不在关闭名单里，天然默认开。V2 标记一并置真，
///   旧清名单迁移永不再跑（已跑过 V2 的用户名单已被清过
///   一次、无法还原，靠更新引导页一次性明示后到加速线路
///   页复查重新关，见 [shouldShowAccelReopenNotice]）。
/// - 全新安装：构造默认已是扩池后口径，只补标记。
/// - 之后用户在设置里手动关的线路记入 userDisabled 名单，
///   任何后续扩池迁移都不得重开（见 settings_about 开关）。
/// 返回是否改动（需落盘）。
bool migrateAccelPoolPreservingUserClosed(
  AppSettings settings, {
  required bool hadStoredSettings,
}) {
  if (settings.accelPoolV3Applied) return false;
  settings.accelPoolV3Applied = true;
  settings.accelPoolV2Applied = true;
  if (!hadStoredSettings) return true;
  seedUserClosedFromDisabled(settings);
  settings.mirrorDisabled = reopenDefaultOpenOnly(
    disabled: settings.mirrorDisabled,
    userDisabled: settings.mirrorUserDisabled,
    defaultDisabled: defaultMirrorDisabled,
  );
  settings.accelRouteDisabled = reopenDefaultOpenOnly(
    disabled: settings.accelRouteDisabled,
    userDisabled: settings.accelRouteUserDisabled,
    defaultDisabled: defaultAccelRouteDisabled,
  );
  return true;
}

/// beta33 镜像池扩容迁移 V4（纯逻辑，load 时调用并落盘）：
/// - 死线降级：曾默认开、复测已死的线路
///   （[beta33DeadDowngradeMirrorIds]）移出默认开启——并入
///   镜像/加速关闭名单；用户可在设置里重新开启，探活通过
///   后自动回到选线，不硬删、不动用户自加线路。
/// - 新增优质线路默认开启靠 fromJson 新线路口径（默认开的
///   新线路不进关闭名单），本迁移不重开任何用户关过的线。
/// 返回是否改动（需落盘）。
bool migrateMirrorPoolBeta33(
  AppSettings settings, {
  required bool hadStoredSettings,
}) {
  if (settings.accelPoolV4Applied) return false;
  settings.accelPoolV4Applied = true;
  if (!hadStoredSettings) return true;
  settings.mirrorDisabled = [
    ...settings.mirrorDisabled,
    ...beta33DeadDowngradeMirrorIds,
  ];
  settings.accelRouteDisabled = [
    ...settings.accelRouteDisabled,
    ...beta33DeadDowngradeMirrorIds,
  ];
  return true;
}

/// beta34 观察池默认开启迁移 V5（用户定版：增加更多默认
/// 开启的镜像）：观察池线路默认开启入池、探活门控转正；
/// 老用户关闭名单里的观察线若无手动关闭记录则重开，
/// 手动关过的保留。新增 B 级线路靠 fromJson 新线路口径
/// 默认开启。
bool migrateMirrorPoolBeta34(
  AppSettings settings, {
  required bool hadStoredSettings,
}) {
  if (settings.accelPoolV5Applied) return false;
  settings.accelPoolV5Applied = true;
  if (!hadStoredSettings) return true;
  settings.mirrorDisabled = [
    for (final id in settings.mirrorDisabled)
      if (!watchPoolMirrorIds.contains(id) ||
          settings.mirrorUserDisabled.contains(id))
        id,
  ];
  return true;
}

/// beta9 扩池迁移曾清关闭名单、把用户手动关闭的加速/镜像
/// 线路重新开启且无法还原（找茬 P1-4）：是否在更新引导页
/// 一次性明示（纯逻辑可单测）。只在更新引导（已有设置、
/// 版本变化）且还没看过时明示；全新安装/已看过不重复
/// 打扰。明示后由引导页完成/跳过时置
/// [AppSettings.accelReopenNoticeShown] 并持久化，中途杀
/// 进程未完成则下次仍明示，不假装看过。
bool shouldShowAccelReopenNotice(
  AppSettings settings, {
  required bool onboardingForUpdate,
}) => onboardingForUpdate && !settings.accelReopenNoticeShown;

/// 150 镜像默认开启迁移（用户 2026-12-27 定版）：老用户
/// 关闭名单里非手动关闭的内置镜像全部重开（手动关过的
/// 保留，设置可关）；死线 ghfast.top 默认关不重开。
bool migrateMirrorPool150(
  AppSettings settings, {
  required bool hadStoredSettings,
}) {
  if (settings.mirrorPool150Applied) return false;
  settings.mirrorPool150Applied = true;
  if (!hadStoredSettings) return true;
  settings.mirrorDisabled = [
    for (final id in settings.mirrorDisabled)
      if (defaultMirrorDisabled.contains(id) ||
          settings.mirrorUserDisabled.contains(id))
        id,
  ];
  return true;
}
