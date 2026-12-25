// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    Accelerator.instance.configure(const AccelConfig());
  });

  test('默认开+全部加速，持久化往返，恢复默认回开+全部加速', () {
    final s = AppSettings();
    expect(s.accelEnabled, isTrue);
    expect(s.accelMode, accelModeFull);
    expect(s.accelFullAck, isTrue);
    expect(s.accelDefaultApplied, isTrue);
    s.accelCustomTemplate = 'https://example.com/{url}';
    final back = AppSettings.fromJson(s.toJson());
    expect(back.accelEnabled, isTrue);
    expect(back.accelMode, accelModeFull);
    expect(back.accelCustomTemplate, 'https://example.com/{url}');
    // 引导页/设置里关掉后持久化，默认值不顶回。
    back.accelEnabled = false;
    back.accelMode = accelModeSafe;
    back.accelFullAck = false;
    final off = AppSettings.fromJson(back.toJson());
    expect(off.accelEnabled, isFalse);
    expect(off.accelMode, accelModeSafe);
    off.resetPersonalization();
    expect(off.accelEnabled, isTrue);
    expect(off.accelMode, accelModeFull);
    expect(off.accelFullAck, isTrue);
  });

  test('旧数据缺加速字段按默认开+全部加速，迁移标记待补', () {
    final s = AppSettings.fromJson(const {});
    expect(s.accelEnabled, isTrue);
    expect(s.accelMode, accelModeFull);
    expect(s.accelFullAck, isTrue);
    // 老用户文件无迁移标记：load 时一次性迁到开+全局并落标记。
    expect(s.accelDefaultApplied, isFalse);
  });

  test('全部加速无风险确认标记不生效（导入/手改绕不过）', () {
    final s = AppSettings.fromJson({
      'accelEnabled': true,
      'accelMode': 'full',
      'accelFullAck': false,
    });
    expect(s.accelMode, accelModeSafe);
  });

  test('安全档登录/Token 不走加速：auth 候选为空，网页直连', () {
    Accelerator.instance.configure(
      const AccelConfig(enabled: true, mode: accelModeSafe),
    );
    expect(Accelerator.instance.authAttemptRoutes(), isEmpty);
    expect(
      Accelerator.instance.webUrl('https://github.com/login/device'),
      'https://github.com/login/device',
    );
    Accelerator.instance.configure(const AccelConfig());
    expect(Accelerator.instance.selected(AccelUse.api).isDirect, isTrue);
    expect(Accelerator.instance.apiAttemptOrder().length, 1);
  });

  test('全部加速才有登录尝试候选，下载镜像不冒充登录', () {
    Accelerator.instance.configure(
      const AccelConfig(enabled: true, mode: accelModeFull, routeDisabled: []),
    );
    final auth = Accelerator.instance.authAttemptRoutes();
    expect(auth, isNotEmpty);
    // 未填地址的需注册服务不参与选线。
    expect(auth.where((r) => r.requiresRegistration), isEmpty);
    // 整站镜像可尝试网页登录。
    expect(
      Accelerator.instance
          .routes()
          .where((r) => r.id == 'kkgithub')
          .first
          .supports(AccelUse.auth),
      isTrue,
    );
    // API 专用镜像不作下载/登录用途。
    final hackclub = Accelerator.instance
        .routes()
        .where((r) => r.id == 'hackclub_api')
        .first;
    expect(hackclub.supports(AccelUse.download), isFalse);
    expect(hackclub.supports(AccelUse.auth), isFalse);
  });

  test('选线含直连：直连够快优先直连，直连失败选线路', () {
    final accel = Accelerator.instance;
    accel.configure(const AccelConfig(enabled: true));
    final pool = accel.routes();
    final fast = accel.select(
      AccelUse.api,
      pool: pool,
      latencies: {'direct': 300, 'edgeone_gh_proxy_org': 280},
    );
    expect(fast.isDirect, isTrue);
    final slow = accel.select(
      AccelUse.api,
      pool: pool,
      latencies: {'direct': 2000, 'edgeone_gh_proxy_org': 280},
    );
    expect(slow.id, 'edgeone_gh_proxy_org');
    final dead = accel.select(
      AccelUse.api,
      pool: pool,
      latencies: {'direct': -1, 'gh_proxy_org': 500},
    );
    expect(dead.id, 'gh_proxy_org');
  });

  test('默认优先级免注册稳定组在前、需注册在后，不稳定默认关', () {
    final order = defaultAccelRouteOrder(const []);
    final firstReg = order.indexWhere(
      (id) => accelServices.any((s) => s.id == id),
    );
    expect(order.first, accelStableRouteIds.first);
    expect(firstReg, greaterThan(accelStableRouteIds.length));
    for (final id in accelStableRouteIds) {
      expect(defaultAccelRouteDisabled.contains(id), isFalse, reason: id);
      expect(order.indexOf(id), lessThan(firstReg), reason: id);
    }
    // 实测不稳定的默认关闭。
    expect(defaultAccelRouteDisabled, isNot(contains('ghproxy_vip'))); // 扩池核实后默认开
    expect(defaultAccelRouteDisabled, isNot(contains('ghproxy_net')));
    final s = AppSettings();
    expect(s.accelRouteDisabled, isNot(contains('ghproxy_vip')));
    expect(s.accelRouteOrder.first, accelStableRouteIds.first);
  });

  test('选线尊重用户优先级：需注册线路不只因延迟顶到前面', () {
    final accel = Accelerator.instance;
    accel.configure(
      const AccelConfig(
        enabled: true,
        mode: accelModeFull,
        routeDisabled: [],
        serviceAddresses: {'cloud_function': 'https://fn.example.com/{url}'},
      ),
    );
    final pool = accel.routes();
    // 免注册 600ms vs 需注册 400ms：同等可用选免注册。
    final chosen = accel.select(
      AccelUse.api,
      pool: pool,
      latencies: {
        'direct': -1,
        'edgeone_gh_proxy_org': 600,
        'cloud_function': 400,
      },
    );
    expect(chosen.id, 'edgeone_gh_proxy_org');
    // 免注册明显更慢时才让需注册顶上。
    final chosen2 = accel.select(
      AccelUse.api,
      pool: pool,
      latencies: {
        'direct': -1,
        'edgeone_gh_proxy_org': 3000,
        'cloud_function': 400,
      },
    );
    expect(chosen2.id, 'cloud_function');
  });

  test('自填地址只认 https，raw CDN 只改写 raw 地址', () {
    expect(isValidAccelTemplate('https://example.com/{url}'), isTrue);
    expect(isValidAccelTemplate('http://example.com/{url}'), isFalse);
    expect(isValidAccelTemplate('https://user:pw@example.com/{url}'), isFalse);
    final jsdelivr = Accelerator.instance
        .routes()
        .where((r) => r.id == 'jsdelivr')
        .first;
    expect(
      jsdelivr.apply('https://raw.githubusercontent.com/a/b/main/x.png'),
      'https://cdn.jsdelivr.net/gh/a/b@main/x.png',
    );
    expect(jsdelivr.supports(AccelUse.download), isFalse);
    expect(jsdelivr.supports(AccelUse.auth), isFalse);
  });
}
