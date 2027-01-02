import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/motion.dart';
import 'package:gitapps_windows/engine/open_interface_logic.dart';

void main() {
  test('每标签独立历史栈+面包屑回任意层', () {
    final tabs = DesktopTabs(const DesktopRoute(RouteKind.section, '发现', id: '0'));
    tabs.current.history.visit(const DesktopRoute(RouteKind.detail, 'A', id: 'A'));
    tabs.open(const DesktopRoute(RouteKind.detail, 'B', id: 'B'), background: true);
    expect(tabs.active, 0); // 中键/Ctrl 新开不切走
    expect(tabs.tabs[1].history.canBack, isFalse);
    tabs.current.history.jumpToBreadcrumb(0);
    expect(tabs.current.history.current.title, '发现');
    expect(tabs.current.history.canForward, isTrue);
  });
  test('Ctrl+W 关标签保底一页、Ctrl+Tab 循环', () {
    final tabs = DesktopTabs(const DesktopRoute(RouteKind.section, '发现', id: '0'));
    expect(tabs.close(), isFalse);
    tabs.open(const DesktopRoute(RouteKind.section, '搜索', id: '1'));
    tabs.cycle(1);
    expect(tabs.active, 0);
    expect(tabs.close(), isTrue);
    expect(tabs.tabs.length, 1);
  });
  test('Esc 逐层退不退应用', () {
    expect(escAction(flyoutOpen: true, dialogOpen: true, canBack: true), EscLayer.flyout);
    expect(escAction(flyoutOpen: false, dialogOpen: true, canBack: true), EscLayer.dialog);
    expect(escAction(flyoutOpen: false, dialogOpen: false, canBack: true), EscLayer.navigateBack);
    expect(escAction(flyoutOpen: false, dialogOpen: false, canBack: false), EscLayer.none);
  });
  test('断点 640/1008 分栏主从', () {
    expect(windowTier(1200), WindowTier.wideSplit);
    expect(windowTier(800), WindowTier.mediumNav);
    expect(windowTier(500), WindowTier.narrowRail);
  });
  test('动效常量四档+减动效', () {
    expect(WinMotion.fast.inMilliseconds, 83);
    expect(WinMotion.normal.inMilliseconds, 167);
    expect(WinMotion.page.inMilliseconds, 250);
    expect(WinMotion.connected.inMilliseconds, 333);
    expect(WinMotion.resolve(WinMotion.page, reduceMotion: true), WinMotion.fast);
  });
  test('一次性页清栈返回不回登录', () {
    final h = TabHistory(const DesktopRoute(RouteKind.section, '登录', id: 'login'));
    h.clearTo(const DesktopRoute(RouteKind.section, '发现', id: '0'));
    expect(h.canBack, isFalse);
  });
}
