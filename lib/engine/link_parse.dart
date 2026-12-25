// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 仓库链接解析：容忍 https 前缀、/releases 等尾随路径、.git 后缀。
/// 主机锚定防仿冒：只认行首/空白/括号后的 github.com（可带 www.），
/// evilgithub.com、github.com.evil.com、evil.com/github.com/...、
/// github.com@evil.com 一律不认；owner/repo 拒绝 .. 穿越段。
library;

/// 解析成功返回 (owner, repo)，失败返回 null。
({String owner, String repo})? parseRepoLink(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  // 从粘贴的整段文字里抽第一个真 github 链接（主机锚定）。
  final urlMatch = RegExp(
    r'(?:^|[\s(<\[【（\x22\x27：:])(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)',
    caseSensitive: false,
  ).firstMatch(text);
  String owner;
  String repo;
  if (urlMatch != null) {
    owner = urlMatch.group(1)!;
    repo = urlMatch.group(2)!;
  } else {
    final short = RegExp(r'^([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)$')
        .firstMatch(text);
    if (short == null) return null;
    owner = short.group(1)!;
    repo = short.group(2)!;
  }
  if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);
  // 尾随标点（粘贴句子时常见）。
  repo = repo.replaceAll(RegExp(r'[.,;:!?）】]+$'), '');
  const reserved = {
    'settings',
    'marketplace',
    'explore',
    'topics',
    'trending',
    'collections',
    'sponsors',
    'features',
    'pricing',
    'login',
    'join',
    'search',
    'notifications',
    'orgs',
    'users',
    'about',
    'apps',
  };
  if (owner.isEmpty || repo.isEmpty) return null;
  if (reserved.contains(owner.toLowerCase())) return null;
  if (!RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$').hasMatch(owner)) {
    return null;
  }
  // repo：拒绝 . / .. / 含 .. / 首尾点，避免路径穿越与畸形段。
  if (repo == '.' || repo == '..' || repo.contains('..')) return null;
  if ((repo.startsWith('.') && repo != '.github') ||
      repo.startsWith('-') ||
      repo.endsWith('.')) {
    return null;
  }
  if (!RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(repo)) return null;
  return (owner: owner, repo: repo);
}

/// 外部打开的 GitHub 链接分类：仓库直达详情、作者直达其仓库搜索、
/// 搜索/主题直达搜索页，其余 GitHub 页面走应用内浏览器，不报解析失败。
enum GithubLinkKind { repo, owner, search, topic, web }

/// Manifest 里声明的全部 GitHub 相关域名（能添加的全加），
/// 与原生 isGithubWebUrl 同口径。*.github.io 为 Pages 站点，
/// *.github.dev / *.githubusercontent.com 为通配子域名。
const githubLinkHosts = {
  'github.com',
  'www.github.com',
  'gist.github.com',
  'api.github.com',
  'docs.github.com',
  'support.github.com',
  'community.github.com',
  'education.github.com',
  'resources.github.com',
  'redirect.github.com',
  'codeload.github.com',
  'raw.githubusercontent.com',
  'objects.githubusercontent.com',
  'user-images.githubusercontent.com',
  'private-user-images.githubusercontent.com',
  'media.githubusercontent.com',
  'camo.githubusercontent.com',
  'github.io',
  'github.dev',
  'github.blog',
  'avatars.githubusercontent.com',
  'uploads.github.com',
  'desktop.github.com',
  'status.github.com',
  'githubstatus.com',
  'raw.github.com',
  'gist.githubusercontent.com',
  'cloud.githubusercontent.com',
  'viewscreen.githubusercontent.com',
  'github.githubassets.com',
  'enterprise.github.com',
  'training.github.com',
  'lab.github.com',
  'opensource.github.com',
  'socialimpact.github.com',
  'shop.github.com',
  'pages.github.com',
  'git.io',
};

bool isGithubLinkHost(String host) {
  final h = host.toLowerCase();
  return githubLinkHosts.contains(h) ||
      h.endsWith('.github.io') ||
      h.endsWith('.github.dev') ||
      h.endsWith('.githubusercontent.com');
}

