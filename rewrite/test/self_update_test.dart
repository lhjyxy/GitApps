import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/download/windows_asset.dart';
import 'package:gitapps_windows/engine/self_update.dart';

WindowsAsset a(String n) => WindowsAsset(name: n, url: 'u');

void main() {
  test('安卓 Release 只有 apk：无 Windows 包、不报新版不亮红点', () {
    final r = evaluateSelfUpdate([a('GitApps-v1.8.0.17.apk')]);
    expect(r.status, SelfUpdateStatus.noWindowsPackage);
    expect(r.hasUpdate, isFalse);
  });
  test('更高版 Setup 才报更新，apk 混排不选', () {
    final r = evaluateSelfUpdate(
        [a('GitApps-v1.8.0.17.apk'), a('GitApps-Setup-9.9.9.exe')]);
    expect(r.hasUpdate, isTrue);
    expect(r.version, '9.9.9');
    expect(r.asset!.name, 'GitApps-Setup-9.9.9.exe');
  });
  test('同版/旧版 Setup 不报更新', () {
    expect(evaluateSelfUpdate([a('GitApps-Setup-$appVersion.exe')]).hasUpdate,
        isFalse);
    expect(
        evaluateSelfUpdate([a('GitApps-Setup-0.1.9.exe')]).status,
        SelfUpdateStatus.upToDate);
  });
  test('msi/zip/便携/无版本 Setup 不作自更新包', () {
    for (final n in [
      'GitApps-0.9.0.msi',
      'GitApps-windows-0.9.0.zip',
      'GitApps-portable-0.9.0.exe',
      'GitApps-Setup.exe',
    ]) {
      expect(evaluateSelfUpdate([a(n)]).hasUpdate, isFalse, reason: n);
    }
  });
  test('多 Setup 取最高版，版本比较数字段', () {
    final r = evaluateSelfUpdate(
        [a('GitApps-Setup-0.2.10.exe'), a('GitApps-Setup-0.10.0.exe')]);
    expect(r.version, '0.10.0');
    expect(compareVersions('1.8.0.17', '1.8.0.9'), greaterThan(0));
    expect(compareVersions('0.2', '0.2.0'), 0);
  });
  test('版本号单一来源：pubspec/常量/iss 默认一致', () {
    final pub = File('pubspec.yaml').readAsStringSync();
    final v = RegExp(r'^version:\s*([0-9.]+)', multiLine: true)
        .firstMatch(pub)!
        .group(1);
    expect(v, appVersion);
    final iss = File('../installer/gitapps.iss').readAsStringSync();
    expect(iss, contains('#define AppVersion "$appVersion"'));
    // 覆盖升级保数据：固定 AppId、无 UninstallDelete 删数据
    expect(iss, contains('AppId={{'));
    expect(RegExp(r'^\[UninstallDelete\]', multiLine: true).hasMatch(iss), isFalse);
  });
}
