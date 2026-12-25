// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 数据源：主 api.github-store.org/v1（上游 komi-store 后端，匿名只读），
/// 兜底 GitHub 直连 api.github.com（匿名 60 次/小时，仅后端失败时用）。
///
/// 安全红线（定版）：匿名浏览保留；不转发任何 Token——
/// 上游 BackendApiClient 会带 X-GitHub-Token 头给后端，本工程一律不带。
/// 登录 Token 只直连 github.com/api.github.com（见 github_auth.dart）。
/// 解析口径：全部安全解析（is 检查+默认值），畸形数据不强转崩溃、
/// 不绕过兜底；匿名 GitHub 兜底带缓存与限流冷却，不串结果、不缓存空结果。
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'l10n.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'accelerator.dart';
import 'downloader.dart';
import 'mirrors.dart';
import 'models.dart';
import 'repo_explore.dart';
import '../search/github_query_builder.dart';
import '../search/translation_expander.dart';
import 'search_logic.dart';
import 'update_logic.dart';
import 'translate.dart';

class ApiException implements Exception {
  ApiException(
    this.message, {
    this.statusCode = 0,
    this.connectionFailure = false,
  });
  final String message;
  final int statusCode;

  /// 下载连接类失败：UI 可据此提供一键「镜像重试」。
  final bool connectionFailure;
  @override
  String toString() => message;
}

/// 只有可能靠重试恢复的失败才进入等待：断网/握手中断/超时
/// （statusCode=0）、408 与 5xx。404/401/403 等确定性失败立即报，
/// 不让用户白等，也不反复打服务器。
bool isRetryableLoadFailure(ApiException e) =>
    e.statusCode == 0 || e.statusCode == 408 || e.statusCode >= 500;

/// 加载失败等待（默认 5 秒，设置可调 0~30 秒）：瞬时联网失败时
/// 不立刻弹「加载失败」，在等待窗口内退避自动重试整条加载链
/// （后端→直连→镜像都包含在一次 attempt 里，不逐层叠加等待）；
/// 窗口耗尽仍失败才抛最后一次错误。请求本身若已耗时超过窗口
/// （如 25 秒超时），不再额外等待。wait<=0 时失败立即抛出。
/// [shouldContinue] 为假（页面已切走/查询已变）时停止重试。
Future<T> withLoadFailureGrace<T>(
  Future<T> Function() load, {
  required Duration wait,
  bool Function()? shouldContinue,
  Duration initialRetryDelay = const Duration(milliseconds: 700),
}) async {
  if (wait <= Duration.zero) return load();
  final watch = Stopwatch()..start();
  var retryDelay = initialRetryDelay;
  while (true) {
    try {
      return await load();
    } on ApiException catch (e) {
      if (!isRetryableLoadFailure(e) ||
          (shouldContinue != null && !shouldContinue())) {
        rethrow;
      }
      final remaining = wait - watch.elapsed;
      if (remaining <= Duration.zero) rethrow;
      if (retryDelay >= remaining) {
        // 等满窗口再报失败，期间不再发起新请求。
        await Future<void>.delayed(remaining);
        rethrow;
      }
      await Future<void>.delayed(retryDelay);
      if (shouldContinue != null && !shouldContinue()) rethrow;
      final doubled = retryDelay * 2;
      retryDelay = doubled > const Duration(seconds: 2)
          ? const Duration(seconds: 2)
          : doubled;
    }
  }
}

/// 识别请求体构造（可单测）：manifestHint 后端要 {owner, repo} 对象，
/// 发字符串会整批 HTTP 400（2026-12-24 真机复现并实测隔离确认）。
/// 只接受合法 owner/repo；指纹/安装来源不合规时省略该可选字段，
/// 不让一个应用的脏数据拖垮整批 25 个。
Map<String, dynamic> buildExternalMatchBody(
  List<InstalledApp> candidates, {
  bool stripped = false,
}) {
  final ownerRepo = RegExp(r'^([\w.-]{1,39})/([\w.-]{1,100})$');
  final fingerprint = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){31}$');
  const installerKinds = {
    'github_store_self',
    'system',
    'oem_other',
    'obtainium',
    'fdroid',
    'play',
    'aurora',
    'galaxy',
    'browser',
    'sideload',
    'unknown',
  };
  return {
    'platform': 'ios',
    'candidates': [
      for (final app in candidates)
        {
          'packageName': app.packageName.trim(),
          'appLabel': app.label.trim().isEmpty
              ? app.packageName.trim()
              : app.label.trim(),
          if (!stripped && fingerprint.hasMatch(app.signingFingerprint.trim()))
            'signingFingerprint': app.signingFingerprint.trim().toUpperCase(),
          if (!stripped && installerKinds.contains(app.installerKind))
            'installerKind': app.installerKind,
          if (!stripped && ownerRepo.hasMatch(app.manifestHint.trim()))
            'manifestHint': {
              'owner': ownerRepo.firstMatch(app.manifestHint.trim())!.group(1),
              'repo': ownerRepo
                  .firstMatch(app.manifestHint.trim())!
                  .group(2)!
                  .replaceAll(RegExp(r'\.git$', caseSensitive: false), ''),
            },
        },
    ],
  };
}

/// 仓库详情合并（可单测）：后端索引会滞后（星标/简介/最新版
/// 停在旧值，2026-12-25 真机：卡片星标 10、详情 6），
/// GitHub 官方数据为准；后端只补最新版/下载量/安装包标记
/// 等 GitHub 仓库接口没有的字段。任一侧为 null 用另一侧。
Repo mergeRepoFreshness(Repo? backend, Repo? github) {
  if (backend == null) return github!;
  if (github == null) return backend;
  String pick(String fresh, String stale) => fresh.isNotEmpty ? fresh : stale;
  // 数值同理：GitHub 侧字段缺失/畸形时安全解析落 0，与真 0
  // 无法区分——0 不覆盖后端真值（后端也为 0 的真 0 仓结果仍 0）；
  // GitHub 给出正数才以它为准，哪怕比后端小（取消星标等真变化）。
  int pickNum(int fresh, int stale) =>
      fresh > 0 ? fresh : (stale > 0 ? stale : 0);
  return backend.copyWith(
    description: pick(github.description, backend.description),
    ownerAvatar: pick(github.ownerAvatar, backend.ownerAvatar),
    stars: pickNum(github.stars, backend.stars),
    forks: pickNum(github.forks, backend.forks),
    licenseName: pick(github.licenseName, backend.licenseName),
    language: pick(github.language, backend.language),
    topics: github.topics.isNotEmpty ? github.topics : backend.topics,
    defaultBranch: pick(github.defaultBranch, backend.defaultBranch),
    updatedAt: pick(github.updatedAt, backend.updatedAt),
    pushedAt: pick(github.pushedAt, backend.pushedAt),
    openIssues: pickNum(github.openIssues, backend.openIssues),
    homepage: pick(github.homepage, backend.homepage),
    isFork: github.isFork ?? backend.isFork,
  );
}

/// 后端补充镜像（纯逻辑可单测）：后端列表里目录没有的镜像补进
/// 目录，但只收 https 模板——http 镜像会把下载/搜索流量明文
/// 暴露给中间人，后端给什么都不收（内置目录全 https，同口径）。
/// 与已有模板重复的跳过；目录内镜像只取其探活状态不在此列。
List<Mirror> backendSupplementaryMirrors(
  List<Mirror> backend, {
  required Set<String> existingTemplates,
}) {
  final seen = {...existingTemplates};
  return [
    for (final m in backend)
      if (mirrorById(m.id) == null &&
          m.urlTemplate.startsWith('https://') &&
          seen.add(m.urlTemplate))
        Mirror(
          id: m.id,
          name: m.name,
          urlTemplate: m.urlTemplate,
          type: m.type,
          status: m.status,
          region: tr('后端列表', 'Backend list'),
          note: tr(
            '上游后端镜像列表补充，地区未标注',
            'Upstream backend mirror list added, region not marked',
          ),
        ),
  ];
}

/// 匿名 API 真截止口径（找茬 P1-1 修复，交付说明须与此一致）：
/// 加速逐线尝试时单线路总预算 [apiRouteBudgetCap]（建连+响应头+
/// 读 body 共用一份，不再三阶段各给一份串行叠加），整个逻辑
/// 请求总截止 [apiTotalDeadline]；非加速单请求总时限即调用方
/// timeout（默认 25 秒），同样三阶段共用一份。超时即 force
/// close 本请求独立客户端，真取消底层连接。响应 body 上限
/// [apiMaxBodyBytes]，超限报错换下一条线路，不无限读入内存。
const apiRouteBudgetCap = Duration(seconds: 12);
const apiTotalDeadline = Duration(seconds: 45);
const apiMaxBodyBytes = 16 * 1024 * 1024; // iOS 有界读上限保留 16MB

