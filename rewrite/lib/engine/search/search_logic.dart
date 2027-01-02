// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 模糊搜索：查询归一化（大小写/分隔符容错）+ 本地结果模糊排序。
/// 结果仍来自后端/GitHub 接口，只重排不编造。
///
/// Windows 重写迁入（逐函数审阅见 rewrite/REUSE-AUDIT-search.md）：
/// 旧版依赖 engine/models.dart 的 Repo（含安卓字段）与 l10n，
/// 本版改依赖纯数据 SearchRepo；安卓安装包信号
/// （hasWindowsInstaller/android topic/桌面降权）全部换
/// Windows 口径（hasWindowsInstaller/windows topic/
/// 其他平台降权）。翻译扩展词典（translation_expander）
/// 本批未迁，queryExpansionTerms 只走概念词典 + 调用方注入。
library;

import 'concept_dictionary.dart';
import 'fuzzy_scorer.dart';
import 'search_repo.dart';

/// 归一化：小写、分隔符 -_/. 统一为空格、折叠空白。
final _normalizeSepRe = RegExp(r'[-_/.]+');
final _normalizeSpaceRe = RegExp(r'\s+');

String normalizeQuery(String raw) {
  return raw
      .toLowerCase()
      .replaceAll(_normalizeSepRe, ' ')
      .replaceAll(_normalizeSpaceRe, ' ')
      .trim();
}

/// 去分隔符紧凑形（termux app 与 termux-app 等价）。
String compactQuery(String raw) => normalizeQuery(raw).replaceAll(' ', '');

/// 开发者白名单（特殊优化定版）：搜开发者名/旗下产品名时置顶，
/// 后端索引捞不到（如 TROOT）时由页面层拉 ownerRepos 注入，见 pages。
const developerOwners = {'lhjyxy', 'lhjyxy99', '雪鉴憬潜'};
const developerProducts = {'troot', 'aerodm', 'airadb', 'gitapps'};

/// 白名单只认 full_name 精确命中旗下产品，防仿冒 owner/同名仓库蹭置顶。
const developerRepoFullNames = {
  'lhjyxy/troot',
  'lhjyxy/aerodm',
  'lhjyxy/airadb',
  'lhjyxy/gitapps',
};

bool isDeveloperRepo(SearchRepo repo) =>
    developerRepoFullNames.contains(repo.fullName.toLowerCase());

/// 查询是否命中白名单（开发者名或旗下产品名，容错分隔符/大小写）。
bool isWhitelistQuery(String query) {
  final q = query.trim().toLowerCase();
  final qc = compactQuery(query);
  return developerOwners.contains(q) ||
      developerOwners.contains(qc) ||
      developerProducts.contains(qc) ||
      q == '开发者' ||
      q == '开发者旗下';
}

/// 白名单置顶分：旗下产品精确命中最高，开发者名命中其次。
int whitelistPinScore(String query, SearchRepo repo) {
  if (!isDeveloperRepo(repo)) return 0;
  if (compactQuery(query).length < 2 && query.trim() != '开发者') return 0;
  final qc = compactQuery(query);
  final name = compactQuery(repo.repoName);
  if (developerProducts.contains(qc) && name == qc) return 100000;
  if (developerOwners.contains(query.trim().toLowerCase()) ||
      developerOwners.contains(qc) ||
      query.trim() == '开发者' ||
      query.trim() == '开发者旗下') {
    return developerProducts.contains(name) ? 90000 : 80000;
  }
  if (developerProducts.contains(name) &&
      (name.startsWith(qc) || qc.startsWith(name))) {
    return 50000;
  }
  return 0;
}

/// 查询的扩展词（文件管理器 → file manager…），供本地排序/
/// 严格判定认英文结果；无概念词典命中返回空。[extraTerms] 为
/// 调用方注入的翻译扩展（旧版内置 TranslationExpander 词典，
/// 本批未迁，翻译层迁入后从此处注入）。
String? _expansionCacheQuery;
List<String> _expansionCacheTerms = const [];

/// 扩展词按查询记忆：fuzzyScore 每仓库调用一次，旧实现
/// 每卡重跑词典子串扫描+全词典排序，是搜索排序掉帧源。
List<String> queryExpansionTerms(
  String query, {
  List<String> extraTerms = const [],
}) {
  if (extraTerms.isEmpty && _expansionCacheQuery == query) {
    return _expansionCacheTerms;
  }
  final terms = <String>[...extraTerms, ...conceptExpansion(query).keywords];
  if (extraTerms.isEmpty) {
    _expansionCacheQuery = query;
    _expansionCacheTerms = terms;
  }
  return terms;
}

