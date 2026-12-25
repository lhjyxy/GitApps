// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 自动更新核心逻辑：版本比较 + 按架构挑包。纯函数，单元测试覆盖。
library;

import 'l10n.dart';

import 'models.dart';

/// iOS 设备架构：真机只有 arm64；枚举保留兼容旧设置，挑包按 iOS 规则。
enum TargetArch {
  arm64('arm64'),
  arm32('armeabi-v7a'),
  x86_64('x86_64'),
  universal('universal');

  const TargetArch(this.id);
  final String id;

  String get label => switch (this) {
    TargetArch.arm64 => tr('arm64（iOS 真机）', 'arm64 (iOS device)'),
    TargetArch.arm32 => tr('armv7（旧设备）', 'armv7 (legacy)'),
    TargetArch.x86_64 => 'x86_64',
    TargetArch.universal => tr('通用包优先', 'Universal package first'),
  };

  static TargetArch fromId(String? id) =>
      values.firstWhere((a) => a.id == id, orElse: () => TargetArch.arm64);
}

/// 下载包系统（设置单选，默认 iOS）：详情页最新版/资源/
/// 筛选/统计与卡片下载都按所选系统挑包；非 iOS 包只下载保存，
/// 不在本机误装。手动选资源仍可改选其他系统的包。
enum DownloadPlatform {
  android('android'),
  harmonyNext('harmony-next'),
  windows('windows'),
  macos('macos'),
  linux('linux'),
  ios('ios'),
  all('all');

  const DownloadPlatform(this.id);
  final String id;

  String get label => switch (this) {
    DownloadPlatform.android => tr('Android（APK）', 'Android (APK)'),
    DownloadPlatform.harmonyNext => tr(
      'HarmonyOS NEXT 纯血鸿蒙（HAP/APP）',
      'HarmonyOS NEXT (HAP/APP)',
    ),
    DownloadPlatform.windows => 'Windows（EXE/MSI/MSIX）',
    DownloadPlatform.macos => 'macOS（DMG/PKG）',
    DownloadPlatform.linux => 'Linux（DEB/RPM/AppImage）',
    DownloadPlatform.ios => 'iOS（IPA/TIPA）',
    DownloadPlatform.all => tr('全部资产', 'All assets'),
  };

  String get shortLabel => switch (this) {
    DownloadPlatform.android => 'Android',
    DownloadPlatform.harmonyNext => 'HarmonyOS NEXT',
    DownloadPlatform.windows => 'Windows',
    DownloadPlatform.macos => 'macOS',
    DownloadPlatform.linux => 'Linux',
    DownloadPlatform.ios => 'iOS',
    DownloadPlatform.all => tr('全部', 'All'),
  };

  String get description => switch (this) {
    DownloadPlatform.android => tr(
      '认 APK，仅下载保存，不在本机安装',
      'Matches APK; download only, not installed on this device',
    ),
    DownloadPlatform.harmonyNext => tr(
      '认 .hap 与带鸿蒙标记的 .app/压缩包，仅下载保存',
      'Matches .hap and HarmonyOS-marked .app/archives; download only',
    ),
    DownloadPlatform.windows => tr(
      '认 EXE/MSI/MSIX 与带 Windows 标记的压缩包，仅下载保存',
      'Matches EXE/MSI/MSIX and Windows-marked archives; download only',
    ),
    DownloadPlatform.macos => tr(
      '认 DMG/PKG 与带 macOS 标记的压缩包，仅下载保存',
      'Matches DMG/PKG and macOS-marked archives; download only',
    ),
    DownloadPlatform.linux => tr(
      '认 DEB/RPM/AppImage/Snap 与带 Linux 标记的压缩包，仅下载保存',
      'Matches DEB/RPM/AppImage/Snap and Linux-marked archives; download only',
    ),
    DownloadPlatform.ios => tr(
      '认 IPA/TIPA，下载后按安装方式在本机安装',
      'Matches IPA/TIPA; download and install on this device',
    ),
    DownloadPlatform.all => tr(
      '不按系统筛，优先正式版可下载资产',
      'No platform filter; prefers stable downloadable assets',
    ),
  };

  static DownloadPlatform fromId(String? id) =>
      values.firstWhere((p) => p.id == id, orElse: () => DownloadPlatform.ios);
}

/// 文件名里的架构标记（小写匹配）。同一架构多种写法都认。
/// 匹配带词界（前后非字母数字），防子串误伤（如 x64 藏在哈希串里、
/// fat 命中 fatigue）。x86 单独出现是 32 位 x86，绝不误归 x86_64。
const _archTokens = <TargetArch, List<String>>{
  TargetArch.arm64: ['arm64-v8a', 'arm64_v8a', 'arm64v8a', 'arm64', 'aarch64'],
  TargetArch.arm32: [
    'armeabi-v7a',
    'armeabi_v7a',
    'armeabiv7a',
    'arm-v7a',
    'armv7',
    'armeabi',
  ],
  // amd64 与 x86_64 是同一架构（Linux .deb 最常见写法），
  // 漏认会让桌面挑包把 amd64 当无标记、转头挑 arm64（找茬 P1-1）。
  TargetArch.x86_64: ['x86_64', 'x86-64', 'amd64', 'x64'],
};

/// 通用包标记。
const _universalTokens = ['universal', 'all-arch', 'allarch', 'fat'];

bool _hasToken(String lowerName, String token) {
  final pattern = RegExp('(?<![a-z0-9])${RegExp.escape(token)}(?![a-z0-9])');
  return pattern.hasMatch(lowerName);
}

/// 明确不是可装 IPA/TIPA 的资产（即使名字里带 ipa 字样也排除）。
bool _isExcludedAsset(String lowerName) {
  const excludedSuffixes = [
    '.aab',
    '.zip',
    '.tar.gz',
    '.tgz',
    '.tar',
    '.gz',
    '.xz',
    '.7z',
    '.sha256',
    '.sha512',
    '.md5',
    '.asc',
    '.sig',
    '.json',
    '.txt',
    '.blockmap',
  ];
  if (excludedSuffixes.any(lowerName.endsWith)) return true;
  // 词界匹配，resources.ipa 不被 sources 子串误伤。
  // simulator/macos/catalyst/tvos/watchos 是 iOS 排除词（保留）：
  // 模拟器/桌面/其他苹果平台包真机装不了，不冒充 iOS 包。
  const excludedWords = [
    'source-code',
    'source_code',
    'sources',
    'source',
    'checksum',
    'checksums',
    'sha256sum',
    'simulator',
    'macos',
    'catalyst',
    'tvos',
    'watchos',
  ];
  return excludedWords.any((w) => _hasToken(lowerName, w));
}

/// 资产名里出现的全部具体架构（多架构包如 arm64-v8a_armeabi-v7a 返回两个）。
Set<TargetArch> assetArchs(String name) {
  final lower = name.toLowerCase();
  return {
    for (final arch in _archTokens.keys)
      if (_archTokens[arch]!.any((t) => _hasToken(lower, t))) arch,
  };
}

/// 是否只有 32 位 x86 标记（x86/i386/i686 且无 x86_64）：不可装于
/// arm/x86_64 目标，绝不误归 x86_64。
bool isX86OnlyAsset(String name) {
  final lower = name.toLowerCase();
  if (assetArchs(name).contains(TargetArch.x86_64)) return false;
  return _hasToken(lower, 'x86') ||
      _hasToken(lower, 'i386') ||
      _hasToken(lower, 'i686');
}

bool _isUniversalName(String lower) =>
    _universalTokens.any((t) => _hasToken(lower, t));

/// 资产属于哪个架构：单架构命中返回该架构；多架构/通用包返回 universal；
/// 无任何架构标记返回 null（视为通用候选，优先级低于显式通用包）；
/// 仅 x86 标记返回 x86_64 以外的哨兵——用 null 会被当通用，故返回
/// TargetArch.arm32 也不对，调用方应优先用 [assetArchs]/[isX86OnlyAsset]
/// 判定；本函数对 x86-only 返回 null 并由 pickAsset 专门排除。
TargetArch? assetArch(String name) {
  final archs = assetArchs(name);
  if (archs.length == 1) return archs.first;
  if (archs.length > 1) return TargetArch.universal;
  if (_isUniversalName(name.toLowerCase())) return TargetArch.universal;
  return null;
}

/// 挑包结果：选中的资产 + 判定说明（UI 可见）；选不到时 asset 为空、
/// reason 说明原因，调用方列全部资产让用户手选，不许乱下。
class PickResult {
  const PickResult({this.asset, required this.reason, this.candidates = 0});

