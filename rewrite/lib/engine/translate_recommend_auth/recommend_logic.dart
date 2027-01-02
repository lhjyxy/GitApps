// GitApps Windows rewrite · 推荐评分纯函数（审阅见 REUSE-AUDIT-tra.md）
// 从 recommendation_v2 抽纯判定：信号权重（下载/星标强、停留弱）、
// 衰减/边际递减、质量/新鲜/可装分、多目标加权、探索比例、防茧房
// （MMR + 类别/作者配额 + 连续同类上限 + 熵守卫判定）。
// Windows 改写：hasAndroidInstaller→hasWindowsInstaller；删 root/GMS/
// 移动流量/使用情况权限等安卓假设；RecoProfile 状态机与全量
// rankRecommendations 未整迁（依赖 tag_taxonomy 画像账本，后续域）。
library;

import 'dart:math' as math;

/// 推荐信号（Windows 口径）。usage 只接受应用内自记信号，
/// 不读系统使用情况统计。
enum RecoSignal {
  impression,
  cardDwell,
  skip,
  detailOpen,
  detailDwell,
  detailBounce,
  deepBrowse,
  revisit,
  searchIntent,
  star,
  unstar,
  favorite,
  unfavorite,
  share,
  followAuthor,
  downloadStart,
  downloadComplete,
  downloadCancel,
  downloadFail,
  installSuccess,
  installFail,
  retained7Days,
  usage,
  updateKept,
  notInterested,
  hideAuthor,
  hideTopic,
  report,
  uninstall,
  reinstall,
  deleteDownloadedInstaller,
}

/// 信号可靠性：显式 > 安装留存 > 下载 > 星标 > 深挖 > 停留 > 曝光。
double signalReliability(RecoSignal type) => switch (type) {
  RecoSignal.notInterested ||
  RecoSignal.hideAuthor ||
  RecoSignal.hideTopic ||
  RecoSignal.report => 1.0,
  RecoSignal.uninstall ||
  RecoSignal.retained7Days ||
  RecoSignal.usage ||
  RecoSignal.reinstall => 0.95,
  RecoSignal.installSuccess || RecoSignal.downloadComplete => 0.9,
  RecoSignal.star ||
  RecoSignal.favorite ||
  RecoSignal.share ||
  RecoSignal.followAuthor => 0.8,
  RecoSignal.deepBrowse ||
  RecoSignal.revisit ||
  RecoSignal.searchIntent => 0.6,
  RecoSignal.detailDwell || RecoSignal.detailOpen => 0.45,
  RecoSignal.cardDwell || RecoSignal.skip => 0.3,
  RecoSignal.impression => 0.15,
  _ => 0.5,
};

/// 位置偏差校正：位置越靠前点击越打折（0 位=1，9 位≈0.67）。
double positionBiasFactor(int? position) {
  if (position == null || position <= 0) return 1;
  return 1 / (1 + 0.15 * (math.log(position + 1) / math.ln2));
}

/// 逛街型用户（只看不下）停留分打折。
double dwellFactor({required int weakEventCount, required int strongEventCount}) =>
    (weakEventCount >= 20 && strongEventCount == 0) ? 0.5 : 1.0;

