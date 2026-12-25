// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 加速器（lhj 定版）：默认关闭，不占用 VPN 通道——
/// 只改 GitApps 自身请求的线路（API/搜索、Release 下载、
/// raw/图片，全部加速档另含登录），其他软件不受影响，
/// 禁止 VpnService。线路池复用现有镜像目录（开源反代/镜像）
/// + raw CDN + 直连，开启时进软件后台静默测连接性（含直连），
/// 自动选最优、直连够快优先直连，失败沿现有切换链回退。
///
/// 两档：
/// - 安全档（默认）：只加速公开匿名请求；登录/Device Flow/
///   带 Token 请求/星标永远直连，Token 绝不发给加速线路。
/// - 全部加速：登录与带 Token 请求也可走加速线路（须用户
///   风险确认后才生效），解决根本访问不了 GitHub 的人；
///   线路不支持时逐条尝试、失败如实回退直连，不假装已加速。
/// 内置下载/搜索镜像只真支持下载与匿名 API 搜索，不冒充能
/// 代理登录；整站镜像与用户自填线路才作登录尝试候选，
/// 是否真通以实际请求结果为准。
library;

import 'dart:async';
import 'dart:io';

import 'l10n.dart';
import 'mirrors.dart';
import 'models.dart';

/// 加速档位：safe 安全档（默认）/ full 全部加速。
const accelModeSafe = 'safe';
const accelModeFull = 'full';

/// 线路用途：一条线路只用于它真支持的用途。
enum AccelUse { api, download, raw, web, auth }

class AccelRoute {
  const AccelRoute({
    required this.id,
    required this.name,
    required this.template,
    required this.uses,
    this.note = '',
    this.isDirect = false,
    this.isCustom = false,
    this.requiresRegistration = false,
    this.registerUrl = '',
    this.manualOnly = false,
    this.ready = true,
    this.enabled = true,
    this.serviceKey = '',
  });

  final String id;
  final String name;

  /// URL 模板（与 Mirror.apply 同口径）；直连为空。
  final String template;
  final Set<AccelUse> uses;
  final String note;
  final bool isDirect;
  final bool isCustom;

  /// 是否需要先在该服务注册/登录才能用（设置里逐条标明）。
  final bool requiresRegistration;

  /// 官方注册/登录页（需注册线路点按打开，不代注册、
  /// 不收集该服务密码）。
  final String registerUrl;

  /// 只能手动使用（如 Gitee 需先导入仓库），不参与自动选线。
  final bool manualOnly;

  /// 是否已就绪：需填地址/密钥的服务没填时为 false，
  /// 不参与自动选线并如实标注，不假装可用。
  final bool ready;

  /// 用户在加速线路列表里单独开关的状态。
  final bool enabled;

  /// 该加速服务自身的密钥（安全存储读入内存，与 GitHub
  /// Token 严格分开，只发给该线路自己的域名）。
  final String serviceKey;

  bool get usable => enabled && ready && !manualOnly;

  bool supports(AccelUse use) => uses.contains(use);

  String apply(String url) {
    if (isDirect) return url;
    if (id == 'jsdelivr' || id == 'statically') {
      final rewritten = _cdnRawRewrite(id, url);
      if (rewritten != null) return rewritten;
    }
    return Mirror(id: id, name: name, urlTemplate: template).apply(url);
  }
}

/// raw CDN 改写：raw.githubusercontent.com/owner/repo/ref/path
/// → jsDelivr / statically 的 gh 形式；非 raw 地址返回 null
/// （CDN 线路只作 raw 用途，不拿去代理下载/API/登录）。
String? _cdnRawRewrite(String id, String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.toLowerCase() != 'raw.githubusercontent.com') {
    return null;
  }
  final seg = uri.pathSegments;
  if (seg.length < 4) return null;
  final owner = seg[0], repo = seg[1], ref = seg[2];
  final rest = seg.sublist(3).join('/');
  return id == 'jsdelivr'
      ? 'https://cdn.jsdelivr.net/gh/$owner/$repo@$ref/$rest'
      : 'https://cdn.statically.io/gh/$owner/$repo/$ref/$rest';
}

