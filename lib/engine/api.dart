// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 数据源：主 api.github-store.org/v1（上游 komi-store 后端，匿名只读），
/// 兜底 GitHub 直连 api.github.com（匿名 60 次/小时，仅后端失败时用）。
///
/// 安全红线（定版）：匿名浏览保留；不转发任何 Token——
/// 上游 BackendApiClient 会带 X-GitHub-Token 头给后端，本工程一律不带。
/// 登录 Token 只直连 github.com/api.github.com（见 github_auth.dart）。
/// 解析口径：全部安全解析（is 检查+默认值），畸形数据不强转崩溃、
/// 不绕过兜底；匿名 GitHub 兜底带缓存与限流冷却，不串结果、不缓存空结果。
library;

import 'dart:convert';
import 'dart:io';

import 'downloader.dart';
import 'models.dart';
import 'search_logic.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode = 0});
  final String message;
  final int statusCode;
  @override
  String toString() => message;
}

class Api {
  Api._();
  static final Api instance = Api._();

  static const _backend = 'https://api.github-store.org/v1/';
  static const _github = 'https://api.github.com/';

  /// HTTP 头只允许 ASCII，UA 含中文会 FormatException（预览版3 真机 bug）。
  static const userAgent = 'GitApps/3.2.7 (Android)';

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = userAgent;

  // 匿名 GitHub 搜索兜底缓存：key=归一查询，TTL 5 分钟，上限 20 条；
  // 只缓存非空结果，空结果/失败不缓存，避免串结果与空结果粘住。
  final Map<String, ({DateTime time, List<Repo> items})> _ghSearchCache = {};
  DateTime? _ghCooldownUntil;

