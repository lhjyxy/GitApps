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

export 'l10n.dart' show rateLimitRecoveryHint;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'accelerator.dart';
import 'downloader.dart';
import 'mirrors.dart';
import 'models.dart';
import 'network_qos.dart';
import 'repo_explore.dart';
import '../search/concept_dictionary.dart';
import '../search/github_query_builder.dart';
import '../search/translation_expander.dart';
import 'search_logic.dart';
import 'tag_taxonomy.dart';
import 'update_logic.dart';
import 'translate.dart';

class ApiException implements Exception {
  ApiException(
    this.message, {
    this.statusCode = 0,
    this.connectionFailure = false,
    this.cancelled = false,
    bool? rateLimited,
    this.rateLimitRemaining,
    this.rateLimitResetAt,
    // 429 语义即限流，任何构造点默认真；403 必须由响应头
    // 判定处显式标记（小改进 104：权限/地区型 403 不冒充
    // 限流，不进冷却、不停发其他线路）。
  }) : rateLimited = rateLimited ?? statusCode == 429;
  final String message;
  final int statusCode;

  /// 页面离开/查询作废的主动取消：不弹错、不重试、不记失败。
  final bool cancelled;

  /// 下载连接类失败：UI 可据此提供一键「镜像重试」。
  final bool connectionFailure;

  /// 是否真限流（429，或 403 且 x-ratelimit-remaining=0 /
  /// 带 retry-after）：只有真限流才进冷却、停发竞速线路。
  final bool rateLimited;

  /// 限流剩余次数（响应头 x-ratelimit-remaining，未知为 null）。
  final int? rateLimitRemaining;

  /// 限流预计恢复时刻（x-ratelimit-reset / retry-after 换算，
  /// 未知为 null）；文案与冷却时长据此明示（小改进 6）。
  final DateTime? rateLimitResetAt;
  @override
  String toString() => message;
}

/// 只有可能靠重试恢复的失败才进入等待：断网/握手中断/超时
/// （statusCode=0）、408 与 5xx。404/401/403 等确定性失败立即报，
/// 不让用户白等，也不反复打服务器。
bool isRetryableLoadFailure(ApiException e) =>
    !e.cancelled &&
    (e.statusCode == 0 || e.statusCode == 408 || e.statusCode >= 500);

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
/// manifest 线索解析（审计 P1，纯逻辑可单测）：只认裸
/// `owner/repo` 或主机精确等于 github.com 的 URL；
/// `evilgithub.com/o/r`、`github.com.evil.com/o/r`、
/// 子域仿冒一律不认，防仿冒主机线索把已装应用关联到
/// 攻击者仓库。返回 null 表示无可信线索。
({String owner, String repo})? manifestHintOwnerRepo(String raw) {
  final ownerRepo = RegExp(r'^([\w.-]{1,39})/([\w.-]{1,100})$');
  final hint = raw.trim();
  if (hint.isEmpty) return null;
  String? candidate;
  if (hint.contains('://') || hint.contains(':')) {
    final uri = Uri.tryParse(hint);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    candidate = uri.path.replaceFirst(RegExp(r'^/+'), '');
  } else if (hint.toLowerCase().startsWith('github.com/')) {
    candidate = hint.substring('github.com/'.length);
  } else if (hint.contains('.') && hint.split('/').first.contains('.')) {
    // 带域名形态但不是精确 github.com：仿冒主机，拒绝。
    return null;
  } else {
    candidate = hint;
  }
  candidate = candidate.split(RegExp(r'[?#]')).first;
  final m = ownerRepo.firstMatch(candidate);
  if (m == null) return null;
  final repo = m
      .group(2)!
      .replaceAll(RegExp(r'\.git$', caseSensitive: false), '');
  if (repo.isEmpty) return null;
  return (owner: m.group(1)!, repo: repo);
}

Map<String, dynamic> buildExternalMatchBody(
  List<InstalledApp> candidates, {
  bool stripped = false,
}) {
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
    'platform': 'android',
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
          if (!stripped && manifestHintOwnerRepo(app.manifestHint) != null)
            'manifestHint': {
              'owner': manifestHintOwnerRepo(app.manifestHint)!.owner,
              'repo': manifestHintOwnerRepo(app.manifestHint)!.repo,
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
  // 字段明确出现（哪怕真 0/null/空）以 GitHub 为准；字段缺失
  // 才回退后端旧值（审查 BUG-005）。presentFields 为空的旧构造
  // 路径退回原启发式：空/0 不覆盖后端真值。
  bool present(String f) => github.presentFields.contains(f);
  String pick(String f, String fresh, String stale) =>
      present(f) ? fresh : (fresh.isNotEmpty ? fresh : stale);
  int pickNum(String f, int fresh, int stale) =>
      present(f) ? fresh : (fresh > 0 ? fresh : (stale > 0 ? stale : 0));
  return backend.copyWith(
    description: pick('description', github.description, backend.description),
    ownerAvatar: pick('ownerAvatar', github.ownerAvatar, backend.ownerAvatar),
    stars: pickNum('stars', github.stars, backend.stars),
    forks: pickNum('forks', github.forks, backend.forks),
    licenseName: pick('licenseName', github.licenseName, backend.licenseName),
    language: pick('language', github.language, backend.language),
    topics: present('topics')
        ? github.topics
        : (github.topics.isNotEmpty ? github.topics : backend.topics),
    defaultBranch: pick(
      'defaultBranch',
      github.defaultBranch,
      backend.defaultBranch,
    ),
    updatedAt: pick('updatedAt', github.updatedAt, backend.updatedAt),
    pushedAt: pick('pushedAt', github.pushedAt, backend.pushedAt),
    openIssues: pickNum('openIssues', github.openIssues, backend.openIssues),
    homepage: pick('homepage', github.homepage, backend.homepage),
    isFork: github.isFork ?? backend.isFork,
    archived: github.archived ?? backend.archived,
  );
}

/// 作者仓库分页上限（每页 100，最多 1000 个，防限流烧配额）。
const int ownerReposMaxPages = 10;

/// 作者/组织仓库列表地址（审查 BUG-002/003 纯函数可单测）。
String ownerReposUrl(String owner, int page, {bool org = false}) =>
    'https://api.github.com/${org ? 'orgs' : 'users'}/'
    '${Uri.encodeComponent(owner)}/repos?per_page=100&sort=updated&page=$page';

/// 本页满 100 才可能有下一页。
bool ownerReposHasNextPage(int pageCount) => pageCount >= 100;

/// 后端补充镜像（纯逻辑可单测，审计 P0）：后端列表里目录
/// 没有的镜像须过 id/模板/黑名单（含子域）校验才补进目录，
/// 且默认观察——探活+内容校验连续通过才转正默认开选线。
List<Mirror> backendSupplementaryMirrors(
  List<Mirror> backend, {
  required Set<String> existingTemplates,
}) {
  final seenTemplates = {...existingTemplates};
  final seenIds = <String>{};
  final out = <Mirror>[];
  for (final m in backend) {
    // 审计 P0：后端不得注入任意补充镜像。id 形态/不冒充
    // 内置、模板 https+已知占位符恰一个、广告黑名单含
    // 子域永不入池、id/模板去重，任一不过即丢弃。
    if (!isValidBackendMirrorId(m.id) || !seenIds.add(m.id)) continue;
    if (!isValidMirrorTemplate(m.urlTemplate) ||
        isBannedMirrorTemplate(m.urlTemplate)) {
      continue;
    }
    if (!seenTemplates.add(m.urlTemplate)) continue;
    // 后端新增线路默认观察：登记观察池，未探活+内容校验
    // 连续通过转正前不参与选线（isWatchPromoted 门控），
    // 转正后才默认开。名称截断防超长/控制字符污染 UI。
    backendWatchMirrorIds.add(m.id);
    final cleanName = m.name.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '').trim();
    out.add(
      Mirror(
        id: m.id,
        name: cleanName.isEmpty
            ? m.id
            : (cleanName.length > 64 ? cleanName.substring(0, 64) : cleanName),
        urlTemplate: m.urlTemplate,
        type: m.type,
        status: const {'ok', 'down', 'unknown'}.contains(m.status)
            ? m.status
            : 'unknown',
        region: tr('后端列表（观察中）', 'Backend list (watching)'),
        note: tr(
          '上游后端镜像列表补充，探活与内容校验通过后自动启用',
          'Upstream backend mirror, enabled after probe and content checks pass',
        ),
        defaultEnabled: false,
      ),
    );
  }
  return out;
}

/// 匿名 API 真截止口径（找茬 P1-1 修复 + 慢网 A 档，
/// 交付说明须与此一致）：
/// 加速竞速时单线路总预算 [apiRouteBudgetCap] 8 秒（建连+
/// 响应头+读 body 共用一份，不再三阶段各给一份串行叠加），
/// 整个逻辑请求总截止 [apiTotalDeadline] 30 秒；非加速单
/// 请求总时限即调用方 timeout（默认 25 秒），同样三阶段
/// 共用一份。超时/竞速落败即 abort 本请求，真取消底层
/// 连接且不误杀共享连接池里同 host 的其他请求。响应 body
/// 上限 [apiMaxBodyBytes]，超限报错换下一条线路，不无限
/// 读入内存。
const apiRouteBudgetCap = Duration(seconds: 8);
const apiTotalDeadline = Duration(seconds: 30);
const apiMaxBodyBytes = 32 * 1024 * 1024;

/// 匿名 API 共享连接池空闲回收时长（beta34：30 秒→90 秒）：
/// 慢网下 DNS+TCP+TLS 握手贵，用户读详情/翻页停顿超过
/// 30 秒后下一请求又要付满握手；保留 90 秒提高 keep-alive
/// 复用。只改空闲回收，不改建连/请求超时与并发上限。
const apiSharedIdleTimeout = Duration(seconds: 90);

/// 匿名 GET 延迟竞速（hedged racing，慢网 A 档）：首选线路
/// 立即发，[apiHedgeDelay] 内无结果再并行发下一条，最多
/// [apiMaxRoutesInFlight] 条在途，先成功者胜、其余取消。
/// 只竞速本类匿名幂等 GET；登录/带 Token 流量在
/// github_auth.dart，永不进此竞速。
const apiHedgeDelay = Duration(milliseconds: 1400);
const apiMaxRoutesInFlight = 3;

/// 非 2xx 错误体排空上限：小错误体排空保连接复用，
/// 大错误页直接 abort 不拖时间、不占池。
const apiErrorDrainCapBytes = 64 * 1024;

/// 是否真限流（小改进 104，纯逻辑可单测）：429 恒为限流；
/// 403 只有响应头证明配额耗尽（x-ratelimit-remaining=0）
/// 或带 retry-after（GitHub 二级限流）才算限流。权限不足、
/// 私有仓库、地区/WAF 拒绝的 403 不算限流——换线路可能
/// 通，不进冷却、不停发竞速。
bool isRateLimitedResponse(
  int statusCode, {
  String? remaining,
  String? retryAfter,
}) =>
    statusCode == 429 ||
    (statusCode == 403 && (remaining == '0' || retryAfter != null));

