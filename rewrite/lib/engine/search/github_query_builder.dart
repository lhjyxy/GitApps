/// GitApps GitHub 搜索查询拼装 + 匿名限流原语。
///
/// 限流事实：匿名 Search API 10 次/分钟、Core API 60 次/小时
/// （按 IP）；登录态搜索 30 次/分钟。Windows 版登录/匿名两档
/// 均用（本地预算留余量见 search_logic 的 searchBudgetPerMinute）。
/// qualifier 拼装习惯借鉴 cli/cli（MIT）的 `gh search repos` 用法；
/// Dart 侧 HTTP 封装可参考 SpinlockLabs/github.dart（MIT，落码前复核），
/// 本文件与 HTTP 层解耦，只产出参数与限流原语。
///
/// 纯 Dart（dart:async / dart:math），无第三方依赖。

library;

import 'dart:async';
import 'dart:math' as math;

import 'search_filters.dart';

/// 一次 GitHub 仓库搜索的完整参数。
class GitHubSearchRequest {
  /// `q` 参数原文（未 URL 编码）。
  final String q;

  /// `sort` 参数：stars/forks/help-wanted-issues/updated；bestMatch 为 null。
  final String? sort;
  final String order; // desc / asc
  final int perPage; // 1..100
  final int page; // >=1；GitHub 搜索结果上限 1000 条

  const GitHubSearchRequest({
    required this.q,
    this.sort,
    this.order = 'desc',
    this.perPage = 30,
    this.page = 1,
  });

  /// 缓存键：同 q/sort/order/perPage/page 视为同一请求。
  String get cacheKey => '$q|${sort ?? ''}|$order|$perPage|$page';

  Map<String, String> toQueryParameters() => {
    'q': q,
    'sort': ?sort,
    'order': order,
    'per_page': '$perPage',
    'page': '$page',
  };

  Uri toUri() =>
      Uri.https('api.github.com', '/search/repositories', toQueryParameters());
}

/// qualifier 拼装器：关键词 + [SearchFilters] → `q` 字符串。
/// 全表见 README §7.1。
class GitHubQueryBuilder {
  const GitHubQueryBuilder();

  /// 转义裸关键词：去掉会破坏 qualifier 语法的字符，含空格加引号成短语。
  static String escapeTerm(String term) {
    var t = term.trim().replaceAll('"', ' ').replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty) return '';
    if (t.contains(' ')) return '"$t"';
    return t;
  }

  static String _quoteIfNeeded(String value) {
    final v = value.trim();
    if (v.contains(' ') || v.contains('+') || v.contains('#')) {
      return '"${v.replaceAll('"', '')}"';
    }
    return v;
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String _range(String qualifier, int? min, int? max) {
    if (min != null && max != null) return '$qualifier:$min..$max';
    if (min != null) return '$qualifier:>=$min';
    if (max != null) return '$qualifier:<=$max';
    return '';
  }

  static String _dateRange(
    String qualifier,
    DateTime? after,
    DateTime? before,
  ) {
    if (after != null && before != null) {
      return '$qualifier:${_date(after)}..${_date(before)}';
    }
    if (after != null) return '$qualifier:>${_date(after)}';
    if (before != null) return '$qualifier:<${_date(before)}';
    return '';
  }

  /// 拼 `q`：
  /// - [terms] 原词，空格连接（AND 语义，GitHub 默认）。
  /// - [expansionTerms] 翻译扩展词（开关开时才有）：与原词组成
  ///   `(原词 OR 扩展1 OR "扩展短语")` 分组，见 README §7.3 示例。
  /// - [filters] 翻成 qualifier 追加。
  String buildQuery({
    required List<String> terms,
    List<String> expansionTerms = const [],
    SearchFilters? filters,
    String? exactRepo, // owner/name 直达，拼 repo:
  }) {
    final parts = <String>[];
    final cleanTerms = terms.map(escapeTerm).where((t) => t.isNotEmpty);
    final cleanExpansions = expansionTerms
        .map(escapeTerm)
        .where((t) => t.isNotEmpty)
        .toList();

    if (exactRepo != null && exactRepo.contains('/')) {
      parts.add('repo:${exactRepo.trim()}');
    } else if (cleanExpansions.isNotEmpty && cleanTerms.isNotEmpty) {
      final group = [...cleanTerms, ...cleanExpansions].join(' OR ');
      parts.add('($group)');
    } else {
      parts.addAll(cleanTerms);
      if (cleanTerms.isEmpty) parts.addAll(cleanExpansions);
    }

    final f = filters;
    if (f != null) {
      if (f.inFields.isNotEmpty) {
        final fields = f.inFields.map((e) => e.name).join(',');
        parts.add('in:$fields');
      }
      if (f.owner != null && f.owner!.trim().isNotEmpty) {
        final key = f.ownerType == OwnerType.org ? 'org' : 'user';
        parts.add('$key:${f.owner!.trim()}');
      }
      if (f.language != null && f.language!.trim().isNotEmpty) {
        parts.add('language:${_quoteIfNeeded(f.language!)}');
      }
      for (final topic in f.topics) {
        final t = topic.trim().toLowerCase().replaceAll(' ', '-');
        if (t.isNotEmpty) parts.add('topic:$t');
      }
      if (f.license != null && f.license!.trim().isNotEmpty) {
        parts.add('license:${f.license!.trim().toLowerCase()}');
      }
      final stars = _range('stars', f.minStars, f.maxStars);
      if (stars.isNotEmpty) parts.add(stars);
      final forks = _range('forks', f.minForks, null);
      if (forks.isNotEmpty) parts.add(forks);
      if (f.maxSizeKb != null) parts.add('size:<${f.maxSizeKb}');
      final created = _dateRange('created', f.createdAfter, f.createdBefore);
      if (created.isNotEmpty) parts.add(created);
      final pushed = _dateRange('pushed', f.pushedAfter, f.pushedBefore);
      if (pushed.isNotEmpty) parts.add(pushed);
      if (f.archived != null) parts.add('archived:${f.archived}');
      switch (f.fork) {
        case ForkFilter.only:
          parts.add('fork:only');
        case ForkFilter.exclude:
          parts.add('fork:false');
        case ForkFilter.any:
          break;
      }
    }
    return parts.join(' ');
  }

  GitHubSearchRequest build({
    required List<String> terms,
    List<String> expansionTerms = const [],
    SearchFilters? filters,
    String? exactRepo,
    int perPage = 30,
    int page = 1,
  }) {
    final f = filters ?? SearchFilters.none;
    final sort = switch (f.sort) {
      RemoteSearchSort.bestMatch => null,
      RemoteSearchSort.stars => 'stars',
      RemoteSearchSort.forks => 'forks',
      RemoteSearchSort.updated => 'updated',
    };
    return GitHubSearchRequest(
      q: buildQuery(
        terms: terms,
        expansionTerms: expansionTerms,
        filters: f,
        exactRepo: exactRepo,
      ),
      sort: sort,
      order: f.descending ? 'desc' : 'asc',
      perPage: perPage.clamp(1, 100),
      page: math.max(1, page),
    );
  }
}

