// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（OAuth Device Flow）与星标 API。
///
/// 安全口径（定版）：Token 只存本机安全存储（Android Keystore 加密，
/// 见 platform secureStore），只直连 github.com / api.github.com，
/// 绝不转发给 api.github-store.org 或任何第三方后端。
/// 最小 scope：public_repo（公开仓库星标所需，不申请 repo 全权限；
/// 私有仓库星标不在此权限内，UI 文案须如实说明）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  });
  final String login;
  final String name;
  final String avatarUrl;
  final String htmlUrl;
}

/// Device Flow 一次授权会话：用户在浏览器输入 userCode 完成授权。
class DeviceFlowSession {
  const DeviceFlowSession({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.expiresIn,
    required this.interval,
  });
  final String deviceCode;
  final String userCode;
  final String verificationUri;
  final int expiresIn;
  final int interval;
}

class GithubAuth {
  GithubAuth._();
  static final GithubAuth instance = GithubAuth._();

  /// OAuth App「GitApps」Client ID（Device Flow 已启用，公开标识非密钥）。
  static const clientId = 'Ov23liX9XJlb6NNB208S';

  /// 最小 scope：公开仓库星标。私有仓库星标需 repo 全权限，不申请。
  static const scope = 'public_repo';

  /// 给 UI 的 scope 如实文案（不夸大权限范围）。
  static const scopeDescription =
      '仅申请公开仓库星标权限（public_repo），不申请私有仓库与账号管理权限；'
      'Token 只存本机加密存储，只直连 GitHub，不转发任何服务器。';

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'GitApps (Android)';

  bool _polling = false;
  int _pollGeneration = 0;

  /// 取消正在进行的登录轮询（页面退出/点取消时 UI 调此方法，
  /// 或继续用 pollToken 的 cancelled 回调，二者任一生效）。
  void cancelPolling() {
    _pollGeneration++;
  }

  bool get isPolling => _polling;

