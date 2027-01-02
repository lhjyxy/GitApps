// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 镜像 URL 改写与竞速评分纯逻辑（逐函数审阅见
/// REUSE-AUDIT-download.md）。
///
/// 与旧 mirrors.dart/accelerator.dart 的差别：无顶层
/// 全局可变表（延迟/吞吐/观察线计数全部由调用方以参数
/// 传入，状态归属清晰、可测）；无内置镜像目录数据
/// （151 条目录是需重新探活核实的数据资产，不在本批
/// 纯逻辑迁入范围）；改写只许作用于 GitHub https 地址，
/// 绝不把任意 URL/凭据送进第三方镜像。
library;

import 'dart:math' as math;

/// 一条镜像线路（旧 models.dart:Mirror 去 region/note/
/// type/status 展示字段，只留选线与改写所需）。
class MirrorRoute {
  const MirrorRoute({
    required this.id,
    required this.urlTemplate,
    this.name = '',
    this.supportsDownload = true,
    this.enabled = true,
  });

  final String id;
  final String name;

  /// 模板占位符：{url} 完整地址、{urlWithoutScheme}
  /// 去协议、{path} 路径+查询、{apiPath} 去
  /// api.github.com 前缀。合法性见 [isValidMirrorTemplate]。
  final String urlTemplate;
  final bool supportsDownload;
  final bool enabled;

  /// 改写下载地址；模板非法/命中黑名单/目标不是 GitHub
  /// https 地址时返回 null（调用方回退直连，不拼接
  /// 未校验形态）。旧 Mirror.apply 无校验直接拼接，
  /// 本批改 fail-closed。
  String? tryApply(String url) {
    if (!isValidMirrorTemplate(urlTemplate) ||
        isBannedMirrorTemplate(urlTemplate)) {
      return null;
    }
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https') return null;
    final host = uri.host.toLowerCase();
    final isGithub =
        host == 'github.com' ||
        host.endsWith('.github.com') ||
        host.endsWith('.githubusercontent.com');
    if (!isGithub) return null;
    final path = '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
    final apiPath = url.startsWith('https://api.github.com/')
        ? url.substring('https://api.github.com/'.length)
        : path.replaceFirst('/', '');
    return urlTemplate
        .replaceAll(
          '{urlWithoutScheme}',
          url.replaceFirst(RegExp(r'^https?://'), ''),
        )
        .replaceAll('{apiPath}', apiPath)
        .replaceAll('{path}', path)
        .replaceAll('{url}', url);
  }
}

/// 广告页伪装域名黑名单（旧 bannedMirrorHosts 保留）：
/// 永不入池，含任意子域，尾点/大小写归一，
/// notgitproxy.click 之类不误伤。
const bannedMirrorHosts = <String>{'gitproxy.click', 'ghproxy.cfd', 'ghpr.cc'};

bool isBannedMirrorHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  return bannedMirrorHosts.any((b) => h == b || h.endsWith('.$b'));
}

bool isBannedMirrorTemplate(String template) {
  final host = Uri.tryParse(template.trim())?.host ?? '';
  return isBannedMirrorHost(host);
}

/// 镜像模板合法性（旧 isValidMirrorTemplate 保留）：
/// 只认 https、主机非空、无 userinfo、无显式端口、
/// 无 fragment、无空白/控制字符、长度封顶；占位符
/// 只许已知四种且恰好一个；不得冒充 github.com 本身。
/// accelerator.dart 的 isValidAccelTemplate 更宽松
/// （无占位符拼接也放行），本批删去只用本口径。
bool isValidMirrorTemplate(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t.length > 512) return false;
  if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(t)) return false;
  const known = ['{urlWithoutScheme}', '{apiPath}', '{path}', '{url}'];
  var placeholders = 0;
  var rest = t;
  for (final ph in known) {
    placeholders += ph.allMatches(rest).length;
    rest = rest.replaceAll(ph, '');
  }
  if (placeholders != 1 || rest.contains('{') || rest.contains('}')) {
    return false;
  }
  final probe = t
      .replaceAll('{url}', 'https://github.com/')
      .replaceAll('{urlWithoutScheme}', 'github.com/')
      .replaceAll('{apiPath}', 'zen')
      .replaceAll('{path}', '/');
  final uri = Uri.tryParse(probe);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasFragment) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host == 'github.com' || host == 'api.github.com') return false;
  return true;
}