/// 单信号基础分（旧版 applyEvent 各分支数值抽纯函数）。
/// 强：下载完成 2.5、安装 6（已记下载补 3.5）、星标 4、留存 4；
/// 弱：卡片停留 0.3/0.8、详情打开 1、详情停留 1/2。
/// 下载失败/安装失败记 0（网络/签名/空间问题不是讨厌）。
double signalBaseScore(
  RecoSignal type, {
  int dwellMs = 0,
  bool scrolled = false,
  int? position,
  bool forOther = false,
  int batchSize = 1,
  int cancelCount = 0,
  int longDwellNoDownloadCount = 0,
  bool downloadAlreadyCredited = false,
  double dwellFactorValue = 1.0,
}) {
  final pos = positionBiasFactor(position);
  final batch = batchSize >= 5 ? 0.3 : 1.0;
  return switch (type) {
    RecoSignal.impression => 0,
    RecoSignal.cardDwell =>
      dwellMs < 800
          ? -0.6
          : (dwellMs >= 4000 ? 0.8 : (dwellMs >= 1500 ? 0.3 : 0)) *
                dwellFactorValue *
                pos,
    RecoSignal.skip => -0.6,
    RecoSignal.detailOpen => 1.0 * pos,
    RecoSignal.detailDwell =>
      (dwellMs < 2000 && !scrolled)
          ? -1.5
          : (dwellMs >= 15000 && longDwellNoDownloadCount >= 3)
          ? -0.8
          : (dwellMs >= 15000 ? 2.0 : 1.0) *
                (scrolled ? 1.0 : 0.6) *
                dwellFactorValue *
                pos,
    RecoSignal.detailBounce => -1.5,
    RecoSignal.deepBrowse => 1.5 * pos,
    RecoSignal.revisit => 2,
    RecoSignal.searchIntent => 0.5,
    RecoSignal.star => 4,
    RecoSignal.unstar => -3,
    RecoSignal.favorite => 3,
    RecoSignal.unfavorite => -2.5,
    RecoSignal.share => 4 * (forOther ? 0.6 : 1),
    RecoSignal.followAuthor => 4,
    RecoSignal.downloadStart => 1,
    RecoSignal.downloadComplete => 2.5 * batch * (forOther ? 0.6 : 1),
    RecoSignal.downloadCancel => cancelCount >= 2 ? -3 : 0,
    RecoSignal.downloadFail || RecoSignal.installFail => 0,
    RecoSignal.installSuccess =>
      (downloadAlreadyCredited ? 3.5 : 6.0) * batch * (forOther ? 0.6 : 1),
    RecoSignal.reinstall => 3,
    RecoSignal.retained7Days => 4,
    RecoSignal.usage => 0, // 由 usageScore 按时长另计
    RecoSignal.updateKept => 2,
    RecoSignal.notInterested => -8,
    RecoSignal.hideAuthor || RecoSignal.hideTopic => -10,
    RecoSignal.report => -10,
    RecoSignal.deleteDownloadedInstaller => -3,
    RecoSignal.uninstall => 0, // 由 uninstallPenalty 按龄另计
  };
}

/// 先下载后星标 = 用过后很满意，最强一档：2.5+4=6.5 高于
/// 单独安装 6、单独星标 4、单独下载 2.5。停留只是弱探针。
double downloadThenStarScore() =>
    signalBaseScore(RecoSignal.downloadComplete) +
    signalBaseScore(RecoSignal.star);

/// 卸载惩罚（正数）：秒卸最重，长期用后卸载较轻，批量/回滚
/// 不是讨厌只记小分。返回 (itemPenalty, categoryPenalty)。
({double item, double category}) uninstallPenalty({
  Duration? installedAge,
  bool afterUpdate = false,
  bool rollbackToOldVersion = false,
  int batchSize = 1,
  bool forOther = false,
  bool hasReplacement = false,
}) {
  double item;
  double category;
  if (rollbackToOldVersion) {
    item = 1;
    category = 0;
  } else if (batchSize >= 5) {
    item = 1;
    category = 0.5;
  } else if (afterUpdate) {
    item = 5;
    category = 1.5;
  } else if (installedAge != null && installedAge.inMinutes <= 10) {
    item = 8;
    category = 4;
  } else if (installedAge != null && installedAge.inDays < 1) {
    item = 7;
    category = 3.5;
  } else if (installedAge != null && installedAge.inDays >= 14) {
    item = 4;
    category = 2;
  } else {
    item = 6;
    category = 3;
  }
  if (forOther) category *= 0.5;
  if (hasReplacement && !rollbackToOldVersion) category = 0;
  return (item: item, category: category);
}

/// 使用时长分：对数封顶 5（60 分钟约 2.2，600 分钟封顶）。
double usageScore(int minutes) {
  if (minutes <= 0) return 0;
  final v = 5 * math.log(1 + minutes / 15) / math.log(1 + 600 / 15);
  return v.clamp(0, 5).toDouble();
}

/// 半衰期衰减：负分半衰期封顶 30 天（负分衰减不慢于正分长期）。
double decayedWeight(
  double value, {
  required double ageDays,
  required double halfLifeDays,
  double negativeHalfLifeDays = 30,
}) {
  if (ageDays <= 0) return value;
  final hl = value < 0 && halfLifeDays > negativeHalfLifeDays
      ? negativeHalfLifeDays
      : halfLifeDays;
  return value * math.pow(0.5, ageDays / hl).toDouble();
}