  final ReleaseAsset? asset;
  final String reason;

  /// 参与判定的 IPA/TIPA 资产数。
  final int candidates;

  bool get found => asset != null;
}

/// 按目标架构从 Release 资产里挑包。
///
/// 规则（交付说明与 UI 同口径）：
/// 1. 只考虑 .ipa/.tipa，排除源码包/.aab/校验文件/模拟器包等；
/// 2. 优先目标架构包；没有时退通用包（显式 universal 优先于无标记包）；
///    目标为「通用优先」时顺序反过来；
/// 3. 同档多包：优先正式包（名字不带 debug/beta/alpha/nightly），
///    再优先体积合理者（非零且不过大者靠前，同档取体积居中偏小）；
/// 4. 只有其他架构的包时不乱下，返回未找到并说明。
/// 安装选择顺序准则（设置可调整顺序，默认自动按此序）。
Map<String, String> get pickCriteria => <String, String>{
  'arch': tr('架构匹配优先', 'Matching architecture first'),
  'universal': tr('通用包优先', 'Universal package first'),
  'formal': tr('正式包优先', 'Stable package first'),
  'size': tr('体积小优先', 'Smallest first'),
};
const defaultPickOrder = ['arch', 'formal', 'size', 'universal'];

/// 资产产品身份分级（lhj 2026-12-25 真机反馈）：同一 Release
/// 给两个包——一个安装包、一个模块包——旧挑包只按
/// 正式包/架构/最小体积排序，体积小的模块包被当成已装应用
/// 的更新包下载，装时提示旧版本。manager 与 companion、
/// 主包与 lite 等同理。产品身份是正确性问题，
/// 排在体积等偏好准则之前（IPA 同理，主包与 tweak/模块包、
/// TrollStore/侧载/越狱变体互不冒充）：
/// 0 与上次下载/更新的资产同名身份（去版本号/架构/渠道词后
///   词集一致）——更新必须跟随上次装的那个产品；
/// 1 安装包/管理器角色（installer/manager/app/android 等）；
/// 2 主包（与仓库名/应用名吻合且无变体词）；
/// 3 无变体词的主包形态（无身份线索时）；
/// 4 其他变体（lite/foss/gms/tv 等）；
/// 5 模块/刷入角色（module/magisk/kernelsu/recovery 等）——
///   对已装应用的更新降档；只有模块包时仍可选（LSPosed 类）。
const _moduleRoleWords = [
  'module',
  'tweak',
  'magisk',
  'kernelsu',
  'apatch',
  'flashable',
  'recovery',
  'twrp',
  'addon',
  'plugin',
];
const _installerRoleWords = ['installer', 'manager', 'companion'];
const _variantWords = [
  'lite',
  'mini',
  'slim',
  'foss',
  'gms',
  'full',
  'pro',
  'free',
  'premium',
  'tv',
  'wear',
  'automotive',
  'portable',
  'standalone',
  'trollstore',
  'sideload',
  'jailbreak',
  'rootless',
  'rootful',
  ..._moduleRoleWords,
  ..._installerRoleWords,
];

Set<String> _nameTokens(String name) => name
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9]+'))
    .where((t) => t.isNotEmpty)
    .toSet();

bool _hasRoleWord(String lower, List<String> words) =>
    words.any((w) => w.length >= 5 ? lower.contains(w) : _hasToken(lower, w));

/// 去掉版本号/架构/渠道/扩展名后的资产身份词集，
/// 供与上次资产名比对（Foo-v1-installer.zip 与
/// Foo-v2-installer.zip 身份一致，module 版不一致）。
Set<String> _assetIdentityTokens(String name) {
  const drop = {
    'apk',
    'ipa',
    'tipa',
    'ios',
    'zip',
    'release',
    'debug',
    'beta',
    'alpha',
    'nightly',
    'snapshot',
    'preview',
    'canary',
    'dev',
    'stable',
    'final',
    'arm64',
    'v8a',
    'armeabi',
    'v7a',
    'aarch64',
    'x86',
    'x64',
    'amd64',
    'universal',
    'android',
    'v',
  };
  return _nameTokens(name)
      .where(
        (t) =>
            !drop.contains(t) &&
            !RegExp(r'^v?\d+(\.\d+)*$').hasMatch(t) &&
            !RegExp(r'^\d+$').hasMatch(t),
      )
      .toSet();
}

int assetIdentityRank(
  String name, {
  List<String> identityHints = const [],
  String previousAssetName = '',
}) {
  final lower = name.toLowerCase();
  if (previousAssetName.isNotEmpty) {
    final prev = _assetIdentityTokens(previousAssetName);
    final mine = _assetIdentityTokens(name);
    if (prev.isNotEmpty &&
        mine.isNotEmpty &&
        prev.length == mine.length &&
        prev.containsAll(mine)) {
      return 0;
    }
  }
  final isModule =
      _hasRoleWord(lower, _moduleRoleWords) ||
      _hasToken(lower, 'ksu') ||
      _hasToken(lower, 'kernel');
  if (isModule) return 5;
  final tokens = _nameTokens(name);
  final hintHit = identityHints.any((hint) {
    final hintTokens = _assetIdentityTokens(hint);
    return hintTokens.isNotEmpty && hintTokens.every(tokens.contains);
  });
  final isInstaller =
      _hasRoleWord(lower, _installerRoleWords) ||
      _hasToken(lower, 'app') ||
      _hasToken(lower, 'ios') ||
      _hasToken(lower, 'android') ||
      _hasToken(lower, 'client') ||
      _hasToken(lower, 'gui');
  if (isInstaller) return 1;
  final hasVariant = _variantWords.any((w) => _hasToken(lower, w));
  if (hintHit && !hasVariant) return 2;
  if (!hasVariant) return 3;
  return 4;
}

/// 同档多包且变体词互不相同（如 foss 与 gms、lite 与 full）、
/// 又无上次资产身份可跟随时，身份无法判定：不许按体积
/// 乱选一个冒充更新包，返回歧义让用户手动选择。
bool _identityAmbiguous(
  List<ReleaseAsset> sorted,
  int Function(ReleaseAsset) identityRank,
) {
  if (sorted.length < 2) return false;
  final a = sorted[0];
  final b = sorted[1];
  if (identityRank(a) != identityRank(b) || identityRank(a) == 0) {
    return false;
  }
  Set<String> variants(ReleaseAsset x) =>
      _variantWords.where((w) => _hasToken(x.name.toLowerCase(), w)).toSet();
  final va = variants(a);
  final vb = variants(b);
  return va.isNotEmpty &&
      vb.isNotEmpty &&
      !(va.length == vb.length && va.containsAll(vb));
}

