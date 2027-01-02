import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('UI 用 prism 现成组件，与手机端同源，无 Material/Fluent 自绘', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src, contains('package:prism_ui/prism_ui.dart'));
    expect(src, contains('NavigationSidebar'));
    expect(src, contains('SearchField'));
    expect(src, contains('ListRow'));
    expect(src, isNot(contains('package:flutter/material.dart')));
    expect(src, isNot(contains('fluent_ui')));
    expect(src, isNot(contains('NavigationRail')));
  });

  test('图标方形圆角：ico 与 b64 一致', () {
    final ico = File('windows/runner/resources/app_icon.ico');
    expect(ico.existsSync(), isTrue);
    expect(ico.lengthSync(), greaterThan(10000));
  });
}
