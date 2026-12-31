// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// P1 GitHub 公开只读请求：星标者/关注者/贡献者、Issues、评论、
/// 安全公告、许可证、语言占比、README。
///
/// 兼容纪律（老功能在新界面必须能用）：全部走 Api 现有加速链
/// [Api.githubGetText]（声明 api 用途即现有竞速，用户镜像顺序/
/// 禁用名单/关镜像真直连自动生效），禁止裸连 api.github.com、
/// 禁止自写镜像改写。大 README 的 raw 正文走现有
/// [Accelerator.rawUrl] 改写 + [httpGetTextCapped] 通道，
/// 加速线路失败回退原地址一次。匿名不带 Token（登录流量只走
/// github_auth），不抢写操作配额。
///
/// 缓存：10 分钟内存缓存（key 含完整 path，含分页/筛选），
/// 上限 200 条 LRU 淘汰。**校验成功后才入缓存**：响应先解析
/// 校验（列表须为数组、对象须为对象且带已知字段），格式/
/// 语义失败抛错且不缓存，下次进页真重试，不粘住坏体；
/// 空体（204）按空状态返回且不缓存；失败（含 404）不缓存。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'accelerator.dart';
import 'api.dart';
import 'github_models.dart';
import 'l10n.dart';
import 'models.dart';

/// 一页列表结果：[items] 为过滤/解析后的条目，[rawCount] 为
/// 服务端原始页条数（过滤 PR、跳过畸形元素之前），[hasMore]
/// 以原始页是否满页（rawCount == perPage）判断。Issues 整页
/// 全是 PR 时 items 为空但 hasMore 为真，UI 据此续页，
/// 不误判「没有 Issue」。
class GhPage<T> {
  const GhPage({
    required this.items,
    required this.rawCount,
    required this.hasMore,
  });

  const GhPage.empty() : items = const [], rawCount = 0, hasMore = false;

  final List<T> items;
  final int rawCount;
  final bool hasMore;
}

/// 网站数据兜底解析（API 限流时）：仓库页语言占比
/// aria-label「Dart 96.5%」形态。只解析公开页面真实
/// 百分比，不造字节数（bytes=0，UI 只显百分比）。
List<LanguageStat> parseWebLanguages(String html) {
  final found = <String, double>{};
  for (final m in RegExp(
    r'aria-label="([A-Za-z][A-Za-z0-9+#. -]*?) ([0-9]+(?:\.[0-9]+)?)%"',
  ).allMatches(html)) {
    final name = m.group(1)!.trim();
    final pct = double.tryParse(m.group(2)!) ?? 0;
    if (name.isEmpty || pct <= 0 || pct > 100) continue;
    if (name.toLowerCase().contains('star')) continue;
    found[name] = pct;
  }
  final entries = found.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final sum = entries.fold(0.0, (a, e) => a + e.value);
  if (entries.isEmpty || sum > 101) return const [];
  return [
    for (final e in entries)
      LanguageStat(name: e.key, bytes: 0, percent: e.value),
  ];
}

/// 网站数据兜底解析：stargazers 页头像 alt「@用户名」。
List<GhUser> parseWebStargazers(String html) {
  final seen = <String>{};
  final users = <GhUser>[];
  for (final m in RegExp(
    r'alt="@([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)"',
  ).allMatches(html)) {
    final login = m.group(1)!;
    if (!seen.add(login.toLowerCase())) continue;
    users.add(
      GhUser(
        login: login,
        avatarUrl: 'https://github.com/$login.png',
        htmlUrl: 'https://github.com/$login',
      ),
    );
  }
  return users;
}

/// 网站数据兜底解析：graphs/commit-activity 网站 JSON
/// （与官方 stats 同形 [{total,week,days}]）。
List<int> parseWebCommitActivity(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! List) return const [];
    final totals = [
      for (final e in decoded)
        if (e is Map) (safeInt(e['total']) < 0 ? 0 : safeInt(e['total'])),
    ];
    return totals.any((e) => e > 0) ? totals : const [];
  } catch (_) {
    return const [];
  }
}