  Future<String> _getText(String url) async {
    try {
      final request = await _client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 25));
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw ApiException(
          _statusHint(response),
          statusCode: response.statusCode,
        );
      }
      return text;
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('网络连接失败：$e');
    }
  }

  String _statusHint(HttpClientResponse response) {
    final code = response.statusCode;
    if (code == 429) return '请求过于频繁被限流（HTTP 429），稍后再试';
    if (code == 403) {
      // 403 不一律限流：结合 remaining/retry-after 区分。
      final remaining = response.headers.value('x-ratelimit-remaining');
      final retryAfter = response.headers.value('retry-after');
      if (remaining == '0' || retryAfter != null) {
        return '请求过于频繁被限流（HTTP 403），稍后再试';
      }
      return '服务器拒绝了请求（HTTP 403），可能是权限或地区限制';
    }
    if (code == 404) return '没有找到对应内容（HTTP 404）';
    return '服务器返回 HTTP $code';
  }

  /// 安全 JSON 解码：畸形数据抛 ApiException，兜底链不被绕过。
  Object? _decode(String text) {
    try {
      return jsonDecode(text);
    } catch (_) {
      throw ApiException('服务器返回的数据格式异常');
    }
  }

  Map<String, dynamic> _mapOf(Object? v) {
    final map = safeMap(v);
    if (map == null) throw ApiException('服务器返回的数据格式异常');
    return map;
  }

  // ---- 发现 ----
  Future<({List<Repo> items, bool hasMore})> feed(int page) async {
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}feed?platform=android&page=$page&limit=40',
          ),
        ),
      );
      final items = _toRepos(o['items']);
      final hasMore = o['hasMore'];
      return (
        items: items,
        hasMore: hasMore is bool ? hasMore : items.isNotEmpty,
      );
    } on ApiException {
      // 后端失败兜底：GitHub 匿名搜安卓仓库（星标序），分页对齐。
      final items = await _githubSearchRepos(
        'topic:android',
        page: page,
        perPage: 40,
      );
      return (items: items, hasMore: items.length >= 40);
    }
  }

  /// category: trending / new-releases / most-popular
  Future<List<Repo>> category(String category) async {
    try {
      final decoded = _decode(
        await _getText(
          '${_backend}categories/${Uri.encodeComponent(category)}/android',
        ),
      );
      if (decoded is List) return _toRepos(decoded);
      return _toRepos(_mapOf(decoded)['items']);
    } on ApiException {
      final sort = category == 'new-releases' ? 'updated' : 'stars';
      return _githubSearchRepos('topic:android', page: 1, sort: sort);
    }
  }

  /// 分类补量：后端分类固定约 48 条，用 search 排序分页持续补足
  /// （sort: stars/recent/releases/updated，匿名只读，无需关键词）。
  Future<({List<Repo> items, int total})> sortedSearch(
    String sort,
    int offset,
  ) async {
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}search?platform=android&limit=30&offset=$offset'
            '&sort=${Uri.encodeQueryComponent(sort)}',
          ),
        ),
      );
      return (items: _toRepos(o['items']), total: safeInt(o['totalHits']));
    } on ApiException {
      final ghSort =
          (sort == 'recent' || sort == 'updated' || sort == 'releases')
          ? 'updated'
          : 'stars';
      final page = offset ~/ 30 + 1;
      final result = await _githubSearchPage(
        'topic:android',
        page: page,
        sort: ghSort,
      );
      return result;
    }
  }

  // ---- 搜索 ----
  Future<({List<Repo> items, int total})> search(
    String query,
    int offset,
  ) async {
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_backend}search?q=${Uri.encodeQueryComponent(query)}'
            '&platform=android&limit=30&offset=$offset',
          ),
        ),
      );
      var items = _toRepos(o['items']);
      final total = safeInt(o['totalHits']);
      // GitHub 公开 API 匿名兜底：后端无结果/无名称精确命中时合并
      // 精确命中条目（如 TROOT 后端索引捞不到）。只合并精确命中、
      // 页长封顶 30，分页 offset 不被破坏（下一页仍对齐后端）。
      final qc = compactQuery(query);
      final hasExact = items.any((r) => compactQuery(r.repoName) == qc);
      if (offset == 0 && qc.isNotEmpty && (items.isEmpty || !hasExact)) {
        try {
          final gh = await _githubSearchCached(query);
          final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
          final extra = gh
              .where(
                (r) =>
                    compactQuery(r.repoName) == qc &&
                    seen.add(r.fullName.toLowerCase()),
              )
              .take(5)
              .toList();
          if (extra.isNotEmpty) {
            items = [...extra, ...items].take(30).toList();
            return (
              items: items,
              total: total > items.length ? total : items.length,
            );
          }
        } on ApiException {
          // 兜底失败不影响后端结果（限流等），原样返回。
        }
      }
      return (items: items, total: total);
    } on ApiException {
      final page = offset ~/ 30 + 1;
      return _githubSearchPage(query, page: page);
    }
  }

  /// 匿名 GitHub 搜索（带缓存/冷却）：命中缓存不烧配额；
  /// 限流后冷却期内直接抛错由调用方保留后端结果。
  Future<List<Repo>> _githubSearchCached(String query) async {
    final key = compactQuery(query);
    final cached = _ghSearchCache[key];
    if (cached != null &&
        DateTime.now().difference(cached.time) < const Duration(minutes: 5)) {
      return cached.items;
    }
    if (cached != null) _ghSearchCache.remove(key);
    final result = await _githubSearchPage(query, page: 1);
    if (result.items.isNotEmpty) {
      if (_ghSearchCache.length >= 20) {
        _ghSearchCache.remove(_ghSearchCache.keys.first);
      }
      _ghSearchCache[key] = (time: DateTime.now(), items: result.items);
    }
    return result.items;
  }

  Future<({List<Repo> items, int total})> _githubSearchPage(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
  }) async {
    final cooldown = _ghCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) {
      throw ApiException('GitHub 匿名请求限流冷却中，稍后再试', statusCode: 403);
    }
    try {
      final o = _mapOf(
        _decode(
          await _getText(
            '${_github}search/repositories'
            '?q=${Uri.encodeQueryComponent(query)}'
            '&sort=$sort&order=desc&per_page=$perPage&page=$page',
          ),
        ),
      );
      return (
        items: _toGithubRepos(o['items']),
        total: safeInt(o['total_count']),
      );
    } on ApiException catch (e) {
      if (e.statusCode == 403 || e.statusCode == 429) {
        _ghCooldownUntil = DateTime.now().add(const Duration(seconds: 60));
      }
      rethrow;
    }
  }

  Future<List<Repo>> _githubSearchRepos(
    String query, {
    required int page,
    String sort = 'stars',
    int perPage = 30,
  }) async => (await _githubSearchPage(
    query,
    page: page,
    sort: sort,
    perPage: perPage,
  )).items;

  /// 开发者旗下仓库：GitHub 匿名 users/{owner}/repos（特殊优化，
  /// 搜开发者名直达其全部仓库；后端关键词搜索捞不全）。
  Future<List<Repo>> ownerRepos(String owner) async {
    final decoded = _decode(
      await _getText(
        '${_github}users/${Uri.encodeComponent(owner)}/repos'
        '?per_page=100&sort=updated',
      ),
    );
    final items = _toGithubRepos(decoded);
    // 有安卓安装包的靠前，未知次之，其余按星标。
    int rank(Repo r) =>
        r.hasAndroidInstaller ? 0 : (r.installerUnknown ? 1 : 2);
    items.sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : b.stars.compareTo(a.stars);
    });
    return items;
  }

  // ---- 详情 / Release ----
  Future<Repo> repo(String owner, String name) async {
    try {
      final repo = _parseBackendRepo(
        _mapOf(
          _decode(
            await _getText(
              '${_backend}repo/${Uri.encodeComponent(owner)}'
              '/${Uri.encodeComponent(name)}',
            ),
          ),
        ),
      );
      if (!repo.fullName.contains('/')) {
        throw ApiException('后端仓库数据不完整');
      }
      return repo;
    } on ApiException {
      return _parseGithubRepo(
        _mapOf(
          _decode(
            await _getText(
              '${_github}repos/${Uri.encodeComponent(owner)}'
              '/${Uri.encodeComponent(name)}',
            ),
          ),
        ),
      );
    }
  }

  Future<List<Release>> releases(String owner, String name) async {
    try {
      final text = await _getText(
        '${_backend}releases/${Uri.encodeComponent(owner)}'
        '/${Uri.encodeComponent(name)}?page=1&per_page=20',
      );
      final list = _toReleases(_decode(text));
      if (list.isNotEmpty) return list;
      // 后端空列表可能未索引：GitHub 复核一次，仍空才认空。
      try {
        return await _githubReleases(owner, name);
      } on ApiException {
        return list;
      }
    } on ApiException {
      return _githubReleases(owner, name);
    }
  }

  Future<List<Release>> _githubReleases(String owner, String name) async {
    final text = await _getText(
      '${_github}repos/${Uri.encodeComponent(owner)}'
      '/${Uri.encodeComponent(name)}/releases?per_page=20',
    );
    return _toReleases(_decode(text));
  }

  // ---- 已装自动识别（上游 external-match，匿名；不带 Token） ----
  /// 把一批已装应用（包名+名称+签名指纹+安装来源）发给上游后端匹配仓库。
  /// 调用方负责分批（每批 ≤25）与隐私开关；这里只发请求、解析结果。
  Future<Map<String, List<MatchCandidate>>> externalMatch(
    List<InstalledApp> candidates,
  ) async {
    final body = jsonEncode({
      'platform': 'android',
      'candidates': [
        for (final app in candidates)
          {
            'packageName': app.packageName,
            'appLabel': app.label,
            if (app.signingFingerprint.isNotEmpty)
              'signingFingerprint': app.signingFingerprint,
            'installerKind': app.installerKind,
            if (app.manifestHint.isNotEmpty) 'manifestHint': app.manifestHint,
          },
      ],
    });
    final text = await _postJson('${_backend}external-match', body);
    final o = _mapOf(_decode(text));
    final result = <String, List<MatchCandidate>>{};
    final matches = o['matches'];
    if (matches is! List) return result;
    for (final entry in matches) {
      final entryMap = safeMap(entry);
      if (entryMap == null) continue;
      final pkg = safeStr(entryMap['packageName']);
      if (pkg.isEmpty) continue;
      final rawCandidates = entryMap['candidates'];
      final list =
          (rawCandidates is List ? rawCandidates : const [])
              .map(safeMap)
              .whereType<Map<String, dynamic>>()
              .map(
                (c) => MatchCandidate(
                  owner: safeStr(c['owner']),
                  repo: safeStr(c['repo']),
                  confidence: safeDouble(c['confidence']),
                  source: safeStr(c['source']),
                  stars: safeInt(c['stars']),
                  description: safeStr(c['description']),
                ),
              )
              .where((c) => c.owner.isNotEmpty && c.repo.isNotEmpty)
              .toList()
            ..sort((a, b) => b.confidence.compareTo(a.confidence));
      result[pkg] = list;
    }
    return result;
  }

  Future<String> _postJson(String url, String json) async {
    try {
      final request = await _client.postUrl(Uri.parse(url));
      request.headers
        ..set(HttpHeaders.acceptHeader, 'application/json')
        ..set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      request.write(json);
      final response = await request.close().timeout(
        const Duration(seconds: 35),
      );
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 35));
      if (response.statusCode < 200 || response.statusCode > 299) {
        throw ApiException(
          response.statusCode == 403 || response.statusCode == 429
              ? '识别请求过于频繁或被限流（HTTP ${response.statusCode}），稍后再试'
              : '识别服务返回 HTTP ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }
      return text;
    } on ApiException {
      rethrow;
    } catch (e) {
      throw ApiException('识别网络连接失败：$e');
    }
  }

  // ---- 镜像 ----
  Future<List<Mirror>> mirrors() async {
    try {
      final o = _mapOf(_decode(await _getText('${_backend}mirrors/list')));
      final raw = o['mirrors'];
      if (raw is! List) return const [];
      return raw
          .map(safeMap)
          .whereType<Map<String, dynamic>>()
          .map(
            (m) => Mirror(
              id: safeStr(m['id']),
              name: safeStr(m['name']),
              urlTemplate: safeStr(m['url_template']),
              type: safeStr(m['type']),
              status: safeStr(m['status']),
            ),
          )
          .where(
            (m) =>
                m.urlTemplate.startsWith('https://') ||
                m.urlTemplate.startsWith('http://'),
          )
          .toList();
    } on ApiException {
      // 镜像列表拿不到不阻断下载：返回空，调用方走直连。
      return const [];
    }
  }

  // ---- 下载（多线程分片引擎，见 downloader.dart） ----
  /// [urls] 按优先级尝试（镜像→其他镜像→直连），[cancelToken] 可取消。
  Future<File> download(
    List<String> urls,
    File dest, {
    int expectedSize = 0,
    int connections = 4,
    DownloadCancelToken? cancelToken,
    required DownloadProgress onProgress,
  }) async {
    try {
      return await DownloadEngine(userAgent: userAgent).download(
        urls,
        dest,
        expectedSize: expectedSize,
        connections: connections,
        cancelToken: cancelToken,
        onProgress: onProgress,
      );
    } on DownloadCancelledException {
      rethrow;
    } on DownloadException catch (e) {
      throw ApiException(e.message);
    } catch (e) {
      throw ApiException(humanizeDownloadError(e));
    }
  }

  // ---- 解析（全部安全解析） ----
  List<Repo> _toRepos(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map(_parseBackendRepo)
      .where((r) => r.fullName.contains('/'))
      .toList();

  List<Repo> _toGithubRepos(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map(_parseGithubRepo)
      .where((r) => r.fullName.contains('/'))
      .toList();

  Repo _parseBackendRepo(Map<String, dynamic> o) {
    final owner = safeMap(o['owner']);
    final license = safeMap(o['license']);
    var fullName = safeStr(o['fullName']);
    final ownerLogin = safeStr(owner?['login']);
    final name = safeStr(o['name']);
    if (!fullName.contains('/') && ownerLogin.isNotEmpty && name.isNotEmpty) {
      fullName = '$ownerLogin/$name';
    }
    final htmlUrl = safeStr(o['htmlUrl']);
    return Repo(
      id: safeInt(o['id']),
      name: name.isNotEmpty
          ? name
          : (fullName.contains('/') ? fullName.split('/').last : ''),
      fullName: fullName,
      ownerLogin: ownerLogin.isNotEmpty
          ? ownerLogin
          : (fullName.contains('/') ? fullName.split('/').first : ''),
      ownerAvatar: safeStr(owner?['avatarUrl']),
      description: safeStr(o['description']),
      htmlUrl: htmlUrl.isNotEmpty
          ? htmlUrl
          : (fullName.contains('/') ? 'https://github.com/$fullName' : ''),
      stars: safeInt(o['stargazersCount']),
      forks: safeInt(o['forksCount']),
      licenseName: safeStr(license?['spdxId']).isNotEmpty
          ? safeStr(license?['spdxId'])
          : safeStr(license?['name']),
      language: safeStr(o['language']),
      topics: safeStrList(o['topics']),
      latestTag: safeStr(o['latestReleaseTag']),
      latestDate: safeStr(o['latestReleaseDate']),
      downloadCount: safeInt(o['downloadCount']),
      defaultBranch: safeStr(o['defaultBranch']),
      createdAt: safeStr(o['createdAt']),
      updatedAt: safeStr(o['updatedAt']),
      pushedAt: safeStr(o['pushedAt']),
      openIssues: safeInt(o['openIssuesCount']),
      homepage: safeStr(o['homepage']),
      hasAndroidInstaller: safeBool(o['hasInstallersAndroid']),
    );
  }

  Repo _parseGithubRepo(Map<String, dynamic> o) {
    final owner = safeMap(o['owner']);
    final license = safeMap(o['license']);
    var fullName = safeStr(o['full_name']);
    final ownerLogin = safeStr(owner?['login']);
    final name = safeStr(o['name']);
    if (!fullName.contains('/') && ownerLogin.isNotEmpty && name.isNotEmpty) {
      fullName = '$ownerLogin/$name';
    }
    final htmlUrl = safeStr(o['html_url']);
    return Repo(
      id: safeInt(o['id']),
      name: name.isNotEmpty
          ? name
          : (fullName.contains('/') ? fullName.split('/').last : ''),
      fullName: fullName,
      ownerLogin: ownerLogin.isNotEmpty
          ? ownerLogin
          : (fullName.contains('/') ? fullName.split('/').first : ''),
      ownerAvatar: safeStr(owner?['avatar_url']),
      description: safeStr(o['description']),
      htmlUrl: htmlUrl.isNotEmpty
          ? htmlUrl
          : (fullName.contains('/') ? 'https://github.com/$fullName' : ''),
      stars: safeInt(o['stargazers_count']),
      forks: safeInt(o['forks_count']),
      licenseName: safeStr(license?['spdx_id']).isNotEmpty
          ? safeStr(license?['spdx_id'])
          : safeStr(license?['name']),
      language: safeStr(o['language']),
      topics: safeStrList(o['topics']),
      defaultBranch: safeStr(o['default_branch']),
      createdAt: safeStr(o['created_at']),
      updatedAt: safeStr(o['updated_at']),
      pushedAt: safeStr(o['pushed_at']),
      openIssues: safeInt(o['open_issues_count']),
      homepage: safeStr(o['homepage']),
      // GitHub 搜索/列表无安装包字段：标未知，筛选不误杀（见 search_logic）。
      installerUnknown: true,
    );
  }

  List<Release> _toReleases(Object? raw) => (raw is List ? raw : const [])
      .map(safeMap)
      .whereType<Map<String, dynamic>>()
      .map((o) {
        final rawAssets = o['assets'];
        return Release(
          tag: safeStr(o['tag_name']),
          name: safeStr(o['name']),
          body: safeStr(o['body']),
          publishedAt: safeStr(o['published_at']),
          prerelease: safeBool(o['prerelease']),
          draft: safeBool(o['draft']),
          htmlUrl: safeStr(o['html_url']),
          assets: (rawAssets is List ? rawAssets : const [])
              .map(safeMap)
              .whereType<Map<String, dynamic>>()
              .map(
                (a) => ReleaseAsset(
                  name: safeStr(a['name']),
                  size: safeInt(a['size']),
                  url: safeStr(a['browser_download_url']),
                  contentType: safeStr(a['content_type']),
                  digest: safeStr(a['digest']),
                ),
              )
              .where((a) => a.name.isNotEmpty && a.url.isNotEmpty)
              .toList(),
        );
      })
      .where((r) => r.tag.isNotEmpty && !r.draft)
      .toList();
}