PickResult pickAsset(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> order = defaultPickOrder,
  List<String> identityHints = const [],
  String previousAssetName = '',
}) {
  final ipas = assets
      .where((a) => a.isIpa && !_isExcludedAsset(a.name.toLowerCase()))
      .toList();
  if (ipas.isEmpty) {
    return PickResult(
      reason: tr(
        '这个版本没有可安装的 IPA 资产',
        'There are no installable IPA assets for this version',
      ),
    );
  }

  int rank(ReleaseAsset a) {
    final archs = assetArchs(a.name);
    final universal = _isUniversalName(a.name.toLowerCase());
    if (target == TargetArch.universal) {
      if (universal || archs.length > 1) return 0;
      if (archs.isEmpty && !isX86OnlyAsset(a.name)) return 1;
      return 2; // 带具体架构标记的排最后，但仍可用
    }
    if (archs.contains(target)) return 0;
    if (universal || archs.length > 1) return 1; // 通用/多架构包
    if (archs.isEmpty && !isX86OnlyAsset(a.name)) return 2;
    return 3; // 其他架构（含仅 x86）：不可用
  }

  final usable = ipas.where((a) => rank(a) < 3).toList();
  if (usable.isEmpty) {
    final others = ipas
        .map(
          (a) => isX86OnlyAsset(a.name)
              ? 'x86'
              : (assetArch(a.name)?.id ?? tr('未知', 'Unknown')),
        )
        .toSet();
    return PickResult(
      reason: tr(
        '没有 ${target.id} 或通用包（只有 ${others.join('、')}），请手动选择',
        'No ${target.id} or universal package (only ${others.join('、')}), please select manually',
      ),
      candidates: ipas.length,
    );
  }

  bool isPrereleaseName(String name) {
    final lower = name.toLowerCase();
    return const [
      'debug',
      'beta',
      'alpha',
      'nightly',
      'snapshot',
      'preview',
      'pre',
      'rc',
      'canary',
      'dev',
    ].any((w) => _hasToken(lower, w));
  }

  bool isLiteName(String name) {
    final lower = name.toLowerCase();
    return const ['lite', 'mini', 'slim'].any((w) => _hasToken(lower, w));
  }

  int score(String criterion, ReleaseAsset a) => switch (criterion) {
    'universal' =>
      (_isUniversalName(a.name.toLowerCase()) || assetArchs(a.name).length > 1)
          ? 0
          : assetArchs(a.name).isEmpty && !isX86OnlyAsset(a.name)
          ? 1
          : 2,
    'formal' => isPrereleaseName(a.name) ? 1 : 0,
    // 最小体积不挑 lite/mini/slim 变体：lite 档位整体排后。
    'size' =>
      (isLiteName(a.name) ? 1 << 60 : 0) + (a.size <= 0 ? 1 << 61 : a.size),
    _ => rank(a), // arch
  };
  final effectiveOrder = [
    ...order.where(pickCriteria.containsKey),
    ...defaultPickOrder.where((c) => !order.contains(c)),
  ];
  int identity(ReleaseAsset a) => assetIdentityRank(
    a.name,
    identityHints: identityHints,
    previousAssetName: previousAssetName,
  );
  usable.sort((a, b) {
    // 产品身份先于体积等偏好准则：模块/companion 包体积再小
    // 也不能冒充已装应用的更新包（lhj 2026-12-25 反馈）。
    final byIdentity = identity(a).compareTo(identity(b));
    if (byIdentity != 0) return byIdentity;
    for (final criterion in effectiveOrder) {
      final by = score(criterion, a).compareTo(score(criterion, b));
      if (by != 0) return by;
    }
    return a.name.compareTo(b.name);
  });
  if (usable.length >= 2 &&
      rank(usable[0]) == rank(usable[1]) &&
      isPrereleaseName(usable[0].name) == isPrereleaseName(usable[1].name) &&
      _identityAmbiguous(usable, identity)) {
    return PickResult(
      reason: tr(
        '这个版本有多个不同变体的安装包（${usable[0].name}、${usable[1].name} 等），无法确定哪个对应已装应用，请手动选择',
        'This version has several different package variants (${usable[0].name}, ${usable[1].name}, etc.) and it cannot be determined which matches the installed app; please select manually',
      ),
      candidates: ipas.length,
    );
  }

  final chosen = usable.first;
  final arch = assetArch(chosen.name);
  final reason = switch (rank(chosen)) {
    0 when target == TargetArch.universal => tr('通用包', 'Universal package'),
    0 => tr('匹配 ${target.id}', 'Matches ${target.id}'),
    1 when target == TargetArch.universal => tr(
      '无架构标记，按通用包处理',
      'No schema tags, processed as general package',
    ),
    1 => tr(
      '无 ${target.id} 包，使用通用包',
      'No ${target.id} package, use general package',
    ),
    _ => tr(
      '无 ${target.id} 包，使用无架构标记的包',
      'No ${target.id} packages, use packages without schema tags',
    ),
  };
  return PickResult(
    asset: chosen,
    reason: arch == null ? reason : '$reason（${arch.id}）',
    candidates: ipas.length,
  );
}

/// 无可安装 IPA 时的 zip 兜底资产（.app.zip 等需解压说明）：只认 .zip，排除源码包/校验文件；正式包优先于
/// debug/beta 等，架构标记与目标一致优先、无标记次之、只有其他
/// 架构标记的不乱选。选不到返回 null，调用方如实展示无资产，
/// 不拿源码 zip 冒充安装包。
ReleaseAsset? pickZipAsset(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> identityHints = const [],
  String previousAssetName = '',
}) => pickZipAssetResult(
  assets,
  target,
  identityHints: identityHints,
  previousAssetName: previousAssetName,
).asset;

/// [pickZipAsset] 带原因版：多个不同变体 zip 无法判定身份时
/// asset 为空且 reason 明示手动选择，不按最小体积乱选模块包。
PickResult pickZipAssetResult(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> identityHints = const [],
  String previousAssetName = '',
}) {
  final zips = assets.where((a) {
    final lower = a.name.toLowerCase();
    if (!lower.endsWith('.zip')) return false;
    const excludedWords = [
      'source-code',
      'source_code',
      'sources',
      'checksum',
      'checksums',
      'sha256sum',
    ];
    return !excludedWords.any((w) => _hasToken(lower, w));
  }).toList();
  if (zips.isEmpty) {
    return PickResult(
      reason: tr('这个版本没有 zip 安装包', 'No ZIP package in this version'),
    );
  }

  int archRank(ReleaseAsset a) {
    final archs = assetArchs(a.name);
    if (target == TargetArch.universal) {
      if (_isUniversalName(a.name.toLowerCase()) || archs.length > 1) return 0;
      if (archs.isEmpty && !isX86OnlyAsset(a.name)) return 1;
      return 2;
    }
    if (archs.contains(target)) return 0;
    if (_isUniversalName(a.name.toLowerCase()) || archs.length > 1) return 1;
    if (archs.isEmpty && !isX86OnlyAsset(a.name)) return 2;
    return 3; // 其他架构（含仅 x86）：不可用
  }

  bool isPrereleaseName(String name) {
    final lower = name.toLowerCase();
    return const [
      'debug',
      'beta',
      'alpha',
      'nightly',
      'snapshot',
      'preview',
      'canary',
      'dev',
    ].any((w) => _hasToken(lower, w));
  }

  int identity(ReleaseAsset a) => assetIdentityRank(
    a.name,
    identityHints: identityHints,
    previousAssetName: previousAssetName,
  );
  final usable = zips.where((a) => archRank(a) < 3).toList()
    ..sort((a, b) {
      // 产品身份最先：安装包 zip 与模块 zip 并存时选安装包，
      // 不再按最小体积误选模块包（lhj 2026-12-25 反馈）。
      final byIdentity = identity(a).compareTo(identity(b));
      if (byIdentity != 0) return byIdentity;
      final byFormal = (isPrereleaseName(a.name) ? 1 : 0).compareTo(
        isPrereleaseName(b.name) ? 1 : 0,
      );
      if (byFormal != 0) return byFormal;
      final byArch = archRank(a).compareTo(archRank(b));
      if (byArch != 0) return byArch;
      final bySize = (a.size <= 0 ? 1 << 61 : a.size).compareTo(
        b.size <= 0 ? 1 << 61 : b.size,
      );
      if (bySize != 0) return bySize;
      return a.name.compareTo(b.name);
    });
  if (usable.isEmpty) {
    return PickResult(
      reason: tr(
        '没有适合 ${target.id} 的 zip 安装包，请手动选择',
        'No ZIP package suitable for ${target.id}; please select manually',
      ),
      candidates: zips.length,
    );
  }
  if (usable.length >= 2 &&
      archRank(usable[0]) == archRank(usable[1]) &&
      isPrereleaseName(usable[0].name) == isPrereleaseName(usable[1].name) &&
      _identityAmbiguous(usable, identity)) {
    return PickResult(
      reason: tr(
        '这个版本有多个不同变体的 zip 包（${usable[0].name}、${usable[1].name} 等），无法确定哪个对应已装应用，请进详情手动选择',
        'This version has several different ZIP variants (${usable[0].name}, ${usable[1].name}, etc.) and it cannot be determined which matches the installed app; open the detail page to select manually',
      ),
      candidates: zips.length,
    );
  }
  return PickResult(
    asset: usable.first,
    reason: tr('zip 安装包', 'ZIP package'),
    candidates: zips.length,
  );
}

bool _isNonPackageAsset(String lowerName) {
  const suffixes = [
    '.sha256',
    '.sha512',
    '.md5',
    '.asc',
    '.sig',
    '.json',
    '.txt',
    '.blockmap',
    '.sbom',
    '.pem',
    '.key',
    '.pub',
  ];
  if (suffixes.any(lowerName.endsWith)) return true;
  const words = [
    'source-code',
    'source_code',
    'sources',
    'source',
    'checksum',
    'checksums',
    'sha256sum',
  ];
  return words.any((w) => _hasToken(lowerName, w));
}

bool _isArchiveName(String lower) => const [
  '.zip',
  '.tar.gz',
  '.tgz',
  '.tar.xz',
  '.txz',
  '.tar.bz2',
  '.7z',
].any(lower.endsWith);

bool _hasAnyToken(String lower, List<String> tokens) =>
    tokens.any((t) => _hasToken(lower, t));

