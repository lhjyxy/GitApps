// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 识别本地规则：在后端置信度之上做包名/标签/manifest 精确匹配加权，
/// 候选重排序、减少待确认；后端没认出时给搜索引擎二轮召回提供
/// 查询词与候选打分。纯函数可测，不假优化——规则与阈值写明。
library;

import 'dart:math' as math;

import 'models.dart';
import 'update_logic.dart';

String normalizeName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[-_.\s]'), '');

const _genericPackageSegments = {
  'com',
  'org',
  'io',
  'net',
  'cn',
  'app',
  'apps',
  'android',
  'mobile',
  'client',
  'lite',
  'pro',
  'free',
  'github',
  'www',
};

List<String> _packageSegments(InstalledApp app) => app.packageName
    .toLowerCase()
    .split('.')
    .map(normalizeName)
    .where((s) => s.isNotEmpty)
    .toList();

List<String> _tokens(String s) => s
    .toLowerCase()
    .replaceAllMapped(
      RegExp(r'([a-z])([A-Z])'),
      (m) => '${m.group(1)} ${m.group(2)}',
    )
    .split(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'))
    .map(normalizeName)
    .where((t) => t.length >= 2)
    .toList();

/// manifest 提示里解析出的 owner/repo（小写）；解析不出返回空。
/// 只认完整 owner/repo 或 github.com/owner/repo，不拿单个词冒充。
String manifestFullName(InstalledApp app) {
  final hint = app.manifestHint.trim();
  if (hint.isEmpty) return '';
  final url = RegExp(r'github\.com[/:]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)')
      .firstMatch(hint);
  final plain = RegExp(
    r'(?:^|[=\s])([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(?:$|[\s?#])',
  ).firstMatch(hint);
  final m = url ?? plain;
  if (m == null) return '';
  final owner = m.group(1)!.toLowerCase();
  var repo = m.group(2)!.toLowerCase();
  if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);
  if (owner.isEmpty || repo.isEmpty) return '';
  return '$owner/$repo';
}

/// 版本规范化相等：v1.5.1.2 / 1.5.1.2 / 1.5.1.2+68 视为同版，
/// 1.0 与 1.0.0 亦同（compareVersionTags 全序等价）；任一边
/// 抽不出版本号返回 false，不拿空版本冒充相同。
bool versionsNormalizedEqual(String a, String b) {
  if (normalizeVersion(a).isEmpty || normalizeVersion(b).isEmpty) {
    return false;
  }
  return compareVersionTags(a, b) == 0;
}

/// 候选历史/最新 Release 是否含已装版本（规范化相等）。
bool candidateHasInstalledVersion(InstalledApp app, MatchCandidate c) {
  if (app.versionName.trim().isEmpty) return false;
  return versionsNormalizedEqual(app.versionName, c.latestTag) ||
      c.historyTags.any((t) => versionsNormalizedEqual(app.versionName, t));
}

