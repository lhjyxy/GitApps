// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 模糊搜索：查询归一化（大小写/分隔符容错）+ 本地结果模糊排序。
/// 结果仍来自后端匿名接口，只重排不编造。
library;

import 'l10n.dart';

import '../search/concept_dictionary.dart';
import '../search/fuzzy_scorer.dart';
import '../search/translation_expander.dart';
import 'models.dart';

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

bool isDeveloperRepo(Repo repo) =>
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
int whitelistPinScore(String query, Repo repo) {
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

/// 查询的翻译扩展词（文件管理器 → file manager…），供本地排序/
/// 严格判定认英文结果；无词典命中返回空。
String? _expansionCacheQuery;
List<String> _expansionCacheTerms = const [];

/// 扩展词按查询记忆：fuzzyScore 每仓库调用一次，旧实现
/// 每卡重跑词典子串扫描+全词典排序，是搜索排序掉帧源。
List<String> queryExpansionTerms(String query) {
  if (_expansionCacheQuery == query) return _expansionCacheTerms;
  final terms = <String>[
    ...const TranslationExpander(config: TranslationSearchConfig(enabled: true))
        .expandWithDictionary(query.trim().split(_normalizeSpaceRe))
        .expansionTerms,
    ...conceptExpansion(query).keywords,
  ];
  _expansionCacheQuery = query;
  _expansionCacheTerms = terms;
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

/// 模糊分：全名/名称精确包含最高，词元命中次之，子序列兜底。
int fuzzyScore(String query, Repo repo) {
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
    if (topics.contains(token)) score += 12;
    if (desc.contains(token)) score += 6;
  }
  // 翻译扩展词命中：中文搜英文仓库时名称/主题/简介含扩展短语
  // 给分，否则英文结果全是 0 分、相关度排序形同虚设。
  for (final term in queryExpansionTerms(query)) {
    final t = normalizeQuery(term);
    final words = t.split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) continue;
    if (words.every(name.contains)) score += 45;
    if (topics.contains(t)) score += 30;
    if (desc.contains(t)) score += 20;
    for (final w in words) {
      if (name.contains(w)) score += 8;
      if (desc.contains(w)) score += 3;
    }
  }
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
  if (qc.length >= 3) {
    final tolerance = qc.length <= 4 ? 1 : 2;
    final dist = FuzzyScorer.boundedEditDistance(
      qc,
      compactQuery(repo.repoName),
      tolerance,
    );
    if (dist > 0 && dist <= tolerance) score += 40 - dist * 12;
  }
  return score + whitelistPinScore(query, repo);
}

/// 按模糊分稳定重排（同分保持后端原序）。
List<Repo> fuzzyRank(String query, List<Repo> items) {
  final indexed = [
    for (var i = 0; i < items.length; i++) (i, fuzzyScore(query, items[i])),
  ];
  indexed.sort((a, b) {
    final byScore = b.$2.compareTo(a.$2);
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) items[e.$1]];
}

/// 搜索排序方式。
enum SearchSort { relevance, stars, updated, downloads }

extension SearchSortLabel on SearchSort {
  String get label => switch (this) {
    SearchSort.relevance => tr('相关度', 'Relevance'),
    SearchSort.stars => tr('星标', 'Stars'),
    SearchSort.updated => tr('最近更新', 'Recently updated'),
    SearchSort.downloads => tr('下载量', 'Downloads'),
  };
}

bool descContains(Repo repo, String phrase) =>
    normalizeQuery(repo.description).contains(phrase) ||
    repo.topics.map(normalizeQuery).any((t) => t.contains(phrase));

/// 严格模式判定：名称/全名与查询强匹配才保留，过滤弱相关。
bool strictMatch(String query, Repo repo) {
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
  // 白名单精确命中不被严格模式误杀（搜 TROOT 置顶第一）。
  return whitelistPinScore(query, repo) >= 90000;
}

/// 搜索结果筛选 + 排序（本地真生效，结果仍来自后端）。
/// 严格模式过滤弱相关；语言/有安卓安装包按后端字段过滤。
List<Repo> applySearchView(
  String query,
  List<Repo> items, {
  SearchSort sort = SearchSort.relevance,
  String language = '',
  bool onlyAndroidInstaller = false,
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
    // 有安卓安装包筛选必须真：只保留已确认有 APK 的仓库。
    // GitHub 直连条目未知时由页面层逐个核实 Release（见 pages
    // _verifyInstallers），核实前不冒充有安装包混进结果。
    // 默认 APK 筛选放宽：已确认无包才隐藏，未知先显示并标注
    // 可装核实中（页面核实回填），不把搜到的结果先藏掉。
    if (onlyAndroidInstaller && !r.hasAndroidInstaller && !r.installerUnknown) {
      return false;
    }
    if (strict && !strictMatch(query, r)) return false;
    return true;
  }).toList();
  // 严格模式关模糊：只按精确命中+白名单置顶排，不用编辑距离/子序列分。
  int scoreOf(Repo r) => strict
      ? whitelistPinScore(query, r) +
            (compactQuery(r.repoName) == compactQuery(query) ? 100 : 0) +
            (normalizeQuery(r.repoName).startsWith(normalizeQuery(query))
                ? 50
                : 0)
      : fuzzyScore(query, r);
  // 分数预计算：排序比较器里重算 fuzzyScore 是 O(n log n)
  // 次词典/编辑距离，星标/更新/下载排序下整表反复打分。
  final scoreCache = <Repo, int>{for (final r in out) r: scoreOf(r)};
  int byRelevance(Repo a, Repo b) =>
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
        out = fuzzyRank(query, out);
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