/// 令牌桶限流器。匿名默认：搜索桶 10 容量、6s 回填 1（=10/min）；
/// 核心桶 60 容量、60s 回填 1（=60/h）。用 [syncFromHeaders] 以
/// GitHub 回读的 `X-RateLimit-Remaining/Reset` 校准。
class TokenBucket {
  final int capacity;
  final Duration refillInterval; // 每回填 1 个令牌的间隔
  double _tokens;
  DateTime _lastRefill;

  TokenBucket({
    required this.capacity,
    required this.refillInterval,
    DateTime? now,
  }) : _tokens = capacity.toDouble(),
       _lastRefill = now ?? DateTime.now();

  /// 匿名搜索桶：10/min。
  factory TokenBucket.anonymousSearch() =>
      TokenBucket(capacity: 10, refillInterval: const Duration(seconds: 6));

  /// 匿名核心桶：60/h。
  factory TokenBucket.anonymousCore() =>
      TokenBucket(capacity: 60, refillInterval: const Duration(seconds: 60));

  /// 登录态搜索桶：30/min（本地预算实际按 24/min 留余量）。
  factory TokenBucket.authenticatedSearch() =>
      TokenBucket(capacity: 30, refillInterval: const Duration(seconds: 2));

  void _refill(DateTime now) {
    final elapsedMs = now.difference(_lastRefill).inMilliseconds;
    if (elapsedMs <= 0) return;
    final gained = elapsedMs / refillInterval.inMilliseconds;
    _tokens = math.min(capacity.toDouble(), _tokens + gained);
    _lastRefill = now;
  }

  int get available {
    _refill(DateTime.now());
    return _tokens.floor();
  }

  /// 尝试取 1 个令牌；成功返回 true。桶空返回 false，调用方不得发请求。
  bool tryAcquire() {
    _refill(DateTime.now());
    if (_tokens >= 1) {
      _tokens -= 1;
      return true;
    }
    return false;
  }

  /// 距下个令牌可用的等待时长（UI 倒计时用）；已有令牌为零。
  Duration get waitTime {
    _refill(DateTime.now());
    if (_tokens >= 1) return Duration.zero;
    final missing = 1 - _tokens;
    return Duration(
      milliseconds: (missing * refillInterval.inMilliseconds).ceil(),
    );
  }

  /// 用响应头校准：remaining 为服务端剩余，reset 为额度重置时刻。
  /// 取本地与服务端较小者，宁可保守不多发。
  void syncFromHeaders({int? remaining, DateTime? reset}) {
    _refill(DateTime.now());
    if (remaining != null) {
      _tokens = math.min(_tokens, remaining.toDouble());
    }
    if (reset != null && _tokens < 1) {
      // 把回填锚点推到 reset 前一个间隔，使 waitTime 约等于到 reset 的时长。
      final anchor = reset.subtract(refillInterval);
      if (anchor.isAfter(_lastRefill)) _lastRefill = anchor;
    }
  }
}

