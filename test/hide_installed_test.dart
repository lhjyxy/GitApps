// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('隐藏已安装两开关默认关、单独持久化', () {
    final fresh = AppSettings();
    expect(fresh.hideInstalledHome, isFalse);
    expect(fresh.hideInstalledSearch, isFalse);

    final homeOnly = AppSettings.fromJson({'hideInstalledHome': true});
    expect(homeOnly.hideInstalledHome, isTrue);
    expect(homeOnly.hideInstalledSearch, isFalse);

    final roundTrip = AppSettings.fromJson(
      AppSettings(hideInstalledSearch: true).toJson(),
    );
    expect(roundTrip.hideInstalledHome, isFalse);
    expect(roundTrip.hideInstalledSearch, isTrue);
  });
}