/// 资产是否属于所选下载包系统。专用扩展名直接认；通用压缩包
/// 必须带系统标记才认，避免把源码/其他系统 zip 冒充目标包。
bool assetMatchesPlatform(ReleaseAsset asset, DownloadPlatform platform) {
  final lower = asset.name.toLowerCase();
  if (_isNonPackageAsset(lower)) return false;
  return switch (platform) {
    DownloadPlatform.android =>
      lower.endsWith('.apk') && !_isExcludedAsset(lower),
    DownloadPlatform.harmonyNext =>
      lower.endsWith('.hap') ||
          ((lower.endsWith('.app') || _isArchiveName(lower)) &&
              _hasAnyToken(lower, const [
                'harmonyos',
                'harmony',
                'openharmony',
                'ohos',
                'hongmeng',
              ])),
    DownloadPlatform.windows =>
      const [
            '.exe',
            '.msi',
            '.msix',
            '.appx',
            '.msixbundle',
            '.appxbundle',
          ].any(lower.endsWith) ||
          (_isArchiveName(lower) &&
              _hasAnyToken(lower, const [
                'windows',
                'windows64',
                'windows32',
                'win32',
                'win64',
                'win',
              ])),
    DownloadPlatform.macos =>
      const ['.dmg', '.pkg'].any(lower.endsWith) ||
          (_isArchiveName(lower) &&
              _hasAnyToken(lower, const [
                'macos',
                'darwin',
                'darwin64',
                'osx',
                'osx64',
                'mac',
                'mac64',
              ])),
    DownloadPlatform.linux =>
      const [
            '.deb',
            '.rpm',
            '.appimage',
            '.snap',
            '.flatpakref',
          ].any(lower.endsWith) ||
          // linux64/linux32 带数字尾巴，词界匹配下 'linux' 认不出，
          // 须整词列入，否则这类压缩包根本进不了候选（找茬 P1-1）。
          (_isArchiveName(lower) &&
              _hasAnyToken(lower, const ['linux', 'linux64', 'linux32'])),
    DownloadPlatform.ios => asset.isIpa && !_isExcludedAsset(lower),
    DownloadPlatform.all => true,
  };
}

List<ReleaseAsset> platformAssets(
  List<ReleaseAsset> assets,
  DownloadPlatform platform,
) => assets.where((a) => assetMatchesPlatform(a, platform)).toList();

/// 桌面包架构分类（找茬 7.8 优先三）：强词定论、弱词让位。
/// 强词：arm64/aarch64/apple_silicon/apple-silicon→ARM64，
/// amd64/x86_64/x64/intel→x64，ppc64le/riscv64/s390x/
/// loongarch→其他架构（排最后，绝不冒充无标记/x64），
/// armhf/armv7l→ARM 32 位，x86/i386/i686→x86 32 位。
/// 弱词：裸 64bit/64-bit 与系统前缀 win64/linux64 等只说
/// 64 位、不说架构，遇任何强词必须让位——64bit-arm64、
/// win64-arm64 绝不当 x64；无强词时才弱判 64 位档。
/// 多个强词并存（x64+arm64、intel+apple_silicon 等胖包）
/// 按通用包处理；universal/universal2 标记同理。
/// 只在桌面挑包里认，不进全局架构词表，免得安装包名里
/// 的 64bit 被误判 x86_64 排除。
enum _DesktopArch {
  x64,
  weakX64,
  universal,
  unmarked,
  x86,
  arm64,
  arm32,
  other,
}

class _DesktopArchClass {
  const _DesktopArchClass(this.kind, this.label);

  final _DesktopArch kind;

  /// 实际分类的人话标签（挑包理由用，不再一律「默认 x64」）；
  /// 其他架构带命中的具体词（ppc64le 等）。
  final String label;
}

const _desktopStrongTokens = <_DesktopArch, List<String>>{
  _DesktopArch.arm64: [
    'arm64-v8a',
    'arm64_v8a',
    'arm64v8a',
    'arm64',
    'aarch64',
    'apple_silicon',
    'apple-silicon',
    'applesilicon',
    'apple silicon',
  ],
  _DesktopArch.x64: ['amd64', 'x86_64', 'x86-64', 'x64', 'intel'],
  _DesktopArch.other: [
    'ppc64le',
    'riscv64',
    's390x',
    'loongarch64',
    'loongarch',
  ],
  _DesktopArch.arm32: [
    'armhf',
    'armv7l',
    'armeabi-v7a',
    'armeabi_v7a',
    'armeabiv7a',
    'arm-v7a',
    'armv7',
    'armeabi',
    'armel',
    'aarch32',
    'arm',
  ],
  _DesktopArch.x86: ['x86', 'i386', 'i686'],
};

/// 桌面通用包标记（universal2 是 macOS 胖包写法，全局词表
/// 的 universal 带词界认不出，须整词列入）。
const _desktopUniversalTokens = [
  'universal2',
  'universal',
  'all-arch',
  'allarch',
  'fat',
];

/// 弱 64 位词：无强词时才弱判 64 位档，遇强词让位。
const _desktopWeak64Tokens = [
  '64bit',
  '64-bit',
  'win64',
  'windows64',
  'linux64',
  'darwin64',
  'osx64',
  'mac64',
];

/// 弱 32 位词：同理遇强词让位，无强词时按 x86 32 位档。
const _desktopWeak32Tokens = [
  '32bit',
  '32-bit',
  'win32',
  'windows32',
  'linux32',
];

_DesktopArchClass _classifyDesktopArch(String name) {
  final lower = name.toLowerCase();
  if (_hasAnyToken(lower, _desktopUniversalTokens)) {
    return const _DesktopArchClass(_DesktopArch.universal, 'universal');
  }
  final strong = <_DesktopArch, String>{};
  for (final entry in _desktopStrongTokens.entries) {
    for (final token in entry.value) {
      // x86_64/x86-64 里的 x86 是 x64 的一部分，不另算
      // x86 32 位强词，否则每个 x64 包都被误判多强词通用包。
      if (entry.key == _DesktopArch.x86 &&
          token == 'x86' &&
          (_hasToken(lower, 'x86_64') || _hasToken(lower, 'x86-64'))) {
        continue;
      }
      if (_hasToken(lower, token)) {
        strong[entry.key] = token;
        break;
      }
    }
  }
  if (strong.length > 1) {
    return const _DesktopArchClass(_DesktopArch.universal, 'universal');
  }
  if (strong.length == 1) {
    final kind = strong.keys.first;
    final label = switch (kind) {
      _DesktopArch.arm64 => 'ARM64',
      _DesktopArch.x64 => 'x64',
      _DesktopArch.arm32 => 'ARM 32 位',
      _DesktopArch.x86 => 'x86 32 位',
      _DesktopArch.other => strong[kind]!,
      _ => kind.name,
    };
    return _DesktopArchClass(kind, label);
  }
  if (_hasAnyToken(lower, _desktopWeak64Tokens)) {
    return const _DesktopArchClass(_DesktopArch.weakX64, '64 位');
  }
  if (_hasAnyToken(lower, _desktopWeak32Tokens)) {
    return const _DesktopArchClass(_DesktopArch.x86, 'x86 32 位');
  }
  return const _DesktopArchClass(_DesktopArch.unmarked, '');
}

/// 桌面包架构档位（越小越优先，找茬 P1-1/7.8）：桌面默认
/// x64，绝不沿用安卓设置里的 arm64——普通电脑装不了 ARM 版。
/// 顺序：x64（含弱 64 位）→ 通用包 → 无架构标记 →
/// 32 位 x86（x64 电脑多能跑）→ ARM（64/32 位）→
/// 其他架构（ppc64le/riscv64/s390x/loongarch）最后。
/// universalFirst（macOS 恒定、或设置明确选「通用包优先」）：
/// 通用包最优先，其次仍是 x64 默认，再无标记/x86/ARM/其他。
/// 桌面架构独立设置需 lhj 拍板，本版不做。
int desktopArchRank(String name, {bool universalFirst = false}) {
  final kind = _classifyDesktopArch(name).kind;
  if (universalFirst) {
    return switch (kind) {
      _DesktopArch.universal => 0,
      _DesktopArch.x64 || _DesktopArch.weakX64 => 1,
      _DesktopArch.unmarked => 2,
      _DesktopArch.x86 => 3,
      _DesktopArch.arm64 || _DesktopArch.arm32 => 4,
      _DesktopArch.other => 5,
    };
  }
  return switch (kind) {
    _DesktopArch.x64 || _DesktopArch.weakX64 => 0,
    _DesktopArch.universal => 1,
    _DesktopArch.unmarked => 2,
    _DesktopArch.x86 => 3,
    _DesktopArch.arm64 || _DesktopArch.arm32 => 4,
    _DesktopArch.other => 5,
  };
}

