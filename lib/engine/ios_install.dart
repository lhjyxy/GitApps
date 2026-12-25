// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// iOS 安装纯逻辑：资产识别/挑包、五种安装方式决策链、协议 URL
/// 构造、IPA 预检。无平台通道依赖，全部可单元测试；真机行为
/// （跳转是否成功、工具是否已装）不在本文件假装判定。
///
/// 依据《GitApps-iOS安装组合设计-全情况覆盖-2026-12-25》：
/// 方式1 应用内安装（iOS 15+，免费账号 7 天/3 个）、方式2 证书
/// 安装（iOS 16+，约 1 年）、方式3 巨魔/越狱安装（巨魔 14.0–17.0，
/// 永久）、方式4 容器运行（iOS 15+，突破 3 个上限但不支持扩展/
/// 推送）、方式5 分享/下载（兜底）。场景矩阵 28 种情况的判定
/// 收敛在 [chooseInstallMethod]，失败降级顺序随结果一并给出。
library;

import 'models.dart';

// ---------------------------------------------------------------------------
// 版本号小工具
// ---------------------------------------------------------------------------

/// 解析 iOS 版本号为数字段（'17.0.1' → [17, 0, 1]）；解析不出
/// 返回空列表，调用方按「未知」处理，不假报。
List<int> parseIosVersion(String raw) {
  final parts = raw.trim().split('.');
  final out = <int>[];
  for (final p in parts) {
    final n = int.tryParse(p.trim());
    if (n == null || n < 0) return const [];
    out.add(n);
  }
  return out;
}