/// Levenshtein 编辑距离（拼写容错，如 trooot/gitapp 仍能排前）。
int editDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var prev = List.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = [i, ...List.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = [
        prev[j] + 1,
        cur[j - 1] + 1,
        prev[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  return prev[b.length];
}

/// 有界星标分：0 星 0 分，100 星约 14，1k 约 21，
/// 10k 约 28，50k 约 33，封顶 42。
int popularityScore(int stars) {
  if (stars <= 0) return 0;
  var v = 0;
  var n = stars;
  while (n >= 10) {
    n ~/= 10;
    v += 7;
  }
  return (v + n).clamp(0, 42);
}

/// 模糊分：全名/名称精确包含最高，词元命中次之，子序列兜底。
int fuzzyScore(String query, SearchRepo repo) {
  final q = normalizeQuery(query);
  if (q.isEmpty) return 0;
  final qc = compactQuery(query);
  final name = normalizeQuery(repo.repoName);
  final full = normalizeQuery(repo.fullName);
  final desc = normalizeQuery(repo.description);
  final topics = repo.topics.map(normalizeQuery).join(' ');
  var score = 0;
  // 精确命中压倒一切模糊分，模糊不污染精确排序。
  if (compactQuery(repo.repoName) == qc) score += 1000;
  if (compactQuery(repo.fullName) == qc) score += 1200;
  // 单字母查询只认精确/前缀，不靠子序列/编辑距离/描述碾压。
  if (qc.length < 2) {
    if (name.startsWith(q)) score += 60;
    return score + whitelistPinScore(query, repo);
  }
  if (normalizeQuery(repo.owner) == q) score += 30;
  final tokens = q.split(' ').where((t) => t.isNotEmpty).toList();
  if (tokens.length > 1 && tokens.every(name.contains)) score += 45;
  if (name.startsWith(q)) score += 60;
  if (full.contains(q)) score += 50;
  if (compactQuery(repo.fullName).contains(qc)) score += 40;
  for (final token in q.split(' ')) {
    if (token.isEmpty) continue;
    if (name.contains(token)) score += 20;
    // 模糊前缀：名称词元以查询词开头/查询词以词元开头
    // （magp→magpie、magpies→magpie）给分，短查询也召回排序。
    if (token.length >= 3 &&
        name
            .split(' ')
            .any(
              (w) =>
                  w.startsWith(token) || token.startsWith(w) && w.length >= 3,
            )) {
      score += 18;
    }
    if (topics.contains(token)) score += 12;
    if (desc.contains(token)) score += 6;
  }
  // 翻译扩展词命中：中文搜英文仓库时名称/主题/简介含扩展短语
  // 给分，否则英文结果全是 0 分、相关度排序形同虚设。
  // 扩展词总分封顶：多个同义词重复命中同一名称不叠加
  // 碾压高星本体（搜音乐 music-tiny 曾压过 5 万星应用）。
  var expansionScore = 0;
  for (final term in queryExpansionTerms(query)) {
    final t = normalizeQuery(term);
    final words = t.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) continue;
    if (words.every(name.contains)) expansionScore += 45;
    if (topics.contains(t)) expansionScore += 30;
    if (desc.contains(t)) expansionScore += 20;
    for (final w in words) {
      if (name.contains(w)) expansionScore += 8;
      if (desc.contains(w)) expansionScore += 3;
    }
  }
  score += expansionScore.clamp(0, 70);
  // 子序列模糊分级（fzf/sahilm 思想，FuzzyScorer）：连续/词首命中
  // 高于跳字命中，名称命中高于全名命中，不再一刀切固定分。
  if (qc.length >= 3) {
    const scorer = FuzzyScorer();
    final nameMatch = scorer.subsequence(qc, compactQuery(repo.repoName));
    if (nameMatch.matched) {
      score += 10 + (nameMatch.score / 8).clamp(0, 25).round();
    }
    final fullMatch = scorer.subsequence(qc, compactQuery(repo.fullName));
    if (fullMatch.matched) {
      score += 4 + (fullMatch.score / 16).clamp(0, 10).round();
    }
  }
  // Damerau 编辑距离拼写容错（换位计 1）：距离越小分越高。
  // 整名与名称词元都比（termuxx 对 termux-app 的词元 termux
  // 只差 1，整名紧凑形差 4 旧实现直接超限漏排）。
  if (qc.length >= 3) {
    final tolerance = qc.length <= 4 ? 1 : 2;
    var dist = FuzzyScorer.boundedEditDistance(
      qc,
      compactQuery(repo.repoName),
      tolerance,
    );
    for (final token in name.split(' ')) {
      if (token.length < 3) continue;
      final d = FuzzyScorer.boundedEditDistance(qc, token, tolerance);
      if (d < dist) dist = d;
    }
    if (dist > 0 && dist <= tolerance) score += 56 - dist * 16;
    // 音似折叠命中（ph/f、c/k、双写字母等）：编辑距离 2 的
    // 音似错拼也给分，不压过真距离 1。
    if (dist > 1 &&
        phoneticFold(qc) == phoneticFold(compactQuery(repo.repoName))) {
      score += 24;
    }
  }
  // 插件/派生/主题/配置类降权：搜本体名时插件仓不刷屏，
  // 查询本身含这些词时不降（用户就是来找插件的）。
  const derivedWords = [
    'plugin',
    'extension',
    'addon',
    'theme',
    'config',
    'dotfiles',
    'fork',
    'mirror',
    'releases',
    'docs',
    'website',
  ];
  final nameTokens = name.split(' ').toSet();
  if (!derivedWords.any(q.contains) && derivedWords.any(nameTokens.contains)) {
    score -= 35;
  }
  if (repo.isFork) score -= 25;
  if (repo.archived) score -= 20;
  if (repo.hasWindowsInstaller) score += 15;
  // 类别词（音乐等）相关结果里高星本体须浮上来：有界
  // 对数星标分（最高约 42），不压精确名（1000），但能
  // 把 5 万星相关应用排到几十星同词小仓前面。旧实现
  // fuzzyScore 完全不看星标，搜音乐按相关度全是小仓。
  score += popularityScore(repo.stars);
  // 其他平台降权：Windows 商店搜类别词时 android/ios/
  // macos/linux-only 结果不刷屏；查询本身找该平台时不降。
  // desktop/windows 是本平台信号，不降反加（见下行 topic）。
  const otherPlatformWords = [
    'android',
    'ios',
    'iphone',
    'ipad',
    'macos',
    'linux',
  ];
  if (!otherPlatformWords.any(q.contains) &&
      otherPlatformWords.any(
        (w) => nameTokens.contains(w) || topics.split(' ').contains(w),
      )) {
    score -= 25;
  }
  if (topics.split(' ').contains('windows')) score += 10;
  return score + whitelistPinScore(query, repo);
}

/// 按模糊分稳定重排（同分保持后端原序）。
List<SearchRepo> fuzzyRank(String query, List<SearchRepo> items) {
  final indexed = [
    for (var i = 0; i < items.length; i++) (i, fuzzyScore(query, items[i])),
  ];
  indexed.sort((a, b) {
    final byScore = b.$2.compareTo(a.$2);
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) items[e.$1]];
}

/// 搜索排序方式。显示文案归 UI/l10n 层（旧 SearchSortLabel
/// 依赖 tr()，本批不迁，见审阅台账）。
enum SearchSort { relevance, stars, updated, downloads }

bool descContains(SearchRepo repo, String phrase) =>
    normalizeQuery(repo.description).contains(phrase) ||
    repo.topics.map(normalizeQuery).any((t) => t.contains(phrase));

/// 严格模式判定：名称/全名与查询强匹配才保留，过滤弱相关。
bool strictMatch(String query, SearchRepo repo) {
  final q = normalizeQuery(query);
  if (q.isEmpty) return true;
  final qc = compactQuery(query);
  final name = normalizeQuery(repo.repoName);
  final full = normalizeQuery(repo.fullName);
  if (compactQuery(repo.repoName) == qc) return true;
  if (compactQuery(repo.fullName) == qc) return true;
  if (name.startsWith(q) || full.contains(q)) return true;
  final tokens = q.split(' ').where((t) => t.isNotEmpty);
  if (tokens.isNotEmpty && tokens.every(name.contains)) return true;
  // 严格模式认翻译扩展：文件管理器严格搜也保留 file manager 结果。
  for (final term in queryExpansionTerms(query)) {
    final t = normalizeQuery(term);
    final words = t.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isNotEmpty &&
        (words.every(name.contains) || descContains(repo, t))) {
      return true;
    }
  }
  // 严格模式容错一字母：名称词元编辑距离 1 保留（错拼仍出
  // 正确项目），距离 2 不放行防严格变宽松。
  if (qc.length >= 4) {
    for (final token in name.split(' ')) {
      if (token.length >= 3 &&
          FuzzyScorer.boundedEditDistance(qc, token, 1) == 1) {
        return true;
      }
    }
  }
  // 白名单精确命中不被严格模式误杀（搜 TROOT 置顶第一）。
  return whitelistPinScore(query, repo) >= 90000;
}

