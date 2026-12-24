// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 模糊搜索：查询归一化（大小写/分隔符容错）+ 本地结果模糊排序。
/// 结果仍来自后端匿名接口，只重排不编造。
library;

import 'models.dart';

/// 归一化：小写、分隔符 -_/. 统一为空格、折叠空白。
String normalizeQuery(String raw) {
  return raw
      .toLowerCase()
      .replaceAll(RegExp(r'[-_/.]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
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

bool _isSubsequence(String needle, String haystack) {
  var i = 0;
  for (final ch in haystack.runes) {
    if (i < needle.runes.length && ch == needle.runes.elementAt(i)) i++;
  }
  return i >= needle.runes.length;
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
  // 子序列模糊（t r t 式缩写/漏字）：名称命中高于全名命中。
  if (qc.length >= 3 && _isSubsequence(qc, compactQuery(repo.repoName))) {
    score += 25;
  }
  if (qc.length >= 3 && _isSubsequence(qc, compactQuery(repo.fullName))) {
    score += 10;
  }
  // 编辑距离拼写容错：距离越小分越高（阈值随长度放宽，短查询不启用）。
  if (qc.length >= 3) {
    final dist = editDistance(qc, compactQuery(repo.repoName));
    final tolerance = qc.length <= 4 ? 1 : 2;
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
    SearchSort.relevance => '相关度',
    SearchSort.stars => '星标',
    SearchSort.updated => '最近更新',
    SearchSort.downloads => '下载量',
  };
}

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
}) {
  var out = items.where((r) {
    if (language.isNotEmpty &&
        r.language.toLowerCase() != language.toLowerCase()) {
      return false;
    }
    // GitHub 直连条目安装包未知（installerUnknown）不被筛选误杀。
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
  int byRelevance(Repo a, Repo b) => scoreOf(b).compareTo(scoreOf(a));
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
