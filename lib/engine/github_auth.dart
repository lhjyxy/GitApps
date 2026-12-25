// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（OAuth Device Flow）与星标 API。
///
/// 安全口径（定版）：Token 只存本机安全存储（iOS Keychain，
/// 见 platform secureStore），绝不转发给 api.github-store.org。
/// 安全档/加速关：登录与 Token 只直连 github.com/api.github.com；
/// 全部加速档（用户风险确认后）：可走加速线路，逐条尝试、
/// 失败回退直连，Token 只发给探活通过的那一条线路。
/// 最小 scope：public_repo（公开仓库星标所需，不申请 repo 全权限；
/// 私有仓库星标不在此权限内，UI 文案须如实说明）。
library;

import 'l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'accelerator.dart';
import 'models.dart';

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
    avatarUrl: safeStr(j['avatar_url']),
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
    required this.expiresIn,
    required this.interval,
    this.generation = 0,
  });
  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;

  /// 申请登录码时的登录代次：申请途中被取消（关 sheet/退出登录）
  /// 后代次已变，pollToken 据此立即中止，不把已取消的登录续上。
  final int generation;
}

/// 解析 DoH JSON 应答里的 A 记录（纯逻辑可单测）。
/// 只收合法 IPv4，CNAME 等其它类型忽略。
List<String> parseDohAnswers(Object? decoded) {
  final map = safeMap(decoded);
  final answer = map?['Answer'];
  if (answer is! List) return const [];
  final out = <String>[];
  final ipv4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
  for (final e in answer) {
    final m = safeMap(e);
    if (m == null || safeInt(m['type']) != 1) continue;
    final data = safeStr(m['data']).trim();
    if (ipv4.hasMatch(data) &&
        data.split('.').every((o) => (int.tryParse(o) ?? 999) <= 255) &&
        !out.contains(data)) {
      out.add(data);
    }
  }
  return out;
}

