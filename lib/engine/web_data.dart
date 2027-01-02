// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 网站数据层（1.8.0.27 用户定版）：先不走 API、全走
/// github.com 网站公开数据把兜底做通，API 只作可选
/// 加速/补缺层——网站数据可用就不发 API 请求（不烧
/// 配额），网站失败/解析不出才走 API，API 再失败抛
/// 网站原始错误不冒充。
///
/// 凭据安全定版不破：网站取数匿名、不带 Token/Cookie，
/// 不读浏览器登录态；登录授权仍在 github.com 官方页
/// 完成（Device Flow），令牌只直连官方。网站登录
/// 状态只解析公开页里已公开的登录名标记，不窃取
/// 会话、不把凭据发给镜像/第三方。
library;

import 'models.dart';

/// 网站优先、API 补缺（纯策略可单测）：[web] 先跑，
/// 结果 [usable] 即返回且不调用 [api]；网站抛错或
/// 不可用才跑 [api]；API 也失败时优先抛网站错误
/// （网站是主数据源，错误口径以它为准），网站只是
/// 不可用（没抛错）时抛 API 错误。
Future<T> webFirstThenApi<T>({
  required Future<T> Function() web,
  required Future<T> Function() api,
  required bool Function(T value) usable,
}) async {
  Object? webError;
  try {
    final value = await web();
    if (usable(value)) return value;
  } catch (e) {
    webError = e;
  }
  try {
    return await api();
  } catch (_) {
    if (webError != null) throw webError;
    rethrow;
  }
}

/// 官方头像地址（按 login）：网站页 og:image 是
/// opengraph.githubassets.com 社交卡片、不是头像，
/// 且不在头像白名单内会被 Avatar 直接拒绝——这正是
/// 网站优先后用户/作者头像一直加载不出来的根因。
/// 头像一律用 `github.com/LOGIN.png`（302 到
/// avatars.githubusercontent.com，白名单内可竞速）。
String githubAvatarUrlForLogin(String login) {
  final clean = login.trim();
  if (clean.isEmpty) return '';
  return 'https://github.com/${Uri.encodeComponent(clean)}.png';
}

/// 头像地址是否可用作头像（纯判定）：仅官方头像主机；
/// og:image 社交卡片/任意外链一律不可用，调用方回退
/// [githubAvatarUrlForLogin]，不把坏地址存进资料。
bool isUsableGithubAvatarUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return false;
  }
  if (uri.hasPort && uri.port != 443) return false;
  final host = uri.host.toLowerCase();
  return host == 'avatars.githubusercontent.com' ||
      (host == 'github.com' && uri.path.toLowerCase().endsWith('.png'));
}

/// 归一化头像地址：可用原样、不可用按 login 回退官方
/// 头像地址（旧存档里已存的 og:image 也据此自愈）。
String normalizeGithubAvatarUrl(String url, String login) =>
    isUsableGithubAvatarUrl(url) ? url.trim() : githubAvatarUrlForLogin(login);

String _meta(String html, String property) =>
    RegExp('<meta[^>]+property="$property"[^>]+content="([^"]*)"')
        .firstMatch(html)
        ?.group(1)
        ?.replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"') ??
    '';

int _parseCountToken(String raw, String? suffix) {
  final base = double.tryParse(raw.replaceAll(',', '')) ?? 0;
  final mult = switch ((suffix ?? '').toLowerCase()) {
    'k' => 1000,
    'm' => 1000000,
    _ => 1,
  };
  return (base * mult).round();
}

int _countNear(String html, List<String> labels) {
  for (final label in labels) {
    // aria 形态：aria-label="1,234 users starred this repository"
    // / title="53,912" 精确数优先于缩写展示数。
    final aria = RegExp(
      '(?:aria-label|title)="([0-9][0-9,]*)[^"]{0,40}$label',
      caseSensitive: false,
    ).firstMatch(html);
    if (aria != null) return _parseCountToken(aria.group(1)!, null);
    // 数字在前：1,234 stars / 53.9k stars / 1.2m forks，
    // 中间可隔 </span> 等标签。
    final m = RegExp(
      '([0-9][0-9,]*(?:\\.[0-9]+)?)([kKmM])?\\s*(?:</span>\\s*)?$label',
      caseSensitive: false,
    ).firstMatch(html);
    if (m != null) return _parseCountToken(m.group(1)!, m.group(2));
    final m2 = RegExp(
      '$label[^0-9]{0,40}([0-9][0-9,]*(?:\\.[0-9]+)?)([kKmM])?',
      caseSensitive: false,
    ).firstMatch(html);
    if (m2 != null) return _parseCountToken(m2.group(1)!, m2.group(2));
  }
  return 0;
}

