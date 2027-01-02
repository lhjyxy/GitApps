// 真实数据层：GitHub REST（无 Token 公开配额，真实
// 配额不编造）+ 下载落盘 + 自更新只认 Windows 包。
import 'dart:convert';
import 'dart:io';

import 'download/mirror_catalog.dart';
import 'download/windows_asset.dart';
import 'self_update.dart';

class RepoItem {
  const RepoItem(this.fullName, this.description, this.stars, this.language,
      {this.owner = '', this.avatarUrl = '', this.topics = const []});
  final String fullName;
  final String description;
  final int stars;
  final String language;
  final String owner;
  final String avatarUrl;
  final List<String> topics;
}

RepoItem repoFromJson(Map e) {
  final owner = e['owner'] is Map ? e['owner'] as Map : const {};
  final full = '${e['full_name']}';
  return RepoItem(
    full,
    '${e['description'] ?? ''}',
    (e['stargazers_count'] as num?)?.toInt() ?? 0,
    '${e['language'] ?? ''}',
    owner: '${owner['login'] ?? full.split('/').first}',
    avatarUrl: '${owner['avatar_url'] ?? ''}',
    topics: [
      for (final t in (e['topics'] as List? ?? const [])) '$t',
    ],
  );
}

class ReleaseInfo {
  const ReleaseInfo(this.tag, this.name, this.assets);
  final String tag;
  final String name;
  final List<WindowsAsset> assets;
}

class GithubData {
  GithubData({HttpClient? client, this.tokenProvider})
      : _client = client ?? HttpClient();
  final HttpClient _client;

  /// 登录后带 Token（多账号当前账号），匿名为空。
  final Future<String?> Function()? tokenProvider;
  int? rateRemaining;

