// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 识别本地规则（预览版3.1）：在后端置信度之上做包名/标签精确匹配加权，
/// 候选重排序、减少待确认。纯函数可测，不假优化——规则与阈值写明。
library;

import 'dart:math' as math;

import 'models.dart';

String normalizeName(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[-_.\s]'), '');

/// 本地加权分：包名尾段=仓库名 +0.25；包名含 owner+repo +0.15；
/// 应用标签=仓库名 +0.15；标签含仓库名 +0.05。封顶 0.35。
double localBoost(InstalledApp app, MatchCandidate c) {
  final pkg = app.packageName.toLowerCase();
  final tail = normalizeName(pkg.split('.').last);
  final repo = normalizeName(c.repo);
  final owner = normalizeName(c.owner);
  final label = normalizeName(app.label);
  var boost = 0.0;
  // 空串 contains 恒真白送分：owner/repo/label 任一为空不给对应加权，
  // 过短（<2）也不给包含类加权。
  if (tail == repo && repo.isNotEmpty) boost += 0.25;
  if (owner.length >= 2 &&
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
  return math.min(boost, 0.35);
}

double adjustedConfidence(InstalledApp app, MatchCandidate c) =>
    math.min(1.0, c.confidence + localBoost(app, c));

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

/// 判定：加权分 ≥0.65 且领先第二名 ≥0.08（或无第二名/分 ≥0.85）自动；
/// 或原始 ≥0.55 且领先第二名 ≥0.25 自动；≥0.65 但与第二名咬太紧
/// 转待确认不误关联；加权分 ≥0.40 待确认；其余未识别。
String verdictFor(InstalledApp app, List<MatchCandidate> ranked) {
  if (ranked.isEmpty) return 'none';
  final top = adjustedConfidence(app, ranked.first);
  final second = ranked.length > 1 ? adjustedConfidence(app, ranked[1]) : 0.0;
  if (top >= 0.65 &&
      (ranked.length < 2 || top - second >= 0.08 || top >= 0.85)) {
    return 'auto';
  }
  if (ranked.first.confidence >= 0.55 && top - second >= 0.25) return 'auto';
  if (top >= 0.40) return 'pending';
  return 'none';
}