bool _isDesktopPlatform(DownloadPlatform platform) =>
    platform == DownloadPlatform.windows ||
    platform == DownloadPlatform.macos ||
    platform == DownloadPlatform.linux;

/// 卡片按钮口径：已安装且有新版时按钮标「更新」，
/// 动作必须真更新本机应用——始终挑 iOS IPA/TIPA，不跟随
/// 下载包系统设置去下 Windows 等桌面包冒充更新（下完角标
/// 还在）。未装/无更新时按钮是「下载」，才按所选系统挑包，
/// 非 iOS 包仅下载保存。
({DownloadPlatform platform, bool isUpdate}) cardDownloadPlan({
  required bool hasUpdate,
  required DownloadPlatform selectedPlatform,
}) => hasUpdate
    ? (platform: DownloadPlatform.ios, isUpdate: true)
    : (platform: selectedPlatform, isUpdate: false);

/// 按所选系统挑包：iOS 沿用原架构挑包（默认 arm64 优先）；
/// 桌面系统默认 x64（见 [desktopArchRank]，架构档位排在
/// 扩展名/正式包之前，ARM 安装包不压过 x64 压缩包）；
/// 其他系统优先专用安装包扩展名，其次带系统标记的压缩包，
/// 再按正式包、架构、体积排序。选不到如实返回原因，
/// 调用方仍可手选全部资产。
PickResult pickPlatformAsset(
  List<ReleaseAsset> assets,
  DownloadPlatform platform,
  TargetArch target, {
  List<String> order = defaultPickOrder,
  List<String> identityHints = const [],
  String previousAssetName = '',
}) {
  if (platform == DownloadPlatform.ios) {
    return pickAsset(
      assets,
      target,
      order: order,
      identityHints: identityHints,
      previousAssetName: previousAssetName,
    );
  }
  final candidates = platformAssets(assets, platform);
  if (candidates.isEmpty) {
    return PickResult(
      reason: tr(
        '这个版本没有 ${platform.shortLabel} 包，可手动选择其他资产',
        'No ${platform.shortLabel} package in this version; other assets can be selected manually',
      ),
    );
  }
  int kindRank(ReleaseAsset a) {
    final lower = a.name.toLowerCase();
    if (_isArchiveName(lower)) return 2;
    // 鸿蒙 .hap 是单包、.app 是整包，后者排后。
    if (platform == DownloadPlatform.harmonyNext && lower.endsWith('.app')) {
      return 1;
    }
    return 0;
  }

  bool prerelease(ReleaseAsset a) => const [
    'debug',
    'beta',
    'alpha',
    'nightly',
    'snapshot',
    'preview',
    'canary',
    'dev',
  ].any((w) => _hasToken(a.name.toLowerCase(), w));
  final desktop = _isDesktopPlatform(platform);
  int archRank(ReleaseAsset a) {
    if (desktop) {
      // 桌面不沿用本机目标架构（默认 arm64）：默认 x64，
      // 无 x64 标记时选无标记包，ARM 仅无其他可选时（P1-1）。
      // macOS 恒 universal 最优先、其次 x64；其他桌面系统
      // 仅设置明确选「通用包优先」时通用包排到 x64 前。
      // 桌面架构独立设置需 lhj 拍板，本版不做。
      return desktopArchRank(
        a.name,
        universalFirst:
            platform == DownloadPlatform.macos ||
            target == TargetArch.universal,
      );
    }
    final archs = assetArchs(a.name);
    if (target == TargetArch.universal || archs.isEmpty) return 1;
    if (archs.contains(target)) return 0;
    return 2;
  }

  candidates.sort((a, b) {
    // 桌面架构档位最优先：ARM 版专用安装包也不能压过
    // x64/无标记包，否则普通电脑下完装不了（P1-1）。
    var by = desktop
        ? archRank(a).compareTo(archRank(b))
        : kindRank(a).compareTo(kindRank(b));
    if (by != 0) return by;
    by = desktop
        ? kindRank(a).compareTo(kindRank(b))
        : (prerelease(a) ? 1 : 0).compareTo(prerelease(b) ? 1 : 0);
    if (by != 0) return by;
    by = desktop
        ? (prerelease(a) ? 1 : 0).compareTo(prerelease(b) ? 1 : 0)
        : archRank(a).compareTo(archRank(b));
    if (by != 0) return by;
    // 产品身份先于体积：同系统多变体不按最小体积乱选。
    by =
        assetIdentityRank(
          a.name,
          identityHints: identityHints,
          previousAssetName: previousAssetName,
        ).compareTo(
          assetIdentityRank(
            b.name,
            identityHints: identityHints,
            previousAssetName: previousAssetName,
          ),
        );
    if (by != 0) return by;
    by = (a.size <= 0 ? 1 << 61 : a.size).compareTo(
      b.size <= 0 ? 1 << 61 : b.size,
    );
    if (by != 0) return by;
    return a.name.compareTo(b.name);
  });
  final chosen = candidates.first;
  final String reason;
  if (desktop) {
    // 理由按选中包的实际分类生成（7.8）：不再一律「默认
    // x64」——只有 ARM/其他架构包时明示，弱 64 位/无标记
    // 如实说未标明架构，不冒充已确认 x64。
    final cls = _classifyDesktopArch(chosen.name);
    final kinds = candidates
        .map((a) => _classifyDesktopArch(a.name).kind)
        .toSet();
    final onlyArm = kinds.every(
      (k) => k == _DesktopArch.arm64 || k == _DesktopArch.arm32,
    );
    reason = switch (cls.kind) {
      _DesktopArch.arm64 || _DesktopArch.arm32 when onlyArm => tr(
        '只有 ARM 架构的 ${platform.shortLabel} 包，仅下载保存',
        'Only an ARM ${platform.shortLabel} package is available; download only',
      ),
      _DesktopArch.arm64 || _DesktopArch.arm32 => tr(
        '无 x64/通用包，已挑 ${cls.label} 架构的 ${platform.shortLabel} 包，仅下载保存',
        'No x64/universal package; selected the ${cls.label} ${platform.shortLabel} package; download only',
      ),
      _DesktopArch.other => tr(
        '只有 ${cls.label} 等其他架构的 ${platform.shortLabel} 包，普通电脑多半装不了，仅下载保存',
        'Only a ${cls.label} (other-architecture) ${platform.shortLabel} package is available, which most computers cannot install; download only',
      ),
      _DesktopArch.x64 => tr(
        '已按 ${platform.shortLabel} 挑包（x64 架构），仅下载保存',
        'Selected for ${platform.shortLabel} (x64); download only',
      ),
      _DesktopArch.weakX64 => tr(
        '已按 ${platform.shortLabel} 挑包（带 64 位标记、未标明具体架构），仅下载保存',
        'Selected for ${platform.shortLabel} (marked 64-bit, architecture not specified); download only',
      ),
      _DesktopArch.universal => tr(
        '已按 ${platform.shortLabel} 挑包（通用包 universal），仅下载保存',
        'Selected for ${platform.shortLabel} (universal package); download only',
      ),
      _DesktopArch.unmarked => tr(
        '已按 ${platform.shortLabel} 挑包（无架构标记），仅下载保存',
        'Selected for ${platform.shortLabel} (no architecture marker); download only',
      ),
      _DesktopArch.x86 => tr(
        '无 x64/通用包，已挑 x86 32 位的 ${platform.shortLabel} 包，仅下载保存',
        'No x64/universal package; selected the x86 32-bit ${platform.shortLabel} package; download only',
      ),
    };
  } else {
    reason = tr(
      '已按 ${platform.shortLabel} 挑包，仅下载保存',
      'Selected for ${platform.shortLabel}; download only',
    );
  }
  return PickResult(
    asset: chosen,
    reason: reason,
    candidates: candidates.length,
  );
}

/// 版本比较结论。
enum VersionVerdict {
  /// 最新 tag 明确高于已装版本。
  newer,

  /// 已装版本不低于最新 tag。
  upToDate,

  /// 判不了新旧（格式不规范），如实标「版本待确认」不假报。
  unknown,
}

class VersionCompare {
  const VersionCompare(
    this.verdict, {
    this.latest = '',
    this.installed = '',
    this.assetChange = AssetIdentityChange.unknown,
    this.assetRecheckNeeded = false,
  });

  final VersionVerdict verdict;

  /// 归一后的最新版本号（展示用）。
  final String latest;

