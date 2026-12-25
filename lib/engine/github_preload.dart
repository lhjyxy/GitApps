// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置浏览器 GitHub 常用位置预下载目录：启动后后台串行预热
/// 这些页面的外壳资源（github.githubassets.com 的 CSS/JS 等
/// 不可变静态资源进 WebView 共享缓存），之后打开内置浏览器
/// 只需把页面内容加载到相应位置，网速极差时外壳先就位、
/// 内容随后补齐，而不是整页白等。登录态 Cookie 与正式
/// 浏览器共用（同一 WebView 存储），预热不产生新登录。
library;

/// 常用位置：首页/探索/趋势/通知/资料设置/登录/开发者主页/
/// GitApps 仓库与发布页；已登录再加本人主页与本人仓库列表。
/// 只认 github.com 站内 https 路径，原生侧另有同口径白名单。
List<String> commonGithubPreloadUrls({String login = ''}) {
  final urls = <String>[
    'https://github.com/',
    'https://github.com/explore',
    'https://github.com/trending',
    'https://github.com/notifications',
    'https://github.com/settings/profile',
    'https://github.com/login',
    'https://github.com/lhjyxy',
    'https://github.com/lhjyxy/GitApps',
    'https://github.com/lhjyxy/GitApps/releases',
  ];
  final user = login.trim();
  if (user.isNotEmpty && RegExp(r'^[A-Za-z0-9-]+$').hasMatch(user)) {
    urls.add('https://github.com/$user');
    urls.add('https://github.com/$user?tab=repositories');
    urls.add('https://github.com/$user?tab=stars');
  }
  return urls.toSet().toList();
}

/// 预热地址校验（与原生同口径）：仅 https://github.com 站内，
/// 拒绝用户信息/端口/仿冒主机，防预热被当任意地址下载器。
bool isGithubPreloadUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return uri.scheme == 'https' &&
      uri.host.toLowerCase() == 'github.com' &&
      uri.userInfo.isEmpty &&
      !uri.hasPort;
}