String _nameKey(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');

const _detailNameNoiseTokens = {
  'android',
  'ipa',
  'aab',
  'zip',
  'release',
  'debug',
  'stable',
  'final',
  'universal',
  'arm64',
  'arm32',
  'armeabi',
  'v7a',
  'v8a',
  'aarch64',
  'x86',
  'x64',
  'x8664',
  'beta',
  'alpha',
  'preview',
  'pre',
  'rc',
  'dev',
  'nightly',
  'snapshot',
  'canary',
  'version',
  'ver',
};

/// 下载详情名称（Release 名/资产文件名/仓库名）剥掉版本、架构、
/// 渠道等噪声词后的名称键集合：原文键、去噪声键、再去作者前缀键。
/// 例 GitApps-v1.5.1.2-arm64-v8a.ipa → {gitappsv1512arm64v8a, gitapps}；
/// Duck-Detector-1.2.3.ipa → duckdetector。只做精确相等比较，
/// 不做包含/模糊，防 GitAppsPro 之类同前缀误认。
Set<String> _detailNameKeys(String raw, String owner) {
  var name = raw.trim();
  if (name.isEmpty) return const {};
  // 资产文件名去路径与扩展名（.tar.gz 这类双扩展连续剥）。
  name = name.split('/').last.split('\\').last;
  for (var i = 0; i < 2; i++) {
    final stripped = name.replaceFirst(
      RegExp(r'\.(ipa|aab|zip|tar|gz|xz|7z|jar|dex)$', caseSensitive: false),
      '',
    );
    if (stripped == name) break;
    name = stripped;
  }
  final keys = <String>{};
  final rawKey = _nameKey(name);
  if (rawKey.isNotEmpty) keys.add(rawKey);
  final tokens = name
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'))
      .where((t) => t.isNotEmpty)
      .where((t) {
        if (_detailNameNoiseTokens.contains(t)) return false;
        if (RegExp(r'^\d+$').hasMatch(t)) return false;
        if (RegExp(r'^v\d+$').hasMatch(t)) return false;
        return true;
      })
      .toList();
  final coreKey = tokens.join();
  if (coreKey.isNotEmpty) keys.add(coreKey);
  // 作者前缀：lhjyxy-GitApps-… / GitApps-lhjyxy-… 去掉作者词再比。
  final ownerKey = _nameKey(owner);
  if (ownerKey.length >= 2 && tokens.length > 1) {
    if (_nameKey(tokens.first) == ownerKey) {
      keys.add(tokens.skip(1).join());
    }
    if (_nameKey(tokens.last) == ownerKey) {
      keys.add(tokens.take(tokens.length - 1).join());
    }
  }
  keys.remove('');
  return keys;
}

/// 下载详情页名称是否与已装应用名规范化相同：仓库名、任一
/// Release 名称或任一下载资产文件名剥噪声后与应用名精确相等。
/// 应用名过短（<2 字符键）不认，防单字巧合误关联。
bool candidateDetailNameMatches(InstalledApp app, MatchCandidate c) {
  final labelKey = _nameKey(app.label);
  if (labelKey.length < 2) return false;
  final names = [c.repo, ...c.releaseNames, ...c.assetNames];
  return names.any((n) => _detailNameKeys(n, c.owner).contains(labelKey));
}

/// 强判定证据（lhj 定版）：历史或最新 Release 版本与已装版本
/// 规范化相等，且下载详情页名称（Release 名/资产文件名/
/// 仓库名）与已装应用名规范化相同。仅版本号相同、或仅名称
/// 相同，都不算，防同版本巧合误关联。凭此自动关联受设置
/// 开关控制且默认关（见 verdictFor 的 versionNameAutoAssociate）。
bool hasVersionNameStrongEvidence(InstalledApp app, MatchCandidate c) =>
    candidateHasInstalledVersion(app, c) && candidateDetailNameMatches(app, c);

int _editDistance(String a, String b) {
  if (a == b) return 0;
  if ((a.length - b.length).abs() > 1) return 2;
  var prev = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = [
        prev[j] + 1,
        cur[j - 1] + 1,
        prev[j - 1] + cost,
      ].reduce(math.min);
    }
    prev = cur;
  }
  return prev[b.length];
}

