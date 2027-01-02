import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('小菜单点选不双重 pop：配色风格选完不退设置页', () {
    final src = File('lib/ui/common.dart').readAsStringSync();
    final start = src.indexOf('Future<int?> showChoiceSheet(');
    final end = src.indexOf('class RepoSkeletonRow', start);
    final body = src.substring(start, end);
    // PopupMenu 点选先自己 pop 菜单、再跑 onPressed；
    // 回调只记下标，绝不再 Navigator.pop 退底下页面。
    expect(body, contains('onPressed: () => picked = i'));
    expect(body, isNot(contains('Navigator.of(ctx).pop')));
    // 弹出菜单不用按钮：行尾纯文字显示现在选择 + 下箭头。
    expect(src, contains('class GlassChevron'));
    expect(src, contains('Glyphs.chevronDown'));
  });

  test('Windows 固定侧边栏默认展开、展开态持久化', () {
    final settings = File('lib/engine/settings.dart').readAsStringSync();
    expect(settings, contains('this.sidebarExpanded = true'));
    final src = File('lib/main.dart').readAsStringSync();
    expect(
      src,
      contains('bool get _sidebarExpanded => state.settings.sidebarExpanded;'),
    );
    expect(src, contains('x.sidebarExpanded = !x.sidebarExpanded'));
  });

  test('下载身份绑仓库：只下载一个其余按钮不变下载中', () {
    final state = File('lib/engine/state.dart').readAsStringSync();
    expect(state, contains('final String repoFullName;'));
    final common = File('lib/ui/common.dart').readAsStringSync();
    expect(common, contains('dl.repoFullName.toLowerCase()'));
    expect(common, contains('final busy = _busy || _isMine(dl);'));
  });

  test('忽略此版本左滑菜单二次弹窗', () {
    final src = File('lib/ui/installed.dart').readAsStringSync();
    expect(src, contains("label: tr('忽略此版本', 'Ignore version')"));
    expect(src, contains('_confirmIgnoreVersion(app, info)'));
    expect(src, contains('showConfirmDialog('));
    expect(src, isNot(contains('_ignoreVersionButton')));
  });
}
