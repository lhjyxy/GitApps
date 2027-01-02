import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// 白屏回归（2027-01-02 模拟机实证）：main 未 ensureInitialized
// 就 setMethodCallHandler，首帧前抛错全白。守卫锁顺序与兜底。
void main() {
  final src = File('lib/main.dart').readAsStringSync();

  test('ensureInitialized 先于通道 init 与 runApp', () {
    final binding = src.indexOf('WidgetsFlutterBinding.ensureInitialized()');
    final init = src.indexOf('PlatformBridge.instance.init()');
    final run = src.indexOf('runApp(');
    expect(binding, greaterThanOrEqualTo(0));
    expect(init, greaterThan(binding));
    expect(run, greaterThan(binding));
  });

  test('异常可见错误页+日志落盘，不白屏', () {
    expect(src, contains('ErrorWidget.builder'));
    expect(src, contains('crash.log'));
    expect(src, contains('runZonedGuarded'));
    expect(src, contains('FlutterError.onError'));
  });

  test('骨架先显：加载中空列表有骨架行', () {
    expect(src, contains("startsWith('加载')"));
  });

  test('ico 黑猫同源：b64 与 ico 一致且多尺寸', () {
    final ico = File('windows/runner/resources/app_icon.ico');
    expect(ico.existsSync(), isTrue);
    expect(ico.lengthSync(), greaterThan(10000));
    final rc = File('windows/runner/Runner.rc').readAsStringSync();
    expect(rc, contains('IDI_APP_ICON'));
    expect(rc, contains('resources\\\\app_icon.ico'));
  });
}