/// stargazers/history 一页解析（218）：[{week,total,days}]，
/// week 为周起始 Unix 秒、total 为该周新增星标。返回按
/// week 升序、负数钳 0；非数组抛 FormatException 由
/// 调用方按格式错误处理，不假装空数据。
List<({int week, int total})> parseStarHistoryRows(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! List) throw const FormatException('not a list');
  final rows = <({int week, int total})>[
    for (final e in decoded)
      if (safeMap(e) != null)
        (
          week: safeInt(safeMap(e)!['week']),
          total: safeInt(safeMap(e)!['total']) < 0
              ? 0
              : safeInt(safeMap(e)!['total']),
        ),
  ]..sort((a, b) => a.week.compareTo(b.week));
  return rows;
}

/// 两页星标历史合并（218）：按 week 去重（页边界重叠
/// 不重复计数），升序返回连续序列。
List<({int week, int total})> mergeStarHistoryPages(
  List<({int week, int total})> a,
  List<({int week, int total})> b,
) {
  final byWeek = <int, int>{};
  for (final r in [...b, ...a]) {
    byWeek[r.week] = r.total;
  }
  final weeks = byWeek.keys.toList()..sort();
  return [for (final w in weeks) (week: w, total: byWeek[w]!)];
}

/// 网页 releases 解析每版下载量（资产 download 计数文本）。
List<({String tag, int downloads})> parseWebReleaseDownloads(String html) {
  final tags = RegExp(r'/releases/tag/([^"/]+)')
      .allMatches(html)
      .map((m) => Uri.decodeComponent(m.group(1)!))
      .toSet()
      .toList();
  final counts = RegExp(r'([\d,]+)\s*(?:downloads|下载)')
      .allMatches(html)
      .map((m) => int.tryParse(m.group(1)!.replaceAll(',', '')) ?? 0)
      .toList();
  if (tags.isEmpty) return const [];
  return [
    for (var i = 0; i < tags.length && i < 8; i++)
      (tag: tags[i], downloads: i < counts.length ? counts[i] : 0),
  ].reversed.toList();
}