/// 单线路实际预算（纯逻辑可单测）：调用方 timeout、单线封顶与
/// 总截止剩余三者取最小；剩余非正返回零（调用方应停止尝试）。
Duration apiRouteBudget({
  required Duration requested,
  required Duration remain,
}) {
  var budget = requested < apiRouteBudgetCap ? requested : apiRouteBudgetCap;
  if (remain < budget) budget = remain;
  return budget <= Duration.zero ? Duration.zero : budget;
}

/// HTTP 状态码如实提示（403 结合限流头区分，不一律说限流）。
String apiStatusHint(int code, HttpHeaders headers) {
  if (code == 429) {
    return tr(
      '请求过于频繁被限流（HTTP 429），稍后再试',
      'The request was throttled too frequently (HTTP 429), try again later',
    );
  }
  if (code == 403) {
    final remaining = headers.value('x-ratelimit-remaining');
    final retryAfter = headers.value('retry-after');
    if (remaining == '0' || retryAfter != null) {
      return tr(
        '请求过于频繁被限流（HTTP 403），稍后再试',
        'Requests were throttled too frequently (HTTP 403), try again later',
      );
    }
    return tr(
      '服务器拒绝了请求（HTTP 403），可能是权限或地区限制',
      'The server rejected the request (HTTP 403), possibly due to permissions or region restrictions',
    );
  }
  if (code == 404) {
    return tr(
      '没有找到对应内容（HTTP 404）',
      'Corresponding content not found (HTTP 404)',
    );
  }
  return tr('服务器返回 HTTP $code', 'Server returns HTTP $code');
}

/// 单次 GET 文本（真截止+body 上限）：[timeout] 是建连/响应头/
/// 读 body 三阶段共用的总预算，到期 force close 独立客户端
/// 取消底层连接；body 超过 [maxBytes] 立即报错（statusCode=0，
/// 调用方换线），不把超大响应读进内存。非 2xx 不读 body 直接
/// 按状态码报错，代理错误页再大也不拖时间。
Future<String> httpGetTextCapped(
  String url, {
  required Duration timeout,
  String serviceKey = '',
  int maxBytes = apiMaxBodyBytes,
  String userAgent = Api.userAgent,
}) async {
  if (timeout <= Duration.zero) {
    throw ApiException(tr('网络连接超时', 'Network connection timed out'));
  }
  final client = HttpClient()
    ..connectionTimeout = timeout < const Duration(seconds: 15)
        ? timeout
        : const Duration(seconds: 15)
    ..userAgent = userAgent;
  try {
    return await () async {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      // 加速服务自身密钥只发给该线路域名，与 GitHub Token 无关。
      if (serviceKey.isNotEmpty) {
        request.headers.set('X-Accel-Key', serviceKey);
      }
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw ApiException(
          apiStatusHint(response.statusCode, response.headers),
          statusCode: response.statusCode,
        );
      }
      if (response.contentLength > maxBytes) {
        throw ApiException(
          tr('服务器返回的数据过大，已中断', 'Server response too large, aborted'),
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        builder.add(chunk);
        if (builder.length > maxBytes) {
          throw ApiException(
            tr('服务器返回的数据过大，已中断', 'Server response too large, aborted'),
          );
        }
      }
      return utf8.decode(builder.takeBytes(), allowMalformed: true);
    }().timeout(
      timeout,
      onTimeout: () {
        // 真取消：关掉本请求独立客户端，底层连接随之断开，
        // 不留挂住的请求在后台继续占连接/读 body。
        client.close(force: true);
        throw ApiException(tr('网络连接超时', 'Network connection timed out'));
      },
    );
  } on ApiException {
    rethrow;
  } catch (e) {
    throw ApiException(tr('网络连接失败：$e', 'Network connection failed: $e'));
  } finally {
    client.close(force: true);
  }
}

class Api {
  Api._();
  static final Api instance = Api._();

  static const _backend = 'https://api.github-store.org/v1/';
  static const _github = 'https://api.github.com/';

  /// Release 列表一次拉取上限（展开到 100）：GitHub 官方
  /// 与后端索引兜底同口径，详情页全部版本/版本选择据此展示；
  /// 更新检查只取最新正式版、下载量汇总为近 100 版真实下限，
  /// 不因列表变长改变判定。
  static const releasesPerPage = 100;

  /// GitHub 官方 Release 列表路径（纯构造，供测试锁上限）。
  static String githubReleasesPath(String owner, String name) =>
      'repos/${Uri.encodeComponent(owner)}'
      '/${Uri.encodeComponent(name)}/releases?per_page=$releasesPerPage';

  /// 后端索引 Release 列表路径（官方失败时兜底，同上限不截断 20）。
  static String backendReleasesPath(String owner, String name) =>
      'releases/${Uri.encodeComponent(owner)}'
      '/${Uri.encodeComponent(name)}?page=1&per_page=$releasesPerPage';

  /// HTTP 头只允许 ASCII，UA 含中文会 FormatException（预览版3 真机 bug）。
  static const userAgent = 'GitApps/1.5.1.4 (iOS)';

  // 匿名 GitHub 搜索兜底缓存：key=归一查询，TTL 5 分钟，上限 20 条；
  // 只缓存非空结果，空结果/失败不缓存，避免串结果与空结果粘住。
  final Map<String, ({DateTime time, List<Repo> items})> _ghSearchCache = {};
  DateTime? _ghCooldownUntil;

  // 用户镜像优先级（设置页配置，state 启动/改设置/导入时同步）。
  List<String> _mirrorOrder = List.of(defaultMirrorOrder);
  List<String> _mirrorDisabled = List.of(defaultMirrorDisabled);
  List<Mirror> _mirrorCache = const []; // 后端探活状态缓存
  DateTime? _mirrorCacheAt;

  // mirrors() 失败负缓存与在途合并：后端挂时下载/搜索/设置页
  // 反复调用不再每次真发请求干等，90 秒内直接用内置目录
  // （有旧探活缓存则带旧状态）；并发调用共用同一在途请求。
  static const _mirrorNegativeTtl = Duration(seconds: 90);
  DateTime? _mirrorFailedAt;
  Future<List<Mirror>>? _mirrorsInFlight;

  /// 后端 mirrors/list 真发请求次数（负缓存/在途合并单测用）。
  @visibleForTesting
  int mirrorsBackendFetchCount = 0;

  @visibleForTesting
  void resetMirrorsCacheForTest() {
    _mirrorCache = const [];
    _mirrorCacheAt = null;
    _mirrorFailedAt = null;
    _mirrorsInFlight = null;
    mirrorsBackendFetchCount = 0;
  }

  void configureMirrors(List<String> order, List<String> disabled) {
    _mirrorOrder = List.of(order);
    _mirrorDisabled = List.of(disabled);
  }

  /// 搜索镜像候选：按设置优先级取已开启且支持搜索的镜像，
  /// 后端探活 down 的跳过；最多 6 个逐个短超时试。
  /// [preferredTemplate] 为旧单选/自定义镜像，仍在开启名单内时置顶。
  List<Mirror> searchMirrorCandidates({String preferredTemplate = ''}) {
    final down = {
      for (final m in _mirrorCache)
        if (m.status == 'down') m.id,
    };
    final ordered = resolveMirrors(
      _mirrorOrder,
      _mirrorDisabled,
      forSearch: true,
    ).where((m) => !down.contains(m.id)).toList();
    // 与下载同一延迟序：进软件后台测得的低延迟镜像先试。
    final latencySorted = sortMirrorsByLatency(ordered);
    ordered
      ..clear()
      ..addAll(latencySorted);
    if (preferredTemplate.isNotEmpty) {
      final i = ordered.indexWhere((m) => m.urlTemplate == preferredTemplate);
      if (i > 0) ordered.insert(0, ordered.removeAt(i));
      if (i < 0 &&
          !builtinMirrors.any((m) => m.urlTemplate == preferredTemplate)) {
        ordered.insert(
          0,
          Mirror(
            id: 'preferred',
            name: tr('已选镜像', 'Selected image'),
            urlTemplate: preferredTemplate,
          ),
        );
      }
    }
    return ordered.take(6).toList();
  }

