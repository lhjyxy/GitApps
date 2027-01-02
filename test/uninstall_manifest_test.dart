// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 卸载口径回归：注册表 UninstallString 提权拉起
/// 系统卸载向导；无安卓清单权限/通知权限/电池豁免概念。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('卸载走注册表 UninstallString，不走安卓卸载权限', () {
    final platform = File('lib/engine/platform.dart').readAsStringSync();
    expect(platform, contains('uninstallWindowsApp'));
    expect(platform, contains('UninstallString'));
    final state = File('lib/engine/state.dart').readAsStringSync();
    expect(state, contains('uninstallWindowsApp'));
    // 安卓专属权限声明不进 Windows 代码路径。
    for (final perm in [
      'REQUEST_DELETE_PACKAGES',
      'POST_NOTIFICATIONS',
      'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
      'requestNotificationPermission',
    ]) {
      expect(platform, isNot(contains(perm)), reason: perm);
      expect(state, isNot(contains(perm)), reason: perm);
    }
  });

  test('更新通知走 Windows 通知通道，无安卓通知权限请求', () {
    final platform = File('lib/engine/platform.dart').readAsStringSync();
    expect(platform, contains('showNotification'));
    final main = File('lib/main.dart').readAsStringSync();
    expect(main, isNot(contains('requestNotificationPermission')));
    expect(main, isNot(contains('POST_NOTIFICATIONS')));
  });
}
