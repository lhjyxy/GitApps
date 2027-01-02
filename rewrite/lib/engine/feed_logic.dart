// 刷项目/相关推荐纯逻辑（clean-room 参考 Komi 桌面做法：
// 平台感知排序、Hero 头像、Ctrl+R 刷新；不搬其代码）。
// 刷项目：未看优先、已看沉后，台账加权防茧房；
// 相关推荐：同话题/同语言/同作者加权，排除自身。
import 'dart:math' as math;

import 'github_data.dart';

/// 刷项目排序：未看在前；组内按 台账分 + log 星标 排序，
/// 热门不锁死（星标对数封顶）。
List<RepoItem> orderSwipeFeed(
  List<RepoItem> repos, {
  required Set<String> seen,
  required double Function(String repo) boostFor,
}) {
  final dedup = <String, RepoItem>{};
  for (final r in repos) {
    dedup.putIfAbsent(r.fullName.toLowerCase(), () => r);
  }
  final list = dedup.values.toList();
  double score(RepoItem r) =>
      boostFor(r.fullName) + math.log(r.stars + 1) / math.ln10;
  list.sort((a, b) {
    final sa = seen.contains(a.fullName) ? 1 : 0;
    final sb = seen.contains(b.fullName) ? 1 : 0;
    if (sa != sb) return sa - sb;
    return score(b).compareTo(score(a));
  });
  return list;
}

/// 相关推荐排序：话题交集×3 + 同语言 2 + 同作者 2 +
/// log 星标 + 台账分；排除自身与无 Windows 信号纯安卓仓降权。
List<RepoItem> rankRelated(
  RepoItem self,
  List<RepoItem> candidates, {
  required double Function(String repo) boostFor,
  int limit = 12,
}) {
  double score(RepoItem r) {
    var s = math.log(r.stars + 1) / math.ln10 + boostFor(r.fullName);
    s += r.topics.where(self.topics.contains).length * 3;
    if (r.language.isNotEmpty && r.language == self.language) s += 2;
    if (r.owner.isNotEmpty && r.owner == self.owner) s += 2;
    final topics = r.topics.join(' ');
    if (topics.contains('windows') || topics.contains('desktop')) s += 3;
    if (topics.contains('android') && !topics.contains('windows')) s -= 4;
    return s;
  }

  final list = candidates
      .where((r) => r.fullName.toLowerCase() != self.fullName.toLowerCase())
      .toList()
    ..sort((a, b) => score(b).compareTo(score(a)));
  return list.take(limit).toList();
}

/// 资产变体过滤（Komi variant pinning 思路 clean-room）：
/// 用户给正则只留匹配资产；正则非法返回原列表不崩。
List<T> filterAssetsByPattern<T>(
  List<T> assets,
  String pattern,
  String Function(T) nameOf,
) {
  final p = pattern.trim();
  if (p.isEmpty) return assets;
  try {
    final re = RegExp(p, caseSensitive: false);
    final hit = assets.where((a) => re.hasMatch(nameOf(a))).toList();
    return hit.isEmpty ? assets : hit;
  } catch (_) {
    return assets;
  }
}

/// 隐藏应用不检测更新（Linux 串联口径）：更新候选先剔隐藏。
List<String> updateCandidates(List<String> apps, Set<String> hidden) =>
    apps.where((a) => !hidden.contains(a)).toList();
