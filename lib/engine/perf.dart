// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 统一调度参数与滚动错峰工具（处理器分档已按用户定版
/// 全部删除）：并发/预加载/玻璃/解码用统一默认参数，
/// 不探测处理器、不分档、不封顶用户设置。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;

/// 全局滚动状态（GlassTierScope 写入）：预翻译/预取等后台
/// 任务滚动中暂停或降并发，把帧让给滚动；停稳后自动继续，
/// 功能不砍只是错峰。
final ValueNotifier<bool> appScrolling = ValueNotifier<bool>(false);

/// 等滚动停稳（带上限防永久挂起：超时照常继续，不饿死任务）。
Future<void> waitScrollSettled({
  Duration maxWait = const Duration(seconds: 3),
  Duration settle = const Duration(milliseconds: 250),
}) async {
  if (!appScrolling.value) return;
  final deadline = DateTime.now().add(maxWait);
  while (appScrolling.value && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }
  if (settle > Duration.zero) await Future<void>.delayed(settle);
}

/// 统一默认调度参数（原中档口径，全机型一致）。
const unifiedTranslateConcurrency = 4;
const unifiedPretranslateChunk = 24;
const unifiedRecoPrefetchConcurrency = 2;
const unifiedRecoEnrichCap = 12;
const unifiedAvatarConcurrencyCap = 4;
const unifiedImageCacheCount = 220;
const unifiedImageCacheBytes = 36 << 20;
const unifiedDecodeDprCap = 2.0;
const unifiedListCacheExtent = 520.0;
const unifiedProbeConcurrency = 3;

/// 限并发执行（纯逻辑可测）：至多 [concurrency] 个同时跑，
/// 每个任务开始前可等滚动停稳（[waitScroll]），单个失败
/// 不拖垮整批（错误由任务内部处理口径不变，这里只调度）。
Future<void> runLimited(
  List<Future<void> Function()> tasks, {
  required int concurrency,
  bool waitScroll = false,
}) async {
  if (tasks.isEmpty) return;
  var next = 0;
  Future<void> worker() async {
    while (next < tasks.length) {
      final task = tasks[next++];
      if (waitScroll) await waitScrollSettled();
      await task();
    }
  }

  final workers = concurrency.clamp(1, tasks.length);
  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
}

/// 有界 LRU 写入（纯逻辑）：超上限淘汰最旧，防推荐理由/
/// 截图等会话缓存无界增长。
void putBounded<K, V>(Map<K, V> map, K key, V value, int cap) {
  map.remove(key);
  map[key] = value;
  while (map.length > cap) {
    map.remove(map.keys.first);
  }
}