  /// 归一后的已装版本号（展示用）。
  final String installed;

  /// 当前资产与已装/上次记录资产的身份比对结果。
  final AssetIdentityChange assetChange;

  /// 明示未知态（beta13 找茬 P1-5/P1-6）：资产包
  /// build（versionCode 字段）未知，结论只到「tag 更新」或「同 tag
  /// 资产已变更」为止，不能声称已确认可装/不误报/
  /// 不漏报；须下载后解析 build 复核再安装，
  /// 复核停装后靠已知 build/否决记录不再重复
  /// 提示同一资产。build 已知时恒为 false。
  final bool assetRecheckNeeded;
}

/// 资产身份与基线（已装记录/上次检查记录）的比对结果。
enum AssetIdentityChange {
  /// 无基线或字段不可比（只有大小相同、无 digest/
  /// updated_at）：判不了资产换没换，不冒充未变更。
  unknown,

  /// digest 相同，或大小+updated_at 都相同：同一资产。
  unchanged,

  /// digest 不同，或大小/updated_at 任一不同：
  /// 资产已被同名重发/替换（内容可能更新也可能
  /// 同版重打，versionCode 仍须下载复核）。
  changed,
}

String _normDigest(String digest) {
  var d = digest.trim().toLowerCase();
  if (d.startsWith('sha256:')) d = d.substring(7);
  return d;
}

/// 资产身份比对（找茬 P1-5）：digest 是最强证据，
/// 两边都有时以它定论（同 digest 重传 updated_at
/// 变了也还是同一内容）；无 digest 时大小或
/// updated_at 任一不同判已变更，两者都相同判
/// 未变更；只有大小相同判不了（同大小可换内容），
/// 如实 unknown，调用方记录本次指纹作下次基线，
/// 不声称本次已确认无同名重发。
bool _sameInstant(String a, String b) {
  final x = a.trim(), y = b.trim();
  if (x == y) return true;
  final px = DateTime.tryParse(x), py = DateTime.tryParse(y);
  return px != null && py != null && px.toUtc() == py.toUtc();
}

AssetIdentityChange compareAssetIdentity({
  String baselineDigest = '',
  String currentDigest = '',
  int baselineSize = 0,
  int currentSize = 0,
  String baselineUpdatedAt = '',
  String currentUpdatedAt = '',
}) {
  final baseDigest = _normDigest(baselineDigest);
  final curDigest = _normDigest(currentDigest);
  if (baseDigest.isNotEmpty && curDigest.isNotEmpty) {
    return baseDigest == curDigest
        ? AssetIdentityChange.unchanged
        : AssetIdentityChange.changed;
  }
  final sizeComparable = baselineSize > 0 && currentSize > 0;
  final updatedComparable =
      baselineUpdatedAt.trim().isNotEmpty && currentUpdatedAt.trim().isNotEmpty;
  if (sizeComparable && baselineSize != currentSize) {
    return AssetIdentityChange.changed;
  }
  if (updatedComparable && !_sameInstant(baselineUpdatedAt, currentUpdatedAt)) {
    return AssetIdentityChange.changed;
  }
  if (sizeComparable && updatedComparable) {
    return AssetIdentityChange.unchanged;
  }
  if (updatedComparable) return AssetIdentityChange.unchanged;
  return AssetIdentityChange.unknown;
}

/// 否决/待安装记录与当前资产是否同一资产（找茬
/// P1-7，后台 BackgroundUpdate.kt 同口径移植）：
/// 两边都有 digest 时 digest 相同即同一资产（换
/// tag/文件名重发同一内容也算同一资产，不重复下）；
/// 无 digest 时仓库/tag/资产名/大小/updated_at/
/// 地址须全同才算同一，任一不同都是新资产可重试。
/// 字段缺失（大小 0、updated_at 空）时只比已有
/// 字段，全缺失到只剩仓库/tag/名也认同一——无
/// 信息区分新旧时宁可不重复下载，手动下载不受限。
bool sameAssetIdentity({
  required String baselineFullName,
  required String baselineTag,
  required String baselineAssetName,
  String baselineDigest = '',
  int baselineSize = 0,
  String baselineUpdatedAt = '',
  String baselineUrl = '',
  required String currentFullName,
  required String currentTag,
  required String currentAssetName,
  String currentDigest = '',
  int currentSize = 0,
  String currentUpdatedAt = '',
  String currentUrl = '',
}) {
  final baseDigest = _normDigest(baselineDigest);
  final curDigest = _normDigest(currentDigest);
  if (baseDigest.isNotEmpty && curDigest.isNotEmpty) {
    return baseDigest == curDigest;
  }
  if (baselineFullName.toLowerCase() != currentFullName.toLowerCase() ||
      baselineTag != currentTag ||
      baselineAssetName != currentAssetName) {
    return false;
  }
  if (baselineSize > 0 && currentSize > 0 && baselineSize != currentSize) {
    return false;
  }
  if (baselineUpdatedAt.trim().isNotEmpty &&
      currentUpdatedAt.trim().isNotEmpty &&
      baselineUpdatedAt.trim() != currentUpdatedAt.trim()) {
    return false;
  }
  if (baselineUrl.isNotEmpty &&
      currentUrl.isNotEmpty &&
      baselineUrl != currentUrl) {
    return false;
  }
  return true;
}

/// 否决记录是否仍适用于当前资产（找茬 P1-7）：
/// 同一资产默认否决、不再下载；唯一例外是降级类
/// 否决（否决时资产 versionCode 不高于当时已装）
/// 且已装已降到资产 versionCode 以下（卸载重装
/// 旧版后该包重新可装），才放行重试。签名/包名/
/// digest 类否决不因已装变化放行，只等新资产。
bool assetVetoApplies({
  required bool sameAsset,
  int vetoAssetVersionCode = 0,
  int vetoInstalledVersionCode = 0,
  int installedVersionCode = 0,
}) {
  if (!sameAsset) return false;
  if (vetoAssetVersionCode > 0 &&
      installedVersionCode > 0 &&
      vetoAssetVersionCode <= vetoInstalledVersionCode &&
      vetoAssetVersionCode > installedVersionCode) {
    return false;
  }
  return true;
}

/// prerelease 标签（阶段序见 [_prereleaseRank]）。
const _prereleaseLabels =
    'alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone';

/// 解析后的版本：归一串（展示/正式版判定用，不含修订段，
/// 与既有口径一致）+ 修订段次序键（只进比较全序，见
/// [compareVersionTags]）。修订段指同主版本热修复后缀：
/// .r2 / -r2 / -hotfix2 / 1.0a2 的字母后缀，数字作次序——
/// 旧实现归一后只剩基础版，oss-179.r2 对 r1、1.0-hotfix2、
/// 1.0a2 全判同版漏报（找茬 P1-9）。
class _ParsedVersion {
  const _ParsedVersion(this.normalized, this.revision);

  final String normalized;

  /// 修订次序键：无修订为空（比较时按 0）；rN/hotfixN 为
  /// [N, …]，字母后缀为 [字母序, 数字]（1.0a2=[1,2]、
  /// 1.0b=[2,0]），同基础版内逐段比，缺段按 0。
  final List<int> revision;
}

/// 归一版本号：去 v 前缀、去构建元数据（+xxx），保留 prerelease 语义。
/// 形如 v1.4.92 / 1.4.92-beta.1 / release-2.0-rc1 / 1.0beta2 抽出
/// 1.4.92 / 1.4.92-beta.1 / 2.0-rc.1 / 1.0-beta.2；抽不出返回空串。
/// -stable/-final/-release 后缀视为正式版（不带 prerelease 标签）。
/// 数字段不限段数（1.2.3.4.5 全保留），prerelease 序号尾巴
/// （beta.1.10）整段保留逐段比较，不截断成 beta.1。
/// 修订段（.r2/-hotfix2/1.0a2）不进归一串（展示与正式版
/// 判定不变，hotfix 仍是正式版），只在比较全序里作次序。
String normalizeVersion(String raw) => _parseVersion(raw)?.normalized ?? '';

