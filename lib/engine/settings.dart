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

import 'models.dart' show safeBool, safeDouble, safeInt, safeStr;
import 'update_logic.dart';

class AppSettings {
  AppSettings({
    this.themeMode = 'system', // system / light / dark
    this.seedColor = 0xFF0A84FF,
    this.colorStyle = 'vivid', // vivid / tinted / soft / monochrome
    this.glass = 1, // 0 关 / 1 standard / 2 ultra
    this.reduceMotion = false,
    this.maxTextScale = 1.5,
    this.haptics = true,
    this.separateSearchButton = false, // 搜索独立圆形按钮在 Dock 旁
    this.defaultTab = 0, // 0发现 1搜索 2已装 3收藏 4设置
    this.defaultCategory = 0, // 0推荐 1趋势 2最新 3最受欢迎
    this.targetArch = TargetArch.arm64,
    this.autoRecognize = true,
    this.autoCheckUpdates = true,
    this.autoInstall = true,
    this.installMethod = 'auto', // auto/system/root/shizuku/dhizuku/thirdParty
    List<String>? installPriority,
    this.thirdPartyInstallerPackage = '',
    this.thirdPartyInstallerLabel = '',
    this.mirrorEnabled = false,
    this.mirrorId = '',
    this.mirrorName = '',
    this.mirrorTemplate = '',
    this.frameDiagnostics = false, // 帧率诊断开关，默认关（关时零采集）
    this.showSearchTab = true,
    this.showLibraryTab = true,
    this.showFavoritesTab = true,
    this.showAboutTab = true,
    this.mirrorAutoSwitch = true, // 镜像失败自动切换，默认开
    this.preloadEnabled = true, // 预加载下一页/其他分类/头像，默认开
    this.preloadPages = 1, // 预加载页数 1~3
    this.downloadThreads = 16, // 下载连接数 1~32，默认 16（lhj 定）
    this.backgroundAutoUpdate = false, // 后台自动下载安装，默认关
    this.useBuiltInBrowser = true, // 内置浏览器默认开，关则跳系统浏览器
    this.iconFrameMode = 1, // 图标框 0关闭 1默认 2极其明显
    this.iconFrameColor = 0, // 0跟随主题，其余 ARGB
    List<String>? pickOrder,
  }) : installPriority = (installPriority == null || installPriority.isEmpty)
           ? List.of(defaultInstallPriority)
           : [
               ...{...installPriority.where(defaultInstallPriority.contains)},
               ...defaultInstallPriority.where(
                 (c) => !installPriority.contains(c),
               ),
             ],
       pickOrder = (pickOrder == null || pickOrder.isEmpty)
           ? List.of(defaultPickOrder)
           : [
               ...{...pickOrder.where(pickCriteria.containsKey)},
               ...defaultPickOrder.where((c) => !pickOrder.contains(c)),
             ];

  String themeMode;
  int seedColor;
  String colorStyle;
  int glass;
  bool reduceMotion;
  double maxTextScale;
  bool haptics;
  bool separateSearchButton;
  int defaultTab;
  int defaultCategory;
  TargetArch targetArch;
  bool autoRecognize;
  bool autoCheckUpdates;
  bool autoInstall;
  String
  installMethod; // 安装方式：auto 自动（按优先级）/system/root/shizuku/dhizuku/thirdParty
  List<String> installPriority; // 自动安装优先级，默认 Root→Shizuku→Dhizuku→系统→第三方
  String thirdPartyInstallerPackage;
  String thirdPartyInstallerLabel;
  bool mirrorEnabled;
  String mirrorId;
  String mirrorName;
  String mirrorTemplate;
  bool frameDiagnostics;
  bool showSearchTab;
  bool showLibraryTab;
  bool showFavoritesTab;
  bool showAboutTab;
  bool mirrorAutoSwitch;
  bool preloadEnabled;
  int preloadPages;
  int downloadThreads;
  bool backgroundAutoUpdate;
  bool useBuiltInBrowser;
  int iconFrameMode;
  int iconFrameColor;
  List<String> pickOrder; // 安装选择顺序，默认自动

