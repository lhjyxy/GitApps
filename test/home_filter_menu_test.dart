import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('首页种类菜单只放品类，不与排序筛选重复', () {
    final src = File('lib/ui/pages.dart').readAsStringSync();
    expect(src, contains('_kindMenuItems'));
    expect(src, contains("label: tr('种类', 'Categories')"));
    expect(src, contains('PopupMenuSection'));
    // 种类菜单函数体内不得再塞排序项与筛选开关（此前首屏
    // 全是排序、品类埋在滚动下方，用户看成一模一样）。
    final start = src.indexOf('List<PopupMenuItem> _kindMenuItems()');
    final end = src.indexOf('List<PopupMenuItem> _filterMenuItems()', start);
    final body = src.substring(start, end);
    for (final dup in [
      '_categories',
      'onlyAndroidApk',
      'hideInstalledHome',
      '仅显示有安卓安装包',
      '平台：Android',
    ]) {
      expect(body, isNot(contains(dup)), reason: dup);
    }
    // 种类齐全且首组就是常用品类，点按进统一搜索页主题召回。
    for (final topic in [
      'file-manager',
      'browser',
      'notes',
      'music-player',
      'video-player',
      'privacy',
      'productivity',
      'networking',
      'developer-tools',
    ]) {
      expect(body, contains("'$topic'"), reason: topic);
    }
    expect(
      body.indexOf("'file-manager'"),
      lessThan(body.indexOf("'music-player'")),
    );
    expect(src, contains('initialTopic: items[i].\$3'));
    // 横排品类 chips 已删，不回退。
    expect(src, isNot(contains('AppGlassChip')));
  });

  test('搜索玻璃淡入/设置图标/410/右键菜单口径', () {
    final pages = File('lib/ui/pages.dart').readAsStringSync();
    expect(pages, contains('GlassSurface('));
    expect(pages, contains('_filterMenuItems'));
    expect(pages, contains('Curves.easeOutCubic.transform(_headerCollapse)'));
    final settings = File('lib/engine/settings.dart').readAsStringSync();
    expect(settings, isNot(contains('colorfulSettingsIcons')));
    final about = File('lib/ui/settings_about.dart').readAsStringSync();
    expect(about, isNot(contains('colorfulSettingsIcons')));
    expect(about, isNot(contains('彩色设置图标')));
    expect(about, contains('catchError'));
    expect(about, contains('showFrame: false'));
    final common = File('lib/ui/common.dart').readAsStringSync();
    expect(common, contains('ClipRRect'));
    // 设置箭头向右；Windows 行动作走右键菜单、无左滑拖动。
    expect(common, contains('Glyphs.chevronForward'));
    expect(common, contains('onSecondaryTapDown'));
    expect(common, isNot(contains('onHorizontalDragUpdate')));
    expect(
      common,
      isNot(
        contains(
          'ClipRRect(\n      borderRadius: BorderRadius.circular(AppCorner.lg),\n      child: Stack(',
        ),
      ),
    );
  });
}
