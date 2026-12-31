// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 刷项目数据源纯逻辑：过滤与失败分类，可单测。
/// 根因记录：旧实现用空关键词 search('', 0)，后端空查询与
/// GitHub 空 q 均无有效结果/报错，页面笼统报「加载失败」。
/// 正确数据源与发现页一致：category('trending') 为主，
/// 空结果再 sortedSearch 补量，发现缓存作种子兜底。
library;

import 'api.dart';
import 'models.dart';

/// 仅安卓 APK 过滤：已知有包或未知保留，已知无包隐藏。
/// 过滤后为空不等于加载失败，调用方显示空态。
List<Repo> filterSwipeItems(List<Repo> items, {required bool onlyAndroidApk}) {
  // 去重保序（大小写不敏感）：种子来自多分类发现缓存，
  // 同一项目跨分类重复出现不刷两遍。
  final seen = <String>{};
  return [
    for (final e in items)
      if (seen.add(e.fullName.toLowerCase()) &&
          (!onlyAndroidApk || e.hasAndroidInstaller || e.installerUnknown))
        e,
  ];
}

/// 已看门槛（小改进 93）：误开刷项目立刻退出/误滑翻过
/// 不记已看，否则没看过的软件被沉底再也刷不到。停留
/// 达到有效曝光口径（800ms，与 impression 同门槛）才
/// 记已看；不足只算路过，下次仍可刷到。
const seenDwellThresholdMs = 800;

bool shouldMarkSeen(int dwellMs) => dwellMs >= seenDwellThresholdMs;

/// 未看优先（用户反馈：刷很久每次打开还是重复那批）：
/// 排序结果内未看过的排前面、已看过的沉后面，各自保序。
/// 根因是刷项目此前不记曝光、已看名单从不写入，数据源
/// 又恒定热门第一页，每次打开必然同批同序。
List<Repo> orderSwipeFreshFirst(List<Repo> ranked, Set<String> seenKeys) {
  final fresh = <Repo>[];
  final seen = <Repo>[];
  for (final r in ranked) {
    (seenKeys.contains(r.fullName.toLowerCase()) ? seen : fresh).add(r);
  }
  return [...fresh, ...seen];
}

/// 已看名单追加：小写去重、最近的在末尾、上限封顶
/// （超限丢最旧的，久远的允许再推荐，不无限膨胀）。
List<String> appendRecommendSeen(
  List<String> seen,
  String fullName, {
  int cap = 500,
}) {
  final key = fullName.toLowerCase();
  if (!key.contains('/')) return seen;
  final next = [
    for (final e in seen)
      if (e.toLowerCase() != key) e.toLowerCase(),
    key,
  ];
  return next.length > cap ? next.sublist(next.length - cap) : next;
}

/// 补量搜索偏移轮换：看得越多池子越深，不恒定第一页；
/// 封顶 300 防翻到无人维护的长尾。
int swipeSearchOffset(int seenCount) => (seenCount ~/ 30 * 30).clamp(0, 300);

/// 补量排序轮换：星标/更新/最新发布轮着补，池子不单调。
String swipeSearchSort(int seenCount) =>
    const ['stars', 'updated', 'recent'][(seenCount ~/ 30) % 3];

/// 失败真实分类（中英），不笼统报「加载失败」。
({String zh, String en}) classifySwipeError(Object error) {
  if (error is ApiException) {
    if (error.cancelled) {
      return (zh: '加载已取消，点重试重新加载。', en: 'Loading was cancelled. Tap retry.');
    }
    // 只有真限流说限流并带恢复时刻（小改进 104/6）；
    // 权限型 403 落到下方 message（已是权限人话）。
    if (error.rateLimited) {
      final recovery = rateLimitRecoveryHint(error.rateLimitResetAt);
      return (
        zh: '请求太频繁被限流了$recovery，稍等一会儿再试；登录 GitHub 可提高额度。',
        en: 'Rate limited$recovery. Wait a bit and retry; signing in raises the limit.',
      );
    }
    if (error.connectionFailure || error.statusCode == 0) {
      return (
        zh: '连不上服务器，请检查网络后重试，或开启镜像加速。',
        en: 'Cannot reach the server. Check your connection or enable a mirror.',
      );
    }
    if (error.statusCode >= 500) {
      return (
        zh: '服务器暂时出错（${error.statusCode}），稍后再试。',
        en: 'Server error (${error.statusCode}). Try again later.',
      );
    }
    if (error.message.isNotEmpty) {
      return (zh: error.message, en: error.message);
    }
  }
  final s = '$error';
  if (s.contains('Timeout') || s.contains('timed out')) {
    return (
      zh: '请求超时，网络可能较慢。稍后再试，或开启镜像加速。',
      en: 'Request timed out. Retry later, or enable a mirror.',
    );
  }
  return (
    zh: '刷项目数据加载出错，点重试；持续失败请检查网络与镜像设置。',
    en: 'Failed to load projects. Retry, or check network and mirror settings.',
  );
}

/// 刷项目续载空页处置（审查 BUG-007）：空页不能直接跳过
/// 偏移——真到末尾才停，异常空页保留偏移下次重试。
enum SwipePageOutcome { advance, exhausted, retry }

SwipePageOutcome swipePageOutcome({
  required int offset,
  required int total,
  required int rawCount,
  required int freshCount,
}) {
  if (freshCount > 0) return SwipePageOutcome.advance;
  if (rawCount == 0) {
    // 总量已知且偏移已越过总量：真末尾；否则异常空页保留重试。
    if (total > 0 && offset >= total) return SwipePageOutcome.exhausted;
    return SwipePageOutcome.retry;
  }
  // 有原始条目但全被去重/过滤：本页已消费，推进；越过总量即末尾。
  if (total > 0 && offset + rawCount >= total) {
    return SwipePageOutcome.exhausted;
  }
  return SwipePageOutcome.advance;
}