/// GitHub 限流响应头解析结果。
class RateLimitInfo {
  final int? limit;
  final int? remaining;
  final DateTime? reset;
  final Duration? retryAfter; // 403/429 的 Retry-After

  const RateLimitInfo({
    this.limit,
    this.remaining,
    this.reset,
    this.retryAfter,
  });

  bool get exhausted => remaining != null && remaining! <= 0;

  factory RateLimitInfo.fromHeaders(Map<String, String> headers) {
    String? h(String name) => headers[name] ?? headers[name.toLowerCase()];
    final resetSec = int.tryParse(h('x-ratelimit-reset') ?? '');
    final retrySec = int.tryParse(h('retry-after') ?? '');
    return RateLimitInfo(
      limit: int.tryParse(h('x-ratelimit-limit') ?? ''),
      remaining: int.tryParse(h('x-ratelimit-remaining') ?? ''),
      reset: resetSec == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(resetSec * 1000),
      retryAfter: retrySec == null ? null : Duration(seconds: retrySec),
    );
  }
}

/// 搜索取消异常：与远程失败区分，调用方不弹错、不记失败态。
class SearchCancelledException implements Exception {
  const SearchCancelledException();
  @override
  String toString() => 'Search cancelled';
}

/// 搜索取消令牌：新查询/页面离开时取消，贯穿到远程搜索与
/// 在线翻译扩展的底层请求（实现方监听 [onCancel] abort
/// HTTP 请求）；排队未执行的任务取消后不再发起请求。
class SearchCancelToken {
  bool _cancelled = false;
  final List<void Function()> _callbacks = [];
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List.of(_callbacks)) {
      try {
        cb();
      } catch (_) {}
    }
    _callbacks.clear();
  }

  void onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw const SearchCancelledException();
  }
}

/// 防抖器：输入停顿 [delay] 后才执行；新调用取消未执行的旧任务。
/// 被取代/取消的待执行任务调用其 onSuperseded 收尾（旧实现
/// 直接丢弃，等待它的 Future 永远挂起）。
class Debouncer {
  final Duration delay;
  Timer? _timer;
  int _generation = 0;
  void Function()? _pendingSuperseded;

  Debouncer({this.delay = const Duration(milliseconds: 400)});

  /// 排一次执行，返回本次 generation；回调里用 [isCurrent] 判
  /// 是否已被取代。本次任务在执行前被新调用取代或 [cancel]
  /// 时，[onSuperseded] 被调用一次，等待方据此完成 Future。
  int run(void Function() action, {void Function()? onSuperseded}) {
    _timer?.cancel();
    final superseded = _pendingSuperseded;
    _pendingSuperseded = onSuperseded;
    final gen = ++_generation;
    _timer = Timer(delay, () {
      if (gen != _generation) return;
      _pendingSuperseded = null;
      action();
    });
    superseded?.call();
    return gen;
  }

  bool isCurrent(int generation) => generation == _generation;

  void cancel() {
    _timer?.cancel();
    _generation++;
    final superseded = _pendingSuperseded;
    _pendingSuperseded = null;
    superseded?.call();
  }

  void dispose() => cancel();
}

/// 串行执行器：任务逐个执行，新查询 generation 使旧结果作废。
class SerialExecutor {
  Future<void> _tail = Future.value();
  int _generation = 0;

  int get generation => _generation;

  /// 递增 generation 并返回新值；旧 generation 的结果应被丢弃。
  int nextGeneration() => ++_generation;

  bool isCurrent(int generation) => generation == _generation;

  /// 串行排队执行 [task]；无论成败都放行下一个。
  Future<T> enqueue<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}

/// LRU + TTL 缓存（搜索响应缓存默认 50 条 / 5 分钟）。
/// 保存 ETag 供条件请求（304 不扣核心额度）。
class SearchCache<V> {
  final int capacity;
  final Duration ttl;
  final Map<String, _CacheEntry<V>> _entries = {}; // 插入序 = LRU 序

  SearchCache({this.capacity = 50, this.ttl = const Duration(minutes: 5)});

  V? get(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (DateTime.now().difference(entry.storedAt) > ttl) return null;
    _entries[key] = entry; // 命中刷新为最近使用
    return entry.value;
  }

  String? etagOf(String key) => _entries[key]?.etag;

  void put(String key, V value, {String? etag}) {
    _entries.remove(key);
    _entries[key] = _CacheEntry(value, DateTime.now(), etag);
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first); // 淘汰最久未用
    }
  }

  void clear() => _entries.clear();
  int get length => _entries.length;
}

class _CacheEntry<V> {
  final V value;
  final DateTime storedAt;
  final String? etag;
  const _CacheEntry(this.value, this.storedAt, this.etag);
}