/// 搜索结果筛选 + 排序（本地真生效，结果仍来自后端）。
/// 严格模式过滤弱相关；语言/有 Windows 安装包按后端字段过滤。
List<SearchRepo> applySearchView(
  String query,
  List<SearchRepo> items, {
  SearchSort sort = SearchSort.relevance,
  String language = '',
  bool onlyWindowsInstaller = false,
  bool strict = false,
  int minStars = 0,
  int updatedWithinDays = 0,
  DateTime? now,
}) {
  final cutoff = updatedWithinDays > 0
      ? (now ?? DateTime.now()).subtract(Duration(days: updatedWithinDays))
      : null;
  var out = items.where((r) {
    if (language.isNotEmpty &&
        r.language.toLowerCase() != language.toLowerCase()) {
      return false;
    }
    if (minStars > 0 && r.stars < minStars) return false;
    if (cutoff != null) {
      // 最近更新按最新 Release 日期优先、仓库更新时间兜底；
      // 两者都解析不出时不冒充「最近更新」混进结果。
      final date =
          DateTime.tryParse(r.latestDate) ?? DateTime.tryParse(r.updatedAt);
      if (date == null || date.isBefore(cutoff)) return false;
    }
    // 仅显示有 Windows 安装包：只保留已确认有可装包
    // 的仓库；核实中（installerUnknown）不得误放行，页面
    // 核实确认后渐进上屏，确认无包/核实失败不显示。
    if (onlyWindowsInstaller && !r.hasWindowsInstaller) {
      return false;
    }
    if (strict && !strictMatch(query, r)) return false;
    return true;
  }).toList();
  // 严格模式关模糊：只按精确命中+白名单置顶排，不用编辑距离/子序列分。
  int scoreOf(SearchRepo r) => strict
      ? whitelistPinScore(query, r) +
            (compactQuery(r.repoName) == compactQuery(query) ? 100 : 0) +
            (normalizeQuery(r.repoName).startsWith(normalizeQuery(query))
                ? 50
                : 0)
      : fuzzyScore(query, r);
  // 分数预计算：排序比较器里重算 fuzzyScore 是 O(n log n)
  // 次词典/编辑距离，星标/更新/下载排序下整表反复打分。
  final scoreCache = <SearchRepo, int>{for (final r in out) r: scoreOf(r)};
  int byRelevance(SearchRepo a, SearchRepo b) =>
      (scoreCache[b] ?? 0).compareTo(scoreCache[a] ?? 0);
  switch (sort) {
    case SearchSort.relevance:
      if (strict) {
        final indexed =
            [for (var i = 0; i < out.length; i++) (i, scoreOf(out[i]))]
              ..sort((a, b) {
                final c = b.$2.compareTo(a.$2);
                return c != 0 ? c : a.$1.compareTo(b.$1);
              });
        out = [for (final e in indexed) out[e.$1]];
      } else {
        // 复用已预计算的 scoreCache，不再 fuzzyRank 整表重打分。
        final indexed = [for (var i = 0; i < out.length; i++) (i, out[i])]
          ..sort((a, b) {
            final c = byRelevance(a.$2, b.$2);
            return c != 0 ? c : a.$1.compareTo(b.$1);
          });
        out = [for (final e in indexed) e.$2];
      }
    case SearchSort.stars:
      out.sort((a, b) {
        final c = b.stars.compareTo(a.stars);
        return c != 0 ? c : byRelevance(a, b);
      });
    case SearchSort.updated:
      out.sort((a, b) {
        final da = a.latestDate.isNotEmpty ? a.latestDate : a.updatedAt;
        final db = b.latestDate.isNotEmpty ? b.latestDate : b.updatedAt;
        final c = db.compareTo(da);
        return c != 0 ? c : byRelevance(a, b);
      });
    case SearchSort.downloads:
      out.sort((a, b) {
        final c = b.downloadCount.compareTo(a.downloadCount);
        return c != 0 ? c : byRelevance(a, b);
      });
  }
  // 白名单置顶跨排序生效（搜 TROOT 任何排序都第一），其余保持所选排序。
  if (isWhitelistQuery(query)) {
    final pinned = out.where((r) => whitelistPinScore(query, r) > 0).toList()
      ..sort(
        (a, b) =>
            whitelistPinScore(query, b).compareTo(whitelistPinScore(query, a)),
      );
    if (pinned.isNotEmpty) {
      final rest = out.where((r) => whitelistPinScore(query, r) == 0);
      out = [...pinned, ...rest];
    }
  }
  return out;
}

