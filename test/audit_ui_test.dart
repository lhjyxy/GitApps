// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 审计 P2 UI 类回归：外壳签名含 maxTextScale、identicon
/// 无虚线叠加且区别明显、changelog 汇总同步最终状态、
/// prism dock 空集/徽标语义、markdown build 不重复记账。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/image_accel.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/main.dart';
import 'package:gitapps/ui/changelog.dart';
import 'package:gitapps/ui/common.dart';
import 'package:gitapps/ui/glyphs.dart';
import 'package:gitapps/ui/markdown.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  group('外壳签名含 maxTextScale（审计 P2）', () {
    String sig(AppSettings s) => shellSignature(
      s,
      badge: 0,
      isLoggedIn: false,
      selfUpdateTag: null,
      effectiveLanguage: 'zh',
    );

    test('只改 maxTextScale 签名必变（否则外壳不重建、字号不生效）', () {
      final a = AppSettings()..maxTextScale = 1.5;
      final b = AppSettings()..maxTextScale = 2.0;
      expect(sig(a), isNot(sig(b)));
      expect(sig(a), contains('1.5'));
    });

    test('改标签栏形态签名必变（否则外壳不重建）', () {
      final a = AppSettings();
      final c = AppSettings()..dockStyle = 'flush';
      expect(sig(a), isNot(sig(c)));
    });

    test('设置不变签名稳定（不无谓重建外壳）', () {
      expect(sig(AppSettings()), sig(AppSettings()));
    });
  });

  testWidgets('头像无假占位：非白名单落 glyph 不发请求', (tester) async {
    await tester.pumpWidget(
      const PrismApp(
        home: Center(child: Avatar(url: 'https://example.com/a.png', size: 64)),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('changelog 汇总同步最终状态且无失效标签栏说法', () {
    final all = [
      for (final group in formalComparisonSummary)
        for (final item in group.$2) '${item.$1} ${item.$2}',
    ].join('\n');
    // 汇总对比上个正式版 v1.8.0.6，只写本批增量。
    expect(formalComparisonSummary.first.$1.$1, contains('v0.4.0'));
    expect(all, contains('应用库'));
    expect(all, contains('刷项目'));
    expect(all, contains('保持登录'));
    expect(all, isNot(contains('底栏标签文字不再消失')));
    expect(all.toLowerCase(), isNot(contains('beta')));
  });

  testWidgets('prism dock 空 destinations 非 all 模式不崩', (tester) async {
    for (final mode in NavigationDockLabelMode.values) {
      await tester.pumpWidget(
        PrismApp(
          home: NavigationDock(
            destinations: const [],
            selectedIndex: 0,
            onSelected: (_) {},
            labelMode: mode,
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$mode');
    }
    expect(
      NavigationDock.restingLensesOf(
        320,
        const [],
        labelMode: NavigationDockLabelMode.iconOnly,
      ),
      isEmpty,
    );
  });

  testWidgets('prism dock 徽标/红点并入 destination 语义标签', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      PrismApp(
        home: NavigationDock(
          destinations: const [
            NavigationDockDestination(glyph: AppGlyphs.compass, label: '发现'),
            NavigationDockDestination(
              glyph: AppGlyphs.phone,
              label: '应用库',
              badgeCount: 3,
            ),
            NavigationDockDestination(
              glyph: AppGlyphs.settings,
              label: '设置',
              showDot: true,
            ),
          ],
          selectedIndex: 0,
          onSelected: (_) {},
        ),
      ),
    );
    await tester.pump();
    expect(find.bySemanticsLabel('应用库, 3'), findsOneWidget);
    expect(find.bySemanticsLabel('设置, •'), findsOneWidget);
    // 徽标数字不作为孤立语义节点重复出现。
    expect(find.bySemanticsLabel('3'), findsNothing);
    semantics.dispose();
  });

  testWidgets('markdown 图片失败记账一次，多次重建不误熔断 wsrv', (tester) async {
    final gate = WsrvGate.instance..resetForTest();
    addTearDown(gate.resetForTest);
    final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
    Widget tree() => PrismApp(
      home: SingleChildScrollView(
        child: MarkdownView(
          markdown: '![图](https://raw.githubusercontent.com/o/r/main/a.png)',
          state: state,
          repoFullName: 'o/r',
          branch: 'main',
        ),
      ),
    );
    await tester.pumpWidget(tree());
    // 测试环境网络图恒失败：wsrv 候选失败应只记一次，
    // 随后推进镜像/原址；反复重建不得把失败刷到熔断阈值。
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(tree());
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(gate.allow(), isTrue, reason: '单图失败只记一次，未达连败 3 次熔断阈值');
    expect(tester.takeException(), isNull);
  });
}