_ParsedVersion? _parseVersion(String raw) {
  var v = raw.trim();
  if (v.isEmpty) return null;
  v = v.split('+').first;
  // 组：1=基础数字段 2=prerelease/stable 标签 3=标签序号
  // 4=r 修订数字段 5=hotfix 修订数字段 6=字母后缀 7=字母后数字。
  // r/hotfix 可带 [-_. ] 分隔或紧贴（179.r2 / 1.0-hotfix2 /
  // 1.0r2）；字母后缀只认紧贴单字母（1.0a2），带分隔的
  // -arm64 等架构/名字后缀不冒充修订。prerelease 标签优先
  // 于字母后缀（1.0beta2 是 beta 阶段，不是字母修订 b）。
  final matches = RegExp(
    '(\\d+(?:\\.\\d+)*)'
    '(?:[-_ ]?($_prereleaseLabels|stable|final|release)'
    '(?:[._-]?(\\d+(?:\\.\\d+)*))?)?'
    '(?:[-_. ]?r(\\d+(?:\\.\\d+)*)'
    '|[-_. ]?hotfix[._-]?(\\d+(?:\\.\\d+)*)'
    '|([a-z])(\\d*)(?![a-z]))?',
    caseSensitive: false,
  ).allMatches(v).toList();
  if (matches.isEmpty) return null;
  // 紧贴字母后的数字段不是主版本：oss-98.r530.6183b01 的
  // r530.6183 是修订/哈希、6183b01 尾巴同理，app2 的 2 是
  // 名字数字；旧实现优先带小数点段会把 530.6183 当主版本，
  // 把降级误报更新、真更新漏报（lhj 2026-12-25 HMA-OSS）。
  // v/V 前缀是版本标记保留；全滤掉则判不了、不假报。
  bool letterAdjacent(RegExpMatch m) {
    if (m.start == 0) return false;
    final prev = v[m.start - 1];
    final code = prev.codeUnitAt(0);
    final isLetter = (code >= 65 && code <= 90) || (code >= 97 && code <= 122);
    return isLetter && prev != 'v' && prev != 'V';
  }

  // 修订段后的 .数字尾巴是哈希/构建尾巴（oss-98.r530.6183.9999
  // 的 6183.9999），不是另一个带小数点的版本号：紧跟上一段
  // 匹配、只隔一个 '.' 的数字段不作候选，防它被「优先带
  // 小数点段」选中冒充主版本。
  final usable = <RegExpMatch>[];
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    if (letterAdjacent(m)) continue;
    if (i > 0 && matches[i - 1].end == m.start - 1 && v[m.start - 1] == '.') {
      continue;
    }
    usable.add(m);
  }
  if (usable.isEmpty) return null;
  bool isDatePrefix(RegExpMatch m) {
    final g = m.group(1)!;
    final first = int.tryParse(g.split('.').first) ?? 0;
    return (g.length == 8 && !g.contains('.') && first > 20000000) ||
        (first >= 2020 && first <= 2100 && g.split('.').length >= 3);
  }

  // tag 带日期前缀（如 20261223-v4.1.7 / 2026.12.23-4.1.7）时跳过
  // 日期段取后面的版本号；日期段后没有别的版本号时它本身就是
  // calver 版本号，不丢弃。名字里的孤立数字（如 app2-v1.0 的 2）
  // 不是版本：优先带小数点的段，其次带 prerelease 标签的段。
  final candidates = [
    for (var i = 0; i < usable.length; i++)
      if (!(isDatePrefix(usable[i]) && i + 1 < usable.length)) usable[i],
  ];
  for (final m in candidates) {
    if (m.group(1)!.contains('.')) return _parsed(m);
  }
  for (final m in candidates) {
    if (m.group(2) != null) return _parsed(m);
  }
  return _parsed(candidates.first);
}

_ParsedVersion _parsed(RegExpMatch m) {
  final base = m.group(1)!;
  final label = m.group(2)?.toLowerCase();
  final normalized =
      (label == null ||
          label == 'stable' ||
          label == 'final' ||
          label == 'release')
      ? base
      : (m.group(3) == null ? '$base-$label' : '$base-$label.${m.group(3)}');
  // 修订次序键（见 _ParsedVersion.revision）；超大数字段
  // 解析失败按 0，不让异常 tag 把比较打崩。
  List<int> nums(String s) =>
      s.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  final revision = switch ((m.group(4), m.group(5), m.group(6))) {
    (final r?, _, _) => nums(r),
    (_, final hotfix?, _) => nums(hotfix),
    (_, _, final letter?) => [
      letter.toLowerCase().codeUnitAt(0) - 96, // a=1 … z=26
      int.tryParse(m.group(7) ?? '') ?? 0,
    ],
    _ => const <int>[],
  };
  return _ParsedVersion(normalized, revision);
}

/// tag 本身带 prerelease 标签（-preview/-beta/-rc 等）：后端列表
/// 缺 prerelease 字段时靠它识别旧预览版，不把字段缺失当正式版。
bool isPrereleaseVersionTag(String tag) => normalizeVersion(tag).contains('-');

/// tag 是可判读的正式版版本号（无 prerelease 标签）。
bool isFormalVersionTag(String tag) {
  final v = normalizeVersion(tag);
  return v.isNotEmpty && !v.contains('-');
}

List<int>? _parts(String normalized) {
  if (normalized.isEmpty) return null;
  final base = normalized.split('-').first;
  final parts = base.split('.').map(int.tryParse).toList();
  if (parts.any((p) => p == null)) return null;
  return parts.cast<int>();
}

/// prerelease 阶段序：dev/nightly < alpha < beta < preview/pre < rc < 正式。
int _prereleaseRank(String normalized) {
  final dash = normalized.indexOf('-');
  if (dash < 0) return 100; // 正式版最高
  final label = normalized.substring(dash + 1).split('.').first;
  return switch (label) {
    'dev' || 'nightly' || 'snapshot' || 'canary' => 10,
    'alpha' || 'milestone' => 20,
    'beta' => 30,
    'preview' || 'pre' => 40,
    'rc' => 50,
    _ => 45,
  };
}

List<int> _prereleaseNums(String normalized) {
  final dash = normalized.indexOf('-');
  if (dash < 0) return const [];
  return normalized
      .substring(dash + 1)
      .split('.')
      .skip(1)
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
}