/// 镜像 id 合法性（旧 isValidBackendMirrorId 去全局目录
/// 依赖：与已知 id 集合冲突由调用方传 [knownIds] 判定）。
bool isValidMirrorId(String id, {Set<String> knownIds = const {}}) =>
    RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(id) &&
    !knownIds.contains(id);

/// 按用户顺序/启停解析可用线路（旧 resolveMirrors 去
/// 全局注册表与观察池全局计数）：[order] 在前、其余按
/// [routes] 原序补尾；禁用/未启用/不支持下载的跳过；
/// [unpromotedWatchIds] 中的观察线未转正不参与选线，
/// [includeUnpromotedWatch] 仅供探针名单显式放行。
List<MirrorRoute> resolveMirrorRoutes(
  List<MirrorRoute> routes, {
  List<String> order = const [],
  Set<String> disabledIds = const {},
  Set<String> unpromotedWatchIds = const {},
  bool includeUnpromotedWatch = false,
}) {
  final byId = <String, MirrorRoute>{};
  for (final route in routes) {
    byId.putIfAbsent(route.id, () => route);
  }
  final seen = <String>{};
  final out = <MirrorRoute>[];
  for (final id in [...order, for (final r in routes) r.id]) {
    if (!seen.add(id) || disabledIds.contains(id)) continue;
    final route = byId[id];
    if (route == null || !route.enabled || !route.supportsDownload) {
      continue;
    }
    if (!includeUnpromotedWatch && unpromotedWatchIds.contains(id)) {
      continue;
    }
    out.add(route);
  }
  return out;
}

/// 观察线转正判定（旧 isWatchPromoted 去全局计数表）：
/// 连续探活成功达 [watchPromoteStreak] 次才转正。
const watchPromoteStreak = 2;

bool isWatchPromoted({
  required bool isWatchPool,
  required int consecutiveProbeSuccesses,
}) => !isWatchPool || consecutiveProbeSuccesses >= watchPromoteStreak;

/// 小样本吞吐换算（旧 routeSampleThroughputBps 保留）：
/// 样本不足 2KB 或耗时非正返回 0（无样本）；耗时下限
/// 20ms 防天文数字，封顶 100MB/s。
int routeSampleThroughputBps({required int bytes, required Duration elapsed}) {
  if (bytes < 2048 || elapsed <= Duration.zero) return 0;
  final ms = math.max(elapsed.inMilliseconds, 20);
  final bps = bytes * 1000 ~/ ms;
  return bps > 100 * 1024 * 1024 ? 100 * 1024 * 1024 : bps;
}

/// 吞吐 EWMA 更新（旧 recordRouteThroughput 去全局表）：
/// α=0.5 与历史各占一半；非正样本不记，返回旧值。
int? ewmaThroughputBps(int? oldBps, int sampleBps) {
  if (sampleBps <= 0) return oldBps;
  return oldBps == null ? sampleBps : (oldBps + sampleBps) ~/ 2;
}

/// 线路延迟三档（旧 routeLatencyTier 保留）：测通 0 档、
/// 未测 1 档、测失败（负值）2 档。未测排在测失败前，
/// 才有机会进探针名单，不被已知死线挤出冻结。
int routeLatencyTier(int? latencyMs) =>
    latencyMs == null ? 1 : (latencyMs < 0 ? 2 : 0);

/// 线路综合评分（毫秒当量，越小越优先，旧 routeScoreMs
/// 保留）：延迟 + 吞吐粗档惩罚。吞吐 ≥512KB/s 不惩罚、
/// ≥128KB/s +150、≥64KB/s +400、更低 +1000；无样本
/// +300（未知不垫底也不冒充快线）。
int routeScoreMs(int latencyMs, int? throughputBps) {
  final penalty = switch (throughputBps) {
    null => 300,
    >= 512 * 1024 => 0,
    >= 128 * 1024 => 150,
    >= 64 * 1024 => 400,
    _ => 1000,
  };
  return latencyMs + penalty;
}