/// 本地加权分：manifest 精确指向、包名尾段/作者段、标签与仓库名
/// 精确/词元/模糊匹配、简介含包名等强证据叠加，封顶 0.45。
/// 空串/过短不给包含类加权，防白送分误关联。
double localBoost(InstalledApp app, MatchCandidate c) {
  final pkg = app.packageName.toLowerCase();
  final segments = _packageSegments(app);
  final tail = segments.isEmpty ? '' : segments.last;
  final repo = normalizeName(c.repo);
  final owner = normalizeName(c.owner);
  final label = normalizeName(app.label);
  var boost = 0.0;
  if (manifestFullName(app) == c.fullName.toLowerCase() &&
      c.fullName.contains('/')) {
    boost += 0.40;
  }
  if (tail == repo && repo.isNotEmpty) boost += 0.25;
  // 尾段带通用后缀（localsend_app）且剥后缀后等于仓库名同样加权。
  const genericSuffixes = [
    'app',
    'android',
    'client',
    'mobile',
    'lite',
    'pro',
    'free',
  ];
  for (final suffix in genericSuffixes) {
    if (tail.length > suffix.length &&
        tail.endsWith(suffix) &&
        tail.substring(0, tail.length - suffix.length) == repo &&
        repo.isNotEmpty) {
      boost += 0.22;
      break;
    }
  }
  if (owner.length >= 2 &&
      segments.contains(owner) &&
      !_genericPackageSegments.contains(owner)) {
    boost += 0.12;
  } else if (owner.length >= 2 &&
      repo.length >= 2 &&
      normalizeName(pkg).contains(owner) &&
      normalizeName(pkg).contains(repo)) {
    boost += 0.15;
  }
  if (label == repo && repo.isNotEmpty && label.isNotEmpty) {
    boost += 0.15;
  } else if (label.isNotEmpty && repo.length >= 4 && label.contains(repo)) {
    boost += 0.05;
  }
  final labelTokens = _tokens(app.label).toSet();
  final repoTokens = _tokens(c.repo).toSet();
  if (labelTokens.length > 1 &&
      repoTokens.isNotEmpty &&
      (labelTokens.containsAll(repoTokens) ||
          repoTokens.containsAll(labelTokens))) {
    boost += 0.10;
  }
  if (label.isNotEmpty &&
      owner.isNotEmpty &&
      repo.isNotEmpty &&
      (label == '$owner$repo' || label == '$repo$owner')) {
    boost += 0.12;
  }
  if (tail.length >= 5 && repo.length >= 5 && _editDistance(tail, repo) == 1) {
    boost += 0.08;
  }
  if (label.length >= 5 &&
      repo.length >= 5 &&
      label != repo &&
      _editDistance(label, repo) == 1) {
    boost += 0.06;
  }
  final desc = c.description.toLowerCase();
  if (pkg.isNotEmpty && desc.contains(pkg)) boost += 0.20;
  final source = c.source.toLowerCase();
  if (source.contains('manifest') ||
      source.contains('package') ||
      source.contains('fingerprint') ||
      source.contains('signing')) {
    boost += 0.08;
  }
  return math.min(boost, 0.45);
}

/// 强证据：manifest 精确指向，或包名尾段+作者段，或尾段+标签
/// 双精确；版本+下载详情名称双相同仅在开关打开时算强证据
/// （默认关，lhj 2026-12-25 定版）。搜索引擎二轮召回只有强
/// 证据才允许自动关联，单靠同名搜索结果只进待确认，不假关联。
bool hasStrongRecognitionEvidence(
  InstalledApp app,
  MatchCandidate c, {
  bool versionNameAutoAssociate = false,
}) {
  if (versionNameAutoAssociate && hasVersionNameStrongEvidence(app, c)) {
    return true;
  }
  if (manifestFullName(app) == c.fullName.toLowerCase() &&
      c.fullName.contains('/')) {
    return true;
  }
  final segments = _packageSegments(app);
  final tail = segments.isEmpty ? '' : segments.last;
  final repo = normalizeName(c.repo);
  final owner = normalizeName(c.owner);
  final label = normalizeName(app.label);
  // LocalSend 型：包名 org.localsend.localsend_app，尾段带
  // 通用后缀 app/android/client 等、作者段与应用名都精确
  // 等于仓库名——三重精确证据算强，不再停待确认导致主页
  // 卡片仍显示下载（lhj 2026-12-25 报告）。
  const genericSuffixes = [
    'app',
    'android',
    'client',
    'mobile',
    'lite',
    'pro',
    'free',
  ];
  final tailCore = genericSuffixes.fold<String>(
    tail,
    (t, suffix) => t.length > suffix.length && t.endsWith(suffix)
        ? t.substring(0, t.length - suffix.length)
        : t,
  );
  if (label == repo &&
      repo.length >= 3 &&
      owner.length >= 2 &&
      segments.contains(owner) &&
      (tailCore == repo || tail == owner || segments.contains(repo))) {
    return true;
  }
  if (tail.isEmpty || tail != repo) return false;
  if (owner.length >= 2 && segments.contains(owner)) return true;
  // 包名作者段明确指向别人时，同名 fork 不算强证据，只进待确认。
  final ownerSegment = segments.length >= 2
      ? segments[segments.length - 2]
      : '';
  final ownerMismatch =
      ownerSegment.length >= 2 &&
      !_genericPackageSegments.contains(ownerSegment) &&
      ownerSegment != owner;
  return label == repo && !ownerMismatch;
}

