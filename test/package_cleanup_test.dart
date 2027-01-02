// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安装包自动清理全场景矩阵：静默成功/系统确认/失败取消/
/// 校验放行/自更新/分享完成取消/保存下载/选项关/存量包。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/package_cleanup.dart';
import 'package:gitapps/engine/recheck_cache.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';

void main() {
  group('判定矩阵', () {
    test('默认开启，旧数据无字段也开，关过持久化', () {
      expect(AppSettings().deletePackageAfterInstall, isTrue);
      expect(AppSettings.fromJson({}).deletePackageAfterInstall, isTrue);
      final off = AppSettings(deletePackageAfterInstall: false);
      expect(
        AppSettings.fromJson(off.toJson()).deletePackageAfterInstall,
        isFalse,
      );
    });

    test('确认装好才删：失败/取消/未确认/选项关/目录外全保留', () {
      // 静默成功、系统安装器确认、自更新确认、校验弹窗
      // 放行后装好——都以 confirmedInstalled=true 进来。
      expect(
        shouldDeleteInstalledPackage(
          enabled: true,
          confirmedInstalled: true,
          inDownloadDir: true,
        ),
        isTrue,
      );
      // 失败/取消/只下载不安装/拉起安装器未确认。
      expect(
        shouldDeleteInstalledPackage(
          enabled: true,
          confirmedInstalled: false,
          inDownloadDir: true,
        ),
        isFalse,
      );
      // 选项关。
      expect(
        shouldDeleteInstalledPackage(
          enabled: false,
          confirmedInstalled: true,
          inDownloadDir: true,
        ),
        isFalse,
      );
      // 用户别处的本地包同名也不删。
      expect(
        shouldDeleteInstalledPackage(
          enabled: true,
          confirmedInstalled: true,
          inDownloadDir: false,
        ),
        isFalse,
      );
    });

    test('路径在下载目录内判定', () {
      expect(isPathInDir('/dl/GitApps/a.apk', '/dl/GitApps'), isTrue);
      expect(isPathInDir('/dl/GitApps/', '/dl/GitApps'), isFalse);
      expect(isPathInDir('/dl/GitApps/sub/a.apk', '/dl/GitApps'), isFalse);
      expect(isPathInDir('/other/a.apk', '/dl/GitApps'), isFalse);
      expect(isPathInDir('/dl/GitAppsEvil/a.apk', '/dl/GitApps'), isFalse);
    });

    test('分享临时包：宽限内不清、到期清、选项关不清', () {
      const t0 = 1000000;
      // 分享刚完成/刚取消：接收方可能没读完，不清。
      expect(
        shareTempCleanupDue(
          enabled: true,
          fileModifiedMs: t0,
          nowMs: t0 + shareTempGraceMs - 1,
        ),
        isFalse,
      );
      // 到期（完成与取消同策略）。
      expect(
        shareTempCleanupDue(
          enabled: true,
          fileModifiedMs: t0,
          nowMs: t0 + shareTempGraceMs,
        ),
        isTrue,
      );
      expect(
        shareTempCleanupDue(
          enabled: false,
          fileModifiedMs: t0,
          nowMs: t0 + shareTempGraceMs * 10,
        ),
        isFalse,
      );
    });

    // Windows 无 APK 提取（安卓专属已删），分享临时包判定见上。
  });

  group('状态层删包', () {
    late Directory dir;
    late Directory dl;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('gitapps_cleanup_');
      dl = Directory('${dir.path}/downloads')..createSync();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    AppState makeState({bool enabled = true}) {
      final state = AppState(supportDir: dir.path, downloadDir: dl.path);
      state.settings.deletePackageAfterInstall = enabled;
      return state;
    }

    test('确认装好删包并清已下载记录', () {
      final state = makeState();
      final f = File('${dl.path}/app.apk')..writeAsStringSync('apk');
      state.downloadedPackages['app.apk'] = {'repo': 'a/b'};
      expect(state.deletePackageAfterConfirmedInstall(f.path), isTrue);
      expect(f.existsSync(), isFalse);
      expect(state.downloadedPackages, isNot(contains('app.apk')));
    });

    test('选项关不删，记录保留', () {
      final state = makeState(enabled: false);
      final f = File('${dl.path}/app.apk')..writeAsStringSync('apk');
      state.downloadedPackages['app.apk'] = {'repo': 'a/b'};
      expect(state.deletePackageAfterConfirmedInstall(f.path), isFalse);
      expect(f.existsSync(), isTrue);
      expect(state.downloadedPackages, contains('app.apk'));
    });

    test('目录外同名文件不误删', () {
      final state = makeState();
      final outside = File('${dir.path}/app.apk')..writeAsStringSync('apk');
      final inside = File('${dl.path}/app.apk')..writeAsStringSync('apk');
      expect(state.deletePackageAfterConfirmedInstall(outside.path), isFalse);
      expect(outside.existsSync(), isTrue);
      expect(inside.existsSync(), isTrue);
    });

    test('老版本存量包不追溯删除：无确认动作时原样保留', () {
      final state = makeState();
      final f = File('${dl.path}/old.apk')..writeAsStringSync('apk');
      state.downloadedPackages['old.apk'] = {'repo': 'a/b'};
      // 仅构造/读设置不触发任何清理。
      expect(f.existsSync(), isTrue);
      expect(state.downloadedPackages, contains('old.apk'));
      // 手动清理入口仍可用。
      expect(state.clearDownloadedPackages(), 1);
      expect(f.existsSync(), isFalse);
    });
  });

  group('下载复核不阻塞', () {
    test('有候选零字节等待 10 秒换线，无候选 20 秒', () {
      expect(
        zeroByteTimeoutFor(hasAlternative: true, probeDone: false),
        const Duration(seconds: 10),
      );
      expect(
        zeroByteTimeoutFor(hasAlternative: false, probeDone: false),
        const Duration(seconds: 20),
      );
      expect(
        zeroByteTimeoutFor(hasAlternative: true, probeDone: true),
        const Duration(seconds: 10),
      );
      // 10 秒零数据且有候选即判换线；9 秒不判。
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(seconds: 10),
          hasNewData: false,
          sinceProgress: Duration.zero,
          speedWindowElapsed: Duration.zero,
          speedWindowBytes: 0,
          zeroByteTimeout: zeroByteTimeoutFor(
            hasAlternative: true,
            probeDone: false,
          ),
          hasAlternative: true,
        ),
        DownloadStall.zeroByte,
      );
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(seconds: 9),
          hasNewData: false,
          sinceProgress: Duration.zero,
          speedWindowElapsed: Duration.zero,
          speedWindowBytes: 0,
          zeroByteTimeout: zeroByteTimeoutFor(
            hasAlternative: true,
            probeDone: false,
          ),
          hasAlternative: true,
        ),
        DownloadStall.none,
      );
    });
  });

  group('复核缓存不二次复核', () {
    const v = VerifiedAsset(
      url: 'https://github.com/a/b/releases/download/v1/app.apk',
      digest: 'sha256:abc',
      size: 100,
      packageName: 'com.example.app',
      versionCode: 42,
      signatureAllowed: true,
    );

    test('同资产命中，digest 变未命中重验', () {
      final cache = {v.key: v};
      expect(
        lookupVerifiedAsset(
          cache,
          url: v.url,
          digest: 'sha256:abc',
          size: 100,
        )?.versionCode,
        42,
      );
      expect(
        lookupVerifiedAsset(cache, url: v.url, digest: 'sha256:xyz', size: 100),
        isNull,
      );
      expect(
        lookupVerifiedAsset(cache, url: v.url, digest: 'sha256:abc', size: 101),
        isNull,
      );
      // 元数据后来没 digest：URL+大小一致仍命中。
      expect(
        lookupVerifiedAsset(
          cache,
          url: v.url,
          digest: '',
          size: 100,
        )?.versionCode,
        42,
      );
    });

    test('装后删包结论仍在：knownAssetVersionCode 零复核命中', () {
      final dir = Directory.systemTemp.createTempSync('gitapps_recheck_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final dl = Directory('${dir.path}/dl')..createSync();
      final state = AppState(supportDir: dir.path, downloadDir: dl.path);
      state.recordVerifiedAsset(v);
      final f = File('${dl.path}/app.apk')..writeAsStringSync('apk');
      state.downloadedPackages['app.apk'] = {'repo': 'a/b'};
      expect(state.deletePackageAfterConfirmedInstall(f.path), isTrue);
      expect(f.existsSync(), isFalse);
      // 已下载记录已清，复核结论仍命中，不二次复核。
      expect(
        state.knownAssetVersionCode(
          packageName: 'com.example.app',
          fullName: 'a/b',
          tag: 'v1',
          assetName: 'app.apk',
          assetUrl: v.url,
          assetSize: 100,
          assetDigest: 'sha256:abc',
        ),
        42,
      );
      // digest 变了不命中。
      expect(
        state.knownAssetVersionCode(
          packageName: 'com.example.app',
          fullName: 'a/b',
          tag: 'v1',
          assetName: 'app.apk',
          assetUrl: v.url,
          assetSize: 100,
          assetDigest: 'sha256:xyz',
        ),
        0,
      );
    });
  });
}
