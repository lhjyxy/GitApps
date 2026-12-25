// GitApps · 作者 lhjyxy99（雪鉴憬潜）
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/github_preload.dart';

void main() {
  test('常用位置目录全是 github.com 站内 https', () {
    final urls = commonGithubPreloadUrls();
    expect(urls, contains('https://github.com/'));
    expect(urls, contains('https://github.com/notifications'));
    expect(urls, contains('https://github.com/settings/profile'));
    expect(urls, contains('https://github.com/lhjyxy/GitApps/releases'));
    expect(urls.every(isGithubPreloadUrl), isTrue);
    expect(urls.toSet().length, urls.length);
  });

  test('已登录加本人主页/仓库/星标，非法登录名不拼', () {
    final urls = commonGithubPreloadUrls(login: 'lhjyxy');
    expect(urls, contains('https://github.com/lhjyxy?tab=repositories'));
    expect(urls, contains('https://github.com/lhjyxy?tab=stars'));
    final bad = commonGithubPreloadUrls(login: '../evil');
    expect(bad.any((u) => u.contains('evil')), isFalse);
  });

  test('预热校验拒绝仿冒主机/端口/用户信息/http', () {
    expect(isGithubPreloadUrl('https://github.com.evil.com/'), isFalse);
    expect(isGithubPreloadUrl('https://github.com:8443/'), isFalse);
    expect(isGithubPreloadUrl('https://user@github.com/'), isFalse);
    expect(isGithubPreloadUrl('http://github.com/'), isFalse);
    expect(isGithubPreloadUrl('https://api.github.com/'), isFalse);
  });
}
