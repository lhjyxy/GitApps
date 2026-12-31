// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 图片加速与本地 identicon 占位（v1.6.2.0，默认开）。
///
/// - identicon：MD5(seed) 5×5 对称像素+定色，零网络，
///   头像未加载/失败时顶上（用户已裁决可做，是占位图
///   非组件）。seed 优先取头像 URL 里的数字 user_id，
///   同一用户恒同图；取不到用 URL 本身哈希。
/// - wsrv.nl（weserv）竞速兜底：avatar/opengraph/camo/
///   user-images/README 位图缩图转 WebP。免费不用注册；
///   未缓存 2500 张/IP/10min 超限封 1h，本层限流退避：
///   本地窗口封顶远低于上限，429 熔断 1 小时，连续失败
///   熔断 10 分钟，熔断期直接回退直连/现有镜像。
/// - 铁律：private-user-images 禁任何第三方（wsrv/镜像
///   都不走，只直连）；SVG 徽章禁用 wsrv（文本可带
///   脚本且转码无收益）；第三方永不带 Token（本层只
///   拼公开图片 URL，不带任何凭据）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

/// 是否 private 图片（禁第三方）：private-user-images
/// 子域或路径含 private-user-images 一律算。
bool isPrivateImageUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final host = uri.host.toLowerCase();
  return host == 'private-user-images.githubusercontent.com' ||
      host.startsWith('private-user-images.') ||
      uri.path.toLowerCase().contains('private-user-images');
}

/// 是否 SVG 图片（wsrv 禁用）：扩展名 .svg（带 query 同样）。
bool isSvgImageUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return url.toLowerCase().contains('.svg');
  return uri.path.toLowerCase().endsWith('.svg');
}

/// wsrv 可代理的公开图片主机白名单：GitHub 图片系 +
/// raw。任意第三方主机不代理（不拿 wsrv 打任意站，
/// README 外链图走原址/现有链路）。
bool isWsrvEligibleHost(String host) {
  final h = host.toLowerCase();
  if (h == 'private-user-images.githubusercontent.com') return false;
  return h == 'avatars.githubusercontent.com' ||
      h == 'opengraph.githubassets.com' ||
      h == 'camo.githubusercontent.com' ||
      h == 'user-images.githubusercontent.com' ||
      h == 'raw.githubusercontent.com' ||
      h == 'github.com';
}

/// 拼 wsrv.nl 缩图 URL（纯函数可单测）：不合规返回 null。
/// [width] 为目标像素宽（按显示尺寸治理，不拉原图），
/// 封顶 1600 防大图浪费；输出 WebP。
String? wsrvUrl(String url, {int width = 256}) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return null;
  }
  if (uri.hasPort && uri.port != 443) return null;
  if (isPrivateImageUrl(url) || isSvgImageUrl(url)) return null;
  if (!isWsrvEligibleHost(uri.host)) return null;
  final w = width.clamp(16, 1600);
  final target =
      'ssl:${uri.host}${uri.path}'
      '${uri.hasQuery ? '?${uri.query}' : ''}';
  return Uri.https('wsrv.nl', '/', {
    'url': target,
    'w': '$w',
    'output': 'webp',
  }).toString();
}

/// 图片竞速候选链（纯函数可单测）：wsrv（门控允许时）
/// → 加速镜像改写 → 原址直连，去重保序。private 图
/// 只回原址（禁第三方）；SVG 不走 wsrv。
List<String> imageRaceUrls(
  String url, {
  int width = 256,
  String? accelerated,
  bool wsrvAllowed = true,
}) {
  if (isPrivateImageUrl(url)) return [url];
  final out = <String>[];
  void add(String? u) {
    if (u != null && u.isNotEmpty && !out.contains(u)) out.add(u);
  }

  if (wsrvAllowed) add(wsrvUrl(url, width: width));
  add(accelerated);
  add(url);
  return out;
}

/// wsrv 限流+熔断门控（默认开，失败自动熔断回退）：
/// - 本地窗口：10 分钟至多 [maxPerWindow] 次请求
///   （远低于 wsrv 2500/IP/10min 上限，留足余量）；
/// - 429：熔断 1 小时（与 wsrv 封禁时长同口径）；
/// - 连续失败 3 次：熔断 10 分钟，成功清零。
/// 时间可注入便于单测。
class WsrvGate {
  WsrvGate._();
  static final WsrvGate instance = WsrvGate._();

