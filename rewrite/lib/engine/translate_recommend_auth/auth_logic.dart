// GitApps Windows rewrite · 登录纯逻辑（审阅见 REUSE-AUDIT-tra.md）
// 只含凭据束过期/刷新判定、Device Flow 轮询纯判定、授权地址
// 白名单、账号索引纯逻辑。不存明文密钥：encode 产物只能交给
// platform 层 DPAPI 加密后落盘（见 credential_vault.dart 接口），
// 本文件不做任何文件/注册表存储，toString 不泄漏 token。
// 网络实现（GithubAuth 全类、DoH/加速线路）未迁：Windows 走
// 系统解析直连 github.com，授权页永远官方地址。
library;

import 'dart:convert';

class GithubAuthException implements Exception {
  GithubAuthException(this.message, {this.statusCode = 0, this.isNetwork = false});
  final String message;
  final int statusCode;
  final bool isNetwork;
  @override
  String toString() => message;
}

const authPostMaxBodyBytes = 64 * 1024;
const authApiMaxBodyBytes = 8 * 1024 * 1024;

int _safeInt(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
String _safeStr(Object? v) => v is String ? v : '';

/// OAuth 凭据束：access 可能 8 小时过期，refresh 必须一并保存
/// 并在过期前刷新（旧实现丢 refresh 是「账号老掉」根因）。
class GithubCredential {
  const GithubCredential({
    required this.accessToken,
    this.refreshToken = '',
    this.expiresAtMs = 0,
    this.refreshExpiresAtMs = 0,
  });

  final String accessToken;
  final String refreshToken;
  final int expiresAtMs;
  final int refreshExpiresAtMs;

  bool get hasRefresh => refreshToken.isNotEmpty;

  /// 过期判定（时钟可注入）：过期前 5 分钟起算临过期；
  /// 无过期时刻（PAT/旧存档）不判临过期。
  bool expiringSoonAt(int nowMs) =>
      expiresAtMs > 0 && nowMs > expiresAtMs - 5 * 60 * 1000;

  bool expiredAt(int nowMs) => expiresAtMs > 0 && nowMs >= expiresAtMs;

  bool refreshExpiredAt(int nowMs) =>
      refreshExpiresAtMs > 0 && nowMs >= refreshExpiresAtMs;

  factory GithubCredential.fromOAuthJson(
    Map<String, dynamic> j, {
    required int nowMs,
  }) {
    final exp = _safeInt(j['expires_in']);
    final rexp = _safeInt(j['refresh_token_expires_in']);
    return GithubCredential(
      accessToken: _safeStr(j['access_token']),
      refreshToken: _safeStr(j['refresh_token']),
      expiresAtMs: exp > 0 ? nowMs + exp * 1000 : 0,
      refreshExpiresAtMs: rexp > 0 ? nowMs + rexp * 1000 : 0,
    );
  }

  /// 序列化为待加密载荷。调用方必须经 DPAPI 加密后才能落盘，
  /// 严禁明文写文件/注册表/日志。
  String encodeForVault() => hasRefresh || expiresAtMs > 0
      ? jsonEncode({
          'a': accessToken,
          'r': refreshToken,
          'e': expiresAtMs,
          're': refreshExpiresAtMs,
        })
      : accessToken;

  static GithubCredential? decodeFromVault(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith('{')) return GithubCredential(accessToken: raw);
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return GithubCredential(accessToken: raw);
      final a = _safeStr(j['a']);
      if (a.isEmpty) return null;
      return GithubCredential(
        accessToken: a,
        refreshToken: _safeStr(j['r']),
        expiresAtMs: _safeInt(j['e']),
        refreshExpiresAtMs: _safeInt(j['re']),
      );
    } catch (_) {
      return GithubCredential(accessToken: raw);
    }
  }

  @override
  String toString() =>
      'GithubCredential(hasRefresh: $hasRefresh, expiresAtMs: $expiresAtMs)';
}

