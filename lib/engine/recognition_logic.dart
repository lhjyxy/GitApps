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

/// 候选来源统一键：所有 source 比较一律先 trim 再小写，
/// 后端/持久化回读的 ' Manifest '/'SEARCH' 等形态与
/// 本地生成的 'manifest'/'search' 同等对待，不因大小写/
/// 空白绕过门控或漏认强来源。
String _sourceKey(MatchCandidate c) => c.source.trim().toLowerCase();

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

/// 通用词：标签/尾段/作者段全是这类词时同名巧合概率高，
/// 不惩罚也不自动（缺佐证而非反证）。
const _genericNameWords = {
  'android',
  'app',
  'apps',
  'browser',
  'calculator',
  'calendar',
  'camera',
  'chat',
  'client',
  'clock',
  'detector',
  'download',
  'downloader',
  'editor',
  'file',
  'files',
  'gallery',
  'game',
  'hub',
  'keyboard',
  'launcher',
  'manager',
  'maps',
  'messenger',
  'mobile',
  'music',
  'native',
  'network',
  'news',
  'notes',
  'player',
  'proxy',
  'reader',
  'recorder',
  'remote',
  'scanner',
  'store',
  'test',
  'tester',
  'tool',
  'tools',
  'video',
  'vpn',
  'weather',
  'web',
};

bool _isGenericName(String raw) {
  final tokens = _tokens(raw);
  if (tokens.isEmpty) return true;
  if (tokens.every(_genericNameWords.contains)) return true;
  // 连写通用词（nativetest = native+test）同样通用；
  // proxypin 剥掉 proxy 还剩 pin，不算通用。
  var key = _nameKey(raw);
  for (final w
      in _genericNameWords.toList()
        ..sort((a, b) => b.length.compareTo(a.length))) {
    key = key.replaceAll(w, '');
  }
  return key.isEmpty;
}

bool _isGenericSegment(String seg) =>
    _genericPackageSegments.contains(seg) || _genericNameWords.contains(seg);

/// 通用名防误判：标签与尾段都通用且作者段通用时，
/// 单靠同名不自动，须包名级佐证（完整包名
/// in:readme/本地库精确命中；manifest 自述不算）。
bool isGenericRecognitionIdentity(InstalledApp app) {
  final segments = _packageSegments(app);
  final tail = segments.isEmpty ? '' : segments.last;
  final author = segments.length >= 2 ? segments[segments.length - 2] : '';
  return _isGenericName(app.label) &&
      _isGenericName(tail) &&
      (author.isEmpty || _isGenericSegment(author));
}

/// none 缓存分级重试间隔：github 包名/侧载/Obtainium/F-Droid
/// 来源更可能有仓库，1 天重试；Play/系统/OEM 7 天。
Duration noneRetryAfter(InstalledApp app) {
  if (isGithubPackageApp(app.packageName)) return const Duration(hours: 6);
  return switch (app.installerKind) {
    'sideload' ||
    'obtainium' ||
    'fdroid' ||
    'browser' ||
    'aurora' => const Duration(hours: 6),
    _ => const Duration(days: 1),
  };
}

/// manifest 线索本地直达候选：不依赖后端/搜索，零外发。
/// manifest 是应用自述（可仿冒任意仓库），只作待确认候选，
/// 不算强证据、不单独自动关联（见 verdictFor 降级门控）。
MatchCandidate? manifestCandidate(InstalledApp app) {
  final full = manifestFullName(app);
  if (full.isEmpty) return null;
  final parts = full.split('/');
  return MatchCandidate(
    owner: parts[0],
    repo: parts[1],
    confidence: 0.98,
    source: 'manifest',
  );
}

/// io.github.owner.repo / com.github.owner.repo
/// 包名解析候选：解析只是候选，须标签/版本等佐证才自动，
/// 无佐证只待确认（见 verdictFor 的 package 来源门控）。
/// 三段式 com.github.repo 无 owner 不解析。
MatchCandidate? githubPackageCandidate(InstalledApp app) {
  final seg = app.packageName.toLowerCase().split('.');
  if (seg.length < 4) return null;
  if (!((seg[0] == 'io' || seg[0] == 'com') && seg[1] == 'github')) {
    return null;
  }
  if (app.packageName.toLowerCase() == 'com.github.android') return null;
  final owner = seg[2].replaceAll('_', '-');
  var repo = seg.sublist(3).join('-').replaceAll('_', '-');
  for (final suffix in const ['-app', '-android', '-client', '-mobile']) {
    if (repo.length > suffix.length && repo.endsWith(suffix)) {
      repo = repo.substring(0, repo.length - suffix.length);
      break;
    }
  }
  if (owner.isEmpty || repo.isEmpty) return null;
  return MatchCandidate(
    owner: owner,
    repo: repo,
    confidence: 0.58,
    source: 'package',
  );
}