/// 短长期合成：短期够强（|s|>=6）临时压过长期，平时只做修正。
double combinedWeight(double shortValue, double longValue) {
  final shortFactor = shortValue.abs() >= 6 ? 1.2 : 0.7;
  return longValue + shortFactor * shortValue;
}

/// 同类第 n 次正加分边际递减 0.6^(n-1)，防正分霸榜。
double marginalFactor(int positiveCount) =>
    positiveCount <= 1 ? 1.0 : math.pow(0.6, positiveCount - 1).toDouble();

/// 质量分 0~1：只用可核实字段。Windows 改写：可装分认
/// Windows 安装包（旧版 hasAndroidInstaller）。
double qualityScore({
  required int stars,
  required int downloadCount,
  required int forks,
  required String description,
  required String licenseName,
  required bool hasWindowsInstaller,
  bool isFork = false,
}) {
  var q = 0.0;
  q += 0.40 * (math.log(stars + 1) / math.log(100000)).clamp(0, 1);
  q += 0.20 * (math.log(downloadCount + 1) / math.log(1000000)).clamp(0, 1);
  q += 0.10 * (math.log(forks + 1) / math.log(10000)).clamp(0, 1);
  if (description.trim().length >= 20) q += 0.10;
  if (licenseName.isNotEmpty) q += 0.05;
  if (hasWindowsInstaller) q += 0.15;
  if (isFork) q -= 0.15;
  return q.clamp(0, 1).toDouble();
}

double freshnessScore({
  DateTime? pushedAt,
  DateTime? latestDate,
  DateTime? createdAt,
  DateTime? majorUpdateAt,
  int? starGrowth30d,
  required DateTime now,
}) {
  final dates = [pushedAt, latestDate].whereType<DateTime>().toList();
  double base;
  if (dates.isEmpty) {
    base = 0.3;
  } else {
    dates.sort();
    final ageDays = now.difference(dates.last).inDays;
    base = ageDays < 0
        ? 1
        : ageDays > 730
        ? 0
        : math.exp(-ageDays / 270).toDouble();
  }
  var bonus = 0.0;
  for (final d in [createdAt, majorUpdateAt]) {
    if (d == null) continue;
    final age = now.difference(d).inDays;
    if (age >= 0 && age <= 30) bonus += 0.25 * (1 - age / 30);
  }
  final growth = starGrowth30d;
  if (growth != null && growth > 0) {
    bonus +=
        0.15 * (math.log(1 + growth) / math.log(10001)).clamp(0, 1).toDouble();
  }
  return (base + bonus).clamp(0, 1).toDouble();
}

bool isFreshRelease({
  DateTime? createdAt,
  DateTime? majorUpdateAt,
  DateTime? latestDate,
  required DateTime now,
}) {
  for (final d in [createdAt, majorUpdateAt, latestDate]) {
    if (d == null) continue;
    final age = now.difference(d).inDays;
    if (age >= 0 && age <= 30) return true;
  }
  return false;
}

/// 可装分：确认有 Windows 包=1，未知=0.4，无=0。
double installableScore({
  required bool hasWindowsInstaller,
  required bool installerUnknown,
}) => hasWindowsInstaller ? 1 : (installerUnknown ? 0.4 : 0);

/// 多目标加权（RecoConfig 默认权重）：相关 .40/质量 .25/
/// 新鲜 .10/可装 .10/探索 .10/互补 .05；满足度压制同类替代品
/// 乘 (1-0.85*S)，专业用户压制上限另由调用方夹。
double candidateScore({
  required double relevance,
  required double quality,
  required double freshness,
  required double installable,
  double explore = 0,
  double complement = 0,
  double satisfaction = 0,
}) {
  final base =
      0.40 * relevance +
      0.25 * quality +
      0.10 * freshness +
      0.10 * installable +
      0.10 * explore +
      0.05 * complement;
  final suppressed = base * (1 - 0.85 * satisfaction.clamp(0, 1));
  return suppressed;
}

enum RecoSessionKind { normal, idleBrowsing, urgentPurpose, batchRestore }

