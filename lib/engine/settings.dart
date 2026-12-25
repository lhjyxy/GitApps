// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps 设置模型（持久化 JSON，全部做实、即时生效、无假开关）。
///
/// 个性化映射（预览版2 九项 → UI2 真参数，逐项核过）：
/// - 标签栏高度：prism_ui NavigationDock 无高度参数 → 砍（不留假滑杆）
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

import 'accelerator.dart';
import 'l10n.dart';

import 'mirrors.dart';
import 'models.dart' show safeBool, safeDouble, safeInt, safeStr;
import 'translate.dart'
    show defaultTranslateEngineOrder, translateTargetOptions;
import 'update_logic.dart';

class AppSettings {
  AppSettings({
    this.themeMode = 'system', // system / light / dark / pureBlack（纯黑）
    this.seedColor = 0xFF0A84FF,
    this.colorStyle = 'vivid', // vivid / tinted / soft / monochrome
    this.glass = 1, // 0 关 / 1 standard / 2 ultra / 3 全局液态玻璃（所有可点击与卡片全玻璃）
    this.reduceMotion = false,
    this.maxTextScale = 1.5,
    this.haptics = true,
    this.separateSearchButton = false, // 搜索独立圆形按钮在 Dock 旁
    this.separateSearchSide = 'right', // 独立搜索按钮位置 left/right，默认右
    this.defaultTab = 0, // 0发现 1搜索 2已装 3收藏 4设置
    this.defaultCategory = 0, // 0推荐 1趋势 2最新 3最受欢迎
    this.targetArch = TargetArch.arm64,
    this.downloadPlatform = DownloadPlatform.ios, // 下载包系统，iOS 版默认 iOS
    this.autoRecognize = false, // iOS 读不到已装列表，不做自动识别
    this.versionNameAutoAssociate =
        false, // 版本+下载名称双相同自动关联，默认关（lhj 2026-12-25 定版）
    this.autoCheckUpdates = true,
    this.hideUpdateHints = false, // 关闭所有更新提示（只在记录页显示可更新），默认关
    this.autoInstall = true,
    this.installMethod =
        'auto', // auto/inApp/certificate/trollStore/container/share（iOS 五种）
    this.hasTrollStore = false, // 用户自报已装巨魔（系统检测不了）
    this.isJailbroken = false, // 用户自报已越狱
    this.anisetteSource = 'auto', // auto/remote/local
    this.loopbackBranch = 'auto', // auto/localDevVpn/wireGuard/proxyReflect
    this.ppqRandomPrefix = true, // 证书安装随机前缀规避 PPQ，默认开
    this.expiryReminder = true, // 续签到期本地通知，默认开
    this.liveActivities = false, // 灵动岛 Live Activities 默认关闭（lhj 定版），用户可开可关
    this.biometricLock = false, // Face ID/Touch ID 锁证书与账号操作，默认关
    List<String>? installPriority,
    this.mirrorEnabled = true, // 下载镜像默认打开（lhj 2026-12-25 定版，设置/引导页可关）
    this.mirrorDefaultApplied = true, // 镜像默认开一次性迁移标记，防关后被顶回
    this.threadsDefaultApplied = true, // 默认 32 线程一次性迁移标记
    this.mirrorId = '',
    this.mirrorName = '',
    this.mirrorTemplate = '',
    List<String>? mirrorOrder,
    List<String>? mirrorDisabled,
    List<String>? mirrorUserDisabled,
    this.frameDiagnostics = false, // 帧率诊断开关，默认关（关时零采集）
    this.showSearchTab = true,
    this.showHomeSearchBox = true, // 首页上方搜索框，默认开可关
    this.hideInstalledHome = false, // 首页隐藏已记录应用，默认关（lhj 2026-12-25）
    this.hideInstalledSearch = false, // 搜索页隐藏已记录应用，默认关，与首页单独开关
    this.showLibraryTab = true,
    this.showFavoritesTab = true,
    this.showAboutTab = true,
    this.tabBarSelectedLabelOnly = false, // 仅选中标签显示文字，默认关（lhj 2026-12-25）
    this.tabBarIconOnly = false, // 仅图标标签栏，默认关，与仅选中互斥
    this.tabBarAutoCollapse = false, // 滚动时收起标签栏，默认关
    this.tabBarCompact = false, // 紧凑标签栏（整体缩小），默认关
    this.mirrorAutoSwitch = true, // 镜像失败自动切换，默认开
    this.accelEnabled = true, // GitHub 加速总开关，默认开（lhj v1.5.1.1 定版，引导页可关）
    this.accelMode = accelModeFull, // 默认全部加速（全局模式，含登录）；safe 安全档可在设置改
    this.accelFullAck = true, // 默认全局已在引导页明示可关闭；手动切全部加速仍弹风险确认
    this.accelDefaultApplied = true, // v1.5.1.1 默认开+全局一次性迁移标记，防重复强制
    this.accelPoolV2Applied = true, // 旧扩池迁移标记（清关闭名单口径，已被 V3 取代，保留兼容）
    this.accelPoolV3Applied = true, // 扩池保留用户关闭名单迁移标记（找茬 P1-5）
    this.accelReopenNoticeShown =
        true, // 迁移重开线路一次性明示已看标记（找茬 P1-4）；全新安装默认已看不打扰，旧存档缺字段待明示
    this.accelCustomTemplate = '', // 自填加速地址模板（https）
    this.accelManualRouteId = '', // 手动指定线路，空=自动选线
    List<String>? accelRouteOrder,
    List<String>? accelRouteDisabled,
    List<String>? accelRouteUserDisabled,
    this.accelServiceAddresses = const {},
    this.searchMirrorAuto = true, // 搜索无结果/联网失败自动切镜像，默认开
    this.loadFailureWaitSeconds = 5, // 加载瞬时失败先重试，至少等这么久再报失败
    this.preloadEnabled = true, // 预加载下一页/其他分类/头像，默认开
    this.preloadPages = 1, // 预加载页数 1~3
    this.downloadThreads = 32, // 下载连接数 1~128，默认 32（lhj 2026-12-25 定版）
    this.backgroundAutoUpdate = false, // 后台自动下载安装，默认关
    this.useBuiltInBrowser = true, // 内置浏览器默认开，关则跳系统浏览器
    this.translationSearch = true, // 翻译搜索（自动翻译分项，默认开）
    this.browserTranslate = true, // 浏览器网页自动翻译（默认开，菜单可关）
    this.autoTranslate = true, // 自动翻译总开关（默认开）
    this.autoTranslateCards = true, // 列表卡片简介自动翻译
    this.autoTranslateDetail = true, // 详情简介自动翻译
    this.autoTranslateNotes = true, // 更新内容自动翻译
    this.autoTranslateTopics = false, // 主题标签翻译默认关（详情页可手动翻译标签）
    this.tabBarTranslate = false, // 顶栏翻译按钮状态：标签页卡片简介翻译，默认关
    List<String>? translateEngineOrder,
    List<String>? translateEngineDisabled,
    this.language = 'system', // system + uiLanguageSettingValues 全部语种
    this.translateTarget =
        'auto', // auto/zh-CN/en/ja/… 见 translateTargetOptions
    this.onboardingDone = false, // 启动引导5页完成标记
    this.iconFrameMode = 1, // 图标框 0关闭 1默认 2极其明显
    this.iconFrameColor = 0, // 0跟随主题，其余 ARGB
    List<String>? pickOrder,
  }) : mirrorOrder = _normalizeMirrorOrder(mirrorOrder, mirrorId),
       mirrorDisabled = mirrorDisabled == null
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
       translateEngineOrder =
           (translateEngineOrder == null || translateEngineOrder.isEmpty)
           ? List.of(defaultTranslateEngineOrder)
           : [
               ...{
                 ...translateEngineOrder.where(
                   defaultTranslateEngineOrder.contains,
                 ),
               },
               ...defaultTranslateEngineOrder.where(
                 (c) => !translateEngineOrder.contains(c),
               ),
             ],
       translateEngineDisabled = [
         ...{
           ...(translateEngineDisabled ?? const <String>[]).where(
             defaultTranslateEngineOrder.contains,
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
       accelRouteDisabled = accelRouteDisabled == null
           ? List.of(defaultAccelRouteDisabled)
           : [
               ...{...accelRouteDisabled},
             ],
       mirrorUserDisabled = [
         ...{
           ...(mirrorUserDisabled ?? const <String>[]).where(
             defaultMirrorOrder.contains,
           ),
         },
       ],
       accelRouteUserDisabled = [
         ...{...(accelRouteUserDisabled ?? const <String>[])},
       ];

  String themeMode;
  int seedColor;
  String colorStyle;
  int glass;
  bool reduceMotion;
  double maxTextScale;
  bool haptics;
  bool separateSearchButton;
  String separateSearchSide; // left / right
  int defaultTab;
  int defaultCategory;
  TargetArch targetArch;
  DownloadPlatform downloadPlatform; // 下载包系统，默认 iOS
  bool autoRecognize;
  bool versionNameAutoAssociate; // 历史/最新版本与已装相同且下载详情名称相同时自动关联，默认关
  bool autoCheckUpdates;
  bool hideUpdateHints;
  bool autoInstall;
  String
  installMethod; // iOS 安装方式：auto/inApp/certificate/trollStore/container/share
  bool hasTrollStore;
  bool isJailbroken;
  String anisetteSource;
  String loopbackBranch;
  bool ppqRandomPrefix;
  bool expiryReminder;
  bool liveActivities;
  bool biometricLock;
  List<String> installPriority; // 自动安装优先级，默认 应用内→证书→巨魔/越狱→容器→分享
  bool mirrorEnabled;
  bool mirrorDefaultApplied;
  bool threadsDefaultApplied;
  String mirrorId;
  String mirrorName;
  String mirrorTemplate;
  List<String> mirrorOrder; // 镜像优先级（下载+搜索共用，点按上移）
  List<String> mirrorDisabled; // 已关闭的镜像 id（下载+搜索镜像池共用）
  List<String> mirrorUserDisabled; // 用户手动关闭的镜像 id（迁移永不重开，P1-5）
  bool frameDiagnostics;
  bool showSearchTab;
  bool showHomeSearchBox;
  bool hideInstalledHome;
  bool hideInstalledSearch;
  bool showLibraryTab;
  bool showFavoritesTab;
  bool showAboutTab;
  bool tabBarSelectedLabelOnly;
  bool tabBarIconOnly;
  bool tabBarAutoCollapse;
  bool tabBarCompact;
  bool mirrorAutoSwitch;
  bool accelEnabled;
  String accelMode;
  bool accelFullAck;
  bool accelDefaultApplied;
  bool accelPoolV2Applied;
  bool accelPoolV3Applied;
  bool accelReopenNoticeShown; // 迁移重开线路明示已看（一次性，P1-4）
  String accelCustomTemplate;
  String accelManualRouteId;
  List<String> accelRouteOrder; // 加速优先级，默认免注册稳定组在前
  List<String> accelRouteDisabled; // 加速线路单独关闭名单
  List<String> accelRouteUserDisabled; // 用户手动关闭的加速线路 id（迁移永不重开，P1-5）
  Map<String, String> accelServiceAddresses; // 需注册自建服务地址
  bool searchMirrorAuto;
  int loadFailureWaitSeconds; // 0~30 秒，默认 5；0=失败立即显示
  bool preloadEnabled;
  int preloadPages;
  int downloadThreads;
  bool backgroundAutoUpdate;
  bool useBuiltInBrowser;
  bool translationSearch;
  bool browserTranslate;
  bool autoTranslate;
  bool autoTranslateCards;
  bool autoTranslateDetail;
  bool autoTranslateNotes;
  bool autoTranslateTopics;
  bool tabBarTranslate;
  List<String> translateEngineOrder; // 翻译引擎顺序，默认必应→有道→微软→Google→…
  List<String> translateEngineDisabled; // 已关闭的翻译引擎
  String language;
  String translateTarget; // 翻译目标语种，auto=跟随界面/系统
  bool onboardingDone;
  int iconFrameMode;
  int iconFrameColor;
  List<String> pickOrder; // 安装选择顺序，默认自动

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

  /// 恢复个性化默认（不动收藏/识别等数据；加速按定版默认开+全部加速）。
  void resetPersonalization() {
    final fresh = AppSettings();
    themeMode = fresh.themeMode;
    seedColor = fresh.seedColor;
    colorStyle = fresh.colorStyle;
    glass = fresh.glass;
    reduceMotion = fresh.reduceMotion;
    maxTextScale = fresh.maxTextScale;
    haptics = fresh.haptics;
    separateSearchButton = fresh.separateSearchButton;
    separateSearchSide = fresh.separateSearchSide;
    showSearchTab = fresh.showSearchTab;
    showHomeSearchBox = fresh.showHomeSearchBox;
    hideInstalledHome = fresh.hideInstalledHome;
    hideInstalledSearch = fresh.hideInstalledSearch;
    showLibraryTab = fresh.showLibraryTab;
    showFavoritesTab = fresh.showFavoritesTab;
    showAboutTab = fresh.showAboutTab;
    tabBarSelectedLabelOnly = fresh.tabBarSelectedLabelOnly;
    tabBarIconOnly = fresh.tabBarIconOnly;
    tabBarAutoCollapse = fresh.tabBarAutoCollapse;
    tabBarCompact = fresh.tabBarCompact;
    defaultTab = fresh.defaultTab;
    defaultCategory = fresh.defaultCategory;
    iconFrameMode = fresh.iconFrameMode;
    iconFrameColor = fresh.iconFrameColor;
    preloadEnabled = fresh.preloadEnabled;
    preloadPages = fresh.preloadPages;
    // 恢复默认加速回默认开+全部加速（lhj v1.5.1.1 定版）。
    accelEnabled = fresh.accelEnabled;
    accelMode = fresh.accelMode;
    accelFullAck = fresh.accelFullAck;
    accelDefaultApplied = fresh.accelDefaultApplied;
    accelPoolV2Applied = fresh.accelPoolV2Applied;
    accelPoolV3Applied = fresh.accelPoolV3Applied;
    // 恢复默认是用户显式动作，不重新弹迁移重开明示。
    accelReopenNoticeShown = fresh.accelReopenNoticeShown;
    accelCustomTemplate = fresh.accelCustomTemplate;
    accelManualRouteId = fresh.accelManualRouteId;
    accelRouteOrder = List.of(fresh.accelRouteOrder);
    accelRouteDisabled = List.of(fresh.accelRouteDisabled);
    // 恢复默认是用户显式动作：手动关闭记录随之清掉，
    // 之后再手动关的重新记录、迁移仍不重开。
    accelRouteUserDisabled = List.of(fresh.accelRouteUserDisabled);
    accelServiceAddresses = Map.of(fresh.accelServiceAddresses);
  }

  Map<String, Object?> toJson() => {
    'themeMode': themeMode,
    'seedColor': seedColor,
    'colorStyle': colorStyle,
    'glass': glass,
    'reduceMotion': reduceMotion,
    'maxTextScale': maxTextScale,
    'haptics': haptics,
    'separateSearchButton': separateSearchButton,
    'separateSearchSide': separateSearchSide,
    'defaultTab': defaultTab,
    'defaultCategory': defaultCategory,
    'targetArch': targetArch.id,
    'downloadPlatform': downloadPlatform.id,
    'autoRecognize': autoRecognize,
    'versionNameAutoAssociate': versionNameAutoAssociate,
    'autoCheckUpdates': autoCheckUpdates,
    'hideUpdateHints': hideUpdateHints,
    'autoInstall': autoInstall,
    'installMethod': installMethod,
    'hasTrollStore': hasTrollStore,
    'isJailbroken': isJailbroken,
    'anisetteSource': anisetteSource,
    'loopbackBranch': loopbackBranch,
    'ppqRandomPrefix': ppqRandomPrefix,
    'expiryReminder': expiryReminder,
    'liveActivities': liveActivities,
    'biometricLock': biometricLock,
    'installPriority': installPriority,
    'mirrorEnabled': mirrorEnabled,
    'mirrorDefaultApplied': mirrorDefaultApplied,
    'threadsDefaultApplied': threadsDefaultApplied,
    'mirrorId': mirrorId,
    'mirrorName': mirrorName,
    'mirrorTemplate': mirrorTemplate,
    'mirrorOrder': mirrorOrder,
    'mirrorDisabled': mirrorDisabled,
    'mirrorUserDisabled': mirrorUserDisabled,
    'frameDiagnostics': frameDiagnostics,
    'showSearchTab': showSearchTab,
    'showHomeSearchBox': showHomeSearchBox,
    'hideInstalledHome': hideInstalledHome,
    'hideInstalledSearch': hideInstalledSearch,
    'showLibraryTab': showLibraryTab,
    'showFavoritesTab': showFavoritesTab,
    'showAboutTab': showAboutTab,
    'tabBarSelectedLabelOnly': tabBarSelectedLabelOnly,
    'tabBarIconOnly': tabBarIconOnly,
    'tabBarAutoCollapse': tabBarAutoCollapse,
    'tabBarCompact': tabBarCompact,
    'mirrorAutoSwitch': mirrorAutoSwitch,
    'accelEnabled': accelEnabled,
    'accelMode': accelMode,
    'accelFullAck': accelFullAck,
    'accelDefaultApplied': accelDefaultApplied,
    'accelPoolV2Applied': accelPoolV2Applied,
    'accelPoolV3Applied': accelPoolV3Applied,
    'accelReopenNoticeShown': accelReopenNoticeShown,
    'accelCustomTemplate': accelCustomTemplate,
    'accelManualRouteId': accelManualRouteId,
    'accelRouteOrder': accelRouteOrder,
    'accelRouteDisabled': accelRouteDisabled,
    'accelRouteUserDisabled': accelRouteUserDisabled,
    'accelServiceAddresses': accelServiceAddresses,
    'searchMirrorAuto': searchMirrorAuto,
    'loadFailureWaitSeconds': loadFailureWaitSeconds,
    'preloadEnabled': preloadEnabled,
    'preloadPages': preloadPages,
    'downloadThreads': downloadThreads,
    'backgroundAutoUpdate': backgroundAutoUpdate,
    'useBuiltInBrowser': useBuiltInBrowser,
    'translationSearch': translationSearch,
    'browserTranslate': browserTranslate,
    'autoTranslate': autoTranslate,
    'autoTranslateCards': autoTranslateCards,
    'autoTranslateDetail': autoTranslateDetail,
    'autoTranslateNotes': autoTranslateNotes,
    'autoTranslateTopics': autoTranslateTopics,
    'tabBarTranslate': tabBarTranslate,
    'translateEngineOrder': translateEngineOrder,
    'translateEngineDisabled': translateEngineDisabled,
    'language': language,
    'translateTarget': translateTarget,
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
    final mirrorValid =
        mirrorTemplate.startsWith('https://') ||
        mirrorTemplate.startsWith('http://');
    return AppSettings(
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
      glass: (j['glass'] is num ? safeInt(j['glass']) : 1).clamp(0, 3),
      reduceMotion: safeBool(j['reduceMotion']),
      maxTextScale:
          (j['maxTextScale'] is num ? safeDouble(j['maxTextScale']) : 1.5)
              .clamp(1.0, 2.0),
      haptics: j['haptics'] is bool ? safeBool(j['haptics']) : true,
      separateSearchButton: safeBool(j['separateSearchButton']),
      // 旧数据无字段/坏值一律默认右侧（原固定位置），不丢原布局。
      separateSearchSide: enumOr('separateSearchSide', const [
        'left',
        'right',
      ], 'right'),
      defaultTab: safeInt(j['defaultTab']).clamp(0, 4),
      defaultCategory: safeInt(j['defaultCategory']).clamp(0, 4),
      targetArch: TargetArch.arm64, // iOS 真机固定 arm64，旧配置不带入其他架构
      // 下载包系统默认 iOS：缺字段/坏值回落 iOS，用户选过其它系统持久化保留。
      downloadPlatform: DownloadPlatform.fromId(safeStr(j['downloadPlatform'])),
      autoRecognize: false, // iOS 系统不允许读取已装列表
      // 版本+下载名称自动关联默认关：旧数据无字段/坏值一律关，
      // 只有用户在设置/引导页明确打开才生效（导入配置同口径）。
      versionNameAutoAssociate: safeBool(j['versionNameAutoAssociate']),
      autoCheckUpdates: j['autoCheckUpdates'] is bool
          ? safeBool(j['autoCheckUpdates'])
          : true,
      hideUpdateHints: safeBool(j['hideUpdateHints']),
      autoInstall: j['autoInstall'] is bool ? safeBool(j['autoInstall']) : true,
      installMethod: enumOr('installMethod', const [
        'auto',
        'inApp',
        'certificate',
        'trollStore',
        'container',
        'share',
      ], 'auto'),
      hasTrollStore: safeBool(j['hasTrollStore']),
      isJailbroken: safeBool(j['isJailbroken']),
      anisetteSource: enumOr('anisetteSource', const [
        'auto',
        'remote',
        'local',
      ], 'auto'),
      loopbackBranch: enumOr('loopbackBranch', const [
        'auto',
        'localDevVpn',
        'wireGuard',
        'proxyReflect',
      ], 'auto'),
      ppqRandomPrefix: j['ppqRandomPrefix'] is bool
          ? safeBool(j['ppqRandomPrefix'])
          : true,
      expiryReminder: j['expiryReminder'] is bool
          ? safeBool(j['expiryReminder'])
          : true,
      // 灵动岛默认关闭：旧数据无字段一律关，只有用户明确开启才生效。
      liveActivities: safeBool(j['liveActivities']),
      biometricLock: safeBool(j['biometricLock']),
      installPriority:
          (j['installPriority'] is List
                  ? j['installPriority'] as List
                  : const [])
              .whereType<String>()
              .where(defaultInstallPriority.contains)
              .toList(),
      // 下载镜像默认打开：字段缺失（旧版/全新）按开；
      // 显式关过尊重选择。模板为空时由首个已开启镜像
      // 填充（_applyMirrorConfig），模板畸形才判关。
      mirrorEnabled: j['mirrorEnabled'] is bool
          ? safeBool(j['mirrorEnabled']) &&
                (mirrorValid || mirrorTemplate.isEmpty)
          : true,
      mirrorDefaultApplied: safeBool(j['mirrorDefaultApplied']),
      threadsDefaultApplied: safeBool(j['threadsDefaultApplied']),
      mirrorId: safeStr(j['mirrorId']),
      mirrorName: safeStr(j['mirrorName']),
      mirrorTemplate: mirrorValid ? mirrorTemplate : '',
      mirrorOrder:
          (j['mirrorOrder'] is List ? j['mirrorOrder'] as List : const [])
              .whereType<String>()
              .where(defaultMirrorOrder.contains)
              .toList(),
      // 缺字段（旧数据）传 null 走默认关闭组；显式空数组=全部开启。
      mirrorDisabled: j['mirrorDisabled'] is List
          ? (j['mirrorDisabled'] as List)
                .whereType<String>()
                .where(defaultMirrorOrder.contains)
                .toList()
          : null,
      frameDiagnostics: safeBool(j['frameDiagnostics']),
      showSearchTab: j['showSearchTab'] is bool
          ? safeBool(j['showSearchTab'])
          : true,
      showHomeSearchBox: j['showHomeSearchBox'] is bool
          ? safeBool(j['showHomeSearchBox'])
          : true,
      hideInstalledHome: safeBool(j['hideInstalledHome']),
      hideInstalledSearch: safeBool(j['hideInstalledSearch']),
      showLibraryTab: j['showLibraryTab'] is bool
          ? safeBool(j['showLibraryTab'])
          : true,
      showFavoritesTab: j['showFavoritesTab'] is bool
          ? safeBool(j['showFavoritesTab'])
          : true,
      showAboutTab: j['showAboutTab'] is bool
          ? safeBool(j['showAboutTab'])
          : true,
      // 标签栏显示模式默认全关：旧数据无字段/坏值一律关；
      // 仅图标与仅选中同时为真（导入/手改）时仅图标优先，
      // 仅选中归一为关，避免两个开关互相打架。
      tabBarSelectedLabelOnly:
          safeBool(j['tabBarSelectedLabelOnly']) &&
          !safeBool(j['tabBarIconOnly']),
      tabBarIconOnly: safeBool(j['tabBarIconOnly']),
      tabBarAutoCollapse: safeBool(j['tabBarAutoCollapse']),
      tabBarCompact: safeBool(j['tabBarCompact']),
      mirrorAutoSwitch: j['mirrorAutoSwitch'] is bool
          ? safeBool(j['mirrorAutoSwitch'])
          : true,
      // v1.5.1.1 定版默认开+全部加速：字段缺失（更早版本/全新）
      // 按默认开全局；字段已存在则尊重用户在引导页/设置里的选择，
      // 关了不被默认值顶回来。全部加速仍须带确认标记才生效：
      // 显式 full 但缺确认一律回安全档，防导入/手改绕过确认。
      accelEnabled: j['accelEnabled'] is bool
          ? safeBool(j['accelEnabled'])
          : true,
      accelMode: j['accelMode'] == null
          ? accelModeFull
          : (safeStr(j['accelMode']) == accelModeFull &&
                safeBool(j['accelFullAck']))
          ? accelModeFull
          : accelModeSafe,
      accelFullAck: j['accelFullAck'] is bool
          ? safeBool(j['accelFullAck'])
          : true,
      accelDefaultApplied: safeBool(j['accelDefaultApplied']),
      accelPoolV2Applied: safeBool(j['accelPoolV2Applied']),
      accelPoolV3Applied: safeBool(j['accelPoolV3Applied']),
      // 迁移重开明示（P1-4）：旧存档/旧备份缺字段=还没看过，
      // 更新引导页一次性明示；全新安装空存档不打扰；已看过
      // 以显式字段持久化，之后不再重复弹。
      accelReopenNoticeShown: j['accelReopenNoticeShown'] is bool
          ? safeBool(j['accelReopenNoticeShown'])
          : j.isEmpty,
      mirrorUserDisabled:
          (j['mirrorUserDisabled'] is List
                  ? (j['mirrorUserDisabled'] as List)
                  : const [])
              .whereType<String>()
              .toList(),
      accelRouteUserDisabled:
          (j['accelRouteUserDisabled'] is List
                  ? (j['accelRouteUserDisabled'] as List)
                  : const [])
              .whereType<String>()
              .toList(),
      accelCustomTemplate:
          isValidAccelTemplate(safeStr(j['accelCustomTemplate']))
          ? safeStr(j['accelCustomTemplate']).trim()
          : '',
      accelManualRouteId: safeStr(j['accelManualRouteId']),
      accelRouteOrder:
          (j['accelRouteOrder'] is List
                  ? j['accelRouteOrder'] as List
                  : const [])
              .whereType<String>()
              .toList(),
      accelRouteDisabled: j['accelRouteDisabled'] is List
          ? (j['accelRouteDisabled'] as List).whereType<String>().toList()
          : null,
      accelServiceAddresses: {
        for (final e
            in (j['accelServiceAddresses'] is Map
                    ? (j['accelServiceAddresses'] as Map)
                    : const {})
                .entries)
          if (e.key is String &&
              e.value is String &&
              isValidAccelTemplate(e.value as String))
            e.key as String: (e.value as String).trim(),
      },
      searchMirrorAuto: j['searchMirrorAuto'] is bool
          ? safeBool(j['searchMirrorAuto'])
          : true,
      loadFailureWaitSeconds:
          (j['loadFailureWaitSeconds'] is num
                  ? safeInt(j['loadFailureWaitSeconds'])
                  : 5)
              .clamp(0, 30),
      preloadEnabled: j['preloadEnabled'] is bool
          ? safeBool(j['preloadEnabled'])
          : true,
      preloadPages: (j['preloadPages'] is num ? safeInt(j['preloadPages']) : 1)
          .clamp(1, 3),
      downloadThreads:
          (j['downloadThreads'] is num ? safeInt(j['downloadThreads']) : 32)
              .clamp(1, 128),
      backgroundAutoUpdate: safeBool(j['backgroundAutoUpdate']),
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
      // 标签翻译默认关：旧数据无字段按关，用户开过会以字段持久化。
      autoTranslateTopics: safeBool(j['autoTranslateTopics']),
      tabBarTranslate: safeBool(j['tabBarTranslate']),
      translateEngineOrder:
          (j['translateEngineOrder'] is List
                  ? j['translateEngineOrder'] as List
                  : const [])
              .whereType<String>()
              .where(defaultTranslateEngineOrder.contains)
              .toList(),
      translateEngineDisabled:
          (j['translateEngineDisabled'] is List
                  ? j['translateEngineDisabled'] as List
                  : const [])
              .whereType<String>()
              .where(defaultTranslateEngineOrder.contains)
              .toList(),
      language: enumOr('language', uiLanguageSettingValues, 'system'),
      translateTarget: enumOr(
        'translateTarget',
        translateTargetOptions.keys.toList(),
        'auto',
      ),
      onboardingDone: j['onboardingDone'] is bool
          ? safeBool(j['onboardingDone'])
          : true,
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

/// 自动安装默认优先级（iOS 组合设计）：应用内 → 证书 → 巨魔/越狱 → 容器 → 分享。
const defaultInstallPriority = <String>[
  'inApp',
  'certificate',
  'trollStore',
  'container',
  'share',
];

Map<String, String> get installMethodLabels => <String, String>{
  'auto': tr('自动（按优先级）', 'Auto (by priority)'),
  'inApp': tr('应用内安装', 'In-app install'),
  'certificate': tr('证书安装', 'Certificate install'),
  'trollStore': tr('巨魔/越狱安装', 'TrollStore / jailbreak'),
  'container': tr('容器运行', 'Container'),
  'share': tr('分享/下载', 'Share / download'),
};

/// 标签栏文字显示口径（纯函数，设置开关真生效的判定处）：
/// 仅图标时全部不显示文字；仅选中时只有选中项显示；都关时全显示。
/// 读屏名称不走这里（destination 的 semanticLabel 始终是真名）。
String tabBarDisplayLabel({
  required String label,
  required bool selected,
  required bool iconOnly,
  required bool selectedLabelOnly,
}) {
  if (iconOnly) return '';
  if (selectedLabelOnly && !selected) return '';
  return label;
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
/// 只开启新增默认开且用户没手动关过的线路，绝不清用户
/// 手动关闭名单。
/// - 未迁过 V3 的老用户：先把现有「默认开却关着」保守记为
///   用户手动关闭（历史无记录、无法区分旧默认与手动关闭，
///   按保留关闭名单处理），再按 [reopenDefaultOpenOnly]
///   只开启新增默认开且无手动关闭记录的线路；目录新增的
///   线路本就不在关闭名单里，天然默认开。V2 标记一并置真，
///   旧清名单迁移永不再跑。
/// - 全新安装：构造默认已是扩池后口径，只补标记。
/// - 之后用户在设置里手动关的线路记入 userDisabled 名单，
///   任何后续扩池迁移都不得重开（UI 开关须同步记录）。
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

/// 扩池迁移曾可能重开用户手动关闭的线路且无法还原时，
/// 是否在更新引导页一次性明示（纯逻辑可单测，找茬 P1-4）。
/// 只在更新引导（已有设置、版本变化）且还没看过时明示；
/// 全新安装/已看过不重复打扰。明示后由引导页完成/跳过时
/// 置 [AppSettings.accelReopenNoticeShown] 并持久化，中途
/// 杀进程未完成则下次仍明示，不假装看过。
bool shouldShowAccelReopenNotice(
  AppSettings settings, {
  required bool onboardingForUpdate,
}) => onboardingForUpdate && !settings.accelReopenNoticeShown;
