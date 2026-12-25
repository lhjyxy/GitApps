// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 外链白名单回归：酷安「在酷安App内打开」深链放行，
// 仿冒主机/任意 intent 组件/危险 scheme 仍拦截。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/platform.dart';

void main() {
  group('酷安深链放行', () {
    test('coolmarket 站内路径', () {
      for (final url in [
        'coolmarket://www.coolapk.com/u/42280439',
        'coolmarket://coolapk.com/feed/123',
        'coolmarket:/u/42280439',
      ]) {
        expect(PlatformBridge.isCoolapkDeepLink(url), isTrue, reason: url);
        expect(PlatformBridge.isSafeExternalUrl(url), isTrue, reason: url);
      }
    });
    test('intent 包装的酷安深链 iOS 不放行', () {
      const url =
          'intent://www.coolapk.com/u/42280439#Intent;'
          'scheme=coolmarket;package=com.coolapk.market;'
          'S.browser_fallback_url=https%3A%2F%2Fwww.coolapk.com%2Fu%2F42280439;end';
      expect(PlatformBridge.isCoolapkDeepLink(url), isFalse);
      expect(PlatformBridge.isSafeExternalUrl(url), isFalse);
    });
  });

  group('仿冒与危险外链仍拦截', () {
    test('仿冒主机/用户信息/端口', () {
      for (final url in [
        'coolmarket://www.coolapk.com.evil.com/u/1',
        'coolmarket://evil.com/u/1',
        'coolmarket://www.coolapk.com@evil.com/u/1',
        'coolmarket://www.coolapk.com:8080/u/1',
        'coolmarket://www.coolapk.com/',
      ]) {
        expect(PlatformBridge.isSafeExternalUrl(url), isFalse, reason: url);
      }
    });
    test('intent 包名不符或带组件/extras', () {
      for (final url in [
        'intent://www.coolapk.com/u/1#Intent;scheme=coolmarket;'
            'package=com.evil.app;end',
        'intent://www.coolapk.com/u/1#Intent;scheme=coolmarket;'
            'package=com.coolapk.market;'
            'component=com.coolapk.market/.MainActivity;end',
        'intent://www.coolapk.com/u/1#Intent;scheme=https;'
            'package=com.coolapk.market;end',
        'intent://evil.com/u/1#Intent;scheme=coolmarket;'
            'package=com.coolapk.market;end',
      ]) {
        expect(PlatformBridge.isSafeExternalUrl(url), isFalse, reason: url);
      }
    });
    test('危险 scheme 不放行', () {
      for (final url in [
        'file:///etc/passwd',
        'content://com.example/data',
        'javascript:alert(1)',
        'data:text/html,hi',
        'mqqapi://card/show_pslcard?uin=1',
      ]) {
        expect(PlatformBridge.isSafeExternalUrl(url), isFalse, reason: url);
      }
    });
    test('原有白名单不回退', () {
      expect(
        PlatformBridge.isSafeExternalUrl('https://github.com/a/b'),
        isTrue,
      );
      expect(PlatformBridge.isSafeExternalUrl('tel:10086'), isTrue);
      expect(PlatformBridge.isSafeExternalUrl('mailto:a@b.com'), isTrue);
    });
  });

  group('GitHub 链接默认打开分类', () {
    test('仓库/作者/搜索/主题/其他页面各直达', () {
      expect(
        classifyGithubLink('https://www.github.com/lhjyxy/GitApps/releases')
            ?.kind,
        GithubLinkKind.repo,
      );
      expect(classifyGithubLink('https://github.com/lhjyxy')?.value, 'lhjyxy');
      expect(
        classifyGithubLink('https://github.com/search?q=termux')?.value,
        'termux',
      );
      expect(
        classifyGithubLink('https://github.com/topics/flutter')?.kind,
        GithubLinkKind.topic,
      );
      expect(
        classifyGithubLink('https://github.com/trending')?.kind,
        GithubLinkKind.web,
      );
    });
    test('能添加的域名全认：raw/codeload 直达仓库，其余应用内打开', () {
      expect(
        classifyGithubLink(
          'https://raw.githubusercontent.com/lhjyxy/GitApps/main/README.md',
        )?.value,
        'lhjyxy/GitApps',
      );
      expect(
        classifyGithubLink(
          'https://codeload.github.com/lhjyxy/GitApps/zip/refs/heads/main',
        )?.kind,
        GithubLinkKind.repo,
      );
      for (final url in [
        'https://gist.github.com/lhjyxy/abc123',
        'https://docs.github.com/en/actions',
        'https://api.github.com/repos/lhjyxy/GitApps',
        'https://lhjyxy.github.io/GitApps/',
        'https://github.io/',
        'https://objects.githubusercontent.com/x/y.ipa',
        'https://github.dev/lhjyxy/GitApps',
      ]) {
        expect(classifyGithubLink(url)?.kind, GithubLinkKind.web, reason: url);
      }
      for (final url in [
        'https://avatars.githubusercontent.com/u/1',
        'https://uploads.github.com/x',
        'https://desktop.github.com/',
        'https://githubstatus.com/',
        'https://git.io/abc',
        'https://foo-123.app.github.dev/',
        'https://something.githubusercontent.com/x.png',
      ]) {
        expect(classifyGithubLink(url)?.kind, GithubLinkKind.web, reason: url);
      }
      expect(isGithubLinkHost('evilgithub.io'), isFalse);
      expect(isGithubLinkHost('github.io.evil.com'), isFalse);
      expect(isGithubLinkHost('evilgithub.dev'), isFalse);
      expect(isGithubLinkHost('github.dev.evil.com'), isFalse);
      expect(isGithubLinkHost('evilgithubusercontent.com'), isFalse);
      expect(isGithubLinkHost('githubusercontent.com.evil.com'), isFalse);
    });
    test('仿冒主机/用户信息/端口不认', () {
      for (final url in [
        'https://github.com.evil.com/a/b',
        'https://github.com@evil.com/a/b',
        'https://github.com:8080/a/b',
      ]) {
        expect(classifyGithubLink(url), isNull, reason: url);
      }
    });
  });
}