/// 两条线路综合比较（旧 compareRouteScore 保留）：先比
/// 三档，测通档内比评分；同档其余情形返回 0，
/// 调用方以原优先级稳定决胜。
int compareRouteScore(int? aLatency, int? bLatency, int? aBps, int? bBps) {
  final byTier = routeLatencyTier(aLatency)
      .compareTo(routeLatencyTier(bLatency));
  if (byTier != 0) return byTier;
  if (aLatency != null && bLatency != null && aLatency >= 0 && bLatency >= 0) {
    return routeScoreMs(aLatency, aBps).compareTo(routeScoreMs(bLatency, bBps));
  }
  return 0;
}

/// 按三档+吞吐评分稳定排序（旧 sortMirrorsByLatency 去
/// 全局延迟/吞吐表，改参数传入）。
List<MirrorRoute> sortRoutesByScore(
  List<MirrorRoute> routes, {
  Map<String, int> latencyMs = const {},
  Map<String, int> throughputBps = const {},
}) {
  final indexed = routes.indexed.toList();
  indexed.sort((a, b) {
    final byScore = compareRouteScore(
      latencyMs[a.$2.id],
      latencyMs[b.$2.id],
      throughputBps[a.$2.id],
      throughputBps[b.$2.id],
    );
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 镜像下载链接候选（旧 topMirrorDownloadLinks 改
/// fail-closed 改写）：按评分取前 [limit] 条，改写失败/
/// 与直链相同/互相重复的跳过，不带 Token。
List<({MirrorRoute route, String url, int? latencyMs})> topMirrorDownloadLinks(
  String assetUrl,
  List<MirrorRoute> routes, {
  Map<String, int> latencyMs = const {},
  Map<String, int> throughputBps = const {},
  int limit = 10,
}) {
  final seen = <String>{assetUrl};
  final out = <({MirrorRoute route, String url, int? latencyMs})>[];
  for (final route in sortRoutesByScore(
    routes,
    latencyMs: latencyMs,
    throughputBps: throughputBps,
  )) {
    if (!route.supportsDownload || !route.enabled) continue;
    final url = route.tryApply(assetUrl);
    if (url == null || !seen.add(url)) continue;
    out.add((route: route, url: url, latencyMs: latencyMs[route.id]));
    if (out.length >= limit) break;
  }
  return out;
}

/// 探针判通判据（旧 isRouteProbeSuccess 保留）：仅
/// 200/206 且非 text/html 才算通，HTML 错误页不冒充。
bool isRouteProbeSuccess(int statusCode, String? contentType) {
  if (statusCode != 200 && statusCode != 206) return false;
  final mime = (contentType ?? '').split(';').first.trim().toLowerCase();
  return mime != 'text/html';
}

/// 启动探针只测 Top 8（旧 startupProbeMirrors 保留，
/// 评分参数化）；手动测速传 full=true 全量。
const startupProbeTopN = 8;
const routeProbeConcurrency = 3;

List<MirrorRoute> startupProbeRoutes(
  List<MirrorRoute> routes, {
  Map<String, int> latencyMs = const {},
  Map<String, int> throughputBps = const {},
  bool full = false,
}) => full
    ? List.of(routes)
    : sortRoutesByScore(
        routes,
        latencyMs: latencyMs,
        throughputBps: throughputBps,
      ).take(startupProbeTopN).toList();

/// 探针内容校验（旧 isProbeFaviconContent 保留）：响应
/// 首字节须是 ICO/PNG/GIF/JPEG 魔数，广告/拦截页的
/// HTML 即使伪装 Content-Type 也判不可用。
bool isProbeFaviconContent(List<int> head) {
  if (head.length < 3) return false;
  if (head[0] == 0 && head[1] == 0 && head[2] == 1) return true;
  if (head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E) return true;
  if (head[0] == 0x47 && head[1] == 0x49 && head[2] == 0x46) return true;
  if (head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF) return true;
  return false;
}

/// 是否官方直连地址（旧 isDirectDownloadUrl 保留）。
bool isDirectDownloadUrl(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  return host == 'github.com' ||
      host.endsWith('.github.com') ||
      host.endsWith('.githubusercontent.com');
}

/// 强 ETag 归一（旧 strongEtagValue 保留）：弱 ETag
/// （W/ 前缀）与空值返回空——弱 ETag 只保证语义等价、
/// 字节可不同，不能锚定续传身份。
String strongEtagValue(String raw) {
  var etag = raw.trim();
  if (etag.startsWith('W/') || etag.startsWith('w/')) return '';
  if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
    etag = etag.substring(1, etag.length - 1);
  }
  return etag;
}

/// 竞速选线参数（旧定版保留）：直连+镜像共 10 条同时
/// 下 64KB 真实分片测速，限时 2 秒，最快做主力。
const raceLineCount = 10;
const raceChunkBytes = 64 * 1024;
const raceTimeout = Duration(milliseconds: 2000);

/// 竞速单节点实时进度（旧 RaceLineProgress 保留）。
class RaceLineProgress {
  const RaceLineProgress({
    required this.url,
    this.received = 0,
    this.failed = false,
    this.done = false,
  });
  final String url;
  final int received;
  final bool failed;
  final bool done;
  double get fraction => (received / raceChunkBytes).clamp(0.0, 1.0);
  RaceLineProgress copyWith({int? received, bool? failed, bool? done}) =>
      RaceLineProgress(
        url: url,
        received: received ?? this.received,
        failed: failed ?? this.failed,
        done: done ?? this.done,
      );
}

/// 竞速结果（旧 RaceResult；seedUsable 的 isApk 参数
/// 改为 requireZipHeader——Windows zip/msix 是 zip 容器，
/// exe 不查 PK 头，安卓假设删干净）。
class RaceResult {
  const RaceResult(
    this.url,
    this.bps,
    this.bytes, {
    this.rangeEnd = -1,
    this.rangeTotal = 0,
    this.statusCode = 0,
    this.etag = '',
  });
  final String url;
  final int bps;
  final List<int> bytes;
  final int rangeEnd;
  final int rangeTotal;
  final int statusCode;
  final String etag;

  /// seed 可否覆盖续传前缀：必须 206、Content-Range
  /// 覆盖全部 seed 字节、total 与期望一致（已知时）；
  /// 无 digest 时种子与探针强 ETag 必须一致锚定身份；
  /// [requireZipHeader] 时头两字节必须 PK。
  bool seedUsable({
    required int expectedSize,
    bool requireZipHeader = false,
    String expectedDigest = '',
    String probeEtag = '',
  }) {
    if (statusCode != 206 || bytes.isEmpty) return false;
    if (expectedDigest.trim().isEmpty) {
      final seedEtag = strongEtagValue(etag);
      final lineEtag = strongEtagValue(probeEtag);
      if (seedEtag.isEmpty || lineEtag.isEmpty || seedEtag != lineEtag) {
        return false;
      }
    }
    if (rangeEnd < bytes.length - 1) return false;
    if (expectedSize > 0 && rangeTotal > 0 && rangeTotal != expectedSize) {
      return false;
    }
    if (requireZipHeader &&
        (bytes.length < 2 || bytes[0] != 0x50 || bytes[1] != 0x4b)) {
      return false;
    }
    return true;
  }
}

/// 竞速结果排序：速度降序，同速保持原序（直连优先）。
List<RaceResult> rankRaceResults(List<RaceResult> results) {
  final indexed = results.indexed.toList();
  indexed.sort((a, b) {
    final c = b.$2.bps.compareTo(a.$2.bps);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 竞速后线路顺序：测速通过的按速度在前，未测/失败的
/// 保持原序在后作备选（池子不丢弃）。
List<String> reorderByRace(List<String> urls, List<RaceResult> results) {
  final ranked = rankRaceResults(results);
  final raced = {for (final r in ranked) r.url};
  return [
    for (final r in ranked) r.url,
    for (final u in urls)
      if (!raced.contains(u)) u,
  ];
}

/// 线路重排时平行表同步重排（旧 reorderParallelByUrls
/// 保留）：按 url 对位搬运，缺失补 fallback，防预期
/// 吞吐/延迟错位到别的线路。
List<T> reorderParallelByUrls<T>(
  List<String> oldUrls,
  List<String> newUrls,
  List<T> values,
  T fallback,
) {
  final byUrl = <String, T>{};
  for (var i = 0; i < oldUrls.length && i < values.length; i++) {
    byUrl.putIfAbsent(oldUrls[i], () => values[i]);
  }
  return [for (final u in newUrls) byUrl[u] ?? fallback];
}
