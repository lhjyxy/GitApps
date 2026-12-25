// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/l10n.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
  });

  test('DoH 应答只收合法 A 记录，去重并忽略 CNAME/坏数据', () {
    final ips = parseDohAnswers({
      'Answer': [
        {'type': 5, 'data': 'github.com.'},
        {'type': 1, 'data': '140.82.121.4'},
        {'type': 1, 'data': '140.82.121.4'},
        {'type': 1, 'data': '999.1.1.1'},
        {'type': 1, 'data': 'not-an-ip'},
        {'type': 28, 'data': '::1'},
      ],
    });
    expect(ips, ['140.82.121.4']);
    expect(parseDohAnswers(null), isEmpty);
    expect(parseDohAnswers({'Answer': 'x'}), isEmpty);
  });

  test('全部加速登录码直接走加速器：候选含通用代理多线路竞速', () {
    Accelerator.instance.configure(
      const AccelConfig(enabled: true, mode: accelModeFull, routeDisabled: []),
    );
    final auth = Accelerator.instance.authAttemptRoutes();
    expect(auth, isNotEmpty);
    // lhj 定版直接走加速器：{url} 通用代理参与竞速，
    // 个别线路重定向/挂住会在竞速中被判失败由其它线路顶上。
    expect(auth.where((r) => r.template.contains('{url}')), isNotEmpty);
    // raw CDN 改写不了 github.com 登录地址，不参与。
    expect(auth.map((r) => r.id), isNot(contains('jsdelivr')));
    expect(auth.map((r) => r.id), isNot(contains('statically')));
  });
}
