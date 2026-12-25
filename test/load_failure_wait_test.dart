// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('加载失败等待默认 5 秒，持久化且钳制 0~30', () {
    expect(AppSettings().loadFailureWaitSeconds, 5);
    expect(AppSettings.fromJson(const {}).loadFailureWaitSeconds, 5);
    final custom = AppSettings(loadFailureWaitSeconds: 8);
    expect(AppSettings.fromJson(custom.toJson()).loadFailureWaitSeconds, 8);
    expect(
      AppSettings.fromJson(const {'loadFailureWaitSeconds': 99})
          .loadFailureWaitSeconds,
      30,
    );
    expect(
      AppSettings.fromJson(const {'loadFailureWaitSeconds': -1})
          .loadFailureWaitSeconds,
      0,
    );
  });

  test('瞬时失败在等待窗口内自动重试，成功不报失败', () async {
    var attempts = 0;
    final result = await withLoadFailureGrace(
      () async {
        attempts++;
        if (attempts < 3) throw ApiException('HandshakeException');
        return 'ok';
      },
      wait: const Duration(milliseconds: 500),
      initialRetryDelay: const Duration(milliseconds: 10),
    );
    expect(result, 'ok');
    expect(attempts, 3);
  });

  test('一直失败时等满窗口才抛错', () async {
    var attempts = 0;
    final watch = Stopwatch()..start();
    await expectLater(
      withLoadFailureGrace(
        () async {
          attempts++;
          throw ApiException('网络连接失败');
        },
        wait: const Duration(milliseconds: 140),
        initialRetryDelay: const Duration(milliseconds: 20),
      ),
      throwsA(isA<ApiException>()),
    );
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(135));
    expect(attempts, greaterThan(1));
  });

  test('404 等确定性失败立即报，不白等不重试', () async {
    var attempts = 0;
    final watch = Stopwatch()..start();
    await expectLater(
      withLoadFailureGrace(() async {
        attempts++;
        throw ApiException('没有找到对应内容', statusCode: 404);
      }, wait: const Duration(seconds: 5)),
      throwsA(isA<ApiException>()),
    );
    expect(attempts, 1);
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test('等待设为 0 时失败立即抛出', () async {
    var attempts = 0;
    await expectLater(
      withLoadFailureGrace(() async {
        attempts++;
        throw ApiException('网络连接失败');
      }, wait: Duration.zero),
      throwsA(isA<ApiException>()),
    );
    expect(attempts, 1);
  });
}
