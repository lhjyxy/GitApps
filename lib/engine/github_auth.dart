// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（OAuth Device Flow）与星标 API。
///
/// 安全口径（定版）：Token 只存本机安全存储（Android Keystore 加密，
/// 见 platform secureStore），绝不转发给 api.github-store.org。
/// 安全档/加速关：申请码/轮询/Token 只直连 github.com/
/// api.github.com。全部加速档（用户风险确认后）：申请码走
/// 加速线路与直连/备用解析竞速，胜出通道写入会话；轮询
/// 单通道粘性——每轮只发胜出通道，网络失败才按 interval
/// 串行轮换下一通道（直连/备用解析），全局单在途。此时
/// device_code 与换到的令牌 会经胜出线路运营方，披露
/// 文案须明示（见 [GithubAuth.scopeDescription]）；Token
/// 只发给胜出/探活通过的那一条线路，且配置变化后缓存
/// 线路立即复核失效（P1-3）。
/// 授权页（verification_uri，输密码/2FA）任何档位永远直连
/// 官方地址，绝不改写到加速线路（找茬 P1-2）。
/// 最小 scope：public_repo（公开仓库星标所需，不申请 repo 全权限；
/// 私有仓库星标不在此权限内，UI 文案须如实说明）。
library;

import 'l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'accelerator.dart';
import 'models.dart';
import 'web_data.dart';

class GithubAuthException implements Exception {
  GithubAuthException(
    this.message, {
    this.statusCode = 0,
    this.isNetwork = false,
  });
  final String message;

  /// HTTP 状态码（0=非 HTTP 错误）；401=登录失效，403/429 见限流区分。
  final int statusCode;

  /// 网络层失败（断网/超时）：登录恢复时不清登录态，轮询时重试。
  final bool isNetwork;
  @override
  String toString() => message;
}

/// 响应体上限（审计 P1）：登录 POST 应答极小，带 Token
/// API 单页星标 100 条封顶 8MB，DoH 应答封顶 64KB；
/// 超限 abort 不把超大响应读进内存。
const authPostMaxBodyBytes = 64 * 1024;
const authApiMaxBodyBytes = 8 * 1024 * 1024;
const dohMaxBodyBytes = 64 * 1024;

/// capped reader：逐块累计，超限立即抛错（调用方 abort）。
Future<List<int>> readCappedBody(Stream<List<int>> body, int maxBytes) async {
  final bytes = <int>[];
  await for (final chunk in body) {
    bytes.addAll(chunk);
    if (bytes.length > maxBytes) {
      throw GithubAuthException(
        tr('GitHub 返回数据过大，已中断', 'GitHub response too large, aborted'),
        isNetwork: true,
      );
    }
  }
  return bytes;
}

/// 重定向跟随时是否剥离凭据头（审计 P0，纯逻辑可单测）：
/// X-Accel-Key 只发首跳线路域名，任何重定向后都剥；
/// Authorization 跨 host 必剥，同 host 保留（仓库改名
/// 301 仍需鉴权）。返回 (stripAccelKey, stripAuthorization)。
({bool stripAccelKey, bool stripAuthorization}) redirectHeaderPolicy(
  Uri from,
  Uri to,
) {
  final crossHost = from.host.toLowerCase() != to.host.toLowerCase();
  return (stripAccelKey: true, stripAuthorization: crossHost);
}

/// OAuth 凭据束：access_token 可能 8 小时过期（GitHub
/// 开启 expiring tokens 时），refresh_token 必须一并保存
/// 并在过期前刷新。旧实现只存 access、丢 refresh，
/// 是「账号老是掉」根因。存安全存储同一键：有 refresh
/// 时存 JSON 束，无 refresh（PAT/旧存档）存纯 token，
/// 读时两种形态都认，覆盖升级不掉登录。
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

  /// 过期判定纯函数（时钟可注入，假 OAuth 全链路测试
  /// 直接断言）：过期前 5 分钟起算临过期；无过期时刻
  /// （PAT/旧存档）不判临过期。
  bool expiringSoonAt(int nowMs) =>
      expiresAtMs > 0 && nowMs > expiresAtMs - 5 * 60 * 1000;

  bool get expiringSoon =>
      expiringSoonAt(DateTime.now().millisecondsSinceEpoch);

  factory GithubCredential.fromOAuthJson(Map<String, dynamic> j) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final exp = safeInt(j['expires_in']);
    final rexp = safeInt(j['refresh_token_expires_in']);
    return GithubCredential(
      accessToken: safeStr(j['access_token']),
      refreshToken: safeStr(j['refresh_token']),
      expiresAtMs: exp > 0 ? now + exp * 1000 : 0,
      refreshExpiresAtMs: rexp > 0 ? now + rexp * 1000 : 0,
    );
  }

  String encode() => hasRefresh || expiresAtMs > 0
      ? jsonEncode({
          'a': accessToken,
          'r': refreshToken,
          'e': expiresAtMs,
          're': refreshExpiresAtMs,
        })
      : accessToken;

  static GithubCredential? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith('{')) return GithubCredential(accessToken: raw);
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return GithubCredential(accessToken: raw);
      final a = safeStr(j['a']);
      if (a.isEmpty) return null;
      return GithubCredential(
        accessToken: a,
        refreshToken: safeStr(j['r']),
        expiresAtMs: safeInt(j['e']),
        refreshExpiresAtMs: safeInt(j['re']),
      );
    } catch (_) {
      return GithubCredential(accessToken: raw);
    }
  }
}

/// 是否该刷新凭据（纯判断）：无 refresh 永不刷（旧存档
/// 须重新登录一次）；force（401 后）有 refresh 即刷；
/// 否则临过期才刷。
bool shouldRefreshCredential(
  GithubCredential credential, {
  required int nowMs,
  bool force = false,
}) => credential.hasRefresh && (force || credential.expiringSoonAt(nowMs));

/// 刷新应答合并（纯判断）：应答给了新 refresh 用新的
/// （轮换制旧的已失效）；没给则保留旧 refresh 与其
/// 过期时刻，不因缺字段丢刷新能力。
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

/// 刷新错误是否定案需重新登录（纯判断）：只有
/// bad_refresh_token/invalid_grant 定案，其余错误
/// 保留原凭据换线重试，绝不误判掉登录。
bool refreshErrorNeedsRelogin(String error) =>
    error == 'bad_refresh_token' || error == 'invalid_grant';

class GithubUser {
  const GithubUser({
    required this.login,
    this.name = '',
    this.avatarUrl = '',
    this.htmlUrl = '',
    this.bio = '',
    this.company = '',
    this.location = '',
    this.blog = '',
    this.email = '',
    this.twitterUsername = '',
    this.followers = 0,
    this.following = 0,
    this.publicRepos = 0,
    this.publicGists = 0,
    this.createdAt = '',
    this.updatedAt = '',
  });

  /// GitHub /user 真数据解析（「我的」页头像/名称/简介/详细数据）。
  factory GithubUser.fromJson(Map<String, dynamic> j) => GithubUser(
    login: safeStr(j['login']),
    name: safeStr(j['name']),
    // 旧存档可能存了 og:image 社交卡片地址（白名单外
    // 永远加载不出）：回读即归一化为官方头像地址自愈。
    avatarUrl: normalizeGithubAvatarUrl(
      safeStr(j['avatar_url']),
      safeStr(j['login']),
    ),
    htmlUrl: safeStr(j['html_url']),
    bio: safeStr(j['bio']),
    company: safeStr(j['company']),
    location: safeStr(j['location']),
    blog: safeStr(j['blog']),
    email: safeStr(j['email']),
    twitterUsername: safeStr(j['twitter_username']),
    followers: safeInt(j['followers']),
    following: safeInt(j['following']),
    publicRepos: safeInt(j['public_repos']),
    publicGists: safeInt(j['public_gists']),
    createdAt: safeStr(j['created_at']),
    updatedAt: safeStr(j['updated_at']),
  );

  /// 落盘缓存用（主要界面旧资料先显示）；键名与 /user 接口一致，
  /// fromJson 即可回读。只存公开资料，绝不含 Token。
  Map<String, Object?> toJson() => {
    'login': login,
    'name': name,
    'avatar_url': avatarUrl,
    'html_url': htmlUrl,
    'bio': bio,
    'company': company,
    'location': location,
    'blog': blog,
    'email': email,
    'twitter_username': twitterUsername,
    'followers': followers,
    'following': following,
    'public_repos': publicRepos,
    'public_gists': publicGists,
    'created_at': createdAt,
    'updated_at': updatedAt,
  };

  final String login;
  final String name;
  final String avatarUrl;
  final String htmlUrl;
  final String bio;
  final String company;
  final String location;
  final String blog;
  final String email;
  final String twitterUsername;
  final int followers;
  final int following;
  final int publicRepos;
  final int publicGists;
  final String createdAt;
  final String updatedAt;
}

/// Device Flow 一次授权会话：用户在浏览器输入 userCode 完成授权。
class DeviceFlowSession {
  const DeviceFlowSession({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    this.verificationUriComplete = '',
    required this.expiresIn,
    required this.interval,
    this.generation = 0,
    this.pollChannel = deviceFlowChannelDirect,
    this.pollRoute,
  });
  final String deviceCode;
  final String userCode;
  final String verificationUri;

  /// 服务端返回的带 user_code 预填授权地址（已校验
  /// https://github.com 且 user_code 与本次一致才保留，
  /// 否则为空、本地拼预填地址兜底）。
  final String verificationUriComplete;
  final int expiresIn;
  final int interval;

  /// 申请登录码时的登录代次：申请途中被取消（关 sheet/退出登录）
  /// 后代次已变，pollToken 据此立即中止，不把已取消的登录续上。
  final int generation;

  /// 申请码竞速胜出的通道（粘性轮询起点）：轮询每轮只发
  /// 这一个通道，网络失败才按 interval 串行轮换下一通道，
  /// 不再每轮多通道并行竞速把 device_code 撒给多家。
  final String pollChannel;

  /// 胜出通道是加速线路时的那一条线路（其余通道为 null）。
  /// 轮询发送前仍按当前配置复核，配置已不允许时弃用该
  /// 通道、只走直连/备用解析（P1-3）。
  final AccelRoute? pollRoute;
}

/// 登录通道标识：加速线路 / 系统解析直连 / 备用解析直连。
const deviceFlowChannelRoute = 'route';
const deviceFlowChannelDirect = 'direct';
const deviceFlowChannelDoh = 'doh';

/// 轮询通道轮换顺序（纯逻辑可单测）：胜出通道在前粘性
/// 使用，网络失败按此顺序串行轮换、循环往复。胜出不是
/// 加速线路时顺序里绝不出现线路——device_code 不发给
/// 没赢下申请码的线路运营方；胜出是线路时后备只有两种
/// 直连，不再轮换到其它线路。
List<String> deviceFlowPollChannelOrder(String winner) => switch (winner) {
  deviceFlowChannelRoute => const [
    deviceFlowChannelRoute,
    deviceFlowChannelDirect,
    deviceFlowChannelDoh,
  ],
  deviceFlowChannelDoh => const [deviceFlowChannelDoh, deviceFlowChannelDirect],
  _ => const [deviceFlowChannelDirect, deviceFlowChannelDoh],
};

/// 当前通道网络失败后的下一通道（在轮换顺序内循环）。
String nextDeviceFlowPollChannel(List<String> order, String current) {
  if (order.isEmpty) return deviceFlowChannelDirect;
  final i = order.indexOf(current);
  return order[(i + 1) % order.length];
}

