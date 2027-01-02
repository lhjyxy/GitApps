// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 并行下载队列调度纯逻辑（逐函数审阅见
/// REUSE-AUDIT-download.md）。
///
/// 从旧 state.dart 的 _pumpDownloadQueue/_downloadQueue
/// 与 downloader.dart:_segmented 的块队列中抽出纯调度
/// 决策：Future/Completer/HttpClient 执行留在执行层，
/// 这里只回答「谁可以开始、谁排队、失败后怎么办」。
library;

import 'dart:math' as math;

import 'download_logic.dart';

/// 任务级并行队列：同时下载上限 1~5（默认 3，旧定版），
/// 超限 FIFO 排队；同落盘文件名的任务串行（dest/.part
/// 不互踩），被同名堵住的任务跳过先跑后面可跑的，
/// 不让队头堵死并行槽位。去重键由调用方给
/// （旧口径 url|digest）。
class ParallelDownloadQueue {
  ParallelDownloadQueue({int maxConcurrent = 3})
    : _maxConcurrent = maxConcurrent.clamp(1, 5);

  int _maxConcurrent;
  final List<({String id, String fileName})> _queued = [];
  final Map<String, String> _active = {}; // id -> fileName

  int get maxConcurrent => _maxConcurrent;
  int get activeCount => _active.length;
  int get queuedCount => _queued.length;
  List<String> get activeIds => List.unmodifiable(_active.keys);
  List<String> get queuedIds => [for (final q in _queued) q.id];

  /// 排队位置（0 起），不在队列返回 -1。
  int queuedIndexOf(String id) => _queued.indexWhere((q) => q.id == id);

  bool contains(String id) => _active.containsKey(id) || queuedIndexOf(id) >= 0;

  /// 入队；同 id 已在下/已排队返回 false（不重复下同一
  /// 资产）。入队后调用方应调 [drainStartable] 取可开跑者。
  bool enqueue(String id, {required String fileName}) {
    if (contains(id)) return false;
    _queued.add((id: id, fileName: fileName));
    return true;
  }

  /// 取出当前可开跑的任务并标记为在下：槽位未满且
  /// 落盘文件名不与在下任务冲突者按 FIFO 依次开跑，
  /// 被同名堵住者留队、后面可跑者越过。
  List<String> drainStartable() {
    final started = <String>[];
    while (_active.length < _maxConcurrent) {
      final activeNames = _active.values.toSet();
      final idx = _queued.indexWhere((q) => !activeNames.contains(q.fileName));
      if (idx < 0) break;
      final task = _queued.removeAt(idx);
      _active[task.id] = task.fileName;
      started.add(task.id);
    }
    return started;
  }

  /// 任务结束（成功/失败/取消同口径）释放槽位；返回
  /// 是否确有该在下任务。结束后调用方调 [drainStartable]。
  bool finish(String id) => _active.remove(id) != null;

  /// 取消排队任务（在下任务的取消走执行层令牌）；
  /// 返回是否确有该排队任务被移除。
  bool cancelQueued(String id) {
    final idx = queuedIndexOf(id);
    if (idx < 0) return false;
    _queued.removeAt(idx);
    return true;
  }

  /// 取消全部排队任务，返回被取消的 id 列表（调用方
  /// 据此以取消错误结束各自等待者）。
  List<String> cancelAllQueued() {
    final ids = queuedIds;
    _queued.clear();
    return ids;
  }

  /// 调整并行上限（钳制 1~5）；调大后调用方调
  /// [drainStartable] 补员，调小不打断已在下任务。
  void setMaxConcurrent(int value) {
    _maxConcurrent = value.clamp(1, 5);
  }
}

/// 安装串行门（旧 _serializedInstall 的纯调度核）：
/// 验签/风险弹窗/拉起安装器逐个进行，下载本身不进门。
/// 同一时刻至多一个持有者，其余 FIFO 等待。
class SerialInstallGate {
  String? _holder;
  final List<String> _waiting = [];