/// 网站仓库详情解析：仓库公开页 og 描述/头像、星标/
/// Fork/Issue 计数、topics、语言、许可证。字段缺失
/// 如实为空/0 不编造；页面不含本仓 fullName 视为
/// 解析失败返回 null（防镜像串话冒充别仓）。
Repo? parseWebRepoDetail(
  String html, {
  required String owner,
  required String name,
}) {
  final fullName = '$owner/$name';
  if (!html.toLowerCase().contains(fullName.toLowerCase())) return null;
  final topics = <String>[];
  for (final m in RegExp(
    r'href="/topics/([A-Za-z0-9_.-]+)"',
  ).allMatches(html)) {
    final t = m.group(1)!;
    if (!topics.contains(t)) topics.add(t);
  }
  final language =
      RegExp(r'aria-label="([A-Za-z][A-Za-z0-9+#. -]*?) [0-9]+(?:\.[0-9]+)?%"')
          .firstMatch(html)
          ?.group(1)
          ?.trim() ??
      '';
  final license =
      RegExp(
            r'([A-Za-z0-9][A-Za-z0-9 .+-]{1,40}?)\s+license',
            caseSensitive: false,
          )
          .firstMatch(html.replaceAll(RegExp(r'<[^>]+>'), ' '))
          ?.group(1)
          ?.trim() ??
      '';
  var description = _meta(html, 'og:description');
  // 无简介仓库的 og 描述是 GitHub 套话（Contribute to
  // X development by creating an account...），不是简介，
  // 清空不冒充（详情页曾把套话当简介显示）。
  if (RegExp(
    r'^Contribute to .+ development by creating an account on GitHub\.?$',
  ).hasMatch(description.trim())) {
    description = '';
  }
  return Repo(
    name: name,
    fullName: fullName,
    ownerLogin: owner,
    ownerAvatar: githubAvatarUrlForLogin(owner),
    description: description,
    htmlUrl: 'https://github.com/$fullName',
    stars: _countNear(html, ['users starred', 'stars', '星标']),
    forks: _countNear(html, ['users forked', 'forks']),
    openIssues: _countNear(html, ['issues']),
    topics: topics.take(20).toList(),
    language: language,
    licenseName: license.length <= 40 ? license : '',
    installerUnknown: true,
  );
}

/// 网站登录状态解析：只认公开页明确公开的登录名标记
/// （meta user-login / data-login / "login":"..." 的
/// currentUser 形态）。匿名页无标记返回空串，不猜
/// 登录态、不读 Cookie。
String parseWebLoginStatus(String html) {
  for (final pattern in [
    RegExp(r'<meta[^>]+name="user-login"[^>]+content="([^"]+)"'),
    RegExp(r'data-login="([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)"'),
    RegExp(
      r'"currentUser"\s*:\s*\{[^}]*"login"\s*:\s*"([A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)"',
    ),
  ]) {
    final login = pattern.firstMatch(html)?.group(1)?.trim() ?? '';
    if (login.isNotEmpty) return login;
  }
  return '';
}

/// 网站仓库统计（盘点补齐）：提交/分支/标签/发布/
/// 贡献者/关注计数，仓库公开页文本形态解析，缺失 0。
({
  int commits,
  int branches,
  int tags,
  int releases,
  int contributors,
  int watching,
})
parseWebRepoStats(String html) => (
  commits: _countNear(html, ['commits', '提交']),
  branches: _countNear(html, ['branches', '分支']),
  tags: _countNear(html, ['tags', '标签']),
  releases: _countNear(html, ['releases', '发布']),
  contributors: _countNear(html, ['contributors', '贡献者']),
  watching: _countNear(html, ['watching', '关注']),
);

/// 网站 PR 列表解析：/pull/N 锚点标题去重。
List<({int number, String title})> parseWebPullRequests(
  String html, {
  required String owner,
  required String repo,
}) {
  final found = <int, String>{};
  for (final m in RegExp(
    'href="/${RegExp.escape(owner)}/${RegExp.escape(repo)}/pull/(\\d+)"[^>]*>([\\s\\S]*?)</a>',
    caseSensitive: false,
  ).allMatches(html)) {
    final n = int.tryParse(m.group(1)!) ?? 0;
    final title = m
        .group(2)!
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (n > 0 && title.length > (found[n]?.length ?? 0)) found[n] = title;
  }
  final nums = found.keys.toList()..sort((a, b) => b.compareTo(a));
  return [for (final n in nums.take(30)) (number: n, title: found[n]!)];
}