/// 纠错提示（SymSpell 对称删除）：零结果时给「你是不是想搜 X」，
/// 词表 = 内置技术词典 + 旗下产品/开发者名，只提示不自动改查询。
String? typoSuggestion(String query) {
  final q = compactQuery(query);
  if (q.length < 4) return null;
  final suggester = TypoSuggester()
    ..addTerms(TranslationExpander.dictionaryTerms)
    ..addTerms(developerProducts, frequency: 5)
    ..addTerms(const ['termux', 'magisk', 'github', 'android', 'flutter']);
  final hits = suggester.suggest(q, limit: 1);
  return hits.isEmpty ? null : hits.first;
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
  required List<Repo> trending,
  required List<Repo> popular,
  int limit = 12,
}) {
  if (limit <= 0) return const [];
  // 同一仓库两榜都上：权重相加、星标取大，topics 只计一次。
  final repos = <String, ({Repo repo, double weight})>{};
  void addAll(List<Repo> items, double weight) {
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
List<String> relatedSceneQueries(Repo seed) {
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
/// 有安卓安装包与星标只作小幅加权；种子仓库本身恒为负分排除。
int relatedScore(Repo seed, Repo repo) {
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
  if (repo.hasAndroidInstaller) score += 18;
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
  final pushed = DateTime.tryParse(repo.pushedAt);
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

List<Repo> relatedRank(Repo seed, List<Repo> items) {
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
List<Repo> topicRank(String topic, List<Repo> items) {
  final t = topic.trim().toLowerCase();
  int score(Repo r) =>
      (r.topics.any((e) => e.toLowerCase() == t) ? 1000 : 0) +
      (normalizeQuery(r.repoName).contains(normalizeQuery(t)) ? 100 : 0) +
      (normalizeQuery(r.description).contains(normalizeQuery(t)) ? 20 : 0) +
      (r.hasAndroidInstaller ? 10 : 0);
  final indexed =
      [for (var i = 0; i < items.length; i++) (i, score(items[i]), items[i])]
        ..sort((a, b) {
          final c = b.$2.compareTo(a.$2);
          return c != 0 ? c : a.$1.compareTo(b.$1);
        });
  return [for (final e in indexed) e.$3];
}

/// RRF（Reciprocal Rank Fusion）多路融合 + 本地重排：
/// 每路按名次给 1/(k+rank)，权重区分原词路/扩展路/topic 路；
/// 再叠有界本地分（fuzzyScore 归一 + 星标对数封顶），
/// 精确命中压倒一切。去重保信息更全的一份（有安装包字段优先）。
List<Repo> rrfFuse(
  String query,
  List<({List<Repo> items, double weight})> routes, {
  int limit = 50,
}) {
  final scores = <String, double>{};
  final best = <String, Repo>{};
  for (final route in routes) {
    for (var i = 0; i < route.items.length; i++) {
      final r = route.items[i];
      final key = r.fullName.toLowerCase();
      scores[key] = (scores[key] ?? 0) + route.weight / (60 + i + 1);
      final old = best[key];
      if (old == null ||
          (!old.hasAndroidInstaller && r.hasAndroidInstaller) ||
          (old.description.isEmpty && r.description.isNotEmpty)) {
        best[key] = r;
      }
    }
  }
  final qc = compactQuery(query);
  double local(Repo r) {
    var v = fuzzyScore(query, r) / 1000.0;
    if (compactQuery(r.repoName) == qc && qc.isNotEmpty) v += 10;
    // 星标有界加分：对数封顶，高星不碾压相关度。
    var stars = r.stars;
    var log = 0.0;
    while (stars >= 10) {
      stars ~/= 10;
      log += 1;
    }
    v += (log + stars / 10) * 0.002;
    if (r.archived == true) v -= 0.05;
    return v;
  }

  final out = best.values.toList()
    ..sort((a, b) {
      final sa = (scores[a.fullName.toLowerCase()] ?? 0) + local(a);
      final sb = (scores[b.fullName.toLowerCase()] ?? 0) + local(b);
      final c = sb.compareTo(sa);
      return c != 0 ? c : b.stars.compareTo(a.stars);
    });
  return out.take(limit).toList();
}
