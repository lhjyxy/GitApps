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
    return (
      kind: GithubLinkKind.web,
      value: uri.replace(scheme: 'https').toString(),
    );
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
  return (
    kind: GithubLinkKind.web,
    value: uri.replace(scheme: 'https').toString(),
  );
}

/// 分享进来的文本先分流（小改进 175）：从浏览器/聊天软件
/// 分享 GitHub 链接到 GitApps 时，Manifest 的 text/plain
/// 入口会把它当线路配置导入预览（仓库链接甚至会被纯文本
/// 模板解析成镜像前缀）。文本里有 GitHub 链接、且不像
/// 线路配置（JSON/含 {url} 等占位符/多行模板）时，返回
/// 抽出的链接走深链分流；像配置的返回 null 照常进导入
/// 预览。分享文案常带标题行（「标题\n链接」），故不要求
/// 全文只有链接；但多行里只要有一行像模板就按配置处理，
/// 不抢真配置。
String? sharedTextGithubUrl(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  // 配置特征：JSON 起头、format 标记、模板占位符。
  if (text.startsWith('{') || text.startsWith('[')) return null;
  if (text.contains('gitapps-route-config')) return null;
  if (RegExp(r'\{(url|owner|repo|path)\}').hasMatch(text)) return null;
  final lines = text
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  // 多行且每行都是 URL = 纯文本模板列表（配置），不抢。
  if (lines.length > 1 &&
      lines.every((e) => e.startsWith('http://') || e.startsWith('https://'))) {
    return null;
  }
  final match = RegExp(
    r'https?://[^\s<>\x22\x27）】]+',
    caseSensitive: false,
  ).firstMatch(text);
  if (match == null) return null;
  var url = match.group(0)!;
  url = url.replaceAll(RegExp(r'[.,;:!?]+$'), '');
  // 只认 GitHub 相关域名；普通 https 前缀可能是镜像模板
  // 分享，留给配置导入，不误抢。
  return classifyGithubLink(url) == null ? null : url;
}

/// 作者/组织主页链接解析：github.com/owner（可带
/// ?tab=repositories 等尾巴）、github.com/orgs/NAME、
/// github.com/users/NAME 返回作者名；仓库链接与保留
/// 路径返回 null（仓库走 parseRepoLink）。
String? parseOwnerLink(String raw) {
  final text = raw.trim();
  if (text.isEmpty || parseRepoLink(text) != null) return null;
  final link = classifyGithubLink(
    text.startsWith('http') ? text : 'https://$text',
  );
  if (link?.kind == GithubLinkKind.owner) return link!.value;
  final uri = Uri.tryParse(text.startsWith('http') ? text : 'https://$text');
  if (uri == null ||
      !(uri.host.toLowerCase() == 'github.com' ||
          uri.host.toLowerCase() == 'www.github.com') ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  final seg = uri.pathSegments.where((e) => e.isNotEmpty).toList();
  if (seg.length == 2 && (seg[0] == 'orgs' || seg[0] == 'users')) {
    final name = seg[1];
    if (RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$').hasMatch(name)) {
      return name;
    }
  }
  return null;
}

/// Windows 任务栏跳转列表任务路由：原生把 `--tab=name` 规范成
/// `gitapps://tab/name` 送进来（冷启动 initialUrl 与热转发
/// incomingUrl 同路）。返回主界面标签下标（0 发现/1 搜索/
/// 2 应用库/4 设置，与 main.dart titles 同序），非任务路由或
/// 未知标签返回 null，调用方继续走普通链接分类不误拦。
int? jumpListTabIndex(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || uri.scheme != 'gitapps' || uri.host != 'tab') {
    return null;
  }
  final name = uri.pathSegments.where((e) => e.isNotEmpty).firstOrNull;
  return switch (name) {
    'discover' => 0,
    'search' => 1,
    'library' => 2,
    'settings' => 4,
    _ => null,
  };
}