/// slow_down 的新间隔（纯逻辑可单测）：优先读应答里的
/// interval（GitHub 明确要求的新轮询间隔），缺失/非法时
/// 才在当前间隔上加 5 秒；结果夹在 1..60 秒。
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

/// 网络失败退避间隔（纯逻辑可单测，找茬 P1-9）：失败上限
/// 不再按次数放弃，轮询跟随 device code 过期时间
/// （expires_in）持续到过期才停；退避先让每个通道在基线
/// 间隔各试一轮（换通道可能就通），整轮全失败后间隔逐轮
/// 翻倍、上限 60 秒，弱网不刷请求也不早放弃。拿到真应答
/// 后调用方清零失败计数、间隔回基线。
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
  // 封顶 15 秒：授权成功后尽快完成登录，不让退避拖到一分钟。
  for (var i = 0; i < rounds && interval < 15; i++) {
    interval *= 2;
  }
  if (interval > 15 && base <= 15) interval = 15;
  return interval < base ? base : interval;
}

/// 本轮等待时长（纯逻辑可单测）：间隔与登录码剩余有效期
/// 取小，等待不越过过期时刻；已过期返回零，调用方据此
/// 报过期而不是再发一轮注定过期的请求。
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

/// 同号添加检测（纯逻辑可单测）：login 大小写不敏感地
/// 已在已保存账号索引里即为已存在，添加不算新增。
bool githubAccountAlreadyExists(List<GithubUser> accounts, String login) =>
    login.trim().isNotEmpty &&
    accounts.any((u) => u.login.toLowerCase() == login.trim().toLowerCase());

/// 多账号安全存储键：现成多账号模式（openidconnect 的
/// tenantId 分键 / secure_token_storage 的 keyPrefix /
/// zero_auth 每账号一个 manager）都是「账号索引（非密钥）
/// + 每账号独立安全存储键 + 当前账号指针」。GitApps 已有
/// Android Keystore 安全存储，按同一模式落地不引新库：
/// Token 按 login 分键，索引只存公开资料，退出/移除只删
/// 该账号的键，不影响其它账号。login 只允许 GitHub 合法
/// 字符（字母/数字/连字符），其余字符替换防键注入。
String githubTokenStorageKey(String login) {
  final safe = login.trim().toLowerCase().replaceAll(
    RegExp(r'[^a-z0-9-]'),
    '-',
  );
  return 'github_token_$safe';
}

/// 解析多账号索引（github_accounts.json，非密钥）：
/// {active: login, accounts: [GithubUser.toJson...]}，
/// 按最近使用排序（当前账号在前）。坏数据/重复 login
/// 去重丢弃，active 不在列表时回落首个账号。
({String active, List<GithubUser> accounts}) parseGithubAccounts(
  Map<String, dynamic> j,
) {
  final accounts = <GithubUser>[];
  final seen = <String>{};
  final raw = j['accounts'];
  if (raw is List) {
    for (final e in raw) {
      final map = safeMap(e);
      if (map == null) continue;
      final user = GithubUser.fromJson(map);
      if (user.login.isEmpty) continue;
      if (!seen.add(user.login.toLowerCase())) continue;
      accounts.add(user);
    }
  }
  var active = safeStr(j['active']);
  if (!accounts.any((u) => u.login.toLowerCase() == active.toLowerCase())) {
    active = accounts.isEmpty ? '' : accounts.first.login;
  } else {
    // active 大小写归一到账号自身 login。
    active = accounts
        .firstWhere((u) => u.login.toLowerCase() == active.toLowerCase())
        .login;
  }
  return (active: active, accounts: accounts);
}

/// 账号索引统一去重（纯逻辑可单测）：login 大小写不敏感，
/// 保留首次出现（最近使用序靠前）的一条，空 login 丢弃。
/// 保存索引前一律经此，防同账号重复登录/并发回写把同一
/// login 以不同大小写写进索引两条（解析侧去重只是兜底）。
List<GithubUser> dedupeGithubAccounts(List<GithubUser> accounts) {
  final seen = <String>{};
  return [
    for (final u in accounts)
      if (u.login.trim().isNotEmpty && seen.add(u.login.toLowerCase())) u,
  ];
}

/// 账号 upsert 并置顶（最近使用在前）：同 login 更新资料
/// 不重复添加，其它账号顺序保留。
List<GithubUser> upsertGithubAccount(
  List<GithubUser> accounts,
  GithubUser user,
) => [
  user,
  for (final u in accounts)
    if (u.login.toLowerCase() != user.login.toLowerCase()) u,
];

/// 登录 POST 应答是否真有效（竞速胜出判据，纯逻辑可单测）：
/// 申请码须同时含 device_code+user_code；轮询须含
/// access_token 或已知 OAuth error 枚举。代理回的通用
/// JSON error / 403 页面不算赢，继续其它通道——旧逻辑
/// 任何 error 都算有效，代理一回 error 就终止直连兜底。
bool isValidDeviceFlowResponse(Map<String, dynamic> j, {required bool start}) {
  if (start) {
    return safeStr(j['device_code']).isNotEmpty &&
        safeStr(j['user_code']).isNotEmpty;
  }
  if (safeStr(j['access_token']).isNotEmpty) return true;
  return const {
    'authorization_pending',
    'slow_down',
    'expired_token',
    'access_denied',
  }.contains(safeStr(j['error']));
}

/// IPv4 字面量校验：四段十进制、每段 1~3 位且 ≤255。
bool _isValidIpv4(String data) =>
    RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(data) &&
    data.split('.').every((o) => int.parse(o) <= 255);

/// IPv6 字面量校验：必须含冒号且能被 [InternetAddress]
/// 解析为 IPv6；带 zone id（%eth0 之类本机接口名）的
/// 拒绝——DoH 应答不应带它，拿去直连也无意义。纯 IPv4
/// 不算 IPv6。
bool _isValidIpv6(String data) =>
    data.contains(':') &&
    !data.contains('%') &&
    InternetAddress.tryParse(data)?.type == InternetAddressType.IPv6;

/// 解析 DoH JSON 应答里的地址记录（纯逻辑可单测）。
/// [types] 默认只收 A 记录（type=1），现有登录/API 调用
/// 行为不变；传 {1, 28} 才连 AAAA 一起收、{28} 只收
/// AAAA。CNAME 等其它类型即便列入 [types] 也忽略——
/// 只回 IP 字面量。去重保序（IPv6 大小写不敏感去重，
/// 保留首次出现的写法）。
List<String> parseDohAnswers(Object? decoded, {Set<int> types = const {1}}) {
  final map = safeMap(decoded);
  final answer = map?['Answer'];
  if (answer is! List) return const [];
  final out = <String>[];
  final seen = <String>{};
  for (final e in answer) {
    final m = safeMap(e);
    if (m == null) continue;
    final type = safeInt(m['type']);
    if (!types.contains(type)) continue;
    final data = safeStr(m['data']).trim();
    final valid = switch (type) {
      1 => _isValidIpv4(data),
      28 => _isValidIpv6(data),
      _ => false,
    };
    if (valid && seen.add(data.toLowerCase())) out.add(data);
  }
  return out;
}

/// 解析阿里 `short=1` 纯文本应答（纯逻辑可单测）：不是
/// JSON，每行/空白分隔一个 IPv4。非 IP 的 token（错误页
/// 单词、超段数字等）丢弃，去重保序；空/全坏返回空，
/// 调用方按该端点无答案走原有回退。
List<String> parseDohShortAnswers(String text) {
  final out = <String>[];
  final seen = <String>{};
  for (final token in text.split(RegExp(r'\s+'))) {
    if (_isValidIpv4(token) && seen.add(token)) out.add(token);
  }
  return out;
}

/// DoH 端点池（纯构造可单测，顺序即答案合并优先级，
/// 国内在前、国外垫底）：
/// 1. 阿里 dns.alidns.com（JSON）；
/// 2. 腾讯 doh.pub（JSON）；
/// 3. 360 doh.360.cn（JSON，与阿里同构 Answer/type/data）；
/// 4. 阿里 223.5.5.5 IP 直连 + `short=1`（纯文本 IP 列表，
///    非 JSON，见 [parseDohShortAnswers]）：端点本身不用
///    域名解析，绕开 dns.alidns.com 等引导域名被污染/
///    解析不到时整池陪葬；
/// 5. Google dns.google（JSON）；
/// 6. Cloudflare cloudflare-dns.com（JSON）。
/// 注意：腾讯 119.29.29.29 是传统 DNS（UDP/53），不提供
/// DoH，不要按 IP 形式加进本池；腾讯 DoH 只有 doh.pub。
/// 端点只带 `name=<域名>&type=A`（short 另带 `short=1`），
/// 绝不带 Token/凭据——DoH 只问域名解析，登录凭据仍只
/// 直连 GitHub 本身。本批只查 A：AAAA 判定/解析已备
/// （见 [dohRecordTypeForHost] 与 [parseDohAnswers] 的
/// types 参数），但未接入登录/API 数据面。
List<String> dohEndpointsForHost(String host) {
  final name = Uri.encodeQueryComponent(host.trim());
  return [
    'https://dns.alidns.com/resolve?name=$name&type=A',
    'https://doh.pub/dns-query?name=$name&type=A',
    'https://doh.360.cn/resolve?name=$name&type=A',
    'https://223.5.5.5/resolve?name=$name&type=A&short=1',
    'https://dns.google/resolve?name=$name&type=A',
    'https://cloudflare-dns.com/dns-query?name=$name&type=A',
  ];
}

/// 某 host 可查的 DoH 记录类型标记（纯判定可单测）：
/// `a` 恒真；`aaaa` 只对已知内容/CDN 主机为真——
/// raw.githubusercontent.com、avatars.githubusercontent.com、
/// *.githubusercontent.com（前两者本就是其子域，显式列出
/// 锁口径）、github.githubassets.com。github.com /
/// api.github.com 及未知 host 只 A（保守：不猜未知主机
/// 有可用 AAAA）。
/// 本批仅判定层预备：`_resolveDoh` 仍只查 type=A，
/// 登录/API 数据面不接 AAAA；后续接内容主机时须另做
/// IPv6 不可达回退/竞速验证再开，不能只凭查到 AAAA
/// 就拿去直连。
({bool a, bool aaaa}) dohRecordTypeForHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  final aaaa =
      h == 'raw.githubusercontent.com' ||
      h == 'avatars.githubusercontent.com' ||
      h == 'github.githubassets.com' ||
      (h.endsWith('.githubusercontent.com') &&
          h.length > '.githubusercontent.com'.length);
  return (a: true, aaaa: aaaa);
}

/// 授权地址路径白名单：只认官方 Device Flow 页。
const githubDeviceVerificationPath = '/login/device';

/// 服务端授权地址长度上限：超长一律弃用、本地拼装短地址
/// （二维码容量有限，超长 complete 地址扫不出/编不下）。
const githubVerificationUrlMaxLength = 256;

/// 授权地址校验（纯逻辑可单测）：只认
/// https://github.com/login/device（无用户信息/端口，
/// 尾斜杠归一），query 只保留 user_code、其余参数与
/// fragment 全部剥离，超长返回 null 由调用方本地拼装。
/// 仿冒域名/非白名单路径返回 null，授权页永远不去
/// 第三方域名或 GitHub 其它页面输密码。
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