/// 网页最新 release 公告解析（标题 tag + markdown 正文粗提）。
({String tag, String body})? parseWebReleaseNotes(String html) {
  final tag = RegExp(r'/releases/tag/([^"/]+)').firstMatch(html)?.group(1);
  final body =
      RegExp(r'<div[^>]*class="[^"]*markdown-body[^"]*"[^>]*>([\s\S]*?)</div>')
          .firstMatch(html)
          ?.group(1)
          ?.replaceAll(RegExp(r'<[^>]+>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
  if (tag == null || body == null || body.isEmpty) return null;
  return (tag: Uri.decodeComponent(tag), body: body);
}

class GithubRead {
  GithubRead._()
    : _fetch = Api.instance.githubGetText,
      _fetchRaw = _defaultFetchRaw,
      _fetchWeb = _defaultFetchWeb;

  /// 测试注入假取数（缓存/过滤/404 口径单测，不打网络）。
  /// [fetchRaw] 为大 README 的 download_url/raw 正文取数注入。
  @visibleForTesting
  GithubRead.withFetcher(
    this._fetch, {
    Future<String> Function(String url)? fetchRaw,
    Future<String> Function(String url)? fetchWeb,
  }) : _fetchRaw = fetchRaw ?? _defaultFetchRaw,
       _fetchWeb = fetchWeb ?? _defaultFetchWeb;

  static final GithubRead instance = GithubRead._();

  final Future<String> Function(String path) _fetch;
  final Future<String> Function(String url) _fetchRaw;
  final Future<String> Function(String url) _fetchWeb;

  /// 网站数据兜底取数：github.com 公开页面（匿名不带
  /// 令牌），全部加速档走整站镜像、失败回退直连一次。
  /// API 限流（匿名共享出口配额耗尽）时用网站数据，
  /// 已登录也不把令牌发给镜像。
  static Future<String> _defaultFetchWeb(String url) async {
    final accelerated = Accelerator.instance.webUrl(url);
    try {
      return await httpGetTextCapped(
        accelerated,
        timeout: const Duration(seconds: 25),
        maxBytes: 4 * 1024 * 1024,
      );
    } catch (_) {
      if (accelerated == url) rethrow;
      return httpGetTextCapped(
        url,
        timeout: const Duration(seconds: 25),
        maxBytes: 4 * 1024 * 1024,
      );
    }
  }

  String _webRepo(String owner, String repo) =>
      'https://github.com/${Uri.encodeComponent(owner)}/${Uri.encodeComponent(repo)}';

  /// 分页每页条数（与实施设计定版一致）。
  static const perPage = 30;

  static const _cacheTtl = Duration(minutes: 10);
  static const _cacheCap = 200;

  /// path -> (取回时刻, 响应原文)。插入序即 LRU 序：
  /// 命中时 remove+重插移到队尾，超上限淘汰队首。
  final Map<String, ({DateTime at, String text, Duration ttl})> _cache = {};

  @visibleForTesting
  void clearCacheForTest() => _cache.clear();

  /// raw 正文默认通道：现有 Accelerator.rawUrl 改写（加速
  /// 开关/镜像禁用自动生效）+ httpGetTextCapped（真截止+
  /// body 上限），加速线路失败回退原地址一次，与 Markdown
  /// 图片同一口径，不裸连新通道。
  static Future<String> _defaultFetchRaw(String url) async {
    final accelerated = Accelerator.instance.rawUrl(url);
    try {
      return await httpGetTextCapped(
        accelerated,
        timeout: const Duration(seconds: 25),
      );
    } catch (_) {
      if (accelerated == url) rethrow;
      return httpGetTextCapped(url, timeout: const Duration(seconds: 25));
    }
  }

  void _storeCache(String key, String text, [Duration ttl = _cacheTtl]) {
    _cache[key] = (at: DateTime.now(), text: text, ttl: ttl);
    while (_cache.length > _cacheCap) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// 取数 + 解析校验一体：[parse] 校验成功才把原文入缓存；
  /// 解析抛错（格式/语义失败）不缓存，下次真重试。空体
  /// （204）交给 [parse] 按空状态返回，且不缓存坏体/空体。
  /// 缓存命中也要过一遍 [parse]，万一缓存里是坏体则逐出
  /// 并真重取一次，不粘住。
  Future<T> _getParsed<T>(
    String path,
    T Function(String text) parse, {
    Duration ttl = _cacheTtl,
  }) async {
    final hit = _cache.remove(path);
    if (hit != null && DateTime.now().difference(hit.at) < hit.ttl) {
      try {
        final result = parse(hit.text);
        _cache[path] = hit; // 命中移到队尾（LRU）
        return result;
      } catch (_) {
        // 缓存坏体逐出，落到下面真重取，不把错误粘住。
      }
    }
    // 失败直接抛、绝不入缓存：下次进页真重试。
    final text = await _fetch(path);
    if (text.trim().isEmpty) {
      // 204 空体：空状态，不缓存（下次仍真取，不粘空结果）。
      return parse(text);
    }
    final result = parse(text); // 校验失败抛错且不入缓存
    _storeCache(path, text, ttl);
    return result;
  }

  static String _repo(String owner, String repo) =>
      'repos/${Uri.encodeComponent(owner)}/${Uri.encodeComponent(repo)}';

  static int _page(int page) => page < 1 ? 1 : page;

  static ApiException _formatError() => ApiException(
    tr('服务器返回的数据格式异常', 'The data format returned by the server is abnormal'),
  );

  Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      throw _formatError();
    }
  }

  /// 列表响应解析：空体按空页；非数组（错误对象/畸形体）
  /// 抛格式错误，不假装空列表。数组内畸形元素跳过，但
  /// rawCount 按原始数组长度计，满页判断不受过滤影响。
  ({List<Map<String, dynamic>> maps, int rawCount}) _listOf(String text) {
    if (text.trim().isEmpty) return (maps: const [], rawCount: 0);
    final decoded = _decode(text);
    if (decoded is! List) throw _formatError();
    return (
      maps: [for (final e in decoded) ?safeMap(e)],
      rawCount: decoded.length,
    );
  }

  /// 对象响应解析：空体返回 null（204 空状态）；非对象
  /// （数组/标量/畸形体）抛格式错误，不假装无数据。
  Map<String, dynamic>? _mapOf(String text) {
    if (text.trim().isEmpty) return null;
    final map = safeMap(_decode(text));
    if (map == null) throw _formatError();
    return map;
  }

  GhPage<T> _pageOf<T>(
    ({List<Map<String, dynamic>> maps, int rawCount}) raw,
    T Function(Map<String, dynamic>) convert,
  ) {
    return GhPage<T>(
      items: [for (final m in raw.maps) convert(m)],
      rawCount: raw.rawCount,
      hasMore: raw.rawCount == perPage,
    );
  }

  Future<GhPage<GhUser>> _users(
    String owner,
    String repo,
    String kind,
    int page,
  ) {
    return _getParsed(
      '${_repo(owner, repo)}/$kind?per_page=$perPage&page=${_page(page)}',
      (text) => _pageOf(_listOf(text), GhUser.fromJson),
    );
  }

  /// 近一年每周提交数（官方 stats/commit_activity，
  /// 52 周真实数据）。官方计算中回 202 空体：返回空
  /// 列表且不缓存，下次再取；全零也按无数据返回空，
  /// UI 不画假曲线。
  Future<List<int>> commitActivity(String owner, String repo) async {
    // 两路并行竞速（优化：旧串行重试 3 次+延时，慢网
    // 整组曲线等到超时判暂无数据）：commit_activity 与
    // participation 同时取，先到非空者胜；都空/失败才
    // 延时重试一轮。空/全零抛错不入缓存。
    Future<List<int>> activity() =>
        _getParsed('${_repo(owner, repo)}/stats/commit_activity', (text) {
          if (text.trim().isEmpty) throw _formatError();
          final raw = _listOf(text);
          final totals = [
            for (final m in raw.maps)
              safeInt(m['total']) < 0 ? 0 : safeInt(m['total']),
          ];
          if (!totals.any((e) => e > 0)) throw _formatError();
          return totals;
        }, ttl: const Duration(hours: 12));
    Future<List<int>> participation() =>
        _getParsed('${_repo(owner, repo)}/stats/participation', (text) {
          final map = _mapOf(text);
          final all = map?['all'];
          if (all is! List) throw _formatError();
          final totals = [for (final e in all) safeInt(e) < 0 ? 0 : safeInt(e)];
          if (!totals.any((e) => e > 0)) throw _formatError();
          return totals;
        }, ttl: const Duration(hours: 12));
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        // 首个成功胜出：一路先报错不拖死另一路。
        final done = Completer<List<int>>();
        var errors = 0;
        for (final f in [activity(), participation()]) {
          f
              .then((v) {
                if (!done.isCompleted) done.complete(v);
              })
              .catchError((Object e) {
                if (++errors >= 2 && !done.isCompleted) {
                  done.completeError(e);
                }
              });
        }
        return await done.future.timeout(const Duration(seconds: 15));
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
    }
    // API 限流/计算中兜底：网站 graphs/commit-activity
    // JSON 解析出同一条提交曲线，不留暂无数据。
    try {
      final web = parseWebCommitActivity(
        await _fetchWeb('${_webRepo(owner, repo)}/graphs/commit-activity'),
      );
      if (web.isNotEmpty) return web;
    } catch (_) {}
    throw _formatError();
  }

  /// 每周新增星标（官方 stargazers/history 聚合，匿名
  /// 可用；名单接口已限管理员，不用名单拼曲线）。
  /// 窗口口径（218 已核官方文档）：每页最多 30 周、
  /// 最新在前，page 向过去翻。旧实现只取第 1 页（≤30
  /// 周）却标「近一年」且与 52 周提交曲线叠加求和，
  /// 窗口名实不符。现取两页拼到近 52 周与提交曲线
  /// 同窗；第二页失败/仓库不足一年时返回实际周数，
  /// UI 按实际周数标注不冒充一年。按 week 升序；
  /// 全零（近一年无新增）抛错不缓存，下次真重试。
  static const starHistoryWeeks = 52;

  Future<List<int>> starHistory(String owner, String repo) async {
    try {
      return await _starHistoryWindow(owner, repo);
    } catch (_) {
      // 网页端兜底：graphs 数据 JSON 同形解析，不留无数据。
      try {
        final web = parseWebCommitActivity(
          await _fetchWeb('${_webRepo(owner, repo)}/graphs/stargazers'),
        );
        if (web.isNotEmpty) return web;
      } catch (_) {}
      await Future<void>.delayed(const Duration(seconds: 2));
      return _starHistoryWindow(owner, repo);
    }
  }

  Future<List<int>> _starHistoryWindow(String owner, String repo) async {
    final first = await _starHistoryPage(owner, repo, 1);
    var rows = first;
    if (first.length >= 30) {
      try {
        final second = await _starHistoryPage(owner, repo, 2);
        rows = mergeStarHistoryPages(first, second);
      } catch (_) {
        // 第二页失败保留第一页真实 30 周，标签按实际周数。
      }
    }
    final totals = [for (final r in rows) r.total];
    if (!totals.any((e) => e > 0)) throw _formatError();
    return totals.length > starHistoryWeeks
        ? totals.sublist(totals.length - starHistoryWeeks)
        : totals;
  }

  Future<List<({int week, int total})>> _starHistoryPage(
    String owner,
    String repo,
    int page,
  ) {
    return _getParsed(
      '${_repo(owner, repo)}/stargazers/history?per_page=30&page=$page',
      (text) {
        if (text.trim().isEmpty) throw _formatError();
        return parseStarHistoryRows(text);
      },
      ttl: const Duration(hours: 12),
    );
  }

  /// 最近版本每版下载量（资产 download_count 累计，
  /// 无按天曲线，只画每版柱状）。旧→新序，最多 8 版。
  Future<List<({String tag, int downloads})>> releaseDownloads(
    String owner,
    String repo,
  ) async {
    try {
      return await _releaseDownloadsApi(owner, repo);
    } catch (_) {
      final web = parseWebReleaseDownloads(
        await _fetchWeb('${_webRepo(owner, repo)}/releases'),
      );
      if (web.isNotEmpty) return web;
      rethrow;
    }
  }

  Future<List<({String tag, int downloads})>> _releaseDownloadsApi(
    String owner,
    String repo,
  ) {
    return _getParsed('${_repo(owner, repo)}/releases?per_page=10&page=1', (
      text,
    ) {
      if (text.trim().isEmpty) return const [];
      final raw = _listOf(text);
      final rows = <({String tag, int downloads})>[];
      for (final m in raw.maps) {
        if (safeBool(m['draft'])) continue;
        var sum = 0;
        final assets = m['assets'];
        if (assets is List) {
          for (final a in assets) {
            final am = safeMap(a);
            if (am != null) sum += safeInt(am['download_count']);
          }
        }
        rows.add((tag: safeStr(m['tag_name']), downloads: sum));
      }
      final picked = rows.reversed.toList();
      return picked.length > 8 ? picked.sublist(picked.length - 8) : picked;
    }, ttl: const Duration(hours: 3));
  }

  /// 最新更新公告（曲线无法加载时兜底显示）：最新
  /// Release 的 tag+正文，官方真实数据不造假。
  Future<({String tag, String body})> latestReleaseNotes(
    String owner,
    String repo,
  ) async {
    try {
      return await _latestReleaseNotesApi(owner, repo);
    } catch (_) {
      final web = parseWebReleaseNotes(
        await _fetchWeb('${_webRepo(owner, repo)}/releases/latest'),
      );
      if (web != null) return web;
      rethrow;
    }
  }

  Future<({String tag, String body})> _latestReleaseNotesApi(
    String owner,
    String repo,
  ) {
    return _getParsed('${_repo(owner, repo)}/releases?per_page=1&page=1', (
      text,
    ) {
      if (text.trim().isEmpty) throw _formatError();
      final raw = _listOf(text);
      if (raw.maps.isEmpty) throw _formatError();
      final m = raw.maps.first;
      final body = safeStr(m['body']).trim();
      if (body.isEmpty) throw _formatError();
      return (tag: safeStr(m['tag_name']), body: body);
    }, ttl: const Duration(hours: 3));
  }

  /// 语言占比（官方 languages 字节数算百分比），
  /// 降序前 4，缓存 7 天。
  Future<List<({String name, double pct})>> languageShares(
    String owner,
    String repo,
  ) async {
    try {
      return await _getParsed('${_repo(owner, repo)}/languages', (text) {
        final map = _mapOf(text);
        if (map == null || map.isEmpty) return const [];
        final entries = [
          for (final e in map.entries)
            if (safeInt(e.value) > 0) (name: e.key, bytes: safeInt(e.value)),
        ]..sort((a, b) => b.bytes.compareTo(a.bytes));
        final total = entries.fold(0, (a, e) => a + e.bytes);
        if (total <= 0) return const [];
        return [
          for (final e in entries.take(4)) (name: e.name, pct: e.bytes / total),
        ];
      }, ttl: const Duration(days: 7));
    } catch (_) {
      // API 限流兜底：解析仓库网站语言占比。
      final web = parseWebLanguages(await _fetchWeb(_webRepo(owner, repo)));
      if (web.isEmpty) rethrow;
      return [
        for (final e in web.take(4)) (name: e.name, pct: e.percent / 100),
      ];
    }
  }

  /// 资料完整度（官方 community/profile health_percentage，
  /// 分叉仓库不返回/404 按无数据 -1，缓存 7 天）。
  Future<int> communityHealth(String owner, String repo) async {
    try {
      return await _getParsed('${_repo(owner, repo)}/community/profile', (
        text,
      ) {
        final map = _mapOf(text);
        if (map == null) return -1;
        final v = safeInt(map['health_percentage']);
        return v < 0 ? -1 : v.clamp(0, 100);
      }, ttl: const Duration(days: 7));
    } catch (_) {
      return -1;
    }
  }

  /// 星标者（第 [page] 页，每页 30）。
  /// 开发者详情：API users/{login} 优先，失败网站兜底
  /// （github.com/{login} 公开页 og 描述/关注数解析）。
  Future<GhDeveloper> developer(String login) async {
    try {
      return await _getParsed('users/${Uri.encodeComponent(login)}', (text) {
        final map = _mapOf(text);
        if (map == null) throw _formatError();
        return GhDeveloper.fromJson(map);
      });
    } catch (_) {
      final html = await _fetchWeb(
        'https://github.com/${Uri.encodeComponent(login)}',
      );
      String meta(String property) =>
          RegExp('<meta[^>]+property="$property"[^>]+content="([^"]*)"')
              .firstMatch(html)
              ?.group(1) ??
          '';
      int count(String label) =>
          int.tryParse(
            RegExp('([0-9][0-9,]*)\\s*</span>\\s*$label')
                    .firstMatch(html)
                    ?.group(1)
                    ?.replaceAll(',', '') ??
                '',
          ) ??
          0;
      final desc = meta('og:description');
      if (desc.isEmpty && !html.contains(login)) rethrow;
      return GhDeveloper(
        login: login,
        name: meta('og:title').split('(').first.trim(),
        avatarUrl: meta('og:image'),
        htmlUrl: 'https://github.com/$login',
        bio: desc,
        publicRepos: () {
          for (final re in [
            RegExp(r'Repositories[^<]*<span[^>]*>\s*([0-9][0-9,]*)'),
            RegExp(r'"public_repos"\s*:\s*([0-9]+)'),
            RegExp(r'tab=repositories"[^>]*>[^<]*<span[^>]*>\s*([0-9][0-9,]*)'),
          ]) {
            final m = re.firstMatch(html);
            if (m != null) {
              return int.tryParse(m.group(1)!.replaceAll(',', '')) ?? 0;
            }
          }
          return 0;
        }(),
        followers: count('followers'),
        following: count('following'),
        fromWeb: true,
      );
    }
  }

  /// API 状态概览（未登录可看）：rate_limit 核心/搜索配额，
  /// API 失败返回空概览由 UI 如实显示，不编造。
  Future<List<(String, int, int, int)>> rateLimitOverview() async {
    try {
      return await _getParsed('rate_limit', (text) {
        final map = _mapOf(text);
        final resources = safeMap(map?['resources']);
        if (resources == null) throw _formatError();
        return [
          for (final key in ['core', 'search', 'graphql'])
            if (safeMap(resources[key]) != null)
              (
                key,
                safeInt(safeMap(resources[key])!['remaining']),
                safeInt(safeMap(resources[key])!['limit']),
                safeInt(safeMap(resources[key])!['reset']),
              ),
        ];
      }, ttl: const Duration(minutes: 1));
    } catch (_) {
      return const [];
    }
  }

  Future<GhPage<GhUser>> stargazers(String owner, String repo, int page) async {
    try {
      return await _users(owner, repo, 'stargazers', page);
    } catch (_) {
      // API 限流兜底：解析网站 stargazers 页，星标界面
      // 能打开不报错。
      final users = parseWebStargazers(
        await _fetchWeb(
          '${_webRepo(owner, repo)}/stargazers?page=${_page(page)}',
        ),
      );
      if (users.isEmpty) rethrow;
      return GhPage(
        items: users,
        rawCount: users.length,
        hasMore: users.length >= perPage,
      );
    }
  }

  Future<GhPage<GhUser>> _usersWebFallback(
    String owner,
    String repo,
    String kind,
    String webPath,
    int page,
  ) async {
    try {
      return await _users(owner, repo, kind, page);
    } catch (_) {
      // 403/限流网站兜底：解析公开页面头像，不白屏。
      final users = parseWebStargazers(
        await _fetchWeb('${_webRepo(owner, repo)}/$webPath'),
      );
      if (users.isEmpty) rethrow;
      return GhPage(items: users, rawCount: users.length, hasMore: false);
    }
  }

  /// 关注者（Watch 的 subscribers），403 网站兜底 watchers 页。
  Future<GhPage<GhUser>> subscribers(String owner, String repo, int page) =>
      _usersWebFallback(owner, repo, 'subscribers', 'watchers', page);

  /// 贡献者（带 contributions 计数），403 网站兜底贡献者页。
  Future<GhPage<GhUser>> contributors(String owner, String repo, int page) =>
      _usersWebFallback(
        owner,
        repo,
        'contributors',
        'graphs/contributors',
        page,
      );

  /// Issues 列表：[state] 为 `open`/`closed`/`all`（非法值
  /// 按 open，不把畸形参数发给官方）。官方 issues 接口混排
  /// PR，本口径直接过滤掉 PR（PR 有独立入口），列表条数与
  /// open_issues 含 PR 的官方计数差异由 UI 文案如实标注。
  /// 整页全 PR 时 items 空但 rawCount 满页、hasMore 为真，
  /// UI 续页而不是误报没有 Issue。
  Future<GhPage<GhIssue>> issues(
    String owner,
    String repo, {
    String state = 'open',
    int page = 1,
  }) {
    final s = (state == 'closed' || state == 'all') ? state : 'open';
    return _getParsed(
      '${_repo(owner, repo)}/issues?state=$s&per_page=$perPage&page=${_page(page)}',
      (text) {
        final raw = _listOf(text);
        return GhPage<GhIssue>(
          items: [
            for (final m in raw.maps)
              if (GhIssue.fromJson(m) case final issue
                  when !issue.isPullRequest)
                issue,
          ],
          rawCount: raw.rawCount,
          hasMore: raw.rawCount == perPage,
        );
      },
    );
  }

  /// 某 Issue 的评论（按官方默认时间序分页）。
  Future<GhPage<GhComment>> issueComments(
    String owner,
    String repo,
    int number,
    int page,
  ) {
    return _getParsed(
      '${_repo(owner, repo)}/issues/$number/comments'
      '?per_page=$perPage&page=${_page(page)}',
      (text) => _pageOf(_listOf(text), GhComment.fromJson),
    );
  }

  /// 仓库安全公告。仓库未启用公告/无权限时官方回 404，
  /// 口径返回空页（UI 不显示假错误）；其他失败照常抛。
  Future<GhPage<GhAdvisory>> advisories(
    String owner,
    String repo,
    int page,
  ) async {
    try {
      return await _getParsed(
        '${_repo(owner, repo)}/security-advisories'
        '?per_page=$perPage&page=${_page(page)}',
        (text) => _pageOf(_listOf(text), GhAdvisory.fromJson),
      );
    } on ApiException catch (e) {
      if (e.statusCode == 404) return const GhPage.empty();
      rethrow;
    }
  }

  /// 许可证全文。仓库无许可证文件官方回 404、空体 204，
  /// 口径返回 null（UI 空状态）；其他失败照常抛。响应是
  /// 对象但不带任何已知字段（如镜像把错误对象以 200
  /// 返回）按格式错误抛且不缓存，不粘住假空。
  Future<GhLicense?> license(String owner, String repo) async {
    try {
      return await _getParsed('${_repo(owner, repo)}/license', (text) {
        final map = _mapOf(text);
        if (map == null) return null;
        const known = [
          'license',
          'content',
          'name',
          'html_url',
          'download_url',
        ];
        if (!known.any(map.containsKey)) throw _formatError();
        return GhLicense.fromJson(map);
      });
    } on ApiException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  /// 语言占比（按字节降序，percent 为 0~100）。空体 204
  /// 返回空列表；非对象、或对象里一个数值都没有（错误
  /// 对象冒充）抛格式错误不假空、不缓存。
  Future<List<LanguageStat>> languages(String owner, String repo) async {
    try {
      return await _getParsed('${_repo(owner, repo)}/languages', (text) {
        final map = _mapOf(text);
        if (map == null || map.isEmpty) return const <LanguageStat>[];
        if (!map.values.any((v) => v is num)) throw _formatError();
        return LanguageStat.fromBytesMap(map);
      });
    } catch (_) {
      // API 限流兜底（已登录但只读匿名共享配额耗尽）：
      // 解析仓库网站语言占比，不再整页加载失败。
      final web = parseWebLanguages(await _fetchWeb(_webRepo(owner, repo)));
      if (web.isEmpty) rethrow;
      return web;
    }
  }

  /// README 全文（Markdown 原文）：走官方 readme 接口的
  /// base64 content 解码，不猜文件名/分支。无 README
  /// （404）、空体 204、空文件一律返回空串走 UI 空状态，
  /// 不报错。大 README（>1MB 时官方 content 为空、
  /// encoding=none）用 download_url/raw 兜底取正文；
  /// download_url 只接受 https 的 githubusercontent 域名，
  /// 不跟任意地址走。兜底全失败照常抛错并逐出元数据
  /// 缓存，下次真重试，不粘住。
  Future<String> readme(String owner, String repo) async {
    final path = '${_repo(owner, repo)}/readme';
    final Map<String, dynamic>? map;
    try {
      map = await _getParsed(path, (text) {
        final parsed = _mapOf(text);
        if (parsed == null) return null;
        // 官方 readme 响应必带 content/download_url/path
        // 之一；只有 name/message 之类的是错误对象冒充。
        const known = ['content', 'download_url', 'path'];
        if (!known.any(parsed.containsKey)) throw _formatError();
        return parsed;
      });
    } on ApiException catch (e) {
      if (e.statusCode == 404) return ''; // 无 README：空状态不报错
      rethrow;
    }
    if (map == null) return ''; // 204 空体：空状态
    final content = safeStr(map['content']);
    final body = decodeGithubBase64(content);
    if (body.trim().isNotEmpty) return body;
    // 正文为空：区分真空文件与大文件/解码失败。
    // size=0 且 content 本就为空 = 空文件，空状态不打 raw。
    final size = safeInt(map['size']);
    final encoding = safeStr(map['encoding']).toLowerCase();
    if (content.trim().isEmpty && size <= 0 && encoding != 'none') {
      return '';
    }
    // 大 README（content 空/encoding none）或 base64 畸形
    // 解不出正文：download_url 优先、raw 地址兜底。
    final candidates = <String>[
      if (_usableRawUrl(safeStr(map['download_url'])))
        safeStr(map['download_url']).trim(),
      if (safeStr(map['path']).trim().isNotEmpty)
        'https://raw.githubusercontent.com/'
            '${Uri.encodeComponent(owner)}/${Uri.encodeComponent(repo)}/HEAD/'
            '${safeStr(map['path']).trim().split('/').map(Uri.encodeComponent).join('/')}',
    ];
    if (candidates.isEmpty) return '';
    Object? lastError;
    for (final url in candidates) {
      try {
        final raw = await _getRaw(url);
        if (raw.trim().isNotEmpty) return raw;
        return ''; // raw 取回但确为空：空状态
      } catch (e) {
        lastError = e;
      }
    }
    // 兜底全失败：逐出元数据缓存（download_url 可能已
    // 过期/换线），下次进页整链真重试，不粘住失败。
    _cache.remove(path);
    throw lastError ?? _formatError();
  }

  static bool _usableRawUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    return host == 'raw.githubusercontent.com' ||
        host.endsWith('.githubusercontent.com');
  }

  /// raw 正文取数：成功且非空才入缓存；失败/空体不缓存，
  /// 不粘住坏体。
  Future<String> _getRaw(String url) async {
    final key = 'raw:$url';
    final hit = _cache.remove(key);
    if (hit != null && DateTime.now().difference(hit.at) < hit.ttl) {
      _cache[key] = hit;
      return hit.text;
    }
    final text = await _fetchRaw(url);
    if (text.trim().isNotEmpty) _storeCache(key, text);
    return text;
  }
}