/// 限流恢复时刻换算（纯逻辑可单测）：优先 x-ratelimit-reset
/// （epoch 秒），其次 retry-after（秒数；HTTP 日期形态不解析
/// 返回 null 不编造）。已过去的时刻原样返回，调用方按
/// 「已恢复」处理。
DateTime? rateLimitResetAt({
  String? resetEpochSeconds,
  String? retryAfter,
  DateTime? now,
}) {
  final reset = int.tryParse(resetEpochSeconds ?? '');
  if (reset != null && reset > 0) {
    return DateTime.fromMillisecondsSinceEpoch(reset * 1000);
  }
  final after = int.tryParse(retryAfter ?? '');
  if (after != null && after >= 0) {
    return (now ?? DateTime.now()).add(Duration(seconds: after));
  }
  return null;
}

/// 限流冷却截止（纯逻辑可单测）：按恢复时刻冷却，下限
/// 60 秒防立刻重撞，上限 10 分钟防 reset 太远把搜索锁死
/// （恢复前调用方走后端/镜像兜底）；无恢复时刻按 60 秒。
DateTime rateLimitCooldownUntil(DateTime? resetAt, {DateTime? now}) {
  final base = now ?? DateTime.now();
  final floor = base.add(const Duration(seconds: 60));
  if (resetAt == null || resetAt.isBefore(floor)) return floor;
  final cap = base.add(const Duration(minutes: 10));
  return resetAt.isAfter(cap) ? cap : resetAt;
}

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

/// HTTP 状态码如实提示（403 结合限流头区分，不一律说限流；
/// 真限流带剩余次数与恢复时刻，小改进 6/104）。
String apiStatusHint(int code, HttpHeaders headers) {
  if (code == 429 || code == 403) {
    final remaining = headers.value('x-ratelimit-remaining');
    final retryAfter = headers.value('retry-after');
    if (isRateLimitedResponse(
      code,
      remaining: remaining,
      retryAfter: retryAfter,
    )) {
      final resetAt = rateLimitResetAt(
        resetEpochSeconds: headers.value('x-ratelimit-reset'),
        retryAfter: retryAfter,
      );
      final left = int.tryParse(remaining ?? '');
      final leftHint = (left != null && left > 0)
          ? tr('，剩余 $left 次', ', $left requests left')
          : '';
      final recovery = rateLimitRecoveryHint(resetAt);
      return Api.instance.isLoggedIn
          ? tr(
              '已登录账号请求过于频繁被限流（HTTP $code）$leftHint$recovery，稍后再试',
              'Signed-in requests were throttled (HTTP $code)$leftHint$recovery; try again later',
            )
          : tr(
              '请求过于频繁被限流（HTTP $code）$leftHint$recovery，稍后再试；登录 GitHub 可提高额度',
              'Requests were throttled too frequently (HTTP $code)$leftHint$recovery; try again later, or sign in to GitHub for a higher limit',
            );
    }
    return Api.instance.isLoggedIn
        ? tr(
            '服务器拒绝了请求（HTTP 403），可能是权限或地区限制，可换线路再试',
            'The server rejected the request (HTTP 403), possibly due to permissions or region restrictions; try another route',
          )
        : tr(
            '服务器拒绝了请求（HTTP 403），可能是权限或地区限制，可换线路或登录后再试',
            'The server rejected the request (HTTP 403), possibly due to permissions or region restrictions; try another route or sign in',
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

/// 非 2xx 响应统一构造异常：文案走 [apiStatusHint]，限流
/// 判定/剩余/恢复时刻一并带上供行为层区分（小改进 104/6）。
ApiException apiExceptionForStatus(int code, HttpHeaders headers) {
  final remaining = headers.value('x-ratelimit-remaining');
  final retryAfter = headers.value('retry-after');
  final limited = isRateLimitedResponse(
    code,
    remaining: remaining,
    retryAfter: retryAfter,
  );
  return ApiException(
    apiStatusHint(code, headers),
    statusCode: code,
    rateLimited: limited,
    rateLimitRemaining: int.tryParse(remaining ?? ''),
    rateLimitResetAt: limited
        ? rateLimitResetAt(
            resetEpochSeconds: headers.value('x-ratelimit-reset'),
            retryAfter: retryAfter,
          )
        : null,
  );
}

/// 网络类异常人话（小改进 103，纯逻辑可单测）：原始异常
/// 不拼进 message 糊脸，按类型给可懂原因+下一步。
String networkFailureHint(Object e) {
  final s = '$e';
  if (e is HandshakeException ||
      s.contains('CERTIFICATE') ||
      s.contains('Tls')) {
    return tr(
      '网络连接被中断，可能是网络不稳定或被拦截。换个网络或稍后再试',
      'Connection interrupted — unstable network or blocked. Try another network or retry later',
    );
  }
  if (e is SocketException ||
      s.contains('Failed host lookup') ||
      s.contains('Connection refused') ||
      s.contains('Network is unreachable')) {
    return tr(
      '连不上服务器，请检查网络（Wi-Fi/移动数据）后重试',
      'Cannot reach the server. Check your connection and retry',
    );
  }
  if (e is TimeoutException || s.contains('timed out')) {
    return tr(
      '请求超时，网络可能较慢。稍后再试，或开启镜像加速',
      'Request timed out. Retry later, or enable a mirror for speed',
    );
  }
  if (e is FormatException) {
    return tr(
      '服务器返回的数据格式异常，稍后再试',
      'The server returned malformed data; try again later',
    );
  }
  return tr(
    '网络连接失败，请检查网络后重试',
    'Network connection failed. Check your connection and retry',
  );
}

/// 单请求取消句柄：竞速落败/超时时 abort 底层请求，
/// 共享连接池里其他请求不受影响。建连阶段（getUrl 尚未
/// 返回、request 还不存在）取消同样有效：句柄先记下取消
/// 状态，getUrl 一返回就立即 abort，不占连接池。
class HttpCancelToken {
  bool _cancelled = false;

  /// 一个令牌可绑多个在途请求（详情页 repo+releases 共用
  /// 页面令牌）：旧实现只记最后一个 abort，页面离开时
  /// 先发的请求取消不掉、继续占慢网带宽。现全部登记。
  final List<void Function()> _aborts = [];
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final abort in List.of(_aborts)) {
      try {
        abort();
      } catch (_) {}
    }
    _aborts.clear();
  }

  /// 取消回调登记（合并器/竞速停发用）：已取消立即执行。
  /// 返回注销函数：请求正常完成/脱离后必须注销，否则同一
  /// 页面令牌绑的回调只增不减（闭包泄漏，迟到取消还会
  /// 误触发已完成请求的清理）。
  void Function() onCancel(void Function() callback) => _register(callback);

  void Function() _register(void Function() abort) {
    if (_cancelled) {
      abort();
      return () {};
    }
    _aborts.add(abort);
    return () => _aborts.remove(abort);
  }

  /// 当前登记的取消回调数（完成注销回归测试用）。
  @visibleForTesting
  int get debugCallbackCount => _aborts.length;
}

/// 取消错误（页面离开/查询作废）：statusCode=0 但语义确定，
/// 调用方据此不弹错、不重试；与真网络失败区分靠 [isCancelled]。
ApiException cancelledApiException() =>
    ApiException(tr('请求已取消', 'Request canceled'), cancelled: true);

bool isCancelledApiError(Object e) => e is ApiException && e.cancelled;

/// 同 URL 在途请求合并（coalescing，大陆慢网零风险小项）：
/// 同 key 并发只发一份底层请求，订阅者共享结果；单个订阅者
/// 取消/等待超时只脱离自己，最后一个订阅者离开才取消底层
/// （不误杀其他页面/预加载还在等的同一请求）。底层自带
/// 超时（调用方 timeout/竞速总截止），订阅者等待另有
/// [waitTimeout] 封顶：超时脱离抛超时错，调用方走原有
/// 失败/重试路径，不无限挂在合并队列里。结果不缓存，
/// 完成即出表，顺序重试照常真发新请求。
class CoalescedRequests {
  final Map<String, _CoalescedEntry> _entries = {};

  @visibleForTesting
  int get inFlightCount => _entries.length;

  Future<String> run(
    String key,
    Future<String> Function(HttpCancelToken token) start, {
    HttpCancelToken? cancelToken,
    Duration? waitTimeout,
  }) async {
    if (cancelToken?.isCancelled ?? false) throw cancelledApiException();
    var entry = _entries[key];
    if (entry == null) {
      final token = HttpCancelToken();
      final Future<String> future;
      try {
        future = start(token);
      } catch (e) {
        return Future.error(e);
      }
      entry = _CoalescedEntry(token, future);
      _entries[key] = entry;
      // 完成即出表；错误在此吞一份防无人订阅时未处理异常
      // （订阅者各自从 entry.future 拿到同一错误）。
      future.then(
        (_) => _forget(key, entry!),
        onError: (_) => _forget(key, entry!),
      );
    }
    final joined = entry;
    joined.subscribers++;
    final completer = Completer<String>();
    var detached = false;
    Timer? timer;
    void Function()? unregisterCancel;
    void detach(Object error) {
      if (detached || completer.isCompleted) return;
      detached = true;
      timer?.cancel();
      unregisterCancel?.call();
      joined.subscribers--;
      // 无人再等才真取消底层；还有订阅者则继续跑完共享。
      if (joined.subscribers <= 0 && !joined.done) {
        _forget(key, joined);
        joined.token.cancel();
      }
      completer.completeError(error);
    }

    unregisterCancel = cancelToken?.onCancel(
      () => detach(cancelledApiException()),
    );
    if (waitTimeout != null && waitTimeout > Duration.zero) {
      timer = Timer(
        waitTimeout,
        () =>
            detach(ApiException(tr('网络连接超时', 'Network connection timed out'))),
      );
    }
    joined.future.then(
      (value) {
        if (detached || completer.isCompleted) return;
        detached = true;
        timer?.cancel();
        unregisterCancel?.call();
        joined.subscribers--;
        completer.complete(value);
      },
      onError: (Object e) {
        if (detached || completer.isCompleted) return;
        detached = true;
        timer?.cancel();
        unregisterCancel?.call();
        joined.subscribers--;
        completer.completeError(e);
      },
    );
    return completer.future;
  }

  void _forget(String key, _CoalescedEntry entry) {
    entry.done = true;
    if (identical(_entries[key], entry)) _entries.remove(key);
  }
}

class _CoalescedEntry {
  _CoalescedEntry(this.token, this.future);
  final HttpCancelToken token;
  final Future<String> future;
  int subscribers = 0;
  bool done = false;
}

/// 匿名 API 共享连接池（慢网 A 档）：慢网下 DNS+TCP+TLS
/// 握手贵，跨请求复用 keep-alive 连接（按 host 分池由
/// HttpClient 内部完成）；旧实现每请求新建客户端并 force
/// close，握手成本每次付满、连接永不复用。UA 改逐请求
/// 头设置，不再绑在客户端上。
final HttpClient _sharedApiClient = HttpClient()
  ..connectionTimeout = const Duration(seconds: 10)
  ..idleTimeout = apiSharedIdleTimeout
  ..maxConnectionsPerHost = 6;

/// 排空小错误体保连接复用；已知/实际超过上限的大错误页
/// 立即 abort（取消订阅断连接），不拖时间。排空本身的
/// 异常一律吞掉，状态码错误才是要报的结论。
Future<void> _drainErrorBody(
  HttpClientResponse response,
  void Function() abortRequest,
) async {
  if (response.contentLength > apiErrorDrainCapBytes) {
    abortRequest();
    // 未监听的响应直接取消订阅，断开连接不回池。
    await response.listen((_) {}).cancel().catchError((_) {});
    return;
  }
  var drained = 0;
  try {
    await for (final chunk in response) {
      drained += chunk.length;
      if (drained > apiErrorDrainCapBytes) {
        // 未知长度（chunked）的大错误页：超限即断，
        // 跳出 await for 会取消订阅、连接不回池。
        abortRequest();
        break;
      }
    }
  } catch (_) {
    // 排空失败连接自然不复用，不掩盖状态码结论。
  }
}

/// 单次 GET 文本（真截止+body 上限+共享连接池）：[timeout]
/// 是建连/响应头/读 body 三阶段共用的总预算，到期 abort
/// 本请求取消底层连接（共享池不断开）；[cancelToken] 取消
/// 同理，含建连阶段——getUrl 返回后若已超时/取消立即
/// abort 不占池。body 超过 [maxBytes] 立即 abort 报错
/// （statusCode=0，调用方换线），不把超大响应读进内存。
/// 非 2xx 小错误体排空保复用、大错误页 abort，按状态码报错。
Future<String> httpGetTextCapped(
  String url, {
  required Duration timeout,
  String serviceKey = '',
  int maxBytes = apiMaxBodyBytes,
  String userAgent = Api.userAgent,
  HttpCancelToken? cancelToken,
}) async {
  if (timeout <= Duration.zero) {
    throw ApiException(tr('网络连接超时', 'Network connection timed out'));
  }
  if (cancelToken?.isCancelled ?? false) {
    throw cancelledApiException();
  }
  HttpClientRequest? request;
  var expired = false;
  bool cancelled() => expired || (cancelToken?.isCancelled ?? false);
  void abortRequest() {
    try {
      request?.abort();
    } catch (_) {}
  }

  ApiException cancelError() => (cancelToken?.isCancelled ?? false)
      ? cancelledApiException()
      : ApiException(tr('网络连接失败', 'Network failed'));
  final unregisterCancel = cancelToken?._register(abortRequest);
  // 界面请求登记（仅计数）：下载永不限速吃满网速，
  // 前台请求照常发，界面后台加载另行让路（NetworkQoS）。
  NetworkQoS.uiBegin();
  try {
    return await () async {
      var current = Uri.parse(url);
      // 审计 P0：带 X-Accel-Key 的请求禁自动重定向——
      // HttpClient 自动跟随时会把自定义头原样带到重定向
      // 目标（跨 host 泄漏服务密钥）。手动跟随至多 5 跳，
      // 密钥只发首跳线路域名，重定向后一律剥离；本通道
      // 匿名，永不设置 Authorization。https 降级 http
      // 的重定向拒绝（明文泄漏路径/查询）。
      for (var hop = 0; hop <= 5; hop++) {
        request = await _sharedApiClient.getUrl(current);
        if (cancelled()) {
          abortRequest();
          throw cancelError();
        }
        request!.followRedirects = false;
        request!.headers.set(HttpHeaders.acceptHeader, 'application/json');
        request!.headers.set(HttpHeaders.userAgentHeader, userAgent);
        if (hop == 0 && serviceKey.isNotEmpty) {
          request!.headers.set('X-Accel-Key', serviceKey);
        }
        // 已登录带 Token 只认官方 host 本跳：镜像/后端 host 不同
        // 天然不带，重定向跨 host 下一跳自动剥离。四条件须同时
        // 成立——https（防 http 明文/降级）、host 精确
        // api.github.com、无端口（!hasPort，防同 host 异端口服务；
        // 显式 :443 被 Uri 归一化为默认端口、同源等价）、
        // 无 userInfo（防 user@host 形态混淆）；任一不满足不带。
        final authToken = Api.instance.authTokenProvider?.call() ?? '';
        if (current.scheme.toLowerCase() == 'https' &&
            current.host.toLowerCase() == 'api.github.com' &&
            !current.hasPort &&
            current.userInfo.isEmpty &&
            authToken.isNotEmpty) {
          request!.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $authToken',
          );
        }
        final response = await request!.close();
        if (cancelled()) {
          abortRequest();
          await response.listen((_) {}).cancel().catchError((_) {});
          throw cancelError();
        }
        if (response.statusCode >= 300 && response.statusCode < 400) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await _drainErrorBody(response, abortRequest);
          if (location == null || location.isEmpty || hop == 5) {
            throw apiExceptionForStatus(response.statusCode, response.headers);
          }
          final next = current.resolve(location);
          if ((next.scheme != 'https' && next.scheme != 'http') ||
              next.host.isEmpty ||
              (current.scheme == 'https' && next.scheme == 'http')) {
            throw ApiException(
              tr('重定向目标不安全，已中断', 'Unsafe redirect target, aborted'),
              statusCode: response.statusCode,
            );
          }
          current = next;
          continue;
        }
        if (response.statusCode < 200 || response.statusCode > 299) {
          await _drainErrorBody(response, abortRequest);
          throw apiExceptionForStatus(response.statusCode, response.headers);
        }
        if (response.contentLength > maxBytes) {
          abortRequest();
          await response.listen((_) {}).cancel().catchError((_) {});
          throw ApiException(
            tr('服务器返回的数据过大，已中断', 'Server response too large, aborted'),
          );
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          if (cancelled()) {
            abortRequest();
            throw cancelError();
          }
          bytes.addAll(chunk);
          if (bytes.length > maxBytes) {
            abortRequest();
            throw ApiException(
              tr('服务器返回的数据过大，已中断', 'Server response too large, aborted'),
            );
          }
        }
        return utf8.decode(bytes);
      }
      throw ApiException(tr('网络连接失败', 'Network failed'));
    }().timeout(
      timeout,
      onTimeout: () {
        expired = true;
        abortRequest();
        throw ApiException(tr('网络连接超时', 'Network connection timed out'));
      },
    );
  } on ApiException {
    rethrow;
  } catch (e) {
    throw ApiException(networkFailureHint(e));
  } finally {
    unregisterCancel?.call();
    NetworkQoS.uiEnd();
  }
}

