// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 个性化推荐排序：参考大平台信息流机制只学思路
/// （兴趣权重衰减、强弱信号分级、跳过负反馈、探索与
/// 利用平衡、新鲜度、已看去重、冷启动热门），按
/// GitHub 特性适配（话题/作者/语言/星标/活跃度/
/// 可装性）。画像只在本机，不外发。
library;

import 'dart:math' as math;

import 'models.dart';

/// 信号强度：下载/星标为强信号（等价完播+点赞），
/// 详情停留中信号，卡片停留弱信号，快速跳过负反馈。
enum RecommendSignal { download, star, detailDwell, cardDwell, skip }

double recommendSignalWeight(RecommendSignal s, {int dwellMs = 0}) =>
    switch (s) {
      RecommendSignal.download => 5,
      RecommendSignal.star => 4,
      RecommendSignal.detailDwell => dwellMs >= 15000 ? 2.5 : 1,
      RecommendSignal.cardDwell => dwellMs >= 4000 ? 1.5 : 0.3,
      RecommendSignal.skip => -1.2,
    };

/// 兴趣权重衰减：每次更新先整体乘衰减因子，旧兴趣
/// 自然淡出；权重钳制防单话题霸榜。
Map<String, double> decayWeights(
  Map<String, double> weights, {
  double factor = 0.92,
}) => {
  for (final e in weights.entries)
    if ((e.value * factor).abs() >= 0.05) e.key: e.value * factor,
};

Map<String, double> applySignal(
  Map<String, double> weights,
  Repo repo,
  RecommendSignal signal, {
  int dwellMs = 0,
}) {
  final out = decayWeights(weights);
  final w = recommendSignalWeight(signal, dwellMs: dwellMs);
  for (final t in repo.topics) {
    final k = t.toLowerCase();
    out[k] = ((out[k] ?? 0) + w).clamp(-6, 12);
  }
  if (repo.language.isNotEmpty) {
    final k = 'lang:${repo.language.toLowerCase()}';
    out[k] = ((out[k] ?? 0) + w * 0.5).clamp(-6, 12);
  }
  final owner = 'owner:${repo.ownerLogin.toLowerCase()}';
  out[owner] = ((out[owner] ?? 0) + w * 0.4).clamp(-6, 12);
  return out;
}

/// 单仓得分：画像匹配 + 冷启动热门（星标对数）+
/// 新鲜度（近期推送）+ 可装性；已看降权去重。
double recommendScore(
  Repo repo, {
  required Map<String, double> weights,
  required Set<String> seen,
  DateTime? now,
  int usageMinutes = 0,
  int usageLastUsedDaysAgo = -1,
}) {
  var score = 0.0;
  for (final t in repo.topics) {
    score += weights[t.toLowerCase()] ?? 0;
  }
  score += weights['lang:${repo.language.toLowerCase()}'] ?? 0;
  score += weights['owner:${repo.ownerLogin.toLowerCase()}'] ?? 0;
  // 冷启动/热门兜底：无画像时星标量级决定顺序。
  score += math.log(repo.stars + 1) * 0.8;
  score += math.log(repo.downloadCount + 1) * 0.3;
  if (repo.hasAndroidInstaller) score += 1.5;
  final pushed = DateTime.tryParse(repo.pushedAt);
  if (pushed != null) {
    final days = (now ?? DateTime.now()).difference(pushed).inDays;
    if (days <= 30) {
      score += 2;
    } else if (days <= 180) {
      score += 1;
    } else if (days > 730) {
      score -= 1;
    }
  }
  score += usageScore(usageMinutes);
  score += usageRecencyScore(usageLastUsedDaysAgo);
  if (seen.contains(repo.fullName.toLowerCase())) score -= 8;
  return score;
}

/// 排序 + 探索位：每 5 张插入 1 张探索卡（画像外
/// 高热度），避免信息茧房；其余按得分利用排序。
List<Repo> rankRecommended(
  List<Repo> items, {
  required Map<String, double> weights,
  required Set<String> seen,
  bool personalized = true,
  DateTime? now,
  Map<String, int> usageMinutesByRepo = const {},
  Map<String, int> usageLastUsedDaysByRepo = const {},
}) {
  final scored = [
    for (final r in items)
      (
        r,
        recommendScore(
          r,
          weights: personalized ? weights : const {},
          seen: seen,
          now: now,
          usageMinutes: usageMinutesByRepo[r.fullName.toLowerCase()] ?? 0,
          usageLastUsedDaysAgo:
              usageLastUsedDaysByRepo[r.fullName.toLowerCase()] ?? -1,
        ),
      ),
  ]..sort((a, b) => b.$2.compareTo(a.$2));
  if (!personalized || weights.isEmpty || scored.length < 6) {
    return capSameCategory([for (final e in scored) e.$1]);
  }
  // 探索池：话题与画像无交集但热度高者。
  bool isExplore(Repo r) =>
      r.topics.every((t) => (weights[t.toLowerCase()] ?? 0) <= 0);
  final exploit = [
    for (final e in scored)
      if (!isExplore(e.$1)) e.$1,
  ];
  final explore = [
    for (final e in scored)
      if (isExplore(e.$1)) e.$1,
  ];
  final out = <Repo>[];
  var ei = 0;
  for (var i = 0; i < exploit.length; i++) {
    out.add(exploit[i]);
    if ((i + 1) % 4 == 0 && ei < explore.length) out.add(explore[ei++]);
  }
  out.addAll(explore.skip(ei));
  return capSameCategory(out);
}

/// 同类限量保多样性：同一主话题在前列最多 3 个，
/// 其余同类后移，用户只需选最好的几个。
List<Repo> capSameCategory(List<Repo> items, {int perCategory = 3}) {
  final counts = <String, int>{};
  final head = <Repo>[];
  final tail = <Repo>[];
  for (final item in items) {
    final key = item.topics.isEmpty
        ? 'lang:${item.language.toLowerCase()}'
        : item.topics.first.toLowerCase();
    final n = counts[key] ?? 0;
    if (n < perCategory) {
      counts[key] = n + 1;
      head.add(item);
    } else {
      tail.add(item);
    }
  }
  return [...head, ...tail];
}

/// 使用时长分：用得越久分越高（封顶防霸榜）。
double usageScore(int minutes) =>
    minutes <= 0 ? 0 : (minutes / 60).clamp(0, 5).toDouble();

/// 最近使用分：近7天用过加分，越久没用越低（-1=未知不扣）。
double usageRecencyScore(int lastUsedDaysAgo) => lastUsedDaysAgo < 0
    ? 0
    : lastUsedDaysAgo <= 7
    ? 2
    : lastUsedDaysAgo <= 30
    ? 1
    : 0;