/// 音似折叠：ph→f、ck→k、c→k（非 e/i 前）、双写字母压单、
/// 结尾 e 去除。只作错拼召回/排序辅助，不改展示名。
String phoneticFold(String raw) {
  var s = compactQuery(raw)
      .replaceAll('ph', 'f')
      .replaceAll('ck', 'k')
      .replaceAll(RegExp(r'c(?![ei])'), 'k')
      .replaceAll('qu', 'kw')
      .replaceAll('x', 'ks');
  s = s.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m.group(1)!);
  if (s.length > 3 && s.endsWith('e')) s = s.substring(0, s.length - 1);
  return s;
}

/// QWERTY 邻键（打错一字母多为邻键误触）：纠错候选同距时
/// 邻键替换优先于随机替换。
const _keyboardRows = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'];
bool isKeyboardNeighbor(String a, String b) {
  if (a.length != 1 || b.length != 1 || a == b) return false;
  for (final row in _keyboardRows) {
    final ia = row.indexOf(a), ib = row.indexOf(b);
    if (ia >= 0 && ib >= 0) return (ia - ib).abs() == 1;
  }
  return false;
}

/// 错一字母的远程召回路（纯函数可测）：纠错词路（词典命中时）
/// + 前缀词干路（去掉尾部 2 字，尾部错拼仍召回）+ 去重字母路
/// （多打一个重复字母）。只给至多 2 路防烧搜索配额，调用方
/// 仅在无精确命中时启用。
List<String> typoRecallQueries(String query) {
  final q = query.trim().toLowerCase();
  if (!RegExp(r'^[a-z0-9][a-z0-9_.-]*$').hasMatch(q) || q.length < 5) {
    return const [];
  }
  final out = <String>[];
  void add(String s) {
    if (s.isNotEmpty && s != q && !out.contains(s)) out.add(s);
  }

  final suggestion = typoSuggestion(q);
  if (suggestion != null) add('$suggestion in:name');
  // 多打重复字母：termuxx/gitappss 直接去重一路。
  final dedup = q.replaceAllMapped(RegExp(r'(.)\1'), (m) => m.group(1)!);
  if (dedup != q) add('$dedup in:name');
  // 替换型错字（Maggie→magpie）：3 字前缀路优先，防换位变体占满名额。
  if (q.length >= 5) add('${q.substring(0, 3)} in:name');
  // 错字多变体：相邻换位（magpie→mapgie）、删一字、
  // 截断词干，各一路 in:name 召回，融合去重。
  for (var i = 0; i + 1 < q.length && out.length < 5; i++) {
    final swapped = q.substring(0, i) + q[i + 1] + q[i] + q.substring(i + 2);
    add('$swapped in:name');
  }
  add('${q.substring(0, q.length - 1)} in:name');
  add('${q.substring(0, q.length - 2)} in:name');
  return out.take(7).toList();
}

TypoSuggester? _typoSuggesterCache;
String? _typoSuggestionCacheQuery;
String? _typoSuggestionCacheValue;

/// 纠错提示（SymSpell 对称删除）：零结果时给「你是不是想搜 X」，
/// 词表 = 概念词典英文词 + 旗下产品/开发者名，只提示不自动改查询。
/// 词表只建一次、结果按查询记忆（旧实现每次调用重建词表，
/// 空态页一帧调用三次）。
String? typoSuggestion(String query) {
  final q = compactQuery(query);
  if (q.length < 4) return null;
  if (_typoSuggestionCacheQuery == q) return _typoSuggestionCacheValue;
  final suggester = _typoSuggesterCache ??= TypoSuggester()
    ..addTerms([
      for (final c in searchConcepts)
        for (final k in c.keywords) ...k.split(' '),
    ])
    ..addTerms(developerProducts, frequency: 5)
    ..addTerms(const ['github', 'windows', 'flutter', 'gitapps']);
  final hits = suggester.suggest(q, limit: 1);
  _typoSuggestionCacheQuery = q;
  _typoSuggestionCacheValue = hits.isEmpty ? null : hits.first;
  return _typoSuggestionCacheValue;
}

/// 热门搜索词种类：主题词点按走主题场景召回，仓库名走普通关键词。
enum HotSearchKind { topic, repoName }

/// 一条热门搜索词，只由后端热门仓库的真实 topics/名称聚合产生，
/// 不含任何内置词表；[repoCount] 为支撑该词的仓库数（名称词为 1）。
class HotSearchTerm {
  const HotSearchTerm({
    required this.label,
    required this.kind,
    required this.repoCount,
    required this.score,
  });

  final String label;
  final HotSearchKind kind;
  final int repoCount;
  final double score;
}

/// 过于泛化、点了也搜不出区分度的主题不进热门（平台/语言/形态词）。
const _genericHotTopics = {
  'windows',
  'windows-app',
  'windows-application',
  'windows-apps',
  'win32',
  'microsoft-windows',
  'desktop',
  'desktop-app',
  'pc',
  'android',
  'android-app',
  'android-application',
  'android-apps',
  'app',
  'apps',
  'application',
  'applications',
  'mobile',
  'mobile-app',
  'smartphone',
  'kotlin',
  'java',
  'flutter',
  'dart',
  'open-source',
  'opensource',
  'github',
  'free',
  'material-design',
  'material-you',
};