  /// 恢复个性化默认（不动功能开关与镜像）。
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
    showSearchTab = fresh.showSearchTab;
    showLibraryTab = fresh.showLibraryTab;
    showFavoritesTab = fresh.showFavoritesTab;
    showAboutTab = fresh.showAboutTab;
    defaultTab = fresh.defaultTab;
    defaultCategory = fresh.defaultCategory;
    iconFrameMode = fresh.iconFrameMode;
    iconFrameColor = fresh.iconFrameColor;
    preloadEnabled = fresh.preloadEnabled;
    preloadPages = fresh.preloadPages;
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
    'defaultTab': defaultTab,
    'defaultCategory': defaultCategory,
    'targetArch': targetArch.id,
    'autoRecognize': autoRecognize,
    'autoCheckUpdates': autoCheckUpdates,
    'autoInstall': autoInstall,
    'installMethod': installMethod,
    'installPriority': installPriority,
    'thirdPartyInstallerPackage': thirdPartyInstallerPackage,
    'thirdPartyInstallerLabel': thirdPartyInstallerLabel,
    'mirrorEnabled': mirrorEnabled,
    'mirrorId': mirrorId,
    'mirrorName': mirrorName,
    'mirrorTemplate': mirrorTemplate,
    'frameDiagnostics': frameDiagnostics,
    'showSearchTab': showSearchTab,
    'showLibraryTab': showLibraryTab,
    'showFavoritesTab': showFavoritesTab,
    'showAboutTab': showAboutTab,
    'mirrorAutoSwitch': mirrorAutoSwitch,
    'preloadEnabled': preloadEnabled,
    'preloadPages': preloadPages,
    'downloadThreads': downloadThreads,
    'backgroundAutoUpdate': backgroundAutoUpdate,
    'useBuiltInBrowser': useBuiltInBrowser,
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
      glass: (j['glass'] is num ? safeInt(j['glass']) : 1).clamp(0, 2),
      reduceMotion: safeBool(j['reduceMotion']),
      maxTextScale:
          (j['maxTextScale'] is num ? safeDouble(j['maxTextScale']) : 1.5)
              .clamp(1.0, 2.0),
      haptics: j['haptics'] is bool ? safeBool(j['haptics']) : true,
      separateSearchButton: safeBool(j['separateSearchButton']),
      defaultTab: safeInt(j['defaultTab']).clamp(0, 4),
      defaultCategory: safeInt(j['defaultCategory']).clamp(0, 4),
      targetArch: TargetArch.fromId(safeStr(j['targetArch'])),
      autoRecognize: j['autoRecognize'] is bool
          ? safeBool(j['autoRecognize'])
          : true,
      autoCheckUpdates: j['autoCheckUpdates'] is bool
          ? safeBool(j['autoCheckUpdates'])
          : true,
      autoInstall: j['autoInstall'] is bool ? safeBool(j['autoInstall']) : true,
      installMethod: enumOr('installMethod', const [
        'auto',
        'system',
        'root',
        'shizuku',
        'dhizuku',
        'thirdParty',
      ], 'auto'),
      installPriority:
          (j['installPriority'] is List
                  ? j['installPriority'] as List
                  : const [])
              .whereType<String>()
              .where(defaultInstallPriority.contains)
              .toList(),
      thirdPartyInstallerPackage: safeStr(j['thirdPartyInstallerPackage']),
      thirdPartyInstallerLabel: safeStr(j['thirdPartyInstallerLabel']),
      mirrorEnabled: safeBool(j['mirrorEnabled']) && mirrorValid,
      mirrorId: safeStr(j['mirrorId']),
      mirrorName: safeStr(j['mirrorName']),
      mirrorTemplate: mirrorValid ? mirrorTemplate : '',
      frameDiagnostics: safeBool(j['frameDiagnostics']),
      showSearchTab: j['showSearchTab'] is bool
          ? safeBool(j['showSearchTab'])
          : true,
      showLibraryTab: j['showLibraryTab'] is bool
          ? safeBool(j['showLibraryTab'])
          : true,
      showFavoritesTab: j['showFavoritesTab'] is bool
          ? safeBool(j['showFavoritesTab'])
          : true,
      showAboutTab: j['showAboutTab'] is bool
          ? safeBool(j['showAboutTab'])
          : true,
      mirrorAutoSwitch: j['mirrorAutoSwitch'] is bool
          ? safeBool(j['mirrorAutoSwitch'])
          : true,
      preloadEnabled: j['preloadEnabled'] is bool
          ? safeBool(j['preloadEnabled'])
          : true,
      preloadPages: (j['preloadPages'] is num ? safeInt(j['preloadPages']) : 1)
          .clamp(1, 3),
      downloadThreads:
          (j['downloadThreads'] is num ? safeInt(j['downloadThreads']) : 16)
              .clamp(1, 32),
      backgroundAutoUpdate: safeBool(j['backgroundAutoUpdate']),
      useBuiltInBrowser: j['useBuiltInBrowser'] is bool
          ? safeBool(j['useBuiltInBrowser'])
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
const seedColorPresets = <({int color, String name})>[
  (color: 0xFF0A84FF, name: '蓝'),
  (color: 0xFF5E9BD6, name: '雾蓝'),
  (color: 0xFF30D158, name: '绿'),
  (color: 0xFFFF9F0A, name: '橙'),
  (color: 0xFFFF375F, name: '粉'),
  (color: 0xFFBF5AF2, name: '紫'),
  (color: 0xFF64D2FF, name: '青'),
  (color: 0xFF8E8E93, name: '灰'),
];

/// 自动安装默认优先级（lhj 定）：Root → Shizuku → Dhizuku → 系统安装器 → 第三方。
const defaultInstallPriority = <String>[
  'root',
  'shizuku',
  'dhizuku',
  'system',
  'thirdParty',
];

const installMethodLabels = <String, String>{
  'auto': '自动（按优先级）',
  'root': 'Root 静默',
  'shizuku': 'Shizuku 静默',
  'dhizuku': 'Dhizuku 静默',
  'system': '系统安装器',
  'thirdParty': '第三方安装器',
};