double _baseAdjustedConfidence(InstalledApp app, MatchCandidate c) {
  // 搜索引擎候选的置信度已含本地证据（见 searchCandidateConfidence），
  // 不再叠加 localBoost 双重计分。
  if (c.source == 'search') return math.min(1.0, c.confidence);
  return math.min(1.0, c.confidence + localBoost(app, c));
}

double adjustedConfidence(InstalledApp app, MatchCandidate c) {
  final base = _baseAdjustedConfidence(app, c);
  // 版本+下载详情名称双相同是强证据：加权分至少 0.92 排到最前，
  // 后端原始置信度再低（如 62%）也不被同名候选压住。
  if (hasVersionNameStrongEvidence(app, c)) return math.max(base, 0.92);
  return base;
}

/// 把另一份同仓库候选的元信息并入 base（星标/下载量取大，
/// 最新版取版本更高者——后端索引滞后时旧 latestTag 不能盖过
/// 官方 Release 的新版；简介默认取 base 非空，[otherFresher]
/// 时取 other 的实时简介，历史版本/Release 名/资产名并集
/// 封顶），保留 base 的置信度/来源/大小写。候选合并与
/// 补拉缓存共用。
MatchCandidate mergeCandidateMeta(
  MatchCandidate base,
  MatchCandidate other, {
  bool otherFresher = false,
}) {
  List<String> union(List<String> a, List<String> b, int cap) {
    final seen = <String>{};
    return [
      for (final v in [...a, ...b])
        if (v.isNotEmpty && seen.add(v.toLowerCase())) v,
    ].take(cap).toList();
  }

  final latestCmp = compareVersionTags(other.latestTag, base.latestTag);
  return base.copyWith(
    stars: otherFresher && other.stars > 0
        ? other.stars
        : math.max(base.stars, other.stars),
    description: otherFresher && other.description.isNotEmpty
        ? other.description
        : (base.description.isNotEmpty ? base.description : other.description),
    downloads: math.max(base.downloads, other.downloads),
    latestTag: base.latestTag.isEmpty
        ? other.latestTag
        : (other.latestTag.isNotEmpty && (latestCmp ?? 0) > 0
              ? other.latestTag
              : base.latestTag),
    historyTags: union(base.historyTags, other.historyTags, 20),
    releaseNames: union(base.releaseNames, other.releaseNames, 20),
    assetNames: union(base.assetNames, other.assetNames, 40),
  );
}

/// 按加权分重排序（同分星数高优先）。
List<MatchCandidate> rankCandidates(
  InstalledApp app,
  List<MatchCandidate> candidates,
) {
  final sorted = [...candidates]
    ..sort((a, b) {
      final byScore = adjustedConfidence(
        app,
        b,
      ).compareTo(adjustedConfidence(app, a));
      return byScore != 0 ? byScore : b.stars.compareTo(a.stars);
    });
  return sorted;
}

/// 合并后端候选与搜索引擎候选：同仓库去重保留高分，描述/星标取全。
List<MatchCandidate> mergeCandidates(
  InstalledApp app,
  Iterable<MatchCandidate> candidates,
) {
  final byFullName = <String, MatchCandidate>{};
  for (final c in candidates) {
    if (c.owner.isEmpty || c.repo.isEmpty) continue;
    final key = c.fullName.toLowerCase();
    final old = byFullName[key];
    if (old == null) {
      byFullName[key] = c;
      continue;
    }
    final keep = adjustedConfidence(app, c) >= adjustedConfidence(app, old)
        ? c
        : old;
    final other = identical(keep, c) ? old : c;
    byFullName[key] = mergeCandidateMeta(keep, other);
  }
  return rankCandidates(app, byFullName.values.toList());
}

