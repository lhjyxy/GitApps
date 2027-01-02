// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 切标签内容不切换回归（v1.8.0.0 真机录屏）：点收藏/应用库/
/// 设置，标题与底栏变了，body 仍停在发现列表，切后台才恢复；
/// 列表图标虚线框长时间占位。根因：scaffold body 双层整层
/// RepaintBoundary 缓存画面与玻璃捕获层交互后变陈旧，隐藏页
/// ticker 还持续驱动帧；头像三路串行回退每路超时等满。
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:gitapps/ui/bar.dart';
import 'package:gitapps/ui/l10n.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/ui/glyphs.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  testWidgets('PrismScaffold body 不套整层 RepaintBoundary，切页内容真换', (tester) async {
    var tab = 0;
    late StateSetter setOuter;
    await tester.pumpWidget(
      PrismApp(
        locale: L10n.locale,
        supportedLocales: L10n.supportedLocales,
        localizationsDelegates: const [
          GitAppsUiLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, child) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: child ?? const SizedBox.shrink(),
        ),
        home: StatefulBuilder(
          builder: (context, setState) {
            setOuter = setState;
            return PrismScaffold(
              bar: prismBar(
                context,
                AppBar(title: Text(tab == 0 ? '发现' : '设置')),
              ),
              body: IndexedStack(
                index: tab,
                children: [
                  for (final (i, page) in <Widget>[
                    const Text('发现列表'),
                    const Text('设置内容'),
                  ].indexed)
                    TickerMode(enabled: i == tab, child: page),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('发现列表'), findsOneWidget);
    setOuter(() => tab = 1);
    await tester.pump();
    expect(find.text('设置'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(IndexedStack),
        matching: find.text('设置内容'),
      ),
      findsOneWidget,
    );
    // 隐藏页 ticker 关、当前页开。
    final modes = tester
        .widgetList<TickerMode>(find.byType(TickerMode, skipOffstage: false))
        .map((m) => m.enabled)
        .toList();
    expect(modes, containsAll(<bool>[false, true]));
  });

  test('源码锁：隐藏页停 ticker、头像对冲竞速封顶', () {
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, contains('TickerMode(enabled: i == effectiveTab'));
    final scaffold = File('third_party/prism_ui/lib/scaffold.dart')
        .readAsStringSync();
    expect(scaffold, isNot(contains('_BodyScope')));
    expect(scaffold, isNot(contains('_RenderBodyBoundary')));
    final avatar = File('lib/engine/avatar_cache.dart').readAsStringSync();
    expect(avatar, contains('对冲竞速'));
    expect(avatar, contains('Duration(seconds: 10)'));
    expect(avatar, isNot(contains('顺序回退不并行')));
  });

  testWidgets('横屏侧边栏整块贴边全项一屏排下不滚动', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var selected = -1;
    var expanded = true;
    await tester.pumpWidget(
      PrismApp(
        locale: L10n.locale,
        supportedLocales: L10n.supportedLocales,
        localizationsDelegates: const [
          GitAppsUiLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, child) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: false,
          child: child ?? const SizedBox.shrink(),
        ),
        home: StatefulBuilder(
          builder: (context, setState) => Row(
            children: [
              // 与 main.dart 同接法：组件库 NavigationSidebar
              // 整块贴边全高，不包胶囊、不封顶居中。
              NavigationSidebar(
                destinations: const [
                  SidebarDestination(glyph: AppGlyphs.compass, label: '发现'),
                  SidebarDestination(glyph: AppGlyphs.compass, label: '刷项目'),
                  SidebarDestination(glyph: Glyphs.search, label: '搜索'),
                  SidebarDestination(glyph: AppGlyphs.phone, label: '应用库'),
                  SidebarDestination(glyph: AppGlyphs.star, label: '收藏'),
                  SidebarDestination(glyph: AppGlyphs.settings, label: '设置'),
                ],
                selectedIndex: 0,
                expanded: expanded,
                onSelected: (i) => selected = i,
                onToggle: () => setState(() => expanded = !expanded),
              ),
              const Expanded(child: Text('内容')),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    // 整块贴边：侧栏占满整高、展开宽 220，图标+文字可见。
    final sidebar = find.byType(NavigationSidebar);
    expect(tester.getSize(sidebar).height, 360);
    expect(tester.getSize(sidebar).width, 220);
    expect(tester.getTopLeft(sidebar), Offset.zero);
    for (final label in ['发现', '刷项目', '搜索', '应用库', '收藏', '设置']) {
      expect(find.text(label), findsOneWidget, reason: label);
      // 全项一屏内可见，不靠滚动找按键。
      final rect = tester.getRect(find.text(label));
      expect(rect.top, greaterThanOrEqualTo(0), reason: label);
      expect(rect.bottom, lessThanOrEqualTo(360), reason: label);
    }
    // 最后一项直接可点（不 ensureVisible 滚动）。
    await tester.tap(find.text('设置'));
    await tester.pump();
    expect(selected, 5);
    expect(tester.takeException(), isNull);
  });

  test('源码锁：侧边栏不包悬浮胶囊不封顶居中', () {
    final main = File('lib/main.dart').readAsStringSync();
    final start = main.indexOf('Widget _sideDock(');
    final side = main.substring(start); // _sideDock 为文件末尾组件
    expect(side, contains('return NavigationSidebar('));
    expect(side, contains('expanded: sidebarExpanded'));
    expect(side, isNot(contains('LiquidGlass')));
    expect(side, isNot(contains('Alignment.center')));
    expect(side, isNot(contains('needed')));
  });
}