/// 热门搜索聚合：后端 trending（权重 2）与 most-popular（权重 1）
/// 两榜仓库去重后，按 topics 出现仓库数×榜单权重×星标档聚合主题词，
/// 再以榜上仓库名补足名称词。输入为空/无可用词时返回空，
/// 调用方必须如实显示加载失败/暂无数据，绝不回退内置词表冒充热门。
/// 主题词最多占 2/3、名称词保留 1/3 名额，一侧不足时另一侧补满。
List<HotSearchTerm> aggregateHotSearchTerms({
  required List<SearchRepo> trending,
  required List<SearchRepo> popular,
  int limit = 12,
}) {
  if (limit <= 0) return const [];
  // 同一仓库两榜都上：权重相加、星标取大，topics 只计一次。
  final repos = <String, ({SearchRepo repo, double weight})>{};
  void addAll(List<SearchRepo> items, double weight) {
    for (final r in items) {
      final key = r.fullName.toLowerCase();
      if (!key.contains('/')) continue;
      final old = repos[key];
      repos[key] = (
        repo: old == null || r.stars > old.repo.stars ? r : old.repo,
        weight: (old?.weight ?? 0) + weight,
      );
    }
  }

  addAll(trending, 2);
  addAll(popular, 1);
  if (repos.isEmpty) return const [];

  double starFactor(int stars) =>
      1 +
      (stars >= 10000
          ? 0.6
          : stars >= 1000
          ? 0.4
          : stars >= 100
          ? 0.2
          : 0);

  final topicScore = <String, double>{};
  final topicRepos = <String, int>{};
  for (final e in repos.values) {
    final seen = <String>{};
    for (final raw in e.repo.topics) {
      final topic = raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');
      if (topic.length < 3 ||
          _genericHotTopics.contains(topic) ||
          !seen.add(topic)) {
        continue;
      }
      topicScore[topic] =
          (topicScore[topic] ?? 0) + e.weight * starFactor(e.repo.stars);
      topicRepos[topic] = (topicRepos[topic] ?? 0) + 1;
    }
  }
  final topics =
      [
        for (final t in topicScore.keys)
          HotSearchTerm(
            label: t,
            kind: HotSearchKind.topic,
            repoCount: topicRepos[t]!,
            score: topicScore[t]!,
          ),
      ]..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) return byScore;
        final byCount = b.repoCount.compareTo(a.repoCount);
        return byCount != 0 ? byCount : a.label.compareTo(b.label);
      });

  final names = <HotSearchTerm>[];
  final nameSeen = <String>{};
  final rankedRepos = repos.values.toList()
    ..sort((a, b) {
      final sa = a.weight * starFactor(a.repo.stars);
      final sb = b.weight * starFactor(b.repo.stars);
      final byScore = sb.compareTo(sa);
      return byScore != 0
          ? byScore
          : b.repo.downloadCount.compareTo(a.repo.downloadCount);
    });
  for (final e in rankedRepos) {
    final name = e.repo.repoName.trim();
    final key = compactQuery(name);
    if (name.length < 3 ||
        _genericHotTopics.contains(name.toLowerCase()) ||
        !nameSeen.add(key)) {
      continue;
    }
    names.add(
      HotSearchTerm(
        label: name,
        kind: HotSearchKind.repoName,
        repoCount: 1,
        score: e.weight * starFactor(e.repo.stars),
      ),
    );
  }

  final topicQuota = (limit * 2 / 3).ceil();
  final pickedTopics = topics.take(topicQuota).toList();
  // 主题与名称同词（如 topic=termux 且仓库名 termux）只留主题词，
  // 先剔除再占名额，避免重复词浪费位置。
  final topicKeys = pickedTopics.map((t) => compactQuery(t.label)).toSet();
  final pickedNames = names
      .where((n) => !topicKeys.contains(compactQuery(n.label)))
      .take(limit - pickedTopics.length)
      .toList();
  if (pickedTopics.length + pickedNames.length < limit) {
    // 名称词不足时主题补满；主题不足时上面名称已按剩余名额取满。
    for (final t in topics.skip(pickedTopics.length)) {
      if (pickedTopics.length + pickedNames.length >= limit) break;
      if (topicKeys.add(compactQuery(t.label))) pickedTopics.add(t);
    }
  }
  return [...pickedTopics, ...pickedNames].take(limit).toList();
}

/// 搜索场景：普通关键词 / 点标签主题 / 详情相关应用。
/// 不同入口召回与排序不同，不再一律当普通关键词搜。
enum SearchScene { general, topic, related }

/// 主题场景召回词：GitHub topic: 精确限定优先，普通词兜底后端索引。
List<String> topicSceneQueries(String topic) {
  final t = topic.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '-');
  if (t.isEmpty) return const [];
  return ['topic:$t', t];
}

/// 相关应用召回词：共同主题最多取 3 个 topic: 限定，
/// 无主题时退到语言+名称词、简介关键词，保证仍有相关召回。
List<String> relatedSceneQueries(SearchRepo seed) {
  final out = <String>[];
  void add(String q) {
    q = q.trim();
    if (q.isNotEmpty && !out.contains(q)) out.add(q);
  }

  if (seed.owner.isNotEmpty) add('user:${seed.owner}');
  for (final t in seed.topics.take(3)) {
    add('topic:${t.toLowerCase().replaceAll(RegExp(r'\s+'), '-')}');
  }
  if (out.isEmpty && seed.language.isNotEmpty) {
    add('language:${seed.language} ${normalizeQuery(seed.repoName)}');
  }
  if (out.length < 2) {
    final words = normalizeQuery('${seed.repoName} ${seed.description}')
        .split(' ')
        .where((w) => w.length >= 3)
        .take(4)
        .join(' ');
    add(words);
  }
  return out.take(4).toList();
}

Set<String> _wordSet(String s) =>
    normalizeQuery(s).split(' ').where((w) => w.length >= 3).toSet();

