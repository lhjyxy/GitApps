// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 加速器（lhj 定版）：默认关闭，不占用 VPN 通道——
/// 只改 GitApps 自身请求的线路（API/搜索、Release 下载、
/// raw/图片，全部加速档另含登录），其他软件不受影响，
/// 禁止 VpnService。线路池复用现有镜像目录（开源反代/镜像）
/// + raw CDN + 直连，开启时进软件后台静默测连接性（含直连），
/// 自动选最优、直连够快优先直连，失败沿现有切换链回退。
///
/// 两档：
/// - 安全档：只加速公开匿名请求；登录/Device Flow/
///   带 Token 请求/星标永远直连，Token 绝不发给加速线路。
/// - 全部加速（默认）：申请登录码/轮询/带 Token 请求也可走
///   加速线路（须用户风险确认后才生效），解决根本访问不了
///   GitHub 的人；线路不支持时逐条尝试、失败如实回退直连，
///   不假装已加速。例外：授权页等凭据页（输密码/2FA）任何
///   档位永远直连官方地址，不改写到线路（找茬 P1-2）。
/// 内置下载/搜索镜像只真支持下载与匿名 API 搜索，不冒充能
/// 代理登录；整站镜像与用户自填线路才作登录尝试候选，
/// 是否真通以实际请求结果为准。
library;

import 'dart:async';
import 'dart:io';

import 'github_preload.dart' show backgroundWorkPaused;
import 'l10n.dart';
import 'mirrors.dart';
import 'models.dart';
import 'perf.dart';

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
    if (rawCdnRouteIds.contains(id)) {
      // raw CDN 只改写 raw 地址；非 raw（Release/API/网页）
      // 原样返回，绝不拼接模板冒充代理（单文件 ≤20MB、
      // 不能下 Release 的边界靠用途+此处双守）。
      return _cdnRawRewrite(id, url) ?? url;
    }
    return Mirror(id: id, name: name, urlTemplate: template).apply(url);
  }
}

/// raw CDN 线路 id 全集（受镜像总开关约束，默认全部开启；
/// jsdmirror 国内主力靠前、jsd.onmicrosoft 有全站共享限速
/// 轮换靠后勿独占，见 defaultAccelRouteOrder 顺序）。
const rawCdnRouteIds = <String>{
  'jsdmirror',
  'jsdmirror_cn',
  'jsdelivr',
  'raw_githack',
  'rawcdn_githack',
  'jsdelivr_fastly',
  'jsdelivr_gcore',
  'jsdelivr_testingcf',
  'jsdelivr_quantil',
  'jsdelivr_originfastly',
  'jsd_onmicrosoft',
  'statically',
};

/// jsDelivr 形式 CDN 主机表（/gh/owner/repo@ref/path）：
/// 官方多域名 + 国内镜像 jsdmirror + 限速轮换 onmicrosoft。
const _jsdelivrFormHosts = <String, String>{
  'jsdmirror': 'cdn.jsdmirror.com',
  'jsdmirror_cn': 'cdn.jsdmirror.cn',
  'jsdelivr': 'cdn.jsdelivr.net',
  'jsdelivr_fastly': 'fastly.jsdelivr.net',
  'jsdelivr_gcore': 'gcore.jsdelivr.net',
  'jsdelivr_testingcf': 'testingcf.jsdelivr.net',
  'jsdelivr_quantil': 'quantil.jsdelivr.net',
  'jsdelivr_originfastly': 'originfastly.jsdelivr.net',
  'jsd_onmicrosoft': 'jsd.onmicrosoft.cn',
};