({GithubLinkKind kind, String value})? classifyGithubLink(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      !(uri.scheme == 'https' || uri.scheme == 'http') ||
      !isGithubLinkHost(uri.host) ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort) {
    return null;
  }
  final host = uri.host.toLowerCase();
  final segments = uri.pathSegments.where((e) => e.isNotEmpty).toList();
  // raw/codeload 路径同为 owner/repo/...，直达仓库详情。
  if ((host == 'raw.githubusercontent.com' || host == 'codeload.github.com') &&
      segments.length >= 2) {
    final repo = parseRepoLink('github.com/${segments[0]}/${segments[1]}');
    if (repo != null) {
      return (kind: GithubLinkKind.repo, value: '${repo.owner}/${repo.repo}');
    }
  }
  // 主站以外域名（gist/docs/Pages 等）一律应用内打开，不误判仓库。
  if (host != 'github.com' && host != 'www.github.com') {
    return (kind: GithubLinkKind.web, value: uri.toString());
  }
  if (segments.length >= 2 && segments[0] == 'topics') {
    return (kind: GithubLinkKind.topic, value: segments[1]);
  }
  if (segments.length == 1 && segments[0] == 'search') {
    final q = uri.queryParameters['q']?.trim() ?? '';
    if (q.isNotEmpty) return (kind: GithubLinkKind.search, value: q);
  }
  final repo = parseRepoLink(raw);
  if (repo != null) {
    return (kind: GithubLinkKind.repo, value: '${repo.owner}/${repo.repo}');
  }
  const reserved = {
    'settings',
    'marketplace',
    'explore',
    'topics',
    'trending',
    'collections',
    'sponsors',
    'features',
    'pricing',
    'login',
    'join',
    'search',
    'notifications',
    'orgs',
    'users',
    'about',
    'apps',
    'new',
    'codespaces',
    'issues',
    'pulls',
  };
  if (segments.length == 1 &&
      !reserved.contains(segments[0].toLowerCase()) &&
      RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$')
          .hasMatch(segments[0])) {
    return (kind: GithubLinkKind.owner, value: segments[0]);
  }
  return (kind: GithubLinkKind.web, value: uri.toString());
}

/// 应用自身深链（gitapps://）与外部文件（file:// .ipa/.tipa/.json）
/// 分类。未知 scheme/未知路径返回 null，调用方静默忽略，
/// 不落「链接解析失败」。
enum AppDeepLinkKind {
  home,
  search,
  repo,
  checkUpdates,
  renew,
  ipaFile,
  jsonFile,
}

({AppDeepLinkKind kind, String value})? parseAppDeepLink(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'file') {
    final path = uri.toFilePath();
    final lower = path.toLowerCase();
    if (lower.endsWith('.ipa') || lower.endsWith('.tipa')) {
      return (kind: AppDeepLinkKind.ipaFile, value: path);
    }
    if (lower.endsWith('.json')) {
      return (kind: AppDeepLinkKind.jsonFile, value: path);
    }
    return null;
  }
  if (scheme != 'gitapps') return null;
  // gitapps://search?q= 的 host 是动作名；gitapps:///search 亦认。
  final segments = <String>[
    if (uri.host.isNotEmpty) uri.host.toLowerCase(),
    ...uri.pathSegments.where((e) => e.isNotEmpty),
  ];
  if (segments.isEmpty) return (kind: AppDeepLinkKind.home, value: '');
  switch (segments.first) {
    case 'home':
    case 'shared':
      return (kind: AppDeepLinkKind.home, value: '');
    case 'search':
      final q = uri.queryParameters['q']?.trim() ?? '';
      return (kind: AppDeepLinkKind.search, value: q);
    case 'repo':
      if (segments.length >= 3) {
        // Spotlight 标识形如 repo:owner/name，剥前缀再解析。
        final owner = segments[1].startsWith('repo:')
            ? segments[1].substring(5)
            : segments[1];
        final repo = parseRepoLink('$owner/${segments[2]}');
        if (repo != null) {
          return (
            kind: AppDeepLinkKind.repo,
            value: '${repo.owner}/${repo.repo}',
          );
        }
      }
      // Spotlight id 形如 repo:owner/name 时 segments 只有一段带冒号。
      return null;
    case 'check-updates':
      return (kind: AppDeepLinkKind.checkUpdates, value: '');
    case 'renew':
      return (kind: AppDeepLinkKind.renew, value: '');
    default:
      return null;
  }
}