/// 相关度：共同主题最重，其次同语言、简介/名称词重合、
/// 有 Windows 安装包与星标只作小幅加权；种子仓库本身恒为负分排除。
int relatedScore(SearchRepo seed, SearchRepo repo) {
  if (repo.fullName.toLowerCase() == seed.fullName.toLowerCase()) {
    return -100000;
  }
  final seedTopics = seed.topics.map((e) => e.toLowerCase()).toSet();
  final shared = repo.topics
      .where((e) => seedTopics.contains(e.toLowerCase()))
      .length;
  var score = shared * 120;
  if (seed.language.isNotEmpty &&
      repo.language.toLowerCase() == seed.language.toLowerCase()) {
    score += 35;
  }
  final seedWords = _wordSet('${seed.repoName} ${seed.description}');
  final repoWords = _wordSet('${repo.repoName} ${repo.description}');
  score += seedWords.intersection(repoWords).length * 14;
  if (repo.hasWindowsInstaller) score += 18;
  if (repo.owner.toLowerCase() == seed.owner.toLowerCase()) score += 40;
  // 星标量级接近优先（对数档差），避免巨头仓库淹没同类小而美。
  int tier(int v) => v >= 10000
      ? 4
      : v >= 1000
      ? 3
      : v >= 100
      ? 2
      : v >= 10
      ? 1
      : 0;
  score += 12 - (tier(repo.stars) - tier(seed.stars)).abs() * 4;
  // 近期活跃：90 天内推送加分、一年以上不加（xiaogit 衰减思路）。
  final pushed = repo.pushedAt;
  if (pushed != null) {
    final days = DateTime.now().difference(pushed).inDays;
    if (days <= 90) {
      score += 10;
    } else if (days <= 365) {
      score += 4;
    }
  }
  // 中文简介对大陆用户更易懂，小幅加分。
  if (RegExp(r'[\u4e00-\u9fff]').hasMatch(repo.description)) score += 6;
  return score;
}

