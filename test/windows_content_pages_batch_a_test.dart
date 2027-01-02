import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final pages = File('lib/ui/pages.dart').readAsStringSync();
  final detail = File('lib/ui/detail.dart').readAsStringSync();
  final installed = File('lib/ui/installed.dart').readAsStringSync();

  test('发现/收藏宽窗命令头按窗口宽分档且有显式刷新', () {
    expect(pages, contains('WindowsBreakpoints.twoPane'));
    expect(pages, contains('maxWidth: 560'));
    expect(pages, contains('SizedBox(width: 420, child: segmented)'));
    expect(
      'AppGlyphs.refresh'.allMatches(pages).length,
      greaterThanOrEqualTo(3),
    );
  });

  test('搜索宽窗固定命令区+结果整宽，窄窗保留收起头部', () {
    expect(pages, contains('maxWidth: 760'));
    expect(pages, contains('_headerCollapse'));
    expect(pages, isNot(contains('paneFraction: landscapeTwoPane')));
    // 历史词右键删除（桌面路径），长按保留。
    expect(pages, contains('onSecondaryTapDown: removable'));
  });

  test('瀑布流卡边与页面边距 12 同线', () {
    expect(pages, contains('alignedRepoMasonrySliver'));
    expect(pages, contains('horizontal: columns > 1 ? 4 : 0'));
  });

  test('详情相关推荐/回详情显式按钮，统计格响应式列数', () {
    expect(detail, contains("label: tr('相关推荐', 'Related')"));
    expect(detail, contains("label: tr('回详情', 'Back to details')"));
    expect(detail, isNot(contains('右滑回详情')));
    expect(detail, contains('constraints.maxWidth >= 720'));
  });

  test('应用库提示行不双倍边距且有显式刷新，右键菜单保留', () {
    expect(installed, contains('const SwipeHintText()'));
    expect(installed, contains('AppGlyphs.refresh'));
    // 行动作仍走 SwipeRevealActions（common 内为右键菜单）。
    expect(installed, contains('SwipeRevealActions('));
    expect(pages, contains('SwipeRevealActions('));
  });
}
