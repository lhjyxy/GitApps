// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置浏览器 GitHub 常用位置预下载目录 + 登录期纯代码减负
/// 判定（凭据页/遥测/后台暂停门）：启动后后台串行预热这些
/// 页面的外壳资源（github.githubassets.com 的 CSS/JS 等
/// 不可变静态资源进 WebView 共享缓存），之后打开内置浏览器
/// 只需把页面内容加载到相应位置，网速极差时外壳先就位、
/// 内容随后补齐，而不是整页白等。登录态 Cookie 与正式
/// 浏览器共用（同一 WebView 存储），预热不产生新登录。
library;

import 'dart:async';

import 'package:flutter/services.dart';

/// 常用位置：登录外壳最优先（/login、设备码授权页），其后
/// 首页/探索/趋势/通知/资料设置/开发者主页/GitApps 仓库与
/// 发布页；已登录再加本人主页与本人仓库列表。登录页排最前
/// 是因为慢网下用户最先、最急打开的就是它，旧顺序排第 6，
/// 前面 5 页串行预热完（或逐页 20 秒超时）才轮到登录外壳，
/// 等于没预热。只认 github.com 站内 https 路径，原生侧另有
/// 同口径白名单。
/// 按档位取预热目录：均衡档只整页预热登录+设备码 2 页
/// （最确定、最急用），其余页面不整页预热烧流量；极速档
/// 才全量常用位置。省流/关闭档调用方不发起（webPages=0）。
List<String> githubPreloadUrlsForTier(int webPages, {String login = ''}) {
  final all = commonGithubPreloadUrls(login: login);
  if (webPages <= 0) return const [];
  return all.take(webPages).toList();
}

List<String> commonGithubPreloadUrls({String login = ''}) {
  final urls = <String>[
    'https://github.com/login',
    'https://github.com/login/device',
    'https://github.com/',
    'https://github.com/explore',
    'https://github.com/trending',
    'https://github.com/notifications',
    'https://github.com/settings/profile',
    'https://github.com/lhjyxy',
    'https://github.com/lhjyxy/GitApps',
    'https://github.com/lhjyxy/GitApps/releases',
  ];
  final user = login.trim();
  if (user.isNotEmpty && RegExp(r'^[A-Za-z0-9-]+$').hasMatch(user)) {
    urls.add('https://github.com/$user');
    urls.add('https://github.com/$user?tab=repositories');
    urls.add('https://github.com/$user?tab=stars');
  }
  return urls.toSet().toList();
}

/// 预热地址校验（与原生同口径）：仅 https://github.com 站内，
/// 拒绝用户信息/端口/仿冒主机，防预热被当任意地址下载器。
bool isGithubPreloadUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return uri.scheme == 'https' &&
      uri.host.toLowerCase() == 'github.com' &&
      uri.userInfo.isEmpty &&
      !uri.hasPort;
}

/// 凭据路径顶层段，与 Accelerator.credentialWebPathRoots
/// 同表（单测断言两表一致，防改一处漏一处）：登录/会话/
/// 账号设置/注册/找回密码/退出/二次验证仪式等。
const githubCredentialPathRoots = <String>[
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

/// 路径归一（纯逻辑可单测，与 Accelerator.normalizeWebPath
/// 同口径）：多重百分号解码、反斜杠、重复斜杠、. 与 ..
/// 段、小写一并收口，防 /%6cogin、//login、/x/../login
/// 等绕过凭据判定；解码失败保留原样继续判定，不抛错。
String normalizeGithubWebPath(String path) {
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

/// 是否 GitHub 凭据页（纯逻辑可单测）：只认 github.com /
/// www.github.com 的 https 凭据顶层段（/owner/login 是仓库
/// 页不误判，无关站点同名 /login 不误判），另含组织/企业
/// 账号级设置。凭据页关自动翻译：翻译要抽页面文字送第三方
/// 引擎并回填 DOM，慢网下与登录主文档抢带宽/主线程，
/// 凭据页文案也不该外送。
bool isGithubCredentialUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme.toLowerCase() != 'https') return false;
  final host = uri.host.toLowerCase();
  if (host != 'github.com' && host != 'www.github.com') return false;
  final p = normalizeGithubWebPath(uri.path);
  for (final root in githubCredentialPathRoots) {
    if (p == root || p.startsWith('$root/')) return true;
  }
  return RegExp(r'^/(orgs|organizations|enterprises)/[^/]+/settings(/|$)')
      .hasMatch(p);
}

/// 当前页是否允许（自动）翻译（纯逻辑可单测）：翻译开关开
/// 且不在凭据页。离开凭据页后自动恢复，不改用户设置。
bool shouldTranslateGithubPage(String url, {required bool translateOn}) =>
    translateOn && !isGithubCredentialUrl(url);

