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
  TargetArch.x86_64: ['x86_64', 'x86-64', 'x64'],
};

/// 通用包标记。
const _universalTokens = ['universal', 'all-arch', 'allarch', 'fat'];

bool _hasToken(String lowerName, String token) {
  final pattern = RegExp('(?<![a-z0-9])${RegExp.escape(token)}(?![a-z0-9])');
  return pattern.hasMatch(lowerName);
}

/// 明确不是可装 IPA 的资产（即使名字里带 ipa 字样也排除）。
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
  const excludedWords = [
    'source-code',
    'source_code',
    'sources',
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

  /// 参与判定的 IPA 资产数。
  final int candidates;

  bool get found => asset != null;
}

/// 按目标架构从 Release 资产里挑包。
///
/// 规则（交付说明与 UI 同口径）：
/// 1. 只考虑 .ipa，排除源码包/.aab/校验文件等；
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

PickResult pickAsset(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> order = defaultPickOrder,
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
  usable.sort((a, b) {
    for (final criterion in effectiveOrder) {
      final by = score(criterion, a).compareTo(score(criterion, b));
      if (by != 0) return by;
    }
    return 0;
  });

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
ReleaseAsset? pickZipAsset(List<ReleaseAsset> assets, TargetArch target) {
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
  if (zips.isEmpty) return null;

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

  final usable = zips.where((a) => archRank(a) < 3).toList()
    ..sort((a, b) {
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
  return usable.isEmpty ? null : usable.first;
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
  const VersionCompare(this.verdict, {this.latest = '', this.installed = ''});

  final VersionVerdict verdict;

  /// 归一后的最新版本号（展示用）。
  final String latest;

  /// 归一后的已装版本号（展示用）。
  final String installed;
}

/// prerelease 标签（阶段序见 [_prereleaseRank]）。
const _prereleaseLabels =
    'alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary|milestone';

/// 归一版本号：去 v 前缀、去构建元数据（+xxx），保留 prerelease 语义。
/// 形如 v1.4.92 / 1.4.92-beta.1 / release-2.0-rc1 / 1.0beta2 抽出
/// 1.4.92 / 1.4.92-beta.1 / 2.0-rc.1 / 1.0-beta.2；抽不出返回空串。
/// -stable/-final/-release 后缀视为正式版（不带 prerelease 标签）。
/// 数字段不限段数（1.2.3.4.5 全保留），prerelease 序号尾巴
/// （beta.1.10）整段保留逐段比较，不截断成 beta.1。
String normalizeVersion(String raw) {
  var v = raw.trim();
  if (v.isEmpty) return '';
  v = v.split('+').first;
  final matches = RegExp(
    '(\\d+(?:\\.\\d+)*)'
    '(?:[-_ ]?($_prereleaseLabels|stable|final|release)'
    '(?:[._-]?(\\d+(?:\\.\\d+)*))?)?',
    caseSensitive: false,
  ).allMatches(v).toList();
  if (matches.isEmpty) return '';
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
    for (var i = 0; i < matches.length; i++)
      if (!(isDatePrefix(matches[i]) && i + 1 < matches.length)) matches[i],
  ];
  for (final m in candidates) {
    if (m.group(1)!.contains('.')) return _withPrerelease(m);
  }
  for (final m in candidates) {
    if (m.group(2) != null) return _withPrerelease(m);
  }
  return _withPrerelease(candidates.first);
}

String _withPrerelease(RegExpMatch m) {
  final base = m.group(1)!;
  final label = m.group(2)?.toLowerCase();
  if (label == null ||
      label == 'stable' ||
      label == 'final' ||
      label == 'release') {
    return base;
  }
  final num = m.group(3);
  return num == null ? '$base-$label' : '$base-$label.$num';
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

/// 严格全序比较两个版本/tag：负=a 旧、0=等价、正=a 新；
/// 任一边抽不出数字段返回 null（判不了，不假报）。
/// 可直接作 sort 比较器（等价返回 0，不破坏排序全序）。
int? compareVersionTags(String a, String b) {
  final na = normalizeVersion(a);
  final nb = normalizeVersion(b);
  final pa = _parts(na);
  final pb = _parts(nb);
  if (pa == null || pb == null) return null;
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final av = i < pa.length ? pa[i] : 0;
    final bv = i < pb.length ? pb[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  // 数字段相等：比 prerelease 阶段与序号（逐段，缺段按 0）。
  final rankA = _prereleaseRank(na);
  final rankB = _prereleaseRank(nb);
  if (rankA != rankB) return rankA.compareTo(rankB);
  final numsA = _prereleaseNums(na);
  final numsB = _prereleaseNums(nb);
  final nLen = numsA.length > numsB.length ? numsA.length : numsB.length;
  for (var i = 0; i < nLen; i++) {
    final av = i < numsA.length ? numsA[i] : 0;
    final bv = i < numsB.length ? numsB[i] : 0;
    if (av != bv) return av.compareTo(bv);
  }
  return 0;
}

/// 语义化比较 tag 与已装 versionName（含 prerelease：
/// 1.0 正式 > 1.0-rc1 > 1.0-beta，同数字段不误报/漏报）。
/// 两边都能抽出数字段才判新旧；任一边抽不出 → unknown，不假报。
VersionCompare compareVersions({
  required String latestTag,
  required String installedVersion,
}) {
  final latest = normalizeVersion(latestTag);
  final installed = normalizeVersion(installedVersion);
  final cmp = compareVersionTags(latestTag, installedVersion);
  if (cmp == null) {
    return VersionCompare(
      VersionVerdict.unknown,
      latest: latest,
      installed: installed,
    );
  }
  return VersionCompare(
    cmp > 0 ? VersionVerdict.newer : VersionVerdict.upToDate,
    latest: latest,
    installed: installed,
  );
}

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