/// raw CDN 改写：raw.githubusercontent.com/owner/repo/ref/path
/// → 各 CDN 的 gh 形式；非 raw 地址返回 null（CDN 线路只作
/// raw 用途，不拿去代理下载/API/登录，调用方回退原址
/// 不改写）。private-user-images 等非 raw 主机一律
/// null（铁律：禁任何第三方，见 rawUrl 守卫）。
///
/// 含斜杠分支（ref 多段，如 feature/foo）：raw 路径里
/// ref 与 path 边界不可知，绝不猜拆——jsDelivr 形式
/// 只在 repo 后插入 `@`、其余段原序保留
/// （owner/repo@feature/foo/path），githack/statically
/// 形式整段透传，CDN 侧按自身规则解析 ref。
/// 编码：pathSegments 是解码值，逐段 encodeComponent
/// 再拼（空格/#/?/%/中文等正确再编码，不裸拼解码串
/// 改义）；query 原样保留（uri.query 为编码形态），
/// fragment 同样保留。
String? _cdnRawRewrite(String id, String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.toLowerCase() != 'raw.githubusercontent.com' ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && uri.port != 443)) {
    return null;
  }
  final seg = uri.pathSegments;
  if (seg.length < 4 || seg.any((s) => s.isEmpty)) return null;
  final owner = Uri.encodeComponent(seg[0]);
  final repo = Uri.encodeComponent(seg[1]);
  // ref+path 全部段（含斜杠分支的多段 ref）原序编码保留。
  final tail = seg.sublist(2).map(Uri.encodeComponent).join('/');
  final suffix =
      '${uri.hasQuery ? '?${uri.query}' : ''}'
      '${uri.hasFragment ? '#${uri.fragment}' : ''}';
  final jsdHost = _jsdelivrFormHosts[id];
  if (jsdHost != null) {
    return 'https://$jsdHost/gh/$owner/$repo@$tail$suffix';
  }
  return switch (id) {
    'raw_githack' => 'https://raw.githack.com/$owner/$repo/$tail$suffix',
    'rawcdn_githack' => 'https://rawcdn.githack.com/$owner/$repo/$tail$suffix',
    'statically' => 'https://cdn.statically.io/gh/$owner/$repo/$tail$suffix',
    _ => null,
  };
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
    this.mirrorEnabled,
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

  /// 镜像总开关（settings.mirrorEnabled）：关时内置镜像与
  /// raw CDN 线路一律不参与加速选线（真直连，自填/自建
  /// 线路不受影响）。null=不改当前总开关状态，兼容尚未
  /// 透传此字段的同步方，避免同步配置时把总开关顶回开。
  final bool? mirrorEnabled;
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

/// 线路延迟别名（找茬 P1-4）：与 mirrors.dart 的
/// [routeLatencyMs] 是同一张表（同一对象），镜像/直连/CDN/
/// 自填共用单一数据源，不再两表合并时旧值盖新值。
Map<String, int> get accelLatencyMs => routeLatencyMs;

int? accelLatencyOf(String routeId) => routeLatencyMs[routeId];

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

/// 免费免登录连接稳定组（2026-12-25 复核：gh.llkk.cc 近期
/// 超时移出，ghproxy.net/ghproxy.1888866.xyz 实测入选）：
/// 默认优先、默认开启；目录内其余核实存活线路默认开启作
/// 兜底池，测速排序后才进尝试名单。
const accelStableRouteIds = <String>[
  'edgeone_gh_proxy_org',
  'gh_proxy_org',
  'hk_gh_proxy_org',
  'cdn_gh_proxy_org',
  'v6_gh_proxy_org',
  'v4_gh_proxy_org',
  'axisnow_gh_proxy_org',
  'gh_proxy_com',
  'ghproxy_net',
  'ghproxy_1888866',
  'ghproxy_icu',
];

/// 默认关闭的加速线路：只关目录里默认关的（已死/需注册
/// Key/未核实不安全）；核实存活的全部默认开启进加速池
/// （lhj 2026-12-25），稳定组只决定优先级靠前，尝试名单
/// 由测速排序截取，池大不等于串行逐条等。
List<String> get defaultAccelRouteDisabled => [
  for (final m in builtinMirrors)
    if (!m.defaultEnabled) m.id,
];

/// 默认加速优先级：稳定免注册组在前，其余免注册线路、
/// CDN、自填随后，需注册服务最后。用户可在设置里改顺序。
List<String> defaultAccelRouteOrder(List<String> mirrorOrder) {
  final all = resolveMirrors(mirrorOrder, const []).map((m) => m.id).toList();
  return [
    ...accelStableRouteIds.where(all.contains),
    ...all.where((id) => !accelStableRouteIds.contains(id)),
    // raw CDN 默认全部开启：jsdmirror 国内主力最前，
    // githack 近实时/强缓存次之，jsDelivr 多域名轮换，
    // onmicrosoft 全站共享限速靠后勿独占。
    'jsdmirror',
    'jsdmirror_cn',
    'jsdelivr',
    'raw_githack',
    'rawcdn_githack',
    'jsdelivr_fastly',
    'jsdelivr_gcore',
    'jsdelivr_testingcf',
    'jsdelivr_quantil',
    'jsdelivr_originfastly',
    'jsd_onmicrosoft',
    'statically',
    'custom',
    for (final s in accelServices) s.id,
  ];
}

