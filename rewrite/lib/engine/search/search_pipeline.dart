// 搜索流水线（Windows 口径）：母语扩展逐词审后迁入——
// 扩展词过滤安卓专属词（apk/android/fdroid 等不进 Windows 召回），
// 多路结果 RRF 融合去重，Windows 信号加权、安卓/iOS 降权。
// 与安卓 search_pipeline 同名同义，排序口径差异登记 SYNC-LEDGER。
library;

import 'concept_dictionary.dart';

const _androidOnlyTerms = {
  'apk',
  'android',
  'fdroid',
  'f-droid',
  'termux',
  'shizuku',
  'root',
};

bool isAndroidOnlyTerm(String term) {
  final t = foldDiacritics(term.trim());
  return _androidOnlyTerms.any((a) => t == a || t.contains(' $a'));
}

/// 扩展召回查询：原词 + 概念扩展（滤安卓词），上限防路数爆炸。
List<String> expansionQueries(String query, {int cap = 8}) {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final out = <String>[q];
  for (final term in multilingualExpansion(q)) {
    if (isAndroidOnlyTerm(term)) continue;
    if (!out.contains(term)) out.add(term);
    if (out.length >= cap) break;
  }
  return out;
}

class RankedRepo {
  const RankedRepo(this.fullName, this.stars, this.description);
  final String fullName;
  final int stars;
  final String description;
}

/// Windows 相关性调整：描述含 windows/win32/winui 加分，
/// 纯安卓/iOS 描述降权（不删除，只排序）。
double windowsRelevanceAdjust(RankedRepo r) {
  final d = r.description.toLowerCase();
  var v = 0.0;
  if (d.contains('windows') || d.contains('win32') || d.contains('winui')) {
    v += 0.02;
  }
  if ((d.contains('android') || d.contains('ios')) && !d.contains('windows')) {
    v -= 0.02;
  }
  return v;
}

/// RRF 融合：多路按名次 1/(60+rank) 求和，去重保最高星标信息，
/// 再叠 Windows 调整与有界星标分（log 封顶防高星淹没精确命中）。
List<RankedRepo> fuseSearchResults(List<List<RankedRepo>> routes) {
  final score = <String, double>{};
  final best = <String, RankedRepo>{};
  for (final route in routes) {
    for (var i = 0; i < route.length; i++) {
      final r = route[i];
      final key = r.fullName.toLowerCase();
      score[key] = (score[key] ?? 0) + 1 / (60 + i);
      final old = best[key];
      if (old == null || r.stars > old.stars) best[key] = r;
    }
  }
  final out = best.values.toList()
    ..sort((a, b) {
      double s(RankedRepo r) =>
          (score[r.fullName.toLowerCase()] ?? 0) + windowsRelevanceAdjust(r);
      final byScore = s(b).compareTo(s(a));
      return byScore != 0 ? byScore : b.stars.compareTo(a.stars);
    });
  return out;
}
