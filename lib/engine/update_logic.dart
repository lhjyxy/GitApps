// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 自动更新核心逻辑：版本比较 + 按架构挑包。纯函数，单元测试覆盖。
library;

import 'models.dart';

/// 目标架构（设置单选，默认 arm64-v8a）。
enum TargetArch {
  arm64('arm64-v8a', 'arm64-v8a（64 位 ARM）'),
  arm32('armeabi-v7a', 'armeabi-v7a（32 位 ARM）'),
  x86_64('x86_64', 'x86_64'),
  universal('universal', '通用包优先');

  const TargetArch(this.id, this.label);
  final String id;
  final String label;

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
const pickCriteria = <String, String>{
  'arch': '架构匹配优先',
  'universal': '通用包优先',
  'formal': '正式包优先',
  'size': '体积小优先',
};
const defaultPickOrder = ['arch', 'formal', 'size', 'universal'];

PickResult pickAsset(
  List<ReleaseAsset> assets,
  TargetArch target, {
  List<String> order = defaultPickOrder,
}) {
  final apks = assets
      .where((a) => a.isApk && !_isExcludedAsset(a.name.toLowerCase()))
      .toList();
  if (apks.isEmpty) {
    return const PickResult(reason: '这个版本没有可安装的 APK 资产');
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

  final usable = apks.where((a) => rank(a) < 3).toList();
  if (usable.isEmpty) {
    final others = apks
        .map(
          (a) =>
              isX86OnlyAsset(a.name) ? 'x86' : (assetArch(a.name)?.id ?? '未知'),
        )
        .toSet();
    return PickResult(
      reason: '没有 ${target.id} 或通用包（只有 ${others.join('、')}），请手动选择',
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
    0 when target == TargetArch.universal => '通用包',
    0 => '匹配 ${target.id}',
    1 when target == TargetArch.universal => '无架构标记，按通用包处理',
    1 => '无 ${target.id} 包，使用通用包',
    _ => '无 ${target.id} 包，使用无架构标记的包',
  };
  return PickResult(
    asset: chosen,
    reason: arch == null ? reason : '$reason（${arch.id}）',
    candidates: apks.length,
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
  const VersionCompare(this.verdict, {this.latest = '', this.installed = ''});

  final VersionVerdict verdict;

  /// 归一后的最新版本号（展示用）。
  final String latest;

  /// 归一后的已装版本号（展示用）。
  final String installed;
}

/// 归一版本号：去 v 前缀、去构建元数据（+xxx），保留 prerelease 语义。
/// 形如 v1.4.92 / 1.4.92-beta.1 / release-2.0-rc1 抽出
/// 1.4.92 / 1.4.92-beta.1 / 2.0-rc1；抽不出返回空串。
String normalizeVersion(String raw) {
  var v = raw.trim();
  if (v.isEmpty) return '';
  v = v.split('+').first;
  final matches = RegExp(
    r'(\d+(?:\.\d+){0,3})(?:[-_](alpha|beta|rc|preview|pre|dev|nightly|snapshot|canary)(?:[._-]?(\d+))?)?',
    caseSensitive: false,
  ).allMatches(v).toList();
  if (matches.isEmpty) return '';
  // tag 带日期前缀（如 20261223-v4.1.7 / 2026.12.23-4.1.7）时
  // 跳过日期段取后面的版本号，避免同版本误报更新。
  for (final m in matches) {
    final g = m.group(1)!;
    final first = int.tryParse(g.split('.').first) ?? 0;
    final isDate =
        (g.length == 8 && !g.contains('.') && first > 20000000) ||
        (first >= 2020 && first <= 2100 && g.split('.').length >= 3);
    if (!isDate) return _withPrerelease(m);
  }
  return _withPrerelease(matches.last);
}

String _withPrerelease(RegExpMatch m) {
  final base = m.group(1)!;
  final label = m.group(2)?.toLowerCase();
  if (label == null) return base;
  final num = m.group(3);
  return num == null ? '$base-$label' : '$base-$label.$num';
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
    'alpha' => 20,
    'beta' => 30,
    'preview' || 'pre' => 40,
    'rc' => 50,
    _ => 45,
  };
}

int _prereleaseNum(String normalized) {
  final dash = normalized.indexOf('-');
  if (dash < 0) return 0;
  final parts = normalized.substring(dash + 1).split('.');
  return parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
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
  final a = _parts(latest);
  final b = _parts(installed);
  if (a == null || b == null) {
    return VersionCompare(
      VersionVerdict.unknown,
      latest: latest,
      installed: installed,
    );
  }
  VersionCompare verdict(VersionVerdict v) =>
      VersionCompare(v, latest: latest, installed: installed);
  final len = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < len; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av > bv) return verdict(VersionVerdict.newer);
    if (av < bv) return verdict(VersionVerdict.upToDate);
  }
  // 数字段相等：比 prerelease 阶段与序号。
  final rankA = _prereleaseRank(latest);
  final rankB = _prereleaseRank(installed);
  if (rankA > rankB) return verdict(VersionVerdict.newer);
  if (rankA < rankB) return verdict(VersionVerdict.upToDate);
  if (_prereleaseNum(latest) > _prereleaseNum(installed)) {
    return verdict(VersionVerdict.newer);
  }
  return verdict(VersionVerdict.upToDate);
}