/// 授权页地址拼装（纯逻辑可单测）：路径恒为白名单
/// /login/device，query 只留 user_code。预填开时优先
/// 服务端 verification_uri_complete（过白名单校验且
/// user_code 与本次一致才用，防串码/仿冒/超长），
/// 否则本地拼装短地址；预填关回退不带码官方地址
/// （用户手输/粘贴授权码，现状路径）。服务端给的
/// verification_uri 路径/query 不直接采信，一律归一
/// 到白名单地址。纯本地拼装无网络，失败即回退。
String buildGithubVerificationUrl({
  required String verificationUri,
  String verificationUriComplete = '',
  required String userCode,
  bool prefill = true,
}) {
  const fallback = 'https://github.com$githubDeviceVerificationPath';
  final code = userCode.trim();
  if (!prefill || code.isEmpty) return fallback;
  // 异常超长码不拼进地址（防二维码/浏览器被超长 URL
  // 拖死），回退手输码路径。
  if (code.length > 64) return fallback;
  final complete = safeGithubVerificationUri(verificationUriComplete);
  if (complete != null && complete.queryParameters['user_code'] == code) {
    return complete.toString();
  }
  // complete 缺失/串码/超长/非白名单：本地拼本次的码。
  return '$fallback?user_code=${Uri.encodeQueryComponent(code)}';
}

/// 二维码排版（纯计算可单测）：静区恒为 4 模块，
/// cell 按 (模块数+两侧静区) 均分边长，offset=4*cell，
/// 不靠固定 padding 猜（版本越大模块越小，固定像素
/// padding 折合模块数会不足 4、扫码识别率下降）。
({double cell, double offset}) qrCodeLayout(double extent, int modules) {
  final cell = extent / (modules + 8);
  return (cell: cell, offset: cell * 4);
}

/// PAT 粘贴净化（纯逻辑可单测）：去全部空白（粘贴常带换行/
/// 空格），只认字母数字下划线、长度 20~255（经典 PAT 40 位
/// 十六进制、fine-grained 以 github_pat_ 开头、OAuth gho_
/// 等都在内）；畸形返回 null，调用方明示不发请求。
String? sanitizePatToken(String raw) {
  final token = raw.replaceAll(RegExp(r'\s+'), '');
  if (token.length < 20 || token.length > 255) return null;
  if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(token)) return null;
  return token;
}

class GithubAuth {
  GithubAuth._() {
    // 配置变化即复核缓存胜出线路（找茬 P1-3）：切安全档/
    // 关加速/禁用线路后缓存立即失效，不等下一次轮询。
    Accelerator.instance.addConfigListener(_invalidateStaleAuthRoutes);
  }
  static final GithubAuth instance = GithubAuth._();

  /// OAuth App「GitApps」Client ID（Device Flow 已启用，公开标识非密钥）。
  static const clientId = 'Ov23liX9XJlb6NNB208S';

  /// 最小 scope：公开仓库星标。私有仓库星标需 repo 全权限，不申请。
  static const scope = 'public_repo';

  /// 给 UI 的 scope 如实文案（不夸大权限范围）。
  static String get scopeDescription =>
      tr(
        '仅申请公开仓库星标权限（public_repo），不申请私有仓库与账号管理权限；',
        'Only apply for public repository star permissions (public_repo), and do not apply for private repository and account management permissions;',
      ) +
      (Accelerator.instance.fullMode
          ? tr(
              '当前为全部加速档：申请登录码由加速线路与直连/备用解析同时竞速，谁先真通谁赢；轮询只走胜出的单通道，网络失败才按间隔轮换到直连/备用解析，登录码与换到的令牌 会经胜出线路运营方，运营方理论上可见。授权页（输密码与二次验证码）永远直连 GitHub 官方地址，不经任何线路。切到安全档后申请码、轮询与令牌全部直连。',
              'Full acceleration is on: sign-in codes race accelerator routes against direct/backup-resolution access; polling uses only the winning channel and rotates to direct/backup-resolution access after network failures, so the device code and the token it returns pass through that route operator, who could theoretically see them. The authorization page (password and two-factor code) always opens the official GitHub address directly, never via a route. Switch to Safe mode for fully direct sign-in code, polling and token.',
            )
          : tr(
              '当前为安全档（或加速已关）：申请登录码、轮询、授权页与令牌全部直连 GitHub，不经任何加速线路；令牌只存本机加密存储，不转发任何服务器。',
              'Safe mode (or acceleration off): sign-in code, polling, authorization page and token all go directly to GitHub, never via a route; the token is kept only in local encrypted storage and is not forwarded to any server.',
            ));

  /// PAT 导入最小 scope 文案：只引导 public_repo（公开仓库
  /// 星标），明示不要给 repo 全权限/账号管理权限。
  static String get patScopeDescription => tr(
    '粘贴已有个人访问令牌登录：只需公开仓库星标的最小权限，请勿勾选全部仓库权限或账号管理权限；细粒度令牌只需给公开仓库星标读写。令牌校验只走直连 GitHub（系统解析+备用解析），不经任何加速线路；成功后只存本机加密存储（Keystore），不转发任何服务器。',
    'Paste an existing Personal Access Token: only the minimal public_repo scope (star public repositories) is needed; do not grant full repo or account-management scopes. For fine-grained tokens, only Starring read/write on public repositories is needed. Token validation (/user) goes only directly to GitHub (system + backup resolution), never via an acceleration route; after success it is kept only in local encrypted storage (Keystore) and never forwarded.',
  );

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'GitApps (Windows)';

  bool _polling = false;
  int _pollGeneration = 0;
  // 跨轮询代次的限频记忆：回前台/点刷新新建轮询不得绕过
  // GitHub interval 立即再发，否则必触发 slow_down 升到 10 秒。
  DateTime? _lastPollSentAt;
  int _pollMinInterval = 5;
  String _pollMinIntervalCode = '';

  /// 取消代次：只被 [cancelPolling] 递增。会话申请时记录它，
  /// 申请途中被取消的会话作废；新轮询取代旧轮询只递增
  /// _pollGeneration，不误杀已申请好的新会话。
  int _cancelGeneration = 0;

  /// 取消正在进行的登录轮询（页面退出/点取消时 UI 调此方法，
  /// 或继续用 pollToken 的 cancelled 回调，二者任一生效）。
  /// 在途登录 POST 的独立客户端：取消/竞速结束时 force close，
  /// 真中断挂住的请求，不让输家继续占连接或迟到改通道状态。
  final Set<HttpClient> _activeLoginClients = {};

  void cancelPolling() {
    _pollGeneration++;
    _cancelGeneration++;
    for (final client in _activeLoginClients.toList()) {
      client.close(force: true);
    }
    _activeLoginClients.clear();
  }

