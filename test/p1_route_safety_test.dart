// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 找茬报告 P1-1..P1-5 回归：API 真截止/body 上限、授权页
// 直连、登录缓存线路失效、延迟单一数据源、扩池迁移不
// 重开用户手动关闭的线路。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
    GithubAuth.instance.debugAuthRouteUsed = null;
    routeLatencyMs.clear();
    routeLatencyAtMs.clear();
  });

  group('P1-1 API 真截止', () {
    test('单线路预算三者取最小，总截止剩余非正为零', () {
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: const Duration(seconds: 30),
        ),
        apiRouteBudgetCap,
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 8),
          remain: const Duration(seconds: 30),
        ),
        const Duration(seconds: 8),
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: const Duration(seconds: 3),
        ),
        const Duration(seconds: 3),
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: Duration.zero,
        ),
        Duration.zero,
      );
      // 慢网 A 档：单线预算 8 秒、总截止 30 秒。
      expect(apiRouteBudgetCap, const Duration(seconds: 8));
      expect(apiTotalDeadline, const Duration(seconds: 30));
      expect(apiMaxBodyBytes, 32 * 1024 * 1024);
    });

    test('慢滴 body 在总预算内真截止，不三阶段叠加', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.headers.contentType = ContentType.json;
        // 每 200ms 滴一小块、总共滴 5 秒：旧实现读 body 阶段
        // 独占一份 timeout 会等满，这里总预算 600ms 必须掐断。
        for (var i = 0; i < 25; i++) {
          try {
            req.response.write('x');
            await req.response.flush();
          } catch (_) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        await req.response.close();
      });
      final sw = Stopwatch()..start();
      await expectLater(
        httpGetTextCapped(
          'http://127.0.0.1:${server.port}/slow',
          timeout: const Duration(milliseconds: 600),
        ),
        throwsA(isA<ApiException>()),
      );
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(2500));
    });

    test('body 超上限报错（换线口径 statusCode=0），正常 body 照常返回', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/big') {
          req.response.write('x' * 4096);
        } else {
          req.response.write('{"ok":true}');
        }
        await req.response.close();
      });
      await expectLater(
        httpGetTextCapped(
          'http://127.0.0.1:${server.port}/big',
          timeout: const Duration(seconds: 5),
          maxBytes: 1024,
        ),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 0),
        ),
      );
      expect(
        await httpGetTextCapped(
          'http://127.0.0.1:${server.port}/ok',
          timeout: const Duration(seconds: 5),
          maxBytes: 1024,
        ),
        '{"ok":true}',
      );
    });

    test('非 2xx 按状态码报错，大错误页 abort 不拖时间', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = 404;
        req.response.write('x' * 100000);
        await req.response.close();
      });
      await expectLater(
        httpGetTextCapped(
          'http://127.0.0.1:${server.port}/missing',
          timeout: const Duration(seconds: 5),
          maxBytes: 1024,
        ),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  });

  group('P1-2 授权页永远直连', () {
    test('全部加速档 verificationUrl 不改写，webUrl 凭据页不改写', () {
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
        'https://github.com/login/device?user_code=ABCD-1234', // 预填码，仍官方直连不改写域名
      );
      for (final url in [
        'https://github.com/login',
        'https://github.com/login/device',
        'https://github.com/session',
        'https://github.com/settings',
        'https://github.com/settings/profile',
        'https://github.com/settings/security',
      ]) {
        expect(Accelerator.instance.webUrl(url), url, reason: url);
      }
      // Windows 定版：普通页保留镜像改写加速，凭据页永不改写；
      // 数据兜底多线尝试（直连垫底）替代安卓本地拦截模板。
      expect(
        Accelerator.instance.webUrl('https://github.com/lhjyxy/GitApps'),
        'https://githubfast.com/lhjyxy/GitApps',
      );
      final attempts = Accelerator.instance.dataWebAttemptUrls(
        'https://github.com/lhjyxy/GitApps',
      );
      expect(attempts.length, greaterThan(1));
      expect(attempts.last, 'https://github.com/lhjyxy/GitApps');
    });

    test('披露文案明示申请码/轮询经运营方、授权页直连、安全档直连', () {
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      final full = GithubAuth.scopeDescription;
      expect(full, contains('运营方'));
      expect(full, contains('授权页'));
      expect(full, contains('直连 GitHub 官方地址'));
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeSafe),
      );
      final safe = GithubAuth.scopeDescription;
      expect(safe, contains('全部直连'));
      expect(safe, contains('不经任何加速线路'));
    });
  });

  group('P1-3 登录缓存线路随配置失效', () {
    AccelRoute pickRoute() {
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      return Accelerator.instance.authAttemptRoutes().first;
    }

    test('切安全档/关加速后缓存立即失效', () {
      final route = pickRoute();
      GithubAuth.instance.debugAuthRouteUsed = route;
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeSafe),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);

      GithubAuth.instance.debugAuthRouteUsed = pickRoute();
      Accelerator.instance.configure(const AccelConfig());
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);
    });

    test('禁用胜出线路/手动直连/手动指定其它线路后缓存失效', () {
      final route = pickRoute();
      final other = Accelerator.instance.authAttemptRoutes().firstWhere(
        (r) => r.id != route.id,
      );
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

      GithubAuth.instance.debugAuthRouteUsed = route;
      Accelerator.instance.configure(
        AccelConfig(
          enabled: true,
          mode: accelModeFull,
          manualRouteId: other.id,
        ),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed, isNull);
    });

    test('镜像层禁用胜出线路同样失效；配置无关变化保留缓存', () {
      final route = pickRoute();
      GithubAuth.instance.debugAuthRouteUsed = route;
      // 无关变化（顺序调整）不误杀仍可用的胜出线路。
      Accelerator.instance.configure(
        const AccelConfig(enabled: true, mode: accelModeFull),
      );
      expect(GithubAuth.instance.debugAuthRouteUsed?.id, route.id);
      // 镜像层关掉该线路（下载/搜索池同源）即失效。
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
  });

  group('P1-4 延迟单一数据源', () {
    test('镜像表与加速表是同一对象，写一处另一处即时可见', () {
      expect(identical(mirrorLatencyMs, routeLatencyMs), isTrue);
      expect(identical(accelLatencyMs, routeLatencyMs), isTrue);
      recordRouteLatency('gh_proxy_org', 123, atMs: 1000);
      expect(mirrorLatencyMs['gh_proxy_org'], 123);
      expect(accelLatencyOf('gh_proxy_org'), 123);
    });

    test('恢复旧快照不盖新测值，落盘带时刻往返', () {
      recordRouteLatency('gh_proxy_org', 100, atMs: 2000);
      // 无时刻的旧文件值视为最旧，不得覆盖本轮新值。
      restoreRouteLatencyJson({'gh_proxy_org': 999});
      expect(routeLatencyMs['gh_proxy_org'], 100);
      // 时刻更新的快照才可覆盖。
      restoreRouteLatencyJson({
        'gh_proxy_org': 80,
        '_at': {'gh_proxy_org': 3000},
      });
      expect(routeLatencyMs['gh_proxy_org'], 80);
      final json = routeLatencyToJson();
      expect(json['gh_proxy_org'], 80);
      expect((json['_at'] as Map)['gh_proxy_org'], 3000);
    });
  });

  group('P1-5 扩池迁移不重开用户关闭的线路', () {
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

    test('老用户迁移保留关闭名单（含下载/搜索镜像池），只补标记', () {
      // 构造老用户：默认开线路被关着（无法区分旧默认/手动），
      // 默认关线路也关着；迁移后一个都不许被静默重开。
      final defaultOpenMirror = builtinMirrors
          .firstWhere((m) => m.defaultEnabled)
          .id;
      final s = AppSettings.fromJson({
        'mirrorDisabled': [...defaultMirrorDisabled, defaultOpenMirror],
        'accelRouteDisabled': [...defaultAccelRouteDisabled, 'gh_proxy_org'],
      });
      expect(s.accelPoolV3Applied, isFalse);
      final changed = migrateAccelPoolPreservingUserClosed(
        s,
        hadStoredSettings: true,
      );
      expect(changed, isTrue);
      expect(s.accelPoolV3Applied, isTrue);
      expect(s.accelPoolV2Applied, isTrue);
      expect(s.mirrorDisabled, contains(defaultOpenMirror));
      expect(s.accelRouteDisabled, contains('gh_proxy_org'));
      // 保守记为手动关闭，后续迁移永不重开。
      expect(s.mirrorUserDisabled, contains(defaultOpenMirror));
      expect(s.accelRouteUserDisabled, contains('gh_proxy_org'));
      // 幂等：再迁不改动。
      expect(
        migrateAccelPoolPreservingUserClosed(s, hadStoredSettings: true),
        isFalse,
      );
      // 持久化往返保留手动关闭名单与标记。
      final back = AppSettings.fromJson(s.toJson());
      expect(back.accelPoolV3Applied, isTrue);
      expect(back.mirrorUserDisabled, contains(defaultOpenMirror));
      expect(back.accelRouteUserDisabled, contains('gh_proxy_org'));
      expect(back.mirrorDisabled, contains(defaultOpenMirror));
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
}