/// 已知加速镜像域名 + 模板路径前缀（找茬 P1-3 页内拦截）：
/// 内置浏览器据此区分「镜像域名下的 GitHub 凭据路径」与
/// 无关站点的同名路径（如酷安 /login），前者改写回
/// github.com 直连，后者绝不误拦。前缀是模板占位符前的
/// 路径（如 https://host/gh/{path} 的 /gh），无前缀为空。
class WebMirrorSpec {
  const WebMirrorSpec({required this.host, this.prefix = ''});
  final String host;
  final String prefix;

  /// 传给原生 WebView 的编码（host|prefix），原生同口径拦截。
  String get encoded => '$host|$prefix';

  @override
  bool operator ==(Object other) =>
      other is WebMirrorSpec && other.host == host && other.prefix == prefix;

  @override
  int get hashCode => Object.hash(host, prefix);
}

/// 从加速模板解析镜像域名与路径前缀（纯逻辑可单测）：
/// 占位符前的路径即前缀，query 形式（/?{url}）前缀为空；
/// 模板非法/无主机返回 null。
WebMirrorSpec? webMirrorSpecOfTemplate(String template) {
  final t = template.trim();
  if (t.isEmpty) return null;
  final brace = t.indexOf('{');
  final head = brace < 0 ? t : t.substring(0, brace);
  final uri = Uri.tryParse(
    head.endsWith('/') || head.isEmpty ? head : '$head/',
  );
  final host = uri?.host.toLowerCase() ?? '';
  if (host.isEmpty || host == 'github.com') return null;
  var prefix = uri?.path ?? '';
  if (prefix.endsWith('/')) prefix = prefix.substring(0, prefix.length - 1);
  return WebMirrorSpec(host: host, prefix: prefix.toLowerCase());
}

class Accelerator {
  Accelerator._();
  static final Accelerator instance = Accelerator._();

  AccelConfig config = const AccelConfig();

  /// 配置变化监听（找茬 P1-3）：登录层据此复核缓存的胜出
  /// 线路，切安全档/关加速/禁用线路后缓存立即失效，不等
  /// 下一次轮询才发现。监听方只做轻量复核，不得回调 configure。
  final List<void Function()> _configListeners = [];

  void addConfigListener(void Function() listener) =>
      _configListeners.add(listener);