/// 探索比例：冷 40/普通 30/成熟 25/目的 10，下限 15% 上限 55%
/// （目的会话除外）；爱新鲜 +10%、爱稳定 -10%、换口味 +15%。
double exploreRatio({
  required bool isCold,
  required bool isMature,
  RecoSessionKind session = RecoSessionKind.normal,
  double? novelty,
  bool tasteRefresh = false,
}) {
  if (session == RecoSessionKind.urgentPurpose) return 0.10;
  var ratio = isCold ? 0.40 : (isMature ? 0.25 : 0.30);
  if (session == RecoSessionKind.idleBrowsing) ratio += 0.05;
  if (session == RecoSessionKind.batchRestore) ratio = 0.15;
  if (novelty != null) {
    if (novelty >= 0.65) ratio += 0.10;
    if (novelty <= 0.35) ratio -= 0.10;
  }
  if (tasteRefresh) ratio += 0.15;
  return ratio.clamp(0.15, 0.55).toDouble();
}

/// MMR 值：lambda*分 - (1-lambda)*与已选最大相似度。
double mmrValue({
  required double score,
  required double maxSimilarityToSelected,
  double lambda = 0.75,
}) => lambda * score - (1 - lambda) * maxSimilarityToSelected;

/// 防茧房守卫判定（首页前 20）：类别数下限、top3 类别占比
/// 上限 60%（熵守卫）、同作者上限 2。
({bool needNewCategory, bool entropyGuard}) diversityGuard(
  List<String> selectedCategories,
) {
  final distinct = selectedCategories.toSet().length;
  final needNew =
      selectedCategories.length < 20 &&
      (20 - selectedCategories.length) <= (8 - distinct) &&
      distinct < 8;
  var entropy = false;
  if (selectedCategories.length >= 6 && selectedCategories.length < 20) {
    final counts = <String, int>{};
    for (final c in selectedCategories) {
      counts[c] = (counts[c] ?? 0) + 1;
    }
    final sorted = counts.values.toList()..sort((a, b) => b.compareTo(a));
    final top3 = sorted.take(3).fold<int>(0, (a, b) => a + b);
    entropy = top3 / selectedCategories.length > 0.60;
  }
  return (needNewCategory: needNew, entropyGuard: entropy);
}

class RecoCandidatePure {
  const RecoCandidatePure({
    required this.key,
    required this.score,
    required this.category,
    this.author = '',
    this.isExplore = false,
    this.quality = 0,
  });
  final String key;
  final double score;
  final String category;
  final String author;
  final bool isExplore;
  final double quality;
}

/// 防茧房重排（纯函数）：贪心 MMR（同类相似度按 1 计、异类 0 的
/// 简化口径，完整话题相似度待画像域）+ 窗口同类配额（20 内
/// 同类 <=3）+ 不连续 3 个同类 + 前 20 同作者 <=2 + 探索位按
/// 比例落位（探索候选质量门槛 0.35）。守卫无候选时逐级放宽，
/// 不丢候选、不死循环。
List<RecoCandidatePure> rerankDiverse(
  List<RecoCandidatePure> candidates, {
  double exploreRatioValue = 0.30,
  int? limit,
}) {
  final pool = [...candidates]..sort((a, b) => b.score.compareTo(a.score));
  final out = <RecoCandidatePure>[];
  bool quotaOk(RecoCandidatePure c) {
    final recent = out.length <= 20 ? out : out.sublist(out.length - 20);
    if (recent.where((s) => s.category == c.category).length >= 3) {
      return false;
    }
    if (out.length >= 2 &&
        out[out.length - 1].category == c.category &&
        out[out.length - 2].category == c.category) {
      return false;
    }
    if (out.length < 20 &&
        c.author.isNotEmpty &&
        out.where((s) => s.author == c.author).length >= 2 &&
        pool.any((p) => p.author != c.author)) {
      return false;
    }
    return true;
  }

  while (pool.isNotEmpty && (limit == null || out.length < limit)) {
    final nextPos = out.length + 1;
    final wantExplore =
        exploreRatioValue > 0 &&
        (nextPos * exploreRatioValue).floor() >
            ((nextPos - 1) * exploreRatioValue).floor() &&
        pool.any((c) => c.isExplore && c.quality >= 0.35);
    RecoCandidatePure? pick;
    var best = double.negativeInfinity;
    for (final c in pool) {
      if (wantExplore && !c.isExplore) continue;
      if (!quotaOk(c)) continue;
      final sim = out.any((s) => s.category == c.category) ? 1.0 : 0.0;
      final v = mmrValue(score: c.score, maxSimilarityToSelected: sim);
      if (v > best) {
        best = v;
        pick = c;
      }
    }
    pick ??= pool.firstWhere(quotaOk, orElse: () => pool.first);
    out.add(pick);
    pool.remove(pick);
  }
  return out;
}