  Future<Map<String, dynamic>> _postForm(
    String url,
    Map<String, String> form,
  ) async {
    try {
      final request = await _client.postUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      request.headers.contentType = ContentType(
        'application',
        'x-www-form-urlencoded',
      );
      request.write(
        form.entries
            .map(
              (e) =>
                  '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
            )
            .join('&'),
      );
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 25));
      Object? decoded;
      try {
        decoded = jsonDecode(text);
      } catch (_) {
        throw GithubAuthException(
          'GitHub 返回异常（HTTP ${response.statusCode}）',
          statusCode: response.statusCode,
        );
      }
      final map = safeMap(decoded);
      if (map == null) {
        throw GithubAuthException(
          'GitHub 返回异常（HTTP ${response.statusCode}）',
          statusCode: response.statusCode,
        );
      }
      return map;
    } on GithubAuthException {
      rethrow;
    } catch (e) {
      throw GithubAuthException('网络连接失败，请检查网络后重试', isNetwork: true);
    }
  }

  /// 第一步：申请 device_code + user_code。
  Future<DeviceFlowSession> startDeviceFlow() async {
    final j = await _postForm('https://github.com/login/device/code', {
      'client_id': clientId,
      'scope': scope,
    });
    final deviceCode = safeStr(j['device_code']);
    final userCode = safeStr(j['user_code']);
    if (deviceCode.isEmpty || userCode.isEmpty) {
      throw GithubAuthException(
        '申请登录码失败：${safeStr(j['error']).isEmpty ? '未知' : safeStr(j['error'])}',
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
  /// 防重入：已有轮询在跑时直接报错，不并发双轮询；
  /// 网络异常不终止轮询，退避重试直到登录码过期。
  Future<String> pollToken(
    DeviceFlowSession session, {
    required bool Function() cancelled,
  }) async {
    if (_polling) {
      throw GithubAuthException('已有登录正在进行，请先完成或取消');
    }
    _polling = true;
    final generation = _pollGeneration;
    bool isCancelled() => cancelled() || generation != _pollGeneration;
    try {
      var interval = session.interval.clamp(1, 60);
      final deadline = DateTime.now().add(Duration(seconds: session.expiresIn));
      var networkFailures = 0;
      while (DateTime.now().isBefore(deadline)) {
        // 分片等待，取消即时生效，不等满 interval。
        final waitUntil = DateTime.now().add(Duration(seconds: interval));
        while (DateTime.now().isBefore(waitUntil)) {
          if (isCancelled()) throw GithubAuthException('已取消登录');
          final remain = waitUntil.difference(DateTime.now());
          await Future<void>.delayed(
            remain < const Duration(milliseconds: 250)
                ? remain
                : const Duration(milliseconds: 250),
          );
        }
        if (isCancelled()) throw GithubAuthException('已取消登录');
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
            throw GithubAuthException('网络连接失败次数过多，请检查网络后重新登录');
          }
          continue;
        }
        if (isCancelled()) throw GithubAuthException('已取消登录');
        final token = safeStr(j['access_token']);
        if (token.isNotEmpty) return token;
        // 空 token 不算登录成功，继续按 error 状态处理。
        switch (safeStr(j['error'])) {
          case 'authorization_pending':
            break;
          case 'slow_down':
            interval = (interval + 5).clamp(1, 60);
          case 'expired_token':
            throw GithubAuthException('登录码已过期，请重新登录');
          case 'access_denied':
            throw GithubAuthException('已拒绝授权');
          default:
            throw GithubAuthException(
              '登录失败：${safeStr(j['error']).isEmpty ? '未知' : safeStr(j['error'])}',
            );
        }
      }
      throw GithubAuthException('登录码已过期，请重新登录');
    } finally {
      _polling = false;
    }
  }

  Future<dynamic> _api(
    String token,
    String method,
    String path, {
    bool allow404 = false,
  }) async {
    if (token.isEmpty) {
      throw GithubAuthException('未登录', statusCode: 401);
    }
    try {
      final request = await _client.openUrl(
        method,
        Uri.parse('https://api.github.com$path'),
      );
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      // Token 只发给 api.github.com，绝不转发任何后端。
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 25));
      if (response.statusCode == 401) {
        throw GithubAuthException('登录已失效，请重新登录', statusCode: 401);
      }
      if (response.statusCode == 404 && allow404) return null;
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw GithubAuthException(
          _errorHint(response),
          statusCode: response.statusCode,
        );
      }
      if (text.isEmpty) return null;
      try {
        return jsonDecode(text);
      } catch (_) {
        throw GithubAuthException('GitHub 返回数据格式异常');
      }
    } on GithubAuthException {
      rethrow;
    } catch (e) {
      throw GithubAuthException('网络连接失败，请检查网络后重试', isNetwork: true);
    }
  }

  String _errorHint(HttpClientResponse response) {
    final code = response.statusCode;
    if (code == 429) return 'GitHub 请求过于频繁被限流（HTTP 429），稍后再试';
    if (code == 403) {
      final remaining = response.headers.value('x-ratelimit-remaining');
      final retryAfter = response.headers.value('retry-after');
      if (remaining == '0' || retryAfter != null) {
        final reset = response.headers.value('x-ratelimit-reset');
        final resetSeconds = int.tryParse(reset ?? '');
        if (resetSeconds != null) {
          final at = DateTime.fromMillisecondsSinceEpoch(resetSeconds * 1000);
          final hh = at.hour.toString().padLeft(2, '0');
          final mm = at.minute.toString().padLeft(2, '0');
          return 'GitHub 请求被限流，预计 $hh:$mm 后恢复';
        }
        return 'GitHub 请求被限流（HTTP 403），稍后再试';
      }
      return 'GitHub 拒绝了请求（HTTP 403），可能是权限不足（私有仓库不在授权范围）';
    }
    return 'GitHub 请求失败（HTTP $code）';
  }

  /// owner/repo 分段编码拼路径，拒绝畸形 fullName 防路径注入。
  String _starPath(String fullName) {
    final parts = fullName.split('/');
    if (parts.length != 2 || parts.any((p) => p.trim().isEmpty)) {
      throw GithubAuthException('仓库名格式不对：$fullName');
    }
    return '/user/starred/${Uri.encodeComponent(parts[0].trim())}'
        '/${Uri.encodeComponent(parts[1].trim())}';
  }

  Future<GithubUser> fetchUser(String token) async {
    if (token.isEmpty) {
      throw GithubAuthException('未登录', statusCode: 401);
    }
    final raw = await _api(token, 'GET', '/user');
    final j = safeMap(raw);
    if (j == null || safeStr(j['login']).isEmpty) {
      throw GithubAuthException('登录状态异常，请重新登录', statusCode: 401);
    }
    return GithubUser(
      login: safeStr(j['login']),
      name: safeStr(j['name']),
      avatarUrl: safeStr(j['avatar_url']),
      htmlUrl: safeStr(j['html_url']),
    );
  }

  /// 我的全部星标（分页拉完，上限 10 页/1000 条防失控，大小写去重）。
  Future<List<Repo>> fetchStarred(String token) async {
    final repos = <Repo>[];
    final seen = <String>{};
    for (var page = 1; page <= 10; page++) {
      final raw = await _api(
        token,
        'GET',
        '/user/starred?per_page=100&page=$page',
      );
      if (raw is! List) {
        throw GithubAuthException('GitHub 星标数据格式异常');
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

  /// 取消星标（204 成功）。
  Future<void> unstar(String token, String fullName) =>
      _api(token, 'DELETE', _starPath(fullName));

  /// 回读真实星标状态：204 已星标，404 未星标。
  Future<bool> isStarred(String token, String fullName) async {
    if (token.isEmpty) {
      throw GithubAuthException('未登录', statusCode: 401);
    }
    try {
      final request = await _client.openUrl(
        'GET',
        Uri.parse('https://api.github.com${_starPath(fullName)}'),
      );
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      await response.drain<void>().timeout(const Duration(seconds: 10));
      if (response.statusCode == 204) return true;
      if (response.statusCode == 404) return false;
      if (response.statusCode == 401) {
        throw GithubAuthException('登录已失效，请重新登录', statusCode: 401);
      }
      throw GithubAuthException(
        _errorHint(response),
        statusCode: response.statusCode,
      );
    } on GithubAuthException {
      rethrow;
    } catch (e) {
      throw GithubAuthException('网络连接失败，请检查网络后重试', isNetwork: true);
    }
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
    );
  }
}