class GithubAuth {
  GithubAuth._();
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
              '当前为全部加速档：申请登录码直接走加速器线路竞速，轮询与 Token 走胜出的那一条线路，线路运营方理论上可见；加速全失败才直连兜底。',
              'Full acceleration is on: sign-in codes go straight through accelerator routes, polling and token use the winning route whose operator could see them; direct access is only a fallback.',
            )
          : tr(
              'Token 只存本机加密存储，只直连 GitHub，不转发任何服务器。',
              'Token is only stored in local encrypted storage and is only directly connected to GitHub without forwarding to any server.',
            ));

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'GitApps (iOS)';

  bool _polling = false;
  int _pollGeneration = 0;

  /// 取消代次：只被 [cancelPolling] 递增。会话申请时记录它，
  /// 申请途中被取消的会话作废；新轮询取代旧轮询只递增
  /// _pollGeneration，不误杀已申请好的新会话。
  int _cancelGeneration = 0;

  /// 取消正在进行的登录轮询（页面退出/点取消时 UI 调此方法，
  /// 或继续用 pollToken 的 cancelled 回调，二者任一生效）。
  void cancelPolling() {
    _pollGeneration++;
    _cancelGeneration++;
  }

  bool get isPolling => _polling;

  /// 全部加速档下成功走通的登录线路（轮询复用同一条，
  /// 不把 device_code 逐条撒给多家线路）。
  AccelRoute? _authRouteUsed;
  AccelRoute? _authApiRoute;
  bool _authApiProbed = false;

  /// 上次走通的直连方式：normal=系统解析，doh=备用解析 IP 直连。
  /// 登录码申请与轮询/带 Token 请求共用，避免每步先等坏的那条。
  String _lastDirectMode = 'normal';

  /// DoH 解析缓存（host → IP 列表 + 过期时间）。
  final Map<String, ({List<String> ips, DateTime until})> _dohCache = {};

  /// 备用解析（DoH）：系统 DNS 被污染/解析到不可达地址时，
  /// 向国内 DoH 服务问 github.com / api.github.com 的真实 A 记录，
  /// 再按 IP 直连、TLS 仍按域名做 SNI 与证书校验——还是直连
  /// GitHub 本身，Token 不经任何第三方线路。2026-12-25 实测：
  /// 内置下载代理对 POST /login/device/code 只会重定向到首页
  /// 或挂住，整站镜像登录页 403/404，都做不了 Device Flow；
  /// 直连又是唯一通道，系统解析不通就只能靠备用解析救。
  Future<List<String>> _resolveDoh(String host) async {
    final cached = _dohCache[host];
    if (cached != null && DateTime.now().isBefore(cached.until)) {
      return cached.ips;
    }
    final endpoints = [
      'https://dns.alidns.com/resolve?name=$host&type=A',
      'https://doh.pub/dns-query?name=$host&type=A',
      'https://dns.google/resolve?name=$host&type=A',
      'https://cloudflare-dns.com/dns-query?name=$host&type=A',
    ];
    final completer = Completer<List<String>>();
    var pending = endpoints.length;
    for (final url in endpoints) {
      () async {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 4);
        client.findProxy = (_) => 'DIRECT';
        try {
          final req = await client
              .getUrl(Uri.parse(url))
              .timeout(const Duration(seconds: 4));
          req.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
          final resp = await req.close().timeout(const Duration(seconds: 4));
          final text = await resp
              .transform(utf8.decoder)
              .join()
              .timeout(const Duration(seconds: 4));
          final ips = parseDohAnswers(jsonDecode(text));
          if (ips.isNotEmpty && !completer.isCompleted) {
            completer.complete(ips);
            return;
          }
        } catch (_) {}
        client.close(force: true);
        if (!completer.isCompleted && --pending == 0) {
          completer.complete(const []);
        }
      }();
    }
    final ips = await completer.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () => const <String>[],
    );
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
  HttpClient _dohClient(List<String> ips) {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..userAgent = 'GitApps (iOS)';
    client.findProxy = (_) => 'DIRECT';
    var idx = 0;
    client.connectionFactory = (uri, proxyHost, proxyPort) async {
      final ip = ips[idx++ % ips.length];
      final task = await Socket.startConnect(
        ip,
        uri.port == 0 ? 443 : uri.port,
      );
      final secure = task.socket.then(
        (socket) => SecureSocket.secure(socket, host: uri.host),
      );
      return ConnectionTask.fromSocket(secure, () => task.cancel());
    };
    return client;
  }

  /// 备用解析直连 POST：先 DoH 解析目标域名，再 IP 直连。
  Future<Map<String, dynamic>> _postFormDoh(
    String url,
    Map<String, String> form, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final host = Uri.parse(url).host;
    final ips = await _resolveDoh(host);
    if (ips.isEmpty) {
      throw GithubAuthException(
        tr('备用解析失败', 'Backup resolution failed'),
        isNetwork: true,
      );
    }
    final client = _dohClient(ips);
    try {
      return await _postFormOnce(url, form, timeout: timeout, client: client);
    } finally {
      client.close(force: true);
    }
  }

  /// 申请登录码（raceSafe=true）：全部加速档直接走加速器
  /// 线路并行竞速，谁先真通谁赢，全失败才直连兜底；
  /// 安全档/加速关只直连+备用解析直连。
  /// 轮询换 Token（raceSafe=false）带 device_code，不竞速、
  /// 不撒给多家线路：只走申请时胜出的通道，失败再试另一种
  /// 直连方式（同为直连 GitHub，不经第三方）。
  Future<Map<String, dynamic>> _postForm(
    String url,
    Map<String, String> form, {
    bool raceSafe = false,
  }) async {
    bool valid(Map<String, dynamic> j) =>
        safeStr(j['device_code']).isNotEmpty ||
        safeStr(j['access_token']).isNotEmpty ||
        safeStr(j['error']).isNotEmpty;
    if (!raceSafe) {
      final attempts = <(String, Future<Map<String, dynamic>> Function())>[];
      final route = _authRouteUsed;
      if (route != null) {
        attempts.add((
          'route',
          () => _postFormOnce(
            route.apply(url),
            form,
            serviceKey: route.serviceKey,
            timeout: const Duration(seconds: 10),
          ),
        ));
      }
      final directModes = _lastDirectMode == 'doh'
          ? const ['doh', 'normal']
          : const ['normal', 'doh'];
      for (final mode in directModes) {
        attempts.add((
          mode,
          () => mode == 'doh'
              ? _postFormDoh(url, form, timeout: const Duration(seconds: 10))
              : _postFormOnce(url, form, timeout: const Duration(seconds: 10)),
        ));
      }
      Object? lastError;
      for (final (mode, run) in attempts) {
        try {
          final j = await run();
          if (valid(j)) {
            if (mode != 'route') _lastDirectMode = mode;
            return j;
          }
          lastError = GithubAuthException(
            tr('GitHub 返回异常', 'GitHub returns exception'),
            isNetwork: true,
          );
        } catch (e) {
          lastError = e;
          if (mode == 'route') _authRouteUsed = null;
        }
      }
      throw lastError ??
          GithubAuthException(
            tr(
              '网络连接失败，请检查网络后重试',
              'Network connection failed, please try again',
            ),
            isNetwork: true,
          );
    }
    // 申请登录码（lhj 定版：干脆直接走加速器路线）：
    // 全部加速档先让加速线路并行竞速（表单只有公开 client_id），
    // 谁先真返回登录码谁赢，轮询复用胜出线路；加速全失败/
    // 超时才直连+备用解析直连兜底。安全档/加速关只直连。
    Future<Map<String, dynamic>> race(
      List<(String, Future<Map<String, dynamic>>, void Function())> attempts,
      Duration overall,
      List<String> failed,
    ) {
      final completer = Completer<Map<String, dynamic>>();
      var pending = attempts.length;
      if (pending == 0) {
        return Future.error(_loginNetworkError(failed));
      }
      for (final (label, f, onWin) in attempts) {
        f
            .then((j) {
              if (completer.isCompleted) return;
              if (valid(j)) {
                onWin();
                completer.complete(j);
              } else {
                failed.add(label);
                if (--pending == 0) {
                  completer.completeError(_loginNetworkError(failed));
                }
              }
            })
            .catchError((Object e) {
              failed.add(label);
              if (!completer.isCompleted && --pending == 0) {
                completer.completeError(_loginNetworkError(failed));
              }
            });
      }
      return completer.future.timeout(
        overall,
        onTimeout: () => throw _loginNetworkError(failed),
      );
    }

    final failed = <String>[];
    final routes = Accelerator.instance.authAttemptRoutes();
    if (routes.isNotEmpty) {
      try {
        return await race(
          [
            for (final route in routes)
              (
                route.name,
                _postFormOnce(
                  route.apply(url),
                  form,
                  serviceKey: route.serviceKey,
                  timeout: const Duration(seconds: 8),
                ),
                () => _authRouteUsed = route,
              ),
          ],
          const Duration(seconds: 10),
          failed,
        );
      } catch (_) {
        // 加速线路全失败：落到直连兜底，不直接报死。
        _authRouteUsed = null;
      }
    }
    return race(
      [
        (
          tr('直连', 'direct'),
          _postFormOnce(url, form, timeout: const Duration(seconds: 12)),
          () {
            _authRouteUsed = null;
            _lastDirectMode = 'normal';
          },
        ),
        (
          tr('备用解析直连', 'backup-resolution direct'),
          _postFormDoh(url, form, timeout: const Duration(seconds: 12)),
          () {
            _authRouteUsed = null;
            _lastDirectMode = 'doh';
          },
        ),
      ],
      const Duration(seconds: 14),
      failed,
    );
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
    Duration timeout = const Duration(seconds: 25),
    HttpClient? client,
  }) async {
    try {
      // postUrl 本身（DNS/建连）也要计时：旧逻辑只给 close()
      // 计时，建连挂住时请求像一直发不出去。
      final request = await (client ?? _client)
          .postUrl(Uri.parse(url))
          .timeout(timeout);
      // 登录 POST 不跟随重定向：下载代理会把 /login/* 301 到
      // 首页，跟过去只会拿到 HTML 假装在等；重定向即判该通道失败。
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (serviceKey.isNotEmpty) {
        request.headers.set('X-Accel-Key', serviceKey);
      }
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      // 写明 Content-Length，不用 chunked：部分中间线路对
      // chunked POST 会挂住不回。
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
      final response = await request.close().timeout(timeout);
      if (response.statusCode >= 300 && response.statusCode < 400) {
        await response.drain<void>().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        throw GithubAuthException(
          tr(
            '通道返回重定向（HTTP ${response.statusCode}）',
            'Channel returned a redirect (HTTP ${response.statusCode})',
          ),
          statusCode: response.statusCode,
          isNetwork: true,
        );
      }
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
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
    }
  }

  /// 第一步：申请 device_code + user_code。
  Future<DeviceFlowSession> startDeviceFlow() async {
    final generation = _cancelGeneration;
    final j = await _postForm('https://github.com/login/device/code', {
      'client_id': clientId,
      'scope': scope,
    }, raceSafe: true);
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
      expiresIn:
          (safeInt(j['expires_in']) == 0 ? 900 : safeInt(j['expires_in']))
              .clamp(60, 3600),
      interval: (safeInt(j['interval']) == 0 ? 5 : safeInt(j['interval']))
          .clamp(1, 60),
      generation: generation,
    );
  }

  /// verification_uri 只认 https://github.com，仿冒/异常一律回退官方地址。
  String _safeVerificationUri(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri != null &&
        uri.scheme == 'https' &&
        uri.host.toLowerCase() == 'github.com') {
      return raw;
    }
    return 'https://github.com/login/device';
  }

  /// 第二步：按 interval 轮询换 Token，直到授权/拒绝/过期。
  /// [cancelled] 返回 true 或调用 [cancelPolling] 时中止；
  /// 新一轮登录直接取代旧轮询（递增代次，旧轮询自行中止），
  /// 不因旧轮询尚未退出而报「已有登录正在进行」卡死重登；
  /// 网络异常不终止轮询，退避重试直到登录码过期。
  Future<String> pollToken(
    DeviceFlowSession session, {
    required bool Function() cancelled,
  }) async {
    // 申请登录码途中已被取消：不续上这轮登录。
    if (session.generation != _cancelGeneration) {
      throw GithubAuthException(tr('已取消登录', 'Login canceled'));
    }
    final generation = ++_pollGeneration;
    _polling = true;
    bool isCancelled() => cancelled() || generation != _pollGeneration;
    try {
      var interval = session.interval.clamp(1, 60);
      final deadline = DateTime.now().add(Duration(seconds: session.expiresIn));
      var networkFailures = 0;
      while (DateTime.now().isBefore(deadline)) {
        // 分片等待，取消即时生效，不等满 interval。
        final waitUntil = DateTime.now().add(Duration(seconds: interval));
        while (DateTime.now().isBefore(waitUntil)) {
          if (isCancelled())
            throw GithubAuthException(tr('已取消登录', 'Login canceled'));
          final remain = waitUntil.difference(DateTime.now());
          await Future<void>.delayed(
            remain < const Duration(milliseconds: 250)
                ? remain
                : const Duration(milliseconds: 250),
          );
        }
        if (isCancelled())
          throw GithubAuthException(tr('已取消登录', 'Login canceled'));
        Map<String, dynamic> j;
        try {
          j = await _postForm('https://github.com/login/oauth/access_token', {
            'client_id': clientId,
            'device_code': session.deviceCode,
            'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
          });
          networkFailures = 0;
        } on GithubAuthException catch (e) {
          if (!e.isNetwork) rethrow;
          // 断网/超时：不终止登录，退避后继续轮询直到过期。
          networkFailures++;
          interval = (interval + 5).clamp(1, 60);
          if (networkFailures > 20) {
            throw GithubAuthException(
              tr(
                '网络连接失败次数过多，请检查网络后重新登录',
                'The network connection has failed too many times. Please check the network and log in again.',
              ),
            );
          }
          continue;
        }
        if (isCancelled())
          throw GithubAuthException(tr('已取消登录', 'Login canceled'));
        final token = safeStr(j['access_token']);
        if (token.isNotEmpty) return token;
        // 空 token 不算登录成功，继续按 error 状态处理。
        switch (safeStr(j['error'])) {
          case 'authorization_pending':
            break;
          case 'slow_down':
            interval = (interval + 5).clamp(1, 60);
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

  /// 全部加速档选一条真通的 API 线路：先无 Token 探活
  /// （GET /zen），只把 Token 发给探活通过的那一条；
  /// 安全档/加速关返回 null（直连）。结果会话内缓存。
  Future<AccelRoute?> _pickAuthApiRoute() async {
    if (!Accelerator.instance.fullMode) return null;
    if (_authApiProbed) return _authApiRoute;
    _authApiProbed = true;
    // 无 Token 探活可并行竞速（旧串行逐条 8 秒，授权完取
    // 资料还要等半天）；Token 仍只发给胜出的那一条。
    final routes = Accelerator.instance.authAttemptRoutes().take(3).toList();
    if (_authRouteUsed != null &&
        !routes.any((r) => r.id == _authRouteUsed!.id)) {
      routes.insert(0, _authRouteUsed!);
    }
    final completer = Completer<AccelRoute?>();
    var pending = routes.length;
    if (pending == 0) return null;
    for (final route in routes) {
      () async {
        try {
          final req = await _client
              .getUrl(Uri.parse(route.apply('https://api.github.com/zen')))
              .timeout(const Duration(seconds: 5));
          if (route.serviceKey.isNotEmpty) {
            req.headers.set('X-Accel-Key', route.serviceKey);
          }
          final resp = await req.close().timeout(const Duration(seconds: 5));
          await resp.drain<void>().timeout(const Duration(seconds: 3));
          if (resp.statusCode >= 200 && resp.statusCode < 300) {
            if (!completer.isCompleted) completer.complete(route);
            return;
          }
        } catch (_) {}
        if (!completer.isCompleted && --pending == 0) {
          completer.complete(null);
        }
      }();
    }
    _authApiRoute = await completer.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () => null,
    );
    return _authApiRoute;
  }

  Future<({int status, String text, HttpHeaders headers})> _apiOnce(
    String token,
    String method,
    String path, {
    AccelRoute? route,
    HttpClient? client,
  }) async {
    final url = route == null
        ? 'https://api.github.com$path'
        : route.apply('https://api.github.com$path');
    final request = await (client ?? _client)
        .openUrl(method, Uri.parse(url))
        .timeout(const Duration(seconds: 10));
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github+json',
    );
    // Token 只发 api.github.com 本身（直连/备用解析直连），
    // 或全部加速档探活通过的那一条所选线路（用户已风险确认）。
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.set('X-GitHub-Api-Version', '2022-11-28');
    if (route != null && route.serviceKey.isNotEmpty) {
      request.headers.set('X-Accel-Key', route.serviceKey);
    }
    final response = await request.close().timeout(const Duration(seconds: 15));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 15));
    return (status: response.statusCode, text: text, headers: response.headers);
  }

  /// 带 Token 请求：优先直连（按上次走通的方式排直连/备用
  /// 解析直连），两种直连都网络失败且全部加速档时，才走
  /// 探活通过的那一条线路，不把 Token 逐条撒给多家线路。
  /// 直连只要拿到 HTTP 应答就以它为准（含 401 真失效）。
  Future<({int status, String text, HttpHeaders headers})> _apiRequest(
    String token,
    String method,
    String path,
  ) async {
    final modes = _lastDirectMode == 'doh'
        ? const ['doh', 'normal']
        : const ['normal', 'doh'];
    for (final mode in modes) {
      HttpClient? dohClient;
      try {
        if (mode == 'doh') {
          final ips = await _resolveDoh('api.github.com');
          if (ips.isEmpty) continue;
          dohClient = _dohClient(ips);
        }
        final r = await _apiOnce(token, method, path, client: dohClient);
        _lastDirectMode = mode;
        return r;
      } catch (_) {
        // 网络层失败：试下一种直连方式。
      } finally {
        dohClient?.close(force: true);
      }
    }
    final route = await _pickAuthApiRoute();
    if (route != null) {
      try {
        return await _apiOnce(token, method, path, route: route);
      } catch (_) {}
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
  }) async {
    if (token.isEmpty) {
      throw GithubAuthException(tr('未登录', 'Not signed in'), statusCode: 401);
    }
    final r = await _apiRequest(token, method, path);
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
    if (code == 429)
      return tr(
        'GitHub 请求过于频繁被限流（HTTP 429），稍后再试',
        'GitHub requests are throttled too frequently (HTTP 429), try again later',
      );
    if (code == 403) {
      final remaining = headers.value('x-ratelimit-remaining');
      final retryAfter = headers.value('retry-after');
      if (remaining == '0' || retryAfter != null) {
        final reset = headers.value('x-ratelimit-reset');
        final resetSeconds = int.tryParse(reset ?? '');
        if (resetSeconds != null) {
          final at = DateTime.fromMillisecondsSinceEpoch(resetSeconds * 1000);
          final hh = at.hour.toString().padLeft(2, '0');
          final mm = at.minute.toString().padLeft(2, '0');
          return tr(
            'GitHub 请求被限流，预计 $hh:$mm 后恢复',
            'GitHub requests are limited and are expected to be restored after $hh:$mm',
          );
        }
        return tr(
          'GitHub 请求被限流（HTTP 403），稍后再试',
          'GitHub request is throttled (HTTP 403), try again later',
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

  Future<GithubUser> fetchUser(String token) async {
    if (token.isEmpty) {
      throw GithubAuthException(tr('未登录', 'Not signed in'), statusCode: 401);
    }
    final raw = await _api(token, 'GET', '/user');
    final j = safeMap(raw);
    if (j == null || safeStr(j['login']).isEmpty) {
      throw GithubAuthException(
        tr('登录状态异常，请重新登录', 'Login status is abnormal, please log in again'),
        statusCode: 401,
      );
    }
    return GithubUser.fromJson(j);
  }

  /// 我的全部星标（分页拉完为止，大小写去重）。旧上限 10 页/
  /// 1000 条会静默截断：超过 1000 星标的用户同步时第 1001 条起
  /// 被误判为「已取消星标」并从收藏镜像删除。故拉到不足一页
  /// 为止；安全上限 100 页（10000 条），触顶明确报错而不是
  /// 返回截断结果让调用方误删。
  Future<List<Repo>> fetchStarred(String token) async {
    final repos = <Repo>[];
    final seen = <String>{};
    for (var page = 1; ; page++) {
      if (page > 100) {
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
