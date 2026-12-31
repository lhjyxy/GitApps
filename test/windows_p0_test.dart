import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/ui/windows_breakpoints.dart';

void main() {
  test('windows breakpoints unified', () {
    expect(WindowsBreakpoints.sidebarExpanded(719), isFalse);
    expect(WindowsBreakpoints.sidebarExpanded(720), isTrue);
    expect(WindowsBreakpoints.twoPaneFor(899, 600), isFalse);
    expect(WindowsBreakpoints.twoPaneFor(900, 600), isTrue);
  });
  test('sidebar expanded persists', () {
    final s = AppSettings(sidebarExpanded: false);
    expect(AppSettings.fromJson(s.toJson()).sidebarExpanded, isFalse);
  });
  test('p0 wiring present, swipe drag absent', () {
    final main = File('lib/main.dart').readAsStringSync();
    final common = File('lib/ui/common.dart').readAsStringSync();
    final settings = File('lib/ui/settings_about.dart').readAsStringSync();
    final bridge = File('windows/runner/platform_bridge.cpp').readAsStringSync();
    expect(main, contains('SelectionArea'));
    expect(main, contains('setTitleBarDark'));
    expect(main, contains('badgeCount: tab == 2'));
    expect(common, isNot(contains('onHorizontalDragUpdate')));
    expect(settings, contains("'windows' => _windowsSection()"));
    expect(bridge, contains('IDropTarget'));
    expect(bridge, isNot(contains('extractApk')));
  });
}