/// 比较两个 iOS 版本号：负=a 旧、0=等价、正=a 新；任一边解析
/// 不出返回 null（判不了）。
int? compareIosVersions(String a, String b) {
  final pa = parseIosVersion(a);
  final pb = parseIosVersion(b);
  if (pa.isEmpty || pb.isEmpty) return null;
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final av = i < pa.length ? pa[i] : 0;
    final bv = i < pb.length ? pb[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// [version] 是否不低于 [floor]；版本号未知时返回 false（不假承诺
/// 可用，低版本自动隐藏不可用方式并说明）。
bool iosVersionAtLeast(String version, String floor) {
  final cmp = compareIosVersions(version, floor);
  return cmp != null && cmp >= 0;
}

// ---------------------------------------------------------------------------
// 1. iOS 资产识别与挑包
// ---------------------------------------------------------------------------

/// Release 资产的 iOS 相关分类。
enum IosAssetKind {
  /// .ipa：可直接进入安装流程。
  ipa,

  /// .tipa：巨魔包（带完整权限），重签会丢权限，默认排在 .ipa 后，
  /// 巨魔路线时优先。
  tipa,

  /// .app.zip：需解压说明类——不能直接装，要先解压取出 .app 再
  /// 打包/分享，界面须明确说明，不冒充可装包。
  appZip,

  /// .apk：安卓包，iOS 不能装。
  apk,

  /// 其他（源码包、校验文件、.dmg 等）。
  other,
}

/// 按文件名分类资产（大小写不敏感）。
IosAssetKind classifyIosAsset(String name) {
  final lower = name.trim().toLowerCase();
  if (lower.endsWith('.app.zip')) return IosAssetKind.appZip;
  if (lower.endsWith('.tipa')) return IosAssetKind.tipa;
  if (lower.endsWith('.ipa')) return IosAssetKind.ipa;
  if (lower.endsWith('.apk')) return IosAssetKind.apk;
  return IosAssetKind.other;
}

/// 是否可直接进入 iOS 安装流程的资产：只认 .ipa/.tipa。
/// .app.zip 需解压说明，不算；.apk 不是 iOS 包。
bool isIosAsset(String name) {
  final kind = classifyIosAsset(name);
  return kind == IosAssetKind.ipa || kind == IosAssetKind.tipa;
}

/// 挑包结果：选中的资产 + 判定说明（UI 可见）；选不到时 [asset]
/// 为空、[reason] 说明原因（如只有 APK、只有 .app.zip），调用方
/// 列全部资产让用户手选，不许乱下。
class IosPickResult {
  const IosPickResult({
    this.asset,
    required this.reason,
    this.candidates = 0,
    this.onlyApk = false,
    this.appZipAsset,
  });

  final ReleaseAsset? asset;
  final String reason;

  /// 参与判定的 .ipa/.tipa 资产数。
  final int candidates;

  /// 资产里只有安卓 APK（无任何 iOS 相关包）：界面明确提示
  /// 「该版本没有 iOS 包」，不拿 APK 冒充。
  final bool onlyApk;

  /// 只有 .app.zip 时的那个资产（需解压说明类），供界面引导解压；
  /// 有可装包时为 null。
  final ReleaseAsset? appZipAsset;

  bool get found => asset != null;
  bool get needsUnzip => asset == null && appZipAsset != null;
}

bool _hasToken(String lowerName, String token) {
  final pattern = RegExp('(?<![a-z0-9])${RegExp.escape(token)}(?![a-z0-9])');
  return pattern.hasMatch(lowerName);
}

bool _anyToken(String lowerName, List<String> tokens) =>
    tokens.any((t) => _hasToken(lowerName, t));

/// 模拟器包：真机装不了，挑包时直接排除（只剩模拟器包时明确
/// 返回无可装包，不乱下）。
bool _isSimulatorName(String lower) =>
    _anyToken(lower, const ['simulator', 'sim', 'ios-simulator']) ||
    lower.contains('simulator');

/// 调试/预发布包标记：同档排后，正式包优先。
bool _isDebugLikeName(String lower) => _anyToken(lower, const [
  'debug',
  'beta',
  'alpha',
  'nightly',
  'snapshot',
  'preview',
  'canary',
  'dev',
  'rc',
]);

/// 架构档位：0=显式 arm64、1=通用包、2=无架构标记（按通用候选）、
/// 3=只有 32 位/模拟器架构（armv7/x86_64 等，真机不可装）。
int _iosArchRank(String lower) {
  final hasArm64 = _anyToken(lower, const ['arm64', 'arm64e', 'aarch64']);
  if (hasArm64) return 0;
  if (_anyToken(lower, const ['universal', 'all-arch', 'allarch', 'fat'])) {
    return 1;
  }
  final onlyLegacy = _anyToken(lower, const [
    'armv7',
    'armv7s',
    'arm32',
    'x86_64',
    'x86-64',
    'i386',
    'i686',
  ]);
  if (onlyLegacy) return 3;
  return 2;
}

/// 从 Release 资产列表挑最优 iOS 包。
///
/// 规则：只考虑 .ipa/.tipa；模拟器包与只有 32 位/模拟器架构的包
/// 排除；正式包优先于 debug/beta 等；架构 arm64 > 通用 > 无标记；
/// 默认 .ipa 优先于 .tipa（重签路线），[preferTrollStore] 时反过来
/// （巨魔路线保权限）；同档体积小者优先（体积为 0 排最后），
/// 最后按文件名定序保证结果稳定。
///
/// 只有 APK 时返回明确的无 iOS 包结果（[IosPickResult.onlyApk]）；
/// 只有 .app.zip 时返回需解压说明结果，不冒充可装。
IosPickResult pickIosAsset(
  List<ReleaseAsset> assets, {
  bool preferTrollStore = false,
}) {
  final iosAssets = assets.where((a) => isIosAsset(a.name)).toList();
  if (iosAssets.isEmpty) {
    final appZips = assets
        .where((a) => classifyIosAsset(a.name) == IosAssetKind.appZip)
        .toList();
    if (appZips.isNotEmpty) {
      return IosPickResult(
        reason: '该版本只有 .app.zip，需先解压取出应用再处理，不能直接安装',
        appZipAsset: appZips.first,
      );
    }
    final hasApk = assets.any(
      (a) => classifyIosAsset(a.name) == IosAssetKind.apk,
    );
    if (hasApk) {
      return const IosPickResult(
        reason: '该版本没有 iOS 安装包（.ipa/.tipa），不下载不兼容文件',
        onlyApk: true,
      );
    }
    return const IosPickResult(reason: '该版本没有 iOS 安装包（.ipa/.tipa）');
  }

  final usable = iosAssets.where((a) {
    final lower = a.name.toLowerCase();
    return !_isSimulatorName(lower) && _iosArchRank(lower) < 3;
  }).toList();
  if (usable.isEmpty) {
    return IosPickResult(
      reason: '该版本的 iOS 包只有模拟器/旧架构版本，真机无法安装，请手动选择或换历史版本',
      candidates: iosAssets.length,
    );
  }

  int tipaRank(ReleaseAsset a) {
    final isTipa = classifyIosAsset(a.name) == IosAssetKind.tipa;
    if (preferTrollStore) return isTipa ? 0 : 1;
    return isTipa ? 1 : 0;
  }

  usable.sort((a, b) {
    final la = a.name.toLowerCase();
    final lb = b.name.toLowerCase();
    final byFormal = (_isDebugLikeName(la) ? 1 : 0).compareTo(
      _isDebugLikeName(lb) ? 1 : 0,
    );
    if (byFormal != 0) return byFormal;
    final byArch = _iosArchRank(la).compareTo(_iosArchRank(lb));
    if (byArch != 0) return byArch;
    final byTipa = tipaRank(a).compareTo(tipaRank(b));
    if (byTipa != 0) return byTipa;
    final bySize = (a.size <= 0 ? 1 << 61 : a.size).compareTo(
      b.size <= 0 ? 1 << 61 : b.size,
    );
    if (bySize != 0) return bySize;
    return a.name.compareTo(b.name);
  });

  final chosen = usable.first;
  final lower = chosen.name.toLowerCase();
  final archText = switch (_iosArchRank(lower)) {
    0 => 'arm64 包',
    1 => '通用包',
    _ => '无架构标记，按通用包处理',
  };
  final kindText = classifyIosAsset(chosen.name) == IosAssetKind.tipa
      ? '巨魔包（.tipa）'
      : 'iOS 安装包';
  return IosPickResult(
    asset: chosen,
    reason: '$kindText，$archText',
    candidates: iosAssets.length,
  );
}

// ---------------------------------------------------------------------------
// 2. 五种安装方式与自动决策链
// ---------------------------------------------------------------------------

/// 五种安装方式（用户可见命名对齐安卓版习惯；id 为持久化值）。
enum InstallMethod {
  /// 方式1 应用内安装：Apple ID 登录+配对后下载→重签→安装→续签
  /// 全在手机完成；免费账号 7 天/3 个，付费账号约 1 年。iOS 15+。
  inApp('inApp', '应用内安装'),

  /// 方式2 证书安装：导入自备 .p12+描述文件机内重签，约 1 年
  /// 不限量。iOS 16+。
  certificate('certificate', '证书安装'),

  /// 方式3 巨魔/越狱安装：永久免续签、保留完整权限。
  /// 巨魔适用 iOS 14.0–17.0；已越狱走分享给 Lite/Filza。
  trollStore('trollStore', '巨魔/越狱安装'),

  /// 方式4 容器运行：分享到 LiveContainer，突破免费账号 3 个
  /// 上限；不支持扩展/推送。iOS 15+。
  container('container', '容器运行'),

  /// 方式5 分享/下载：分享给已装侧载工具、保存到文件、复制直链、
  /// 电脑端引导。永远可用的兜底。
  share('share', '分享/下载');

  const InstallMethod(this.id, this.label);
  final String id;
  final String label;

  /// 统一 id 与设置/界面一致（inApp/trollStore）；旧记录里的
  /// in_app/troll_store 别名继续认，续签不因改名走错方式。
  static InstallMethod fromId(String? id) => switch (id) {
    'in_app' => InstallMethod.inApp,
    'troll_store' => InstallMethod.trollStore,
    _ => values.firstWhere(
      (m) => m.id == id,
      orElse: () => InstallMethod.share,
    ),
  };
}

/// 可检测/已知的外部侧载工具。检测只是 canOpenURL 弱检测（只证明
/// 有应用能处理链接），文案不得写成「已安装某某」。
enum SideloadTool {
  trollStore('巨魔'),
  sideStore('SideStore'),
  altStore('AltStore'),
  liveContainer('LiveContainer'),
  feather('Feather'),
  eSign('ESign'),
  gBox('GBox'),
  scarlet('Scarlet');

  const SideloadTool(this.label);
  final String label;
}

/// 决策输入。全部由界面层如实填充：巨魔无法检测（与系统放大器
/// 同 scheme），只能用户自报；[hasTrollStore] 为 null 表示未知。
class InstallContext {
  const InstallContext({
    required this.iosVersion,
    this.hasTrollStore,
    this.isJailbroken = false,
    this.isPaired = false,
    this.loopbackReady = false,
    this.isLoggedInAppleId = false,
    this.willingToLoginAppleId = true,
    this.isPaidDeveloperAccount = false,
    this.freeSlotsFull = false,
    this.hasCertificate = false,
    this.certificateExpiredOrRevoked = false,
    this.detectedTools = const {},
    this.ipaHasExtensions = false,
    this.ipaNeedsPush = false,
    this.userPreference,
    this.hasComputer = false,
    this.hasEnoughStorage = true,
  });

  /// 设备 iOS 版本，如 '17.0'。
  final String iosVersion;

  /// 用户自报是否已装巨魔；null=未知（不能检测，不假装）。
  final bool? hasTrollStore;

  final bool isJailbroken;

  /// 是否已完成配对（配对文件可用，含从 SideStore 导入互通）。
  final bool isPaired;

  /// 回环环境是否就绪（LocalDevVPN/WireGuard/代理客户端反射）。
  final bool loopbackReady;

  final bool isLoggedInAppleId;

  /// 是否愿意输入 Apple ID；不愿意则不走应用内安装（情况13）。
  final bool willingToLoginAppleId;

  final bool isPaidDeveloperAccount;

  /// 免费账号 3 个名额是否已满（含 GitApps 本身）。
  final bool freeSlotsFull;

  final bool hasCertificate;
  final bool certificateExpiredOrRevoked;

  /// 弱检测到的可处理链接的工具集合（不等于确认已安装）。
  final Set<SideloadTool> detectedTools;

  /// IPA 是否带扩展 / 是否需要推送（情况16：优先保留权限的路线，
  /// 容器明确不支持）。
  final bool ipaHasExtensions;
  final bool ipaNeedsPush;

  /// 用户偏好方式；null=自动。偏好不可用时降级并说明，不假成功。
  final InstallMethod? userPreference;

  /// 是否有电脑可用（首次配对引导；永远没电脑见情况14）。
  final bool hasComputer;

  /// 存储空间是否足够下载该 IPA（情况18）。
  final bool hasEnoughStorage;

  bool get needsEntitlements => ipaHasExtensions || ipaNeedsPush;
  bool get hasValidCertificate =>
      hasCertificate && !certificateExpiredOrRevoked;
}

/// 决策输出：选定方式 + 理由 + 降级顺序 + 警告 + 待办引导。
class InstallDecision {
  const InstallDecision({
    required this.method,
    required this.reason,
    this.fallbacks = const [],
    this.warnings = const [],
    this.setupHints = const [],
  });

  final InstallMethod method;

  /// 为什么选这条（用户可见中文）。
  final String reason;

  /// 失败时依次降级的方式（不含已选方式；分享/下载通常殿后）。
  final List<InstallMethod> fallbacks;

  /// 风险提示（权限丢失、到期、弱检测等），不藏着。
  final List<String> warnings;

  /// 选定方式还差的准备步骤（配对、登录、回环等）；为空表示
  /// 可直接执行。
  final List<String> setupHints;

  bool get readyToInstall => setupHints.isEmpty;
}

/// 巨魔适用版本范围：iOS 14.0–17.0（组合设计口径）。
bool trollStoreSupportsIos(String iosVersion) {
  final cmpLow = compareIosVersions(iosVersion, '14.0');
  final cmpHigh = compareIosVersions(iosVersion, '17.0');
  return cmpLow != null && cmpHigh != null && cmpLow >= 0 && cmpHigh <= 0;
}

/// 某方式在当前情况下是否可用/可达；不可用时 [unavailableReason]
/// 说明原因。应用内安装「可达」包括还差配对/登录但有电脑或已配对
/// 的情况（给出 setupHints 引导），永远没电脑又没配对则不可达。
class _MethodState {
  const _MethodState.available([this.setupHints = const []])
    : available = true,
      unavailableReason = '';
  const _MethodState.unavailable(this.unavailableReason)
    : available = false,
      setupHints = const [];

  final bool available;
  final String unavailableReason;
  final List<String> setupHints;
}

_MethodState _stateOf(InstallMethod method, InstallContext c) {
  switch (method) {
    case InstallMethod.trollStore:
      if (c.isJailbroken) return const _MethodState.available();
      if (c.hasTrollStore == true) {
        if (trollStoreSupportsIos(c.iosVersion)) {
          return const _MethodState.available();
        }
        return _MethodState.unavailable(
          '巨魔适用于 iOS 14.0–17.0，当前系统 ${c.iosVersion} 不在范围内',
        );
      }
      return const _MethodState.unavailable('未确认已装巨魔（无法自动检测，需用户自报）');
    case InstallMethod.certificate:
      if (!iosVersionAtLeast(c.iosVersion, '16.0')) {
        return const _MethodState.unavailable('证书安装需要 iOS 16 或更高版本');
      }
      if (!c.hasCertificate) {
        return const _MethodState.unavailable('尚未导入证书文件（.p12+描述文件）');
      }
      if (c.certificateExpiredOrRevoked) {
        return const _MethodState.unavailable('证书已过期或被吊销，需换证重签');
      }
      return const _MethodState.available();
    case InstallMethod.inApp:
      if (!iosVersionAtLeast(c.iosVersion, '15.0')) {
        return const _MethodState.unavailable('应用内安装需要 iOS 15 或更高版本');
      }
      if (!c.willingToLoginAppleId) {
        return const _MethodState.unavailable('未登录 Apple ID 且不使用账号登录');
      }
      if (c.freeSlotsFull && !c.isPaidDeveloperAccount) {
        return const _MethodState.unavailable('免费账号 3 个名额已满');
      }
      if (!c.isPaired && !c.hasComputer) {
        return const _MethodState.unavailable('应用内安装需先用电脑配对一次（或导入配对文件）');
      }
      final hints = <String>[
        if (!c.isPaired) '先用电脑完成一次配对（推荐 iloader），或导入已有配对文件',
        if (!c.loopbackReady)
          '需开启回环环境：已装 LocalDevVPN 直接开，或用外区账号装 WireGuard，'
              '或用已有代理客户端做反射',
        if (!c.isLoggedInAppleId) '登录 Apple ID（建议使用小号，密码只发给苹果）',
      ];
      return _MethodState.available(hints);
    case InstallMethod.container:
      if (!iosVersionAtLeast(c.iosVersion, '15.0')) {
        return const _MethodState.unavailable('容器运行需要 iOS 15 或更高版本');
      }
      if (c.detectedTools.contains(SideloadTool.liveContainer)) {
        return const _MethodState.available();
      }
      return const _MethodState.available(['需先安装 LiveContainer 再分享导入']);
    case InstallMethod.share:
      return const _MethodState.available();
  }
}

/// 自动选择安装方式（组合设计 28 种情况的决策链）。
///
/// 优先级：存储不足→分享（仅复制直链）；巨魔/越狱（永久、保权限）
/// > 证书（约1年不限量）> 应用内安装（主路径）> 免费名额满时
/// 容器 > 已检测到侧载工具时分享跳转 > 已装 LiveContainer 时容器
/// > 分享兜底。带扩展/推送的 IPA 不自动选容器（明确不支持）。
/// 用户偏好可用时优先；不可用时降级到自动最优并在 warnings 说明。
InstallDecision chooseInstallMethod(InstallContext c) {
  final states = {for (final m in InstallMethod.values) m: _stateOf(m, c)};
  bool avail(InstallMethod m) => states[m]!.available;

  final warnings = <String>[];
  if (c.hasCertificate && c.certificateExpiredOrRevoked) {
    warnings.add('证书已过期或被吊销：换证重签或改用其他方式；同 bundle ID 可保数据');
  }
  if (c.freeSlotsFull && !c.isPaidDeveloperAccount) {
    warnings.add('免费账号 3 个名额已满（含 GitApps 本身），应用内安装暂不可用');
  }

  // 自动优先级链（不含用户偏好处理）。
  InstallMethod autoPick() {
    if (!c.hasEnoughStorage) return InstallMethod.share;
    if (avail(InstallMethod.trollStore)) return InstallMethod.trollStore;
    if (avail(InstallMethod.certificate)) return InstallMethod.certificate;
    if (avail(InstallMethod.inApp)) return InstallMethod.inApp;
    // 名额满且无证书/巨魔：容器突破上限（情况7），但带扩展/推送
    // 的包容器不支持，改走分享并警告（情况16）。
    if (c.freeSlotsFull &&
        !c.needsEntitlements &&
        avail(InstallMethod.container)) {
      return InstallMethod.container;
    }
    final shareTools = c.detectedTools.where(
      (t) => t != SideloadTool.liveContainer && t != SideloadTool.trollStore,
    );
    if (shareTools.isNotEmpty) return InstallMethod.share;
    if (c.detectedTools.contains(SideloadTool.liveContainer) &&
        !c.needsEntitlements &&
        avail(InstallMethod.container)) {
      return InstallMethod.container;
    }
    return InstallMethod.share;
  }

  var method = autoPick();
  final pref = c.userPreference;
  if (pref != null) {
    if (avail(pref) && c.hasEnoughStorage) {
      method = pref;
    } else if (pref != method) {
      warnings.add(
        '偏好的「${pref.label}」当前不可用：'
        '${c.hasEnoughStorage ? states[pref]!.unavailableReason : '存储空间不足'}，'
        '已自动改用「${method.label}」',
      );
    }
  }

  // 降级顺序：按固定优先级列出其余可用方式，分享殿后兜底。
  // 带扩展/推送时容器不进自动降级链（用户偏好选它时保留并警告）。
  const priority = [
    InstallMethod.trollStore,
    InstallMethod.certificate,
    InstallMethod.inApp,
    InstallMethod.container,
    InstallMethod.share,
  ];
  final fallbacks = <InstallMethod>[
    for (final m in priority)
      if (m != method &&
          avail(m) &&
          !(m == InstallMethod.container && c.needsEntitlements))
        m,
  ];

  final reason = _reasonFor(method, c, prefApplied: pref == method);
  warnings.addAll(_warningsFor(method, c));

  final setupHints = <String>[...states[method]!.setupHints];
  if (method == InstallMethod.share &&
      trollStoreSupportsIos(c.iosVersion) &&
      c.hasTrollStore != true &&
      !c.isJailbroken) {
    setupHints.add('当前系统在巨魔适用范围内，可考虑安装巨魔后永久免续签（方法因版本/芯片而异）');
  }
  if (method == InstallMethod.share &&
      !c.isPaired &&
      iosVersionAtLeast(c.iosVersion, '15.0') &&
      c.willingToLoginAppleId &&
      !c.freeSlotsFull) {
    setupHints.add('借电脑配对一次即可解锁应用内安装，之后全在手机完成');
  }

  return InstallDecision(
    method: method,
    reason: reason,
    fallbacks: fallbacks,
    warnings: warnings,
    setupHints: setupHints,
  );
}

String _reasonFor(
  InstallMethod method,
  InstallContext c, {
  required bool prefApplied,
}) {
  if (prefApplied && c.userPreference != null) {
    return '按你的偏好使用「${method.label}」';
  }
  return switch (method) {
    InstallMethod.trollStore =>
      c.isJailbroken ? '已越狱，可分享给巨魔 Lite/Filza 安装，永久免续签' : '已装巨魔，永久免续签且保留完整权限',
    InstallMethod.certificate => '已导入有效证书，约 1 年不限量',
    InstallMethod.inApp =>
      c.isPaidDeveloperAccount
          ? '付费开发者账号，应用内安装约 1 年有效'
          : '应用内安装：下载、重签、续签全在手机完成',
    InstallMethod.container => '容器运行可突破免费账号 3 个名额上限',
    InstallMethod.share =>
      !c.hasEnoughStorage
          ? '存储空间不足，先复制直链或清理空间后再下载'
          : c.detectedTools.isNotEmpty
          ? '检测到可处理安装链接的应用，可跳转或分享安装'
          : '分享/下载兜底：分享给侧载工具、保存到文件或复制直链',
  };
}

List<String> _warningsFor(InstallMethod method, InstallContext c) {
  final out = <String>[];
  switch (method) {
    case InstallMethod.trollStore:
      if (!c.isJailbroken) {
        out.add('若未装巨魔，跳转会打开系统放大器；请确认已装巨魔再继续');
      }
    case InstallMethod.certificate:
      out.add('证书重签会按描述文件重写权限；更换 bundle ID 前缀可能丢失应用数据');
      if (c.needsEntitlements) {
        out.add('该应用带扩展/推送需求，重签后部分功能可能受限');
      }
    case InstallMethod.inApp:
      if (!c.isPaidDeveloperAccount) {
        out.add('免费账号签名 7 天到期、最多 3 个应用（含 GitApps），需在到期前续签');
      }
      if (c.needsEntitlements) {
        out.add('该应用带扩展/推送需求，免费账号重签后部分功能可能受限');
      }
    case InstallMethod.container:
      out.add('容器运行不支持推送与扩展，应用数据与正常安装隔离');
      if (c.needsEntitlements) {
        out.add('该应用带扩展/推送需求，容器运行下将不可用');
      }
    case InstallMethod.share:
      if (c.detectedTools.isNotEmpty) {
        out.add('工具检测仅表示有应用能处理链接，不保证跳转一定成功；失败时保留已下载文件');
      }
      if (c.needsEntitlements) {
        out.add('该应用带扩展/推送需求，优先考虑巨魔等保留完整权限的方式');
      }
  }
  return out;
}

// ---------------------------------------------------------------------------
// 3. 协议 URL 构造与编码
// ---------------------------------------------------------------------------

/// 校验并整体百分号编码 IPA 直链（含查询参数：? & = 全部编码，
/// 不让直链参数串到协议 URL 上）。
String _encodeIpaUrl(String ipaUrl) {
  final trimmed = ipaUrl.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty) {
    throw ArgumentError.value(ipaUrl, 'ipaUrl', '必须是 http(s) IPA 直链');
  }
  return Uri.encodeComponent(trimmed);
}

/// 巨魔跳转：`apple-magnifier://install?url=<编码后直链>`（1.3+）。
/// 注意与系统放大器同 scheme，没装巨魔会打开放大器，界面须提前
/// 说明；能否处理无法检测。
String trollStoreUrl(String ipaUrl) =>
    'apple-magnifier://install?url=${_encodeIpaUrl(ipaUrl)}';

/// SideStore 跳转：`sidestore://install?url=<编码后直链>`。
String sideStoreUrl(String ipaUrl) =>
    'sidestore://install?url=${_encodeIpaUrl(ipaUrl)}';

/// AltStore Classic 跳转：`altstore://install?url=<编码后直链>`。
String altStoreUrl(String ipaUrl) =>
    'altstore://install?url=${_encodeIpaUrl(ipaUrl)}';

/// AltStore 新版 scheme（与旧版等价性待真机核实，仅作备选）。
String altStoreClassicUrl(String ipaUrl) =>
    'altstore-classic://install?url=${_encodeIpaUrl(ipaUrl)}';

/// LiveContainer 跳转：`livecontainer://install?url=<编码后直链>`
/// （3.3.0+）。
String liveContainerUrl(String ipaUrl) =>
    'livecontainer://install?url=${_encodeIpaUrl(ipaUrl)}';

/// Feather 跳转是路径式：`feather://install/<编码后直链>`，
/// 直链整体编码后放路径段（带参数直链兼容性待真机核实）。
String featherUrl(String ipaUrl) =>
    'feather://install/${_encodeIpaUrl(ipaUrl)}';

/// 按工具给出跳转 URL；无公开协议的工具（ESign/GBox/Scarlet）
/// 返回 null，界面走分享文件/保存到文件/复制直链三件套，
/// 不编造 scheme。
String? installUrlForTool(SideloadTool tool, String ipaUrl) => switch (tool) {
  SideloadTool.trollStore => trollStoreUrl(ipaUrl),
  SideloadTool.sideStore => sideStoreUrl(ipaUrl),
  SideloadTool.altStore => altStoreUrl(ipaUrl),
  SideloadTool.liveContainer => liveContainerUrl(ipaUrl),
  SideloadTool.feather => featherUrl(ipaUrl),
  SideloadTool.eSign || SideloadTool.gBox || SideloadTool.scarlet => null,
};

// ---------------------------------------------------------------------------
// 5. IPA 预检（纯逻辑，输入为 Info.plist/二进制解析出的字段）
// ---------------------------------------------------------------------------

/// IPA 预检输入：由原生层解析 Info.plist 与 Mach-O 后填入。
class IpaInfo {
  const IpaInfo({
    this.minimumOsVersion = '',
    this.architectures = const [],
    this.isEncrypted = false,
    this.extensionCount = 0,
    this.needsPush = false,
    this.bundleId = '',
  });

  /// Info.plist 的 MinimumOSVersion，如 '15.0'；空=未能解析。
  final String minimumOsVersion;

  /// 二进制架构列表，如 ['arm64']、['arm64', 'x86_64']。
  final List<String> architectures;

  /// 是否加密包（cryptid=1，商店加密包重签后无法运行）。
  final bool isEncrypted;

  /// 内嵌扩展（.appex）数量。
  final int extensionCount;

  /// 是否需要推送权限。
  final bool needsPush;

  final String bundleId;
}

enum PreflightVerdict {
  /// 可装。
  installable,

  /// 可装但有风险/限制，界面须展示原因。
  warning,

  /// 不可装，下载前直接说明，不浪费流量。
  blocked,
}

class PreflightResult {
  const PreflightResult({required this.verdict, this.reasons = const []});

  final PreflightVerdict verdict;

  /// 全部判定原因（中文，用户可见）；可装且无风险时为空。
  final List<String> reasons;

  bool get canInstall => verdict != PreflightVerdict.blocked;
}

/// IPA 预检：最低系统、架构、加密标记、扩展/推送与所选方式的
/// 兼容性。判定取最严重一档，原因全部列出。
PreflightResult preflightIpa({
  required IpaInfo info,
  required String deviceIosVersion,
  InstallMethod? method,
}) {
  var verdict = PreflightVerdict.installable;
  final reasons = <String>[];
  void raise(PreflightVerdict v, String reason) {
    if (v.index > verdict.index) verdict = v;
    reasons.add(reason);
  }

  // 最低系统（情况17）。
  if (info.minimumOsVersion.trim().isEmpty) {
    raise(PreflightVerdict.warning, '未能确认该应用的最低系统要求');
  } else {
    final cmp = compareIosVersions(info.minimumOsVersion, deviceIosVersion);
    if (cmp == null) {
      raise(PreflightVerdict.warning, '未能确认系统版本兼容性');
    } else if (cmp > 0) {
      raise(
        PreflightVerdict.blocked,
        '该应用需要 iOS ${info.minimumOsVersion} 或更高版本，'
        '当前系统 $deviceIosVersion 无法安装，可换历史版本',
      );
    }
  }

  // 架构。
  final archs = info.architectures.map((a) => a.toLowerCase()).toSet();
  if (archs.isEmpty) {
    raise(PreflightVerdict.warning, '未能确认该应用的处理器架构');
  } else if (!archs.contains('arm64') && !archs.contains('arm64e')) {
    if (archs.every((a) => a == 'x86_64' || a == 'i386' || a == 'i686')) {
      raise(PreflightVerdict.blocked, '该包是模拟器版本，真机无法安装');
    } else {
      raise(PreflightVerdict.blocked, '该包只有 32 位架构，当前系统无法安装');
    }
  }

  // 加密包。
  if (info.isEncrypted) {
    raise(PreflightVerdict.blocked, '该包为加密包，重签后无法运行，不能侧载安装');
  }

  // 扩展/推送与方式兼容（情况16）。
  final hasExtensions = info.extensionCount > 0;
  if (hasExtensions || info.needsPush) {
    switch (method) {
      case InstallMethod.container:
        raise(
          PreflightVerdict.blocked,
          '该应用带${hasExtensions ? '扩展' : ''}${hasExtensions && info.needsPush ? '与' : ''}'
          '${info.needsPush ? '推送' : ''}需求，容器运行不支持，请换其他安装方式',
        );
      case InstallMethod.trollStore:
        break; // 保留完整权限，无警告。
      case InstallMethod.inApp || InstallMethod.certificate:
        raise(
          PreflightVerdict.warning,
          '该应用带扩展/推送需求，重签后部分功能可能受限'
          '${hasExtensions ? '（含 ${info.extensionCount} 个扩展）' : ''}',
        );
      case InstallMethod.share || null:
        raise(PreflightVerdict.warning, '该应用带扩展/推送需求，安装方式会影响功能完整性');
    }
  }

  return PreflightResult(verdict: verdict, reasons: reasons);
}