/// 网站讨论列表解析：/discussions/N 锚点标题去重。
List<({int number, String title})> parseWebDiscussions(
  String html, {
  required String owner,
  required String repo,
}) {
  final found = <int, String>{};
  for (final m in RegExp(
    'href="/${RegExp.escape(owner)}/${RegExp.escape(repo)}/discussions/(\\d+)"[^>]*>([\\s\\S]*?)</a>',
    caseSensitive: false,
  ).allMatches(html)) {
    final n = int.tryParse(m.group(1)!) ?? 0;
    final title = m
        .group(2)!
        .replaceAll(RegExp(r'<[^>]+>'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (n > 0 && title.length > (found[n]?.length ?? 0)) found[n] = title;
  }
  final nums = found.keys.toList()..sort((a, b) => b.compareTo(a));
  return [for (final n in nums.take(30)) (number: n, title: found[n]!)];
}

/// 网站作者扩展资料：所属组织、置顶仓库、贡献总数。
({List<String> orgs, List<String> pinned, int contributions})
parseWebProfileExtras(String html, {required String login}) {
  final orgs = <String>[];
  for (final m in RegExp(r'href="/orgs/([A-Za-z0-9_.-]+)"').allMatches(html)) {
    if (!orgs.contains(m.group(1))) orgs.add(m.group(1)!);
  }
  final pinned = <String>[];
  for (final m in RegExp(
    'href="/${RegExp.escape(login)}/([A-Za-z0-9_.-]+)"',
    caseSensitive: false,
  ).allMatches(html)) {
    final name = m.group(1)!;
    if (!pinned.contains(name)) pinned.add(name);
  }
  return (
    orgs: orgs.take(10).toList(),
    pinned: pinned.take(6).toList(),
    contributions: _countNear(html, [
      'contributions in the last year',
      'contributions',
    ]),
  );
}

/// 网站结构化模型（与 API 模型同构映射）：网站解析先落
/// 本模型（字段名对齐 GitHub API），再映射为程序内
/// [Repo]，API 路与网站路产出同形、上层无感知来源。
class WebRepoData {
  const WebRepoData({
    required this.fullName,
    this.description = '',
    this.ownerAvatarUrl = '',
    this.stargazersCount = 0,
    this.forksCount = 0,
    this.openIssuesCount = 0,
    this.language = '',
    this.licenseName = '',
    this.topics = const [],
    this.commitsCount = 0,
    this.branchesCount = 0,
    this.tagsCount = 0,
    this.releasesCount = 0,
    this.contributorsCount = 0,
    this.watchersCount = 0,
  });
  final String fullName;
  final String description;
  final String ownerAvatarUrl;
  final int stargazersCount;
  final int forksCount;
  final int openIssuesCount;
  final String language;
  final String licenseName;
  final List<String> topics;
  final int commitsCount;
  final int branchesCount;
  final int tagsCount;
  final int releasesCount;
  final int contributorsCount;
  final int watchersCount;

  Map<String, Object?> toApiJson() => {
    'full_name': fullName,
    'name': fullName.split('/').last,
    'owner': {'login': fullName.split('/').first, 'avatar_url': ownerAvatarUrl},
    'description': description,
    'html_url': 'https://github.com/$fullName',
    'stargazers_count': stargazersCount,
    'forks_count': forksCount,
    'open_issues_count': openIssuesCount,
    'language': language,
    'license': {'name': licenseName},
    'topics': topics,
  };

  Repo toRepo() => Repo(
    name: fullName.split('/').last,
    fullName: fullName,
    ownerLogin: fullName.split('/').first,
    ownerAvatar: ownerAvatarUrl,
    description: description,
    htmlUrl: 'https://github.com/$fullName',
    stars: stargazersCount,
    forks: forksCount,
    openIssues: openIssuesCount,
    language: language,
    licenseName: licenseName,
    topics: topics,
    installerUnknown: true,
  );
}

/// 网站仓库页 -> 结构化模型（详情+统计一次解析）。
WebRepoData? parseWebRepoData(
  String html, {
  required String owner,
  required String name,
}) {
  final detail = parseWebRepoDetail(html, owner: owner, name: name);
  if (detail == null) return null;
  final stats = parseWebRepoStats(html);
  return WebRepoData(
    fullName: detail.fullName,
    description: detail.description,
    ownerAvatarUrl: detail.ownerAvatar,
    stargazersCount: detail.stars,
    forksCount: detail.forks,
    openIssuesCount: detail.openIssues,
    language: detail.language,
    licenseName: detail.licenseName,
    topics: detail.topics,
    commitsCount: stats.commits,
    branchesCount: stats.branches,
    tagsCount: stats.tags,
    releasesCount: stats.releases,
    contributorsCount: stats.contributors,
    watchersCount: stats.watching,
  );
}
