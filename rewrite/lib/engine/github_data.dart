// 真实数据层：GitHub REST（无 Token 公开配额，真实
// 配额不编造）+ 下载落盘 + 自更新只认 Windows 包。
import 'dart:convert';
import 'dart:io';

import 'download/mirror_catalog.dart';
import 'download/windows_asset.dart';
import 'self_update.dart';

class RepoItem {
  const RepoItem(this.fullName, this.description, this.stars, this.language);
  final String fullName;
  final String description;
  final int stars;
  final String language;
}

class GithubData {
  GithubData({HttpClient? client}) : _client = client ?? HttpClient();
  final HttpClient _client;
  int? rateRemaining;

  Future<dynamic> _get(String url) async {
    final req = await _client.getUrl(Uri.parse(url));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.set('Accept', 'application/vnd.github+json');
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
        RepoItem('${e['full_name']}', '${e['description'] ?? ''}',
            (e['stargazers_count'] as num?)?.toInt() ?? 0,
            '${e['language'] ?? ''}'),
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
        final req = await _client.getUrl(Uri.parse(url));
        req.headers.set('User-Agent', 'GitApps-Windows');
        final resp = await req.close();
        if (resp.statusCode != 200) {
          await resp.drain<void>();
          continue;
        }
        final file = File('${dir.path}\\${asset.name}');
        final part = File('${file.path}.part');
        final sink = part.openWrite();
        var got = 0;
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