  Future<String> _getText(
    String url, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    // GitHub 加速（安全档亦可）：匿名 api.github.com 请求按
    // 测速选线逐条尝试，失败回退直连；后端请求不改写。
    // 本类全部匿名、不带 Token，Token 通道在 github_auth。
    if (url.startsWith(_github) && Accelerator.instance.enabled) {
      Object? lastError;
      // 真截止：逻辑请求总截止 45 秒、单线路总预算至多 12 秒
      // （建连/响应/body 共用一份，见 httpGetTextCapped；
      // 旧实现三阶段各给一份，单线最长约 36 秒、总长约 63 秒，
      // 「12/45 秒」只是假口径）。
      final deadline = DateTime.now().add(apiTotalDeadline);
      for (final route in Accelerator.instance.apiAttemptOrder()) {
        final budget = apiRouteBudget(
          requested: timeout,
          remain: deadline.difference(DateTime.now()),
        );
        if (budget <= Duration.zero) break;
        try {
          return await _getTextOnce(
            route.apply(url),
            timeout: budget,
            serviceKey: route.serviceKey,
          );
        } on ApiException catch (e) {
          lastError = e;
          // 只有直连的 404/401 才是确定性结论；代理不支持
          // API 时也回 404/401，旧实现整链抛错既卡又假失败，
          // 现在代理的确定性错误码一律换下一条（直连垫底）。
          if (route.isDirect && (e.statusCode == 404 || e.statusCode == 401)) {
            rethrow;
          }
        }
      }
      throw lastError ?? ApiException(tr('网络连接失败', 'Network failed'));
    }
    return _getTextOnce(url, timeout: timeout);
  }

  /// 响应字节上限 16MB（与 [apiMaxBodyBytes] 同口径）：超限抛
  /// ApiException 触发换源/兜底，不整段 join 撑爆内存（闪退源）。
  static const maxResponseBytes = apiMaxBodyBytes;

  Future<String> _readBounded(HttpClientResponse response) async {
    if (response.contentLength > maxResponseBytes) {
      await response.drain<void>().catchError((_) {});
      throw ApiException(
        tr('服务器响应过大，已切换其他来源', 'Server response too large; switching source'),
      );
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
      if (builder.length > maxResponseBytes) {
        throw ApiException(
          tr('服务器响应过大，已切换其他来源', 'Server response too large; switching source'),
        );
      }
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  /// 单次请求：[timeout] 为三阶段共用总预算（见
  /// [httpGetTextCapped]），超时真取消、body 有上限。
  Future<String> _getTextOnce(
    String url, {
    Duration timeout = const Duration(seconds: 25),
    String serviceKey = '',
  }) => httpGetTextCapped(url, timeout: timeout, serviceKey: serviceKey);

  /// 安全 JSON 解码：畸形数据抛 ApiException，兜底链不被绕过。
  Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      throw ApiException(
        tr(
          '服务器返回的数据格式异常',
          'The data format returned by the server is abnormal',
        ),
      );
    }
  }

  Map<String, dynamic> _mapOf(Object? v) {
    final map = safeMap(v);
    if (map == null)
      throw ApiException(
        tr(
          '服务器返回的数据格式异常',
          'The data format returned by the server is abnormal',
        ),
      );
    return map;
  }

  // ---- 发现 ----
  Future<({List<Repo> items, bool hasMore})> feed(int page) async {
    try {
      final o = _mapOf(
        _decode(
          await _getText('${_backend}feed?platform=ios&page=$page&limit=40'),
        ),
      );
      final items = _toRepos(o['items']);
      final hasMore = o['hasMore'];
      return (
        items: items,
        hasMore: hasMore is bool ? hasMore : items.isNotEmpty,
      );
    } on ApiException {
      // 后端失败兜底：GitHub 匿名搜iOS 仓库（星标序），分页对齐。
      final items = await _githubSearchRepos(
        'topic:ios',
        page: page,
        perPage: 40,
      );
      return (items: items, hasMore: items.length >= 40);
    }
  }

  /// category: trending / new-releases / most-popular
  Future<List<Repo>> category(String category) async {
    try {
      final decoded = _decode(
        await _getText(
          '${_backend}categories/${Uri.encodeComponent(category)}/ios',
        ),
      );
      // 分类榜截断 60：整榜整段构建是卡顿/闪退源，补量走分页。
      if (decoded is List) return _toRepos(decoded).take(60).toList();
      return _toRepos(_mapOf(decoded)['items']).take(60).toList();
    } on ApiException {
      final sort = category == 'new-releases' ? 'updated' : 'stars';
      return _githubSearchRepos('topic:ios', page: 1, sort: sort);
    }
  }

