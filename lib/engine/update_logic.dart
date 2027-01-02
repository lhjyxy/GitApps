// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 自动更新核心逻辑：版本比较 + 按架构挑包。纯函数，单元测试覆盖。
library;

import 'l10n.dart';

import 'models.dart';

/// 目标架构（设置单选，默认 arm64-v8a）。
enum TargetArch {
  auto('auto'),
  arm64('arm64-v8a'),
  arm32('armeabi-v7a'),
  x86_64('x86_64'),
  universal('universal');

  const TargetArch(this.id);
  final String id;

  String get label => switch (this) {
    TargetArch.auto => tr('自动（按本机架构）', 'Auto (this PC)'),
    TargetArch.arm64 => tr('arm64-v8a（64 位 ARM）', 'arm64-v8a (64-bit ARM)'),
    TargetArch.arm32 => tr('armeabi-v7a（32 位 ARM）', 'armeabi-v7a (32-bit ARM)'),
    TargetArch.x86_64 => 'x86_64',
    TargetArch.universal => tr('通用包优先', 'Universal package first'),
  };

  static TargetArch fromId(String? id) =>
      values.firstWhere((a) => a.id == id, orElse: () => TargetArch.auto);

  /// 自动挡解析：按本机进程实际架构（Abi 名，如 windows_x64 /
  /// windows_arm64）。x64 版跑在 ARM64 电脑仿真下进程为 x64，
  /// 默认挑 x64 包保证能装能跑；手动可覆盖选 arm64 原生包。
  TargetArch resolve(String abiName) {
    if (this != TargetArch.auto) return this;
    final a = abiName.toLowerCase();
    if (a.contains('arm64') || a.contains('aarch64')) return TargetArch.arm64;
    if (a.contains('arm')) return TargetArch.arm32;
    return TargetArch.x86_64;
  }
}

/// 下载包系统（设置单选，默认 Android）：详情页最新版/资源/
/// 筛选/统计与卡片下载都按所选系统挑包；非安卓包只下载保存，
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
    DownloadPlatform.ios => 'iOS（IPA）',
    DownloadPlatform.all => tr('全部资产', 'All assets'),
  };

  /// 设置行尾只显示包名（用户定版：如 APK，不写 Android（APK））。
  String get packageLabel => switch (this) {
    DownloadPlatform.android => 'APK',
    DownloadPlatform.harmonyNext => 'HAP',
    DownloadPlatform.windows => 'EXE',
    DownloadPlatform.macos => 'DMG',
    DownloadPlatform.linux => 'DEB',
    DownloadPlatform.ios => 'IPA',
    DownloadPlatform.all => tr('全部', 'All'),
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
      '下载后按安装方式在本机安装',
      'Download and install on this device',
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
      '认 IPA，仅下载保存，侧载工具另行安装',
      'Matches IPA; download only for sideloading tools',
    ),
    DownloadPlatform.all => tr(
      '不按系统筛，优先正式版可下载资产',
      'No platform filter; prefers stable downloadable assets',
    ),
  };

  static DownloadPlatform fromId(String? id) => values.firstWhere(
    (p) => p.id == id,
    orElse: () => DownloadPlatform.android,
  );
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
    // PlainApp-4.0.18-Old-32bit.apk：32bit 是 32 位包标记，
    // 不识别会被当无架构通用包、甚至跟随上次误选毒化。
    '32bit',
    '32-bit',
    '32_bit',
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

/// 明确不是可装 APK 的资产（即使名字里带 apk 字样也排除）。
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
  // 词界匹配，resources.apk 不被 sources 子串误伤。
  const excludedWords = [
    'source-code',
    'source_code',
    'sources',
    'source',
    'checksum',
    'checksums',
    'sha256sum',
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

  /// 参与判定的 APK 资产数。
  final int candidates;

  bool get found => asset != null;
}

