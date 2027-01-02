import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('右键菜单点选执行，隐藏不在行面', () {
    final common = File('lib/ui/common.dart').readAsStringSync();
    final installed = File('lib/ui/installed.dart').readAsStringSync();
    final pages = File('lib/ui/pages.dart').readAsStringSync();
    final settings = File('lib/ui/settings_about.dart').readAsStringSync();
    // Windows 禁用左滑：右键弹出菜单，执行只在动作点按。
    expect(common, contains('class SwipeRevealActions'));
    expect(common, contains('onSecondaryTapDown'));
    expect(common, isNot(contains('onHorizontalDragUpdate')));
    expect(common, contains('onPressed: a.onPressed'));
    expect(common, contains('右键打开菜单'));
    // 应用库：分享/隐藏右键菜单，行面无隐藏/分享钮，顶部提示。
    expect(installed, contains('SwipeRevealActions'));
    expect(installed, contains("label: tr('隐藏', 'Hide')"));
    expect(installed, contains('const SwipeHintText()'));
    expect(installed, isNot(contains('_hideButton')));
    expect(installed, isNot(contains('_extractButton')));
    expect(installed, isNot(contains('Dismissible')));
    // 行尾不固定占宽，文字占满（排版占比定版）。
    expect(installed, isNot(contains('width: 96')));
    expect(installed, isNot(contains('width: 156')));
    // 收藏右键菜单集成；设置不要行菜单（用户定版）。
    expect(pages, contains('取消收藏'));
    expect(settings, isNot(contains('SwipeRevealActions')));
    // 圆角统一：整行按卡片圆角裁切，应用库每行四角全圆。
    expect(common, contains('ClipRRect'));
    expect(common, contains('BorderRadius.circular(radius)'));
    expect(installed, contains('ItemPosition.startAndEnd'));
    expect(installed, contains('radius: AppCorner.listGroup'));
    // 筛选只显示「筛选」，不带圆点数字。
    expect(pages, contains("label: tr('筛选', 'Filter')"));
    expect(pages, isNot(contains("'筛选', 'Filter')} ·")));
    // 搜索页最上方淡入层 + 结果顶部景深淡出。
    expect(pages, contains('搜索页最上方淡入层'));
    // 弹出菜单行右侧直接显示选择，不用按钮胶囊。
    expect(common, contains('弹出式菜单纯文字显示现在'));
  });
}