int _compareIntLists(List<int> a, List<int> b) {
  final len = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < len; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// 严格全序比较两个版本/tag：负=a 旧、0=等价、正=a 新；
/// 任一边抽不出数字段返回 null（判不了，不假报）。
/// 可直接作 sort 比较器（等价返回 0，不破坏排序全序）。
/// 次序：基础数字段 → prerelease 阶段/序号 → 修订段
/// （.rN/-hotfixN/字母后缀，同主版本热修复判新，找茬
/// P1-9）。基础段仍最优先：oss-98.r530 旧于 oss-179、
/// oss-180.r1.2 新于 oss-179，beta9 降级误报修复不回退；
/// 1.0-hotfix2 新于 1.0、旧于 1.0.1，1.0-rc1 仍旧于 1.0。
int? compareVersionTags(String a, String b) {
  final parsedA = _parseVersion(a);
  final parsedB = _parseVersion(b);
  if (parsedA == null || parsedB == null) return null;
  final pa = _parts(parsedA.normalized);
  final pb = _parts(parsedB.normalized);
  if (pa == null || pb == null) return null;
  final byBase = _compareIntLists(pa, pb);
  if (byBase != 0) return byBase;
  // 数字段相等：比 prerelease 阶段与序号（逐段，缺段按 0）。
  final rankA = _prereleaseRank(parsedA.normalized);
  final rankB = _prereleaseRank(parsedB.normalized);
  if (rankA != rankB) return rankA.compareTo(rankB);
  final byPrerelease = _compareIntLists(
    _prereleaseNums(parsedA.normalized),
    _prereleaseNums(parsedB.normalized),
  );
  if (byPrerelease != 0) return byPrerelease;
  // 同基础版同阶段：修订段定次序（无修订按 0，
  // oss-179.r2 > oss-179.r1 > oss-179）。
  return _compareIntLists(parsedA.revision, parsedB.revision);
}

/// 语义化比较 tag 与已装 versionName（含 prerelease：
/// 1.0 正式 > 1.0-rc1 > 1.0-beta，同数字段不误报/漏报）。
/// 两边都能抽出数字段才判新旧；任一边抽不出 → unknown，不假报。
///
/// 已知资产包 build 时与 versionName 联合判定：两边
/// build（versionCode 字段存 CFBundleVersion 整数）都已知
/// （>0）时以它为准——tag 新但包 build 不高于已装不是可装
/// 更新（误报且停装后重复提示），同名热修复 build 更高是
/// 真更新（旧判定只比 versionName 漏报），tag 判不了时
/// build 补位。
///
/// 资产 build 未知时不声称不漏报/不误报
/// （beta13 找茬 P1-5/P1-6），改明示未知态：
/// - tag 更新：判 newer 但 [VersionCompare
///   .assetRecheckNeeded]=true，包 versionCode 可能
///   不高于已装，下载复核停装后不再重复提示；
/// - tag 相同且资产身份已变更：仍判已最新不报更新
///   （同版本误报整排可更新为 lhj 真机定版纠正），
///   仅明示待复核；包 build 证实更高才判 newer；
/// - tag 相同且资产未变更：已最新；无基线判不了
///   资产换没换时也判已最新但明示待复核（本次
///   无法确认同名重发，调用方记录指纹作下次基线）。
VersionCompare compareVersions({
  required String latestTag,
  required String installedVersion,
  int latestVersionCode = 0,
  int installedVersionCode = 0,
  AssetIdentityChange assetChange = AssetIdentityChange.unknown,
}) {
  final latest = normalizeVersion(latestTag);
  final installed = normalizeVersion(installedVersion);
  if (latestVersionCode > 0 && installedVersionCode > 0) {
    return VersionCompare(
      latestVersionCode > installedVersionCode
          ? VersionVerdict.newer
          : VersionVerdict.upToDate,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
    );
  }
  final cmp = compareVersionTags(latestTag, installedVersion);
  if (cmp == null) {
    return VersionCompare(
      VersionVerdict.unknown,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      assetRecheckNeeded: assetChange == AssetIdentityChange.changed,
    );
  }
  if (cmp > 0) {
    return VersionCompare(
      VersionVerdict.newer,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      // tag 新但包 build 未知：可能白下一次，
      // 明示复核，不声称已确认可装（P1-6）。
      assetRecheckNeeded: true,
    );
  }
  if (cmp == 0 && assetChange == AssetIdentityChange.changed) {
    // 同版本资产指纹变化不等于有更新（lhj 2026-12-25
    // 真机：4.1.0→v4.1.0 等同版本整排误报可更新）。
    // 指纹差异可能只是数据源口径/重传，包 build
    // 未证实更高前绝不进可更新列表/角标；真热修复
    // build 更高时上方 build 分支已判 newer。
    return VersionCompare(
      VersionVerdict.upToDate,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      // 同 tag 资产已变更：疑似同名热修复，待下载
      // 复核 build，不漏报也不声称已确认。
      assetRecheckNeeded: true,
    );
  }
  return VersionCompare(
    VersionVerdict.upToDate,
    latest: latest,
    installed: installed,
    assetChange: assetChange,
    // tag 不更新且资产未变更才是确认已最新；无基线
    // 判不了时明示本次无法确认同名重发（P1-5）。
    assetRecheckNeeded: cmp == 0 && assetChange == AssetIdentityChange.unknown,
  );
}

/// 资产文件名里可信的版本号（zip 更新防线用，找茬 P1-8）：
/// 只认带小数点的版本段（LSPosed-v1.9.2-release.zip）或
/// v 前缀单整数主版（mod-v179.zip），连同紧跟的修订/
/// prerelease 后缀一并返回供 [compareVersionTags] 比较；
/// 架构标记里的数字（arm64-v8a 的 8）、名字数字不冒充
/// 版本，抽不出返回 null（不凭文件名乱拦）。
String? assetNameVersion(String assetName) {
  final name = assetName.split('/').last;
  final dotted = RegExp(
    r'\d+(?:\.\d+)+(?:[-_. ]?(?:r\d+(?:\.\d+)*|hotfix[._-]?\d+(?:\.\d+)*)|[a-z]\d*(?![a-z])|[-_ ]?(?:alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone)(?:[._-]?\d+(?:\.\d+)*)?)?',
    caseSensitive: false,
  ).firstMatch(name);
  if (dotted != null) return dotted.group(0);
  // v8a/v7a 是架构标记不是 v8 版本：数字后紧跟字母不认。
  final single = RegExp(
    r'(?<![a-z0-9])v(\d+(?![a-z])(?:[-_. ]?(?:r\d+(?:\.\d+)*|hotfix[._-]?\d+(?:\.\d+)*))?)',
    caseSensitive: false,
  ).firstMatch(name);
  return single?.group(1);
}

/// 下载包是否比已装同包更旧（iOS build 口径：versionCode
/// 字段存 CFBundleVersion 整数）：任一边解析不到（0）不拦，
/// 相等/更高放行。更新意图路径下载后用它做最后一道防线，
/// tag 与真实包不一致也不装降级包。
bool isDowngradePackage({
  required int ipaVersionCode,
  required int installedVersionCode,
}) =>
    ipaVersionCode > 0 &&
    installedVersionCode > 0 &&
    ipaVersionCode < installedVersionCode;

/// GitApps 自更新正式版通道下限：正式版 1.5.0 起是 3.2.x 开发者
/// 预览版的通道继任者。预览版数字（3.2.24）比正式版（1.5.0）大，
/// 纯语义比较会把正式版误判为旧版、永远查不到更新，故正式通道
/// 单独判定，不走 [compareVersions] 的数字大小。
const selfFormalChannelFloor = '1.5.0';

/// 只比数字基数段（忽略 prerelease 阶段序）：负=a 基数旧、
/// 0=同基数、正=a 基数新；任一边抽不出返回 null。
int? _compareBaseParts(String a, String b) {
  final pa = _parts(normalizeVersion(a));
  final pb = _parts(normalizeVersion(b));
  if (pa == null || pb == null) return null;
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final av = i < pa.length ? pa[i] : 0;
    final bv = i < pb.length ? pb[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// 自更新候选判定（按已装通道）：
/// - 已装正式版：只认基数更大的正式版，预发布版不回推；
/// - 已装 beta/预览版：更新的预发布版（betaN+1 等）算更新；
///   正式版须数字基数严格大于已装基数才算更新——GitApps 的
///   1.5.0betaN 是正式版 1.5.0 之后发布的修复版，同基数正式版
///   是它的前任而非新版，不能只靠「正式 > beta」的阶段序误报
///   （真机 beta2 被提示更新到 v1.5.0 即此因）；
/// - 唯一例外：旧 3.2.x -preview 通道用户，>=
///   [selfFormalChannelFloor] 的正式版是通道继任者，数字基数
///   更小也算更新。
bool isNewerSelfUpdate({
  required String tag,
  bool prerelease = false,
  required String installedVersion,
}) {
  final cmp = compareVersionTags(tag, installedVersion);
  if (cmp == null) return false;
  final installed = normalizeVersion(installedVersion);
  final installedIsPreview = installed.contains('-');
  // beta/预览通道：预发布版也可作为更新（正式发布仍只给正式版）；
  // 已装正式版时不被预发布版回推。
  if (prerelease || !isFormalVersionTag(tag)) {
    return installedIsPreview && cmp > 0;
  }
  if (!installedIsPreview) return cmp > 0;
  final baseCmp = _compareBaseParts(tag, installedVersion);
  if (baseCmp == null) return false;
  if (baseCmp > 0) return true;
  if (baseCmp == 0) return false; // 同基数正式版是 betaN 的前任
  // 基数更小的正式版：仅旧 -preview 通道认通道继任者，
  // beta 通道不降级回旧正式版。
  if (!installed.contains('-preview')) return false;
  // 已装基数已达到/超过正式通道地板（如 iOS 预览版 1.5.1.4）时，
  // 更旧的正式版不是更新，不降级提示。
  // 旧预览通道是 3.2.x 编号体系（与 1.5.x 不可比大小），
  // 只有它认通道继任；1.5.x 预览版不降级回旧正式版。
  if (!installed.startsWith('3.')) return false;
  final floorCmp = compareVersionTags(tag, selfFormalChannelFloor);
  return floorCmp != null && floorCmp >= 0;
}

/// 详情页版本列表筛选（分段控件与小筛选按钮共用同一状态，
/// 不叠两套筛选互相打架）：全部/稳定版/预发布/有安装包。
enum ReleaseListFilter { all, stable, prerelease, withApk }

/// 按筛选取版本列表（保持原顺序，不重排）：有安装包只认
/// 真带所选系统资产（默认 iOS IPA/TIPA）的 Release，
/// 无包版本不冒充可装。
List<Release> filterReleases(
  List<Release> releases,
  ReleaseListFilter filter, {
  DownloadPlatform platform = DownloadPlatform.ios,
}) => switch (filter) {
  ReleaseListFilter.all => releases,
  ReleaseListFilter.stable => releases.where((r) => !r.prerelease).toList(),
  ReleaseListFilter.prerelease => releases.where((r) => r.prerelease).toList(),
  ReleaseListFilter.withApk =>
    releases
        .where((r) => platformAssets(r.assets, platform).isNotEmpty)
        .toList(),
};
