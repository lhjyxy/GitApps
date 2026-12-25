// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 标签栏显示模式回归：默认全关、旧数据关、互斥归一、文字口径。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('标签栏显示模式默认全关，旧数据无字段也全关', () {
    final fresh = AppSettings();
    expect(fresh.tabBarSelectedLabelOnly, isFalse);
    expect(fresh.tabBarIconOnly, isFalse);
    expect(fresh.tabBarAutoCollapse, isFalse);
    expect(fresh.tabBarCompact, isFalse);
    final old = AppSettings.fromJson({});
    expect(old.tabBarSelectedLabelOnly, isFalse);
    expect(old.tabBarIconOnly, isFalse);
    expect(old.tabBarAutoCollapse, isFalse);
    expect(old.tabBarCompact, isFalse);
  });

  test('开关持久化往返，恢复个性化默认回到全关', () {
    final on = AppSettings(
      tabBarIconOnly: true,
      tabBarAutoCollapse: true,
      tabBarCompact: true,
    );
    final back = AppSettings.fromJson(on.toJson());
    expect(back.tabBarIconOnly, isTrue);
    expect(back.tabBarAutoCollapse, isTrue);
    expect(back.tabBarCompact, isTrue);
    back.resetPersonalization();
    expect(back.tabBarIconOnly, isFalse);
    expect(back.tabBarAutoCollapse, isFalse);
    expect(back.tabBarCompact, isFalse);
  });

  test('仅选中与仅图标同时为真时仅图标优先', () {
    final both = AppSettings.fromJson({
      'tabBarSelectedLabelOnly': true,
      'tabBarIconOnly': true,
    });
    expect(both.tabBarIconOnly, isTrue);
    expect(both.tabBarSelectedLabelOnly, isFalse);
  });

  test('文字口径：全关全显示、仅选中只显选中、仅图标全隐藏', () {
    String label({
      required bool selected,
      bool icon = false,
      bool sel = false,
    }) => tabBarDisplayLabel(
      label: '发现',
      selected: selected,
      iconOnly: icon,
      selectedLabelOnly: sel,
    );
    expect(label(selected: true), '发现');
    expect(label(selected: false), '发现');
    expect(label(selected: true, sel: true), '发现');
    expect(label(selected: false, sel: true), '');
    expect(label(selected: true, icon: true), '');
    expect(label(selected: false, icon: true), '');
  });
}