  static const maxPerWindow = 600;
  static const window = Duration(minutes: 10);
  static const rateLimitCooldown = Duration(hours: 1);
  static const failureCooldown = Duration(minutes: 10);
  static const failureThreshold = 3;

  final List<DateTime> _requests = [];
  int _consecutiveFailures = 0;
  DateTime? _cooldownUntil;

  bool allow([DateTime? now]) {
    final t = now ?? DateTime.now();
    final until = _cooldownUntil;
    if (until != null && t.isBefore(until)) return false;
    _requests.removeWhere((r) => t.difference(r) >= window);
    return _requests.length < maxPerWindow;
  }

  void recordRequest([DateTime? now]) {
    _requests.add(now ?? DateTime.now());
  }

  void recordSuccess() {
    _consecutiveFailures = 0;
  }

  void recordFailure({bool rateLimited = false, DateTime? now}) {
    final t = now ?? DateTime.now();
    if (rateLimited) {
      _cooldownUntil = t.add(rateLimitCooldown);
      _consecutiveFailures = 0;
      return;
    }
    _consecutiveFailures++;
    if (_consecutiveFailures >= failureThreshold) {
      _cooldownUntil = t.add(failureCooldown);
      _consecutiveFailures = 0;
    }
  }

  /// 测试隔离：清窗口/熔断状态。
  void resetForTest() {
    _requests.clear();
    _consecutiveFailures = 0;
    _cooldownUntil = null;
  }
}

/// identicon seed：avatars…/u/数字id 取 id，
/// github.com/用户名.png 取用户名，其余用 URL 本身。
String identiconSeed(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri != null) {
    final seg = uri.pathSegments;
    if (uri.host.toLowerCase() == 'avatars.githubusercontent.com' &&
        seg.length >= 2 &&
        seg[0] == 'u' &&
        int.tryParse(seg[1]) != null) {
      return seg[1];
    }
    if (uri.host.toLowerCase() == 'github.com' &&
        seg.length == 1 &&
        seg[0].toLowerCase().endsWith('.png')) {
      return seg[0].substring(0, seg[0].length - 4).toLowerCase();
    }
  }
  return url.trim();
}

/// identicon 图案：5×5 对称格（行优先 25 个 bool，
/// 左右镜像）+ 定色 HSL 色相（0~359）。
typedef IdenticonPattern = ({List<bool> cells, int hue});

/// MD5(seed) 生成图案（纯函数可单测，零网络）：
/// 前 15 字节定左 3 列×5 行，右 2 列镜像；末字节定色相。
/// 图案缓存（有界 LRU）：列表滚动中 identicon 逐卡重建，
/// 旧实现每 build 重算 MD5+新建 25 格列表；同 seed 命中
/// 直接复用同一图案对象（cells 只读，painter 不改）。
final _identiconCache = <String, IdenticonPattern>{};
const _identiconCacheCap = 256;

IdenticonPattern identiconPattern(String seed) {
  final hit = _identiconCache.remove(seed);
  if (hit != null) {
    _identiconCache[seed] = hit;
    return hit;
  }
  final digest = crypto.md5.convert(utf8.encode(seed)).bytes;
  final cells = List<bool>.filled(25, false);
  for (var row = 0; row < 5; row++) {
    for (var col = 0; col < 3; col++) {
      final on = digest[row * 3 + col] & 1 == 1;
      cells[row * 5 + col] = on;
      cells[row * 5 + (4 - col)] = on;
    }
  }
  // 全空图案兜底点亮中心，免得占位看起来像坏图。
  if (!cells.any((c) => c)) cells[12] = true;
  final hue = (digest[15] * 360) ~/ 256;
  final pattern = (cells: cells, hue: hue);
  _identiconCache[seed] = pattern;
  while (_identiconCache.length > _identiconCacheCap) {
    _identiconCache.remove(_identiconCache.keys.first);
  }
  return pattern;
}

/// 内置浏览器内核版本解析（纯函数可单测）：取主版本号，
/// 解析不出返回 null。低版本判据：主版本小于 100 视为
/// 老内核（GitHub 登录页现代特性易出问题，引导
/// Custom Tabs/扫码；凭据页仍官方直连不变）。
/// 判据：主版本小于 100。
int? webViewMajorVersion(String versionName) {
  final match = RegExp(r'^\s*(\d+)').firstMatch(versionName);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

bool isLowWebViewVersion(String versionName) {
  final major = webViewMajorVersion(versionName);
  return major != null && major < 100;
}