/// 是否该刷新：无 refresh 永不刷（旧存档须重新登录一次）；
/// force（401 后）有 refresh 即刷；否则临过期才刷；
/// refresh 本身已过期不再刷（刷必失败，直接走重新登录）。
bool shouldRefreshCredential(
  GithubCredential credential, {
  required int nowMs,
  bool force = false,
}) =>
    credential.hasRefresh &&
    !credential.refreshExpiredAt(nowMs) &&
    (force || credential.expiringSoonAt(nowMs));

/// 刷新应答合并：新 refresh 用新的（轮换制旧的已失效）；
/// 没给则保留旧 refresh 与其过期时刻。
GithubCredential mergeRefreshedCredential(
  GithubCredential old,
  GithubCredential next,
) => next.hasRefresh
    ? next
    : GithubCredential(
        accessToken: next.accessToken,
        refreshToken: old.refreshToken,
        expiresAtMs: next.expiresAtMs,
        refreshExpiresAtMs: old.refreshExpiresAtMs,
      );

/// 只有 bad_refresh_token/invalid_grant 定案需重新登录，
/// 其余错误保留原凭据重试，绝不误判掉登录。
bool refreshErrorNeedsRelogin(String error) =>
    error == 'bad_refresh_token' || error == 'invalid_grant';

/// 重定向凭据头策略：加速键任何重定向后都剥；Authorization
/// 跨 host 必剥，同 host 保留。
({bool stripAccelKey, bool stripAuthorization}) redirectHeaderPolicy(
  Uri from,
  Uri to,
) {
  final crossHost = from.host.toLowerCase() != to.host.toLowerCase();
  return (stripAccelKey: true, stripAuthorization: crossHost);
}

/// Device Flow 通道：Windows 只走直连（系统解析），保留
/// doh 标识作备用解析口径；加速线路通道不迁（device_code
/// 不发给第三方线路运营方，桌面直连优先）。
const deviceFlowChannelDirect = 'direct';
const deviceFlowChannelDoh = 'doh';

List<String> deviceFlowPollChannelOrder(String winner) => switch (winner) {
  deviceFlowChannelDoh => const [deviceFlowChannelDoh, deviceFlowChannelDirect],
  _ => const [deviceFlowChannelDirect, deviceFlowChannelDoh],
};

String nextDeviceFlowPollChannel(List<String> order, String current) {
  if (order.isEmpty) return deviceFlowChannelDirect;
  final i = order.indexOf(current);
  return order[(i + 1) % order.length];
}

int deviceFlowSlowDownInterval({
  required int current,
  required Object? responseInterval,
}) {
  final parsed = responseInterval is num
      ? responseInterval.toInt()
      : int.tryParse('${responseInterval ?? ''}'.trim()) ?? 0;
  final next = parsed > 0 ? parsed : current + 5;
  return next.clamp(1, 60);
}

int deviceFlowFailureBackoffInterval({
  required int baseInterval,
  required int consecutiveFailures,
  required int channelCount,
}) {
  final base = baseInterval.clamp(1, 60);
  if (consecutiveFailures <= 0) return base;
  final channels = channelCount < 1 ? 1 : channelCount;
  final rounds = (consecutiveFailures - 1) ~/ channels;
  var interval = base;
  for (var i = 0; i < rounds && interval < 15; i++) {
    interval *= 2;
  }
  if (interval > 15 && base <= 15) interval = 15;
  return interval < base ? base : interval;
}

Duration deviceFlowPollWait({
  required int intervalSeconds,
  required DateTime now,
  required DateTime deadline,
}) {
  final remain = deadline.difference(now);
  if (remain <= Duration.zero) return Duration.zero;
  final interval = Duration(seconds: intervalSeconds.clamp(1, 60));
  return interval < remain ? interval : remain;
}

bool isValidDeviceFlowResponse(Map<String, dynamic> j, {required bool start}) {
  if (start) {
    return _safeStr(j['device_code']).isNotEmpty &&
        _safeStr(j['user_code']).isNotEmpty;
  }
  if (_safeStr(j['access_token']).isNotEmpty) return true;
  return const {
    'authorization_pending',
    'slow_down',
    'expired_token',
    'access_denied',
  }.contains(_safeStr(j['error']));
}