  Future<dynamic> _get(String url) async {
    final req = await _client.getUrl(Uri.parse(url));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.set('Accept', 'application/vnd.github+json');
    final token = await tokenProvider?.call();
    if (token != null && token.isNotEmpty) {
      req.headers.set('Authorization', 'Bearer $token');
    }
    final resp = await req.close();
    rateRemaining =
        int.tryParse(resp.headers.value('x-ratelimit-remaining') ?? '');
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      throw HttpException('GitHub ${resp.statusCode}', uri: Uri.parse(url));
    }
    return jsonDecode(body);
  }

  Future<List<RepoItem>> search(String q) async {
    final j = await _get(
        'https://api.github.com/search/repositories?q=${Uri.encodeQueryComponent(q)}&sort=stars&per_page=30');
    return [
      for (final e in (j['items'] as List? ?? const []))
        if (e is Map) repoFromJson(e),
    ];
  }

  Future<List<RepoItem>> discover() =>
      search('topic:windows stars:>500');

  /// 最新 Release 的 Windows 资产（绝不 apk，见 windows_asset）。
  Future<List<WindowsAsset>> releaseAssets(String fullName) async {
    final j = await _get(
        'https://api.github.com/repos/$fullName/releases/latest');
    return [
      for (final e in (j['assets'] as List? ?? const []))
        WindowsAsset(
          name: '${e['name']}',
          url: '${e['browser_download_url']}',
          size: (e['size'] as num?)?.toInt() ?? 0,
          digest: '${e['digest'] ?? ''}',
        ),
    ].where((a) => classifyWindowsPackage(a.name) != WindowsPackageKind.rejected).toList();
  }

  /// 发行版浏览器：不止最新版，可选任意发行版（Komi 思路）。
  Future<List<ReleaseInfo>> releases(String fullName) async {
    final j = await _get(
        'https://api.github.com/repos/$fullName/releases?per_page=10');
    return [
      for (final e in (j as List? ?? const []))
        if (e is Map)
          ReleaseInfo('${e['tag_name'] ?? ''}', '${e['name'] ?? ''}', [
            for (final a in (e['assets'] as List? ?? const []))
              if (a is Map)
                WindowsAsset(
                  name: '${a['name']}',
                  url: '${a['browser_download_url']}',
                  size: (a['size'] as num?)?.toInt() ?? 0,
                  digest: '${a['digest'] ?? ''}',
                ),
          ].where((a) =>
              classifyWindowsPackage(a.name) !=
              WindowsPackageKind.rejected).toList()),
    ];
  }

  /// 相关推荐候选：同话题/同语言多路召回（排序在 feed_logic）。
  Future<List<RepoItem>> relatedCandidates(RepoItem self) async {
    final queries = <String>[
      for (final t in self.topics.take(3)) 'topic:$t',
      if (self.language.isNotEmpty) 'language:${self.language} topic:windows',
    ];
    final out = <String, RepoItem>{};
    for (final q in queries) {
      try {
        for (final r in await search(q)) {
          out[r.fullName.toLowerCase()] = r;
        }
      } catch (_) {}
    }
    return out.values.toList();
  }

  Future<List<({int number, String title, String state})>> issues(
      String fullName) async {
    final j = await _get(
        'https://api.github.com/repos/$fullName/issues?state=open&per_page=20');
    return [
      for (final e in (j as List? ?? const []))
        if (e is Map && e['pull_request'] == null)
          (
            number: (e['number'] as num?)?.toInt() ?? 0,
            title: '${e['title'] ?? ''}',
            state: '${e['state'] ?? ''}',
          ),
    ];
  }

  Future<List<RepoItem>> starredOf(String login) async {
    final j = await _get(
        'https://api.github.com/users/$login/starred?per_page=50');
    return [
      for (final e in (j as List? ?? const []))
        if (e is Map) repoFromJson(e),
    ];
  }

  Future<bool> setStarred(String fullName, bool starred) async {
    final token = await tokenProvider?.call();
    if (token == null || token.isEmpty) return false;
    final req = await _client.openUrl(
        starred ? 'PUT' : 'DELETE',
        Uri.parse('https://api.github.com/user/starred/$fullName'));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.set('Authorization', 'Bearer $token');
    req.headers.set('Content-Length', '0');
    final resp = await req.close();
    await resp.drain<void>();
    return resp.statusCode == 204;
  }

  /// 自更新判定：只认带版本号的 Windows Setup 包并与
  /// 当前版比较；无包/同版不报新版，绝不拿安卓包冒充。
  Future<SelfUpdateResult> checkSelfUpdate() async {
    final assets = await releaseAssets('lhjyxy/GitApps');
    return evaluateSelfUpdate(assets);
  }

  /// 下载：直连失败逐条换活镜像；进度回调 0..1。
  Future<File> download(WindowsAsset asset, Directory dir,
      {void Function(double)? onProgress}) async {
    final urls = <String>[
      asset.url,
      for (final m in builtinMirrorCatalog.where((m) => m.enabled))
        ?m.tryApply(asset.url),
    ];
    Object? lastError;
    for (final url in urls.take(12)) {
      try {
        final partFile = File('${dir.path}\\${asset.name}.part');
        final existing =
            await partFile.exists() ? await partFile.length() : 0;
        final req = await _client.getUrl(Uri.parse(url));
        req.headers.set('User-Agent', 'GitApps-Windows');
        if (existing > 0 && asset.size > existing) {
          req.headers.set('Range', 'bytes=$existing-');
        }
        final resp = await req.close();
        if (resp.statusCode != 200 && resp.statusCode != 206) {
          await resp.drain<void>();
          continue;
        }
        // 镜像截断校验：声明长度与期望不符直接换线，不下半截。
        final declared = resp.contentLength;
        if (asset.size > 0 &&
            declared > 0 &&
            resp.statusCode == 200 &&
            declared != asset.size) {
          await resp.drain<void>();
          lastError = 'mirror truncated declared=$declared want=${asset.size}';
          continue;
        }
        final file = File('${dir.path}\\${asset.name}');
        final part = partFile;
        final resumed = resp.statusCode == 206 ? existing : 0;
        final sink = part.openWrite(
            mode: resumed > 0 ? FileMode.append : FileMode.write);
        var got = resumed;
        await for (final chunk in resp) {
          sink.add(chunk);
          got += chunk.length;
          if (asset.size > 0) onProgress?.call(got / asset.size);
        }
        await sink.close();
        if (asset.size == 0 || got == asset.size) {
          if (await file.exists()) await file.delete();
          return await part.rename(file.path);
        }
        lastError = 'size mismatch $got/${asset.size}';
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpException('下载失败（直连+镜像均未成功）：$lastError');
  }
}
