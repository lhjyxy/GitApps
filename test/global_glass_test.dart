// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:gitapps/ui/common.dart';
import 'package:gitapps/ui/l10n.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  globalGlassWidgetTests();
  test('液态玻璃默认标准档，全局档 3 持久化往返不被钳掉', () {
    expect(AppSettings().glass, 1);
    expect(AppSettings.fromJson(const {}).glass, 1);
    final back = AppSettings.fromJson(AppSettings(glass: 3).toJson());
    expect(back.glass, 3);
  });

  test('液态玻璃坏值钳到 0~3，恢复个性化默认回标准档', () {
    expect(AppSettings.fromJson(const {'glass': 99}).glass, 3);
    expect(AppSettings.fromJson(const {'glass': -5}).glass, 0);
    final s = AppSettings(glass: 3)..resetPersonalization();
    expect(s.glass, 1);
  });
}

void globalGlassWidgetTests() {
  testWidgets('全局档：行/词条/输入框/自绘面/菜单行全出玻璃 pane', (tester) async {
    Widget tree(bool global) => PrismApp(
      liquidGlass: LiquidGlassQuality.ultra,
      localizationsDelegates: const [
        GitAppsUiLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      builder: (context, child) => global
          ? GlobalGlassButtons(child: child ?? const SizedBox.shrink())
          : child ?? const SizedBox.shrink(),
      home: ListView(
        children: [
          DecorationListItem(title: const Text('数据管理行'), onPressed: () {}),
          Chip(label: 'user:lhjyxy', onPressed: () {}),
          const FilledInputTheme(child: SearchField(hintText: '搜索')),
          const GlassSurface(child: Text('卡片面')),
          FlatMenuItem(title: const Text('菜单行'), onPressed: () {}),
        ],
      ),
    );
    await tester.pumpWidget(tree(false));
    await tester.pump();
    final plain = find.byType(LiquidGlass).evaluate().length;
    await tester.pumpWidget(tree(true));
    await tester.pump();
    final global = find.byType(LiquidGlass).evaluate().length;
    // 行、词条、输入框、自绘面、菜单行各至少一块 pane。
    expect(global - plain, greaterThanOrEqualTo(5));
  });
}