  String? get holder => _holder;
  int get waitingCount => _waiting.length;

  /// 申请进入：无人持有且无人排队时直接获得（返回
  /// true）；否则入队等待返回 false。重复申请不重复入队。
  bool acquire(String id) {
    if (_holder == id) return true;
    if (_holder == null && _waiting.isEmpty) {
      _holder = id;
      return true;
    }
    if (!_waiting.contains(id)) _waiting.add(id);
    return false;
  }

  /// 释放并把门交给队首等待者，返回新持有者 id
  /// （无人等待返回 null）。非持有者释放无效返回当前持有者。
  String? release(String id) {
    if (_holder != id) return _holder;
    _holder = _waiting.isEmpty ? null : _waiting.removeAt(0);
    return _holder;
  }

  /// 取消等待（任务在排队等安装时被取消）；持有者
  /// 不受影响。返回是否确有等待被移除。
  bool cancelWaiting(String id) => _waiting.remove(id);
}

/// 分片工作队列（旧 _segmented 块队列的纯调度核）：
/// 已下满的块（续传）不入队；连接谁先下完谁领下一块；
/// 瞬时失败回队尾，同一块失败 3 轮或零进展连续失败
/// 超预算判整线失败换线；队列空但有块在飞时可切尾
/// 帮工（work stealing）。
class ChunkWorkQueue {
  ChunkWorkQueue(
    List<({int start, int end})> segments, {
    List<int> received = const [],
    required this.workers,
    this._initialDownloaded = 0,
  }) : _segments = List.of(segments),
       _received = [
         for (var i = 0; i < segments.length; i++)
           i < received.length ? received[i] : 0,
       ] {
    for (var i = 0; i < _segments.length; i++) {
      if (_received[i] < _chunkSize(i)) _queue.add(i);
    }
  }

  final int workers;
  final int _initialDownloaded;
  final List<({int start, int end})> _segments;
  final List<int> _received;
  final Map<int, int> _caps = {}; // 切尾后原块封顶（不含）
  final List<int> _queue = [];
  int _queueHead = 0;
  final Set<int> _inFlight = {};
  final Map<int, int> _failureRounds = {};
  int _consecutiveFailures = 0;
  bool _failed = false;

  int _chunkSize(int i) => _effectiveEnd(i) - _segments[i].start + 1;
  int _effectiveEnd(int i) => (_caps[i] ?? (_segments[i].end + 1)) - 1;

  int get chunkCount => _segments.length;
  int get inFlightCount => _inFlight.length;
  int get queuedCount => _queue.length - _queueHead;
  int get remainingChunks => queuedCount + inFlightCount;
  bool get isFailed => _failed;

  /// 全部块下满且无在飞（合并前防御：worker 全退出却
  /// 剩块未下时此为 false，绝不合并残缺分片冒充完成）。
  bool get isComplete =>
      !_failed && remainingChunks == 0 && _queueHead >= _queue.length;

  int receivedOf(int chunk) => _received[chunk];
  ({int start, int end}) segmentOf(int chunk) =>
      (start: _segments[chunk].start, end: _effectiveEnd(chunk));

  /// 领下一块；队列空返回 null（调用方转切尾/待命）。
  int? claim() {
    if (_failed || _queueHead >= _queue.length) return null;
    final i = _queue[_queueHead++];
    _inFlight.add(i);
    return i;
  }

  /// 记录某块已下字节（只增不减，续传基线口径）。
  void recordReceived(int chunk, int bytes) {
    if (bytes > _received[chunk]) _received[chunk] = bytes;
  }

  /// 块下完。
  void complete(int chunk) {
    _inFlight.remove(chunk);
    _received[chunk] = _chunkSize(chunk);
    _consecutiveFailures = 0;
  }