List<SearchRepo> relatedRank(SearchRepo seed, List<SearchRepo> items) {
  final indexed =
      [
        for (var i = 0; i < items.length; i++)
          if (relatedScore(seed, items[i]) > -100000)
            (i, relatedScore(seed, items[i]), items[i]),
      ]..sort((a, b) {
        final c = b.$2.compareTo(a.$2);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
  return [for (final e in indexed) e.$3];
}

/// 主题排序：精确带主题 > 名称命中 > 简介命中，同档保持原序。
List<SearchRepo> topicRank(String topic, List<SearchRepo> items) {
  final t = topic.trim().toLowerCase();
  int score(SearchRepo r) =>
      (r.topics.any((e) => e.toLowerCase() == t) ? 1000 : 0) +
      (normalizeQuery(r.repoName).contains(normalizeQuery(t)) ? 100 : 0) +
      (normalizeQuery(r.description).contains(normalizeQuery(t)) ? 20 : 0) +
      (r.hasWindowsInstaller ? 10 : 0);
  final indexed =
      [for (var i = 0; i < items.length; i++) (i, score(items[i]), items[i])]
        ..sort((a, b) {
          final c = b.$2.compareTo(a.$2);
          return c != 0 ? c : a.$1.compareTo(b.$1);
        });
  return [for (final e in indexed) e.$3];
}

/// 搜索融合池无上限续载的分页映射（纯函数，可测）：
/// 首屏融合返回至多 [searchFirstBatchSize] 条，之后每批
/// [searchContinuationBatchSize] 条；UI offset 是已返回条数，
/// 由它反推下一批的召回页码（后端/GitHub/网页端同页推进），
/// 池子本身不设上限，下滑多少续载多少。
/// GitHub Search API 官方限额：认证 30 次/分钟、未认证
/// 10 次/分钟（按 IP）。本地预算留余量：登录 24、匿名 8。
/// 旧实现不分登录恒 8，单次首屏至多 7 路就吃满预算，
/// 一分钟内第二次搜索本地误报「过于频繁」（QQ 群反馈）。
int searchBudgetPerMinute({required bool loggedIn}) => loggedIn ? 24 : 8;

/// 单次搜索 GitHub API 路数上限：后端（至多 5 路）与网页端
/// 恒在，GitHub 路按登录态收敛保召回不烧配额。登录首屏
/// 5 路（预算 24 可连搜约 4 次/分钟）、续载 3 路；匿名
/// 首屏 3 路、续载 2 路（预算 8）。
int searchRouteLimit({required bool loggedIn, required bool firstPage}) =>
    loggedIn ? (firstPage ? 5 : 3) : (firstPage ? 3 : 2);

/// 按权重降序选路（同权重保原序）：路数收敛后优先留
/// in:name/扩展/纠错等高权重路，不按添加顺序截断丢纠错路。
List<({String q, double weight, String sort})> selectSearchRoutes(
  List<({String q, double weight, String sort})> routes,
  int limit,
) {
  final indexed = routes.indexed.toList()
    ..sort((a, b) {
      final by = b.$2.weight.compareTo(a.$2.weight);
      return by != 0 ? by : a.$1.compareTo(b.$1);
    });
  return [for (final e in indexed.take(limit)) e.$2];
}

const searchFirstBatchSize = 100;
const searchContinuationBatchSize = 50;

int searchContinuationPage(int offset) {
  if (offset <= 0) return 1;
  if (offset <= searchFirstBatchSize) return 2;
  return 2 +
      ((offset - searchFirstBatchSize - 1) ~/ searchContinuationBatchSize) +
      1;
}

/// GitHub 搜索接口只给前 1000 条（per_page=100 时第 10 页封顶），
/// 触顶后换排序变体重新分页召回（best-match→stars→updated→
/// forks 循环），配合网页端续页与后端 offset，续载不设上限；
/// 重复条目由融合去重 + UI 追加去重兜底。
({int apiPage, String sort}) searchApiPageVariant(int page) {
  const sorts = ['', 'stars', 'updated', 'forks'];
  final p = page < 1 ? 1 : page;
  return (
    apiPage: (p - 1) % 10 + 1,
    sort: sorts[((p - 1) ~/ 10) % sorts.length],
  );
}

/// 续载 total 哨兵：任一召回路表明还有更多时，total 至少比
/// 已加载多一批，UI 的 hasMore（loaded<total）才不会在融合池
/// 旧上限处停住；各路都枯竭时 total 收敛到已加载，正常收尾。
int searchContinuationTotal({
  required int offset,
  required int returned,
  required int reportedTotal,
  required bool hasMore,
}) {
  final loaded = offset + returned;
  if (!hasMore) return loaded;
  final sentinel = loaded + searchContinuationBatchSize;
  return reportedTotal > sentinel ? reportedTotal : sentinel;
}

/// 首屏融合池太小须补召回（magpie 案例：后端单平台池
/// 只有 5 条，GitHub 同词 5923 条）：池内去重条数
/// 不足一屏量级时补后端无平台池 + 镜像路，不把后端
/// 小池当全部结果。
const searchSupplementThreshold = 30;
bool searchPoolTooSmall(int pooledUnique) =>
    pooledUnique < searchSupplementThreshold;

/// 筛选后可见太少自动续载：默认仅 Windows 包时
/// 召回池 100 条也可能只确认几条，可见不足一屏用户滑不动、
/// 续载永不触发。可见 <12 且还有更多就自动拉下一批扩池，
/// 核实确认的陆续上屏；无更多/加载中不触发防空转。
bool searchShouldAutoFill({
  required int visibleCount,
  required bool hasMore,
  required bool loadingMore,
}) => visibleCount < 12 && hasMore && !loadingMore;

/// 续载判定：各路都枯竭才收尾；补召回路失败（限流/
/// 断网）时即使后端 total 已耗尽也保 hasMore，下滑
/// 续载换下一批页重试，不卡死在首屏几条。空结果
/// 不保（无可下滑内容，空态给纠错/重试）。
bool searchContinuationHasMore({
  required bool backendMore,
  required bool ghMore,
  required bool supplementFailed,
  required int mergedCount,
  int unknownInstallerCount = 0,
}) =>
    mergedCount > 0 &&
    (backendMore || ghMore || supplementFailed || unknownInstallerCount >= 12);

/// RRF（Reciprocal Rank Fusion）多路融合 + 本地重排：
/// 每路按名次给 1/(k+rank)，权重区分原词路/扩展路/topic 路；
/// 再叠有界本地分（fuzzyScore 归一 + 星标对数封顶），
/// 精确命中压倒一切。去重保信息更全的一份（有安装包字段优先）。
List<SearchRepo> rrfFuse(
  String query,
  List<({List<SearchRepo> items, double weight})> routes, {
  int limit = 50,
}) {
  final scores = <String, double>{};
  final best = <String, SearchRepo>{};
  for (final route in routes) {
    for (var i = 0; i < route.items.length; i++) {
      final r = route.items[i];
      final key = r.fullName.toLowerCase();
      scores[key] = (scores[key] ?? 0) + route.weight / (60 + i + 1);
      final old = best[key];
      if (old == null ||
          (!old.hasWindowsInstaller && r.hasWindowsInstaller) ||
          (old.description.isEmpty && r.description.isNotEmpty)) {
        best[key] = r;
      }
    }
  }
  final qc = compactQuery(query);
  double local(SearchRepo r) {
    var v = fuzzyScore(query, r) / 1000.0;
    if (compactQuery(r.repoName) == qc && qc.isNotEmpty) v += 10;
    // 错一字母的名称词元命中强加分，高星无关仓不埋正确项目。
    if (qc.length >= 4 &&
        normalizeQuery(r.repoName)
            .split(' ')
            .any(
              (token) =>
                  token.length >= 3 &&
                  FuzzyScorer.boundedEditDistance(qc, token, 1) == 1,
            )) {
      v += 0.5;
    }
    // 星标有界加分：对数封顶，高星不碾压相关度。
    var stars = r.stars;
    var log = 0.0;
    while (stars >= 10) {
      stars ~/= 10;
      log += 1;
    }
    // 星标权重加大（有界对数）：同名小项目刷屏时高星本体
    // 靠星标+可安装性浮上来，精确名仍压倒一切。
    v += (log + stars / 10) * 0.05;
    // 已确认有 Windows 包强加分：默认仅 Windows 包筛选下，
    // 确认条目被同名未知条目挤出首屏池 = 显示 0 空屏。
    if (r.hasWindowsInstaller) v += 0.6;
    if (r.isFork) v -= 0.04;
    if (r.archived) v -= 0.05;
    return v;
  }

  // 本地分预计算：旧实现排序比较器里反复 fuzzyScore，
  // O(n log n) 次词典/编辑距离是融合排序卡顿源。
  final localScores = {
    for (final r in best.values) r.fullName.toLowerCase(): local(r),
  };
  final out = best.values.toList()
    ..sort((a, b) {
      final sa =
          (scores[a.fullName.toLowerCase()] ?? 0) +
          (localScores[a.fullName.toLowerCase()] ?? 0);
      final sb =
          (scores[b.fullName.toLowerCase()] ?? 0) +
          (localScores[b.fullName.toLowerCase()] ?? 0);
      final c = sb.compareTo(sa);
      return c != 0 ? c : b.stars.compareTo(a.stars);
    });
  // 结果多样性：同名仓库只让最优一份占前排，其余同名
  // 依次后移与异名结果交错，防同名小项目整屏刷屏淹没
  // 真正想要的项目（magpie 案例）。首位不动。
  final diversified = <SearchRepo>[];
  final deferred = <SearchRepo>[];
  final nameCount = <String, int>{};
  for (final r in out) {
    final key = compactQuery(r.repoName);
    final count = nameCount[key] ?? 0;
    nameCount[key] = count + 1;
    if (count == 0) {
      diversified.add(r);
    } else {
      deferred.add(r);
    }
  }
  // 交错回填：每 3 条异名结果放 1 条同名后排结果。
  final merged = <SearchRepo>[];
  var di = 0;
  for (var i = 0; i < diversified.length; i++) {
    merged.add(diversified[i]);
    if ((i + 1) % 3 == 0 && di < deferred.length) {
      merged.add(deferred[di++]);
    }
  }
  merged.addAll(deferred.skip(di));
  return ensureConfirmedInPool(merged, limit);
}

/// 首屏池保已确认条目（maggie 显示0根因环）：
/// 融合 limit 截断时，已确认有 Windows 包的条目若落在池外，
/// 换掉池尾未确认条目保进来（至多保 20 条）；否则默认
/// 仅 Windows 包筛选下池内全未知、核实慢 = 空屏更少。
List<SearchRepo> ensureConfirmedInPool(List<SearchRepo> merged, int limit) {
  if (merged.length <= limit) return merged;
  final head = merged.take(limit).toList();
  final outsideConfirmed = merged
      .skip(limit)
      .where((r) => r.hasWindowsInstaller)
      .take(20)
      .toList();
  if (outsideConfirmed.isEmpty) return head;
  var replaced = 0;
  for (
    var i = head.length - 1;
    i >= 0 && replaced < outsideConfirmed.length;
    i--
  ) {
    if (!head[i].hasWindowsInstaller) {
      head[i] = outsideConfirmed[replaced++];
    }
  }
  return head;
}

/// 核实优先序：未知条目按 Windows 信号强弱核实，
/// 有包的先确认先上屏，不按相关度逐仓慢慢查 100 条空屏。
int installerVerifyPriority(SearchRepo r) {
  var score = 0;
  final name = r.repoName.toLowerCase();
  final desc = r.description.toLowerCase();
  const winSignals = ['windows', 'win32', 'win64', 'msix', 'msi'];
  if (winSignals.any(name.contains)) score += 40;
  if (r.topics.any(
    (t) =>
        winSignals.any(t.toLowerCase().contains) ||
        t.toLowerCase() == 'desktop',
  )) {
    score += 40;
  }
  if (winSignals.any(desc.contains) || desc.contains('.exe')) score += 20;
  // C#/F#/.NET 生态 Windows 占比高；C++ 桌面应用亦常见。
  if (const {'C#', 'F#', 'C++'}.contains(r.language)) score += 15;
  if (r.latestTag.isNotEmpty) score += 10;
  if (r.downloadCount > 0) score += 10;
  return score;
}

/// 网站搜索多路查询（熔断再修：旧实现网站只查原词一路
/// 每页约 10 条，数量太少）。原词/in:name/扩展/topic/星标
/// 排序多路并行，网站数据充分利用不烧 API 配额。
List<({String q, double weight, bool starsSort})> webSearchQueries(
  String query, {
  List<String> expansionTerms = const [],
  List<String> topics = const [],
}) {
  final out = <({String q, double weight, bool starsSort})>[];
  void add(String q, double w, {bool stars = false}) {
    final t = q.trim();
    if (t.isNotEmpty && !out.any((r) => r.q == t && r.starsSort == stars)) {
      out.add((q: t, weight: w, starsSort: stars));
    }
  }

  add(query, 1.3);
  add('${query.trim()} in:name', 1.4);
  for (final t in expansionTerms.take(6)) {
    add(t, 1.2);
  }
  for (final t in topics.take(1)) {
    add('topic:$t', 1.1);
  }
  add(query, 1.15, stars: true);
  return out;
}

/// 解析 GitHub 网页搜索结果页（网页端召回量大、排序质量高，
/// 与 API 双路融合）。只认嵌入 JSON 的 hl_name 与结果锚点
/// 两种形态，解析不出返回空，失败不卡搜索。星标/简介尽力
/// 而为，缺失不编造（详情页再补全）。
List<SearchRepo> parseGitHubWebSearchRepos(String html) {
  final out = <SearchRepo>[];
  final seen = <String>{};
  void add(String fullName, {String desc = '', int stars = 0}) {
    final clean = fullName
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .trim()
        .replaceAll('\\/', '/');
    final parts = clean.split('/');
    if (parts.length != 2 || parts.any((p) => p.isEmpty)) return;
    const reserved = {
      'search',
      'topics',
      'trending',
      'explore',
      'settings',
      'login',
      'join',
      'features',
      'marketplace',
      'sponsors',
    };
    if (reserved.contains(parts[0].toLowerCase())) return;
    if (!seen.add(clean.toLowerCase())) return;
    out.add(
      SearchRepo(
        name: parts[1],
        fullName: clean,
        owner: parts[0],
        description: desc.replaceAll(RegExp(r'<[^>]+>'), '').trim(),
        stars: stars,
        installerUnknown: true,
      ),
    );
  }

  // 形态一：嵌入 JSON hl_name / hl_trunc_description / followers。
  final hlRe = RegExp(
    r'"hl_name"\s*:\s*"([^"]+)"(?:[^}]*?"hl_trunc_description"\s*:\s*"([^"]*)")?(?:[^}]*?"followers"\s*:\s*(\d+))?',
  );
  for (final m in hlRe.allMatches(html)) {
    add(
      m.group(1)!,
      desc: m.group(2) ?? '',
      stars: int.tryParse(m.group(3) ?? '') ?? 0,
    );
  }
  if (out.isNotEmpty) return out;
  // 形态二：结果标题锚点 href="/owner/repo"。
  final hrefRe = RegExp(r'href="/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)"');
  for (final m in hrefRe.allMatches(html)) {
    add(m.group(1)!);
    if (out.length >= 30) break;
  }
  return out;
}