  HttpClient _loginClient({Set<HttpClient>? owner}) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 6)
      ..userAgent = 'GitApps (Windows)';
    _activeLoginClients.add(client);
    owner?.add(client);
    return client;
  }

  void _closeLoginClient(HttpClient client, {Set<HttpClient>? owner}) {
    _activeLoginClients.remove(client);
    owner?.remove(client);
    client.close(force: true);
  }

  /// 授权页地址：永远直连官方地址（找茬 P1-2）。授权页要输
  /// 密码与二次验证码，改写到加速线路等于把凭据交给线路
  /// 运营方，任何档位都不改写；verificationUri 已在申请时
  /// 校验为 https://github.com，异常回退官方地址。内置
  /// 浏览器入口另有 webUrl 凭据页拦截，双层防改写。
  String verificationUrl(DeviceFlowSession session, {bool prefill = true}) =>
      buildGithubVerificationUrl(
        verificationUri: session.verificationUri,
        verificationUriComplete: session.verificationUriComplete,
        userCode: session.userCode,
        prefill: prefill,
      );

  bool get isPolling => _polling;

  /// 全部加速档下成功走通的登录线路（轮询复用同一条，
  /// 不把 device_code 逐条撒给多家线路）。复用前必须按
  /// 当前配置复核（见 [_validatedAuthRouteUsed]），配置
  /// 变化时监听即时失效（见 [_invalidateStaleAuthRoutes]）。
  AccelRoute? _authRouteUsed;
  AccelRoute? _authApiRoute;
  bool _authApiProbed = false;

  /// 配置变化时复核两份缓存线路：仍被当前配置允许才保留
  /// （并刷新为当前模板/密钥），否则立即弃用；切出全部
  /// 加速档时连探活标记一并清，重新开启后重新探活。
  void _invalidateStaleAuthRoutes() {
    final used = _authRouteUsed;
    if (used != null) {
      _authRouteUsed = Accelerator.instance.revalidateAuthRoute(used);
    }
    final api = _authApiRoute;
    if (api != null) {
      _authApiRoute = Accelerator.instance.revalidateAuthRoute(api);
      if (_authApiRoute == null) _authApiProbed = false;
    }
    if (!Accelerator.instance.fullMode) {
      _authRouteUsed = null;
      _authApiRoute = null;
      _authApiProbed = false;
    }
  }

  /// 轮询/带 Token 请求复用缓存线路前的最后一道复核：
  /// 配置已不允许（安全档/关加速/禁用/换地址）时弃用缓存
  /// 返回 null，调用方走直连/备用解析，不把 device_code
  /// 或 Token 发给已不被允许的第三方（找茬 P1-3）。
  AccelRoute? _validatedAuthRouteUsed() {
    final used = _authRouteUsed;
    if (used == null) return null;
    final fresh = Accelerator.instance.revalidateAuthRoute(used);
    _authRouteUsed = fresh;
    return fresh;
  }

  @visibleForTesting
  AccelRoute? get debugAuthRouteUsed => _authRouteUsed;

  @visibleForTesting
  set debugAuthRouteUsed(AccelRoute? route) => _authRouteUsed = route;

  /// 上次走通的直连方式：normal=系统解析，doh=备用解析 IP 直连。
  /// 登录码申请与轮询/带 Token 请求共用，避免每步先等坏的那条。
  String _lastDirectMode = 'normal';

  /// DoH 解析缓存（host → IP 列表 + 过期时间）。
  final Map<String, ({List<String> ips, DateTime until})> _dohCache = {};

  /// DoH 解析在途合并（审计 P1）：同 host 并发只发一轮
  /// 端点查询，不重复打 6 家端点、不竞态写缓存。
  final Map<String, Future<List<String>>> _dohInFlight = {};

  /// 备用解析（DoH）：系统 DNS 被污染/解析到不可达地址时，
  /// 向 DoH 端点池（国内四家优先，见 [dohEndpointsForHost]）
  /// 问 github.com / api.github.com 的真实 A 记录，
  /// 再按 IP 直连、TLS 仍按域名做 SNI 与证书校验——还是直连
  /// GitHub 本身，Token 不经任何第三方线路。2026-12-25 实测：
  /// 内置下载代理对 POST /login/device/code 只会重定向到首页
  /// 或挂住，整站镜像登录页 403/404，都做不了 Device Flow；
  /// 直连又是唯一通道，系统解析不通就只能靠备用解析救。
  Future<List<String>> _resolveDoh(String host) {
    final inFlight = _dohInFlight[host];
    if (inFlight != null) return inFlight;
    final future = _resolveDohOnce(host);
    _dohInFlight[host] = future;
    return future.whenComplete(() {
      if (identical(_dohInFlight[host], future)) _dohInFlight.remove(host);
    });
  }

  Future<List<String>> _resolveDohOnce(String host) async {
    final cached = _dohCache[host];
    if (cached != null && DateTime.now().isBefore(cached.until)) {
      return cached.ips;
    }
    final endpoints = dohEndpointsForHost(host);
    // 合并多家答案（国内四家优先排序，见 dohEndpointsForHost）：
    // 先到先得会错过更可达的那组 IP；总上限 3.5 秒，拿到
    // 国内答案后不等国外两家拖满。全部失败/无答案仍返回
    // 空，调用方走原有回退（直连/竞速其它通道），不变。
    final byIndex = <int, List<String>>{};
    final completer = Completer<void>();
    var pending = endpoints.length;
    for (var i = 0; i < endpoints.length; i++) {
      final index = i;
      () async {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 3);
        client.findProxy = (_) => 'DIRECT';
        try {
          final req = await client
              .getUrl(Uri.parse(endpoints[index]))
              .timeout(const Duration(seconds: 3));
          req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
          req.followRedirects = false;
          final resp = await req.close().timeout(const Duration(seconds: 3));
          final text = utf8.decode(
            await readCappedBody(
              resp,
              dohMaxBodyBytes,
            ).timeout(const Duration(seconds: 3)),
          );
          // JSON 端点应答以 { 开头；阿里 short=1 是纯文本
          // IP 列表（非 JSON），走 short 解析。畸形应答
          // 抛错/解析为空都按该端点无答案处理，不影响
          // 其它端点与原有回退。
          final ips = text.trimLeft().startsWith('{')
              ? parseDohAnswers(jsonDecode(text))
              : parseDohShortAnswers(text);
          if (ips.isNotEmpty) byIndex[index] = ips;
        } catch (_) {
        } finally {
          client.close(force: true);
        }
        pending--;
        // 国内四家（index<4）任一有答案且至多剩 2 家在途
        // 即完成，不等国外两家拖满 3.5 秒上限。
        final domesticDone = byIndex.keys.any((i) => i < 4);
        if (!completer.isCompleted &&
            (pending == 0 || (domesticDone && pending <= 2))) {
          completer.complete();
        }
      }();
    }
    await completer.future.timeout(
      const Duration(milliseconds: 3500),
      onTimeout: () {},
    );
    final ips = <String>[];
    for (var i = 0; i < endpoints.length; i++) {
      for (final ip in byIndex[i] ?? const <String>[]) {
        if (!ips.contains(ip)) ips.add(ip);
      }
    }
    if (ips.isNotEmpty) {
      _dohCache[host] = (
        ips: ips,
        until: DateTime.now().add(const Duration(minutes: 10)),
      );
    }
    return ips;
  }

  /// 按 DoH 解析出的 IP 直连的客户端：连接工厂轮换 IP，
  /// SecureSocket.secure(host: 域名) 保证 SNI 与证书校验
  /// 仍针对 github.com / api.github.com，不降级不跳过校验。
  HttpClient _dohClient(List<String> ips, {int startIndex = 0}) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'GitApps (Windows)';
    client.findProxy = (_) => 'DIRECT';
    var idx = startIndex;
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      // 多 IP 错峰竞速（beta34 默认开）：至多 4 个 IP 按
      // 300ms 间隔错峰建连，首个完成 TLS（真实响应前置
      // 条件）者胜，输家取消/销毁；仍是单个 HTTP 请求，
      // 不重复发 POST。含 AAAA 时 v4/v6 同场竞速。
      final port = uri.port == 0 ? 443 : uri.port;
      final ordered = [
        for (var i = 0; i < ips.length && i < 4; i++)
          ips[(idx + i) % ips.length],
      ];
      idx += ordered.length;
      final tasks = <ConnectionTask<Socket>>[];
      final completer = Completer<SecureSocket>();
      var launched = 0;
      var failed = 0;
      Timer? stagger;
      void launchNext() {
        if (completer.isCompleted || launched >= ordered.length) return;
        final ip = ordered[launched++];
        () async {
          try {
            final task = await Socket.startConnect(ip, port);
            tasks.add(task);
            final socket = await task.socket;
            final secure = await SecureSocket.secure(socket, host: uri.host);
            if (completer.isCompleted) {
              secure.destroy();
            } else {
              completer.complete(secure);
            }
          } catch (e) {
            failed++;
            if (!completer.isCompleted && failed >= ordered.length) {
              completer.completeError(e);
            } else if (!completer.isCompleted && launched < ordered.length) {
              // 本 IP 明确失败立即补发下一个，不空等错峰。
              launchNext();
            }
          }
        }();
        if (launched < ordered.length) {
          stagger = Timer(const Duration(milliseconds: 300), launchNext);
        }
      }

      launchNext();
      final secure = completer.future.whenComplete(() {
        stagger?.cancel();
        for (final t in tasks) {
          t.cancel();
        }
      });
      return ConnectionTask.fromSocket(secure, () {
        stagger?.cancel();
        for (final t in tasks) {
          t.cancel();
        }
      });
    };
    return client;
  }

  /// 备用解析直连 POST：先 DoH 解析目标域名，再按 IP
  /// 逐个直连（首个 IP 被过滤时试下一个，不整条判死），
  /// 总时限内分摊。客户端登记到在途集，取消可真中断。
  Future<Map<String, dynamic>> _postFormDoh(
    String url,
    Map<String, String> form, {
    Duration timeout = const Duration(seconds: 10),
    Set<HttpClient>? owner,
  }) async {
    final host = Uri.parse(url).host;
    final deadline = DateTime.now().add(timeout);
    final ips = await _resolveDoh(host);
    if (ips.isEmpty) {
      throw GithubAuthException(
        tr('备用解析失败', 'Backup resolution failed'),
        isNetwork: true,
      );
    }
    Object? lastError;
    final tries = ips.length > 3 ? 3 : ips.length;
    for (var i = 0; i < tries; i++) {
      final remain = deadline.difference(DateTime.now());
      if (remain <= const Duration(milliseconds: 800)) break;
      final client = _dohClient(ips, startIndex: i);
      _activeLoginClients.add(client);
      owner?.add(client);
      try {
        return await _postFormOnce(url, form, timeout: remain, client: client);
      } catch (e) {
        lastError = e;
      } finally {
        _closeLoginClient(client, owner: owner);
      }
    }
    throw lastError ??
        GithubAuthException(
          tr('备用解析直连失败', 'Backup-resolution direct failed'),
          isNetwork: true,
        );
  }

  /// 申请码通道竞速（lhj 2026-12-25 大陆无外部加速
  /// 登录无响应修复）：加速线路与直连/备用解析**同时出发**
  /// 竞速，不再让已知不擅长登录 POST 的下载代理独占
  /// 10 秒、直连排队等满；严格胜出判据见
  /// [isValidDeviceFlowResponse]，代理 JSON error 不算赢；
  /// 每 attempt 独立客户端+总时限，胜出/超时/取消即
  /// force close 输家，迟到结果不改通道状态。胜出通道
  /// 随结果返回并写入会话，轮询粘性只走它（见
  /// [_postFormSingle]），不再每轮多通道竞速。
  /// 全部加速档至多 6 条加速线路 + 直连 + 备用解析同场；
  /// 安全档/关/手动直连只直连+备用解析竞速，恒直连。
  Future<({Map<String, dynamic> json, String channel, AccelRoute? route})>
  _postFormStartRace(
    String url,
    Map<String, String> form, {
    void Function(String stage)? onStage,
  }) async {
    // 本轮竞速自有客户端集（审计 P1）：胜出/超时只关
    // 本轮输家，不误杀并发轮询/另一轮登录的在途请求
    // （旧 finally 关全局集合会把并发登录一并掐死）。
    final raceClients = <HttpClient>{};
    final attempts =
        <
          (
            String,
            String,
            AccelRoute?,
            Future<Map<String, dynamic>> Function(),
            void Function(),
          )
        >[];
    void addRoute(AccelRoute route) {
      attempts.add((
        route.name,
        deviceFlowChannelRoute,
        route,
        () {
          final client = _loginClient(owner: raceClients);
          return _postFormOnce(
            route.apply(url),
            form,
            serviceKey: route.serviceKey,
            route: route,
            timeout: const Duration(seconds: 8),
            client: client,
          ).whenComplete(() => _closeLoginClient(client, owner: raceClients));
        },
        () => _authRouteUsed = route,
      ));
    }

    // 手动指定直连时尊重设置，只走直连+备用解析。
    final manualDirect = Accelerator.instance.config.manualRouteId == 'direct';
    if (!manualDirect) {
      for (final route in Accelerator.instance.authAttemptRoutes().take(6)) {
        addRoute(route);
      }
    }
    attempts.add((
      tr('直连', 'direct'),
      deviceFlowChannelDirect,
      null,
      () {
        final client = _loginClient(owner: raceClients);
        return _postFormOnce(
          url,
          form,
          // 登录直连慢网时限放宽（正常使用走镜像没问题，
          // 登录直连 10 秒在大陆慢网经常不够、时连时断）。
          timeout: const Duration(seconds: 18),
          client: client,
        ).whenComplete(() => _closeLoginClient(client, owner: raceClients));
      },
      () {
        _authRouteUsed = null;
        _lastDirectMode = 'normal';
      },
    ));
    attempts.add((
      tr('备用解析直连', 'backup-resolution direct'),
      deviceFlowChannelDoh,
      null,
      () => _postFormDoh(
        url,
        form,
        timeout: const Duration(seconds: 18),
        owner: raceClients,
      ),
      () {
        _authRouteUsed = null;
        _lastDirectMode = 'doh';
      },
    ));
    onStage?.call(
      tr(
        '正在申请登录码（加速线路与直连同时尝试）…',
        'Requesting sign-in code (routes and direct at once)…',
      ),
    );
    final failed = <String>[];
    final completer =
        Completer<
          ({Map<String, dynamic> json, String channel, AccelRoute? route})
        >();
    var pending = attempts.length;
    var settled = false;
    for (final (label, channel, route, run, onWin) in attempts) {
      run()
          .then((j) {
            if (settled) return;
            if (isValidDeviceFlowResponse(j, start: true)) {
              settled = true;
              onWin();
              if (!completer.isCompleted) {
                completer.complete((json: j, channel: channel, route: route));
              }
            } else {
              failed.add(label);
              if (--pending == 0 && !settled) {
                settled = true;
                completer.completeError(_loginNetworkError(failed));
              }
            }
          })
          .catchError((Object e) {
            if (settled) return;
            failed.add(label);
            if (--pending == 0 && !settled) {
              settled = true;
              completer.completeError(_loginNetworkError(failed));
            }
          });
    }
    try {
      return await completer.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          settled = true;
          throw _loginNetworkError([
            ...failed,
            tr('其余通道超时', 'other channels timed out'),
          ]);
        },
      );
    } finally {
      // 胜出/超时后只关本轮输家（自有集合），并发的
      // 轮询/登录请求不受影响。
      for (final client in raceClients.toList()) {
        _closeLoginClient(client, owner: raceClients);
      }
    }
  }

  /// 轮询单通道发送：每轮只发当前粘性通道一个请求，
  /// 不并行竞速、不把 device_code 撒给多家。应答不是
  /// 真有效轮询结果（代理 JSON error 等）按网络失败抛，
  /// 调用方等 interval 后串行轮换下一通道。线路通道
  /// 发送前按当前配置复核，配置已不允许时绝不发送
  /// （P1-3），同样按网络失败轮换到直连。
  Future<Map<String, dynamic>> _postFormSingle(
    String channel,
    AccelRoute? route,
    String url,
    Map<String, String> form,
  ) async {
    Map<String, dynamic> j;
    if (channel == deviceFlowChannelRoute && route != null) {
      final fresh = Accelerator.instance.revalidateAuthRoute(route);
      if (fresh == null) {
        if (_authRouteUsed?.id == route.id) _authRouteUsed = null;
        throw GithubAuthException(
          tr(
            '胜出线路已被当前设置停用，改走直连',
            'Winning route disabled by current settings; switching to direct',
          ),
          isNetwork: true,
        );
      }
      final client = _loginClient();
      try {
        j = await _postFormOnce(
          fresh.apply(url),
          form,
          serviceKey: fresh.serviceKey,
          route: fresh,
          timeout: const Duration(seconds: 8),
          client: client,
        );
      } finally {
        _closeLoginClient(client);
      }
      if (!isValidDeviceFlowResponse(j, start: false)) {
        throw _loginNetworkError([fresh.name]);
      }
      _authRouteUsed = fresh;
      return j;
    }
    if (channel == deviceFlowChannelDoh) {
      j = await _postFormDoh(url, form, timeout: const Duration(seconds: 10));
      if (!isValidDeviceFlowResponse(j, start: false)) {
        throw _loginNetworkError([tr('备用解析直连', 'backup-resolution direct')]);
      }
      _authRouteUsed = null;
      _lastDirectMode = 'doh';
      return j;
    }
    final client = _loginClient();
    try {
      j = await _postFormOnce(
        url,
        form,
        timeout: const Duration(seconds: 10),
        client: client,
      );
    } finally {
      _closeLoginClient(client);
    }
    if (!isValidDeviceFlowResponse(j, start: false)) {
      throw _loginNetworkError([tr('直连', 'direct')]);
    }
    _authRouteUsed = null;
    _lastDirectMode = 'normal';
    return j;
  }

  /// 轮询全局单在途串行链：新一轮登录取代旧轮询时，
  /// 旧轮询在途请求未结束前新请求只排队不发送，任一
  /// 时刻至多一个轮询 POST 在途；排队中的旧代次请求
  /// 执行前复查代次，被取代的直接作废不发送。
  Future<void> _pollChain = Future<void>.value();

  Future<T> _serializedPoll<T>(Future<T> Function() op) {
    final task = _pollChain.then((_) => op());
    _pollChain = task.then((_) {}, onError: (_) {});
    return task;
  }

  /// 登录网络失败如实带上哪几条通道失败，方便用户反馈定位，
  /// 不再只给一句「网络连接失败」。
  GithubAuthException _loginNetworkError(List<String> failed) {
    final detail = failed.isEmpty ? '' : '（${failed.join('、')}）';
    return GithubAuthException(
      tr(
        '网络连接失败$detail，请检查网络后重试',
        'Network connection failed$detail, please try again',
      ),
      isNetwork: true,
    );
  }

  Future<Map<String, dynamic>> _postFormOnce(
    String url,
    Map<String, String> form, {
    String serviceKey = '',
    AccelRoute? route,
    Duration timeout = const Duration(seconds: 25),
    HttpClient? client,
  }) async {
    // 总 deadline：建连/响应/读 body 共用一份时限，
    // 超时 abort 本请求真取消（审计 P1），不留挂住的
    // POST 在后台继续占连接或迟到回写通道状态。
    final deadline = DateTime.now().add(timeout);
    Duration remain() {
      final r = deadline.difference(DateTime.now());
      return r <= Duration.zero ? const Duration(milliseconds: 1) : r;
    }

    HttpClientRequest? request;
    Timer? abortTimer;
    void armAbortTimer() {
      abortTimer?.cancel();
      abortTimer = Timer(remain(), () {
        try {
          request?.abort();
        } catch (_) {}
      });
    }

    try {
      // 发送前复核（审计 P0）：线路在竞速组装后、真正
      // 发送前配置可能已变（切安全档/关加速/禁用/换
      // 模板或密钥），不允许则不发并报错，device_code
      // 绝不发给已不被允许的第三方。
      if (route != null) {
        final fresh = Accelerator.instance.revalidateAuthRoute(route);
        if (fresh == null ||
            fresh.template != route.template ||
            fresh.serviceKey != route.serviceKey) {
          throw GithubAuthException(
            tr(
              '加速线路已被当前设置停用，未发送登录请求',
              'Acceleration route disabled by current settings; sign-in request not sent',
            ),
            isNetwork: true,
          );
        }
      }
      armAbortTimer();
      request = await (client ?? _client)
          .postUrl(Uri.parse(url))
          .timeout(remain());
      // 登录 POST 不跟随重定向：下载代理会把 /login/* 301 到
      // 首页，跟过去只会拿到 HTML；重定向即判该通道失败，
      // X-Accel-Key/device_code 不随重定向外泄（审计 P0）。
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (serviceKey.isNotEmpty) {
        request.headers.set('X-Accel-Key', serviceKey);
      }
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      final body = utf8.encode(
        form.entries
            .map(
              (e) =>
                  '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
            )
            .join('&'),
      );
      request.contentLength = body.length;
      request.add(body);
      // 紧邻发送（close）前最后一道复核：建连等待期间
      // 配置变化同样拦截，此时请求尚未发出可安全 abort。
      if (route != null &&
          Accelerator.instance.revalidateAuthRoute(route) == null) {
        request.abort();
        throw GithubAuthException(
          tr(
            '加速线路已被当前设置停用，未发送登录请求',
            'Acceleration route disabled by current settings; sign-in request not sent',
          ),
          isNetwork: true,
        );
      }
      final response = await request.close().timeout(remain());
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await response
            .listen((_) {})
            .cancel()
            .timeout(const Duration(seconds: 2), onTimeout: () {})
            .catchError((_) {});
        throw GithubAuthException(
          tr(
            '通道返回重定向（HTTP ${response.statusCode}）',
            'Channel returned a redirect (HTTP ${response.statusCode})',
          ),
          statusCode: response.statusCode,
          isNetwork: true,
        );
      }
      final text = utf8.decode(
        await readCappedBody(response, authPostMaxBodyBytes).timeout(remain()),
      );
      if (response.statusCode >= 400) {
        throw GithubAuthException(
          tr(
            '通道返回 HTTP ${response.statusCode}',
            'Channel returned HTTP ${response.statusCode}',
          ),
          statusCode: response.statusCode,
          isNetwork: true,
        );
      }
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        throw GithubAuthException(
          tr(
            'GitHub 返回异常（HTTP ${response.statusCode}）',
            'GitHub returns exception (HTTP ${response.statusCode})',
          ),
          statusCode: response.statusCode,
          isNetwork: true,
        );
      }
      final map = safeMap(decoded);
      if (map == null) {
        throw GithubAuthException(
          tr(
            'GitHub 返回异常（HTTP ${response.statusCode}）',
            'GitHub returns exception (HTTP ${response.statusCode})',
          ),
          statusCode: response.statusCode,
          isNetwork: true,
        );
      }
      return map;
    } on GithubAuthException {
      rethrow;
    } catch (e) {
      throw GithubAuthException(
        tr(
          '网络连接失败，请检查网络后重试',
          'Network connection failed, please check the network and try again',
        ),
        isNetwork: true,
      );
    } finally {
      abortTimer?.cancel();
    }
  }

  /// 第一步：申请 device_code + user_code。竞速胜出通道
  /// 写入会话，轮询粘性只走它。
  Future<DeviceFlowSession> startDeviceFlow({
    void Function(String stage)? onStage,
  }) async {
    final generation = _cancelGeneration;
    final result = await _postFormStartRace(
      'https://github.com/login/device/code',
      {'client_id': clientId, 'scope': scope},
      onStage: onStage,
    );
    final j = result.json;
    final deviceCode = safeStr(j['device_code']);
    final userCode = safeStr(j['user_code']);
    if (deviceCode.isEmpty || userCode.isEmpty) {
      throw GithubAuthException(
        tr(
          '申请登录码失败：${safeStr(j['error']).isEmpty ? tr('未知', 'Unknown') : safeStr(j['error'])}',
          'Failed to apply for login code: ${safeStr(j['error']).isEmpty ? tr('未知', 'Unknown') : safeStr(j['error'])}',
        ),
      );
    }
    return DeviceFlowSession(
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: _safeVerificationUri(safeStr(j['verification_uri'])),
      verificationUriComplete: _safeVerificationUriComplete(
        safeStr(j['verification_uri_complete']),
        userCode,
      ),
      expiresIn:
          (safeInt(j['expires_in']) == 0 ? 900 : safeInt(j['expires_in']))
              .clamp(60, 3600),
      interval: (safeInt(j['interval']) == 0 ? 5 : safeInt(j['interval']))
          .clamp(1, 60),
      generation: generation,
      pollChannel: result.channel,
      pollRoute: result.route,
    );
  }

  /// verification_uri 只认 https://github.com，仿冒/异常一律回退官方地址。
  String _safeVerificationUri(String raw) =>
      safeGithubVerificationUri(raw)?.toString() ??
      'https://github.com/login/device';

  /// verification_uri_complete 同样只认 https://github.com，
  /// 且带 user_code 时必须与本次一致，否则弃用（本地拼装兜底）。
  String _safeVerificationUriComplete(String raw, String userCode) {
    final uri = safeGithubVerificationUri(raw);
    if (uri == null) return '';
    final code = uri.queryParameters['user_code'];
    if (code != null && code.isNotEmpty && code != userCode) return '';
    return uri.toString();
  }

  /// 第二步：按 interval 单通道粘性轮询换 Token，直到
  /// 授权/拒绝/过期。每轮只发当前通道一个请求（全局单
  /// 在途串行链），网络失败等 interval 后串行轮换下一
  /// 通道，拿到真应答的通道继续粘性使用；slow_down 读
  /// 应答 interval 作为新间隔。[cancelled] 返回 true 或
  /// 调用 [cancelPolling] 时中止；新一轮登录直接取代旧
  /// 轮询（递增代次，旧轮询自行中止），不因旧轮询尚未
  /// 退出而报「已有登录正在进行」卡死重登；网络异常不
  /// 终止轮询、不按失败次数放弃（找茬 P1-9），退避轮换
  /// 重试直到登录码过期（expires_in）才停，弱网下用户
  /// 输完码回来不因 21 次失败看到登录已中止。
  Future<GithubCredential> pollCredential(
    DeviceFlowSession session, {
    required bool Function() cancelled,
    void Function(String stage)? onStage,

    /// 授权返回/手动刷新时首查立即发，不等间隔（已授权
    /// 却显示未登录根因之一：轮询还在退避等待）。
    bool immediateFirst = false,
  }) async {
    // 申请登录码途中已被取消：不续上这轮登录。
    if (session.generation != _cancelGeneration) {
      throw GithubAuthException(tr('已取消登录', 'Login canceled'));
    }
    final generation = ++_pollGeneration;
    _polling = true;
    bool isCancelled() => cancelled() || generation != _pollGeneration;
    try {
      // 官方间隔基线：slow_down 读应答 interval 更新它，
      // authorization_pending 回到基线，不回落到旧间隔
      // 反复触发 slow_down。
      var baseInterval = session.interval.clamp(1, 60);
      if (_pollMinIntervalCode == session.deviceCode &&
          _pollMinInterval > baseInterval) {
        baseInterval = _pollMinInterval;
      }
      var interval = baseInterval;
      final deadline = DateTime.now().add(Duration(seconds: session.expiresIn));
      var networkFailures = 0;
      var firstPoll = true;
      // 粘性通道：从申请胜出通道起步；胜出线路缺失/已被
      // 当前配置停用时从轮换顺序剔除，只走直连/备用解析。
      var channel = session.pollChannel;
      if (channel == deviceFlowChannelRoute && session.pollRoute == null) {
        channel = deviceFlowChannelDirect;
      }
      final order = deviceFlowPollChannelOrder(channel).toList();
      // 全部加速档（已弹窗警告确认）：轮询线路不只胜出
      // 一条，网络失败逐条换其它已通/候选线路（与浏览器
      // 本地转发同批整站/{url} 线路），全换完才落直连/
      // 备用解析；安全档恒直连+备用解析，凭据不给第三方
      // 定版不变。串行单在途，不并行撒 device_code。
      final pollRoutes = <AccelRoute>[
        if (session.pollRoute != null) session.pollRoute!,
        for (final r in Accelerator.instance.authAttemptRoutes())
          if (r.id != session.pollRoute?.id) r,
      ].take(8).toList();
      var pollRouteIndex = 0;
      AccelRoute? currentRoute() =>
          pollRoutes.isEmpty ? session.pollRoute : pollRoutes[pollRouteIndex];
      while (DateTime.now().isBefore(deadline)) {
        // 分片等待，取消即时生效，不等满 interval；等待夹到
        // 登录码过期时刻，不越过 expires_in 再发一轮。
        final wait = firstPoll && immediateFirst
            ? Duration.zero
            : deviceFlowPollWait(
                intervalSeconds: interval,
                now: DateTime.now(),
                deadline: deadline,
              );
        firstPoll = false;
        final waitUntil = DateTime.now().add(wait);
        while (DateTime.now().isBefore(waitUntil)) {
          if (isCancelled()) {
            throw GithubAuthException(tr('已取消登录', 'Login canceled'));
          }
          final remain = waitUntil.difference(DateTime.now());
          await Future<void>.delayed(
            remain < const Duration(milliseconds: 250)
                ? remain
                : const Duration(milliseconds: 250),
          );
        }
        if (isCancelled()) {
          throw GithubAuthException(tr('已取消登录', 'Login canceled'));
        }
        // 等待期间登录码已过期：停轮询报过期，不再发送。
        if (!DateTime.now().isBefore(deadline)) break;
        // 发送前复核胜出线路仍被当前配置允许：已切安全档/
        // 关加速/禁用时剔除线路通道，本轮改发直连（仍是
        // 单通道），device_code 不发给不被允许的第三方。
        if (channel == deviceFlowChannelRoute &&
            (currentRoute() == null ||
                Accelerator.instance.revalidateAuthRoute(currentRoute()!) ==
                    null)) {
          // 当前线路被停用：先换下一条候选线路，无候选才
          // 落直连/备用解析。
          if (pollRouteIndex + 1 < pollRoutes.length) {
            pollRouteIndex++;
          } else {
            order.remove(deviceFlowChannelRoute);
            channel = order.isEmpty ? deviceFlowChannelDirect : order.first;
          }
          if (_authRouteUsed?.id == session.pollRoute?.id) {
            _authRouteUsed = null;
          }
        }
        Map<String, dynamic> j;
        try {
          // 全局单在途：排队等前一个轮询请求结束，执行前
          // 复查代次，被取代/已取消的排队请求不发送。
          // 限频闸门：距上次发送不足基线间隔先等满（回前台
          // immediate 也不绕过），避免 slow_down。
          final lastSent = _lastPollSentAt;
          if (lastSent != null) {
            final earliest = lastSent.add(Duration(seconds: baseInterval));
            while (DateTime.now().isBefore(earliest)) {
              if (isCancelled()) {
                throw GithubAuthException(tr('已取消登录', 'Login canceled'));
              }
              final remain = earliest.difference(DateTime.now());
              await Future<void>.delayed(
                remain < const Duration(milliseconds: 250)
                    ? remain
                    : const Duration(milliseconds: 250),
              );
            }
          }
          _lastPollSentAt = DateTime.now();
          j = await _serializedPoll(() async {
            if (isCancelled()) {
              throw GithubAuthException(tr('已取消登录', 'Login canceled'));
            }
            return _postFormSingle(
              channel,
              currentRoute(),
              'https://github.com/login/oauth/access_token',
              {
                'client_id': clientId,
                'device_code': session.deviceCode,
                'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
              },
            );
          });
          networkFailures = 0;
          interval = baseInterval;
        } on GithubAuthException catch (e) {
          if (!e.isNetwork) rethrow;
          // 网络失败：不终止登录、不按次数放弃（P1-9），
          // 不并行补发其它通道；退避后串行轮换下一通道，
          // 一直重试到登录码过期。失败次数与下次间隔回传
          // UI，不再假装无响应。
          networkFailures++;
          // 线路失败先逐条换下一条线路（走通线路自动换线），
          // 线路换完才轮换直连/备用解析，之后循环回线路首条。
          if (channel == deviceFlowChannelRoute &&
              pollRouteIndex + 1 < pollRoutes.length) {
            pollRouteIndex++;
          } else {
            channel = nextDeviceFlowPollChannel(order, channel);
            if (channel == deviceFlowChannelRoute) pollRouteIndex = 0;
          }
          interval = deviceFlowFailureBackoffInterval(
            baseInterval: baseInterval,
            consecutiveFailures: networkFailures,
            channelCount:
                order.length +
                (pollRoutes.length > 1 ? pollRoutes.length - 1 : 0),
          );
          onStage?.call(
            tr(
              '网络不通，已失败 $networkFailures 次，$interval 秒后换通道重试，登录码过期前会持续重试…',
              'Network unreachable, $networkFailures failures, retrying on another channel in ${interval}s until the code expires…',
            ),
          );
          continue;
        }
        if (isCancelled()) {
          throw GithubAuthException(tr('已取消登录', 'Login canceled'));
        }
        final token = safeStr(j['access_token']);
        if (token.isNotEmpty) return GithubCredential.fromOAuthJson(j);
        // 空 token 不算登录成功，继续按 error 状态处理。
        switch (safeStr(j['error'])) {
          case 'authorization_pending':
            // 通道已通且粘性保留：间隔回到当前基线。
            interval = baseInterval;
            onStage?.call(tr('等待授权…', 'Waiting for authorization…'));
            break;
          case 'slow_down':
            // 读应答 interval 作为新基线，缺失才加 5 秒。
            baseInterval = deviceFlowSlowDownInterval(
              current: interval,
              responseInterval: j['interval'],
            );
            interval = baseInterval;
            _pollMinInterval = baseInterval;
            _pollMinIntervalCode = session.deviceCode;
            onStage?.call(
              tr(
                '请求过于频繁，按 GitHub 要求间隔 $interval 秒重试…',
                'Too frequent; retrying every $interval seconds as GitHub requires…',
              ),
            );
            break;
          case 'expired_token':
            throw GithubAuthException(
              tr(
                '登录码已过期，请重新登录',
                'The login code has expired, please log in again',
              ),
            );
          case 'access_denied':
            throw GithubAuthException(tr('已拒绝授权', 'Authorization denied'));
          default:
            throw GithubAuthException(
              tr(
                '登录失败：${safeStr(j['error']).isEmpty ? tr('未知', 'Unknown') : safeStr(j['error'])}',
                'Login failed: ${safeStr(j['error']).isEmpty ? tr('未知', 'Unknown') : safeStr(j['error'])}',
              ),
            );
        }
      }
      throw GithubAuthException(
        tr('登录码已过期，请重新登录', 'The login code has expired, please log in again'),
      );
    } finally {
      // 只有当前代次的轮询能清标志：被新一轮取代的旧轮询退出时
      // 不得把新轮询的 _polling 误清。
      if (generation == _pollGeneration) _polling = false;
    }
  }

  Future<String> pollToken(
    DeviceFlowSession session, {
    required bool Function() cancelled,
    void Function(String stage)? onStage,
    bool immediateFirst = false,
  }) async => (await pollCredential(
    session,
    cancelled: cancelled,
    onStage: onStage,
    immediateFirst: immediateFirst,
  )).accessToken;

  /// 刷新过期 access_token：refresh_token 轮换制，绝不
  /// 并行撒多通道（旧 refresh 用一次即失效，并行会互相
  /// 作废）。串行直连→备用解析→加速线路逐条，拿到真
  /// 应答即定案；bad_refresh_token 明示需重新登录。
  Future<GithubCredential> refreshCredential(
    GithubCredential credential,
  ) async {
    if (!credential.hasRefresh) {
      throw GithubAuthException(
        tr('登录已过期，请重新登录', 'Sign-in expired; please sign in again'),
        statusCode: 401,
      );
    }
    final form = {
      'client_id': clientId,
      'grant_type': 'refresh_token',
      'refresh_token': credential.refreshToken,
    };
    const url = 'https://github.com/login/oauth/access_token';
    final channels = <(String, AccelRoute?)>[
      (deviceFlowChannelDirect, null),
      (deviceFlowChannelDoh, null),
      for (final r in Accelerator.instance.authAttemptRoutes().take(4))
        (deviceFlowChannelRoute, r),
    ];
    Object? lastError;
    for (final (channel, route) in channels) {
      try {
        final j = await _serializedPoll(
          () => _postFormSingle(channel, route, url, form),
        );
        if (safeStr(j['access_token']).isNotEmpty) {
          return mergeRefreshedCredential(
            credential,
            GithubCredential.fromOAuthJson(j),
          );
        }
        final error = safeStr(j['error']);
        if (refreshErrorNeedsRelogin(error)) {
          throw GithubAuthException(
            tr('登录已过期，请重新登录', 'Sign-in expired; please sign in again'),
            statusCode: 401,
          );
        }
        lastError = GithubAuthException(
          tr('刷新登录失败：$error', 'Refreshing sign-in failed: $error'),
          isNetwork: true,
        );
      } on GithubAuthException catch (e) {
        if (e.statusCode == 401) rethrow;
        lastError = e;
      }
    }
    throw lastError ??
        GithubAuthException(
          tr(
            '刷新登录失败，请检查网络后重试',
            'Refreshing sign-in failed; check network and retry',
          ),
          isNetwork: true,
        );
  }

  /// 全部加速档选一条真通的 API 线路：申请码胜出的线路
  /// 已真通登录 POST，直接复用不再探活；否则无 Token
  /// 探活（GET /zen）竞速，只把 Token 发给胜出的那一条。
  /// 安全档/加速关返回 null（直连）。线路失败时调用方
  /// 清缓存重探，不会话内永久缓存死线路。
  /// 探活在途合并（审计 P1）：并发带 Token 请求共用
  /// 一轮探活，不重复发 zen、不竞态写缓存线路。
  Future<AccelRoute?>? _authApiProbeInFlight;

  Future<AccelRoute?> _pickAuthApiRoute() {
    final inFlight = _authApiProbeInFlight;
    if (inFlight != null) return inFlight;
    final future = _pickAuthApiRouteOnce();
    _authApiProbeInFlight = future;
    return future.whenComplete(() {
      if (identical(_authApiProbeInFlight, future)) {
        _authApiProbeInFlight = null;
      }
    });
  }

  Future<AccelRoute?> _pickAuthApiRouteOnce() async {
    if (!Accelerator.instance.fullMode) return null;
    final used = _validatedAuthRouteUsed();
    if (used != null) return used;
    if (_authApiProbed) {
      final api = _authApiRoute;
      if (api == null) return null;
      _authApiRoute = Accelerator.instance.revalidateAuthRoute(api);
      if (_authApiRoute != null) return _authApiRoute;
      _authApiProbed = false;
    }
    _authApiProbed = true;
    final routes = Accelerator.instance.authAttemptRoutes().take(3).toList();
    if (routes.isEmpty) return null;
    final completer = Completer<AccelRoute?>();
    var pending = routes.length;
    for (final route in routes) {
      () async {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..userAgent = 'GitApps (Windows)';
        try {
          // 发送前复核（审计 P0）：组装后配置已变则不发，
          // X-Accel-Key 不发给已停用线路。
          final fresh = Accelerator.instance.revalidateAuthRoute(route);
          if (fresh == null) return;
          final req = await client
              .getUrl(Uri.parse(fresh.apply('https://api.github.com/zen')))
              .timeout(const Duration(seconds: 4));
          // 禁自动重定向：密钥不随重定向外泄（审计 P0）。
          req.followRedirects = false;
          if (fresh.serviceKey.isNotEmpty) {
            req.headers.set('X-Accel-Key', fresh.serviceKey);
          }
          if (Accelerator.instance.revalidateAuthRoute(fresh) == null) {
            req.abort();
            return;
          }
          final resp = await req.close().timeout(const Duration(seconds: 4));
          // capped 排空：大响应不无限读入。
          try {
            await readCappedBody(
              resp,
              authPostMaxBodyBytes,
            ).timeout(const Duration(seconds: 2));
          } catch (_) {
            req.abort();
          }
          if (resp.statusCode >= 200 && resp.statusCode < 300) {
            if (!completer.isCompleted) completer.complete(fresh);
          }
        } catch (_) {
        } finally {
          // 审计 P1：成功/失败/异常都关客户端（旧实现
          // 成功 return 前漏关、pending 不递减靠超时兜底）。
          client.close(force: true);
          if (!completer.isCompleted && --pending == 0) {
            completer.complete(null);
          }
        }
      }();
    }
    _authApiRoute = await completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => null,
    );
    // 胜出线路返回前再复核：探活期间切安全档则弃用。
    if (_authApiRoute != null) {
      _authApiRoute = Accelerator.instance.revalidateAuthRoute(_authApiRoute!);
      if (_authApiRoute == null) _authApiProbed = false;
    }
    return _authApiRoute;
  }

  Future<({int status, String text, HttpHeaders headers})> _apiOnce(
    String token,
    String method,
    String path, {
    AccelRoute? route,
    HttpClient? client,
    Duration timeout = const Duration(seconds: 10),
    String? baseUrl,
  }) async {
    final deadline = DateTime.now().add(timeout);
    Duration remain() {
      final r = deadline.difference(DateTime.now());
      return r <= Duration.zero ? const Duration(milliseconds: 1) : r;
    }

    // 发送前紧邻复核（审计 P0）：Token 只发给当前配置
    // 仍允许的那一条线路；配置已变（安全档/关加速/禁用/
    // 换模板密钥）则不发并报错，绝不先发再说。
    var effectiveRoute = route;
    if (route != null) {
      effectiveRoute = Accelerator.instance.revalidateAuthRoute(route);
      if (effectiveRoute == null ||
          effectiveRoute.template != route.template ||
          effectiveRoute.serviceKey != route.serviceKey) {
        throw GithubAuthException(
          tr(
            '加速线路已被当前设置停用，未发送登录请求',
            'Acceleration route disabled by current settings; sign-in request not sent',
          ),
          isNetwork: true,
        );
      }
    }
    var current = Uri.parse(
      baseUrl ??
          (effectiveRoute == null
              ? 'https://api.github.com$path'
              : effectiveRoute.apply('https://api.github.com$path')),
    );
    HttpClientRequest? request;
    final abortTimer = Timer(timeout, () {
      try {
        request?.abort();
      } catch (_) {}
    });
    try {
      // 手动重定向至多 3 跳（审计 P0）：禁自动跟随，
      // X-Accel-Key 只发首跳、Authorization 跨 host 必剥。
      for (var hop = 0; hop <= 3; hop++) {
        request = await (client ?? _client)
            .openUrl(method, current)
            .timeout(remain());
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
        final policy = hop == 0
            ? (stripAccelKey: false, stripAuthorization: false)
            : redirectHeaderPolicy(
                Uri.parse(
                  baseUrl ??
                      (effectiveRoute == null
                          ? 'https://api.github.com$path'
                          : effectiveRoute.apply(
                              'https://api.github.com$path',
                            )),
                ),
                current,
              );
        if (!policy.stripAuthorization) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        request.headers.set('X-GitHub-Api-Version', '2022-11-28');
        if (hop == 0 &&
            effectiveRoute != null &&
            effectiveRoute.serviceKey.isNotEmpty) {
          request.headers.set('X-Accel-Key', effectiveRoute.serviceKey);
        }
        // 紧邻发送前最后一道复核（建连等待期间配置变化）。
        if (hop == 0 &&
            effectiveRoute != null &&
            Accelerator.instance.revalidateAuthRoute(effectiveRoute) == null) {
          request.abort();
          throw GithubAuthException(
            tr(
              '加速线路已被当前设置停用，未发送登录请求',
              'Acceleration route disabled by current settings; sign-in request not sent',
            ),
            isNetwork: true,
          );
        }
        final response = await request.close().timeout(remain());
        if (response.statusCode >= 300 && response.statusCode < 400) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response
              .listen((_) {})
              .cancel()
              .timeout(const Duration(seconds: 2), onTimeout: () {})
              .catchError((_) {});
          if (location == null || location.isEmpty || hop == 3) {
            return (
              status: response.statusCode,
              text: '',
              headers: response.headers,
            );
          }
          final next = current.resolve(location);
          if ((next.scheme != 'https' && next.scheme != 'http') ||
              next.host.isEmpty ||
              (current.scheme == 'https' && next.scheme == 'http')) {
            throw GithubAuthException(
              tr('重定向目标不安全，已中断', 'Unsafe redirect target, aborted'),
              statusCode: response.statusCode,
              isNetwork: true,
            );
          }
          current = next;
          continue;
        }
        if (response.contentLength > authApiMaxBodyBytes) {
          request.abort();
          await response.listen((_) {}).cancel().catchError((_) {});
          throw GithubAuthException(
            tr('GitHub 返回数据过大，已中断', 'GitHub response too large, aborted'),
            isNetwork: true,
          );
        }
        final text = utf8.decode(
          await readCappedBody(response, authApiMaxBodyBytes).timeout(remain()),
        );
        return (
          status: response.statusCode,
          text: text,
          headers: response.headers,
        );
      }
      throw GithubAuthException(
        tr('网络连接失败，请检查网络后重试', 'Network connection failed'),
        isNetwork: true,
      );
    } finally {
      abortTimer.cancel();
    }
  }

  /// 测试入口：对指定 URL 发一次带 Token 请求（本地
  /// 服务器验 401/重定向剥头），生产路径不调用。
  @visibleForTesting
  Future<({int status, String text, HttpHeaders headers})> debugApiOnceForTest(
    String token,
    String method,
    String url, {
    HttpClient? client,
  }) =>
      _apiOnce(token, method, '', baseUrl: url, client: client ?? HttpClient());

  /// 一种直连方式的一次 API 尝试（DoH 逐 IP 试）。
  Future<({int status, String text, HttpHeaders headers})> _apiDirect(
    String token,
    String method,
    String path,
    String mode, {
    Set<HttpClient>? owner,
  }) async {
    if (mode != 'doh') {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 6)
        ..userAgent = 'GitApps (Windows)';
      owner?.add(client);
      try {
        return await _apiOnce(token, method, path, client: client);
      } finally {
        owner?.remove(client);
        client.close(force: true);
      }
    }
    final ips = await _resolveDoh('api.github.com');
    if (ips.isEmpty) {
      throw GithubAuthException(
        tr('备用解析失败', 'Backup resolution failed'),
        isNetwork: true,
      );
    }
    Object? lastError;
    final tries = ips.length > 3 ? 3 : ips.length;
    for (var i = 0; i < tries; i++) {
      final client = _dohClient(ips, startIndex: i);
      owner?.add(client);
      try {
        return await _apiOnce(
          token,
          method,
          path,
          client: client,
          timeout: const Duration(seconds: 8),
        );
      } catch (e) {
        lastError = e;
      } finally {
        owner?.remove(client);
        client.close(force: true);
      }
    }
    throw lastError ??
        GithubAuthException(
          tr('备用解析直连失败', 'Backup-resolution direct failed'),
          isNetwork: true,
        );
  }

  /// 带 Token 请求：GET 两种直连并行竞速（都是直连
  /// GitHub），总时限 12 秒；写操作串行防重复提交。
  /// 直连都网络失败且全部加速档时走胜出/探活线路，
  /// 线路失败清记忆。拿到 HTTP 应答即以它为准（含 401）。
  Future<({int status, String text, HttpHeaders headers})> _apiRequest(
    String token,
    String method,
    String path, {
    // PAT 校验专用直连通道：只试系统解析+DoH 两种直连，
    // 绝不进 _pickAuthApiRoute、不把 PAT 发给加速线路。
    bool directOnly = false,
  }) async {
    if (method == 'GET') {
      final completer =
          Completer<({int status, String text, HttpHeaders headers})>();
      var pending = 2;
      var settled = false;
      // 本轮竞速自有客户端：胜出/超时即关输家真取消
      // （审计 P1），不让落败直连继续带 Token 挂在后台。
      final raceClients = <HttpClient>{};
      void closeLosers() {
        for (final c in raceClients.toList()) {
          c.close(force: true);
        }
        raceClients.clear();
      }

      for (final mode in const ['normal', 'doh']) {
        _apiDirect(token, method, path, mode, owner: raceClients)
            .then((r) {
              if (settled) return;
              settled = true;
              _lastDirectMode = mode;
              closeLosers();
              if (!completer.isCompleted) completer.complete(r);
            })
            .catchError((Object e) {
              if (settled) return;
              if (--pending == 0) {
                settled = true;
                completer.completeError(e);
              }
            });
      }
      try {
        return await completer.future.timeout(
          const Duration(seconds: 12),
          onTimeout: () {
            settled = true;
            closeLosers();
            throw GithubAuthException(
              tr('网络连接超时', 'Network connection timed out'),
              isNetwork: true,
            );
          },
        );
      } catch (_) {
        closeLosers();
        // 落到线路兜底。
      }
    } else {
      final modes = _lastDirectMode == 'doh'
          ? const ['doh', 'normal']
          : const ['normal', 'doh'];
      for (final mode in modes) {
        try {
          final r = await _apiDirect(token, method, path, mode);
          _lastDirectMode = mode;
          return r;
        } catch (_) {}
      }
    }
    if (directOnly) {
      throw GithubAuthException(
        tr(
          '直连 GitHub 失败（令牌校验不走加速线路），请检查网络后重试',
          'Direct connection to GitHub failed (PAT validation never uses acceleration routes); check the network and retry',
        ),
        isNetwork: true,
      );
    }
    final route = await _pickAuthApiRoute();
    if (route != null) {
      try {
        return await _apiOnce(
          token,
          method,
          path,
          route: route,
          timeout: const Duration(seconds: 8),
        );
      } catch (_) {
        // 线路已死：清记忆，下次重探/直连优先。
        if (_authRouteUsed?.id == route.id) _authRouteUsed = null;
        _authApiRoute = null;
        _authApiProbed = false;
      }
    }
    throw GithubAuthException(
      tr(
        '网络连接失败，请检查网络后重试',
        'Network connection failed, please check the network and try again',
      ),
      isNetwork: true,
    );
  }

  Future<dynamic> _api(
    String token,
    String method,
    String path, {
    bool allow404 = false,
    bool directOnly = false,
  }) async {
    if (token.isEmpty) {
      throw GithubAuthException(tr('未登录', 'Not signed in'), statusCode: 401);
    }
    var r = await _apiRequest(token, method, path, directOnly: directOnly);
    if (r.status == 401 && !directOnly) {
      // 线路回 401 可能是代理剥头/误报：直连复核一次，
      // 只有直连也 401 才抛 401 给上层留痕（上层保留
      // 账号/凭据不删不切号）；直连不通抛网络错保留登录。
      r = await _apiRequest(token, method, path, directOnly: true);
    }
    if (r.status == 401) {
      throw GithubAuthException(
        tr('登录已失效，请重新登录', 'Login has expired, please log in again'),
        statusCode: 401,
      );
    }
    if (r.status == 404 && allow404) return null;
    if (r.status < 200 || r.status > 299) {
      throw GithubAuthException(
        _errorHint(r.status, r.headers),
        statusCode: r.status,
      );
    }
    if (r.text.isEmpty) return null;
    try {
      return jsonDecode(r.text);
    } catch (_) {
      throw GithubAuthException(
        tr('GitHub 返回数据格式异常', 'GitHub returns data format exception'),
      );
    }
  }

  String _errorHint(int code, HttpHeaders headers) {
    // 429 与带限流头的 403 同口径：剩余次数+恢复时刻明示
    // （小改进 6）；权限型 403 不说限流（小改进 104）。
    if (code == 429 || code == 403) {
      final remaining = headers.value('x-ratelimit-remaining');
      final retryAfter = headers.value('retry-after');
      if (code == 429 || remaining == '0' || retryAfter != null) {
        final resetSeconds = int.tryParse(
          headers.value('x-ratelimit-reset') ?? '',
        );
        final retrySeconds = int.tryParse(retryAfter ?? '');
        final resetAt = resetSeconds != null
            ? DateTime.fromMillisecondsSinceEpoch(resetSeconds * 1000)
            : retrySeconds != null
            ? DateTime.now().add(Duration(seconds: retrySeconds))
            : null;
        final left = int.tryParse(remaining ?? '');
        final leftHint = (left != null && left > 0)
            ? tr('，剩余 $left 次', ', $left requests left')
            : '';
        final recovery = rateLimitRecoveryHint(resetAt);
        return tr(
          'GitHub 请求被限流（HTTP $code）$leftHint$recovery，稍后再试',
          'GitHub requests are rate-limited (HTTP $code)$leftHint$recovery; try again later',
        );
      }
      return tr(
        'GitHub 拒绝了请求（HTTP 403），可能是权限不足（私有仓库不在授权范围）',
        'GitHub rejected the request (HTTP 403), possibly due to insufficient permissions (private repositories are not within the authorization scope)',
      );
    }
    return tr('GitHub 请求失败（HTTP $code）', 'GitHub request failed (HTTP $code)');
  }

  /// owner/repo 分段编码拼路径，拒绝畸形 fullName 防路径注入。
  String _starPath(String fullName) {
    final parts = fullName.split('/');
    if (parts.length != 2 || parts.any((p) => p.trim().isEmpty)) {
      throw GithubAuthException(
        tr(
          '仓库名格式不对：$fullName',
          'The repository name format is incorrect: $fullName',
        ),
      );
    }
    return '/user/starred/${Uri.encodeComponent(parts[0].trim())}'
        '/${Uri.encodeComponent(parts[1].trim())}';
  }

  /// 测试注入：替代 /user 网络回读（验 401 账号状态
  /// 路径），生产恒为 null。
  @visibleForTesting
  Future<GithubUser> Function(String token)? debugFetchUserOverride;

  /// 网站公开资料页匿名取数（不带令牌/Cookie，直连官方）。
  Future<String> _fetchPublicProfileHtml(String login) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(
        Uri.parse('https://github.com/${Uri.encodeComponent(login)}'),
      );
      req.headers.set(HttpHeaders.userAgentHeader, 'GitApps');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        throw GithubAuthException('web profile ${resp.statusCode}');
      }
      return await resp.transform(utf8.decoder).join();
    } finally {
      client.close(force: true);
    }
  }

  Future<GithubUser> fetchUser(String token, {bool directOnly = false}) async {
    final override = debugFetchUserOverride;
    if (override != null) return override(token);
    if (token.isEmpty) {
      throw GithubAuthException(tr('未登录', 'Not signed in'), statusCode: 401);
    }
    // 登录数据网站优先：授权在 github.com 官方页完成，
    // 资料先从网站公开页取；API /user 只作令牌有效性
    // 校验与补缺（凭据安全定版：令牌只直连官方，
    // 网站取数匿名不带令牌/Cookie）。
    final raw = await _api(token, 'GET', '/user', directOnly: directOnly);
    final j = safeMap(raw);
    if (j == null || safeStr(j['login']).isEmpty) {
      throw GithubAuthException(
        tr('登录状态异常，请重新登录', 'Login status is abnormal, please log in again'),
        statusCode: 401,
      );
    }
    final apiUser = GithubUser.fromJson(j);
    try {
      final html = await _fetchPublicProfileHtml(apiUser.login)
          .timeout(const Duration(seconds: 8));
      if (parseWebLoginStatus(html).isNotEmpty &&
          parseWebLoginStatus(html).toLowerCase() !=
              apiUser.login.toLowerCase()) {
        return apiUser;
      }
      String meta(String property) =>
          RegExp('<meta[^>]+property="$property"[^>]+content="([^"]*)"')
              .firstMatch(html)
              ?.group(1)
              ?.replaceAll('&amp;', '&') ??
          '';
      final webName = meta('og:title').split('(').first.trim();
      final webBio = meta('og:description');
      final webAvatar = meta('og:image');
      return GithubUser(
        login: apiUser.login,
        name: webName.isNotEmpty ? webName : apiUser.name,
        avatarUrl: normalizeGithubAvatarUrl(
          apiUser.avatarUrl.isNotEmpty ? apiUser.avatarUrl : webAvatar,
          apiUser.login,
        ),
        htmlUrl: apiUser.htmlUrl,
        bio: webBio.isNotEmpty ? webBio : apiUser.bio,
        company: apiUser.company,
        location: apiUser.location,
        blog: apiUser.blog,
        email: apiUser.email,
        twitterUsername: apiUser.twitterUsername,
        followers: apiUser.followers,
        following: apiUser.following,
        publicRepos: apiUser.publicRepos,
        publicGists: apiUser.publicGists,
        createdAt: apiUser.createdAt,
        updatedAt: apiUser.updatedAt,
      );
    } catch (_) {
      return apiUser;
    }
  }

  /// 我的全部星标（分页拉完为止，大小写去重）。旧上限 10 页/
  /// 1000 条会静默截断：超过 1000 星标的用户同步时第 1001 条起
  /// 被误判为「已取消星标」并从收藏镜像删除。故拉到不足一页
  /// 为止；安全上限 100 页（10000 条），触顶明确报错而不是
  /// 返回截断结果让调用方误删。
  /// 测试注入：替代星标分页拉取（验分账号来源/401 路径），
  /// 生产恒为 null。
  @visibleForTesting
  Future<List<Repo>> Function(String token)? debugFetchStarredOverride;

  Future<List<Repo>> fetchStarred(
    String token, {
    bool directOnly = false,
  }) async {
    final override = debugFetchStarredOverride;
    if (override != null) return override(token);
    final repos = <Repo>[];
    final seen = <String>{};
    for (var page = 1; ; page++) {
      // 恰 10000 条时第 100 页满页，须多探一页确认
      // 后面为空才算拉完；旧上限在第 101 页直接报错，
      // 恰 10000 星标用户永远同步不了。
      if (page > 101) {
        throw GithubAuthException(
          tr(
            '星标数量过多（超过 10000 条），同步已中止，本地收藏未改动',
            'Too many stars (over 10000); sync aborted, local favorites unchanged',
          ),
        );
      }
      final raw = await _api(
        token,
        'GET',
        '/user/starred?per_page=100&page=$page',
        directOnly: directOnly,
      );
      if (raw is! List) {
        throw GithubAuthException(
          tr('GitHub 星标数据格式异常', 'GitHub star data format is abnormal'),
        );
      }
      for (final e in raw) {
        final map = safeMap(e);
        if (map == null) continue;
        final repo = _parseRepo(map);
        if (repo.fullName.contains('/') &&
            seen.add(repo.fullName.toLowerCase())) {
          repos.add(repo);
        }
      }
      if (page > 100 && raw.isNotEmpty) {
        throw GithubAuthException(
          tr(
            '星标数量过多（超过 10000 条），同步已中止，本地收藏未改动',
            'Too many stars (over 10000); sync aborted, local favorites unchanged',
          ),
        );
      }
      if (raw.length < 100) break;
    }
    return repos;
  }

  /// 加星标（204 成功）。收藏=星标的真通道。
  Future<void> star(String token, String fullName) =>
      _api(token, 'PUT', _starPath(fullName));

  /// 取消星标（204 成功）。本就未星标时 GitHub 返回 404，
  /// 按幂等成功处理：本地独有收藏（从未星标）也能取消，
  /// 不因 404 回滚成删不掉。
  Future<void> unstar(String token, String fullName) =>
      _api(token, 'DELETE', _starPath(fullName), allow404: true);

  /// 回读真实星标状态：204 已星标，404 未星标。
  Future<bool> isStarred(String token, String fullName) async {
    if (token.isEmpty) {
      throw GithubAuthException(tr('未登录', 'Not signed in'), statusCode: 401);
    }
    final r = await _apiRequest(token, 'GET', _starPath(fullName));
    if (r.status == 204) return true;
    if (r.status == 404) return false;
    if (r.status == 401) {
      throw GithubAuthException(
        tr('登录已失效，请重新登录', 'Login has expired, please log in again'),
        statusCode: 401,
      );
    }
    throw GithubAuthException(
      _errorHint(r.status, r.headers),
      statusCode: r.status,
    );
  }

  Repo _parseRepo(Map<String, dynamic> o) {
    final owner = safeMap(o['owner']);
    return Repo(
      id: safeInt(o['id']),
      name: safeStr(o['name']),
      fullName: safeStr(o['full_name']),
      ownerLogin: safeStr(owner?['login']),
      ownerAvatar: safeStr(owner?['avatar_url']),
      description: safeStr(o['description']),
      htmlUrl: safeStr(o['html_url']),
      stars: safeInt(o['stargazers_count']),
      forks: safeInt(o['forks_count']),
      language: safeStr(o['language']),
      topics: safeStrList(o['topics']),
      defaultBranch: safeStr(o['default_branch']),
      createdAt: safeStr(o['created_at']),
      updatedAt: safeStr(o['updated_at']),
      pushedAt: safeStr(o['pushed_at']),
      openIssues: safeInt(o['open_issues_count']),
      homepage: safeStr(o['homepage']),
      installerUnknown: true,
      isFork: o['fork'] is bool ? safeBool(o['fork']) : null,
    );
  }
}