/// GitHub 遥测/分析域名（后缀匹配：本域与子域都算）：页面
/// 功能不依赖这些请求，慢网下每个都是白占连接与带宽。
/// 原生 WebViewPlatformView/GithubWebPreload 同口径镜像。
const githubTelemetryHostSuffixes = <String>[
  'collector.github.com',
  'analytics.github.com',
  'google-analytics.com',
  'googletagmanager.com',
];

/// github.com 站内遥测路径（浏览器统计/错误上报 beacon）：
/// 只认这两条精确顶层路径，不误伤 /_private 下其它请求。
const githubTelemetryPaths = <String>[
  '/_private/browser/stats',
  '/_private/browser/errors',
];

/// 是否可拦截的遥测/分析请求（纯逻辑可单测）：仅 http/https
/// 子资源（主框架永不拦，用户显式导航照常打开）；遥测域名
/// 后缀命中或 github.com 站内遥测路径命中才算。api.github.com、
/// github.githubassets.com 等功能域名不在表内不误拦。
bool isGithubTelemetryUrl(String url, {bool isMainFrame = false}) {
  if (isMainFrame) return false;
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  if (host.isEmpty) return false;
  for (final suffix in githubTelemetryHostSuffixes) {
    if (host == suffix || host.endsWith('.$suffix')) return true;
  }
  if (host == 'github.com' || host == 'www.github.com') {
    final p = normalizeGithubWebPath(uri.path);
    if (githubTelemetryPaths.contains(p)) return true;
  }
  return false;
}

/// 登录流程后台暂停门（引用计数，可单测）：登录半屏/凭据页
/// 打开期间，后台测速（加速/镜像/翻译引擎）与 GitHub 预热
/// 不新发起、不续跑下一批，把慢网带宽与连接全让给登录主
/// 文档与授权轮询；全部持有者退出后自动恢复，延后的调度
/// 靠 [waitForBackgroundResume] 续跑而不是被吞掉。嵌套
/// （登录半屏上叠授权浏览器）靠计数配平，任一层先关不
/// 误恢复。
int _backgroundPauseDepth = 0;
Completer<void>? _backgroundResume;

bool get backgroundWorkPaused => _backgroundPauseDepth > 0;
int get backgroundPauseDepth => _backgroundPauseDepth;

void beginBackgroundPause() {
  _backgroundPauseDepth++;
  _backgroundResume ??= Completer<void>();
}

void endBackgroundPause() {
  if (_backgroundPauseDepth <= 0) return;
  _backgroundPauseDepth--;
  if (_backgroundPauseDepth == 0) {
    final resume = _backgroundResume;
    _backgroundResume = null;
    resume?.complete();
  }
}

/// 等到后台暂停解除（未暂停立即返回）。调度层延后启动用：
/// 登录中到点的测速/预热等登录结束再跑，不丢也不抢。
Future<void> waitForBackgroundResume() async {
  while (backgroundWorkPaused) {
    await (_backgroundResume ??= Completer<void>()).future;
  }
}

const _platformChannel = MethodChannel('com.lhjyxy99.gitapps/platform');

/// 原生隐藏 WebView 预热暂停/恢复（GithubWebPreload.setPaused）：
/// 暂停时停掉在跑的预热页并清队列，暂停期间新预热请求直接
/// 拒绝且不烧 6 小时节流，登录结束后的调度还能真跑。
/// 通道不可用（测试/非安卓）静默忽略，Dart 侧暂停门照常生效。
Future<void> setGithubWebPreloadPaused(bool paused) async {
  try {
    await _platformChannel.invokeMethod<bool>('setGithubWebPreloadPaused', {
      'paused': paused,
    });
  } on PlatformException {
    // 原生未实现时不拖垮登录流程。
  } on MissingPluginException {
    // 同上。
  }
}

/// 登录流程持有后台暂停（UI 层用这个，不要直接 begin/end）：
/// Dart 暂停门与原生预热暂停同步。每次持有都通知原生：
/// 首层（登录半屏）只暂停普通预热、登录意图预热继续暖
/// 登录外壳；第二层（授权浏览器凭据页真加载）原生据此
/// 停掉登录意图预热，带宽全让给真实页面。恢复只在
/// 计数归零时通知，嵌套持有不误恢复。
void holdLoginBackgroundPause() {
  beginBackgroundPause();
  unawaited(setGithubWebPreloadPaused(true));
}

void releaseLoginBackgroundPause() {
  endBackgroundPause();
  if (!backgroundWorkPaused) {
    unawaited(setGithubWebPreloadPaused(false));
  }
}