  static bool _sameIds(List<String> a, List<String> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((e) => e);

  static bool _sameMap(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  static bool _sameConfig(AccelConfig a, AccelConfig b) =>
      a.enabled == b.enabled &&
      a.mirrorEnabled == b.mirrorEnabled &&
      a.mode == b.mode &&
      a.customTemplate == b.customTemplate &&
      a.manualRouteId == b.manualRouteId &&
      _sameIds(a.mirrorOrder, b.mirrorOrder) &&
      _sameIds(a.mirrorDisabled, b.mirrorDisabled) &&
      _sameIds(a.routeOrder, b.routeOrder) &&
      _sameIds(a.routeDisabled, b.routeDisabled) &&
      _sameMap(a.serviceAddresses, b.serviceAddresses) &&
      _sameMap(a.serviceKeys, b.serviceKeys);

  /// 镜像总开关当前状态：由设置切换/载入存档时经
  /// [setMirrorMasterEnabled] 同步，或经 [AccelConfig.mirrorEnabled]
  /// 显式透传。关时内置镜像与 raw CDN 线路在 [routes] 里
  /// 一律禁用，加速的下载/API/登录/网页/raw 选线只剩
  /// 直连与用户自填/自建线路，不借加速漏用镜像。
  bool _mirrorMasterEnabled = true;
  bool get mirrorMasterEnabled => _mirrorMasterEnabled;

  /// 同步镜像总开关：真变化才通知监听方（登录层据此立即
  /// 复核缓存的胜出线路，关总开关后不得继续把登录请求
  /// 发给内置镜像）。
  void setMirrorMasterEnabled(bool enabled) {
    if (_mirrorMasterEnabled == enabled) return;
    _mirrorMasterEnabled = enabled;
    final c = config;
    config = AccelConfig(
      enabled: c.enabled,
      mirrorEnabled: enabled,
      mode: c.mode,
      customTemplate: c.customTemplate,
      manualRouteId: c.manualRouteId,
      mirrorOrder: c.mirrorOrder,
      mirrorDisabled: c.mirrorDisabled,
      routeOrder: c.routeOrder,
      routeDisabled: c.routeDisabled,
      serviceAddresses: c.serviceAddresses,
      serviceKeys: c.serviceKeys,
    );
    for (final listener in List.of(_configListeners)) {
      listener();
    }
  }

  /// 状态层反复同步同一份配置时无变化直接返回、不通知监听方
  /// （旧实现每次同步都通知，登录层反复复核缓存胜出线路）；
  /// 任一字段真变了才换配置并通知。
  void configure(AccelConfig c) {
    // 存快照拷贝：调用方传的是 settings 的列表/密钥 map
    // 本体且会原地改（保存密钥、启停线路），存引用会让
    // 下次 configure 把已变的值与自己比、误判无变化不通知。
    // mirrorEnabled 未透传（null）时保留当前总开关状态，
    // 不被例行同步顶回开。
    final effectiveMirrorEnabled = c.mirrorEnabled ?? _mirrorMasterEnabled;
    final next = AccelConfig(
      enabled: c.enabled,
      mirrorEnabled: effectiveMirrorEnabled,
      mode: c.mode,
      customTemplate: c.customTemplate,
      manualRouteId: c.manualRouteId,
      mirrorOrder: List.of(c.mirrorOrder),
      mirrorDisabled: List.of(c.mirrorDisabled),
      routeOrder: List.of(c.routeOrder),
      routeDisabled: List.of(c.routeDisabled),
      serviceAddresses: Map.of(c.serviceAddresses),
      serviceKeys: Map.of(c.serviceKeys),
    );
    if (_sameConfig(config, next) &&
        effectiveMirrorEnabled == _mirrorMasterEnabled) {
      return;
    }
    config = next;
    _mirrorMasterEnabled = effectiveMirrorEnabled;
    for (final listener in List.of(_configListeners)) {
      listener();
    }
  }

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
    final mirrors = resolveMirrors(config.mirrorOrder, config.mirrorDisabled);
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
        id: 'jsdmirror',
        name: 'jsdmirror CDN',
        template: 'https://cdn.jsdmirror.com/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdmirror_cn',
        name: 'jsdmirror.cn CDN',
        template: 'https://cdn.jsdmirror.cn/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr',
        name: 'jsDelivr CDN',
        template: 'https://cdn.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'raw_githack',
        name: 'raw.githack.com',
        template: 'https://raw.githack.com/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'rawcdn_githack',
        name: 'rawcdn.githack.com',
        template: 'https://rawcdn.githack.com/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr_fastly',
        name: 'fastly.jsdelivr.net',
        template: 'https://fastly.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr_gcore',
        name: 'gcore.jsdelivr.net',
        template: 'https://gcore.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr_testingcf',
        name: 'testingcf.jsdelivr.net',
        template: 'https://testingcf.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr_quantil',
        name: 'quantil.jsdelivr.net',
        template: 'https://quantil.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsdelivr_originfastly',
        name: 'originfastly.jsdelivr.net',
        template: 'https://originfastly.jsdelivr.net/gh/',
        uses: {AccelUse.raw},
      ),
      AccelRoute(
        id: 'jsd_onmicrosoft',
        name: 'jsd.onmicrosoft.cn',
        template: 'https://jsd.onmicrosoft.cn/gh/',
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

    // 镜像总开关关：内置镜像与 raw CDN 线路一律禁用
    // （仍列出供设置页展示，自填/自建线路不受影响），
    // 选线/候选/登录尝试/网页与 raw 改写都走 usable
    // 判定，单点收口防漏用。
    final mirrorRouteIds = <String>{
      for (final m in mirrors) m.id,
      ...rawCdnRouteIds,
    };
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
          enabled:
              r.isDirect ||
              (!disabled.contains(r.id) &&
                  (_mirrorMasterEnabled || !mirrorRouteIds.contains(r.id))),
          serviceKey: r.serviceKey,
        ),
    ]..sort((a, b) => rank(a).compareTo(rank(b)));
    return sorted;
  }

  /// 某用途的候选线路（不含直连），按延迟三档排序：
  /// 测通（低延迟在前）< 未测 < 测失败，同档保持用户
  /// 优先级顺序（见 mirrors.dart compareRouteLatency）。
  List<AccelRoute> candidates(AccelUse use) {
    final list = routes()
        .where((r) => !r.isDirect && r.usable && r.supports(use))
        .toList();
    final indexed = list.indexed.toList();
    indexed.sort((a, b) {
      final by = compareRouteLatency(
        accelLatencyOf(a.$2.id),
        accelLatencyOf(b.$2.id),
      );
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
        if (r.id == manual && (r.isDirect || r.usable) && r.supports(use)) {
          return r;
        }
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
  /// 慢网 A 档：已知测死（延迟 -1）的线路不进尝试名单
  /// （含垫底直连，手动指定直连除外），未测线路至多 1 条
  /// （首选本身未测也计入）——慢网下每多试一条死线/未测
  /// 线就多等一份单线预算，竞速名额留给测通线路。
  /// 手动指定的首选线路不受此限（用户显式选择照常先试）。
  List<AccelRoute> apiAttemptOrder() {
    if (!enabled) return const [directRoute];
    final first = selected(AccelUse.api);
    final rest = <AccelRoute>[];
    var unmeasured = (!first.isDirect && accelLatencyOf(first.id) == null)
        ? 1
        : 0;
    for (final r in candidates(AccelUse.api)) {
      if (r.id == first.id) continue;
      final lat = accelLatencyOf(r.id);
      if (lat != null && lat < 0) continue; // 已知测死，不试。
      if (lat == null && ++unmeasured > 1) continue; // 未测至多 1 条。
      rest.add(r);
      if (rest.length >= 4) break;
    }
    final directLat = accelLatencyOf('direct');
    final includeDirect =
        !first.isDirect &&
        (config.manualRouteId == 'direct' ||
            directLat == null ||
            directLat >= 0);
    return [first, ...rest, if (includeDirect) directRoute];
  }

  /// 登录码/Device Flow 请求的加速候选（lhj 2026-12-25 定版：
  /// 申请登录码干脆直接走加速器路线）：
  /// 安全档或加速关 → 空（直连，Token 不经线路）；
  /// 全部加速 → 自填/需注册自建 → 整站镜像 → {url} 通用代理
  /// 全部参与并行竞速，谁先真返回登录码谁赢；raw CDN 与
  /// 只能改写 API 的模板改写不了 github.com 登录地址，不参与。
  /// 个别代理对登录 POST 只会重定向/挂住，竞速里会被判失败
  /// 并由其它线路顶上，不再因个别线路不可用就整条排除。
  /// 登录尝试资格分级：自填/自建 0、整站镜像 1、通用代理 2、
  /// 改写不了登录地址 3（raw CDN / API 专用）。
  int _authRank(AccelRoute r) {
    if (r.isCustom || r.requiresRegistration) return 0;
    if (r.supports(AccelUse.auth)) return 1; // 整站镜像 {path}
    if (r.template.contains('{url}')) return 2; // 通用代理
    return 3;
  }

  List<AccelRoute> authAttemptRoutes() {
    if (!fullMode) return const [];
    // 手动指定直连时尊重设置，登录也不走加速线路。
    if (config.manualRouteId == 'direct') return const [];
    final all = routes().where((r) => !r.isDirect && r.usable).toList();
    int rank(AccelRoute r) => _authRank(r);

    final indexed = all.where((r) => rank(r) < 3).toList().indexed.toList()
      ..sort((a, b) {
        final by = rank(a.$2).compareTo(rank(b.$2));
        if (by != 0) return by;
        // 同级内延迟三档：测通 < 未测 < 测失败，同档保原序。
        final byLatency = compareRouteLatency(
          accelLatencyOf(a.$2.id),
          accelLatencyOf(b.$2.id),
        );
        return byLatency != 0 ? byLatency : a.$1.compareTo(b.$1);
      });
    final list = [for (final e in indexed) e.$2];
    // 手动指定线路排最前（支持登录尝试时）。
    final manual = config.manualRouteId;
    if (manual.isNotEmpty && manual != 'direct') {
      final i = list.indexWhere((r) => r.id == manual);
      if (i > 0) list.insert(0, list.removeAt(i));
    }
    return list.take(12).toList();
  }

  /// 复核登录层缓存的胜出线路在当前配置下是否仍可用
  /// （找茬 P1-3）：切安全档/关加速/手动直连/手动指定其它
  /// 线路/禁用该线路（含镜像层禁用）/改了自填地址或密钥，
  /// 任一成立都返回 null，调用方须弃用缓存走直连，不得把
  /// device_code/Token 继续发给已不被允许的第三方。仍可用
  /// 时返回按当前配置重建的线路（模板/密钥以当前为准）。
  AccelRoute? revalidateAuthRoute(AccelRoute cached) {
    if (!fullMode) return null;
    final manual = config.manualRouteId;
    if (manual == 'direct') return null;
    if (manual.isNotEmpty && manual != cached.id) return null;
    for (final route in routes()) {
      if (route.id != cached.id) continue;
      if (route.isDirect || !route.usable || _authRank(route) >= 3) {
        return null;
      }
      // 地址/密钥变了等于换了运营方：旧胜出结论作废，须重新竞速。
      if (route.template != cached.template ||
          route.serviceKey != cached.serviceKey) {
        return null;
      }
      return route;
    }
    return null;
  }

  /// 凭据路径顶层段：登录/会话/账号设置/注册/找回密码/
  /// 退出/二次验证仪式等，永远直连官方地址，任何档位都
  /// 不改写到加速线路，密码与二次验证码不经线路运营方
  /// （找茬 P1-2 入口拦截、P1-3 页内跳转拦截共用此表，
  /// 原生 WebViewPlatformView.kt 同口径镜像一份）。
  static const credentialWebPathRoots = <String>[
    '/login',
    '/session',
    '/sessions',
    '/settings',
    '/join',
    '/signup',
    '/password_reset',
    '/account_recovery',
    '/logout',
    '/two-factor',
    '/webauthn',
    '/u2f',
  ];

  /// 路径归一（纯逻辑可单测）：多重百分号解码、反斜杠、
  /// 重复斜杠、. 与 .. 段、小写一并收口，防 /%6cogin、
  /// //login、/x/../login 等绕过凭据判定；解码失败保留
  /// 原样继续判定，不抛错。
  static String normalizeWebPath(String path) {
    var p = path.trim();
    for (var i = 0; i < 3; i++) {
      try {
        final decoded = Uri.decodeComponent(p);
        if (decoded == p) break;
        p = decoded;
      } catch (_) {
        break;
      }
    }
    p = p.toLowerCase().replaceAll('\\', '/');
    final segments = <String>[];
    for (final seg in p.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (segments.isNotEmpty) segments.removeLast();
        continue;
      }
      segments.add(seg);
    }
    return '/${segments.join('/')}';
  }

  /// 凭据页判定：只认顶层段（/owner/login 是仓库页不误拦），
  /// 另含组织/企业设置 /orgs/<名>/settings 等账号级设置。
  static bool isCredentialWebPath(String path) {
    final p = normalizeWebPath(path);
    for (final root in credentialWebPathRoots) {
      if (p == root || p.startsWith('$root/')) return true;
    }
    return RegExp(r'^/(orgs|organizations|enterprises)/[^/]+/settings(/|$)')
        .hasMatch(p);
  }

  /// 全部已知加速镜像域名（纯逻辑可单测）：内置目录全部
  /// 线路（含默认关/用户已关的——手动打开其域名同样是
  /// GitHub 镜像，凭据路径照样改直连）+ 自填 + 需注册
  /// 自建地址。无关站点不在表内，页内 /login 不误拦。
  List<WebMirrorSpec> webMirrorSpecs() {
    final specs = <WebMirrorSpec>{};
    for (final m in builtinMirrors) {
      final spec = webMirrorSpecOfTemplate(m.urlTemplate);
      if (spec != null) specs.add(spec);
    }
    for (final template in [
      config.customTemplate,
      ...config.serviceAddresses.values,
    ]) {
      final spec = webMirrorSpecOfTemplate(template);
      if (spec != null) specs.add(spec);
    }
    return specs.toList();
  }

  /// 镜像域名下凭据路径 → github.com 直连地址（纯逻辑可
  /// 单测，找茬 P1-3）：整站镜像页内相对跳转 /login 等在
  /// 镜像域名解析、{url} 代理内嵌 /https://github.com/login、
  /// 带模板前缀 /gh/login 三种形态都改回官方直连并保留
  /// query/fragment；普通页内跳转、无关站点同名路径、
  /// 已在 github.com 的地址一律返回 null 不误拦。
  String? credentialDirectUrl(String url, {List<WebMirrorSpec>? specs}) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    final host = uri.host.toLowerCase();
    if (host.isEmpty || host == 'github.com') return null;
    final matched = [
      for (final spec in specs ?? webMirrorSpecs())
        if (host == spec.host || host == 'www.${spec.host}') spec,
    ];
    if (matched.isEmpty) return null;
    // 候选 GitHub 路径：原路径、剥模板前缀、剥内嵌官方地址。
    final candidates = <String>{uri.path};
    for (final spec in matched) {
      final prefix = spec.prefix;
      if (prefix.isNotEmpty &&
          (uri.path.toLowerCase() == prefix ||
              uri.path.toLowerCase().startsWith('$prefix/'))) {
        candidates.add(uri.path.substring(prefix.length));
      }
    }
    for (final candidate in List.of(candidates)) {
      final embedded = RegExp(
        r'^/(?:https?:/+)?github\.com(/.*)?$',
        caseSensitive: false,
      ).firstMatch(normalizeWebPath(candidate));
      if (embedded != null) candidates.add(embedded.group(1) ?? '/');
    }
    for (final candidate in candidates) {
      if (!isCredentialWebPath(candidate)) continue;
      final path = normalizeWebPath(candidate);
      // query/fragment 原样拼接保留编码，不经 Uri 构造二次编码。
      return 'https://github.com$path'
          '${uri.hasQuery ? '?${uri.query}' : ''}'
          '${uri.hasFragment ? '#${uri.fragment}' : ''}';
    }
    return null;
  }

  /// 凭据 POST 被拦截后改走的官方 GET 页面（纯逻辑可单测）：
  /// POST 本体（含密码）绝不经镜像、也无法原样重放，改开
  /// 对应官方页面让用户在官方地址重新操作；/session 类
  /// 回登录页，/logout 回首页，其余回同路径官方页。
  static String credentialPostDirectPath(String path) {
    final p = normalizeWebPath(path);
    if (p == '/session' ||
        p.startsWith('/session/') ||
        p == '/sessions' ||
        p.startsWith('/sessions/')) {
      return '/login';
    }
    if (p == '/logout' || p.startsWith('/logout/')) return '/';
    return p;
  }

  /// 内置浏览器 GitHub 网页改写：仅全部加速档改写 github.com
  /// 普通页面；登录/授权/账号设置等凭据页永远直连不改写
  /// （见 [isCredentialWebPath]）；安全档与关闭时直连，
  /// Cookie 只留在改写后的线路域名下，不串到无关域名。
  String webUrl(String url) {
    if (!fullMode) return url;
    if (config.manualRouteId == 'direct') return url;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'github.com') {
      return url;
    }
    if (isCredentialWebPath(uri.path)) return url;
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

  /// 匿名网页数据兜底的尝试地址序（作者主页 410 根因修复）：
  /// 旧口径只试 webUrl 一条加速线+直连，选中镜像回 410
  /// （镜像下线/不支持该路径）且直连不通时整页死。数据
  /// 读取不带 Cookie/凭据，与 API 竞速同口径：加速开即
  /// 按 web 候选序逐条换线（测死线跳过、至多 5 条），
  /// 直连垫底；手动指定直连/加速关只直连。
  List<String> dataWebAttemptUrls(String url) {
    if (!enabled || config.manualRouteId == 'direct') return [url];
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.toLowerCase() != 'github.com' ||
        isCredentialWebPath(uri.path)) {
      return [url];
    }
    final urls = <String>[];
    void add(String u) {
      if (u.isNotEmpty && !urls.contains(u)) urls.add(u);
    }

    final first = selected(AccelUse.web);
    if (!first.isDirect) add(first.apply(url));
    for (final r in candidates(AccelUse.web)) {
      if (urls.length >= 5) break;
      final lat = accelLatencyOf(r.id);
      if (lat != null && lat < 0) continue;
      add(r.apply(url));
    }
    add(url);
    return urls;
  }

  /// raw/图片地址改写（头像等）：加速开且选中非直连线路时
  /// 改写，失败由调用方回退原地址。
  String rawUrl(String url) {
    if (!enabled) return url;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return url;
    final host = uri.host.toLowerCase();
    // v1.6.2.0 铁律：private-user-images 禁任何第三方，
    // 加速镜像也不改写，只直连原址。
    if (host == 'private-user-images.githubusercontent.com' ||
        host.startsWith('private-user-images.')) {
      return url;
    }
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

/// 后台静默测速（含直连一起比）：测已开启的下载镜像，
/// 另测直连与自填/CDN。加速关时调用方不得调用（不测速）。
/// 启动口径（慢网 A 档）：镜像只测三档排序 Top 8、全部
/// 探针（含直连/CDN/自填）共用 3 并发队列，不与首屏抢
/// 连接；手动测速传 [full]=true 才全量测已开启镜像
/// （并发仍 3）。返回单一延迟表快照供持久化
/// （mirror_latency.json，落盘格式见 routeLatencyToJson，
/// 含测得时刻防旧盖新）。
Future<Map<String, int>> probeAccelerator({bool full = false}) async {
  // 登录流程进行时暂停后台测速：不新发起，已在跑的 worker
  // 测完手头一条即停（见 worker 循环），未测不记失败。
  if (backgroundWorkPaused) return Map.of(routeLatencyMs);
  if (_probingAccel) {
    return Map.of(routeLatencyMs);
  }
  _probingAccel = true;
  // 本轮探针统一轮次时刻：streak 同轮去重靠它（见
  // mirrors.recordRouteLatency），与镜像探针同分钟
  // 撞车也只计一次，不一轮刷满转正计数。
  final roundAtMs = DateTime.now().millisecondsSinceEpoch;
  try {
    final accel = Accelerator.instance;
    // 测速池与下载池统一（已开启的下载镜像），启动只取
    // 三档排序 Top 8：测通低延迟优先、未测补位进名单、
    // 已知测死垫底不占启动名额；其余线路靠实际请求与
    // 手动全量测速更新。
    // 镜像总开关关时不探内置镜像（不向镜像域名发请求），
    // 只测直连与自填线路。
    final mirrors = accel.mirrorMasterEnabled
        ? startupProbeMirrors(
            resolveMirrors(
              accel.config.mirrorOrder,
              accel.config.mirrorDisabled,
              forDownload: true,
            ),
            full: full,
          )
        : const <Mirror>[];
    Future<void> probeOne(String id, String url) async {
      final sw = Stopwatch()..start();
      HttpClient? client;
      try {
        client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..userAgent = routeProbeUserAgent;
        final req = await client
            .getUrl(Uri.parse(url))
            .timeout(const Duration(seconds: 4));
        // Range 小样本与镜像探针同口径：正文最多读 32KB
        // 测吞吐记入选线评分，延迟只算到响应头。
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=0-${routeProbeSampleBytes - 1}',
        );
        final resp = await req.close().timeout(const Duration(seconds: 4));
        final latencyMs = sw.elapsedMilliseconds;
        // 与镜像探针同判据：仅 200/206 且非 text/html 算通，
        // HTML 错误页/404/限流/网关错误一律判不可用。
        final ok = isRouteProbeSuccess(
          resp.statusCode,
          resp.headers.contentType?.mimeType,
        );
        recordRouteLatency(id, ok ? latencyMs : -1, atMs: roundAtMs);
        var sampleBytes = 0;
        final bodyWatch = Stopwatch()..start();
        try {
          await for (final chunk in resp.timeout(const Duration(seconds: 2))) {
            sampleBytes += chunk.length;
            if (sampleBytes >= routeProbeSampleBytes ||
                bodyWatch.elapsed >= const Duration(seconds: 3)) {
              break;
            }
          }
        } catch (_) {}
        bodyWatch.stop();
        if (ok) {
          recordRouteThroughput(
            id,
            routeSampleThroughputBps(
              bytes: sampleBytes > routeProbeSampleBytes
                  ? routeProbeSampleBytes
                  : sampleBytes,
              elapsed: bodyWatch.elapsed,
            ),
          );
        }
      } catch (_) {
        recordRouteLatency(id, -1, atMs: roundAtMs);
      } finally {
        client?.close(force: true);
      }
    }

    // 全部探针共用一个 3 并发队列（旧实现镜像 6 并发外加
    // 直连/CDN/自填并行，启动瞬间最多约 10 条连接抢首屏）。
    final tasks = <(String, String)>[
      for (final m in mirrors)
        (m.id, m.apply('https://github.com/favicon.ico')),
      ('direct', 'https://github.com/favicon.ico'),
      if (accel.mirrorMasterEnabled) ...[
        // CDN 只探主力两条（jsdmirror/githack）+ 原有两条，
        // 其余轮换域名懒测/靠实际请求，不抢启动带宽。
        (
          'jsdmirror',
          'https://cdn.jsdmirror.com/gh/github/gitignore@main/README.md',
        ),
        (
          'raw_githack',
          'https://raw.githack.com/github/gitignore/main/README.md',
        ),
        (
          'jsdelivr',
          'https://cdn.jsdelivr.net/gh/github/gitignore@main/README.md',
        ),
        (
          'statically',
          'https://cdn.statically.io/gh/github/gitignore/main/README.md',
        ),
      ],
      if (isValidAccelTemplate(accel.config.customTemplate))
        (
          'custom',
          AccelRoute(
            id: 'custom',
            name: 'custom',
            template: accel.config.customTemplate.trim(),
            uses: const {AccelUse.api},
            isCustom: true,
          ).apply('https://github.com/favicon.ico'),
        ),
    ];
    var next = 0;
    Future<void> worker() async {
      while (next < tasks.length && !backgroundWorkPaused) {
        final task = tasks[next++];
        await probeOne(task.$1, task.$2);
      }
    }

    await Future.wait([
      for (
        var i = 0;
        i < unifiedProbeConcurrency.clamp(1, routeProbeConcurrency);
        i++
      )
        worker(),
    ]);
    return Map.of(routeLatencyMs);
  } finally {
    _probingAccel = false;
  }
}