  /// 分类补量：后端分类固定约 48 条，用 search 排序分页持续补足
  /// （sort: stars/recent/releases/updated，匿名只读，无需关键词）。
  Future<({List<Repo> items, int total, String source})> sortedSearch(
    String sort,
    int offset,
  ) async {
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}search?platform=ios&limit=30&offset=$offset'
            '&sort=${Uri.encodeQueryComponent(sort)}',
          ),
        ),
      );
      return (
        items: _toRepos(o['items']),
        total: safeInt(o['totalHits']),
        source: 'backend',
      );
    } on ApiException {
      final ghSort =
          (sort == 'recent' || sort == 'updated' || sort == 'releases')
          ? 'updated'
          : 'stars';
      final page = offset ~/ 30 + 1;
      final result = await _githubSearchPage(
        'topic:ios',
        page: page,
        sort: ghSort,
      );
      return result;
    }
  }

  // 热门搜索缓存：成功结果缓存 30 分钟，搜索页反复进出不重复打后端；
  // 失败/空结果不缓存，下次进入可重试。并发调用共用同一在途请求。
  ({List<HotSearchTerm> terms, String source, DateTime fetchedAt})?
  _hotSearchCache;
  Future<({List<HotSearchTerm> terms, String source, DateTime fetchedAt})>?
  _hotSearchInFlight;

  /// 热门搜索真数据：后端 trending + most-popular 两榜仓库的
  /// topics/名称聚合（见 aggregateHotSearchTerms）。一榜失败用另一榜
  /// 并标 source=backend-partial；两榜都失败才退 GitHub 星标序真数据
  /// 并标 source=github；全失败抛错由页面如实显示，绝不回退内置词表。
  Future<({List<HotSearchTerm> terms, String source, DateTime fetchedAt})>
  hotSearchTerms({bool forceRefresh = false}) {
    final cached = _hotSearchCache;
    if (!forceRefresh &&
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(minutes: 30)) {
      return Future.value(cached);
    }
    final inFlight = _hotSearchInFlight;
    if (inFlight != null) return inFlight;
    final future = _fetchHotSearchTerms();
    _hotSearchInFlight = future;
    return future.whenComplete(() {
      if (identical(_hotSearchInFlight, future)) _hotSearchInFlight = null;
    });
  }

  Future<List<Repo>> _backendCategory(String category) async {
    final decoded = _decode(
      await _getText(
        '${_backend}categories/${Uri.encodeComponent(category)}/ios',
      ),
    );
    if (decoded is List) return _toRepos(decoded);
    return _toRepos(_mapOf(decoded)['items']);
  }

  Future<({List<HotSearchTerm> terms, String source, DateTime fetchedAt})>
  _fetchHotSearchTerms() async {
    Future<({List<Repo> items, ApiException? error})> attempt(
      String category,
    ) async {
      try {
        return (items: await _backendCategory(category), error: null);
      } on ApiException catch (e) {
        return (items: const <Repo>[], error: e);
      }
    }

    final results = await Future.wait([
      attempt('trending'),
      attempt('most-popular'),
    ]);
    final trending = results[0];
    final popular = results[1];
    if (trending.items.isNotEmpty || popular.items.isNotEmpty) {
      final terms = aggregateHotSearchTerms(
        trending: trending.items,
        popular: popular.items,
      );
      if (terms.isNotEmpty) {
        final result = (
          terms: terms,
          source:
              trending.error == null &&
                  popular.error == null &&
                  trending.items.isNotEmpty &&
                  popular.items.isNotEmpty
              ? 'backend'
              : 'backend-partial',
          fetchedAt: DateTime.now(),
        );
        _hotSearchCache = result;
        return result;
      }
    }
    // 后端两榜都拿不到/聚合为空：GitHub 直连星标序iOS 仓库聚合，
    // 仍是真数据且来源如实标注；再失败就抛错，不编造热门词。
    try {
      final items = await _githubSearchRepos('topic:ios', page: 1);
      final terms = aggregateHotSearchTerms(trending: const [], popular: items);
      if (terms.isEmpty) {
        throw ApiException(
          tr('热门搜索暂无可用数据', 'No popular search data available yet'),
        );
      }
      final result = (
        terms: terms,
        source: 'github',
        fetchedAt: DateTime.now(),
      );
      _hotSearchCache = result;
      return result;
    } on ApiException catch (e) {
      final backendError = trending.error ?? popular.error;
      throw ApiException(
        tr(
          '热门搜索加载失败（后端热门榜与 GitHub 都不可用）：'
              '${backendError?.message ?? e.message}',
          'Failed to load popular searches (backend charts and GitHub '
              'unavailable): ${backendError?.message ?? e.message}',
        ),
        statusCode: e.statusCode,
      );
    }
  }

  // ---- 搜索 ----
  /// 搜索链（镜像自动切换，设置可关）：
  /// 1 后端索引 → 2 GitHub 直连（无结果/无精确命中时合并、后端失败时接管）
  /// → 3 镜像链（已选镜像→后端列表可用镜像→内置兜底，逐个短超时试）。
  /// 触发镜像：后端+直连都联网失败，或都搜不到结果。source 标注实际来源。
  Future<({List<Repo> items, int total, String source})> search(
    String query,
    int offset, {
    bool translationSearch = false,
    bool searchMirror = true,
    String preferredMirrorTemplate = '',
    String topic = '',
    Repo? relatedRepo,
  }) async {
    // 场景搜索：点标签按 topic: 精确召回该主题下仓库；
    // 详情相关应用按共同主题/语言多路召回再按相关度排。
    if (topic.trim().isNotEmpty || relatedRepo != null) {
      return _sceneSearch(
        offset,
        topic: topic,
        relatedRepo: relatedRepo,
        searchMirror: searchMirror,
        preferredMirrorTemplate: preferredMirrorTemplate,
      );
    }
    // 翻译扩展：中文/母语词 → 英文扩展词组（如文件管理器 →
    // file manager / file explorer）。
    // 关键修复：GitHub 搜索不支持 (原词 OR "扩展短语") 括号分组，
    // 实测返回 0 条，后端一失败切直连/镜像就搜不到。改多路普通
    // 查询召回：扩展词优先、原词兜底，逐路试到有结果为止。
    var expansionTerms = <String>[];
    // 纯英文查询不做英→中反向扩展：原词就是 GitHub 主语言，
    // 反向扩展成中文排首路会埋掉精确命中。
    if (translationSearch && RegExp(r'[^\x00-\x7F]').hasMatch(query)) {
      final expanded = const TranslationExpander(
        config: TranslationSearchConfig(enabled: true),
      ).expandWithDictionary(query.trim().split(RegExp(r'\s+')));
      if (expanded.expanded) {
        expansionTerms = expanded.expansionTerms;
      } else if (RegExp(r'[^\x00-\x7F]').hasMatch(query)) {
        // 多国特调：词典没覆盖的母语词（日/韩/俄/阿…）在线译成
        // 英文再扩展搜（GitHub 仓库名/简介以英文为主）；失败/超时
        // 就按原词搜，不阻断搜索。
        try {
          final translated = await Translator.instance
              .translate(query.trim(), target: 'en')
              .timeout(const Duration(seconds: 8));
          final words = translated.text
              .split(RegExp(r'[^A-Za-z0-9]+'))
              .where((w) => w.length >= 2)
              .take(4)
              .toList();
          if (words.isNotEmpty && translated.engine != '原文') {
            expansionTerms = [words.join(' '), ...words.take(2)];
          }
        } catch (_) {
          // 翻译不可用：原词搜索照常。
        }
      }
    }
    final recallQueries = <String>[];
    for (final q in [...expansionTerms, query.trim()]) {
      final t = q.trim();
      if (t.isNotEmpty && !recallQueries.contains(t)) recallQueries.add(t);
    }
    if (recallQueries.isEmpty) recallQueries.add(query);
    final primaryQuery = recallQueries.first;
    // GitHub 路：扩展短语加引号成精确短语（如 "file manager"），
    // 原词原样；绝不拼 OR 括号分组。
    String githubQueryOf(String q) =>
        expansionTerms.contains(q) ? GitHubQueryBuilder.escapeTerm(q) : q;
    final page = offset ~/ 30 + 1;

    Future<({List<Repo> items, int total})> backendSearch(
      String q,
      int off,
    ) async {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}search?q=${Uri.encodeQueryComponent(q)}'
            '&platform=ios&limit=30&offset=$off',
          ),
        ),
      );
      return (items: _toRepos(o['items']), total: safeInt(o['totalHits']));
    }

    try {
      var result = await backendSearch(primaryQuery, offset);
      var items = result.items;
      var total = result.total;
      // 首路（扩展词）后端无结果：依次试其余召回词（原词兜底）。
      if (offset == 0 && items.isEmpty) {
        for (final q in recallQueries.skip(1)) {
          try {
            final r = await backendSearch(q, 0);
            if (r.items.isNotEmpty) {
              items = r.items;
              total = r.total;
              break;
            }
          } on ApiException {
            // 单路失败继续试下一路/直连，不整单报错。
          }
        }
      }
      final qc = compactQuery(query);
      final hasExact = items.any((r) => compactQuery(r.repoName) == qc);
      // 需要 GitHub 合并的情形：后端全空，或英文原词无精确命中
      // （如 TROOT）。中文扩展词后端已有结果时信任后端索引，
      // 不每搜必烧匿名配额。
      final needGithub = items.isEmpty || (!hasExact && expansionTerms.isEmpty);
      if (offset == 0 && qc.isNotEmpty && needGithub) {
        final ghQueries = expansionTerms.isNotEmpty
            ? [...expansionTerms, if (items.isEmpty) query.trim()]
            : [query.trim()];
        final gh = <Repo>[];
        final ghSeen = <String>{};
        var ghSource = 'github';
        var ghFailed = false;
        for (final q in ghQueries) {
          if (gh.length >= 30) break;
          try {
            final found = await _githubSearchCached(githubQueryOf(q));
            for (final r in found) {
              if (ghSeen.add(r.fullName.toLowerCase())) gh.add(r);
            }
          } on ApiException {
            ghFailed = true;
            break; // 直连失败/限流：转镜像，不逐路重复撞限流。
          }
        }
        if (gh.isEmpty && searchMirror) {
          // 直连失败或搜不到：镜像逐路普通查询再试。
          for (final q in ghQueries) {
            try {
              final m = await _mirrorSearchPage(
                githubQueryOf(q),
                page: 1,
                preferredMirrorTemplate: preferredMirrorTemplate,
              );
              if (m.items.isNotEmpty) {
                gh.addAll(m.items);
                ghSource = m.source;
                break;
              }
            } on ApiException {
              // 单路镜像失败继续下一路。
            }
          }
        }
        if (gh.isNotEmpty) {
          final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
          // 精确命中置顶，其余直连结果全保留合并（旧逻辑只留精确
          // 名，中文扩展词的结果被全过滤掉，是搜不到的另一半原因）。
          final exact = gh
              .where(
                (r) =>
                    compactQuery(r.repoName) == qc &&
                    seen.add(r.fullName.toLowerCase()),
              )
              .toList();
          final rest = gh
              .where((r) => seen.add(r.fullName.toLowerCase()))
              .toList();
          final merged = [...exact, ...items, ...rest].take(30).toList();
          return (
            items: merged,
            total: total > merged.length ? total : merged.length,
            source: items.isEmpty ? ghSource : 'backend',
          );
        }
        if (ghFailed && items.isEmpty && !searchMirror) {
          // 无结果且无镜像可用：保留空结果口径，由页面给纠错提示。
        }
      }
      return (items: items, total: total, source: 'backend');
    } on ApiException catch (backendError) {
      // 后端联网失败：GitHub 直连逐路普通查询接管，
      // 直连也失败/无结果切镜像逐路试。
      final routes = offset == 0 ? recallQueries : [primaryQuery];
      ApiException? ghError;
      for (final q in routes) {
        try {
          final r = await _githubSearchPage(githubQueryOf(q), page: page);
          if (r.items.isNotEmpty || q == routes.last) {
            if (r.items.isNotEmpty) return r;
          }
        } on ApiException catch (e) {
          ghError = e;
          break;
        }
      }
      if (searchMirror) {
        for (final q in routes) {
          try {
            final m = await _mirrorSearchPage(
              githubQueryOf(q),
              page: page,
              preferredMirrorTemplate: preferredMirrorTemplate,
            );
            if (m.items.isNotEmpty) return m;
          } on ApiException catch (e) {
            ghError ??= e;
          }
        }
      }
      if (ghError == null) {
        // 各路都通但都无结果：如实空结果，不假报错。
        return (items: const <Repo>[], total: 0, source: 'github');
      }
      throw ApiException(
        tr(
          '搜索联网失败（后端、GitHub 直连与镜像都不可用）：${ghError.message}',
          'Search network failed (backend, GitHub direct connection and mirror are not available): ${ghError.message}',
        ),
        statusCode: ghError.statusCode != 0
            ? ghError.statusCode
            : backendError.statusCode,
      );
    }
  }

  /// 场景搜索多路召回：每路 GitHub 直连（缓存）→ 镜像 → 后端关键词，
  /// 合并去重后按主题/相关度排序；全部失败才抛错，不假成功。
  Future<({List<Repo> items, int total, String source})> _sceneSearch(
    int offset, {
    required String topic,
    required Repo? relatedRepo,
    required bool searchMirror,
    required String preferredMirrorTemplate,
  }) async {
    final queries = relatedRepo != null
        ? relatedSceneQueries(relatedRepo)
        : topicSceneQueries(topic);
    final page = offset ~/ 30 + 1;
    final merged = <String, Repo>{};
    var total = 0;
    var source = relatedRepo != null ? 'related' : 'topic';
    ApiException? lastError;
    var anySuccess = false;
    for (final q in queries) {
      List<Repo> items = const [];
      try {
        if (page == 1) {
          items = await _githubSearchCached(q);
        } else {
          final r = await _githubSearchPage(q, page: page);
          items = r.items;
          if (r.total > total) total = r.total;
        }
        anySuccess = true;
      } on ApiException catch (e) {
        lastError = e;
        if (searchMirror) {
          try {
            final m = await _mirrorSearchPage(
              q,
              page: page,
              preferredMirrorTemplate: preferredMirrorTemplate,
            );
            items = m.items;
            if (m.total > total) total = m.total;
            source = m.source;
            anySuccess = true;
          } on ApiException catch (e2) {
            lastError = e2;
          }
        }
      }
      // 后端索引补召回（只用普通词，不带 topic:/language: 限定符）：
      // 后端条目带安装包标记，与直连合并更完整。
      if (page == 1 && !q.contains(':')) {
        try {
          final o = _mapOf(
            _decode(
              await _getText(
                '${_backend}search?q=${Uri.encodeQueryComponent(q)}'
                '&platform=ios&limit=30&offset=0',
              ),
            ),
          );
          final backendItems = _toRepos(o['items']);
          if (backendItems.isNotEmpty) anySuccess = true;
          items = [...items, ...backendItems];
        } catch (_) {
          // 后端补召回失败不阻断直连/镜像结果。
        }
      }
      for (final r in items) {
        merged.putIfAbsent(r.fullName.toLowerCase(), () => r);
      }
    }
    if (!anySuccess && merged.isEmpty) {
      throw lastError ??
          ApiException(
            tr(
              '场景搜索联网失败，稍后再试',
              'Scene search failed to connect to the Internet, try again later.',
            ),
          );
    }
    var items = merged.values.toList();
    items = relatedRepo != null
        ? relatedRank(relatedRepo, items)
        : topicRank(topic, items);
    return (
      items: items.take(30).toList(),
      total: total > items.length ? total : items.length,
      source: source,
    );
  }

  /// 镜像搜索：逐个镜像代理 api.github.com 搜索，单镜像 12 秒超时；
  /// 返回空结果时继续试下一个，全部失败抛错由调用方决定口径。
  Future<({List<Repo> items, int total, String source})> _mirrorSearchPage(
    String query, {
    required int page,
    String preferredMirrorTemplate = '',
  }) async {
    // 后端还活着时先刷新镜像列表（拿不到用缓存/内置，不阻断）。
    if (_mirrorCache.isEmpty) {
      try {
        await mirrors();
      } catch (_) {}
    }
    ApiException? last;
    ({List<Repo> items, int total, String source})? empty;
    for (final mirror in searchMirrorCandidates(
      preferredTemplate: preferredMirrorTemplate,
    )) {
      try {
        final result = await _githubSearchPage(
          query,
          page: page,
          wrap: mirror.apply,
          viaMirror: true,
        );
        final tagged = (
          items: result.items,
          total: result.total,
          source: 'mirror:${mirror.name}',
        );
        if (result.items.isNotEmpty) return tagged;
        empty ??= tagged;
      } on ApiException catch (e) {
        last = e;
      }
    }
    if (empty != null) return empty;
    throw last ?? ApiException(tr('镜像搜索不可用', 'Image search is not available'));
  }

  /// 匿名 GitHub 搜索（带缓存/冷却）：命中缓存不烧配额；
  /// 限流后冷却期内直接抛错由调用方切镜像/保留后端结果。
  Future<List<Repo>> _githubSearchCached(String query) async {
    // 缓存键只做大小写/空白归一，保留标点与限定符：旧 compactQuery
    // 键把 -_/ 与空格全抹掉，foo-bar / foo bar / foo/bar / foobar、
    // "file manager" 短语与普通词、topic:x 与 topic x 会串同一份
    // 缓存结果。页码/排序在本入口固定（page 1、stars 序），
    // 故键只需区分查询本身。
    final key = query.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final cached = _ghSearchCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.time) < const Duration(minutes: 5)) {
      // LRU：命中刷新新近度，淘汰时先删最久未用的。
      _ghSearchCache.remove(key);
      _ghSearchCache[key] = cached;
      // 返回副本：调用方增删列表不得污染缓存。
      return List.of(cached.items);
    }
    if (cached != null) _ghSearchCache.remove(key);
    final result = await _githubSearchPage(query, page: 1);
    if (result.items.isNotEmpty) {
      while (_ghSearchCache.length >= 20) {
        _ghSearchCache.remove(_ghSearchCache.keys.first);
      }
      _ghSearchCache[key] = (
        time: DateTime.now(),
        items: List.of(result.items),
      );
    }
    return result.items;
  }

  Future<({List<Repo> items, int total, String source})> _githubSearchPage(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
    String Function(String url)? wrap,
    bool viaMirror = false,
  }) async {
    if (!viaMirror) {
      final cooldown = _ghCooldownUntil;
      if (cooldown != null && DateTime.now().isBefore(cooldown)) {
        throw ApiException(
          tr(
            'GitHub 匿名请求限流冷却中，稍后再试',
            'GitHub anonymous request current limit is cooling down, try again later',
          ),
          statusCode: 403,
        );
      }
    }
    final url =
        '${_github}search/repositories'
        '?q=${Uri.encodeQueryComponent(query)}'
        '&sort=$sort&order=desc&per_page=$perPage&page=$page';
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            wrap == null ? url : wrap(url),
            timeout: viaMirror
                ? const Duration(seconds: 12)
                : const Duration(seconds: 25),
          ),
        ),
      );
      // 镜像可能返回 HTML 错误页：无 items 字段按失败处理，继续切下一个。
      if (o['items'] is! List)
        throw ApiException(
          tr(
            '镜像返回的数据格式异常',
            'The data format returned by the mirror is abnormal',
          ),
        );
      return (
        items: _toGithubRepos(o['items']),
        total: safeInt(o['total_count']),
        source: viaMirror ? 'mirror' : 'github',
      );
    } on ApiException catch (e) {
      if (!viaMirror && (e.statusCode == 403 || e.statusCode == 429)) {
        _ghCooldownUntil = DateTime.now().add(const Duration(seconds: 60));
      }
      rethrow;
    }
  }

  Future<List<Repo>> _githubSearchRepos(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
  }) async => (await _githubSearchPage(
    query,
    page: page,
    sort: sort,
    perPage: perPage,
  )).items;

  /// 开发者旗下仓库：GitHub 匿名 users/{owner}/repos（特殊优化，
  /// 搜开发者名直达其全部仓库）；直连失败切镜像链（搜索镜像开关控制）。
  Future<List<Repo>> ownerRepos(
    String owner, {
    bool searchMirror = true,
    String preferredMirrorTemplate = '',
  }) async {
    final url =
        '${_github}users/${Uri.encodeComponent(owner)}/repos'
        '?per_page=100&sort=updated';
    Object? decoded;
    try {
      decoded = _decode(await _getText(url));
      if (decoded is! List)
        throw ApiException(
          tr(
            '服务器返回的数据格式异常',
            'The data format returned by the server is abnormal',
          ),
        );
    } on ApiException {
      if (!searchMirror) rethrow;
      ApiException? last;
      for (final mirror in searchMirrorCandidates(
        preferredTemplate: preferredMirrorTemplate,
      )) {
        try {
          final d = _decode(
            await _getText(
              mirror.apply(url),
              timeout: const Duration(seconds: 12),
            ),
          );
          if (d is List) {
            decoded = d;
            break;
          }
        } on ApiException catch (e) {
          last = e;
        }
      }
      if (decoded == null)
        throw last ?? ApiException(tr('镜像不可用', 'Mirror is not available'));
    }
    final items = _toGithubRepos(decoded);
    int rank(Repo r) => r.hasIosInstaller ? 0 : (r.installerUnknown ? 1 : 2);
    items.sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : b.stars.compareTo(a.stars);
    });
    return items;
  }

  // ---- 详情 / Release ----
  Future<Repo> repo(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    // 后端索引与 GitHub 官方并行拉、合并（见 mergeRepoFreshness）：
    // 只用后端会显示滞后的星标/简介，只用 GitHub 又缺下载量/
    // 最新版/安装包标记。一侧失败用另一侧，两侧都失败才抛错。
    Future<Repo?> attempt(Future<Repo> f) async {
      try {
        return await f;
      } on ApiException {
        return null;
      }
    }

    final backendFuture = attempt(() async {
      final repo = _parseBackendRepo(
        _mapOf(
          _decode(
            await _getText(
              '${_backend}repo/${Uri.encodeComponent(owner)}'
              '/${Uri.encodeComponent(name)}',
              timeout: timeout,
            ),
          ),
        ),
      );
      if (repo.fullName.toLowerCase() != '$owner/$name'.toLowerCase()) {
        throw ApiException(
          tr('后端仓库数据不完整', 'Backend repository data is incomplete'),
        );
      }
      return repo;
    }());
    final githubFuture = attempt(() async {
      final repo = _parseGithubRepo(
        _mapOf(
          _decode(await _getText(_repoPath(owner, name), timeout: timeout)),
        ),
      );
      // 与后端侧同口径校验：加速/代理串话或仓库改名重定向时
      // fullName 与所求不一致，整侧丢弃只用后端，不把别仓的
      // 星标/简介合并进来冒充本仓（大小写差异不算不一致）。
      if (repo.fullName.toLowerCase() != '$owner/$name'.toLowerCase()) {
        throw ApiException(
          tr('GitHub 仓库数据不完整', 'GitHub repository data is incomplete'),
        );
      }
      return repo;
    }());
    final results = await Future.wait([backendFuture, githubFuture]);
    if (results[0] == null && results[1] == null) {
      throw ApiException(tr('仓库数据加载失败', 'Failed to load repository data'));
    }
    return mergeRepoFreshness(results[0], results[1]);
  }

  Future<List<Release>> releases(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    // GitHub 官方为准：后端索引滞后时最新版/下载量停在旧值。
    // 官方成功即用（空列表也是真空，不拿后端旧列表复活已删
    // 版本）；官方失败（限流/断网）才退后端索引兜底。
    // 两侧同上限 releasesPerPage=100。
    try {
      return await _githubReleases(owner, name, timeout: timeout);
    } on ApiException {
      final text = await _getText(
        '$_backend${backendReleasesPath(owner, name)}',
        timeout: timeout,
      );
      return _toReleases(_decode(text));
    }
  }

  /// 直连 GitHub 官方 API 查 Release（自更新用：后端索引可能滞后新仓库）。
  Future<List<Release>> githubReleases(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
  }) => _githubReleases(owner, name, timeout: timeout);

  // ---- 仓库探索：分支 / Fork 主仓与同源分支 / 开源依赖 ----
  // 全部 GitHub 官方 API 匿名只读，不带 Token、不经后端/镜像；
  // 缓存 10 分钟过期，避免反复点开烧匿名配额（60 次/小时），
  // 也避免会话内永久显示旧分支/Fork 星标/依赖。
  static const _exploreCacheTtl = Duration(minutes: 10);
  final Map<String, ({DateTime at, List<RepoBranch> value})> _branchesCache =
      {};
  final Map<String, ({DateTime at, RepoForkNetwork value})> _forkNetworkCache =
      {};
  final Map<String, ({DateTime at, List<OpenSourceDep> value})> _depsCache = {};

  T? _freshExplore<T>(Map<String, ({DateTime at, T value})> cache, String key) {
    final hit = cache[key];
    if (hit == null) return null;
    if (DateTime.now().difference(hit.at) >= _exploreCacheTtl) {
      cache.remove(key);
      return null;
    }
    return hit.value;
  }

  void _putExplore<T>(
    Map<String, ({DateTime at, T value})> cache,
    String key,
    T value,
  ) {
    if (cache.length >= 50 && !cache.containsKey(key)) {
      cache.remove(cache.keys.first);
    }
    cache[key] = (at: DateTime.now(), value: value);
  }

  String _repoPath(String owner, String name) =>
      '${_github}repos/${Uri.encodeComponent(owner)}'
      '/${Uri.encodeComponent(name)}';

  /// 仓库全部分支（默认分支置顶；上限 100 条，超出如实只给前 100）。
  Future<List<RepoBranch>> repoBranches(
    String owner,
    String name, {
    String defaultBranch = '',
  }) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_branchesCache, key);
    if (cached != null) return cached;
    final text = await _getText(
      '${_repoPath(owner, name)}/branches?per_page=100',
    );
    final branches = parseBranches(_decode(text), defaultBranch: defaultBranch);
    _putExplore(_branchesCache, key, branches);
    return branches;
  }

  final Map<String, bool> _forkStatusCache = {};

  /// 核实仓库是否别人的分支：true 是 fork、false 本身就是主仓库、
  /// null 核实失败未知。详情页据此决定是否显示「主仓库与其他分支」
  /// 入口——主仓库不显示（lhj 定版）；结果会话内缓存，
  /// 与 Fork 网络共用同一份判定，不重复烧匿名配额。
  Future<bool?> repoIsFork(String owner, String name) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached =
        _forkStatusCache[key] ?? _freshExplore(_forkNetworkCache, key)?.isFork;
    if (cached != null) return cached;
    try {
      final detail = _mapOf(_decode(await _getText(_repoPath(owner, name))));
      if (detail['fork'] is! bool) return null;
      final isFork = safeBool(detail['fork']);
      if (_forkStatusCache.length >= 50) {
        _forkStatusCache.remove(_forkStatusCache.keys.first);
      }
      _forkStatusCache[key] = isFork;
      return isFork;
    } on ApiException {
      return null;
    }
  }

  /// Fork 网络：是否别人的分支、直接主仓 parent、源头主仓 source、
  /// 同源其他分支（forks 按星标序取前 30，总数真显示）。
  Future<RepoForkNetwork> repoForkNetwork(String owner, String name) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_forkNetworkCache, key);
    if (cached != null) return cached;
    final detail = _mapOf(_decode(await _getText(_repoPath(owner, name))));
    Repo? parseOrNull(Object? raw) {
      final map = safeMap(raw);
      if (map == null || safeStr(map['full_name']).isEmpty) return null;
      return _parseGithubRepo(map);
    }

    final isFork = safeBool(detail['fork']);
    _forkStatusCache[key] = isFork;
    final parent = parseOrNull(detail['parent']);
    final source = parseOrNull(detail['source']);
    // 其他分支看源头主仓的 forks（本仓是 fork 时同源全集在 source 下，
    // 本仓自己的 forks 只是它的下级）；非 fork 看本仓 forks。
    final forksBase = (isFork && source != null) ? source : null;
    var forks = const <Repo>[];
    var forksTotal = safeInt(detail['forks_count']);
    try {
      final baseOwner = forksBase?.owner ?? owner;
      final baseName = forksBase?.repoName ?? name;
      if (forksBase != null) forksTotal = forksBase.forks;
      final text = await _getText(
        '${_repoPath(baseOwner, baseName)}/forks?sort=stargazers&per_page=30',
      );
      final raw = _decode(text);
      forks = (raw is List ? raw : const [])
          .map(safeMap)
          .whereType<Map<String, dynamic>>()
          .map(_parseGithubRepo)
          .where(
            (r) => r.fullName.contains('/') && r.fullName.toLowerCase() != key,
          )
          .toList();
    } on ApiException {
      // forks 列表失败不拖垮主仓信息：parent/source 照常给，
      // 列表为空由 UI 如实标注加载失败可重试（不缓存半成品）。
      if (parent == null && source == null && !isFork) rethrow;
      return RepoForkNetwork(
        isFork: isFork,
        parent: parent,
        source: source,
        forksTotal: forksTotal,
      );
    }
    final network = RepoForkNetwork(
      isFork: isFork,
      parent: parent,
      source: source,
      forks: forks,
      forksTotal: forksTotal,
    );
    _putExplore(_forkNetworkCache, key, network);
    return network;
  }

  /// 用到的开源项目：优先 GitHub 依赖图 SBOM（真依赖全集+许可证），
  /// 不可用（未开依赖图/匿名无权限）时回退解析根目录常见清单文件。
  /// 两条路都拿不到返回空列表，UI 如实说未识别到，不编造。
  Future<List<OpenSourceDep>> openSourceDeps(String owner, String name) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_depsCache, key);
    if (cached != null) return cached;
    var deps = const <OpenSourceDep>[];
    try {
      final text = await _getText(
        '${_repoPath(owner, name)}/dependency-graph/sbom',
      );
      deps = parseSbomDeps(_decode(text), selfFullName: '$owner/$name');
    } on ApiException {
      deps = const [];
    }
    if (deps.isEmpty) {
      // 清单回退：逐个试常见文件，404 跳过；合并多清单（如
      // pubspec + gradle 并存的iOS 工程），同名去重保留先到。
      final merged = <OpenSourceDep>[];
      final seen = <String>{};
      for (final file in manifestFiles) {
        try {
          final path = file.split('/').map(Uri.encodeComponent).join('/');
          final text = await _getText(
            '${_repoPath(owner, name)}/contents/$path',
          );
          final map = _mapOf(_decode(text));
          final encoded = safeStr(map['content']).replaceAll(RegExp(r'\s'), '');
          if (encoded.isEmpty) continue;
          final content = utf8.decode(
            base64Decode(encoded),
            allowMalformed: true,
          );
          for (final dep in parseManifestDeps(file, content)) {
            if (seen.add('${dep.ecosystem}|${dep.name.toLowerCase()}')) {
              merged.add(dep);
            }
          }
        } on ApiException {
          continue;
        } catch (_) {
          continue;
        }
      }
      merged.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      deps = merged;
    }
    if (deps.isNotEmpty) {
      _putExplore(_depsCache, key, deps);
    }
    return deps;
  }

  /// 安装包核实缓存：fullName 小写 → 是否确认有 IPA/TIPA
  /// （10 分钟过期，新版刚加包时不被旧的「没有」长期误杀）。
  final Map<String, ({DateTime at, bool value})> _installerVerified = {};

  /// 真核实仓库是否有 iOS 安装包：查 Release 资产里有没有 .ipa/.tipa。
  /// 搜索「有 iOS 安装包」筛选对未知条目逐个调用，核实失败按没有
  /// 处理（不冒充有），结果缓存避免重复烧配额。
  Future<bool> verifyIosInstaller(String owner, String name) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_installerVerified, key);
    if (cached != null) return cached;
    var has = false;
    try {
      final rels = await releases(owner, name);
      has = rels.any((r) => r.ipaAssets.isNotEmpty);
    } on ApiException {
      // 核实失败（断网/限流）不缓存，下次开筛选可重试，
      // 不把失败永久误杀成「没有安装包」。
      return false;
    }
    if (_installerVerified.length >= 200 &&
        !_installerVerified.containsKey(key)) {
      _installerVerified.remove(_installerVerified.keys.first);
    }
    _installerVerified[key] = (at: DateTime.now(), value: has);
    return has;
  }

  Future<List<Release>> _githubReleases(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    final text = await _getText(
      '$_github${githubReleasesPath(owner, name)}',
      timeout: timeout,
    );
    return _toReleases(_decode(text));
  }

  // ---- 已装自动识别（上游 external-match，匿名；不带 Token） ----
  /// 把一批已装应用（包名+名称+签名指纹+安装来源）发给上游后端匹配仓库。
  /// 调用方负责分批（每批 ≤25）与隐私开关；这里只发请求、解析结果。
  Future<Map<String, List<MatchCandidate>>> externalMatch(
    List<InstalledApp> candidates,
  ) async {
    if (candidates.isEmpty) return {};
    try {
      return await _externalMatchOnce(candidates);
    } on ApiException catch (e) {
      if (e.statusCode != 400) rethrow;
      // 400 是请求内容问题：先去掉全部可选字段重试；仍 400 就二分隔离，
      // 单个坏应用只让自己未识别，不拖垮整批。
      try {
        return await _externalMatchOnce(candidates, stripped: true);
      } on ApiException catch (e2) {
        if (e2.statusCode != 400) rethrow;
        if (candidates.length == 1) {
          return {candidates.first.packageName: const []};
        }
        final mid = candidates.length ~/ 2;
        final left = await externalMatch(candidates.sublist(0, mid));
        final right = await externalMatch(candidates.sublist(mid));
        return {...left, ...right};
      }
    }
  }

  Future<Map<String, List<MatchCandidate>>> _externalMatchOnce(
    List<InstalledApp> candidates, {
    bool stripped = false,
  }) async {
    final body = jsonEncode(
      buildExternalMatchBody(candidates, stripped: stripped),
    );
    final text = await _postJson('${_backend}external-match', body);
    final o = _mapOf(_decode(text));
    final result = <String, List<MatchCandidate>>{};
    final matches = o['matches'];
    if (matches is! List) return result;
    for (final entry in matches) {
      final entryMap = safeMap(entry);
      if (entryMap == null) continue;
      final pkg = safeStr(entryMap['packageName']);
      if (pkg.isEmpty) continue;
      final rawCandidates = entryMap['candidates'];
      final list =
          (rawCandidates is List ? rawCandidates : const [])
              .map(safeMap)
              .whereType<Map<String, dynamic>>()
              .map(
                // 后端候选若带下载量/版本等字段直接用（多种键名兼容）；
                // 没带保持空/0，由识别补拉仓库/Release 填充，不编造。
                (c) => MatchCandidate(
                  owner: safeStr(c['owner']),
                  repo: safeStr(c['repo']),
                  confidence: safeDouble(c['confidence']),
                  source: safeStr(c['source']),
                  stars: safeInt(
                    c['stars'] ?? c['stargazersCount'] ?? c['stargazers_count'],
                  ),
                  description: safeStr(c['description']),
                  downloads: safeInt(
                    c['downloads'] ?? c['downloadCount'] ?? c['download_count'],
                  ),
                  latestTag: safeStr(
                    c['latestTag'] ?? c['latestReleaseTag'] ?? c['latest_tag'],
                  ),
                  historyTags: safeStrList(
                    c['historyTags'] ?? c['releaseTags'] ?? c['tags'],
                  ).take(20).toList(),
                  releaseNames: safeStrList(c['releaseNames'])
                      .take(20)
                      .toList(),
                  assetNames: safeStrList(c['assetNames']).take(40).toList(),
                ),
              )
              .where((c) => c.owner.isNotEmpty && c.repo.isNotEmpty)
              .toList()
            ..sort((a, b) => b.confidence.compareTo(a.confidence));
      result[pkg] = list;
    }
    return result;
  }

  Future<String> _postJson(String url, String json) async {
    // 识别专用连接：不设 connectionTimeout、请求/读取也不设超时
    // （lhj 定版），等服务端返回为止；不与其它请求共用带超时的连接。
    final client = HttpClient()..userAgent = userAgent;
    try {
      final request = await client.postUrl(Uri.parse(url));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      request.write(json);
      // 识别不设超时（lhj 定版）：等服务端返回为止，不中途掐断。
      final response = await request.close();
      final text = await _readBounded(response);
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw ApiException(
          response.statusCode == 403 || response.statusCode == 429
              ? tr(
                  '识别请求过于频繁或被限流（HTTP ${response.statusCode}），稍后再试',
                  'Identify that the request is too frequent or is restricted (HTTP ${response.statusCode}), try again later',
                )
              : tr(
                  '识别服务返回 HTTP ${response.statusCode}',
                  'Identification service returned HTTP ${response.statusCode}',
                ),
          statusCode: response.statusCode,
        );
      }
      return text;
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException(
        tr('识别网络连接失败：$e', 'Failed to identify network connection: $e'),
      );
    } finally {
      client.close();
    }
  }

  // ---- 镜像 ----
  /// 镜像全量目录：内置目录（含各国适配备注）按用户优先级排序，
  /// 后端 mirrors/list 只用来刷新探活状态与补充目录外镜像；
  /// 后端拉不到也返回内置目录，不阻断下载/搜索。
  Future<List<Mirror>> mirrors() {
    // 10 分钟 TTL 缓存：下载前不再串行等后端列表（旧实现
    // 每次下载真发请求，后端慢时最长干等才开始下）。
    if (_mirrorCache.isNotEmpty &&
        _mirrorCacheAt != null &&
        DateTime.now().difference(_mirrorCacheAt!) <
            const Duration(minutes: 10)) {
      return Future.value(_buildMirrorList(_mirrorCache));
    }
    // 失败负缓存 90 秒：窗口内不重试后端，直接内置目录
    // （旧探活状态还在就继续带，不因一次失败全清）。
    final failedAt = _mirrorFailedAt;
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _mirrorNegativeTtl) {
      return Future.value(_buildMirrorList(_mirrorCache));
    }
    // 在途合并：并发调用共用同一请求，不重复打后端。
    final inFlight = _mirrorsInFlight;
    if (inFlight != null) return inFlight;
    final future = _fetchMirrors();
    _mirrorsInFlight = future;
    return future.whenComplete(() {
      if (identical(_mirrorsInFlight, future)) _mirrorsInFlight = null;
    });
  }

  Future<List<Mirror>> _fetchMirrors() async {
    var backend = const <Mirror>[];
    try {
      mirrorsBackendFetchCount++;
      final o = _mapOf(_decode(await _getText('${_backend}mirrors/list')));
      final raw = o['mirrors'];
      if (raw is List) {
        backend = raw
            .map(safeMap)
            .whereType<Map<String, dynamic>>()
            .map(
              (m) => Mirror(
                id: safeStr(m['id']),
                name: safeStr(m['name']),
                urlTemplate: safeStr(m['url_template']),
                type: safeStr(m['type']),
                status: safeStr(m['status']),
              ),
            )
            .where(
              (m) =>
                  m.urlTemplate.startsWith('https://') ||
                  m.urlTemplate.startsWith('http://'),
            )
            .toList();
      }
    } on ApiException {
      // 后端镜像列表拿不到：用内置目录，探活状态未知/沿用旧的。
    }
    if (backend.isNotEmpty) {
      _mirrorCache = backend;
      _mirrorCacheAt = DateTime.now();
      _mirrorFailedAt = null;
      return _buildMirrorList(backend);
    }
    // 失败或空列表都进负缓存：90 秒内不再重试（见 mirrors）。
    _mirrorFailedAt = DateTime.now();
    return _buildMirrorList(_mirrorCache);
  }

  List<Mirror> _buildMirrorList(List<Mirror> backend) {
    final statusById = {for (final m in backend) m.id: m};
    final orderedIds = [
      ..._mirrorOrder.where(defaultMirrorOrder.contains),
      ...defaultMirrorOrder.where((id) => !_mirrorOrder.contains(id)),
    ];
    final out = <Mirror>[
      for (final id in orderedIds)
        if (mirrorById(id) != null)
          mirrorById(id)!.copyWith(
            status: statusById[id]?.status ?? mirrorById(id)!.status,
            type: statusById[id]?.type ?? mirrorById(id)!.type,
          ),
    ];
    // 后端有、目录没有的镜像补在后面（只收 https，见
    // backendSupplementaryMirrors；备注标明来源）。
    out.addAll(
      backendSupplementaryMirrors(
        backend,
        existingTemplates: {for (final e in out) e.urlTemplate},
      ),
    );
    return out;
  }

  // ---- 下载（多线程分片引擎，见 downloader.dart） ----
  /// [urls] 按优先级尝试（镜像→其他镜像→直连），[cancelToken] 可取消。
  Future<File> download(
    List<String> urls,
    File dest, {
    int expectedSize = 0,
    String expectedDigest = '',
    int connections = 4,
    DownloadCancelToken? cancelToken,
    required DownloadProgress onProgress,
  }) async {
    try {
      return await DownloadEngine(userAgent: userAgent).download(
        urls,
        dest,
        expectedSize: expectedSize,
        expectedDigest: expectedDigest,
        connections: connections,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on DownloadCancelledException {
      rethrow;
    } on DownloadException catch (e) {
      throw ApiException(e.message, connectionFailure: e.connectionFailure);
    } catch (e) {
      throw ApiException(humanizeDownloadError(e));
    }
  }

  // ---- 解析（全部安全解析） ----
  /// 解析即去重（fullName 小写）+ 截断：重复 ValueKey 会让
  /// 列表构建异常灰屏，超长结果整段构建卡顿/闪退。
  List<Repo> _dedupeRepos(Iterable<Repo> repos, {int cap = 100}) {
    final seen = <String>{};
    final out = <Repo>[];
    for (final repo in repos) {
      if (!repo.fullName.contains('/')) continue;
      if (!seen.add(repo.fullName.toLowerCase())) continue;
      out.add(repo);
      if (out.length >= cap) break;
    }
    return out;
  }

  List<Repo> _toRepos(Object? raw) => _dedupeRepos(
    (raw is List ? raw : const [])
        .map(safeMap)
        .whereType<Map<String, dynamic>>()
        .map(_parseBackendRepo),
  );

  List<Repo> _toGithubRepos(Object? raw) => _dedupeRepos(
    (raw is List ? raw : const [])
        .map(safeMap)
        .whereType<Map<String, dynamic>>()
        .map(_parseGithubRepo),
  );

  Repo _parseBackendRepo(Map<String, dynamic> o) {
    final owner = safeMap(o['owner']);
    final license = safeMap(o['license']);
    var fullName = safeStr(o['fullName']);
    final ownerLogin = safeStr(owner?['login']);
    final name = safeStr(o['name']);
    if (!fullName.contains('/') && ownerLogin.isNotEmpty && name.isNotEmpty) {
      fullName = '$ownerLogin/$name';
    }
    final htmlUrl = safeStr(o['htmlUrl']);
    return Repo(
      id: safeInt(o['id']),
      name: name.isNotEmpty
          ? name
          : (fullName.contains('/') ? fullName.split('/').last : ''),
      fullName: fullName,
      ownerLogin: ownerLogin.isNotEmpty
          ? ownerLogin
          : (fullName.contains('/') ? fullName.split('/').first : ''),
      ownerAvatar: safeStr(owner?['avatarUrl']),
      description: safeStr(o['description']),
      htmlUrl: htmlUrl.isNotEmpty
          ? htmlUrl
          : (fullName.contains('/') ? 'https://github.com/$fullName' : ''),
      stars: safeInt(o['stargazersCount']),
      forks: safeInt(o['forksCount']),
      licenseName: safeStr(license?['spdxId']).isNotEmpty
          ? safeStr(license?['spdxId'])
          : safeStr(license?['name']),
      language: safeStr(o['language']),
      topics: safeStrList(o['topics']),
      latestTag: safeStr(o['latestReleaseTag']),
      latestDate: safeStr(o['latestReleaseDate']),
      downloadCount: safeInt(o['downloadCount']),
      defaultBranch: safeStr(o['defaultBranch']),
      createdAt: safeStr(o['createdAt']),
      updatedAt: safeStr(o['updatedAt']),
      pushedAt: safeStr(o['pushedAt']),
      openIssues: safeInt(o['openIssuesCount']),
      homepage: safeStr(o['homepage']),
      hasIosInstaller: safeBool(o['hasInstallersIos']),
      // 后端字段缺失/类型不对时标未知，筛选时核实 Release，
      // 不把「没给字段」冒充「没有安装包」。
      installerUnknown: o['hasInstallersIos'] is! bool,
      isFork: o['fork'] is bool
          ? safeBool(o['fork'])
          : (o['isFork'] is bool ? safeBool(o['isFork']) : null),
    );
  }

  Repo _parseGithubRepo(Map<String, dynamic> o) {
    final owner = safeMap(o['owner']);
    final license = safeMap(o['license']);
    var fullName = safeStr(o['full_name']);
    final ownerLogin = safeStr(owner?['login']);
    final name = safeStr(o['name']);
    if (!fullName.contains('/') && ownerLogin.isNotEmpty && name.isNotEmpty) {
      fullName = '$ownerLogin/$name';
    }
    final htmlUrl = safeStr(o['html_url']);
    return Repo(
      id: safeInt(o['id']),
      name: name.isNotEmpty
          ? name
          : (fullName.contains('/') ? fullName.split('/').last : ''),
      fullName: fullName,
      ownerLogin: ownerLogin.isNotEmpty
          ? ownerLogin
          : (fullName.contains('/') ? fullName.split('/').first : ''),
      ownerAvatar: safeStr(owner?['avatar_url']),
      description: safeStr(o['description']),
      htmlUrl: htmlUrl.isNotEmpty
          ? htmlUrl
          : (fullName.contains('/') ? 'https://github.com/$fullName' : ''),
      stars: safeInt(o['stargazers_count']),
      forks: safeInt(o['forks_count']),
      licenseName: safeStr(license?['spdx_id']).isNotEmpty
          ? safeStr(license?['spdx_id'])
          : safeStr(license?['name']),
      language: safeStr(o['language']),
      topics: safeStrList(o['topics']),
      defaultBranch: safeStr(o['default_branch']),
      createdAt: safeStr(o['created_at']),
      updatedAt: safeStr(o['updated_at']),
      pushedAt: safeStr(o['pushed_at']),
      openIssues: safeInt(o['open_issues_count']),
      homepage: safeStr(o['homepage']),
      // GitHub 搜索/列表无安装包字段：标未知，筛选不误杀（见 search_logic）。
      installerUnknown: true,
      isFork: o['fork'] is bool ? safeBool(o['fork']) : null,
    );
  }

  List<Release> _toReleases(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map((o) {
        final rawAssets = o['assets'];
        return Release(
          tag: safeStr(o['tag_name']),
          name: safeStr(o['name']),
          body: safeStr(o['body']),
          publishedAt: safeStr(o['published_at']),
          // 后端列表可能缺 prerelease 字段：tag 带 -preview/-beta
          // 等标签的按预发布处理，不把字段缺失冒充正式版
          // （自更新正式通道据此排除旧预览版）。
          prerelease:
              safeBool(o['prerelease']) ||
              isPrereleaseVersionTag(safeStr(o['tag_name'])),
          draft: safeBool(o['draft']),
          htmlUrl: safeStr(o['html_url']),
          assets: (rawAssets is List ? rawAssets : const [])
              .map(safeMap)
              .whereType<Map<String, dynamic>>()
              .map(
                (a) => ReleaseAsset(
                  name: safeStr(a['name']),
                  size: safeInt(a['size']),
                  url: safeStr(a['browser_download_url']),
                  contentType: safeStr(a['content_type']),
                  digest: safeStr(a['digest']),
                  updatedAt: safeStr(a['updated_at']).isNotEmpty
                      ? safeStr(a['updated_at'])
                      : safeStr(a['updatedAt']),
                  downloadCount: safeInt(
                    a['download_count'] ?? a['downloadCount'],
                  ),
                ),
              )
              .where((a) => a.name.isNotEmpty && a.url.isNotEmpty)
              .toList(),
        );
      })
      .where((r) => r.tag.isNotEmpty && !r.draft)
      .toList();
}
