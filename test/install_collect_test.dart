// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/install_collect.dart';
import 'package:gitapps/engine/models.dart';

InstalledApp app(String versionName, int versionCode) => InstalledApp(
  label: 'Demo',
  packageName: 'com.example.demo',
  versionName: versionName,
  versionCode: versionCode,
);

PendingInstall pending({
  String apkVersionName = '2.0.0',
  int apkVersionCode = 20,
  String beforeVersionName = '',
  int beforeVersionCode = 0,
  int time = 1000,
}) => PendingInstall(
  packageName: 'com.example.demo',
  fullName: 'owner/demo',
  tag: 'v2.0.0',
  apkVersionName: apkVersionName,
  apkVersionCode: apkVersionCode,
  beforeVersionName: beforeVersionName,
  beforeVersionCode: beforeVersionCode,
  time: time,
);

void main() {
  group('installConfirmed 安装收录确认', () {
    test('新装成功：装到下载包版本确认收录', () {
      expect(installConfirmed(pending(), app('2.0.0', 20)), isTrue);
    });
    test('新装取消：仍未装到不收录', () {
      expect(installConfirmed(pending(), null), isFalse);
    });
    test('更新成功：版本越过安装前确认', () {
      expect(
        installConfirmed(
          pending(beforeVersionName: '1.0.0', beforeVersionCode: 10),
          app('2.0.0', 20),
        ),
        isTrue,
      );
    });
    test('更新取消：仍是旧版不收录', () {
      expect(
        installConfirmed(
          pending(beforeVersionName: '1.0.0', beforeVersionCode: 10),
          app('1.0.0', 10),
        ),
        isFalse,
      );
    });
    test('降级成功：装到目标旧版确认，取消不确认', () {
      final p = pending(
        apkVersionName: '1.0.0',
        apkVersionCode: 10,
        beforeVersionName: '2.0.0',
        beforeVersionCode: 20,
      );
      expect(installConfirmed(p, app('1.0.0', 10)), isTrue);
      expect(installConfirmed(p, app('2.0.0', 20)), isFalse);
    });
    test('解析不到包版本：新装出现确认，更新取消不确认', () {
      final fresh = pending(apkVersionName: '', apkVersionCode: 0);
      expect(installConfirmed(fresh, app('2.0.0', 20)), isTrue);
      final update = pending(
        apkVersionName: '',
        apkVersionCode: 0,
        beforeVersionName: '1.0.0',
        beforeVersionCode: 10,
      );
      expect(installConfirmed(update, app('1.0.0', 10)), isFalse);
      expect(installConfirmed(update, app('2.0.0', 20)), isTrue);
    });
    test('待确认过期清理', () {
      expect(pendingExpired(pending(time: 1000), 1000 + pendingInstallTtlMs + 1),
          isTrue);
      expect(pendingExpired(pending(time: 1000), 2000), isFalse);
    });
    test('PendingInstall JSON 往返', () {
      final p = pending(beforeVersionName: '1.0.0', beforeVersionCode: 10);
      final back = PendingInstall.fromJson(p.toJson());
      expect(back.packageName, p.packageName);
      expect(back.fullName, p.fullName);
      expect(back.apkVersionCode, 20);
      expect(back.beforeVersionCode, 10);
    });
  });
}
