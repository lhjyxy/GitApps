// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 预览版5引擎同步A 回归：多账号索引/分键、单通道粘性轮询、
// slow_down/退避/过期夹紧、线路复核、凭据路径不走加速、
// 扩池迁移保留手动关闭、downloadPlatform 默认 iOS 持久化、
// 灵动岛默认关保留。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/update_logic.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
    GithubAuth.instance.debugAuthRouteUsed = null;
    mirrorLatencyMs.clear();
  });

  group('多账号索引与分键 Token', () {
    test('解析去重并规范 active，坏数据不崩', () {
      final parsed = parseGithubAccounts({
        'active': 'Bob',
        'accounts': [
          {'login': 'alice', 'name': 'Alice'},
          {'login': 'bob', 'name': 'Bob'},
          {'login': 'ALICE', 'name': 'dup'},
          {'login': ''},
          'bad',
        ],
      });
      expect(parsed.accounts.map((a) => a.login), ['alice', 'bob']);
      expect(parsed.active, 'bob');
      expect(parseGithubAccounts(const {}).accounts, isEmpty);
      expect(parseGithubAccounts(const {'accounts': 'x'}).active, '');
    });

    test('upsert 更新并置前，不丢其它账号', () {
      const a = GithubUser(login: 'alice', name: 'A');
      const b = GithubUser(login: 'bob', name: 'B');
      final next = upsertGithubAccount([
        a,
        b,
      ], const GithubUser(login: 'BOB', name: 'B2'));
      expect(next.map((u) => u.login), ['BOB', 'alice']);
      expect(next.first.name, 'B2');
    });

    test('Token 存储键按账号隔离且清洗', () {
      expect(githubTokenStorageKey('Alice'), 'github_token_alice');
      expect(githubTokenStorageKey('a/b c'), 'github_token_a-b-c');
      expect(
        githubTokenStorageKey('alice'),
        isNot(githubTokenStorageKey('bob')),
      );
    });

    test('同号添加检测大小写不敏感', () {
      const accounts = [GithubUser(login: 'alice'), GithubUser(login: 'Bob')];
      expect(githubAccountAlreadyExists(accounts, 'ALICE'), isTrue);
      expect(githubAccountAlreadyExists(accounts, 'bob'), isTrue);
      expect(githubAccountAlreadyExists(accounts, ' carol '), isFalse);
      expect(githubAccountAlreadyExists(accounts, ''), isFalse);
    });
  });

  group('单通道粘性轮询', () {
    test('胜出线路在前，后备只有两种直连，不轮换其它线路', () {
      expect(deviceFlowPollChannelOrder(deviceFlowChannelRoute), [
        deviceFlowChannelRoute,
        deviceFlowChannelDirect,
        deviceFlowChannelDoh,
      ]);
      expect(deviceFlowPollChannelOrder(deviceFlowChannelDirect), [
        deviceFlowChannelDirect,
        deviceFlowChannelDoh,
      ]);
      expect(deviceFlowPollChannelOrder(deviceFlowChannelDoh), [
        deviceFlowChannelDoh,
        deviceFlowChannelDirect,
      ]);
      expect(deviceFlowPollChannelOrder('bogus'), [
        deviceFlowChannelDirect,
        deviceFlowChannelDoh,
      ]);
    });

    test('网络失败串行轮换下一通道并循环', () {
      final order = deviceFlowPollChannelOrder(deviceFlowChannelRoute);
      var channel = order.first;
      final seen = <String>[channel];
      for (var i = 0; i < 3; i++) {
        channel = nextDeviceFlowPollChannel(order, channel);
        seen.add(channel);
      }
      expect(seen, [
        deviceFlowChannelRoute,
        deviceFlowChannelDirect,
        deviceFlowChannelDoh,
        deviceFlowChannelRoute,
      ]);
    });

    test('会话默认直连粘性，胜出线路写入会话', () {
      const plain = DeviceFlowSession(
        deviceCode: 'd',
        userCode: 'ABCD-1234',
        verificationUri: 'https://github.com/login/device',
        expiresIn: 900,
        interval: 5,
      );
      expect(plain.pollChannel, deviceFlowChannelDirect);
      expect(plain.pollRoute, isNull);
      const route = AccelRoute(
        id: 'r1',
        name: 'r1',
        template: 'https://example.com/{url}',
        uses: {AccelUse.auth},
      );
      const sticky = DeviceFlowSession(
        deviceCode: 'd',
        userCode: 'ABCD-1234',
        verificationUri: 'https://github.com/login/device',
        expiresIn: 900,
        interval: 5,
        pollChannel: deviceFlowChannelRoute,
        pollRoute: route,
      );
      expect(sticky.pollChannel, deviceFlowChannelRoute);
      expect(sticky.pollRoute?.id, 'r1');
    });

    test('严格胜出判据：代理 error 不算赢', () {
      expect(
        isValidDeviceFlowResponse({
          'device_code': 'd',
          'user_code': 'u',
        }, start: true),
        isTrue,
      );
      expect(
        isValidDeviceFlowResponse({'error': 'not found'}, start: true),
        isFalse,
      );
      expect(
        isValidDeviceFlowResponse({'access_token': 't'}, start: false),
        isTrue,
      );
      expect(
        isValidDeviceFlowResponse({'error': 'proxy_error'}, start: false),
        isFalse,
      );
    });
  });

  group('slow_down / 退避 / 过期夹紧', () {
    test('slow_down 读应答 interval，缺失才加 5，夹 1..60', () {
      expect(deviceFlowSlowDownInterval(current: 5, responseInterval: 10), 10);
      expect(
        deviceFlowSlowDownInterval(current: 5, responseInterval: '12'),
        12,
      );
      expect(
        deviceFlowSlowDownInterval(current: 5, responseInterval: null),
        10,
      );
      expect(deviceFlowSlowDownInterval(current: 5, responseInterval: 999), 60);
    });

    test('失败退避先逐通道试一轮再逐轮翻倍，上限 60', () {
      int backoff(int failures) => deviceFlowFailureBackoffInterval(
        baseInterval: 5,
        consecutiveFailures: failures,
        channelCount: 3,
      );
      expect(backoff(0), 5);
      expect(backoff(1), 5);
      expect(backoff(3), 5);
      expect(backoff(4), 10);
      expect(backoff(7), 20);
      expect(backoff(100), 60);
    });

    test('等待夹到过期时刻，已过期零等待', () {
      final now = DateTime(2026, 12, 25, 12);
      expect(
        deviceFlowPollWait(
          intervalSeconds: 30,
          now: now,
          deadline: now.add(const Duration(seconds: 8)),
        ),
        const Duration(seconds: 8),
      );
      expect(
        deviceFlowPollWait(
          intervalSeconds: 5,
          now: now,
          deadline: now.add(const Duration(minutes: 5)),
        ),
        const Duration(seconds: 5),
      );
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

  group('凭据路径不走加速', () {
    test('全部加速档 verificationUrl 与 webUrl 凭据页不改写', () {
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      const session = DeviceFlowSession(
        deviceCode: 'd',
        userCode: 'ABCD-1234',
        verificationUri: 'https://github.com/login/device',
        expiresIn: 900,
        interval: 5,
      );
      expect(
        GithubAuth.instance.verificationUrl(session),
        'https://github.com/login/device',
      );
      for (final url in [
        'https://github.com/login',
        'https://github.com/login/device',
        'https://github.com/session',
        'https://github.com/settings/profile',
        'https://github.com/orgs/acme/settings',
      ]) {
        expect(Accelerator.instance.webUrl(url), url, reason: url);
      }
      expect(
        Accelerator.instance.webUrl('https://github.com/lhjyxy/GitApps'),
        isNot('https://github.com/lhjyxy/GitApps'),
      );
    });

    test('镜像域名下凭据路径改回官方直连，无关站点不误拦', () {
      final accel = Accelerator.instance;
      expect(
        accel.credentialDirectUrl('https://kkgithub.com/login'),
        'https://github.com/login',
      );
      expect(
        accel.credentialDirectUrl(
          'https://gh-proxy.org/https://github.com/login/device',
        ),
        'https://github.com/login/device',
      );
      expect(
        accel.credentialDirectUrl('https://kkgithub.com/orgs/acme/settings'),
        'https://github.com/orgs/acme/settings',
      );
      for (final url in [
        'https://kkgithub.com/lhjyxy/GitApps',
        'https://kkgithub.com/lhjyxy/login',
        'https://www.coolapk.com/login',
        'https://github.com/login',
      ]) {
        expect(accel.credentialDirectUrl(url), isNull, reason: url);
      }
      expect(Accelerator.credentialPostDirectPath('/session'), '/login');
      expect(Accelerator.credentialPostDirectPath('/logout'), '/');
      expect(Accelerator.isCredentialWebPath('/%6cogin/device'), isTrue);
      expect(Accelerator.isCredentialWebPath('/lhjyxy/login'), isFalse);
    });

    test('手动直连时登录线路与网页重写都不走加速', () {
      final accel = Accelerator.instance;
      accel.configure(
        const AccelConfig(
          enabled: true,
          mode: accelModeFull,
          manualRouteId: 'direct',
        ),
      );
      expect(accel.authAttemptRoutes(), isEmpty);
      expect(
        accel.webUrl('https://github.com/login/device'),
        'https://github.com/login/device',
      );
    });
  });

  group('线路复核 revalidateAuthRoute', () {
    AccelRoute pickRoute() {
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      return Accelerator.instance.authAttemptRoutes().first;
    }

    test('切安全档/关加速后缓存立即失效', () {
      GithubAuth.instance.debugAuthRouteUsed = pickRoute();
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeSafe),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);
      GithubAuth.instance.debugAuthRouteUsed = pickRoute();
      Accelerator.instance.configure(const AccelConfig());
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);
    });

    test('禁用胜出线路/手动直连/镜像层禁用后缓存失效', () {
      final route = pickRoute();
      GithubAuth.instance.debugAuthRouteUsed = route;
      Accelerator.instance.configure(
        AccelConfig(
          enabled: true,
          mode: accelModeFull,
          routeDisabled: [route.id],
        ),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);

      GithubAuth.instance.debugAuthRouteUsed = pickRoute();
      Accelerator.instance.configure(
        const AccelConfig(
          enabled: true,
          mode: accelModeFull,
          manualRouteId: 'direct',
        ),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);

      GithubAuth.instance.debugAuthRouteUsed = pickRoute();
      Accelerator.instance.configure(
        AccelConfig(
          enabled: true,
          mode: accelModeFull,
          mirrorDisabled: [route.id],
        ),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);
    });

    test('自填线路地址变更后旧胜出结论作废', () {
      Accelerator.instance.configure(
        const AccelConfig(
          enabled: true,
          mode: accelModeFull,
          customTemplate: 'https://a.example.com/{url}',
        ),
      );
      final custom = Accelerator.instance.routes().firstWhere(
        (r) => r.id == 'custom',
      );
      expect(Accelerator.instance.revalidateAuthRoute(custom)?.id, 'custom');
      Accelerator.instance.configure(
        const AccelConfig(
          enabled: true,
          mode: accelModeFull,
          customTemplate: 'https://b.example.com/{url}',
        ),
      );
      expect(Accelerator.instance.revalidateAuthRoute(custom), isNull);
    });

    test('延迟单一数据源：加速表与镜像表同一对象', () {
      expect(identical(accelLatencyMs, mirrorLatencyMs), isTrue);
      accelLatencyMs['gh_proxy_org'] = 123;
      expect(mirrorLatencyMs['gh_proxy_org'], 123);
      expect(accelLatencyOf('gh_proxy_org'), 123);
    });
  });

  group('扩池迁移保留用户手动关闭', () {
    test('只开启新增默认开且无手动关闭记录的条目', () {
      expect(
        reopenDefaultOpenOnly(
          disabled: ['a', 'b', 'c'],
          userDisabled: ['b'],
          defaultDisabled: ['c'],
        ),
        ['b', 'c'],
      );
    });

    test('老用户迁移保留关闭名单（含镜像池），只补标记且幂等', () {
      final defaultOpenMirror = builtinMirrors
          .firstWhere((m) => m.defaultEnabled)
          .id;
      final s = AppSettings.fromJson({
        'mirrorDisabled': [...defaultMirrorDisabled, defaultOpenMirror],
        'accelRouteDisabled': [...defaultAccelRouteDisabled, 'gh_proxy_org'],
      });
      expect(s.accelPoolV3Applied, isFalse);
      expect(
        migrateAccelPoolPreservingUserClosed(s, hadStoredSettings: true),
        isTrue,
      );
      expect(s.accelPoolV3Applied, isTrue);
      expect(s.accelPoolV2Applied, isTrue);
      expect(s.mirrorDisabled, contains(defaultOpenMirror));
      expect(s.accelRouteDisabled, contains('gh_proxy_org'));
      expect(s.mirrorUserDisabled, contains(defaultOpenMirror));
      expect(s.accelRouteUserDisabled, contains('gh_proxy_org'));
      expect(
        migrateAccelPoolPreservingUserClosed(s, hadStoredSettings: true),
        isFalse,
      );
      final back = AppSettings.fromJson(s.toJson());
      expect(back.accelPoolV3Applied, isTrue);
      expect(back.mirrorUserDisabled, contains(defaultOpenMirror));
      expect(back.accelRouteUserDisabled, contains('gh_proxy_org'));
    });

    test('全新安装只补标记，默认开启口径不变', () {
      final s = AppSettings.fromJson(const {});
      migrateAccelPoolPreservingUserClosed(s, hadStoredSettings: false);
      expect(s.accelPoolV3Applied, isTrue);
      expect(s.mirrorDisabled, defaultMirrorDisabled);
      expect(s.accelRouteDisabled, defaultAccelRouteDisabled);
      expect(s.mirrorUserDisabled, isEmpty);
      expect(s.accelRouteUserDisabled, isEmpty);
    });
  });

  group('downloadPlatform 默认 iOS 持久化', () {
    test('构造/缺字段/坏值都默认 iOS，灵动岛默认关', () {
      expect(AppSettings().downloadPlatform, DownloadPlatform.ios);
      expect(
        AppSettings.fromJson(const {}).downloadPlatform,
        DownloadPlatform.ios,
      );
      expect(
        AppSettings.fromJson(const {'downloadPlatform': 'bogus'})
            .downloadPlatform,
        DownloadPlatform.ios,
      );
      expect(AppSettings().liveActivities, isFalse);
      expect(AppSettings.fromJson(const {}).liveActivities, isFalse);
    });

    test('用户选其它系统持久化往返保留', () {
      final s = AppSettings()..downloadPlatform = DownloadPlatform.android;
      expect(s.toJson()['downloadPlatform'], 'android');
      expect(
        AppSettings.fromJson(s.toJson()).downloadPlatform,
        DownloadPlatform.android,
      );
      expect(
        DownloadPlatform.fromId('harmony-next'),
        DownloadPlatform.harmonyNext,
      );
      expect(DownloadPlatform.ios.label, contains('IPA'));
    });
  });
}
