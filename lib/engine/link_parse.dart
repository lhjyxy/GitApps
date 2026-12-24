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
    r'(?:^|[\s(<\[【（])(?:https?://)?(?:www\.)?github\.com/([A-Za-z0-9][A-Za-z0-9-]*)/([A-Za-z0-9_.-]+)',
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
  if (repo.startsWith('.') || repo.startsWith('-') || repo.endsWith('.')) {
    return null;
  }
  if (!RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(repo)) return null;
  return (owner: owner, repo: repo);
}
