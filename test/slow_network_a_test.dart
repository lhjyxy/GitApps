// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 慢网 A 档回归：共享连接池/错误体排空、
// （匿名 GET 延迟竞速在 slow_network_race_test.dart
// 假时钟组：testWidgets 绑定会 mock HttpClient，与本文件
// 真实 HttpServer 用例不能同文件）、
// 单线 8 秒/总截止 30 秒、测死排除/未测至多 1 条、
// 探针三档排序与启动 Top8、UA beta24。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';

Mirror _mirror(String id) =>
    Mirror(id: id, name: id, urlTemplate: 'https://$id.example/{url}');

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
    routeLatencyMs.clear();
    routeLatencyAtMs.clear();
  });

  group('预算与竞速常量', () {
    test('单线 8 秒、总截止 30 秒、hedge 1.4 秒、最多 3 在途', () {
      expect(apiRouteBudgetCap, const Duration(seconds: 8));
      expect(apiTotalDeadline, const Duration(seconds: 30));
      expect(apiHedgeDelay, const Duration(milliseconds: 1400));
      expect(apiMaxRoutesInFlight, 3);
      expect(startupProbeTopN, 8);
      expect(routeProbeConcurrency, 3);
      // 小改进 104：429 恒限流；403 只有带限流头才算，
      // 权限型 403 不冒充限流。
      expect(isRateLimitedResponse(429), isTrue);
      expect(isRateLimitedResponse(403), isFalse);
      expect(isRateLimitedResponse(403, remaining: '0'), isTrue);
      expect(isRateLimitedResponse(403, remaining: '37'), isFalse);
      expect(isRateLimitedResponse(403, retryAfter: '60'), isTrue);
      expect(isRateLimitedResponse(404), isFalse);
      expect(isRateLimitedResponse(500), isFalse);
    });

    test('UA 已升 beta33 且探针 UA 与 Api 同值', () {
      expect(Api.userAgent, 'GitApps/1.8.0.7 (Windows)');
      expect(routeProbeUserAgent, Api.userAgent);
    });
  });

  group('延迟三档排序防冻结', () {
    test('测通按延迟 < 未测 < 测失败，同档保原序', () {
      routeLatencyMs.addAll({
        'slow_ok': 900,
        'fast_ok': 100,
        'dead_a': -1,
        'dead_b': -1,
      });
      final sorted = sortMirrorsByLatency([
        _mirror('dead_a'),
        _mirror('unmeasured_a'),
        _mirror('slow_ok'),
        _mirror('dead_b'),
        _mirror('fast_ok'),
        _mirror('unmeasured_b'),
      ]);
      expect(sorted.map((m) => m.id).toList(), [
        'fast_ok',
        'slow_ok',
        'unmeasured_a',
        'unmeasured_b',
        'dead_a',
        'dead_b',
      ]);
      expect(routeLatencyTier(0), 0);
      expect(routeLatencyTier(null), 1);
      expect(routeLatencyTier(-1), 2);
    });

    test('启动探针 Top8 三档截取，full 全量原样', () {
      final mirrors = [for (var i = 0; i < 12; i++) _mirror('m$i')];
      // m0..m3 测通（延迟递增），m4..m7 未测，m8..m11 测死。
      for (var i = 0; i < 4; i++) {
        routeLatencyMs['m$i'] = 100 * (i + 1);
      }
      for (var i = 8; i < 12; i++) {
        routeLatencyMs['m$i'] = -1;
      }
      final startup = startupProbeMirrors(mirrors);
      expect(startup.map((m) => m.id).toList(), [
        'm0',
        'm1',
        'm2',
        'm3',
        'm4',
        'm5',
        'm6',
        'm7',
      ]);
      expect(startupProbeMirrors(mirrors, full: true).length, 12);
    });
  });

  group('apiAttemptOrder 测死排除/未测至多 1 条', () {
    test('死线不进名单、未测只留 1 条、直连测死不垫底', () {
      Accelerator.instance.configure(
        AccelConfig(
          enabled: true,
          mirrorOrder: defaultMirrorOrder,
          mirrorDisabled: defaultMirrorDisabled,
          routeOrder: defaultAccelRouteOrder(defaultMirrorOrder),
          routeDisabled: defaultAccelRouteDisabled,
        ),
      );
      routeLatencyMs.addAll({
        'direct': -1, // 直连已知测死：不垫底占预算。
        'edgeone_gh_proxy_org': 100, // 首选。
        'gh_proxy_org': -1, // 已知测死：排除。
        'hk_gh_proxy_org': 200,
        'gh_proxy_com': 300,
        // cdn_gh_proxy_org 等其余未测：至多留 1 条（cdn 先到）。
      });
      final order = Accelerator.instance.apiAttemptOrder();
      expect(order.map((r) => r.id).toList(), [
        'edgeone_gh_proxy_org',
        'hk_gh_proxy_org',
        'gh_proxy_com',
        'cdn_gh_proxy_org',
      ]);
      expect(order.any((r) => accelLatencyOf(r.id) == -1), isFalse);
      expect(
        order.where((r) => accelLatencyOf(r.id) == null).length,
        lessThanOrEqualTo(1),
      );
    });

    test('直连未测/测通时仍垫底', () {
      Accelerator.instance.configure(
        AccelConfig(
          enabled: true,
          mirrorOrder: defaultMirrorOrder,
          mirrorDisabled: defaultMirrorDisabled,
          routeOrder: defaultAccelRouteOrder(defaultMirrorOrder),
          routeDisabled: defaultAccelRouteDisabled,
        ),
      );
      routeLatencyMs['edgeone_gh_proxy_org'] = 100;
      final order = Accelerator.instance.apiAttemptOrder();
      expect(order.first.id, 'edgeone_gh_proxy_org');
      expect(order.last.isDirect, isTrue);
    });
  });

  group('httpGetTextCapped 共享池与取消', () {
    test('小错误体排空后按状态码报错，后续请求照常', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/missing') {
          req.response.statusCode = 404;
          req.response.write('{"message":"Not Found"}');
        } else {
          req.response.write('{"ok":true}');
        }
        await req.response.close();
      });
      await expectLater(
        httpGetTextCapped(
          'http://127.0.0.1:${server.port}/missing',
          timeout: const Duration(seconds: 5),
        ),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
      expect(
        await httpGetTextCapped(
          'http://127.0.0.1:${server.port}/ok',
          timeout: const Duration(seconds: 5),
        ),
        '{"ok":true}',
      );
    });

    test('已取消令牌不发请求直接报错', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var hits = 0;
      server.listen((req) async {
        hits++;
        req.response.write('{}');
        await req.response.close();
      });
      final token = HttpCancelToken()..cancel();
      await expectLater(
        httpGetTextCapped(
          'http://127.0.0.1:${server.port}/ok',
          timeout: const Duration(seconds: 5),
          cancelToken: token,
        ),
        throwsA(isA<ApiException>()),
      );
      expect(hits, 0);
    });
  });
}