  /// 块失败判定：fatal（确定性/取消/整线判死）立即整线
  /// 失败；瞬时失败回队尾，同一块满 3 轮整线失败；
  /// 整线零进展且连续失败超过 max(8, workers×2) 整线
  /// 失败换线（防几百块轮流回队尾拖死换线）。
  /// 返回 true 表示整线失败，调用方放弃本线路。
  bool fail(int chunk, {required bool fatal, required int downloadedBytes}) {
    _inFlight.remove(chunk);
    if (fatal) {
      _failed = true;
      return true;
    }
    final rounds = (_failureRounds[chunk] ?? 0) + 1;
    _failureRounds[chunk] = rounds;
    if (rounds >= 3) {
      _failed = true;
      return true;
    }
    _consecutiveFailures++;
    if (downloadedBytes <= _initialDownloaded &&
        _consecutiveFailures > math.max(8, workers * 2)) {
      _failed = true;
      return true;
    }
    _queue.add(chunk);
    return false;
  }

  /// 切尾帮工候选：队列空、有块在飞时，剩余最大且可切
  /// 的在飞块；返回 (原块, 切分点)，无可切返回 null。
  ({int from, int split})? stealCandidate() {
    if (_failed || queuedCount > 0) return null;
    int? bestFrom;
    int? bestSplit;
    var bestRemaining = 0;
    for (final id in _inFlight) {
      final remaining = _chunkSize(id) - _received[id];
      if (remaining <= bestRemaining) continue;
      final split = tailSplitPoint(
        chunkStart: _segments[id].start,
        chunkEnd: _effectiveEnd(id),
        chunkReceived: _received[id],
      );
      if (split == null) continue;
      bestFrom = id;
      bestSplit = split;
      bestRemaining = remaining;
    }
    if (bestFrom == null) return null;
    return (from: bestFrom, split: bestSplit!);
  }

  /// 执行切尾：原块封顶到切分点（先封顶防原线程越界
  /// 与帮工块重叠），新块 [split, 原有效尾] 入队，
  /// 返回新块下标。切分点非法返回 null 不动状态。
  int? applySteal({required int from, required int split}) {
    if (!_inFlight.contains(from)) return null;
    final end = _effectiveEnd(from);
    if (split <= _segments[from].start + _received[from] || split > end) {
      return null;
    }
    _caps[from] = split;
    _segments.add((start: split, end: end));
    _received.add(0);
    final newChunk = _segments.length - 1;
    _queue.add(newChunk);
    return newChunk;
  }
}

/// 连接并发自适应（旧 _segmented 限流降并发的纯核）：
/// 撞限流/连接重置时上限减半（1 秒内只减一次，防同批
/// 失败一口气砍到 1）；每成功 2 块抬高一条直到目标。
class WorkerConcurrency {
  WorkerConcurrency({required int target})
    : _target = target.clamp(1, DownloadTuning.maxConnections),
      _limit = target.clamp(1, DownloadTuning.maxConnections);

  final int _target;
  int _limit;
  int _successes = 0;
  int _lastReduceAtMs = -1000000;

  int get limit => _limit;
  int get target => _target;

  /// 限流/重置信号：减半当前上限（下限 1），1 秒内
  /// 重复信号忽略。返回是否真的降了。
  bool onThrottleSignal({required int nowMs, required int activeWorkers}) {
    if (nowMs - _lastReduceAtMs < 1000) return false;
    _lastReduceAtMs = nowMs;
    final reduced = math.max(1, math.min(_limit, activeWorkers) ~/ 2);
    if (reduced >= _limit) return false;
    _limit = reduced;
    return true;
  }

  /// 块成功：每 2 块恢复一条并发直到目标。返回上限
  /// 是否抬高（调用方据此补员）。
  bool onChunkSuccess() {
    _successes++;
    if (_successes % 2 == 0 && _limit < _target) {
      _limit++;
      return true;
    }
    return false;
  }
}
