// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// beta13 找茬报告 P1-3/P1-4/P1-9 回归：
// - P1-3 WebView 页内跳转凭据路径改回 github.com 直连
//   （Dart 纯逻辑与原生 WebViewPlatformView.kt 同口径）；
// - P1-4 beta9 迁移重开线路在更新引导页一次性明示；
// - P1-9 登录轮询失败跟随 device code 过期、退避合理。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
  });

  group('P1-3 镜像域名凭据路径改直连', () {
    test('整站镜像相对跳转凭据路径全部改回官方并保留 query', () {
      final accel = Accelerator.instance;
      for (final path in [
        '/login',
        '/login/device',
        '/session',
        '/settings',
        '/settings/security',
        '/join',
        '/join/plan',
        '/password_reset',
        '/signup',
        '/logout',
      ]) {
        expect(
          accel.credentialDirectUrl('https://kkgithub.com$path'),
          'https://github.com$path',
          reason: path,
        );
        expect(
          accel.credentialDirectUrl('https://githubfast.com$path'),
          'https://github.com$path',
          reason: path,
        );
      }
      expect(
        accel.credentialDirectUrl(
          'https://bgithub.xyz/login?return_to=%2Fsettings',
        ),
        'https://github.com/login?return_to=%2Fsettings',
      );
      // 组织设置同样是账号级凭据页。
      expect(
        accel.credentialDirectUrl('https://kkgithub.com/orgs/acme/settings'),
        'https://github.com/orgs/acme/settings',
      );
    });

    test('普通页内跳转与无关站点同名路径不误拦', () {
      final accel = Accelerator.instance;
      for (final url in [
        // 镜像上普通仓库/用户页，含仓库名叫 login/settings。
        'https://kkgithub.com/lhjyxy/GitApps',
        'https://kkgithub.com/lhjyxy/login',
        'https://kkgithub.com/someone/settings',
        'https://kkgithub.com/explore',
        // 无关站点自己的登录/设置页绝不劫持到 GitHub。
        'https://www.coolapk.com/login',
        'https://example.com/settings',
        'https://example.com/join',
        // 已在官方直连不重复改写。
        'https://github.com/login',
        'https://github.com/settings/profile',
      ]) {
        expect(accel.credentialDirectUrl(url), isNull, reason: url);
      }
    });

    test('{url} 代理内嵌官方地址与相对凭据路径都改直连', () {
      final accel = Accelerator.instance;
      expect(
        accel.credentialDirectUrl(
          'https://gh-proxy.org/https://github.com/login/device',
        ),
        'https://github.com/login/device',
      );
      expect(
        accel.credentialDirectUrl('https://gh-proxy.org/session'),
        'https://github.com/session',
      );
      // 代理普通仓库页不误拦。
      expect(
        accel.credentialDirectUrl(
          'https://gh-proxy.org/https://github.com/lhjyxy/GitApps',
        ),
        isNull,
      );
    });

    test('编码/重复斜杠/回溯绕过被归一后仍拦截', () {
      final accel = Accelerator.instance;
      expect(
        accel.credentialDirectUrl('https://kkgithub.com/%6cogin'),
        'https://github.com/login',
      );
      expect(
        accel.credentialDirectUrl('https://kkgithub.com//login'),
        'https://github.com/login',
      );
      expect(
        accel.credentialDirectUrl('https://kkgithub.com/x/../session'),
        'https://github.com/session',
      );
      expect(Accelerator.isCredentialWebPath('/LOGIN/Device'), isTrue);
      expect(Accelerator.isCredentialWebPath('/owner/login'), isFalse);
    });

    test('自填线路域名与模板前缀纳入拦截表', () {
      Accelerator.instance.configure(
        const AccelConfig(
          enabled: true,
          mode: accelModeFull,
          customTemplate: 'https://proxy.example.com/gh/{path}',
        ),
      );
      final accel = Accelerator.instance;
      expect(
        accel.webMirrorSpecs(),
        contains(const WebMirrorSpec(host: 'proxy.example.com', prefix: '/gh')),
      );
      expect(
        accel.credentialDirectUrl('https://proxy.example.com/gh/login'),
        'https://github.com/login',
      );
      // 相对跳转丢掉前缀落到域名根同样拦截。
      expect(
        accel.credentialDirectUrl('https://proxy.example.com/login'),
        'https://github.com/login',
      );
      // 前缀下普通仓库页不误拦。
      expect(
        accel.credentialDirectUrl(
          'https://proxy.example.com/gh/lhjyxy/GitApps',
        ),
        isNull,
      );
    });

    test('凭据 POST 拦截后改走官方 GET 页（本体不经镜像不重放）', () {
      expect(Accelerator.credentialPostDirectPath('/session'), '/login');
      expect(
        Accelerator.credentialPostDirectPath('/sessions/two-factor'),
        '/login',
      );
      expect(Accelerator.credentialPostDirectPath('/logout'), '/');
      expect(
        Accelerator.credentialPostDirectPath('/settings/security'),
        '/settings/security',
      );
    });

    test('入口 webUrl 凭据页不改写、普通页仍加速', () {
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      for (final url in [
        'https://github.com/join',
        'https://github.com/password_reset',
        'https://github.com/settings/security',
      ]) {
        expect(Accelerator.instance.webUrl(url), url, reason: url);
      }
      // Windows 定版：普通页保留镜像改写加速（凭据页永不改写）。
      expect(
        Accelerator.instance.webUrl('https://github.com/lhjyxy/GitApps'),
        'https://githubfast.com/lhjyxy/GitApps',
      );
    });
  });

  group('P1-4 迁移重开一次性明示', () {
    test('旧存档缺标记待明示，全新安装不打扰，已看过不再弹', () {
      // beta9 时代存档（有设置、无明示标记）：更新引导要明示。
      final old = AppSettings.fromJson({
        'accelPoolV2Applied': true,
        'accelPoolV3Applied': true,
        'mirrorDisabled': <String>[],
      });
      expect(old.accelReopenNoticeShown, isFalse);
      expect(
        shouldShowAccelReopenNotice(old, onboardingForUpdate: true),
        isTrue,
      );
      // 非更新引导（手动重看）不弹。
      expect(
        shouldShowAccelReopenNotice(old, onboardingForUpdate: false),
        isFalse,
      );
      // 全新安装空存档不打扰。
      final fresh = AppSettings.fromJson(const {});
      expect(fresh.accelReopenNoticeShown, isTrue);
      expect(
        shouldShowAccelReopenNotice(fresh, onboardingForUpdate: true),
        isFalse,
      );
      // 完成/跳过落标记后持久化往返不再弹。
      old.accelReopenNoticeShown = true;
      final back = AppSettings.fromJson(old.toJson());
      expect(back.accelReopenNoticeShown, isTrue);
      expect(
        shouldShowAccelReopenNotice(back, onboardingForUpdate: true),
        isFalse,
      );
    });
  });

  group('P1-9 登录轮询跟随码过期', () {
    test('退避先逐通道试一轮再逐轮翻倍封顶 60 秒', () {
      int backoff(int failures, {int base = 5, int channels = 3}) =>
          deviceFlowFailureBackoffInterval(
            baseInterval: base,
            consecutiveFailures: failures,
            channelCount: channels,
          );
      expect(backoff(0), 5);
      // 第一轮每个通道都在基线间隔试一次。
      expect([backoff(1), backoff(2), backoff(3)], [5, 5, 5]);
      expect([backoff(4), backoff(5), backoff(6)], [10, 10, 10]);
      expect(backoff(7), 15);
      expect(backoff(10), 15);
      expect(backoff(13), 15);
      // 21 次失败（旧上限）远未放弃，间隔封顶继续重试。
      expect(backoff(21), 15);
      expect(backoff(100), 15);
      // slow_down 基线更大时退避不低于基线。
      expect(backoff(1, base: 30), 30);
      expect(backoff(4, base: 30), 30);
    });

    test('等待夹到过期时刻，过期才停', () {
      final now = DateTime(2026, 12, 25, 18);
      // 码还有 15 分钟：按间隔等。
      expect(
        deviceFlowPollWait(
          intervalSeconds: 5,
          now: now,
          deadline: now.add(const Duration(seconds: 900)),
        ),
        const Duration(seconds: 5),
      );
      // 退避间隔超过剩余有效期：只等到过期，不越过。
      expect(
        deviceFlowPollWait(
          intervalSeconds: 60,
          now: now,
          deadline: now.add(const Duration(seconds: 20)),
        ),
        const Duration(seconds: 20),
      );
      // 已过期零等待，调用方报过期停轮询。
      expect(
        deviceFlowPollWait(
          intervalSeconds: 5,
          now: now,
          deadline: now.subtract(const Duration(seconds: 1)),
        ),
        Duration.zero,
      );
    });
  });
}