/// 本地证据候选（manifest 自述档 + 弱档 + 包名解析），零外发。
/// manifest 自述与弱档都只待确认（verdictFor 门控），
/// 不进强证据；须独立强证据（包名双精确/本地库/readme/
/// F-Droid/版本+名称开关）才自动关联。
List<MatchCandidate> localRecognitionCandidates(InstalledApp app) => [
  ?manifestCandidate(app),
  for (final full in app.manifestHints)
    if (full.contains('/'))
      MatchCandidate(
        owner: full.split('/')[0],
        repo: full.split('/')[1],
        confidence: 0.62,
        source: 'manifestweak',
      ),
  ?githubPackageCandidate(app),
];

/// 包名含 github 段（com.github.* / *.github.*，段精确
/// 匹配大小写不敏感，含 github 子串的无关词段不算）：
/// 这类应用多半来自 GitHub，不进未识别，优先待确认。
/// 官方 GitHub 应用 com.github.android 排除在规则外，
/// 按原有逻辑（闭源名单隐藏/已识别）处理。纯本地判定。
bool isGithubPackageApp(String packageName) {
  final pkg = packageName.toLowerCase();
  if (pkg == 'com.github.android') return false;
  return pkg.split('.').contains('github');
}

/// 候选证据说明（待确认展示为什么推荐）：包名段/名称/
/// 版本/manifest 线索逐项列明，无证据返回空。
List<String> candidateEvidence(InstalledApp app, MatchCandidate c) {
  final out = <String>[];
  if (manifestFullName(app) == c.fullName.toLowerCase()) {
    out.add('manifest 线索指向该仓库');
  }
  final segments = _packageSegments(app);
  if (segments.contains(normalizeName(c.owner)) &&
      segments.contains(normalizeName(c.repo))) {
    out.add('包名含作者与仓库名');
  } else if (segments.contains(normalizeName(c.repo))) {
    out.add('包名含仓库名');
  }
  if (normalizeName(app.label) == normalizeName(c.repo)) {
    out.add('应用名与仓库名相同');
  }
  if (candidateHasInstalledVersion(app, c)) out.add('已装版本与仓库版本一致');
  if (isGithubPackageApp(app.packageName)) out.add('包名含 github 段');
  return out;
}

List<String> _packageSegments(InstalledApp app) => app.packageName
    .toLowerCase()
    .split('.')
    .map(normalizeName)
    .where((s) => s.isNotEmpty)
    .toList();

List<String> _tokens(String s) => s
    // 先驼峰拆分再小写：旧顺序先 toLowerCase 后驼峰正则
    // 永不命中，LocalSend 拆不出 local/send（bug 级必修）。
    .replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'),
      (m) => '${m.group(1)} ${m.group(2)}',
    )
    .replaceAllMapped(
      RegExp(r'([A-Z]+)([A-Z][a-z])'),
      (m) => '${m.group(1)} ${m.group(2)}',
    )
    .toLowerCase()
    .split(RegExp(r'[^a-z0-9\u4e00-\u9fff]+'))
    .map(normalizeName)
    .where((t) => t.length >= 2)
    .toList();