const githubDeviceVerificationPath = '/login/device';
const githubVerificationUrlMaxLength = 256;

/// 授权地址校验：只认 https://github.com/login/device，
/// query 只保留 user_code，仿冒/超长返回 null。
Uri? safeGithubVerificationUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > githubVerificationUrlMaxLength) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.toLowerCase() != 'github.com' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort) {
    return null;
  }
  final path = uri.path.endsWith('/') && uri.path.length > 1
      ? uri.path.substring(0, uri.path.length - 1)
      : uri.path;
  if (path != githubDeviceVerificationPath) return null;
  final code = uri.queryParameters['user_code'];
  return Uri(
    scheme: 'https',
    host: 'github.com',
    path: githubDeviceVerificationPath,
    queryParameters: (code == null || code.isEmpty)
        ? null
        : {'user_code': code},
  );
}

String buildGithubVerificationUrl({
  String verificationUriComplete = '',
  required String userCode,
  bool prefill = true,
}) {
  const fallback = 'https://github.com$githubDeviceVerificationPath';
  final code = userCode.trim();
  if (!prefill || code.isEmpty) return fallback;
  if (code.length > 64) return fallback;
  final complete = safeGithubVerificationUri(verificationUriComplete);
  if (complete != null && complete.queryParameters['user_code'] == code) {
    return complete.toString();
  }
  return '$fallback?user_code=${Uri.encodeQueryComponent(code)}';
}

/// PAT 粘贴净化：去空白，只认字母数字下划线、长度 20~255。
String? sanitizePatToken(String raw) {
  final token = raw.replaceAll(RegExp(r'\s+'), '');
  if (token.length < 20 || token.length > 255) return null;
  if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(token)) return null;
  return token;
}

/// 多账号凭据存储键（DPAPI 密文按此键分账号存放，键本身
/// 非密钥）：login 只允许 GitHub 合法字符，其余替换防键注入。
String githubTokenStorageKey(String login) {
  final safe = login.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '-');
  return 'github_token_$safe';
}

/// 账号引用（公开资料索引项，非密钥；完整 GithubUser 资料
/// 解析归数据域，本域只判账号身份去重/置顶）。
class GithubAccountRef {
  const GithubAccountRef(this.login);
  final String login;
}

bool githubAccountAlreadyExists(List<GithubAccountRef> accounts, String login) =>
    login.trim().isNotEmpty &&
    accounts.any((u) => u.login.toLowerCase() == login.trim().toLowerCase());

List<GithubAccountRef> dedupeGithubAccounts(List<GithubAccountRef> accounts) {
  final seen = <String>{};
  return [
    for (final u in accounts)
      if (u.login.trim().isNotEmpty && seen.add(u.login.toLowerCase())) u,
  ];
}

List<GithubAccountRef> upsertGithubAccount(
  List<GithubAccountRef> accounts,
  GithubAccountRef user,
) => [
  user,
  for (final u in accounts)
    if (u.login.toLowerCase() != user.login.toLowerCase()) u,
];

/// 解析账号索引 {active, accounts:[{login}...]}：坏数据/重复
/// 去重，active 不在列表回落首个，大小写归一。
({String active, List<GithubAccountRef> accounts}) parseGithubAccountIndex(
  Map<String, dynamic> j,
) {
  final accounts = <GithubAccountRef>[];
  final seen = <String>{};
  final raw = j['accounts'];
  if (raw is List) {
    for (final e in raw) {
      if (e is! Map) continue;
      final login = _safeStr(e['login']);
      if (login.isEmpty) continue;
      if (!seen.add(login.toLowerCase())) continue;
      accounts.add(GithubAccountRef(login));
    }
  }
  var active = _safeStr(j['active']);
  if (!accounts.any((u) => u.login.toLowerCase() == active.toLowerCase())) {
    active = accounts.isEmpty ? '' : accounts.first.login;
  } else {
    active = accounts
        .firstWhere((u) => u.login.toLowerCase() == active.toLowerCase())
        .login;
  }
  return (active: active, accounts: accounts);
}