/// 判定：版本+下载详情名称双相同自动关联受开关控制、默认关
/// （lhj 2026-12-25 定版）：关时该证据只作候选排序/展示辅助，
/// 不借 0.92 加权分走通用自动门槛，最高待确认（其它独立强
/// 证据如 manifest/包名双精确不受影响，仍可自动）；开时双相同
/// 且无歧义自动（多个候选都双相同多半是 fork 镜像 Release，
/// 须原始分领先 ≥0.15 才自动，否则待确认让用户挑）。强证据
/// 且领先第二名 ≥0.05 自动；加权分 ≥0.65 且领先第二名 ≥0.08
/// （或无第二名/分 ≥0.85）自动；或原始 ≥0.55 且领先第二名
/// ≥0.25 自动；搜索引擎候选无强证据最高待确认；加权分
/// ≥0.40 待确认；其余未识别。
String verdictFor(
  InstalledApp app,
  List<MatchCandidate> ranked, {
  bool versionNameAutoAssociate = false,
}) {
  if (ranked.isEmpty) return 'none';
  // 关时剔除版本+名称的 0.92 加权再算门槛，防绕过开关自动。
  double effective(MatchCandidate c) =>
      !versionNameAutoAssociate && hasVersionNameStrongEvidence(app, c)
      ? _baseAdjustedConfidence(app, c)
      : adjustedConfidence(app, c);
  final top = effective(ranked.first);
  final second = ranked.length > 1 ? effective(ranked[1]) : 0.0;
  final strong = hasStrongRecognitionEvidence(
    app,
    ranked.first,
    versionNameAutoAssociate: versionNameAutoAssociate,
  );
  if (versionNameAutoAssociate &&
      hasVersionNameStrongEvidence(app, ranked.first)) {
    final rivals = ranked
        .skip(1)
        .where((c) => hasVersionNameStrongEvidence(app, c))
        .toList();
    if (rivals.isEmpty) return 'auto';
    final lead =
        _baseAdjustedConfidence(app, ranked.first) -
        _baseAdjustedConfidence(app, rivals.first);
    return lead >= 0.15 ? 'auto' : 'pending';
  }
  if (!versionNameAutoAssociate &&
      hasVersionNameStrongEvidence(app, ranked.first) &&
      !strong) {
    // 关时版本+名称双相同只进待确认让用户点选，不自动、也不丢弃。
    return 'pending';
  }
  if (ranked.first.source == 'search' && !strong) {
    return top >= 0.40 ? 'pending' : 'none';
  }
  if (strong && top >= 0.55 && (ranked.length < 2 || top - second >= 0.05)) {
    return 'auto';
  }
  if (top >= 0.65 &&
      (ranked.length < 2 || top - second >= 0.08 || top >= 0.85)) {
    return 'auto';
  }
  if (ranked.first.confidence >= 0.55 && top - second >= 0.25) return 'auto';
  if (top >= 0.40) return 'pending';
  return 'none';
}

/// 搜索引擎二轮召回/搜索关联的查询词：软件名优先，其次包名尾段、
/// 作者段+尾段、作者段+软件名。泛化尾段（app/android…）不单独搜，
/// 去重后最多 4 路，避免烧匿名配额。
List<String> recognitionSearchQueries(InstalledApp app) {
  final out = <String>[];
  final seen = <String>{};
  void add(String q) {
    q = q.trim();
    if (q.isEmpty) return;
    if (seen.add(q.toLowerCase())) out.add(q);
  }

  final segments = app.packageName
      .toLowerCase()
      .split('.')
      .where((s) => s.isNotEmpty)
      .toList();
  final tail = segments.isEmpty ? '' : segments.last;
  final tailNorm = normalizeName(tail);
  final meaningfulTail =
      tailNorm.length >= 3 && !_genericPackageSegments.contains(tailNorm);
  add(app.label);
  if (meaningfulTail) add(tail);
  if (segments.length >= 2 && meaningfulTail) {
    final ownerSeg = segments[segments.length - 2];
    if (!_genericPackageSegments.contains(normalizeName(ownerSeg))) {
      add('$ownerSeg $tail');
      if (RegExp(r'^[\x00-\x7F]+$').hasMatch(app.label.trim())) {
        add('$ownerSeg ${app.label.trim()}');
      }
    }
  }
  if (out.isEmpty && tail.isNotEmpty) add(tail);
  return out.take(4).toList();
}