/// manifest 提示里解析出的 owner/repo（小写）；解析不出返回空。
/// 只认完整 owner/repo 或主机精确等于 github.com 的
/// URL（与 api.dart manifestHintOwnerRepo 同口径）：
/// evilgithub.com、github.com.evil.com、子域仿冒、
/// userinfo 仿冒一律不认，防仿冒主机线索把已装应用
/// 关联到攻击者仓库；不拿单个词冒充。
String manifestFullName(InstalledApp app) {
  final hint = app.manifestHint.trim();
  if (hint.isEmpty) return '';
  String? candidate;
  if (hint.contains('://') || hint.contains(':')) {
    final uri = Uri.tryParse(hint);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty) {
      return '';
    }
    // 精确主机 URL 允许 owner/repo 后带额外路径
    // （/releases 等），只取前两段。
    final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (seg.length < 2) return '';
    candidate = '${seg[0]}/${seg[1]}';
  } else if (hint.toLowerCase().startsWith('github.com/')) {
    final seg = hint
        .substring('github.com/'.length)
        .split(RegExp(r'[?#]'))
        .first
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (seg.length < 2) return '';
    candidate = '${seg[0]}/${seg[1]}';
  } else if (hint.contains('.') && hint.split('/').first.contains('.')) {
    // 带域名形态但不是精确 github.com：仿冒主机，拒绝。
    return '';
  } else {
    candidate = hint;
  }
  candidate = candidate.split(RegExp(r'[?#]')).first;
  final m = RegExp(r'^([\w.-]{1,39})/([\w.-]{1,100})$').firstMatch(candidate);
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
  'apk',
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
/// 例 GitApps-v1.5.1.2-arm64-v8a.apk → {gitappsv1512arm64v8a, gitapps}；
/// Duck-Detector-1.2.3.apk → duckdetector。只做精确相等比较，
/// 不做包含/模糊，防 GitAppsPro 之类同前缀误认。
Set<String> _detailNameKeys(String raw, String owner) {
  var name = raw.trim();
  if (name.isEmpty) return const {};
  // 资产文件名去路径与扩展名（.tar.gz 这类双扩展连续剥）。
  name = name.split('/').last.split('\\').last;
  for (var i = 0; i < 2; i++) {
    final stripped = name.replaceFirst(
      RegExp(r'\.(apk|aab|zip|tar|gz|xz|7z|jar|dex)$', caseSensitive: false),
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
  final source = _sourceKey(c);
  if (source.contains('manifest') ||
      source.contains('package') ||
      source.contains('fingerprint') ||
      source.contains('signing')) {
    boost += 0.08;
  }
  return math.min(boost, 0.45);
}

/// 强证据：包名尾段+作者段，或尾段+标签双精确，或本地库/
/// F-Droid 元数据/readme 完整包名等独立来源；版本+下载
/// 详情名称双相同仅在开关打开时算强证据（默认关，lhj
/// 2026-12-25 定版）。manifest 自述（精确指向或
/// source=manifest）不算强证据——应用可仿冒任意仓库，
/// 只进待确认，须上述独立证据才自动。搜索引擎二轮召回
/// 只有强证据才允许自动关联，单靠同名只进待确认。
bool hasStrongRecognitionEvidence(
  InstalledApp app,
  MatchCandidate c, {
  bool versionNameAutoAssociate = false,
}) {
  if (versionNameAutoAssociate && hasVersionNameStrongEvidence(app, c)) {
    return true;
  }
  final source = _sourceKey(c);
  // 完整包名 in:readme 命中且标签/尾段对上：包名级强证据。
  if (source == 'readme' &&
      (normalizeName(app.label) == normalizeName(c.repo) ||
          (_packageSegments(app).isNotEmpty &&
              _packageSegments(app).last == normalizeName(c.repo)))) {
    return true;
  }
  if (source == 'localdb' || source == 'fdroidyaml') {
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
      !_isGenericSegment(ownerSegment) &&
      ownerSegment != owner;
  return label == repo && !ownerMismatch && !isGenericRecognitionIdentity(app);
}

double _baseAdjustedConfidence(InstalledApp app, MatchCandidate c) {
  // 搜索引擎候选的置信度已含本地证据（见 searchCandidateConfidence），
  // 不再叠加 localBoost 双重计分。
  if (_sourceKey(c) == 'search') return math.min(1.0, c.confidence);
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
/// 官方 Release 的新版，2026-12-25 同类问题复查；简介默认
/// 取 base 非空，[otherFresher] 时取 other 的实时简介，
/// 历史版本/Release 名/资产名并集封顶），
/// 保留 base 的置信度/来源/大小写。候选合并与补拉缓存共用。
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
    var merged = mergeCandidateMeta(keep, other);
    // manifest 自述分高盖过同仓库独立强来源（本地库/F-Droid/
    // readme）时保留独立来源标记，免合并后只剩自述被降
    // 待确认、把真佐证丢掉。
    final keepSource = _sourceKey(keep);
    final otherSource = _sourceKey(other);
    if ((keepSource == 'manifest' ||
            keepSource == 'manifestweak' ||
            keepSource == 'package') &&
        (otherSource == 'localdb' ||
            otherSource == 'fdroidyaml' ||
            otherSource == 'readme')) {
      merged = merged.copyWith(source: otherSource);
    }
    byFullName[key] = merged;
  }
  return rankCandidates(app, byFullName.values.toList());
}

/// 判定：版本+下载详情名称双相同自动关联受开关控制、默认关
/// （lhj 2026-12-25 定版）：关时该证据只作候选排序/展示辅助，
/// 不借 0.92 加权分走通用自动门槛，最高待确认（其它独立强
/// 证据如包名双精确不受影响，仍可自动）；开时双相同
/// 且无歧义自动（多个候选都双相同多半是 fork 镜像 Release，
/// 须原始分领先 ≥0.15 才自动，否则待确认让用户挑）。强证据
/// 且领先第二名 ≥0.05 自动；加权分 ≥0.65 且领先第二名 ≥0.08
/// （或无第二名/分 ≥0.85）自动；或原始 ≥0.55 且领先第二名
/// ≥0.25 自动；搜索引擎候选无强证据最高待确认；manifest
/// 自述（source 为 manifest/manifestweak 或候选正是 manifest
/// 指向的仓库）无独立强证据一律降待确认，不借高分/加权
/// 自动；加权分 ≥0.40 待确认；其余未识别。
String verdictFor(
  InstalledApp app,
  List<MatchCandidate> ranked, {
  bool versionNameAutoAssociate = false,
}) {
  if (ranked.isEmpty) return 'none';
  final topSource = _sourceKey(ranked.first);
  final strong = hasStrongRecognitionEvidence(
    app,
    ranked.first,
    versionNameAutoAssociate: versionNameAutoAssociate,
  );
  // manifest 自述降待确认：应用可仿冒任意仓库，manifest
  // 指向本身（或 source=manifest/manifestweak）不算强
  // 证据；无独立强证据时不借 0.98 置信/localBoost 加权/
  // 通用高分门槛自动关联，降待确认让用户点选。有独立
  // 强证据（包名双精确/本地库/readme/F-Droid/版本+名称
  // 开关）时不受此门控，照常判定。
  final manifestName = manifestFullName(app);
  final manifestClaim =
      topSource == 'manifest' ||
      topSource == 'manifestweak' ||
      (manifestName.isNotEmpty &&
          manifestName == ranked.first.fullName.toLowerCase());
  if (manifestClaim && !strong) return 'pending';
  // 指纹绝不能单独自动（komi #1369 同签名两应用误关联）：
  // 指纹来源候选须配包名证据（包名含 owner/repo 段或
  // 尾段+标签双精确），否则最高待确认。
  if (topSource.contains('fingerprint') || topSource.contains('signing')) {
    final segments = _packageSegments(app);
    final tail = segments.isEmpty ? '' : segments.last;
    final repo = normalizeName(ranked.first.repo);
    final owner = normalizeName(ranked.first.owner);
    final paired =
        (segments.contains(owner) && segments.contains(repo)) ||
        (tail == repo && normalizeName(app.label) == repo);
    if (!paired) {
      return adjustedConfidence(app, ranked.first) >= 0.40 ? 'pending' : 'none';
    }
  }
  // 包名解析候选无佐证只待确认：候选本身由包名段生成，
  // 包名段再算强证据是自证循环，不算独立佐证；标签与
  // 仓库名相同才放行自动判定（manifest 自述不作佐证）。
  // 有本地库/readme/F-Droid 独立来源时合并后来源已换成
  // 独立来源（见 mergeCandidates），不受此门控。
  if (topSource == 'package' &&
      normalizeName(app.label) != normalizeName(ranked.first.repo)) {
    return 'pending';
  }
  // 通用名防误判：通用身份且无包名级强证据（本地库/
  // readme 完整包名；manifest 自述不算）最高待确认。
  if (isGenericRecognitionIdentity(app) &&
      topSource != 'localdb' &&
      topSource != 'readme') {
    return adjustedConfidence(app, ranked.first) >= 0.40 ? 'pending' : 'none';
  }
  // 关时剔除版本+名称的 0.92 加权再算门槛，防绕过开关自动。
  double effective(MatchCandidate c) =>
      !versionNameAutoAssociate && hasVersionNameStrongEvidence(app, c)
      ? _baseAdjustedConfidence(app, c)
      : adjustedConfidence(app, c);
  final top = effective(ranked.first);
  final second = ranked.length > 1 ? effective(ranked[1]) : 0.0;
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
  if (topSource == 'search' && !strong) {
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

/// 搜索引擎二轮召回查询词（重构）：完整包名 in:readme
/// 第一路（README 含包名是强证据，样本 ProxyPin/RikkaHub/
/// Nrfr 一搜即中）、标签 in:name 第二路、作者段+尾段第三路。
/// 删 github+尾段噪声路与通用尾段单独查询，省匿名配额。
List<String> recognitionSearchQueries(InstalledApp app) {
  final out = <String>[];
  final seen = <String>{};
  void add(String q) {
    q = q.trim();
    if (q.isEmpty) return;
    if (seen.add(q.toLowerCase())) out.add(q);
  }

  final pkg = app.packageName.trim().toLowerCase();
  if (pkg.contains('.')) add('"$pkg" in:readme');
  final label = app.label.trim();
  if (label.isNotEmpty) add('$label in:name');
  final segments = pkg.split('.').where((s) => s.isNotEmpty).toList();
  final tail = segments.isEmpty ? '' : segments.last;
  final tailNorm = normalizeName(tail);
  final meaningfulTail = tailNorm.length >= 3 && !_isGenericSegment(tailNorm);
  if (segments.length >= 2 && meaningfulTail) {
    final ownerSeg = segments[segments.length - 2];
    if (!_isGenericSegment(normalizeName(ownerSeg))) {
      add('$ownerSeg $tail');
    }
  }
  return out.take(3).toList();
}

/// 查询是否为完整包名 in:readme 路（命中即包名级证据）。
bool isReadmePackageQuery(String query) => query.contains('in:readme');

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
  if (ownerSegment.length >= 2 && !_isGenericSegment(ownerSegment)) {
    // 作者段对上是真仓库信号；对不上可能是旧名/别名
    // （RikkaHub 的 rerere），降级为缺佐证小惩罚而非反证。
    score += ownerSegment == owner ? 250 : -60;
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
  if (repo.hasAndroidInstaller) {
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
double searchCandidateConfidence(
  InstalledApp app,
  Repo repo, {
  bool packageInReadme = false,
}) {
  final candidate = MatchCandidate(
    owner: repo.owner,
    repo: repo.repoName,
    confidence: 0,
    description: repo.description,
  );
  if (manifestFullName(app) == repo.fullName.toLowerCase()) return 0.98;
  // 完整包名出现在仓库 README：包名级强证据。标签或尾段
  // 再对上可自动；都对不上仍给待确认高分防 fork 冒充。
  final pkgInDesc = repo.description.toLowerCase().contains(
    app.packageName.toLowerCase(),
  );
  if (packageInReadme || pkgInDesc) {
    final labelHit = normalizeName(app.label) == normalizeName(repo.repoName);
    final tailHit =
        _packageSegments(app).isNotEmpty &&
        _packageSegments(app).last == normalizeName(repo.repoName);
    return (labelHit || tailHit) ? 0.90 : 0.62;
  }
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
      !_isGenericSegment(ownerSegment) &&
      ownerSegment != owner;
  if (tailExact && ownerExact && labelExact) return 0.92;
  // 作者段旧名/别名不重罚：尾段+标签双精确仍高分，
  // 强证据判定另行把关自动与否。
  if (tailExact && labelExact) return ownerMismatch ? 0.78 : 0.84;
  if (tailExact && ownerExact) return 0.80;
  if (labelExact && ownerExact) return 0.72;
  if (labelExact && ownerMismatch) return 0.56;
  if (labelExact) return 0.58;
  if (tailExact) return 0.55;
  final boost = localBoost(app, candidate);
  if (boost >= 0.20) return 0.52;
  if (boost >= 0.10) return 0.44;
  return 0.30;
}

/// 搜索结果转候选：直接带仓库的星标/下载量/最新版，
/// 历史版本与资产名由识别补拉填充（搜索条目本身不给）。
MatchCandidate searchCandidate(
  InstalledApp app,
  Repo repo, {
  bool packageInReadme = false,
}) => MatchCandidate(
  owner: repo.owner,
  repo: repo.repoName,
  confidence: searchCandidateConfidence(
    app,
    repo,
    packageInReadme: packageInReadme,
  ),
  source: packageInReadme ? 'readme' : 'search',
  stars: repo.stars,
  description: repo.description,
  downloads: repo.downloadCount,
  latestTag: repo.latestTag,
);