/// 按目标架构从 Release 资产里挑包。
///
/// 规则（交付说明与 UI 同口径）：
/// 1. 只考虑 .apk，排除源码包/.aab/校验文件等；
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
/// 给两个 zip——一个安装包、一个 Root 模块包——旧挑包只按
/// 正式包/架构/最小体积排序，体积小的模块包被当成已装应用
/// 的更新包下载，装时提示旧版本。APK 同理（manager 与
/// companion、主包与 lite 等）。产品身份是正确性问题，
/// 排在体积等偏好准则之前：
/// 0 与上次下载/更新的资产同名身份（去版本号/架构/渠道词后
///   词集一致）——更新必须跟随上次装的那个产品；
/// 1 安装包/管理器角色（installer/manager/app/android 等）；
/// 2 主包（与仓库名/应用名吻合且无变体词）；
/// 3 无变体词的主包形态（无身份线索时）；
/// 4 其他变体（lite/foss/gms/tv 等）；
/// 5 模块/刷入角色（module/magisk/kernelsu/recovery 等）——
///   对已装应用的更新降档；只有模块包时仍可选（LSPosed 类）。
const _moduleRoleWords = [
  'hub',
  'compat',
  'bridge',
  'shim',
  'stub',
  'loader',
  'module',
  'magisk',
  'kernelsu',
  'apatch',
  'flashable',
  'recovery',
  'twrp',
  'addon',
  'plugin',
  'feed',
  'companion',
  'helper',
];
const _installerRoleWords = ['installer', 'manager', 'companion'];
const _variantWords = [
  'old',
  'legacy',
  '32bit',
  'drop',
  'dropin',
  'compat',
  'hub',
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
  'watch',
  'wearos',
  'androidtv',
  'desktop',
  'automotive',
  'portable',
  'standalone',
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

/// 设备形态判定（Keyguard 反馈）：同一 Release 同时给
/// Keyguard-Mobile 与 Keyguard-Watch 两个 APK 时，旧逻辑
/// 两者同档、按最小体积选中 Watch 版，手机已装最新仍弹
/// 更新。手机默认只认 mobile/phone/android/handheld 等
/// 手机形态；watch/wear/tv/desktop 等非手机形态在有手机
/// 或无标记候选时直接排除（手动选资源仍可改选），只有
/// 非手机包时才保留可选。词界匹配防 watchtower 误伤。
const _phoneFormWords = ['mobile', 'phone', 'handheld', 'android'];
const _nonPhoneFormWords = [
  'watch',
  'wear',
  'wearos',
  'wear-os',
  'tv',
  'androidtv',
  'android-tv',
  'automotive',
  'desktop',
  'windows',
  'macos',
  'linux',
  'ios',
  'chromeos',
  'quest',
  'vr',
  'headset',
];

bool isNonPhoneAsset(String name) =>
    _nonPhoneFormWords.any((w) => _hasToken(name.toLowerCase(), w));

bool isPhoneAsset(String name) =>
    !isNonPhoneAsset(name) &&
    _phoneFormWords.any((w) => _hasToken(name.toLowerCase(), w));

/// 0 手机形态，1 无形态标记，2 非手机形态。
int assetFormFactorRank(String name) =>
    isNonPhoneAsset(name) ? 2 : (isPhoneAsset(name) ? 0 : 1);

/// 有手机/无标记候选时剔除非手机形态（含上次误选 Watch
/// 的缓存毒化：previousAssetName 不得把手机更新带回
/// Watch）；只有非手机包时原样保留。
List<ReleaseAsset> _preferPhoneAssets(List<ReleaseAsset> assets) {
  if (assets.any((a) => assetFormFactorRank(a.name) < 2)) {
    return assets.where((a) => assetFormFactorRank(a.name) < 2).toList();
  }
  return assets;
}

/// 去掉版本号/架构/渠道/扩展名后的资产身份词集，
/// 供与上次资产名比对（Foo-v1-installer.zip 与
/// Foo-v2-installer.zip 身份一致，module 版不一致）。
Set<String> _assetIdentityTokens(String name) {
  const drop = {
    'apk',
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
            !RegExp(r'^[vr]?\d+(\.\d+)*$').hasMatch(t) &&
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
    // 上次资产身份不得毒化：有身份线索时，上次资产须与
    // 线索相符才跟随（误选伴侣包缓存不能永久跟随）。
    final prevHasVariant =
        _variantWords.any(
          (w) => _hasToken(previousAssetName.toLowerCase(), w),
        ) ||
        _hasRoleWord(previousAssetName.toLowerCase(), _moduleRoleWords);
    final prevMatchesHint =
        !prevHasVariant &&
        (identityHints.isEmpty ||
            identityHints.any((hint) {
              final ht = _assetIdentityTokens(hint);
              return ht.isNotEmpty && ht.every(prev.contains);
            }));
    if (prevMatchesHint &&
        prev.isNotEmpty &&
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
      _hasToken(lower, 'android') ||
      _hasToken(lower, 'mobile') ||
      _hasToken(lower, 'phone') ||
      _hasToken(lower, 'client') ||
      _hasToken(lower, 'gui');
  if (isInstaller) return 1;
  final hasVariant = _variantWords.any((w) => _hasToken(lower, w));
  if (hintHit && !hasVariant) {
    // 与仓库/应用名完全吻合（去版本后无多余身份词）才是
    // 正式主包；多出 compat/hub/drop 等词的是变体，
    // 不能靠体积小被选中（ShizukuX Compat-Hub 反馈）。
    final mine = _assetIdentityTokens(name);
    final exact = identityHints.any((hint) {
      final ht = _assetIdentityTokens(hint);
      return ht.isNotEmpty && mine.length == ht.length && mine.containsAll(ht);
    });
    return exact ? 2 : 4;
  }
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
  final apks = assets
      .where((a) => a.isApk && !_isExcludedAsset(a.name.toLowerCase()))
      .toList();
  if (apks.isEmpty) {
    return PickResult(
      reason: tr(
        '这个版本没有可安装的 APK 资产',
        'There are no installable APK assets for this version',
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

  final usable = _preferPhoneAssets(apks.where((a) => rank(a) < 3).toList());
  if (usable.isEmpty) {
    final others = apks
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
      candidates: apks.length,
    );
  }

  bool isAuxRoleName(String name) {
    final lower = name.toLowerCase();
    return const [
      'hub',
      'compat',
      'drop',
      'bridge',
      'shim',
      'stub',
    ].any((w) => _hasToken(lower, w));
  }

  // 只有辅助角色包（Compat-Hub/Drop-In 等）时不自动下，
  // 让用户手动选，防误装小包。
  if (usable.every((a) => isAuxRoleName(a.name))) {
    return PickResult(
      reason: tr(
        '这个版本只有辅助包（如 Compat-Hub/Drop-In），请手动选择要下载的资源',
        'This version only has auxiliary packages (e.g. Compat-Hub/Drop-In); please select manually',
      ),
      candidates: apks.length,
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
    // 设备形态最先：mobile/android 手机包优先于无标记包，
    // 非手机形态已在候选池剔除（Keyguard Watch 反馈）。
    final byForm = assetFormFactorRank(a.name)
        .compareTo(assetFormFactorRank(b.name));
    if (byForm != 0) return byForm;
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
      candidates: apks.length,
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
    candidates: apks.length,
  );
}

/// 无可安装 APK 时的 zip 兜底资产（LSPosed 等模块类应用直接用
/// zip 安装/刷入）：只认 .zip，排除源码包/校验文件；正式包优先于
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
  final usable = _preferPhoneAssets(zips.where((a) => archRank(a) < 3).toList())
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
    DownloadPlatform.android => asset.isApk && !_isExcludedAsset(lower),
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
    DownloadPlatform.ios => lower.endsWith('.ipa'),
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
/// 只在桌面挑包里认，不进全局架构词表，免得安卓 APK 名里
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

/// 卡片按钮口径（找茬 P1-2）：已安装且有新版时按钮标「更新」，
/// 动作必须真更新本机应用——始终挑 Android APK，不跟随下载包
/// 系统设置去下 Windows 等桌面包冒充更新（下完角标还在）。
/// 未装/无更新时按钮是「下载」，才按所选系统挑包，
/// 非安卓包仅下载保存。
({DownloadPlatform platform, bool isUpdate}) cardDownloadPlan({
  required bool hasUpdate,
  required DownloadPlatform selectedPlatform,
  bool hostIsWindows = false,
}) => hasUpdate
    ? (
        platform: hostIsWindows
            ? DownloadPlatform.windows
            : DownloadPlatform.android,
        isUpdate: true,
      )
    : (platform: selectedPlatform, isUpdate: false);

/// 按所选系统挑包：Android 沿用原架构挑包（默认 arm64 优先）；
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
  if (platform == DownloadPlatform.android) {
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
    // Windows 自更新/更新优先 Setup 安装程序，其次 msi/msix，
    // 再普通 exe，最后 windows 压缩包；apk 永不入候选
    // （platformAssets 已按扩展名过滤）。
    if (platform == DownloadPlatform.windows) {
      if (lower.endsWith('.exe') &&
          (lower.contains('setup') || lower.contains('installer'))) {
        return 0;
      }
      if (lower.endsWith('.msi') ||
          lower.endsWith('.msix') ||
          lower.endsWith('.appx') ||
          lower.endsWith('.msixbundle') ||
          lower.endsWith('.appxbundle')) {
        return 1;
      }
      if (lower.endsWith('.exe')) return 2;
      return 3;
    }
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
      // 桌面不沿用安卓目标架构（默认 arm64）：默认 x64，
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

/// Windows 自更新挑包：只认 Windows 包（Setup exe 优先，
/// 其次 msi/msix，再 exe、windows zip），绝不选 apk；
/// 无 Windows 包返回 asset=null，调用方明示无 Windows 更新。
PickResult pickWindowsSelfUpdateAsset(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> order = defaultPickOrder,
}) {
  final win = platformAssets(assets, DownloadPlatform.windows);
  int tier(ReleaseAsset a) {
    final l = a.name.toLowerCase();
    final arm = l.contains('arm64') || l.contains('aarch64');
    if (l.endsWith('.exe') && (l.contains('setup') || l.contains('installer'))) {
      return arm ? 4 : 0;
    }
    if (l.endsWith('.msi') || l.contains('.msix') || l.contains('.appx')) {
      return arm ? 5 : 1;
    }
    if (l.endsWith('.exe')) return arm ? 6 : 2;
    return arm ? 7 : 3;
  }

  if (win.isEmpty) {
    return pickPlatformAsset(win, DownloadPlatform.windows, target, order: order);
  }
  final best = win.map(tier).reduce((a, b) => a < b ? a : b);
  return pickPlatformAsset(
    win.where((a) => tier(a) == best).toList(),
    DownloadPlatform.windows,
    target,
    order: order,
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
  /// versionCode 未知，结论只到「tag 更新」或「同 tag
  /// 资产已变更」为止，不能声称已确认可装/不误报/
  /// 不漏报；须下载后解析 versionCode 复核再安装，
  /// 复核停装后靠已知 versionCode/否决记录不再重复
  /// 提示同一资产。versionCode 已知时恒为 false。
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
/// 字段缺失（地址/大小缺失）不认同一资产（BUG-010：
/// 旧缓存身份缺失误匹配导致升旧版），须重解析。

/// 完整资产身份匹配（BUG-010）：缓存/记录绑定资产必须
/// 名称+地址+大小齐全且一致，digest/updated_at 任一边
/// 有值另一边必须同值；旧版本缓存身份字段缺失一律不
/// 匹配，返回 false 让上层重解析，绝不拿旧资产的
/// versionCode 冒充当前资产导致升旧版。
bool completeAssetIdentityMatches({
  required String baselineName,
  required String baselineUrl,
  required int baselineSize,
  String baselineDigest = '',
  String baselineUpdatedAt = '',
  required String currentName,
  required String currentUrl,
  required int currentSize,
  String currentDigest = '',
  String currentUpdatedAt = '',
}) {
  if (baselineName.isEmpty ||
      baselineUrl.isEmpty ||
      baselineSize <= 0 ||
      currentName.isEmpty ||
      currentUrl.isEmpty ||
      currentSize <= 0) {
    return false;
  }
  if (baselineName != currentName ||
      baselineUrl != currentUrl ||
      baselineSize != currentSize) {
    return false;
  }
  final bd = _normDigest(baselineDigest);
  final cd = _normDigest(currentDigest);
  if ((bd.isEmpty) != (cd.isEmpty) || (bd.isNotEmpty && bd != cd)) {
    return false;
  }
  final bu = baselineUpdatedAt.trim();
  final cu = currentUpdatedAt.trim();
  if ((bu.isEmpty) != (cu.isEmpty) || (bu.isNotEmpty && bu != cu)) {
    return false;
  }
  return true;
}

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
  // 无 digest 时须完整身份（名称+地址+大小齐全一致，
  // digest/updated_at 一边有另一边必须同值）；旧记录
  // 身份缺失不认同一资产（BUG-010），新资产可重试。
  return completeAssetIdentityMatches(
    baselineName: baselineAssetName,
    baselineUrl: baselineUrl,
    baselineSize: baselineSize,
    baselineDigest: baselineDigest,
    baselineUpdatedAt: baselineUpdatedAt,
    currentName: currentAssetName,
    currentUrl: currentUrl,
    currentSize: currentSize,
    currentDigest: currentDigest,
    currentUpdatedAt: currentUpdatedAt,
  );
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
  const _ParsedVersion(
    this.normalized,
    this.revision, {
    this.prefixChannel = false,
    this.dateBuild = false,
  });

  /// preview-7.0 / Beta-4.3.20 这类通道前缀编号：数字是
  /// 通道内编号，与正式版 versionName 体系不一致，跨体系
  /// 不硬比（QQ 反馈 bdFun/数据备份让升旧版）。
  final bool prefixChannel;

  /// 1.0.335-26121712-01 这类日期构建后缀：与无后缀的
  /// 普通 tag 体系不一致，跨体系不硬比（Monica 样本）。
  final bool dateBuild;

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
  // 通道前缀：vpreview-7.0 / preview-7.0 / Beta-4.3.20。
  // 标签在数字前是通道编号，不是「7.0 正式版」，归一为
  // 7.0-preview 并标记跨体系（见 _ParsedVersion）。
  final prefix = RegExp(
    '^v?($_prereleaseLabels)[-_ ]v?(\\d+(?:\\.\\d+)*)\$',
    caseSensitive: false,
  ).firstMatch(v);
  if (prefix != null) {
    return _ParsedVersion(
      '${prefix.group(2)}-${prefix.group(1)!.toLowerCase()}',
      const [],
      prefixChannel: true,
    );
  }
  // 日期构建后缀：基础版后 -<6 位以上数字>(-数字)*，
  // 如 1.0.335-26121712-01；后缀数字作修订次序，
  // 与无后缀版本跨体系不硬比。
  final dateBuild = RegExp(
    '^(\\d+(?:\\.\\d+)*)-(\\d{6,})(?:[-_.](\\d+(?:[-_.]\\d+)*))?\$',
  ).firstMatch(v);
  if (dateBuild != null) {
    final tail = dateBuild.group(3);
    return _ParsedVersion(dateBuild.group(1)!, [
      int.tryParse(dateBuild.group(2)!) ?? 0,
      if (tail != null)
        ...tail.split(RegExp(r'[-_.]')).map((e) => int.tryParse(e) ?? 0),
    ], dateBuild: true);
  }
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
  // 版本体系不一致不硬比：通道前缀编号 vs 普通版、
  // 日期构建后缀 vs 无后缀，数字大小不代表新旧，
  // 判不了返回 null，上层判 unknown 不乱报更新。
  if (parsedA.prefixChannel != parsedB.prefixChannel) return null;
  if (parsedA.dateBuild != parsedB.dateBuild) return null;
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
/// 已知资产包 versionCode 时与 versionName 联合判定
/// （找茬 P1-7）：两边 versionCode 都已知（>0）时以它
/// 为准——系统只允许 versionCode 更高的包覆盖安装，
/// tag 新但包 versionCode 不高于已装不是可装更新（误报
/// 且停装后重复提示），同名热修复 versionCode 更高是
/// 真更新（旧判定只比 versionName 漏报），tag 判不了
/// 时 versionCode 补位。
///
/// 资产 versionCode 未知时不声称不漏报/不误报
/// （beta13 找茬 P1-5/P1-6），改明示未知态：
/// - tag 更新：判 newer 但 [VersionCompare
///   .assetRecheckNeeded]=true，包 versionCode 可能
///   不高于已装，下载复核停装后不再重复提示；
/// - tag 相同且资产身份已变更：仍判已最新不报更新
///   （同版本误报整排可更新为 lhj 真机定版纠正），
///   仅明示待复核；包 versionCode 证实更高才判 newer；
/// - tag 相同且资产未变更：已最新；无基线判不了
///   资产换没换时也判已最新但明示待复核（本次
///   无法确认同名重发，调用方记录指纹作下次基线）。
VersionCompare compareVersions({
  required String latestTag,
  required String installedVersion,
  int latestVersionCode = 0,
  int installedVersionCode = 0,
  AssetIdentityChange assetChange = AssetIdentityChange.unknown,
  String latestPublishedAt = '',
  String installedPublishedAt = '',
  String assetUpdatedAt = '',
  int installedAtMs = 0,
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
  // 发版时间判定（用户定版）：versionCode 真实优先（上方）；
  // 候选发版早于已装版本对应 Release 发版时是旧发版，
  // 数字再大也不报更新、不降级。标签怪/数字判不了时
  // 候选发版早于已装安装时间同样不报（无法确定不乱报）。
  final latestPub = DateTime.tryParse(latestPublishedAt.trim());
  final installedPub = DateTime.tryParse(installedPublishedAt.trim());
  if (latestPub != null &&
      installedPub != null &&
      latestPub.isBefore(installedPub)) {
    return VersionCompare(
      VersionVerdict.upToDate,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
    );
  }
  if (latestPub != null &&
      installedAtMs > 0 &&
      latestPub.millisecondsSinceEpoch < installedAtMs &&
      compareVersionTags(latestTag, installedVersion) == null) {
    return VersionCompare(
      VersionVerdict.unknown,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      assetRecheckNeeded: true,
    );
  }
  // 版本体系不一致（单数字构建号 tag 818 vs 已装
  // 1.2.0.1884）且资产 versionCode 未知：判不了，
  // 不得把降级/伴侣包报更新（Lawnchair 样本）。
  bool singleSeg(String v) => v.isNotEmpty && !v.split('-').first.contains('.');
  if (singleSeg(latest) != singleSeg(installed)) {
    return VersionCompare(
      VersionVerdict.unknown,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      assetRecheckNeeded: true,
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
      // tag 新但安装包内部版本号未知：可能白下一次，
      // 明示复核，不声称已确认可装（P1-6）。
      assetRecheckNeeded: true,
    );
  }
  if (cmp == 0 && assetChange == AssetIdentityChange.changed) {
    // 同版本资产指纹变化不等于有更新（lhj 2026-12-25
    // 真机：4.1.0→v4.1.0 等同版本整排误报可更新）。
    // 指纹差异可能只是数据源口径/重传，包 versionCode
    // 未证实更高前绝不进可更新列表/角标；真热修复
    // versionCode 更高时上方 versionCode 分支已判 newer。
    return VersionCompare(
      VersionVerdict.upToDate,
      latest: latest,
      installed: installed,
      assetChange: assetChange,
      // 同 tag 资产已变更：疑似同名热修复，待下载
      // 复核 versionCode，不漏报也不声称已确认（P1-5）。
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
  // v 前缀版本优先（带小数点或单整数主版都认）：单整数
  // 主版带 .r修订.哈希时（mod-v98.r530.6183b01.zip），
  // 旧实现先找带小数点段会把 r530.6183 当主版本误报
  // 更新，须与 tag 解析同口径先认 v98 主版、修订/哈希
  // 只作后缀。v8a/v7a 是架构标记不是 v8 版本：数字段
  // 后紧跟字母的 v 匹配跳过，继续找后面的真版本。
  final vPrefixed = RegExp(
    r'(?<![a-z0-9])v(\d+(?:\.\d+)*(?:[-_. ]?(?:r\d+(?:\.\d+)*|hotfix[._-]?\d+(?:\.\d+)*)|[-_ ]?(?:alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone)(?:[._-]?\d+(?:\.\d+)*)?)?)',
    caseSensitive: false,
  );
  for (final m in vPrefixed.allMatches(name)) {
    final next = m.end < name.length ? name[m.end] : '';
    // 数字段后紧跟字母一般是架构/字母修订（v8a、
    // v1.0a2）跳过；但已带 r修订/hotfix/prerelease
    // 后缀时紧跟的字母是哈希尾巴（v98.r530.6183b01
    // 的 b01），主版已确定，放行。
    final hasSuffix = RegExp(
      r'(?:^|[-_. ])(?:r\d|hotfix|alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone)',
      caseSensitive: false,
    ).hasMatch(m.group(1)!);
    if (!hasSuffix && RegExp(r'[a-z]', caseSensitive: false).hasMatch(next)) {
      continue;
    }
    return m.group(1);
  }
  // 无 v 前缀时认带小数点的版本段；紧贴字母后的数字段
  // 是修订/名字数字（mod-98.r530.6183 的 530.6183、
  // build123.456 的 123.456），不冒充主版本，跳过找
  // 后面的真版本段（v 前缀已在上方处理，此处放行 v）。
  final dotted = RegExp(
    r'\d+(?:\.\d+)+(?:[-_. ]?(?:r\d+(?:\.\d+)*|hotfix[._-]?\d+(?:\.\d+)*)|[a-z]\d*(?![a-z])|[-_ ]?(?:alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone)(?:[._-]?\d+(?:\.\d+)*)?)?',
    caseSensitive: false,
  );
  for (final m in dotted.allMatches(name)) {
    if (m.start > 0) {
      final prev = name[m.start - 1];
      final isLetter = RegExp(r'[a-z]', caseSensitive: false).hasMatch(prev);
      if (isLetter && prev != 'v' && prev != 'V') continue;
    }
    return m.group(0);
  }
  return null;
}

/// 更新判定理由（判定表，宁漏不误升旧版）：
/// 三源交叉（tag / 资产文件名内部版本 / 已知资产
/// versionCode）+ 发版时间 + 预发布渠道 + 忽略版本，
/// 任一源明确冲突时降级为 unknown/upToDate，不报更新。
enum UpdateDecisionReason {
  newer,
  upToDate,
  unknown,
  ignoredVersion,
  prereleaseChannel,
  oldReleaseByTime,
  conflictingSources,
  assetVersionMismatch,
  archEncodedVersionCode,
}

class UpdateDecision {
  const UpdateDecision(this.verdict, this.reason, {this.recheckNeeded = false});
  final VersionVerdict verdict;
  final UpdateDecisionReason reason;
  final bool recheckNeeded;
}

/// versionCode 是否疑似分架构编码（split/ABI 前缀把
/// 同一版本放大几十上百倍）：同 tag 时放大倍率异常
/// 不能单独证明是新版，宁漏判 unknown 待下载复核。
bool archEncodedVersionCodeSuspect({
  required int assetVersionCode,
  required int installedVersionCode,
}) {
  if (assetVersionCode <= 0 || installedVersionCode <= 0) return false;
  final hi = assetVersionCode > installedVersionCode
      ? assetVersionCode
      : installedVersionCode;
  final lo = assetVersionCode > installedVersionCode
      ? installedVersionCode
      : assetVersionCode;
  return hi >= lo * 50;
}

/// 更新判定表（前台 checkUpdate 用；后台同口径要点：
/// 预发布不推、旧发版不推、忽略版本不推）：
/// 1 忽略版本精确命中 tag → 已最新；
/// 2 预发布候选 + 已装正式版 + 用户未开预发布更新
///   → 待确认不推送（已装本身预发布通道除外）；
/// 3 候选发版早于已装对应发版 → 旧发版已最新，
///   tag 数字更大也只判待确认（时间与数字冲突）；
/// 4 资产文件名版本与 tag/已装冲突 → 待确认/已最新，
///   已知 versionCode 证实更新时除外；
/// 5 versionCode 与 tag 方向冲突（tag 旧 vc 新多为
///   分架构编码/旧分支）→ 待确认；同 tag vc 放大
///   异常 → 待确认；tag 新 vc 不高于已装 → 已最新
///   （装不上不误报）；
/// 6 其余走 compareVersions（vc 真实优先、发版时间、
///   通道前缀/日期构建跨体系不硬比）。
UpdateDecision decideUpdate({
  required String latestTag,
  required String installedVersion,
  int latestVersionCode = 0,
  int installedVersionCode = 0,
  String assetName = '',
  AssetIdentityChange assetChange = AssetIdentityChange.unknown,
  String latestPublishedAt = '',
  String installedPublishedAt = '',
  String assetUpdatedAt = '',
  int installedAtMs = 0,
  bool candidatePrerelease = false,
  bool allowPrereleaseUpdates = false,
  String ignoredTag = '',
}) {
  if (ignoredTag.isNotEmpty && ignoredTag == latestTag) {
    return const UpdateDecision(
      VersionVerdict.upToDate,
      UpdateDecisionReason.ignoredVersion,
    );
  }
  final installedIsPrerelease = normalizeVersion(installedVersion)
      .contains('-');
  if ((candidatePrerelease || isPrereleaseVersionTag(latestTag)) &&
      !installedIsPrerelease &&
      !allowPrereleaseUpdates) {
    return const UpdateDecision(
      VersionVerdict.unknown,
      UpdateDecisionReason.prereleaseChannel,
    );
  }
  final tagCmp = compareVersionTags(latestTag, installedVersion);
  final latestPub = DateTime.tryParse(latestPublishedAt.trim());
  final installedPub = DateTime.tryParse(installedPublishedAt.trim());
  if (latestPub != null &&
      installedPub != null &&
      latestPub.isBefore(installedPub)) {
    return tagCmp != null && tagCmp > 0
        ? const UpdateDecision(
            VersionVerdict.unknown,
            UpdateDecisionReason.conflictingSources,
            recheckNeeded: true,
          )
        : const UpdateDecision(
            VersionVerdict.upToDate,
            UpdateDecisionReason.oldReleaseByTime,
          );
  }
  final vcKnown = latestVersionCode > 0 && installedVersionCode > 0;
  final vcNewer = vcKnown && latestVersionCode > installedVersionCode;
  final assetVersion = assetName.isEmpty ? null : assetNameVersion(assetName);
  if (assetVersion != null) {
    final assetVsInstalled = compareVersionTags(assetVersion, installedVersion);
    final assetVsTag = compareVersionTags(assetVersion, latestTag);
    if (assetVsInstalled != null &&
        assetVsInstalled < 0 &&
        (tagCmp == null || tagCmp <= 0) &&
        !vcNewer) {
      return const UpdateDecision(
        VersionVerdict.upToDate,
        UpdateDecisionReason.assetVersionMismatch,
      );
    }
    if (assetVsTag != null && assetVsTag < 0 && !vcNewer) {
      // tag 说新版、资产文件名还是旧版：多资产变体选错/
      // 旧包挂新 tag，宁漏判待确认不升旧包。
      return const UpdateDecision(
        VersionVerdict.unknown,
        UpdateDecisionReason.assetVersionMismatch,
        recheckNeeded: true,
      );
    }
    if (assetVsInstalled != null &&
        assetVsInstalled > 0 &&
        tagCmp != null &&
        tagCmp < 0 &&
        !vcNewer) {
      return const UpdateDecision(
        VersionVerdict.unknown,
        UpdateDecisionReason.conflictingSources,
        recheckNeeded: true,
      );
    }
  }
  if (vcKnown) {
    if (vcNewer && tagCmp != null && tagCmp < 0) {
      return const UpdateDecision(
        VersionVerdict.unknown,
        UpdateDecisionReason.conflictingSources,
        recheckNeeded: true,
      );
    }
    if (vcNewer &&
        tagCmp == 0 &&
        archEncodedVersionCodeSuspect(
          assetVersionCode: latestVersionCode,
          installedVersionCode: installedVersionCode,
        )) {
      return const UpdateDecision(
        VersionVerdict.unknown,
        UpdateDecisionReason.archEncodedVersionCode,
        recheckNeeded: true,
      );
    }
  }
  // 第五信号资产更新时间：同 tag 资产在已装之后重传
  // （同名热修复）且 vc 未知，无指纹基线也不能判已最新，
  // 待复核；vc 已知不高于已装时 compareVersions 判已最新。
  final assetUpd = DateTime.tryParse(assetUpdatedAt.trim());
  if (tagCmp == 0 &&
      assetUpd != null &&
      installedAtMs > 0 &&
      assetUpd.millisecondsSinceEpoch > installedAtMs &&
      !vcKnown) {
    return const UpdateDecision(
      VersionVerdict.unknown,
      UpdateDecisionReason.conflictingSources,
      recheckNeeded: true,
    );
  }
  final compare = compareVersions(
    latestTag: latestTag,
    installedVersion: installedVersion,
    latestVersionCode: latestVersionCode,
    installedVersionCode: installedVersionCode,
    assetChange: assetChange,
    latestPublishedAt: latestPublishedAt,
    installedPublishedAt: installedPublishedAt,
    installedAtMs: installedAtMs,
  );
  return UpdateDecision(compare.verdict, switch (compare.verdict) {
    VersionVerdict.newer => UpdateDecisionReason.newer,
    VersionVerdict.upToDate => UpdateDecisionReason.upToDate,
    VersionVerdict.unknown => UpdateDecisionReason.unknown,
  }, recheckNeeded: compare.assetRecheckNeeded);
}

/// 下载包是否比已装同包更旧（versionCode 口径）：任一边
/// 解析不到（0）不拦，相等/更高放行。更新意图路径下载后
/// 用它做最后一道防线，tag 与真实包不一致也不装降级包。
bool isDowngradePackage({
  required int apkVersionCode,
  required int installedVersionCode,
}) =>
    apkVersionCode > 0 &&
    installedVersionCode > 0 &&
    apkVersionCode < installedVersionCode;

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
  final floorCmp = compareVersionTags(tag, selfFormalChannelFloor);
  return floorCmp != null && floorCmp >= 0;
}

/// 详情页版本列表筛选（分段控件与小筛选按钮共用同一状态，
/// 不叠两套筛选互相打架）：全部/稳定版/预发布/有安装包。
enum ReleaseListFilter { all, stable, prerelease, withApk }

/// 按筛选取版本列表（保持原顺序，不重排）：有安装包只认
/// 真带 .apk 资产的 Release，无包版本不冒充可装。
List<Release> filterReleases(
  List<Release> releases,
  ReleaseListFilter filter, {
  DownloadPlatform platform = DownloadPlatform.android,
}) => switch (filter) {
  ReleaseListFilter.all => releases,
  ReleaseListFilter.stable => releases.where((r) => !r.prerelease).toList(),
  ReleaseListFilter.prerelease => releases.where((r) => r.prerelease).toList(),
  ReleaseListFilter.withApk =>
    releases
        .where((r) => platformAssets(r.assets, platform).isNotEmpty)
        .toList(),
};

/// ---- 安装前签名/digest 校验判定（审计 P0） ----
///
/// 背景：旧链路 digest 为空即放行（matchesSha256Digest 空
/// digest 返回 true），下载包与已装应用签名是否一致从不
/// 比对，镜像/中间人给同包名异签名包也能进安装链（系统
/// 安装器对更新会拒装，但静默 root/shizuku 链与首次安装
/// 无此兜底，自更新更必须固定比对自身证书）。
/// 本判定为纯函数：调用方（state）负责取 APK 指纹
/// （PlatformBridge.apkPackageInfo().signingFingerprints）、
/// 已装/自身指纹（installedSigningFingerprints）与 digest
/// 哈希结果，再按 [InstallVerification.allowed] 决定是否
/// 拉起安装；不通过必须明示 [InstallVerification.reason]
/// 并保留安装包，不得静默跳过或假报成功。
/// 口径（用户定版）：已装应用更新无法获取签名不弹窗
/// 直接通过（唯一不弹窗的失败格）；其余所有校验失败
/// （首装无法验证、签名不一致、digest 不符/畸形、自更新
/// 不一致）都弹风险弹窗确认才放行，绝不静默放行；
/// 正常校验通过不弹窗。

/// 归一签名证书 SHA-256 指纹：去冒号/空格、转大写；
/// 非 64 位十六进制返回空串（视为读不到，fail-closed）。
String normalizeSigningFingerprint(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[:\s]'), '').toUpperCase();
  return RegExp(r'^[0-9A-F]{64}$').hasMatch(cleaned) ? cleaned : '';
}

/// 归一指纹集合（证书轮换历史/多签名者全集），坏值剔除。
Set<String> normalizeSigningFingerprints(Iterable<String> raw) => {
  for (final f in raw)
    if (normalizeSigningFingerprint(f).isNotEmpty)
      normalizeSigningFingerprint(f),
};

enum InstallBlockReason {
  none,

  /// 下载包包名与已装应用包名不同：不是签名不一致，
  /// 是不同应用/关联错误，恒停装不给无视风险选项，
  /// 应重新关联到正确仓库。
  packageMismatch,

  /// digest 非空但格式畸形/算法未知，无法校验。
  /// 最高风险弹窗确认才放行，绝不自动放行。
  digestMalformed,

  /// digest 与文件哈希不一致（文件与发布资产不是同一份，
  /// 可能被替换）。最高风险弹窗确认才放行。
  digestMismatch,

  /// 无法获取签名指纹（下载包或已装应用读不到）。
  /// 已装应用更新时按用户定版直接通过不弹窗；首次安装
  /// 才弹「无视风险继续安装」确认，确认才放行。
  fingerprintUnreadable,

  /// APK 签名与已装/自身证书明确不一致（双方都取到）。
  /// 强警告弹窗确认才放行，绝不自动放行（自更新同）。
  fingerprintMismatch,

  /// 无 digest 且无已装签名可比对（首次安装无校验锚点），
  /// 弹「无视风险继续安装」确认后才放行。
  unverifiedNoDigest,
}

class InstallVerification {
  const InstallVerification(this.block, this.reason, [this.detail = '']);

  final InstallBlockReason block;

  /// 明示原因（allowed 时为校验通过说明），UI 直接展示。
  /// 文案区分具体原因：已装指纹读不到 / 下载包指纹读不到
  /// （未签名或签名不可读）/ 双方都读不到 / 签名不一致 /
  /// 无 digest 无锚点，不笼统报「无法获取签名」。
  final String reason;

  /// 机器可读细分（诊断页与矩阵测试用，不含敏感信息）：
  /// verified/digestMalformed/digestMismatch/mismatch/
  /// apkUnreadable/installedUnreadable/bothUnreadable/
  /// noAnchor/selfMismatch/selfUnreadable。
  final String detail;

  bool get allowed => block == InstallBlockReason.none;
}

/// 最近一次签名校验结果（诊断页可见：时间、包名、判定、
/// 原因；不含指纹/令牌等敏感信息）。
class SignatureCheckRecord {
  const SignatureCheckRecord({
    required this.timeMs,
    required this.packageName,
    required this.block,
    required this.detail,
    required this.reason,
    required this.allowed,
    this.repoFullName = '',
    this.tag = '',
    this.confirmedRisk = false,
  });

  final int timeMs;
  final String packageName;
  final String repoFullName;
  final String tag;
  final InstallBlockReason block;
  final String detail;
  final String reason;
  final bool allowed;
  final bool confirmedRisk;

  Map<String, Object?> toJson() => {
    'timeMs': timeMs,
    'packageName': packageName,
    'repoFullName': repoFullName,
    'tag': tag,
    'block': block.name,
    'detail': detail,
    'reason': reason,
    'allowed': allowed,
    'confirmedRisk': confirmedRisk,
  };

  static SignatureCheckRecord? fromJson(Map<String, dynamic> j) {
    final pkg = '${j['packageName'] ?? ''}';
    if (pkg.isEmpty) return null;
    return SignatureCheckRecord(
      timeMs: j['timeMs'] is num ? (j['timeMs'] as num).toInt() : 0,
      packageName: pkg,
      repoFullName: '${j['repoFullName'] ?? ''}',
      tag: '${j['tag'] ?? ''}',
      block: InstallBlockReason.values.firstWhere(
        (b) => b.name == '${j['block'] ?? ''}',
        orElse: () => InstallBlockReason.none,
      ),
      detail: '${j['detail'] ?? ''}',
      reason: '${j['reason'] ?? ''}',
      allowed: j['allowed'] == true,
      confirmedRisk: j['confirmedRisk'] == true,
    );
  }

  /// 诊断页一行摘要（本地时间由 UI 格式化 timeMs）。
  String get summary =>
      '$packageName · ${allowed ? tr('通过', 'passed') : tr('阻断', 'blocked')}'
      '${detail.isEmpty ? '' : ' · $detail'}'
      '${repoFullName.isEmpty ? '' : ' · $repoFullName'}'
      '${tag.isEmpty ? '' : ' $tag'}'
      '${confirmedRisk ? tr(' · 已确认无视风险', ' · risk confirmed') : ''}'
      '\n$reason';
}

/// 签名风险确认弹窗的入参（state 组装、UI 层 prism
/// Dialog 展示）：来源仓库/版本/资产名与阻断类型，
/// 文案由 [signatureRiskTitle]/[signatureRiskBody] 生成，
/// 引擎不依赖界面组件。
class SignatureRiskPrompt {
  const SignatureRiskPrompt({
    required this.block,
    required this.packageName,
    this.repoFullName = '',
    this.tag = '',
    this.assetName = '',
    this.versionName = '',
    this.versionCode = 0,
    this.reason = '',
    this.isSelfUpdate = false,
    this.expectedDigest = '',
    this.fileSha256 = '',
  });

  final InstallBlockReason block;
  final String packageName;
  final String repoFullName;
  final String tag;
  final String assetName;
  final String versionName;
  final int versionCode;

  /// 判定给出的明示原因（弹窗正文附带，不单独成文）。
  final String reason;

  /// 自更新失败单独强警告文案（可能不是官方 GitApps 包）。
  final bool isSelfUpdate;

  /// 资产发布 digest（下载前否决确认时已知）与落盘文件
  /// 实际 SHA-256（下载后校验时计算）：确认键绑定其一，
  /// 同名资产内容被换（digest/哈希变）必须重新确认，
  /// 旧键不放行新文件。
  final String expectedDigest;
  final String fileSha256;

  /// 本次确认键：绑定包名/仓库/tag/资产/阻断类型 +
  /// digest（优先）或文件哈希。确认只一次性有效——
  /// 下载前确认与下载后校验共用同一键时第二次命中即
  /// 消费作废，之后再装同资产重新弹窗，不在本进程内
  /// 永久放行（见 state._confirmSignatureRisk）。
  String get confirmKey {
    final digest = expectedDigest.trim().toLowerCase();
    final hash = fileSha256.trim().toLowerCase();
    final bound = digest.isNotEmpty ? digest : hash;
    return '$packageName|${repoFullName.toLowerCase()}|$tag|$assetName|'
        '${block.name}|$bound';
  }

  /// 是否提供「卸载原应用后重新安装」：仅签名明确不一致
  /// 且非自更新（自更新卸载自身不可行）；其余失败卸载
  /// 原应用解决不了问题，不给该选项。
  bool get canUninstallReinstall =>
      block == InstallBlockReason.fingerprintMismatch && !isSelfUpdate;

  /// 包名相同、签名不同才给「重新关联」：关联可能认错
  /// 仓库，走现有手动关联流程改关联。
  bool get canReassociate =>
      block == InstallBlockReason.fingerprintMismatch && !isSelfUpdate;
}

/// 签名风险弹窗三选项：取消 / 无视风险继续安装 /
/// 卸载原应用后重新安装（仅签名不一致）。
enum SignatureRiskChoice {
  cancel,
  installAtRisk,
  uninstallReinstall,
  reassociate,
}

/// 卸载是否完成（纯逻辑可单测）：已装列表里查不到该包
/// 才算卸完；还在列表里（取消/失败/未完成）不继续装。
bool uninstallCompleted(Iterable<String> installedPackages, String pkg) =>
    pkg.isNotEmpty && !installedPackages.contains(pkg);

/// 该阻断是否可经用户弹窗确认放行（用户定版）：所有
/// 校验失败场景都给安装选项——签名不一致、digest
/// 不匹配/格式错、指纹读不到（首装）、无锚点、自更新
/// 签名不一致——全部经风险弹窗确认才放行，绝不静默/
/// 自动放行；取消不安装、保留安装包。包解析失败/
/// 包名不符等非校验类错误不在此列，仍如实报错。
bool signatureBlockCanOverride(
  InstallBlockReason block, {
  bool isSelfUpdate = false,
}) =>
    block != InstallBlockReason.none &&
    block != InstallBlockReason.packageMismatch;

/// 后台否决记录原因是否属于签名类（下载前阻断定位）：
/// 原生 ApkIdentity 区分「无法获取签名」与「签名不一致」
/// 两种文案，前台据此决定不弹窗直通还是强警告弹窗；
/// 版本/包名/digest 类否决不命中，照旧阻断不下载。
bool isSignatureVetoReason(String reason) =>
    reason.contains('签名') || reason.toLowerCase().contains('signature');

/// 否决原因是否为「无法获取签名」（已装更新不弹窗直通），
/// 与「明确不一致」（强警告弹窗）区分。
bool isSignatureUnreadableVetoReason(String reason) =>
    reason.contains('无法获取签名') ||
    reason.contains('无法读取') && reason.contains('签名') ||
    reason.toLowerCase().contains('could not read') &&
        reason.toLowerCase().contains('signature');

/// 后台否决原因对应的校验失败类型（下载前弹窗分类）：
/// 签名不一致/读不到、digest 不匹配/格式错返回对应
/// [InstallBlockReason]，调用方弹风险弹窗确认后清否决
/// 继续下载（已装更新读不到不弹窗直通）；版本不高于
/// 已装、包名不一致、包解析失败、大小超限、非 HTTPS
/// 重定向等非校验类错误返回 null，照旧阻断不下载、
/// 如实报错，不给无视风险选项。
InstallBlockReason? vetoRiskBlock(String reason) {
  final lower = reason.toLowerCase();
  if (reason.contains('校验信息格式不正确') ||
      reason.contains('digest 格式不正确') ||
      lower.contains('malformed asset digest')) {
    return InstallBlockReason.digestMalformed;
  }
  if (reason.contains('哈希校验失败') || lower.contains('digest mismatch')) {
    return InstallBlockReason.digestMismatch;
  }
  if (isSignatureUnreadableVetoReason(reason)) {
    return InstallBlockReason.fingerprintUnreadable;
  }
  if (isSignatureVetoReason(reason)) {
    return InstallBlockReason.fingerprintMismatch;
  }
  return null;
}

String signatureRiskTitle(SignatureRiskPrompt prompt) {
  if (prompt.isSelfUpdate) {
    return tr('自更新校验失败，强警告', 'Self-update check failed — strong warning');
  }
  return switch (prompt.block) {
    InstallBlockReason.digestMismatch => tr(
      '文件与发布不一致，最高风险',
      'File differs from release — highest risk',
    ),
    InstallBlockReason.digestMalformed => tr(
      '校验信息格式错误，最高风险',
      'Malformed verification data — highest risk',
    ),
    InstallBlockReason.fingerprintMismatch => tr(
      '签名不一致，风险很高',
      'Signature mismatch — high risk',
    ),
    InstallBlockReason.fingerprintUnreadable => tr(
      '无法获取签名',
      'Signature unavailable',
    ),
    _ => tr('无法验证签名', 'Signature cannot be verified'),
  };
}

/// 弹窗正文：说明无法获取/无法验证或明确不一致、继续的
/// 风险、来源仓库与版本信息。不一致文案更强。
String signatureRiskBody(SignatureRiskPrompt prompt) {
  final source = [
    if (prompt.repoFullName.isNotEmpty)
      tr('来源仓库：${prompt.repoFullName}', 'Source: ${prompt.repoFullName}'),
    if (prompt.tag.isNotEmpty) tr('版本：${prompt.tag}', 'Version: ${prompt.tag}'),
    if (prompt.versionName.isNotEmpty && prompt.versionName != prompt.tag)
      tr(
        '包内版本：${prompt.versionName}',
        'Package version: ${prompt.versionName}',
      ),
    if (prompt.assetName.isNotEmpty)
      tr('文件：${prompt.assetName}', 'File: ${prompt.assetName}'),
    tr('包名：${prompt.packageName}', 'Package: ${prompt.packageName}'),
  ].join('\n');
  final head = prompt.isSelfUpdate
      ? tr(
          '这是 GitApps 自身的更新包，但校验未通过（${prompt.reason}）。签名不一致可能是误判（签名轮换或指纹读取不全），但也可能它不是官方 GitApps 发布的包；继续安装可能把 GitApps 换成被篡改的软件，账号与数据都有风险。除非你完全确认这个包的来源，否则不要继续，请自行判断。',
          'This is a GitApps self-update package, but verification failed (${prompt.reason}). A signature difference may be a false alarm (key rotation or incomplete fingerprint reading), but it may also not be an official GitApps package; continuing could replace GitApps with tampered software and put your account and data at risk. Do not continue unless you fully trust this package source. Judge for yourself.',
        )
      : switch (prompt.block) {
          InstallBlockReason.digestMismatch => tr(
            '下载文件与发布方公布的校验值不一致，可能是误判：发布方在同一版本下重新上传了资产、校验值未同步更新，都会出现这种情况；但也可能文件在下载途中被替换或损坏，无法确认它就是发布方发布的那一份。这是最高风险情形；继续安装可能装到被篡改的软件，请结合来源自行判断。',
            'The downloaded file does not match the publisher digest. This may be a false alarm: the publisher may have re-uploaded the asset under the same version without updating the digest. It may also mean the file was replaced or corrupted in transit and cannot be confirmed as the released file. This is the highest-risk case; continuing may install tampered software. Judge for yourself using the source.',
          ),
          InstallBlockReason.digestMalformed => tr(
            '发布方公布的校验信息格式不正确，可能是发布方或接口数据的误报，GitApps 无法用它核对文件是否被替换。这是最高风险情形；继续安装意味着完全凭信任这个来源，请自行判断。',
            'The publisher digest is malformed, which may be bad data from the publisher or the API; GitApps cannot use it to check whether the file was replaced. This is the highest-risk case; continuing means trusting this source entirely. Judge for yourself.',
          ),
          InstallBlockReason.fingerprintMismatch => tr(
            '下载包的签名与已安装应用的签名不一致，可能是误判：作者更换了签名密钥（签名轮换）、同一应用有多个渠道签名、或指纹读取不全，都会出现这种情况；但也可能意味着它不是同一开发者发布的更新、包被替换或冒充。继续安装可能覆盖原应用、丢失数据或带来安全风险，系统安装器对同包名异签名更新通常也会拒绝。请结合来源仓库与版本自行判断。',
            'The downloaded package signature differs from the installed app. This may be a false alarm: the author may have rotated signing keys, the app may have multiple channel signatures, or fingerprint reading may be incomplete. It may also mean this is not an update from the same developer, or the package was replaced or is impersonating software. Continuing may overwrite the original app, lose data, or create security risks, and the system installer usually rejects same-package updates with a different signature. Judge for yourself using the source repository and version.',
          ),
          InstallBlockReason.fingerprintUnreadable => tr(
            '下载包的签名指纹读不到（未签名或签名不可读），可能是读取不全的误判，也可能这个包确实没有可信签名；GitApps 不能确认它与发布者一致。继续安装意味着你信任这个来源并自行承担风险；如果来源不可信，可能装到被篡改的软件，请自行判断。',
            'The downloaded package signature fingerprint could not be read (unsigned or unreadable signature). This may be a false alarm from incomplete reading, or the package may truly have no trustworthy signature; GitApps cannot confirm it matches the publisher. Continuing means you trust this source and accept the risk; an untrusted source could deliver tampered software. Judge for yourself.',
          ),
          _ => tr(
            '这个安装包没有发布校验信息，也无已安装签名可比对，GitApps 无法验证它的来源；这不一定有问题，很多发布本身就不提供校验值，但也无法排除包被替换。继续安装意味着你信任这个来源并自行承担风险，请自行判断。',
            'This package has no release digest and no installed signature to compare, so GitApps cannot verify its origin. That does not necessarily mean anything is wrong — many releases provide no digest — but a replaced package cannot be ruled out. Continuing means you trust this source and accept the risk. Judge for yourself.',
          ),
        };
  return '$head\n\n$source';
}

/// 安装前校验判定（顺序：digest → 自更新 → 已装更新
/// 不可读直通 → 不一致待确认 → 首装无锚点待确认）：
/// - 所有校验失败都给安装选项（用户定版）：digest
///   畸形/不符、签名不一致、指纹读不到（首装）、无锚点、
///   自更新不一致，全部经风险弹窗确认
///   （[userConfirmedSignatureRisk]）才放行，绝不静默/
///   自动放行；取消不安装、保留安装包；
/// - 自更新：固定比对自身证书，不一致/读不到强警告
///   弹窗确认才放行；
/// - 已装应用更新（[installedPackageKnown] 或已装指纹
///   非空）：无法获取签名（下载包或已装指纹读不到）按
///   用户定版直接通过、不弹窗，系统安装器对异签名更新
///   仍有最后一道拒绝；双方都取到但不一致才强警告，
///   仅 [userConfirmedSignatureRisk] 确认后放行；
/// - 首次安装：无 digest 且无锚点、或下载包指纹读不到，
///   默认阻断待弹窗确认（[userConfirmedUnverified] /
///   [userConfirmedSignatureRisk]），调用方不得默认传 true；
///   设置「首装无法验证直接放行」开启时调用方传
///   [allowUnverifiedFirstInstall]，只放首装不可读/无锚点，
///   不放不一致、自更新与 digest 问题（仍须弹窗确认）。
InstallVerification installVerificationVerdict({
  required String expectedDigest,
  required bool digestMatches,
  required Iterable<String> apkFingerprints,
  Iterable<String> installedFingerprints = const [],
  bool isSelfUpdate = false,
  Iterable<String> selfFingerprints = const [],
  bool userConfirmedUnverified = false,
  bool userConfirmedSignatureRisk = false,
  bool installedPackageKnown = false,
  bool allowUnverifiedFirstInstall = false,
  String apkPackageName = '',
  String installedPackageName = '',
}) {
  // 包名核实优先于签名判定：包名不同是不同应用/关联
  // 错误，不得报签名不一致（应用库更新误判根因）。
  // 已装应用更新（已装包名已知）但下载包包名读不到：
  // 无法确认是同一应用，阻断且不给无视风险放行——旧
  // 逻辑包名为空直接跳过核实，签名又读不到时已装更新
  // 直通，异应用包也能被当更新拉起安装。首装（已装
  // 包名未知）不走此阻断，仍按下方无锚点口径判定。
  if (installedPackageName.trim().isNotEmpty && apkPackageName.trim().isEmpty) {
    return InstallVerification(
      InstallBlockReason.packageMismatch,
      tr(
        '下载包包名读不到，无法确认与已安装应用 $installedPackageName 是同一应用，已停止安装，安装包已保留；请重新下载或重新关联到正确仓库',
        'The downloaded package name could not be read, so it cannot be confirmed as the same app as the installed $installedPackageName. Installation stopped, package kept; please download again or re-link to the correct repository',
      ),
      'apkPackageUnreadable',
    );
  }
  if (apkPackageName.isNotEmpty &&
      installedPackageName.isNotEmpty &&
      apkPackageName != installedPackageName) {
    return InstallVerification(
      InstallBlockReason.packageMismatch,
      tr(
        '下载包包名 $apkPackageName 与已安装应用 $installedPackageName 不同，不是同一应用（可能关联错了仓库），已停止安装，请重新关联到正确仓库',
        'Package $apkPackageName differs from installed $installedPackageName; not the same app (possibly linked to the wrong repository). Installation stopped; please re-link to the correct repository',
      ),
      'packageMismatch',
    );
  }
  final digest = expectedDigest.trim().toLowerCase();
  final hasDigest = digest.isNotEmpty;
  if (hasDigest && !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest)) {
    if (userConfirmedSignatureRisk) {
      return InstallVerification(
        InstallBlockReason.none,
        tr(
          '下载包校验信息格式不正确，已按你的确认无视风险继续安装',
          'Package digest is malformed; installing at your confirmed risk',
        ),
        'digestMalformed',
      );
    }
    return InstallVerification(
      InstallBlockReason.digestMalformed,
      tr(
        '下载包校验信息格式不正确，已停止安装，安装包已保留',
        'The package digest is malformed (not sha256:<64 hex chars>); installation stopped, package kept',
      ),
      'digestMalformed',
    );
  }
  if (hasDigest && !digestMatches) {
    if (userConfirmedSignatureRisk) {
      return InstallVerification(
        InstallBlockReason.none,
        tr(
          '下载包哈希与发布校验值不一致，已按你的确认无视风险继续安装',
          'Package hash differs from the release digest; installing at your confirmed risk',
        ),
        'digestMismatch',
      );
    }
    return InstallVerification(
      InstallBlockReason.digestMismatch,
      tr(
        '下载包哈希校验失败（与发布校验值不一致），已停止安装，安装包已保留',
        'Hash verification failed (digest mismatch); installation stopped, package kept',
      ),
      'digestMismatch',
    );
  }
  // 自更新固定比对自身证书，不认已装列表里的同名条目
  // （防同包名异签名包冒充自身更新），不走无视风险放行。
  final trusted = normalizeSigningFingerprints(
    isSelfUpdate ? selfFingerprints : installedFingerprints,
  );
  final apk = normalizeSigningFingerprints(apkFingerprints);
  if (isSelfUpdate) {
    if (trusted.isEmpty || apk.isEmpty) {
      if (userConfirmedSignatureRisk) {
        return InstallVerification(
          InstallBlockReason.none,
          tr(
            '自更新签名指纹读不到，已按你的确认无视风险继续安装',
            'Self-update signature fingerprint could not be read; installing at your confirmed risk',
          ),
          'selfUnreadable',
        );
      }
      return InstallVerification(
        InstallBlockReason.fingerprintUnreadable,
        tr(
          trusted.isEmpty
              ? '无法读取 GitApps 自身证书指纹，已停止自更新安装，安装包已保留'
              : '无法读取下载包的证书指纹（未签名或签名不可读），已停止自更新安装，安装包已保留',
          trusted.isEmpty
              ? 'Could not read the GitApps certificate fingerprint; self-update installation stopped, package kept'
              : 'Could not read the downloaded package certificate fingerprint (unsigned or unreadable signature); self-update installation stopped, package kept',
        ),
        'selfUnreadable',
      );
    }
    if (apk.intersection(trusted).isEmpty) {
      if (userConfirmedSignatureRisk) {
        return InstallVerification(
          InstallBlockReason.none,
          tr(
            '下载包签名与 GitApps 自身证书不一致，已按你的确认无视风险继续安装',
            'Package is not signed with the GitApps certificate; installing at your confirmed risk',
          ),
          'selfMismatch',
        );
      }
      return InstallVerification(
        InstallBlockReason.fingerprintMismatch,
        tr(
          '下载包签名与 GitApps 自身证书不一致，已停止自更新安装，安装包已保留',
          'The downloaded package is not signed with the GitApps certificate; self-update installation stopped, package kept',
        ),
        'selfMismatch',
      );
    }
    return InstallVerification(
      InstallBlockReason.none,
      hasDigest
          ? tr('哈希与签名校验通过', 'Hash and signature verified')
          : tr('签名校验通过（无发布校验值）', 'Signature verified (no release digest)'),
      'verified',
    );
  }
  // 已装应用更新：已装指纹取到即证明已装；取不到时靠
  // 调用方已装清单判定（包可见性等原因读不到指纹）。
  final isUpdate = installedPackageKnown || trusted.isNotEmpty;
  if (trusted.isNotEmpty && apk.isNotEmpty) {
    if (apk.intersection(trusted).isEmpty) {
      if (userConfirmedSignatureRisk) {
        return InstallVerification(
          InstallBlockReason.none,
          tr(
            '下载包签名与已安装应用不一致，已按你的确认无视风险继续安装',
            'Package signature differs from the installed app; installing at your confirmed risk',
          ),
          'mismatch',
        );
      }
      return InstallVerification(
        InstallBlockReason.fingerprintMismatch,
        tr(
          '下载包签名与已安装应用的签名不一致，已停止安装，安装包已保留',
          'The downloaded package signature does not match the installed app; installation stopped, package kept',
        ),
        'mismatch',
      );
    }
    return InstallVerification(
      InstallBlockReason.none,
      hasDigest
          ? tr('哈希与签名校验通过', 'Hash and signature verified')
          : tr('签名校验通过（无发布校验值）', 'Signature verified (no release digest)'),
      'verified',
    );
  }
  if (isUpdate) {
    // 已装更新无法获取签名（任一侧读不到）：用户定版
    // 不弹窗、直接通过签名检验继续下载安装。digest 若
    // 有已在上方硬校验；异签名真包系统安装器仍会拒绝，
    // 静默链原生校验同样区分不一致与不可读。
    final detail = apk.isEmpty && trusted.isEmpty
        ? 'bothUnreadable'
        : apk.isEmpty
        ? 'apkUnreadable'
        : 'installedUnreadable';
    final cause = switch (detail) {
      'bothUnreadable' => tr(
        '已装应用与下载包的签名指纹都读不到',
        'Neither the installed app nor the downloaded package signature fingerprint could be read',
      ),
      'apkUnreadable' => tr(
        '下载包签名指纹读不到（未签名或签名不可读）',
        'Downloaded package signature fingerprint could not be read (unsigned or unreadable signature)',
      ),
      _ => tr(
        '已装应用签名指纹读不到',
        'Installed app signature fingerprint could not be read',
      ),
    };
    return InstallVerification(
      InstallBlockReason.none,
      hasDigest
          ? tr(
              '哈希校验通过；$cause，已装应用更新直接通过签名检验',
              'Hash verified; $cause; installed-app update passes signature check directly',
            )
          : tr(
              '$cause，已装应用更新直接通过签名检验',
              '$cause; installed-app update passes signature check directly',
            ),
      detail,
    );
  }
  // 首次安装：下载包指纹读不到无法验证，待确认放行
  // （digest 相符也不静默放行无签名信息包）。
  if (apk.isEmpty) {
    if (userConfirmedSignatureRisk ||
        userConfirmedUnverified ||
        allowUnverifiedFirstInstall) {
      return InstallVerification(
        InstallBlockReason.none,
        tr(
          '下载包签名指纹读不到（未签名或签名不可读），已按你的确认无视风险继续安装',
          'Downloaded package signature fingerprint could not be read (unsigned or unreadable signature); installing at your confirmed risk',
        ),
        'apkUnreadable',
      );
    }
    return InstallVerification(
      InstallBlockReason.fingerprintUnreadable,
      tr(
        '下载包签名指纹读不到（未签名或签名不可读），已停止安装，安装包已保留；确认来源可信后可无视风险继续安装',
        'Downloaded package signature fingerprint could not be read (unsigned or unreadable signature); installation stopped, package kept. Continue at your own risk only if you trust the source',
      ),
      'apkUnreadable',
    );
  }
  if (hasDigest) {
    // 首次安装 + digest 相符 + 指纹可读：哈希即锚点，放行。
    return InstallVerification(
      InstallBlockReason.none,
      tr('哈希校验通过', 'Hash verified'),
      'verified',
    );
  }
  if (userConfirmedUnverified ||
      userConfirmedSignatureRisk ||
      allowUnverifiedFirstInstall) {
    return InstallVerification(
      InstallBlockReason.none,
      tr(
        '无发布校验值 且无已装签名可比对，已按你的确认安装',
        'No release digest and no installed signature to compare; installing as you confirmed',
      ),
      'noAnchor',
    );
  }
  return InstallVerification(
    InstallBlockReason.unverifiedNoDigest,
    tr(
      '该包没有发布校验值、也无已安装签名可比对，无法校验来源，已停止自动安装，安装包已保留；确认来源可信后可无视风险继续安装',
      'This package has no release digest and no installed signature to compare, so its origin cannot be verified; automatic installation stopped, package kept. Continue at your own risk only if you trust the source',
    ),
    'noAnchor',
  );
}

/// 更新目标 Release 选择：正式版优先；正式版无 APK 资产
/// 但有更新的预发布版带 APK（如 Duck Detector nightly
/// APK 在预发布、正式版只有 zip）时选预发布版，不得把
/// 有 APK 的应用误分到「zip 更新（无 APK 资产）」。
/// 正则指定发布分支（clean-room 学做法）：只认 tag 或
/// 发布名匹配正则的 Release，如 ^v.*-nightly$ 只跟夜版
/// 分支、^stable- 只跟稳定分支。空/非法正则不筛选
/// （非法在设置入口拦截，判定层不因坏存档误杀全部更新）。
bool releaseMatchesTagRegex(Release release, String pattern) {
  final p = pattern.trim();
  if (p.isEmpty) return true;
  try {
    final re = RegExp(p, caseSensitive: false);
    return re.hasMatch(release.tag) || re.hasMatch(release.name);
  } catch (_) {
    return true;
  }
}

bool isValidTagRegex(String pattern) {
  if (pattern.trim().isEmpty) return true;
  try {
    RegExp(pattern.trim());
    return true;
  } catch (_) {
    return false;
  }
}

Release? chooseUpdateRelease(
  List<Release> releases, {
  required String installedVersion,
  String tagRegex = '',
  bool forcePrerelease = false,
}) {
  releases = [
    for (final r in releases)
      if (releaseMatchesTagRegex(r, tagRegex)) r,
  ];
  if (releases.isEmpty) return null;
  final stablePrecheck = releases
      .where((r) => !r.prerelease && !r.draft && !isPrereleaseVersionTag(r.tag))
      .toList();
  // 正则指定分支后只剩预览版：用户已指定该分支，
  // 按预览通道选，不因无正式版返回空。
  if (forcePrerelease ||
      (tagRegex.trim().isNotEmpty && stablePrecheck.isEmpty)) {
    // 强制预览版：只认预发布通道，正式版再新也不抢；
    // 无预发布返回 null 由调用方明示，不偷偷回正式版。
    final pre =
        releases
            .where(
              (r) =>
                  !r.draft && (r.prerelease || isPrereleaseVersionTag(r.tag)),
            )
            .toList()
          ..sort((a, b) {
            final cmp = compareVersionTags(a.tag, b.tag);
            if (cmp != null && cmp != 0) return -cmp;
            final byDate = b.publishedAt.compareTo(a.publishedAt);
            return byDate != 0 ? byDate : a.tag.compareTo(b.tag);
          });
    if (pre.isEmpty) return null;
    final withApk = pre.where((r) => r.apkAssets.isNotEmpty).toList();
    return withApk.isNotEmpty ? withApk.first : pre.first;
  }
  // 带 preview/beta 等标签的 tag 即使 GitHub 未标
  // prerelease 也按预发布处理（vpreview-7.0/Beta-4.3.20
  // 曾被当正式版推送，QQ 反馈让升旧版）。
  final stable = releases
      .where((r) => !r.prerelease && !r.draft && !isPrereleaseVersionTag(r.tag))
      .toList();
  if (stable.isEmpty) return null;
  // 版本降序比较器（严格全序、传递）：旧实现跨体系不可比
  // 时恒返回 -1，byTagDesc(a,b) 与 byTagDesc(b,a) 同时
  // 声称自己在前，sort 结果随输入顺序漂移。现按字典序
  // 键排序：可解析在前 → 版本体系组（普通版 > 日期构建
  // > 通道前缀编号，跨体系不硬比数字）→ 组内版本降序
  // （同组 compareVersionTags 必可比）→ 发布时间降序 →
  // tag 升序定版。每项键只取决于自身，比较传递。
  int systemRank(String tag) {
    final parsed = _parseVersion(tag);
    if (parsed == null || _parts(parsed.normalized) == null) return 3;
    if (parsed.prefixChannel) return 2;
    if (parsed.dateBuild) return 1;
    return 0;
  }

  int byTagDesc(Release a, Release b) {
    final rankA = systemRank(a.tag);
    final rankB = systemRank(b.tag);
    if (rankA != rankB) return rankA.compareTo(rankB);
    if (rankA < 3) {
      final cmp = compareVersionTags(a.tag, b.tag);
      if (cmp != null && cmp != 0) return -cmp;
    }
    final byDate = b.publishedAt.compareTo(a.publishedAt);
    if (byDate != 0) return byDate;
    return a.tag.compareTo(b.tag);
  }

  // 正式版按版本选最高，不按发布时间取最新：旧分支维护
  // 版（v1.9.1）后发会盖掉已发布的新主版（v2.0），只按
  // 时间取永远漏报 v2.0。但已装版本对应 Release 的发
  // 布时间作下限锚点：早于已装发版的高编号旧分支
  // （Shaft v5.0.24 早于已装 4.9.16 的发版）不参与选
  // 最高，防把旧发版当更新推送（QQ 反馈定版不回退）；
  // 已装发版不在列表/无发布时间时无锚点，纯按版本最高。
  var installedPublishedAt = '';
  for (final r in releases) {
    if (r.draft || r.publishedAt.isEmpty) continue;
    if (compareVersionTags(r.tag, installedVersion) == 0 &&
        r.publishedAt.compareTo(installedPublishedAt) > 0) {
      installedPublishedAt = r.publishedAt;
    }
  }
  final eligibleStable = [
    for (final r in stable)
      if (installedPublishedAt.isEmpty ||
          r.publishedAt.isEmpty ||
          r.publishedAt.compareTo(installedPublishedAt) >= 0)
        r,
  ];
  final latestStable = (eligibleStable.isEmpty ? stable : eligibleStable)
      .reduce((a, b) => byTagDesc(a, b) <= 0 ? a : b);
  if (latestStable.apkAssets.isNotEmpty) return latestStable;
  final preWithApk = releases
      .where(
        (r) =>
            (r.prerelease || isPrereleaseVersionTag(r.tag)) &&
            !r.draft &&
            r.apkAssets.isNotEmpty,
      )
      .toList();
  // 预发布同样按版本选最高：先在版本可比且高于已装的
  // 候选里取最高版，不让发布时间较晚的低版/不可比版
  // 抢在更高版前面被选中。
  final newerPre = [
    for (final r in preWithApk)
      if ((compareVersionTags(r.tag, installedVersion) ?? 0) > 0) r,
  ]..sort(byTagDesc);
  if (newerPre.isNotEmpty) return newerPre.first;
  // nightly tag 常为日期/构建号判不了：无可比更高版时，
  // 发布时间晚于正式版且带 APK 的取发布时间最新一条
  // （详情页能下，应用库须一致）。
  final datedPre =
      [
        for (final r in preWithApk)
          if (r.publishedAt.isNotEmpty &&
              latestStable.publishedAt.isNotEmpty &&
              r.publishedAt.compareTo(latestStable.publishedAt) > 0)
            r,
      ]..sort((a, b) {
        final byDate = b.publishedAt.compareTo(a.publishedAt);
        return byDate != 0 ? byDate : byTagDesc(a, b);
      });
  if (datedPre.isNotEmpty) return datedPre.first;
  return latestStable;
}
