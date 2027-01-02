// 登录多账号：Device Flow（官方直连）+ DPAPI 凭据保管 +
// 账号索引。凭据束含 refresh 一并存，临过期自动刷新，
// 401 强制刷新一次，失败保留原凭据（同安卓口径）。
import 'dart:convert';
import 'dart:io';

import 'platform_bridge.dart';
import 'translate_recommend_auth/auth_logic.dart';

/// 与安卓同一 OAuth App（Device Flow 已启用）。
const githubClientId = 'Ov23liX9XJlb6NNB208S';

class DeviceFlowStart {
  const DeviceFlowStart(this.deviceCode, this.userCode, this.verificationUrl,
      this.intervalSeconds, this.expiresInSeconds);
  final String deviceCode;
  final String userCode;
  final String verificationUrl;
  final int intervalSeconds;
  final int expiresInSeconds;
}

class GithubAccount {
  const GithubAccount(this.login, this.avatarUrl);
  final String login;
  final String avatarUrl;
}

class GithubAuthService {
  GithubAuthService({HttpClient? client}) : _client = client ?? HttpClient();
  final HttpClient _client;

  File get _indexFile {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    return File('$base\\GitApps\\accounts.json');
  }

  ({String active, List<GithubAccountRef> accounts}) loadIndex() {
    try {
      if (_indexFile.existsSync()) {
        final j = jsonDecode(_indexFile.readAsStringSync());
        if (j is Map<String, dynamic>) return parseGithubAccountIndex(j);
      }
    } catch (_) {}
    return (active: '', accounts: const <GithubAccountRef>[]);
  }

  void saveIndex(String active, List<GithubAccountRef> accounts) {
    try {
      _indexFile.parent.createSync(recursive: true);
      _indexFile.writeAsStringSync(jsonEncode({
        'active': active,
        'accounts': [
          for (final a in dedupeGithubAccounts(accounts)) {'login': a.login},
        ],
      }));
    } catch (_) {}
  }

  Future<Map<String, dynamic>> _postForm(
      String url, Map<String, String> form) async {
    final req = await _client.postUrl(Uri.parse(url));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.set('Accept', 'application/json');
    req.headers.contentType =
        ContentType('application', 'x-www-form-urlencoded');
    req.write(form.entries
        .map((e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&'));
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    final j = jsonDecode(body);
    if (j is! Map<String, dynamic>) {
      throw GithubAuthException('GitHub 应答异常 ${resp.statusCode}');
    }
    return j;
  }

  Future<DeviceFlowStart> startDeviceFlow() async {
    final j = await _postForm('https://github.com/login/device/code', {
      'client_id': githubClientId,
      'scope': 'repo read:user',
    });
    if (!isValidDeviceFlowResponse(j, start: true)) {
      throw GithubAuthException('设备码获取失败：${j['error'] ?? ''}');
    }
    final userCode = '${j['user_code']}';
    return DeviceFlowStart(
      '${j['device_code']}',
      userCode,
      buildGithubVerificationUrl(
        verificationUriComplete: '${j['verification_uri_complete'] ?? ''}',
        userCode: userCode,
      ),
      (j['interval'] as num?)?.toInt() ?? 5,
      (j['expires_in'] as num?)?.toInt() ?? 900,
    );
  }

  /// 轮询一次：pending 返回 null，成功返回凭据束，终局错误抛。
  Future<GithubCredential?> pollOnce(String deviceCode) async {
    final j = await _postForm('https://github.com/login/oauth/access_token', {
      'client_id': githubClientId,
      'device_code': deviceCode,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
    });
    if ('${j['access_token'] ?? ''}'.isNotEmpty) {
      return GithubCredential.fromOAuthJson(j,
          nowMs: DateTime.now().millisecondsSinceEpoch);
    }
    final err = '${j['error'] ?? ''}';
    if (err == 'authorization_pending' || err == 'slow_down') return null;
    throw GithubAuthException(switch (err) {
      'expired_token' => '授权码已过期，请重新登录',
      'access_denied' => '已取消授权',
      _ => '登录失败：$err',
    });
  }

  Future<GithubCredential> refresh(GithubCredential old) async {
    final j = await _postForm('https://github.com/login/oauth/access_token', {
      'client_id': githubClientId,
      'grant_type': 'refresh_token',
      'refresh_token': old.refreshToken,
    });
    if ('${j['access_token'] ?? ''}'.isEmpty) {
      throw GithubAuthException('${j['error'] ?? 'refresh_failed'}');
    }
    return mergeRefreshedCredential(
      old,
      GithubCredential.fromOAuthJson(j,
          nowMs: DateTime.now().millisecondsSinceEpoch),
    );
  }

  Future<GithubAccount> fetchUser(String accessToken) async {
    final req = await _client.getUrl(Uri.parse('https://api.github.com/user'));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.set('Accept', 'application/vnd.github+json');
    req.headers.set('Authorization', 'Bearer $accessToken');
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      throw GithubAuthException('获取账号失败 ${resp.statusCode}',
          statusCode: resp.statusCode);
    }
    final j = jsonDecode(body) as Map<String, dynamic>;
    return GithubAccount('${j['login']}', '${j['avatar_url'] ?? ''}');
  }

  // DPAPI 保管（原生 CryptProtectData），明文不落盘。
  Future<void> storeCredential(String login, GithubCredential c) =>
      PlatformBridge.instance
          .secureStore(githubTokenStorageKey(login), c.encodeForVault());

  Future<GithubCredential?> readCredential(String login) async =>
      GithubCredential.decodeFromVault(
          await PlatformBridge.instance.secureRead(githubTokenStorageKey(login)));

  Future<void> deleteCredential(String login) =>
      PlatformBridge.instance.secureDelete(githubTokenStorageKey(login));

  /// 当前账号可用 token：临过期先刷新并回存；刷新失败保留
  /// 原凭据返回旧 token（不误判掉登录），bad_refresh 才抛。
  Future<String?> activeToken() async {
    final index = loadIndex();
    if (index.active.isEmpty) return null;
    GithubCredential? cred = await readCredential(index.active);
    if (cred == null) return null;
    if (shouldRefreshCredential(cred,
        nowMs: DateTime.now().millisecondsSinceEpoch)) {
      try {
        cred = await refresh(cred);
        await storeCredential(index.active, cred);
      } catch (e) {
        if (refreshErrorNeedsRelogin('$e')) rethrow;
      }
    }
    return cred!.accessToken;
  }
}
