import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('预加载默认开启、1 页', () {
    final s = AppSettings();
    expect(s.preloadEnabled, isTrue);
    expect(s.preloadPages, 1);
  });

  test('预加载设置 JSON 往返持久化', () {
    final s = AppSettings(preloadEnabled: false, preloadPages: 3);
    final back = AppSettings.fromJson(s.toJson());
    expect(back.preloadEnabled, isFalse);
    expect(back.preloadPages, 3);
  });

  test('预加载页数读回钳制 1~3，旧存档缺字段走默认', () {
    expect(AppSettings.fromJson({'preloadPages': 99}).preloadPages, 3);
    expect(AppSettings.fromJson({'preloadPages': 0}).preloadPages, 1);
    final old = AppSettings.fromJson({});
    expect(old.preloadEnabled, isTrue);
    expect(old.preloadPages, 1);
  });
}
