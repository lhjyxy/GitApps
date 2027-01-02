// 0.2.3 回归：PrismApp 未传 UiLocalizations delegate，
// NavigationSidebar 取 showLess/showMore 对 null 用 ! 崩溃，
// 左侧栏整块黑。整 app pump 必须无异常且侧边栏可见。
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/main.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  test('PrismApp 必须传 UiLocalizations delegate（防空）', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src, contains('localizationsDelegates'));
    expect(src, contains('GitAppsUiLocalizations.delegate'));
    expect(src, contains('GlobalWidgetsLocalizations.delegate'));
  });

  testWidgets('整 app 首帧侧边栏渲染无空值崩溃', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const GitAppsWindowsApp());
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(NavigationSidebar), findsOneWidget);
    expect(find.text('发现'), findsWidgets);
    expect(find.text('设置'), findsWidgets);
    // UiLocalizations 已注入，组件取文案不为空
    final ctx = tester.element(find.byType(NavigationSidebar));
    expect(UiLocalizations.of(ctx).showLess, isNotEmpty);
    expect(UiLocalizations.of(ctx).showMore, isNotEmpty);
  });
}