/// 用户自填加速地址校验：只认 https、无 userinfo、主机非空；
/// 模板可含 {url}/{path}/{apiPath} 占位符，无占位符则拼接。
bool isValidAccelTemplate(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return false;
  final probe = t
      .replaceAll('{url}', 'https://github.com/')
      .replaceAll('{urlWithoutScheme}', 'github.com/')
      .replaceAll('{apiPath}', 'zen')
      .replaceAll('{path}', '/');
  final uri = Uri.tryParse(probe);
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

/// 加速配置（state 从设置同步；关时一切选线回直连、不测速）。
class AccelConfig {
  const AccelConfig({
    this.enabled = false,
    this.mode = accelModeSafe,
    this.customTemplate = '',
    this.manualRouteId = '',
    this.mirrorOrder = const [],
    this.mirrorDisabled = const [],
    this.routeOrder = const [],
    this.routeDisabled = const [],
    this.serviceAddresses = const {},
    this.serviceKeys = const {},
  });

  final bool enabled;
  final String mode;
  final String customTemplate;

  /// 手动指定线路 id，空=自动选线；'direct'=手动直连。
  final String manualRouteId;
  final List<String> mirrorOrder;
  final List<String> mirrorDisabled;

  /// 加速线路优先级（用户可改；默认免注册在前、需注册在后）。
  final List<String> routeOrder;

  /// 加速线路单独关闭名单。
  final List<String> routeDisabled;

  /// 需注册自建服务填入的地址（服务 id → https 模板）。
  final Map<String, String> serviceAddresses;

  /// 需注册服务的密钥（安全存储读入，只在内存）。
  final Map<String, String> serviceKeys;

  bool get fullMode => enabled && mode == accelModeFull;
}

/// 直连/自填/CDN 线路延迟（毫秒，-1=测失败）；镜像延迟复用
/// mirrors.dart 的 mirrorLatencyMs 同一持久化文件。
final Map<String, int> accelLatencyMs = {};

int? accelLatencyOf(String routeId) =>
    accelLatencyMs[routeId] ?? mirrorLatencyMs[routeId];

/// 需注册/登录的加速服务目录（国内可直连访问其官网注册；
/// 自建类部署在国内云/边缘平台后由用户填地址才参与选线）。
/// 软件不代注册、不收集这些服务的密码；密钥只存安全存储。
class AccelService {
  const AccelService({
    required this.id,
    required this.name,
    required this.registerUrl,
    required this.uses,
    required this.note,
    this.needsAddress = true,
    this.manualOnly = false,
  });
  final String id;
  final String name;
  final String registerUrl;
  final Set<AccelUse> uses;
  final String note;
  final bool needsAddress;
  final bool manualOnly;
}

List<AccelService> get accelServices => [
  AccelService(
    id: 'gitee',
    name: tr('Gitee 镜像', 'Gitee mirror'),
    registerUrl: 'https://gitee.com/signup',
    uses: const {AccelUse.web, AccelUse.download},
    manualOnly: true,
    needsAddress: false,
    note: tr(
      '国内直连；注册后在 Gitee 导入 GitHub 仓库再下载，软件内不自动代理',
      'Direct in mainland China; register, import the GitHub repo into Gitee, then download. Not auto-proxied in-app',
    ),
  ),
  AccelService(
    id: 'cloud_function',
    name: tr('自建云函数加速', 'Self-hosted cloud function'),
    registerUrl: 'https://cloud.tencent.com/register',
    uses: const {
      AccelUse.api,
      AccelUse.download,
      AccelUse.raw,
      AccelUse.web,
      AccelUse.auth,
    },
    note: tr(
      '注册腾讯云/阿里云后部署开源 ghproxy 到云函数，填入地址后国内直连使用',
      'Register Tencent/Alibaba Cloud, deploy open-source ghproxy as a cloud function, paste its address',
    ),
  ),
  AccelService(
    id: 'cloudflare_worker',
    name: tr('自建 Cloudflare Worker', 'Self-hosted Cloudflare Worker'),
    registerUrl: 'https://dash.cloudflare.com/sign-up',
    uses: const {
      AccelUse.api,
      AccelUse.download,
      AccelUse.raw,
      AccelUse.web,
      AccelUse.auth,
    },
    note: tr(
      '注册 Cloudflare 后部署开源加速 Worker，填入地址后使用（连通性以测速为准）',
      'Register Cloudflare, deploy an open-source proxy Worker, paste its address (connectivity per speed test)',
    ),
  ),
  AccelService(
    id: 'deno_deploy',
    name: tr('自建 Deno Deploy', 'Self-hosted Deno Deploy'),
    registerUrl: 'https://dash.deno.com/signin',
    uses: const {
      AccelUse.api,
      AccelUse.download,
      AccelUse.raw,
      AccelUse.web,
      AccelUse.auth,
    },
    note: tr(
      '注册 Deno Deploy 后部署开源加速脚本，填入地址后使用（连通性以测速为准）',
      'Register Deno Deploy, deploy an open-source proxy script, paste its address (connectivity per speed test)',
    ),
  ),
];

/// 免费免登录连接稳定组（2026-12-24 逐条实测：API zen
/// 两次均 200）：默认优先、默认开启。其余免登录线路留在
/// 目录里默认关闭并标注实测状态，用户可自行开启。
const accelStableRouteIds = <String>[
  'edgeone_gh_proxy_org',
  'gh_proxy_org',
  'hk_gh_proxy_org',
  'cdn_gh_proxy_org',
  'v6_gh_proxy_org',
  'v4_gh_proxy_org',
  'axisnow_gh_proxy_org',
  'gh_proxy_com',
  'gh_llkk_cc',
  'ghproxy_icu',
];

/// 默认关闭的加速线路：稳定组之外的全部镜像线路。
List<String> get defaultAccelRouteDisabled => [
  for (final m in builtinMirrors)
    if (!accelStableRouteIds.contains(m.id)) m.id,
];

/// 默认加速优先级：稳定免注册组在前，其余免注册线路、
/// CDN、自填随后，需注册服务最后。用户可在设置里改顺序。
List<String> defaultAccelRouteOrder(List<String> mirrorOrder) {
  final all = resolveMirrors(mirrorOrder, const []).map((m) => m.id).toList();
  return [
    ...accelStableRouteIds.where(all.contains),
    ...all.where((id) => !accelStableRouteIds.contains(id)),
    'jsdelivr',
    'statically',
    'custom',
    for (final s in accelServices) s.id,
  ];
}

class Accelerator {
  Accelerator._();
  static final Accelerator instance = Accelerator._();

  AccelConfig config = const AccelConfig();

  void configure(AccelConfig c) => config = c;

  bool get enabled => config.enabled;
  bool get fullMode => config.fullMode;

  static const directRoute = AccelRoute(
    id: 'direct',
    name: 'GitHub',
    template: '',
    uses: {
      AccelUse.api,
      AccelUse.download,
      AccelUse.raw,
      AccelUse.web,
      AccelUse.auth,
    },
    isDirect: true,
  );

  String get directName => tr('直连 GitHub', 'Direct GitHub');

  /// 线路池：直连 + 已开启镜像（按用户优先级）+ raw CDN +
  /// 用户自填。用途按模板形态如实判定：
  /// - supportsSearch 的镜像 → 匿名 API/搜索
  /// - supportsDownload → Release 下载
  /// - {url} 通用反代 → 另可 raw/图片
  /// - {path} 整站镜像 → 网页与登录尝试（不走 API/下载冒充）
  /// - 自填线路 → 全部用途候选（用户自担，失败回退）
  List<AccelRoute> routes() {
    final out = <AccelRoute>[directRoute];
    final mirrors = resolveMirrors(config.mirrorOrder, const []);
    for (final m in mirrors) {
      final uses = <AccelUse>{};
      if (m.supportsSearch) uses.add(AccelUse.api);
      if (m.supportsDownload) uses.add(AccelUse.download);
      if (m.urlTemplate.contains('{url}')) uses.add(AccelUse.raw);
      if (m.urlTemplate.contains('{path}')) {
        uses
          ..add(AccelUse.web)
          ..add(AccelUse.auth);
      }
      if (uses.isEmpty) continue;
      out.add(
        AccelRoute(
          id: m.id,
          name: m.name,
          template: m.urlTemplate,
          uses: uses,
          note: m.note,
        ),
      );
    }
    out.addAll(const [
      AccelRoute(
        id: 'jsdelivr',
        name: 'jsDelivr CDN',
        template: 'https://cdn.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'statically',
        name: 'statically CDN',
        template: 'https://cdn.statically.io/gh/',
        uses: {AccelUse.raw},
      ),
    ]);
    out.add(
      AccelRoute(
        id: 'custom',
        name: tr('自填加速线路', 'Custom route'),
        template: config.customTemplate.trim(),
        uses: const {
          AccelUse.api,
          AccelUse.download,
          AccelUse.raw,
          AccelUse.web,
          AccelUse.auth,
        },
        isCustom: true,
        ready: isValidAccelTemplate(config.customTemplate),
        note: tr(
          '免注册；填入任意 https 加速地址模板后参与选线',
          'No registration; paste any https proxy address template',
        ),
      ),
    );
    for (final svc in accelServices) {
      final address = (config.serviceAddresses[svc.id] ?? '').trim();
      out.add(
        AccelRoute(
          id: svc.id,
          name: svc.name,
          template: address,
          uses: svc.uses,
          note: svc.note,
          requiresRegistration: true,
          registerUrl: svc.registerUrl,
          manualOnly: svc.manualOnly,
          ready: !svc.needsAddress || isValidAccelTemplate(address),
          serviceKey: config.serviceKeys[svc.id] ?? '',
        ),
      );
    }
    // 单独开关 + 用户优先级排序（直连恒兜底排首位展示，
    // 选线时与线路按延迟/优先级比较，不占线路名额）。
    final disabled = config.routeDisabled.toSet();
    final order = config.routeOrder.isEmpty
        ? defaultAccelRouteOrder(config.mirrorOrder)
        : config.routeOrder;
    int rank(AccelRoute r) {
      if (r.isDirect) return -1;
      final i = order.indexOf(r.id);
      return i < 0 ? 1 << 20 : i;
    }

    final sorted = [
      for (final r in out)
        AccelRoute(
          id: r.id,
          name: r.name,
          template: r.template,
          uses: r.uses,
          note: r.note,
          isDirect: r.isDirect,
          isCustom: r.isCustom,
          requiresRegistration: r.requiresRegistration,
          registerUrl: r.registerUrl,
          manualOnly: r.manualOnly,
          ready: r.ready,
          enabled: r.isDirect || !disabled.contains(r.id),
          serviceKey: r.serviceKey,
        ),
    ]..sort((a, b) => rank(a).compareTo(rank(b)));
    return sorted;
  }

  /// 某用途的候选线路（不含直连），按延迟排序、未测排后。
  List<AccelRoute> candidates(AccelUse use) {
    final list = routes()
        .where((r) => !r.isDirect && r.usable && r.supports(use))
        .toList();
    final indexed = list.indexed.toList();
    indexed.sort((a, b) {
      final la = accelLatencyOf(a.$2.id);
      final lb = accelLatencyOf(b.$2.id);
      final ka = (la == null || la < 0) ? 1 << 30 : la;
      final kb = (lb == null || lb < 0) ? 1 << 30 : lb;
      final by = ka.compareTo(kb);
      return by != 0 ? by : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  /// 自动选线（纯逻辑可单测）：手动指定优先（不支持该用途则
  /// 回自动）；直连测通且不慢于最优线路太多（≤1.2 倍+100ms）
  /// 优先直连；直连测失败/未测而有线路测通则选最快线路；
  /// 都未测则直连优先、靠失败回退链切换，不假装已选好。
  AccelRoute select(
    AccelUse use, {
    Map<String, int>? latencies,
    List<AccelRoute>? pool,
    String? manualRouteId,
  }) {
    final all = pool ?? routes();
    final manual = manualRouteId ?? config.manualRouteId;
    if (manual.isNotEmpty) {
      for (final r in all) {
        if (r.id == manual && (r.isDirect || r.usable) && r.supports(use))
          return r;
      }
    }
    int? lat(String id) =>
        latencies != null ? latencies[id] : accelLatencyOf(id);
    final directLat = lat('direct');
    // 测通的候选（all 已按用户优先级排序）：同等可用性下
    // 尊重优先级——只在高优先级线路明显更慢时才让低优先级
    // （含需注册线路）顶到前面，不只按延迟排。
    final measured = <(AccelRoute, int)>[
      for (final r in all)
        if (!r.isDirect &&
            r.usable &&
            r.supports(use) &&
            lat(r.id) != null &&
            lat(r.id)! >= 0)
          (r, lat(r.id)!),
    ];
    if (measured.isEmpty) return directRoute;
    var bestLat = 1 << 30;
    for (final e in measured) {
      if (e.$2 < bestLat) bestLat = e.$2;
    }
    final chosen = measured.firstWhere(
      (e) => e.$2 <= bestLat * 1.5 + 300,
      orElse: () => measured.first,
    );
    if (directLat != null && directLat >= 0) {
      return directLat <= chosen.$2 * 1.2 + 100 ? directRoute : chosen.$1;
    }
    return chosen.$1;
  }

  /// 当前用途实际首选（加速关时恒直连）。
  AccelRoute selected(AccelUse use) => enabled ? select(use) : directRoute;

  /// 匿名 API 请求的尝试顺序：选中线路 → 其余候选 → 直连。
  /// 加速关时只有直连（原有后端/镜像搜索链不受影响）。
  List<AccelRoute> apiAttemptOrder() {
    if (!enabled) return const [directRoute];
    final first = selected(AccelUse.api);
    final rest = candidates(AccelUse.api)
        .where((r) => r.id != first.id)
        .take(4);
    return [first, ...rest, if (!first.isDirect) directRoute];
  }

  /// 登录码/Device Flow 请求的加速候选（lhj 2026-12-25 定版：
  /// 申请登录码干脆直接走加速器路线）：
  /// 安全档或加速关 → 空（直连，Token 不经线路）；
  /// 全部加速 → 自填/需注册自建 → 整站镜像 → {url} 通用代理
  /// 全部参与并行竞速，谁先真返回登录码谁赢；raw CDN 与
  /// 只能改写 API 的模板改写不了 github.com 登录地址，不参与。
  /// 个别代理对登录 POST 只会重定向/挂住，竞速里会被判失败
  /// 并由其它线路顶上，不再因个别线路不可用就整条排除。
  List<AccelRoute> authAttemptRoutes() {
    if (!fullMode) return const [];
    final all = routes().where((r) => !r.isDirect && r.usable).toList();
    int rank(AccelRoute r) {
      if (r.isCustom || r.requiresRegistration) return 0;
      if (r.supports(AccelUse.auth)) return 1; // 整站镜像 {path}
      if (r.template.contains('{url}')) return 2; // 通用代理
      return 3; // raw CDN / API 专用，改写不了登录地址
    }

    final list = all.where((r) => rank(r) < 3).toList()
      ..sort((a, b) {
        final by = rank(a).compareTo(rank(b));
        if (by != 0) return by;
        final la = accelLatencyOf(a.id);
        final lb = accelLatencyOf(b.id);
        final ka = (la == null || la < 0) ? 1 << 30 : la;
        final kb = (lb == null || lb < 0) ? 1 << 30 : lb;
        return ka.compareTo(kb);
      });
    // 手动指定线路排最前（支持登录尝试时）。
    final manual = config.manualRouteId;
    if (manual.isNotEmpty && manual != 'direct') {
      final i = list.indexWhere((r) => r.id == manual);
      if (i > 0) list.insert(0, list.removeAt(i));
    }
    return list.take(12).toList();
  }

  /// 内置浏览器 GitHub 网页改写：仅全部加速档改写 github.com
  /// 页面（含登录/授权/账号设置）；安全档与关闭时直连，
  /// Cookie 只留在改写后的线路域名下，不串到无关域名。
  String webUrl(String url) {
    if (!fullMode) return url;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'github.com') {
      return url;
    }
    final route = selected(AccelUse.web);
    if (route.isDirect) {
      // 未测速/无整站线路测通时，取首个整站镜像或自填尝试，
      // 失败用户可在浏览器里改走系统浏览器/切回安全档。
      final cands = candidates(AccelUse.web);
      if (cands.isEmpty) return url;
      return cands.first.apply(url);
    }
    return route.apply(url);
  }

  /// raw/图片地址改写（头像等）：加速开且选中非直连线路时
  /// 改写，失败由调用方回退原地址。
  String rawUrl(String url) {
    if (!enabled) return url;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return url;
    final host = uri.host.toLowerCase();
    if (host != 'raw.githubusercontent.com' &&
        !host.endsWith('.githubusercontent.com')) {
      return url;
    }
    final route = selected(AccelUse.raw);
    if (route.isDirect) return url;
    final rewritten = route.apply(url);
    return rewritten == url ? url : rewritten;
  }
}

bool _probingAccel = false;

/// 后台静默测速（含直连一起比）：复用镜像延迟探活，
/// 另测直连与自填/CDN。加速关时调用方不得调用（不测速）。
/// 返回合并结果供持久化（与 mirror_latency.json 同文件）。
Future<Map<String, int>> probeAccelerator() async {
  if (_probingAccel) {
    return {...mirrorLatencyMs, ...accelLatencyMs};
  }
  _probingAccel = true;
  try {
    final accel = Accelerator.instance;
    final usableIds = accel
        .routes()
        .where((r) => r.usable)
        .map((r) => r.id)
        .toSet();
    final mirrors = resolveMirrors(
      accel.config.mirrorOrder,
      const [],
      forDownload: true,
    ).where((m) => usableIds.contains(m.id)).toList();
    Future<void> probeOne(String id, String url) async {
      final sw = Stopwatch()..start();
      HttpClient? client;
      try {
        client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
        final req = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 4));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
        final resp = await req.close().timeout(const Duration(seconds: 4));
        sw.stop();
        accelLatencyMs[id] = resp.statusCode >= 500
            ? -1
            : sw.elapsedMilliseconds;
        await resp.drain<void>().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
      } catch (_) {
        accelLatencyMs[id] = -1;
      } finally {
        client?.close(force: true);
      }
    }

    await Future.wait([
      probeMirrorLatency(mirrors),
      probeOne('direct', 'https://github.com/favicon.ico'),
      probeOne(
        'jsdelivr',
        'https://cdn.jsdelivr.net/gh/github/gitignore@main/README.md',
      ),
      probeOne(
        'statically',
        'https://cdn.statically.io/gh/github/gitignore/main/README.md',
      ),
      if (isValidAccelTemplate(accel.config.customTemplate))
        probeOne(
          'custom',
          AccelRoute(
            id: 'custom',
            name: 'custom',
            template: accel.config.customTemplate.trim(),
            uses: const {AccelUse.api},
            isCustom: true,
          ).apply('https://github.com/favicon.ico'),
        ),
    ]);
    return {...mirrorLatencyMs, ...accelLatencyMs};
  } finally {
    _probingAccel = false;
  }
}
