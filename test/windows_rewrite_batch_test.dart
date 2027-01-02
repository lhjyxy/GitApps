// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/desktop_logic.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/update_logic.dart';

ReleaseAsset a(String n) =>
    ReleaseAsset(name: n, url: 'https://example.com/$n', size: 100);

void main() {
  test('自更新 apk 混排只认 Windows Setup 优先', () {
    final pick = pickWindowsSelfUpdateAsset([
      a('GitApps-v1.8.0.17-arm64-v8a.apk'),
      a('GitApps-windows-x64.zip'),
      a('GitApps-Setup-0.6.1.exe'),
      a('GitApps.msi'),
    ], TargetArch.auto);
    expect(pick.asset?.name, 'GitApps-Setup-0.6.1.exe');
  });
  test('自更新只有 apk 时无 Windows 更新', () {
    final pick = pickWindowsSelfUpdateAsset([
      a('GitApps-v1.8.0.17.apk'),
    ], TargetArch.auto);
    expect(pick.asset, isNull);
  });
  test('自更新 msi 优先于 windows zip', () {
    final pick = pickWindowsSelfUpdateAsset([
      a('app-windows.zip'),
      a('app.msi'),
      a('app.apk'),
    ], TargetArch.auto);
    expect(pick.asset?.name, 'app.msi');
  });
  test('应用库合并去重且安卓记录不冒充已装', () {
    final merged = mergeWindowsInstalled(
      [
        const InstalledApp(
          label: 'Foo 1.2.3 x64',
          packageName: 'hklm64|Foo',
          installerKind: 'windows-registry',
        ),
      ],
      [
        const InstalledApp(
          label: 'Foo',
          packageName: 'portable|o/foo',
          installerKind: 'windows-portable',
        ),
        const InstalledApp(
          label: 'Bar',
          packageName: 'com.example.bar',
          installerKind: 'unknown',
        ),
        const InstalledApp(
          label: 'Baz',
          packageName: 'portable|o/baz',
          installerKind: 'windows-portable',
        ),
      ],
    );
    expect(merged.map((e) => e.label), ['Foo 1.2.3 x64', 'Baz']);
  });
  test('桌面导航历史前进后退截断', () {
    final h = DesktopNavHistory(0);
    h.visit(1);
    h.visit(2);
    expect(h.back(), 1);
    expect(h.forward(), 2);
    h.back();
    h.visit(3);
    expect(h.canForward, isFalse);
    expect(h.current, 3);
  });
  test('桌面多选 Ctrl/Shift', () {
    final s = DesktopSelection();
    s.click('a');
    s.click('c', shift: true, ordered: ['a', 'b', 'c', 'd']);
    expect(s.selected, {'a', 'b', 'c'});
    s.click('b', ctrl: true);
    expect(s.selected, {'a', 'c'});
  });
}