/// 搜索结果与已装应用的匹配分：强证据压倒星标，星标/安装包
/// 只作小幅区分，防同名大仓库挤掉真仓库。
int recognitionRepoScore(InstalledApp app, Repo repo) {
  final candidate = MatchCandidate(
    owner: repo.owner,
    repo: repo.repoName,
    confidence: 0,
    stars: repo.stars,
    description: repo.description,
  );
  var score = (localBoost(app, candidate) * 1000).round();
  final segments = _packageSegments(app);
  final ownerSegment = segments.length >= 2
      ? segments[segments.length - 2]
      : '';
  final owner = normalizeName(repo.owner);
  if (ownerSegment.length >= 2 &&
      !_genericPackageSegments.contains(ownerSegment)) {
    // 作者段对上是真仓库信号，对不上多半是同名 fork，明确奖惩。
    score += ownerSegment == owner ? 250 : -250;
  }
  final label = normalizeName(app.label);
  final repoName = normalizeName(repo.repoName);
  final full = normalizeName(repo.fullName);
  if (label.isNotEmpty && label == repoName) score += 200;
  if (label.isNotEmpty && full.contains(label)) score += 80;
  // 最新版与已装版本相同且仓库名与应用名相同：强信号压过同名大仓库；
  // 仅版本号相同不加分，防版本巧合。
  if (label.isNotEmpty &&
      label == repoName &&
      versionsNormalizedEqual(app.versionName, repo.latestTag)) {
    score += 300;
  }
  final labelTokens = _tokens(app.label).toSet();
  final repoTokens = _tokens(repo.repoName).toSet();
  score += labelTokens.intersection(repoTokens).length * 60;
  if (repo.hasIosInstaller) {
    score += 80;
  } else if (repo.installerUnknown) {
    score += 20;
  }
  score += repo.stars >= 10000
      ? 50
      : repo.stars >= 1000
      ? 35
      : repo.stars >= 100
      ? 20
      : repo.stars > 0
      ? 8
      : 0;
  return score;
}

List<Repo> rankRecognitionRepos(InstalledApp app, List<Repo> items) {
  final indexed =
      [
        for (var i = 0; i < items.length; i++)
          (i, recognitionRepoScore(app, items[i]), items[i]),
      ]..sort((a, b) {
        final byScore = b.$2.compareTo(a.$2);
        return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
      });
  return [for (final e in indexed) e.$3];
}

/// 搜索引擎候选置信度（含本地证据，不再叠加）：强证据高分可自动，
/// 单同名/单尾段只够待确认，弱相关不进候选。
double searchCandidateConfidence(InstalledApp app, Repo repo) {
  final candidate = MatchCandidate(
    owner: repo.owner,
    repo: repo.repoName,
    confidence: 0,
    description: repo.description,
  );
  if (manifestFullName(app) == repo.fullName.toLowerCase()) return 0.98;
  final segments = _packageSegments(app);
  final tail = segments.isEmpty ? '' : segments.last;
  final repoName = normalizeName(repo.repoName);
  final owner = normalizeName(repo.owner);
  final label = normalizeName(app.label);
  final tailExact = tail.isNotEmpty && tail == repoName;
  final ownerExact = owner.length >= 2 && segments.contains(owner);
  final labelExact = label.isNotEmpty && label == repoName;
  final ownerSegment = segments.length >= 2
      ? segments[segments.length - 2]
      : '';
  final ownerMismatch =
      ownerSegment.length >= 2 &&
      !_genericPackageSegments.contains(ownerSegment) &&
      ownerSegment != owner;
  if (tailExact && ownerExact && labelExact) return 0.92;
  if (tailExact && labelExact) return ownerMismatch ? 0.62 : 0.84;
  if (tailExact && ownerExact) return 0.80;
  if (labelExact && ownerExact) return 0.72;
  if (labelExact && ownerMismatch) return 0.50;
  if (labelExact) return 0.58;
  if (tailExact) return 0.55;
  final boost = localBoost(app, candidate);
  if (boost >= 0.20) return 0.52;
  if (boost >= 0.10) return 0.44;
  return 0.30;
}

/// 搜索结果转候选：直接带仓库的星标/下载量/最新版，
/// 历史版本与资产名由识别补拉填充（搜索条目本身不给）。
MatchCandidate searchCandidate(InstalledApp app, Repo repo) => MatchCandidate(
  owner: repo.owner,
  repo: repo.repoName,
  confidence: searchCandidateConfidence(app, repo),
  source: 'search',
  stars: repo.stars,
  description: repo.description,
  downloads: repo.downloadCount,
  latestTag: repo.latestTag,
);