/// API 尝试顺序重排（审计 P1，纯逻辑可单测）：按当前
/// 网络分桶延迟（effectiveRouteLatencyMs，桶优先回退
/// 全局）三档稳定排序；直连已测死（-1）时绝不排第一
/// ——有其它线路时剔除，只剩直连时才保留作最后尝试。
/// 手动指定线路保持首位，其余按分桶延迟排。
List<AccelRoute> orderApiAttemptRoutes(
  List<AccelRoute> routes, {
  String manualFirstId = '',
}) {
  if (routes.length <= 1) return List.of(routes);
  final indexed = routes.indexed.toList();
  indexed.sort((a, b) {
    if (manualFirstId.isNotEmpty) {
      if (a.$2.id == manualFirstId && b.$2.id != manualFirstId) return -1;
      if (b.$2.id == manualFirstId && a.$2.id != manualFirstId) return 1;
    }
    final byScore = compareRouteScore(
      effectiveRouteLatencyMs(a.$2.id),
      effectiveRouteLatencyMs(b.$2.id),
      routeThroughputBps[a.$2.id],
      routeThroughputBps[b.$2.id],
    );
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  var ordered = [for (final e in indexed) e.$2];
  final directDead = ordered.any(
    (r) => r.isDirect && (effectiveRouteLatencyMs(r.id) ?? 0) < 0,
  );
  if (directDead && ordered.any((r) => !r.isDirect)) {
    ordered = ordered.where((r) => !r.isDirect).toList();
  }
  return ordered;
}

/// 匿名 GET 延迟竞速（慢网 A 档，可单测）：[routes] 按
/// 尝试顺序，首线立即发，[hedgeDelay] 无结果发下一条，
/// 最多 [maxInFlight] 条在途；先成功者胜、其余取消。
/// 某线明确失败立即补发下一条（不空等 hedge 间隔）。
/// 任一线回真限流（429，或带限流头的 403）即停止新发、只等在途结果，
/// 不放大请求量。直连 404/401 是确定性结论立即定案
/// 并取消其余；代理的确定性错误码只淘汰该线、继续
/// 其他线（代理不支持 API 也回 404/401）。全部失败
/// 抛最后一次错误。
@visibleForTesting
Future<String> raceApiRoutes(
  List<AccelRoute> routes,
  Future<String> Function(AccelRoute route, HttpCancelToken token) attempt, {
  Duration hedgeDelay = apiHedgeDelay,
  int maxInFlight = apiMaxRoutesInFlight,
  HttpCancelToken? cancelToken,
}) {
  if (routes.isEmpty) {
    return Future.error(ApiException(tr('网络连接失败', 'Network failed')));
  }
  final completer = Completer<String>();
  final tokens = <HttpCancelToken>[];
  var started = 0;
  var inFlight = 0;
  var settled = false;
  var stopLaunching = false;
  Object? lastError;
  Timer? hedgeTimer;
  void Function()? unregisterCancel;

  void settleError() {
    if (settled) return;
    settled = true;
    hedgeTimer?.cancel();
    unregisterCancel?.call();
    completer.completeError(
      lastError ?? ApiException(tr('网络连接失败', 'Network failed')),
    );
  }

  void maybeSettleError() {
    if (inFlight == 0 && (stopLaunching || started >= routes.length)) {
      settleError();
    }
  }

  void launchNext() {
    if (settled || stopLaunching || started >= routes.length) return;
    if (cancelToken?.isCancelled ?? false) return;
    if (inFlight >= maxInFlight) return; // 某线失败腾位时再补发。
    final route = routes[started++];
    inFlight++;
    final token = HttpCancelToken();
    tokens.add(token);
    Future<String>.sync(() => attempt(route, token)).then(
      (text) {
        inFlight--;
        if (settled) return;
        settled = true;
        hedgeTimer?.cancel();
        unregisterCancel?.call();
        for (final t in tokens) {
          if (!identical(t, token)) t.cancel();
        }
        completer.complete(text);
      },
      onError: (Object e) {
        inFlight--;
        if (settled) return;
        lastError = e;
        // 只有直连的 404/401 才是确定性结论，立即定案；
        // 代理的确定性错误码一律换下一条（直连垫底）。
        if (route.isDirect &&
            e is ApiException &&
            (e.statusCode == 404 || e.statusCode == 401)) {
          for (final t in tokens) {
            t.cancel();
          }
          settleError();
          return;
        }
        if (e is ApiException && e.rateLimited) {
          // 真限流：停止新发，只等在途线路出结果。
          // 权限型 403 不在此列，照常补发其他线路（104）。
          stopLaunching = true;
          hedgeTimer?.cancel();
          maybeSettleError();
          return;
        }
        // 该线明确失败：立即补发下一条，不空等 hedge 间隔。
        launchNext();
        maybeSettleError();
      },
    );
    hedgeTimer?.cancel();
    if (!stopLaunching && started < routes.length) {
      hedgeTimer = Timer(hedgeDelay, launchNext);
    }
  }

  // 页面离开取消：停发新线路、取消全部在途线路，立即定案
  // 为取消错误，不等最慢一条线路超时（慢网下省整段等待）。
  unregisterCancel = cancelToken?.onCancel(() {
    if (settled) return;
    settled = true;
    hedgeTimer?.cancel();
    unregisterCancel?.call();
    for (final t in tokens) {
      t.cancel();
    }
    completer.completeError(cancelledApiException());
  });
  if (cancelToken?.isCancelled ?? false) {
    // onCancel 已同步定案，不再发首线。
    return completer.future;
  }
  launchNext();
  return completer.future;
}

/// 后端 api.github-store.org 短超时（2026-12-26 慢问题 P0）：
/// 旧口径后端单线 25 秒、抛异常才兜底 GitHub，后端慢但
/// 不死时先等满 25 秒再 GitHub 竞速最长 30 秒。现后端
/// 请求封顶 5 秒，并与 GitHub 对冲竞速（见
/// [raceBackendWithGithub]）：后端 2 秒无结果即并行发
/// GitHub，先成功者胜、落败取消。hedge 延迟而非同时发，
/// 是为不每请求都烧 GitHub 匿名配额（60 次/小时）——
/// 后端正常快回时 GitHub 根本不发。
const backendShortTimeout = Duration(seconds: 5);
const backendHedgeDelay = Duration(seconds: 2);

/// 后端与 GitHub 对冲竞速（可单测）：[backend] 立即发
/// （调用方在内给 [backendShortTimeout]），失败立即发
/// [github]，或 [hedgeDelay] 无结果并行发；先成功者胜、
/// 落败方令牌取消真停底层请求。两侧都失败抛 GitHub 侧
/// 错误（与旧兜底链口径一致）；父令牌取消两侧全停并抛
/// 取消错误。结果语义由调用方保证两侧等价（feed/分类/
/// 排序搜索），合并型调用（详情 repo）不走这里。
@visibleForTesting
Future<T> raceBackendWithGithub<T>({
  required Future<T> Function(HttpCancelToken token) backend,
  required Future<T> Function(HttpCancelToken token) github,
  Duration hedgeDelay = backendHedgeDelay,
  HttpCancelToken? cancelToken,
}) {
  final completer = Completer<T>();
  final backendToken = HttpCancelToken();
  final githubToken = HttpCancelToken();
  var settled = false;
  var githubStarted = false;
  Object? backendError;
  Object? githubError;
  Timer? hedgeTimer;
  void Function()? unregisterCancel;

  void finish(void Function() complete) {
    if (settled) return;
    settled = true;
    hedgeTimer?.cancel();
    unregisterCancel?.call();
    complete();
  }

  void startGithub() {
    if (settled || githubStarted) return;
    githubStarted = true;
    hedgeTimer?.cancel();
    Future<T>.sync(() => github(githubToken)).then(
      (value) => finish(() {
        backendToken.cancel();
        completer.complete(value);
      }),
      onError: (Object e) {
        if (settled) return;
        githubError = e;
        if (backendError != null) {
          // 两侧都失败：抛 GitHub 错误（旧兜底口径）。
          finish(() => completer.completeError(e));
        }
        // 后端还在跑：等后端定案，成功照常用，
        // 不因兜底先死就报错。
      },
    );
  }

  unregisterCancel = cancelToken?.onCancel(() {
    finish(() {
      backendToken.cancel();
      githubToken.cancel();
      completer.completeError(cancelledApiException());
    });
  });
  if (cancelToken?.isCancelled ?? false) return completer.future;
  hedgeTimer = Timer(hedgeDelay, startGithub);
  Future<T>.sync(() => backend(backendToken)).then(
    (value) => finish(() {
      githubToken.cancel();
      completer.complete(value);
    }),
    onError: (Object e) {
      if (settled) return;
      backendError = e;
      if (githubError != null) {
        finish(() => completer.completeError(githubError!));
        return;
      }
      // 后端明确失败：立即发 GitHub，不空等 hedge。
      startGithub();
    },
  );
  return completer.future;
}

class Api {
  Api._();
  static final Api instance = Api._();

  /// 登录 Token 提供者（AppState 注入）：只发官方 api.github.com
  /// 直连，镜像/后端/重定向跨 host 一律不带（铁律）。
  String? Function()? authTokenProvider;
  bool get isLoggedIn => (authTokenProvider?.call() ?? '').isNotEmpty;

  static const _backend = 'https://api.github-store.org/v1/';
  static const _github = 'https://api.github.com/';

  /// Release 列表一次拉取上限（lhj 定版展开到 100）：GitHub 官方
  /// 与后端索引兜底同口径，详情页全部版本/版本选择据此展示；
  /// 更新检查只取最新正式版、下载量汇总为近 100 版真实下限，
  /// 不因列表变长改变判定（见 detail/state 注释）。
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
  static const userAgent = 'GitApps/1.8.0.7 (Android)';

  // 匿名 GitHub 搜索兜底缓存：key=归一查询，TTL 5 分钟，上限 20 条；
  // 只缓存非空结果，空结果/失败不缓存，避免串结果与空结果粘住。
  final Map<String, ({DateTime time, List<Repo> items, int total})>
  _ghSearchCache = {};
  DateTime? _ghCooldownUntil;

  // 搜索限流预算：未认证 search API 10 次/分钟，本地令牌桶
  // 上限 8 次/分钟留余量；缓存命中不计。超预算跳过 GitHub 路
  // 保留后端结果，不撞 403 冷却。
  final List<DateTime> _ghSearchStamps = [];
  bool _reserveSearchBudget() {
    final now = DateTime.now();
    _ghSearchStamps.removeWhere((t) => now.difference(t).inSeconds >= 60);
    if (_ghSearchStamps.length >= 8) return false;
    _ghSearchStamps.add(now);
    return true;
  }

  // 用户镜像优先级（设置页配置，state 启动/改设置/导入时同步）。
  List<String> _mirrorOrder = List.of(defaultMirrorOrder);
  List<String> _mirrorDisabled = List.of(defaultMirrorDisabled);

  /// 镜像总开关（settings.mirrorEnabled，经 [configureMirrors]
  /// 同步）：关时搜索镜像候选只留用户自填模板、内置镜像
  /// 一律不进候选（真直连，不借搜索漏用镜像）。
  bool _mirrorMasterEnabled = true;

  @visibleForTesting
  bool get mirrorMasterEnabled => _mirrorMasterEnabled;

  /// 请求合并配置代次：镜像/加速配置任一变化即递增，
  /// 合并键并入代次后，配置变化前发出的在途请求不会被
  /// 变化后的新请求合并加入（旧线路结果不串给新配置）。
  int _configGeneration = 0;
  String _lastConfigFingerprint = '';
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

  void configureMirrors(
    List<String> order,
    List<String> disabled, {
    bool mirrorEnabled = true,
  }) {
    final changed =
        mirrorEnabled != _mirrorMasterEnabled ||
        order.join(',') != _mirrorOrder.join(',') ||
        disabled.join(',') != _mirrorDisabled.join(',');
    _mirrorOrder = List.of(order);
    _mirrorDisabled = List.of(disabled);
    _mirrorMasterEnabled = mirrorEnabled;
    if (changed) _configGeneration++;
  }

  /// 搜索镜像候选：按设置优先级取已开启且支持搜索的镜像，
  /// 后端探活不可用 的跳过；最多 6 个逐个短超时试。
  /// [preferredTemplate] 为旧单选/自定义镜像，仍在开启名单内时置顶。
  List<Mirror> searchMirrorCandidates({String preferredTemplate = ''}) {
    if (!_mirrorMasterEnabled) {
      // 总开关关：内置镜像全部不进候选；只留用户自填模板
      // （非内置），无自填即空、搜索真直连。自填模板本身
      // 是用户显式配置，不受总开关抹除。
      if (preferredTemplate.isNotEmpty &&
          !builtinMirrors.any((m) => m.urlTemplate == preferredTemplate)) {
        return [
          Mirror(
            id: 'preferred',
            name: tr('已选镜像', 'Selected image'),
            urlTemplate: preferredTemplate,
          ),
        ];
      }
      return const [];
    }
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
    // 后端补充镜像转正后才入候选（审计 P0 观察门控）：
    // 未转正绝不参与搜索选线，转正后按分桶延迟一并排序。
    final promotedBackend = backendSupplementaryMirrors(
      _mirrorCache,
      existingTemplates: {for (final m in ordered) m.urlTemplate},
    ).where((m) => isWatchPromoted(m.id) && m.status != 'down');
    ordered.addAll(promotedBackend);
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

  /// 同 URL 在途合并表：详情 repo 与 fork 核实、探索页与
  /// 预加载等同址并发只发一份（见 [CoalescedRequests]）。
  /// 仅匿名幂等 GET 进表；POST（externalMatch）不合并。
  final CoalescedRequests _coalesced = CoalescedRequests();

  /// 合并键（纯构造可单测）：URL + 超时档 + 配置代次。
  /// 超时不同不合并（短超时先发者不得拖死长超时订阅者，
  /// 反之亦然）；配置代次不同不合并（关镜像/换线路前
  /// 发出的旧请求结果不串给新配置下的新请求）。
  @visibleForTesting
  static String coalescedKey(
    String url,
    Duration timeout,
    int configGeneration,
  ) => '$configGeneration|${timeout.inMilliseconds}|$url';

  /// 当前配置代次：加速/镜像配置指纹变化即递增（密钥只
  /// 入哈希不入指纹原文）。configureMirrors 的显式变化
  /// 已直接递增，这里再兜住加速侧单独变化。
  int _currentConfigGeneration() {
    final c = Accelerator.instance.config;
    final fingerprint = [
      c.enabled,
      c.mode,
      Accelerator.instance.mirrorMasterEnabled,
      _mirrorMasterEnabled,
      c.customTemplate,
      c.manualRouteId,
      c.mirrorOrder.join(','),
      c.mirrorDisabled.join(','),
      c.routeOrder.join(','),
      c.routeDisabled.join(','),
      c.serviceAddresses.entries.map((e) => '${e.key}=${e.value}').join(','),
      c.serviceKeys.entries
          .map((e) => '${e.key}:${e.value.hashCode}')
          .join(','),
      _mirrorOrder.join(','),
      _mirrorDisabled.join(','),
    ].join('|');
    if (fingerprint != _lastConfigFingerprint) {
      _lastConfigFingerprint = fingerprint;
      _configGeneration++;
    }
    return _configGeneration;
  }

  Future<String> _getText(
    String url, {
    Duration timeout = const Duration(seconds: 25),
    HttpCancelToken? cancelToken,
  }) {
    // 合并等待封顶：竞速路径总截止 30 秒、直连即 timeout；
    // 迟加入的订阅者最迟按自己预算脱离走原失败/重试路径，
    // 不被先发者的慢请求无限拖住（超时回退）。
    final racing = url.startsWith(_github) && Accelerator.instance.enabled;
    return _coalesced.run(
      coalescedKey(url, timeout, _currentConfigGeneration()),
      (token) => _getTextUncoalesced(url, timeout: timeout, cancelToken: token),
      cancelToken: cancelToken,
      waitTimeout: racing && timeout < apiTotalDeadline
          ? apiTotalDeadline
          : timeout,
    );
  }

  /// GitHub 官方 API 匿名只读薄入口（P1 数据层 github_read 用）：
  /// [path] 为 api.github.com 相对路径（不带前导斜杠，如
  /// `repos/o/r/issues?per_page=30&page=1`）。声明用途即 api：
  /// 与本类其他匿名请求同走 [_getText] 的加速竞速+请求合并，
  /// 用户镜像顺序/禁用名单/测速排序/关镜像真直连全部自动生效，
  /// 禁止调用方绕过此入口裸连 api.github.com。匿名不带 Token，
  /// 登录流量仍只走 github_auth。失败抛 [ApiException]
  /// （含 statusCode，404 等确定性结论由调用方按口径处理）。
  Future<String> githubGetText(String path) => _getText(_github + path);

  Future<String> _getTextUncoalesced(
    String url, {
    required Duration timeout,
    required HttpCancelToken cancelToken,
  }) async {
    // GitHub 加速（安全档亦可）：匿名 api.github.com 请求按
    // 测速选线延迟竞速（见 raceApiRoutes），失败回退直连
    // 在尝试名单垫底；后端请求不改写、不竞速。
    // 本类全部匿名、不带 Token，Token 通道在 github_auth，
    // 登录/token 流量永不进此竞速。
    if (url.startsWith(_github) && Accelerator.instance.enabled) {
      // 真截止：逻辑请求总截止 30 秒、单线路总预算至多
      // 8 秒（建连/响应/body 共用一份，见 httpGetTextCapped）。
      // 竞速下每条线路启动时按总截止剩余重算预算，迟启动
      // 的线路预算随之收紧，总长不超 30 秒。
      final deadline = DateTime.now().add(apiTotalDeadline);
      return raceApiRoutes(
        orderApiAttemptRoutes(
          Accelerator.instance.apiAttemptOrder(),
          manualFirstId: Accelerator.instance.config.manualRouteId,
        ),
        (route, token) {
          final budget = apiRouteBudget(
            requested: timeout,
            remain: deadline.difference(DateTime.now()),
          );
          if (budget <= Duration.zero) {
            throw ApiException(tr('网络连接超时', 'Network connection timed out'));
          }
          return _getTextOnce(
            route.apply(url),
            timeout: budget,
            serviceKey: route.serviceKey,
            cancelToken: token,
          );
        },
        cancelToken: cancelToken,
      );
    }
    return _getTextOnce(url, timeout: timeout, cancelToken: cancelToken);
  }

  /// 单次请求：[timeout] 为三阶段共用总预算（见
  /// [httpGetTextCapped]），超时真取消、body 有上限。
  Future<String> _getTextOnce(
    String url, {
    Duration timeout = const Duration(seconds: 25),
    String serviceKey = '',
    HttpCancelToken? cancelToken,
  }) => httpGetTextCapped(
    url,
    timeout: timeout,
    serviceKey: serviceKey,
    cancelToken: cancelToken,
  );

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
    if (map == null) {
      throw ApiException(
        tr(
          '服务器返回的数据格式异常',
          'The data format returned by the server is abnormal',
        ),
      );
    }
    return map;
  }

  // ---- 发现 ----
  Future<({List<Repo> items, bool hasMore})> feed(
    int page, {
    HttpCancelToken? cancelToken,
  }) {
    // 后端短超时与 GitHub 对冲竞速先到先用（慢问题 P0）：
    // 后端 5 秒封顶、2 秒无结果并行发 GitHub 匿名搜安卓
    // 仓库（星标序，分页对齐），不再单线等满 25 秒。
    return raceBackendWithGithub(
      cancelToken: cancelToken,
      backend: (token) async {
        final o = _mapOf(
          _decode(
            await _getText(
              '${_backend}feed?platform=android&page=$page&limit=40',
              timeout: backendShortTimeout,
              cancelToken: token,
            ),
          ),
        );
        final items = _toRepos(o['items']);
        final hasMore = o['hasMore'];
        return (
          items: items,
          hasMore: hasMore is bool ? hasMore : items.isNotEmpty,
        );
      },
      github: (token) async {
        final items = await _githubSearchRepos(
          'topic:android',
          page: page,
          perPage: 40,
          cancelToken: token,
        );
        return (items: items, hasMore: items.length >= 40);
      },
    );
  }

  /// category: trending / new-releases / most-popular
  Future<List<Repo>> category(String category, {HttpCancelToken? cancelToken}) {
    // 后端短超时与 GitHub 对冲竞速（同 feed 口径）。
    return raceBackendWithGithub(
      cancelToken: cancelToken,
      backend: (token) async {
        final decoded = _decode(
          await _getText(
            '${_backend}categories/${Uri.encodeComponent(category)}/android',
            timeout: backendShortTimeout,
            cancelToken: token,
          ),
        );
        if (decoded is List) return _toRepos(decoded);
        return _toRepos(_mapOf(decoded)['items']);
      },
      github: (token) => _githubSearchRepos(
        'topic:android',
        page: 1,
        sort: category == 'new-releases' ? 'updated' : 'stars',
        cancelToken: token,
      ),
    );
  }

  /// 分类补量：后端分类固定约 48 条，用 search 排序分页持续补足
  /// （sort: stars/recent/releases/updated，匿名只读，无需关键词）。
  Future<({List<Repo> items, int total, String source})> sortedSearch(
    String sort,
    int offset,
  ) {
    // 后端短超时与 GitHub 对冲竞速（同 feed 口径），
    // source 如实标注胜出来源。
    return raceBackendWithGithub(
      backend: (token) async {
        final o = _mapOf(
          _decode(
            await _getText(
              '${_backend}search?platform=android&limit=30&offset=$offset'
              '&sort=${Uri.encodeQueryComponent(sort)}',
              timeout: backendShortTimeout,
              cancelToken: token,
            ),
          ),
        );
        return (
          items: _toRepos(o['items']),
          total: safeInt(o['totalHits']),
          source: 'backend',
        );
      },
      github: (token) => _githubSearchPage(
        'topic:android',
        page: offset ~/ 30 + 1,
        sort: (sort == 'recent' || sort == 'updated' || sort == 'releases')
            ? 'updated'
            : 'stars',
        cancelToken: token,
      ),
    );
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
    // 后端短超时：热门词两榜并行，后端慢不拖 25 秒才退 GitHub。
    final decoded = _decode(
      await _getText(
        '${_backend}categories/${Uri.encodeComponent(category)}/android',
        timeout: backendShortTimeout,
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
    // 后端两榜都拿不到/聚合为空：GitHub 直连星标序安卓仓库聚合，
    // 仍是真数据且来源如实标注；再失败就抛错，不编造热门词。
    try {
      final items = await _githubSearchRepos('topic:android', page: 1);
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
    HttpCancelToken? cancelToken,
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
        cancelToken: cancelToken,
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
        // 就按原词搜，不阻断搜索。走 translateForSearch 门控
        // 入口（审计接线）：enabled 显式传翻译搜索开关，关时
        // 绝不联网外发搜索词；搜索取消令牌桥接到翻译令牌，
        // 页面离开/查询作废真停底层翻译请求；8 秒等待上限
        // 走 waitTimeout 脱离合并队列，不只丢弃 Future。
        final translateToken = TranslateCancelToken();
        final unregisterCancel = cancelToken?.onCancel(translateToken.cancel);
        try {
          final translated = await Translator.instance.translateForSearch(
            query.trim(),
            enabled: translationSearch,
            target: 'en',
            cancelToken: translateToken,
            waitTimeout: const Duration(seconds: 8),
          );
          final words = translated.text
              .split(RegExp(r'[^A-Za-z0-9]+'))
              .where((w) => w.length >= 2)
              .take(4)
              .toList();
          if (words.isNotEmpty && translated.engine != '原文') {
            expansionTerms = [words.join(' '), ...words.take(2)];
          }
        } catch (_) {
          // 翻译不可用/已取消：原词搜索照常（取消由后续
          // 请求的 cancelToken 检查统一收口）。
        } finally {
          unregisterCancel?.call();
        }
      }
      // 分类同义词路：中文类目词命中 taxonomy 时补英文
      // topic 同义词召回（现成 27 类/115 子类接搜索）。
      for (final t in taxonomyExpansionForQuery(query)) {
        if (!expansionTerms.contains(t)) expansionTerms.add(t);
      }
    }
    // 母语概念词典（离线）：任意母语类别词 → 英文关键词+topic，
    // 不依赖在线翻译开关的词典命中也扩（只扩查询词不外发新数据）。
    final concept = conceptExpansion(query);
    for (final t in concept.keywords) {
      if (!expansionTerms.contains(t)) expansionTerms.add(t);
    }
    final conceptTopics = concept.topics;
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
            '&platform=android&limit=30&offset=$off',
            // 后端短超时：慢/死 5 秒内进 GitHub/镜像链，
            // 不再单线等满 25 秒（合并语义不变）。
            timeout: backendShortTimeout,
            cancelToken: cancelToken,
          ),
        ),
      );
      return (items: _toRepos(o['items']), total: safeInt(o['totalHits']));
    }

    try {
      var result = await backendSearch(primaryQuery, offset);
      var items = result.items;
      var total = result.total;
      // 中文扩展首屏多路合并：原词路与扩展路并行后端召回
      // 合并去重，不再首路命中即停漏中文简介仓库。
      if (offset == 0 && expansionTerms.isNotEmpty) {
        final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
        // 多路并行召回（旧实现串行 await，中文搜首屏逐路
        // 等满后端超时）：扩展词+原词至多 4 路同时查，
        // 单路失败不拖整单，合并去重保首路优先序。
        final extraQueries = recallQueries.skip(1).take(4).toList();
        final extraResults = await Future.wait([
          for (final q in extraQueries)
            backendSearch(q, 0).then<({List<Repo> items, int total})?>(
              (r) => r,
              onError: (_) => null,
            ),
        ]);
        for (final r in extraResults) {
          if (r == null) continue;
          for (final repo in r.items) {
            if (seen.add(repo.fullName.toLowerCase())) items.add(repo);
          }
          if (r.total > total) total = r.total;
        }
      }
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
      // GitHub 多路补召回（P0）：无精确命中必补（母语扩展同理，
      // 旧条件 expansionTerms 非空永不补是搜太少主因）；后端
      // 结果少于 10 即使有精确也补。预算/缓存防撞限流。
      final needGithub = items.isEmpty || !hasExact || items.length < 10;
      if (offset == 0 && qc.isNotEmpty && needGithub) {
        // 路由表：原词 in:name（低星同名不被高星简介提及埋掉）
        // + 原词裸词 best-match + 扩展短语 + topic 限定路。
        // 全部 best-match（sort 空）per_page=100，RRF 融合。
        final routes = <({String q, double weight})>[];
        void addRoute(String q, double w) {
          final t = q.trim();
          if (t.isNotEmpty && !routes.any((r) => r.q == t)) {
            routes.add((q: t, weight: w));
          }
        }

        // 意图分流：精确名（单词/owner-repo）in:name 权重最高；
        // 类别词（概念命中）扩展/topic 权重最高；作者路 user:。
        final isExactName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]*$')
            .hasMatch(query.trim());
        final isCategory = conceptTopics.isNotEmpty;
        if (query.contains('/')) {
          addRoute('repo:${query.trim()}', 1.5);
        }
        addRoute('${query.trim()} in:name', isExactName ? 1.5 : 1.0);
        addRoute(query.trim(), isCategory ? 0.8 : 1.0);
        for (final t in expansionTerms.take(3)) {
          addRoute(GitHubQueryBuilder.escapeTerm(t), isCategory ? 1.2 : 0.9);
        }
        for (final t in conceptTopics.take(2)) {
          addRoute('topic:$t', isCategory ? 1.0 : 0.7);
        }
        final ghRoutes = <({List<Repo> items, double weight})>[];
        var ghTotal = 0;
        var ghFailed = false;
        final results = await Future.wait([
          for (final route in routes.take(5))
            () async {
              try {
                final r = await _githubSearchCachedFull(route.q);
                return (items: r.items, total: r.total, weight: route.weight);
              } on ApiException {
                return null;
              }
            }(),
        ]);
        for (final r in results) {
          if (r == null) {
            ghFailed = true;
            continue;
          }
          if (r.items.isNotEmpty) {
            ghRoutes.add((items: r.items, weight: r.weight));
          }
          if (r.total > ghTotal) ghTotal = r.total;
        }
        if (ghRoutes.isEmpty && searchMirror) {
          for (final route in routes.take(3)) {
            try {
              final m = await _mirrorSearchPage(
                route.q,
                page: 1,
                preferredMirrorTemplate: preferredMirrorTemplate,
                cancelToken: cancelToken,
              );
              if (m.items.isNotEmpty) {
                ghRoutes.add((items: m.items, weight: route.weight));
                if (m.total > ghTotal) ghTotal = m.total;
                break;
              }
            } on ApiException {
              /* 单路镜像失败继续 */
            }
          }
        }
        if (ghRoutes.isNotEmpty) {
          // RRF 融合后端路+GitHub 多路，首屏 50 条（旧 take(30)
          // 后端占满挤掉 GitHub 结果）；total 取两源并集估计。
          final merged = rrfFuse(query, [
            (items: items, weight: 1.0),
            ...ghRoutes,
          ], limit: 50);
          final unionTotal = total + ghTotal > merged.length
              ? total + ghTotal
              : merged.length;
          return (
            items: merged,
            total: unionTotal,
            source: items.isEmpty ? 'github' : 'backend+github',
          );
        }
        if (ghFailed && items.isEmpty && !searchMirror) {
          // 无结果且无镜像：保留空结果口径，页面给纠错提示。
        }
      }
      return (items: items, total: total, source: 'backend');
    } on ApiException catch (backendError) {
      // 预取取消不进兜底链：直接抛取消，带宽立即让出。
      if (backendError.cancelled || (cancelToken?.isCancelled ?? false)) {
        throw cancelledApiException();
      }
      // 后端联网失败：GitHub 直连逐路普通查询接管，
      // 直连也失败/无结果切镜像逐路试。
      final routes = offset == 0 ? recallQueries : [primaryQuery];
      ApiException? ghError;
      for (final q in routes) {
        try {
          final r = await _githubSearchPage(
            githubQueryOf(q),
            page: page,
            cancelToken: cancelToken,
          );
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
              cancelToken: cancelToken,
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

  /// 识别专用搜索：GitHub best match（不用 sort=stars，
  /// 小仓不被埋）、per_page=10 省配额；直连失败/无结果
  /// 切搜索镜像同参数。完整包名 in:readme 等限定符查询
  /// 后端索引不懂，只走 GitHub/镜像。调用方须已过自动
  /// 识别同意开关（逐包查询外发包名/标签）。
  Future<List<Repo>> recognitionSearch(
    String query, {
    bool searchMirror = true,
    String preferredMirrorTemplate = '',
  }) async {
    try {
      final r = await _githubSearchPage(query, page: 1, sort: '', perPage: 10);
      if (r.items.isNotEmpty) return r.items;
    } on ApiException {
      if (!searchMirror) rethrow;
    }
    if (!searchMirror) return const [];
    final m = await _mirrorSearchPage(
      query,
      page: 1,
      sort: '',
      perPage: 10,
      preferredMirrorTemplate: preferredMirrorTemplate,
    );
    return m.items;
  }

  /// fdroiddata 单包 YAML 在线补充：文件名即包名，
  /// SourceCode 指向 GitHub 即精确命中。逐包外发包名，
  /// 调用方须已过自动识别同意开关；404 即不在库返回 null。
  Future<String?> fdroidYamlRepo(String packageName) async {
    final pkg = Uri.encodeComponent(packageName);
    final urls = [
      'https://cdn.jsdmirror.com/gh/f-droid/fdroiddata@master/metadata/$pkg.yml',
      'https://raw.githubusercontent.com/f-droid/fdroiddata/master/metadata/$pkg.yml',
    ];
    for (final url in urls) {
      try {
        final text = await _getText(url, timeout: const Duration(seconds: 12));
        final m = RegExp(
          r'^SourceCode:\s*https?://github\.com/([\w.-]{1,39})/([\w.-]{1,100})',
          multiLine: true,
        ).firstMatch(text);
        if (m != null) {
          var repo = m.group(2)!;
          if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);
          return '${m.group(1)}/$repo';
        }
        return null;
      } on ApiException catch (e) {
        if (e.statusCode == 404) return null;
        continue;
      }
    }
    return null;
  }

  /// 场景搜索多路召回：每路 GitHub 直连（缓存）→ 镜像 → 后端关键词，
  /// 合并去重后按主题/相关度排序；全部失败才抛错，不假成功。
  Future<({List<Repo> items, int total, String source})> _sceneSearch(
    int offset, {
    required String topic,
    required Repo? relatedRepo,
    required bool searchMirror,
    required String preferredMirrorTemplate,
    HttpCancelToken? cancelToken,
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
          final r = await _githubSearchPage(
            q,
            page: page,
            cancelToken: cancelToken,
          );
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
              cancelToken: cancelToken,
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
                '&platform=android&limit=30&offset=0',
                // 补召回失败不阻断：短超时不拖场景搜索。
                timeout: backendShortTimeout,
                cancelToken: cancelToken,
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
    HttpCancelToken? cancelToken,
    String sort = 'stars',
    int perPage = 30,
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
          sort: sort,
          perPage: perPage,
          wrap: mirror.apply,
          viaMirror: true,
          cancelToken: cancelToken,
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
  Future<List<Repo>> _githubSearchCached(String query) async =>
      (await _githubSearchCachedFull(query)).items;

  Future<({List<Repo> items, int total})> _githubSearchCachedFull(
    String query,
  ) async {
    // 缓存键只做大小写/空白归一，保留标点与限定符：旧 compactQuery
    // 键把 -_/ 与空格全抹掉，foo-bar / foo bar / foo/bar / foobar、
    // "file manager" 短语与普通词、topic:x 与 topic x 会串同一份
    // 缓存结果。页码/排序在本入口固定（page 1、stars 序），
    // 故键只需区分查询本身。
    final key = query.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
    final cached = _ghSearchCache[key];
    // 正缓存 TTL 10 分钟；负缓存（空结果）TTL 2 分钟防反复撞配额，
    // 过期自动重查不粘住。
    final ttl = (cached?.items.isEmpty ?? false)
        ? const Duration(minutes: 2)
        : const Duration(minutes: 10);
    if (cached != null && DateTime.now().difference(cached.time) < ttl) {
      _ghSearchCache.remove(key);
      _ghSearchCache[key] = cached;
      return (items: List.of(cached.items), total: cached.total);
    }
    final stale = cached; // 过期缓存留作限流兜底，不先删。
    if (!_reserveSearchBudget()) {
      throw ApiException(
        tr(
          '搜索请求过于频繁，稍后再试',
          'Search requests are too frequent, try again later',
        ),
        statusCode: 429,
      );
    }
    // best-match + per_page=100：小仓不被 stars 序埋掉。
    late final ({List<Repo> items, int total, String source}) result;
    try {
      result = await _githubSearchPage(query, page: 1, sort: '', perPage: 100);
    } on ApiException catch (e) {
      // 限流缓存兜底：有旧结果先给旧结果，不报错糊脸。
      if (e.rateLimited && stale != null && stale.items.isNotEmpty) {
        return (items: List.of(stale.items), total: stale.total);
      }
      rethrow;
    }
    while (_ghSearchCache.length >= 60) {
      _ghSearchCache.remove(_ghSearchCache.keys.first);
    }
    _ghSearchCache[key] = (
      time: DateTime.now(),
      items: List.of(result.items),
      total: result.total,
    );
    return (items: result.items, total: result.total);
  }

  Future<({List<Repo> items, int total, String source})> _githubSearchPage(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
    String Function(String url)? wrap,
    bool viaMirror = false,
    HttpCancelToken? cancelToken,
  }) async {
    if (!viaMirror) {
      final cooldown = _ghCooldownUntil;
      if (cooldown != null && DateTime.now().isBefore(cooldown)) {
        // 冷却剩余与恢复时刻明示（小改进 6），不只说稍后再试。
        final recovery = rateLimitRecoveryHint(cooldown);
        throw ApiException(
          isLoggedIn
              ? tr(
                  'GitHub 请求限流冷却中$recovery，稍后再试',
                  'GitHub requests are rate-limited$recovery; try again later',
                )
              : tr(
                  'GitHub 匿名请求限流冷却中$recovery，稍后再试；登录 GitHub 可提高额度',
                  'GitHub anonymous requests are rate-limited$recovery; try again later, or sign in to GitHub for a higher limit',
                ),
          statusCode: 403,
          rateLimited: true,
          rateLimitResetAt: cooldown,
        );
      }
    }
    // sort 为空 = GitHub best match（不传 sort/order），
    // 识别搜索用：sort=stars 会把小仓真仓库埋掉。
    final url =
        '${_github}search/repositories'
        '?q=${Uri.encodeQueryComponent(query)}'
        '${sort.isEmpty ? '' : '&sort=$sort&order=desc'}'
        '&per_page=$perPage&page=$page';
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            wrap == null ? url : wrap(url),
            timeout: viaMirror
                ? const Duration(seconds: 12)
                : const Duration(seconds: 25),
            cancelToken: cancelToken,
          ),
        ),
      );
      // 镜像可能返回 HTML 错误页：无 items 字段按失败处理，继续切下一个。
      if (o['items'] is! List) {
        throw ApiException(
          tr(
            '镜像返回的数据格式异常',
            'The data format returned by the mirror is abnormal',
          ),
        );
      }
      return (
        items: _toGithubRepos(o['items']),
        total: safeInt(o['total_count']),
        source: viaMirror ? 'mirror' : 'github',
      );
    } on ApiException catch (e) {
      // 只有真限流进冷却（小改进 104）：权限型 403 不锁
      // 搜索 60 秒；冷却时长按恢复时刻封顶（小改进 6）。
      if (!viaMirror && e.rateLimited) {
        _ghCooldownUntil = rateLimitCooldownUntil(e.rateLimitResetAt);
      }
      rethrow;
    }
  }

  Future<List<Repo>> _githubSearchRepos(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
    HttpCancelToken? cancelToken,
  }) async => (await _githubSearchPage(
    query,
    page: page,
    sort: sort,
    perPage: perPage,
    cancelToken: cancelToken,
  )).items;

  /// 开发者旗下仓库：GitHub 匿名 users/{owner}/repos（特殊优化，
  /// 搜开发者名直达其全部仓库）；直连失败切镜像链（搜索镜像开关控制）。
  Future<List<Repo>> ownerRepos(
    String owner, {
    // 默认不走搜索镜像：调用点必须显式传
    // mirrorEnabled && searchMirrorAuto，漏传即真直连，
    // 不因默认值在总开关关时仍走镜像。
    bool searchMirror = false,
    String preferredMirrorTemplate = '',
    HttpCancelToken? cancelToken,
  }) async {
    // 分页拉全（审查 BUG-002：旧实现只取第一页 100 个，
    // 作者仓库超 100 时漏仓）；上限 10 页防限流烧配额。
    // owner: 组织查询走 orgs 接口（BUG-003）：users 接口
    // 404 或空结果时自动切 orgs 重拉。
    Future<List<dynamic>> fetchPage(String url) async {
      Object? decoded;
      try {
        decoded = _decode(await _getText(url, cancelToken: cancelToken));
        if (decoded is! List) {
          throw ApiException(
            tr(
              '服务器返回的数据格式异常',
              'The data format returned by the server is abnormal',
            ),
          );
        }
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
                cancelToken: cancelToken,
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
        if (decoded == null) {
          throw last ?? ApiException(tr('镜像不可用', 'Mirror is not available'));
        }
      }
      return decoded as List<dynamic>;
    }

    Future<List<Repo>> fetchAll(bool org) async {
      final all = <Repo>[];
      for (var page = 1; page <= ownerReposMaxPages; page++) {
        final raw = await fetchPage(ownerReposUrl(owner, page, org: org));
        all.addAll(_toGithubRepos(raw));
        if (!ownerReposHasNextPage(raw.length)) break;
      }
      return all;
    }

    List<Repo> items;
    try {
      items = await fetchAll(false);
      if (items.isEmpty) {
        // 可能是组织名：users 接口对组织可能空回，切 orgs 再试；
        // orgs 也空/失败则保留空结果不误报。
        try {
          final orgItems = await fetchAll(true);
          if (orgItems.isNotEmpty) items = orgItems;
        } on ApiException {
          // 保持 users 空结果。
        }
      }
    } on ApiException catch (e) {
      if (e.statusCode != 404) rethrow;
      items = await fetchAll(true);
    }
    int rank(Repo r) =>
        r.hasAndroidInstaller ? 0 : (r.installerUnknown ? 1 : 2);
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
    HttpCancelToken? cancelToken,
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

    // 后端子令牌：GitHub 已成功而后端拖过短超时封顶时
    // 真取消后端请求，不为补字段陪等满 25 秒（慢问题 P0）；
    // 父令牌取消仍同步传到子令牌。
    final backendToken = HttpCancelToken();
    final unregisterBackend = cancelToken?.onCancel(backendToken.cancel);
    final startedAt = DateTime.now();
    final backendFuture = attempt(() async {
      final repo = _parseBackendRepo(
        _mapOf(
          _decode(
            await _getText(
              '${_backend}repo/${Uri.encodeComponent(owner)}'
              '/${Uri.encodeComponent(name)}',
              timeout: timeout,
              cancelToken: backendToken,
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
          _decode(
            await _getText(
              _repoPath(owner, name),
              timeout: timeout,
              cancelToken: cancelToken,
            ),
          ),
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
    // 后端先到先记下：GitHub 慢过封顶时已到的后端结果
    // 照常合并，只取消还没到的后端。
    Repo? backendDone;
    var backendSettled = false;
    unawaited(
      backendFuture.then((v) {
        backendDone = v;
        backendSettled = true;
      }),
    );
    final github = await githubFuture;
    Repo? backend;
    if (github != null) {
      // GitHub 已成功：后端只补字段，总等待封顶短超时，
      // 超时取消后端、用 GitHub 单侧合并（语义不变）。
      final remain = backendShortTimeout - DateTime.now().difference(startedAt);
      if (backendSettled) {
        backend = backendDone;
      } else if (remain > Duration.zero) {
        backend = await backendFuture.timeout(
          remain,
          onTimeout: () {
            backendToken.cancel();
            return null;
          },
        );
      } else {
        backendToken.cancel();
      }
    } else {
      // GitHub 失败：后端是唯一来源，等满其超时不封顶。
      backend = await backendFuture;
    }
    unregisterBackend?.call();
    if (backend == null && github == null) {
      if (cancelToken?.isCancelled ?? false) throw cancelledApiException();
      throw ApiException(tr('仓库数据加载失败', 'Failed to load repository data'));
    }
    return mergeRepoFreshness(backend, github);
  }

  Future<List<Release>> releases(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
    HttpCancelToken? cancelToken,
  }) async {
    // GitHub 官方为准：后端索引滞后时最新版/下载量停在旧值
    // （2026-12-25 真机最新发布还显示上一版）。官方成功即用
    // （空列表也是真空，不拿后端旧列表复活已删版本）；
    // 官方失败（限流/断网）才退后端索引兜底。后端兜底
    // 对冲并行（慢问题 P0）：GitHub 2 秒无结果即并行预跑
    // 后端，官方成功取消后端，官方失败时后端已在途，
    // 总等待取两侧较大值而非串行相加；语义不变。
    final backendToken = HttpCancelToken();
    final unregisterBackend = cancelToken?.onCancel(backendToken.cancel);
    Future<List<Release>>? backendFuture;
    var githubSettled = false;
    final hedgeTimer = Timer(backendHedgeDelay, () {
      if (githubSettled) return;
      backendFuture = () async {
        final text = await _getText(
          '$_backend${backendReleasesPath(owner, name)}',
          timeout: timeout,
          cancelToken: backendToken,
        );
        return _toReleases(_decode(text));
      }();
      // 官方成功取消后端时其错误无人消费，吞一份防未处理异常。
      unawaited(backendFuture!.then((_) {}, onError: (_) {}));
    });
    try {
      final result = await _githubReleases(
        owner,
        name,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      githubSettled = true;
      hedgeTimer.cancel();
      backendToken.cancel();
      unregisterBackend?.call();
      return result;
    } on ApiException catch (e) {
      githubSettled = true;
      hedgeTimer.cancel();
      // 页面已离开：不再退后端兜底白发一份请求。
      if (e.cancelled || (cancelToken?.isCancelled ?? false)) {
        backendToken.cancel();
        unregisterBackend?.call();
        rethrow;
      }
      List<Release>? fallback;
      try {
        fallback = backendFuture != null
            ? await backendFuture!
            : _toReleases(
                _decode(
                  await _getText(
                    '$_backend${backendReleasesPath(owner, name)}',
                    timeout: timeout,
                    cancelToken: backendToken,
                  ),
                ),
              );
      } on ApiException {
        // 后端兜底也失败：以官方错误为准，不拿后端索引
        // 服务的错误冒充仓库状态（下方统一抛 e）。
        fallback = null;
      } finally {
        unregisterBackend?.call();
      }
      // 后端兜底为空/失败不等于真无发布版（小改进 102）：
      // 官方已失败、后端又未收录时返回空列表会让上层误报
      // 「没有发布版」。抛官方真实错误（限流带恢复时刻），
      // 上层显示加载失败可重试；官方成功返回的空列表才是
      // 真空（上方已直接 return）。
      if (fallback == null || fallback.isEmpty) {
        // 抛官方错误 e（不是后端兜底错误，不能 rethrow）。
        final githubError = e;
        throw githubError;
      }
      return fallback;
    }
  }

  /// 直连 GitHub 官方 API 查 Release（自更新用：后端索引可能滞后新仓库）。
  Future<List<Release>> githubReleases(
    String owner,
    String name, {
    Duration timeout = const Duration(seconds: 25),
    HttpCancelToken? cancelToken,
  }) =>
      _githubReleases(owner, name, timeout: timeout, cancelToken: cancelToken);

  // ---- 仓库探索：分支 / Fork 主仓与同源分支 / 开源依赖 ----
  // 全部 GitHub 官方 API 匿名只读，不带 Token、不经后端/镜像；
  // 缓存 10 分钟过期，避免反复点开烧匿名配额（60 次/小时），
  // 也避免会话内永久显示旧分支/Fork 星标/依赖（同类问题复查）。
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
    HttpCancelToken? cancelToken,
  }) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_branchesCache, key);
    if (cached != null) return cached;
    final text = await _getText(
      '${_repoPath(owner, name)}/branches?per_page=100',
      cancelToken: cancelToken,
    );
    final branches = parseBranches(_decode(text), defaultBranch: defaultBranch);
    _putExplore(_branchesCache, key, branches);
    return branches;
  }

  final Map<String, bool> _forkStatusCache = {};

  /// 核实仓库是否别人的分支：true 是 fork、false 本身就是主仓库、
  /// null 核实失败未知。详情页据此决定是否显示「主仓库与其他派生」
  /// 入口——主仓库不显示（lhj 定版）；结果会话内缓存，
  /// 与 Fork 网络共用同一份判定，不重复烧匿名配额。
  Future<bool?> repoIsFork(
    String owner,
    String name, {
    HttpCancelToken? cancelToken,
  }) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached =
        _forkStatusCache[key] ?? _freshExplore(_forkNetworkCache, key)?.isFork;
    if (cached != null) return cached;
    try {
      final detail = _mapOf(
        _decode(
          await _getText(_repoPath(owner, name), cancelToken: cancelToken),
        ),
      );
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
  Future<RepoForkNetwork> repoForkNetwork(
    String owner,
    String name, {
    HttpCancelToken? cancelToken,
  }) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_forkNetworkCache, key);
    if (cached != null) return cached;
    final detail = _mapOf(
      _decode(await _getText(_repoPath(owner, name), cancelToken: cancelToken)),
    );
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
        cancelToken: cancelToken,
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
    } on ApiException catch (e) {
      if (e.cancelled) rethrow; // 页面离开不组装半成品结果。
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
  Future<List<OpenSourceDep>> openSourceDeps(
    String owner,
    String name, {
    HttpCancelToken? cancelToken,
  }) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_depsCache, key);
    if (cached != null) return cached;
    var deps = const <OpenSourceDep>[];
    try {
      final text = await _getText(
        '${_repoPath(owner, name)}/dependency-graph/sbom',
        cancelToken: cancelToken,
      );
      deps = parseSbomDeps(_decode(text), selfFullName: '$owner/$name');
    } on ApiException catch (e) {
      if (e.cancelled) rethrow; // 取消后不再逐个试清单文件。
      deps = const [];
    }
    if (deps.isEmpty) {
      // 清单回退：逐个试常见文件，404 跳过；合并多清单（如
      // pubspec + gradle 并存的安卓工程），同名去重保留先到。
      final merged = <OpenSourceDep>[];
      final seen = <String>{};
      for (final file in manifestFiles) {
        try {
          final path = file.split('/').map(Uri.encodeComponent).join('/');
          final text = await _getText(
            '${_repoPath(owner, name)}/contents/$path',
            cancelToken: cancelToken,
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
        } on ApiException catch (e) {
          if (e.cancelled) rethrow;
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

  /// 安装包核实缓存：fullName 小写 → 是否确认有 APK（10 分钟过期，
  /// 新版刚加 APK 时不被旧的「没有」长期误杀）。
  final Map<String, ({DateTime at, bool value})> _installerVerified = {};

  /// 真核实仓库是否有安卓安装包：查 Release 资产里有没有 .apk。
  /// 搜索「有安卓安装包」筛选对未知条目逐个调用，核实失败按没有
  /// 处理（不冒充有），结果缓存避免重复烧配额。
  Future<bool> verifyAndroidInstaller(String owner, String name) async {
    final key = '${owner.toLowerCase()}/${name.toLowerCase()}';
    final cached = _freshExplore(_installerVerified, key);
    if (cached != null) return cached;
    var has = false;
    try {
      final rels = await releases(owner, name);
      has = rels.any((r) => r.apkAssets.isNotEmpty);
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
    HttpCancelToken? cancelToken,
  }) async {
    final text = await _getText(
      '$_github${githubReleasesPath(owner, name)}',
      timeout: timeout,
      cancelToken: cancelToken,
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
    // 审计 P1：识别 POST 带已装清单，禁自动重定向（防清单
    // 随重定向外发到目标 host）、响应 capped reader、总
    // 时限真取消（abort+force close），不再无上限挂住。
    final client = HttpClient()
      ..userAgent = userAgent
      ..connectionTimeout = const Duration(seconds: 15);
    HttpClientRequest? request;
    try {
      return await () async {
        request = await client.postUrl(Uri.parse(url));
        request!.followRedirects = false;
        request!.headers
          ..set(HttpHeaders.acceptHeader, 'application/json')
          ..set(
            HttpHeaders.contentTypeHeader,
            'application/json; charset=utf-8',
          );
        final body = utf8.encode(json);
        request!.contentLength = body.length;
        request!.add(body);
        final response = await request!.close();
        if (response.statusCode >= 300 && response.statusCode < 400) {
          await response.listen((_) {}).cancel().catchError((_) {});
          throw ApiException(
            tr(
              '识别服务返回重定向（HTTP ${response.statusCode}），已中断',
              'Identification service redirected (HTTP ${response.statusCode}), aborted',
            ),
            statusCode: response.statusCode,
          );
        }
        const cap = 8 * 1024 * 1024;
        if (response.contentLength > cap) {
          request!.abort();
          await response.listen((_) {}).cancel().catchError((_) {});
          throw ApiException(
            tr('识别服务返回数据过大，已中断', 'Identification response too large'),
          );
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
          if (bytes.length > cap) {
            request!.abort();
            throw ApiException(
              tr('识别服务返回数据过大，已中断', 'Identification response too large'),
            );
          }
        }
        final text = utf8.decode(bytes);
        if (response.statusCode < 200 || response.statusCode > 299) {
          // 403 按限流头区分（小改进 104）：权限型不说限流。
          final limited = isRateLimitedResponse(
            response.statusCode,
            remaining: response.headers.value('x-ratelimit-remaining'),
            retryAfter: response.headers.value('retry-after'),
          );
          throw ApiException(
            limited
                ? tr(
                    '识别请求过于频繁被限流（HTTP ${response.statusCode}）${rateLimitRecoveryHint(rateLimitResetAt(resetEpochSeconds: response.headers.value('x-ratelimit-reset'), retryAfter: response.headers.value('retry-after')))}，稍后再试',
                    'Identification requests are rate-limited (HTTP ${response.statusCode})${rateLimitRecoveryHint(rateLimitResetAt(resetEpochSeconds: response.headers.value('x-ratelimit-reset'), retryAfter: response.headers.value('retry-after')))}; try again later',
                  )
                : response.statusCode == 403
                ? tr(
                    '识别服务拒绝了请求（HTTP 403），可能是权限或地区限制',
                    'The identification service rejected the request (HTTP 403), possibly due to permissions or region restrictions',
                  )
                : tr(
                    '识别服务返回 HTTP ${response.statusCode}',
                    'Identification service returned HTTP ${response.statusCode}',
                  ),
            statusCode: response.statusCode,
            rateLimited: limited,
          );
        }
        return text;
      }().timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          try {
            request?.abort();
          } catch (_) {}
          client.close(force: true);
          throw ApiException(
            tr('识别网络连接超时', 'Identification network timed out'),
          );
        },
      );
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException(
        tr(
          '识别失败：${networkFailureHint(e)}',
          'Identification failed: ${networkFailureHint(e)}',
        ),
      );
    } finally {
      client.close(force: true);
    }
  }

  // ---- 镜像 ----
  /// 镜像全量目录：内置 67 个（含各国适配备注）按用户优先级排序，
  /// 后端 mirrors/list 只用来刷新探活状态与补充目录外镜像；
  /// 后端拉不到也返回内置目录，不阻断下载/搜索。
  Future<List<Mirror>> mirrors() {
    // 10 分钟 TTL 缓存：下载前不再串行等后端列表（旧实现
    // 每次下载真发请求，后端慢时最长干等约 75 秒才开始下）。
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
      // 后端短超时：镜像列表拿不到用内置目录，不等满 25 秒。
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}mirrors/list',
            timeout: backendShortTimeout,
          ),
        ),
      );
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
      final built = _buildMirrorList(backend);
      // 后端新增线路观察探活（审计 P0）：每轮至多懒测 2 条
      // 未转正补充镜像，探活+内容校验连续通过才转正；
      // 不阻塞列表返回、不抢首屏带宽（probe 内部并发封顶）。
      final watch = built
          .where(
            (m) =>
                backendWatchMirrorIds.contains(m.id) && !isWatchPromoted(m.id),
          )
          .take(2)
          .toList();
      if (watch.isNotEmpty) {
        // ignore: unawaited_futures
        probeMirrorLatency(watch, full: true);
      }
      return built;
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
    // 后端有、目录没有的镜像补在后面（备注标明来源）。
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
  /// [userApprovedPlainHttpUrls] 明文 HTTP 标记集透传下载器：
  /// state 只把用户手动添加的自定义镜像线路 URL 放进来，
  /// 内置/后端/直连 http 线路不在集内、下载器逐条拒绝。
  DownloadEngine? _lastEngine;
  List<RaceResult> get raceResults => _lastEngine?.raceResults ?? const [];
  List<RaceLineProgress> get raceLines => _lastEngine?.raceLines ?? const [];

  Future<File> download(
    List<String> urls,
    File dest, {
    int expectedSize = 0,
    String expectedDigest = '',
    int connections = 4,
    DownloadCancelToken? cancelToken,
    Set<String> userApprovedPlainHttpUrls = const {},
    List<int> expectedBps = const [],
    List<int?> routeLatencies = const [],
    List<String> Function(List<String> remaining)? reorderRemaining,
    required DownloadProgress onProgress,
  }) async {
    try {
      // 下次下载先清空上次竞速缓存，进度回调读不到旧竞速条。
      _lastEngine = null;
      _lastEngine = DownloadEngine(userAgent: userAgent);
      return await _lastEngine!.download(
        urls,
        dest,
        expectedSize: expectedSize,
        expectedDigest: expectedDigest,
        connections: connections,
        cancelToken: cancelToken,
        userApprovedPlainHttpUrls: userApprovedPlainHttpUrls,
        expectedBps: expectedBps,
        routeLatencies: routeLatencies,
        reorderRemaining: reorderRemaining,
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
  List<Repo> _toRepos(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map(_parseBackendRepo)
      .where((r) => r.fullName.contains('/'))
      .toList();

  List<Repo> _toGithubRepos(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map(_parseGithubRepo)
      .where((r) => r.fullName.contains('/'))
      .toList();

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
      hasAndroidInstaller: safeBool(o['hasInstallersAndroid']),
      // 后端字段缺失/类型不对时标未知，筛选时核实 Release，
      // 不把「没给字段」冒充「没有安装包」。
      installerUnknown: o['hasInstallersAndroid'] is! bool,
      isFork: o['fork'] is bool
          ? safeBool(o['fork'])
          : (o['isFork'] is bool ? safeBool(o['isFork']) : null),
      archived: o['archived'] is bool
          ? safeBool(o['archived'])
          : (o['isArchived'] is bool ? safeBool(o['isArchived']) : null),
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
      archived: o['archived'] is bool ? safeBool(o['archived']) : null,
      presentFields: {
        if (o.containsKey('description')) 'description',
        if (owner?['avatar_url'] is String) 'ownerAvatar',
        if (o['stargazers_count'] is num) 'stars',
        if (o['forks_count'] is num) 'forks',
        if (o.containsKey('license')) 'licenseName',
        if (o.containsKey('language')) 'language',
        if (o['topics'] is List) 'topics',
        if (o['default_branch'] is String) 'defaultBranch',
        if (o['updated_at'] is String) 'updatedAt',
        if (o['pushed_at'] is String) 'pushedAt',
        if (o['open_issues_count'] is num) 'openIssues',
        if (o.containsKey('homepage')) 'homepage',
      },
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
