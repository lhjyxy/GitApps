// 审计修复接线轮回归：state 安装签名校验、http 标记集、
// raw CDN 斜杠分支、manifest 精确主机、BYOK apiKey、
// streak 去重/钳制、备份导入静默安装降级。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/accelerator.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/install_collect.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recognition_logic.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/engine/update_logic.dart';
import 'package:gitapps/search/translation_expander.dart';

const fpA =
    'AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:'
    'AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA:AA';
const fpB =
    'BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:'
    'BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB:BB';

// [0x50, 0x4B, 3, 4] 的 sha256（复用已下载包路径用）。
const pkDigest =
    'sha256:8dcc7e601606217f3b754766511182a916b17e9a26a94c9d887104eba92e9bb2';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    watchProbeStreaks.clear();
    resetRouteLatencyForTest();
  });

  /// 平台通道 mock：记录调用名（指纹查询带包名参数），
  /// 安装类调用只记录不真装。
  List<String> mockPlatform({
    required String pkg,
    required List<String> apkFps,
    required List<String> installedFps,
    int apkVc = 110,
  }) {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('com.lhjyxy99.gitapps/platform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments is Map
          ? (call.arguments as Map).cast<dynamic, dynamic>()
          : const <dynamic, dynamic>{};
      calls.add(
        call.method == 'installedSigningFingerprints'
            ? 'installedSigningFingerprints:${args['packageName']}'
            : call.method,
      );
      return switch (call.method) {
        'apkPackageInfo' => {
          'packageName': pkg,
          'versionName': '2.0',
          'versionCode': apkVc,
          'signingFingerprints': apkFps,
        },
        'installedSigningFingerprints' => installedFps,
        'installedApps' => [
          {
            'label': 'B',
            'packageName': pkg,
            'versionName': '1.0',
            'versionCode': 100,
            'lastUpdateTime': 1,
          },
        ],
        'installApk' || 'openApkWith' => true,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return calls;
  }

  bool installLaunched(List<String> calls) => calls.any(
    (c) => const {
      'installApk',
      'openApkWith',
      'rootInstall',
      'shizukuInstall',
      'dhizukuInstall',
      'installWithPackage',
      'requestInstallPermission',
    }.contains(c),
  );

  group('state 安装签名校验接线', () {
    test('downloadAsset 复用包签名不一致：停装明示、不写关联、不拉起安装', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/b.apk').writeAsBytesSync([0x50, 0x4B, 3, 4]);
      final calls = mockPlatform(
        pkg: 'a.b',
        apkFps: const [fpB],
        installedFps: const [fpA],
      );
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings.installMethod = 'root'; // 静默链也必须被校验挡住
      state.installedLoaded = true;
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v2.0',
        'size': 4,
        'digest': pkDigest,
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'packageName': 'a.b',
        'apkVersionCode': 110,
        'time': 1,
      };
      await state.downloadAsset(
        const ReleaseAsset(
          name: 'b.apk',
          size: 4,
          url: 'https://example.com/b.apk',
          digest: pkDigest,
        ),
        repoFullName: 'a/b',
        tag: 'v2.0',
        packageName: 'a.b',
        expectedPackageName: 'a.b',
      );
      expect(state.installNotice, contains('签名'));
      expect(state.installNotice, contains('已停止安装'));
      // 停装原因单独记录，自更新据此不假报已拉起安装。
      expect(state.installBlockReason, state.installNotice);
      expect(calls, contains('installedSigningFingerprints:a.b'));
      expect(installLaunched(calls), isFalse, reason: '$calls');
      // 不写关联：无 match/安装记录/待确认（自身关联除外）。
      expect(state.matches.containsKey('a.b'), isFalse);
      expect(state.installRecords.containsKey('a.b'), isFalse);
      expect(state.pendingInstalls.containsKey('a.b'), isFalse);
      expect(File('${dir.path}/b.apk').existsSync(), isTrue);
    });

    test('installLocalApk 指纹一致放行校验；Windows 不装 APK 明示保留，同名记录不匹配不写关联', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/b.apk';
      File(path).writeAsBytesSync([0x50, 0x4B, 3, 4]);
      final calls = mockPlatform(
        pkg: 'a.b',
        apkFps: const [fpA],
        installedFps: const [fpA],
      );
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings.installMethod = 'system';
      // 同名记录包名对不上：文件名命中不构成关联证据。
      state.downloadedPackages['b.apk'] = {
        'repo': 'evil/repo',
        'tag': 'v9',
        'size': 4,
        'digest': '',
        'assetName': 'b.apk',
        'url': 'https://github.com/evil/repo/releases/download/v9/b.apk',
        'packageName': 'x.y',
        'apkVersionCode': 110,
        'time': 1,
      };
      // Windows 定版：签名校验放行后仍不安装 APK，明示包保留。
      await expectLater(
        state.installLocalApk(path),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('Windows 版不安装 APK'),
          ),
        ),
      );
      expect(installLaunched(calls), isFalse, reason: '$calls');
      expect(state.matches.containsKey('a.b'), isFalse);
      expect(state.installRecords.containsKey('a.b'), isFalse);
      expect(state.pendingInstalls.containsKey('a.b'), isFalse);
    });

    test('installLocalApk 已装更新无 digest 且已装指纹读不到：不弹窗直通安装链', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/b.apk';
      File(path).writeAsBytesSync([0x50, 0x4B, 3, 4]);
      // mock 已装清单含 a.b（已装更新），已装指纹读不到：
      // 按定版不弹窗直接通过，走到静默安装授权环节
      // （mock 未授权抛错），而不是签名阻断。
      final calls = mockPlatform(
        pkg: 'a.b',
        apkFps: const [fpA],
        installedFps: const [],
      );
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings.installMethod = 'shizuku';
      var prompted = false;
      state.signatureRiskConfirmer = (_) async {
        prompted = true;
        return SignatureRiskChoice.cancel;
      };
      await expectLater(
        state.installLocalApk(path),
        throwsA(isA<ApiException>()),
      );
      expect(prompted, isFalse);
      // Windows 无静默安装授权环节：校验直通后明示不装 APK。
      expect(calls, isNot(contains('requestInstallPermission')));
      expect(installLaunched(calls), isFalse, reason: '$calls');
      expect(state.lastSignatureCheck?.allowed, isTrue);
      expect(state.lastSignatureCheck?.detail, 'installedUnreadable');
    });

    test('installLocalApk 自更新传空取自身指纹，不一致阻断', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/gitapps.apk';
      File(path).writeAsBytesSync([0x50, 0x4B, 3, 4]);
      final calls = mockPlatform(
        pkg: AppState.selfPackage,
        apkFps: const [fpB],
        installedFps: const [fpA],
      );
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      await expectLater(
        state.installLocalApk(path, method: 'root'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('自身证书不一致'),
          ),
        ),
      );
      // 自更新指纹查询传空（取自身），不查已装同名条目。
      expect(calls, contains('installedSigningFingerprints:'));
      expect(
        calls,
        isNot(contains('installedSigningFingerprints:${AppState.selfPackage}')),
      );
      expect(installLaunched(calls), isFalse, reason: '$calls');
    });

    test('installPendingInstall 签名不一致：抛错明示、待确认保留、不关联', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/b.apk').writeAsBytesSync([0x50, 0x4B, 3, 4]);
      final calls = mockPlatform(
        pkg: 'a.b',
        apkFps: const [fpB],
        installedFps: const [fpA],
      );
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings.installMethod = 'root';
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v2.0',
        'size': 4,
        'digest': pkDigest,
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'packageName': 'a.b',
        'apkVersionCode': 110,
        'time': 1,
      };
      const pending = PendingInstall(
        packageName: 'a.b',
        fullName: 'a/b',
        tag: 'v2.0',
        assetName: 'b.apk',
        apkVersionName: '2.0',
        apkVersionCode: 110,
        beforeVersionName: '1.0',
        beforeVersionCode: 100,
        time: 1,
      );
      state.pendingInstalls['a.b'] = pending;
      await expectLater(
        state.installPendingInstall(pending),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('签名'),
          ),
        ),
      );
      expect(state.installNotice, contains('已停止安装'));
      expect(installLaunched(calls), isFalse, reason: '$calls');
      // 待确认原样保留可重试，未刷新快照、未写关联。
      expect(state.pendingInstalls['a.b']?.time, 1);
      expect(state.matches.containsKey('a.b'), isFalse);
      expect(state.installRecords.containsKey('a.b'), isFalse);
    });

    test('备份导入静默安装降级 system 并明示，直接赋字段不补回静默优先级', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-wiring-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      String backup(Map<String, Object?> settings) => jsonEncode({
        'format': 'gitapps-backup',
        'version': 1,
        'settings': settings,
        'favorites': <String, Object?>{},
        'matches': <String, Object?>{},
        'installRecords': <String, Object?>{},
      });
      state.importBackup(
        backup({
          'installMethod': 'root',
          'installPriority': ['root', 'shizuku', 'dhizuku', 'system'],
        }),
      );
      expect(state.settings.installMethod, 'system');
      // 静默项全剔除且不被构造器补回。
      expect(state.settings.installPriority, ['system']);
      expect(
        state.settings.installPriority,
        isNot(
          anyOf(contains('root'), contains('shizuku'), contains('dhizuku')),
        ),
      );
      expect(state.backupImportNotice, contains('已降级为系统安装器'));
      // auto 同样降级；无静默项的备份不误报降级。
      state.importBackup(
        backup({
          'installMethod': 'auto',
          'installPriority': ['thirdParty', 'system'],
        }),
      );
      expect(state.settings.installMethod, 'system');
      expect(state.backupImportNotice, isNotNull);
      state.importBackup(
        backup({
          'installMethod': 'system',
          'installPriority': ['thirdParty', 'system'],
        }),
      );
      expect(state.settings.installMethod, 'system');
      expect(state.backupImportNotice, isNull);
    });
  });

  group('http 标记集', () {
    test('只标记用户自加自定义线路 http URL，内置/直连不标记', () {
      const customHttp = 'http://my-mirror.example/https://github.com/a/b.apk';
      const builtinHttp = 'http://builtin.example/https://github.com/a/b.apk';
      const directHttp = 'http://example.com/b.apk';
      const customHttps = 'https://my-mirror.example/b.apk';
      final approved = approvedPlainHttpDownloadUrls(
        candidateUrls: const [customHttp, builtinHttp, directHttp, customHttps],
        userCustomUrls: const [customHttp, customHttps],
      );
      expect(approved, {customHttp});
      expect(
        isAllowedDownloadUrl(customHttp, userApprovedPlainHttpUrls: approved),
        isTrue,
      );
      expect(
        isAllowedDownloadUrl(builtinHttp, userApprovedPlainHttpUrls: approved),
        isFalse,
      );
      expect(
        isAllowedDownloadUrl(directHttp, userApprovedPlainHttpUrls: approved),
        isFalse,
      );
      // 自定义 URL 不在本次候选里不进标记集。
      expect(
        approvedPlainHttpDownloadUrls(
          candidateUrls: const [directHttp],
          userCustomUrls: const [customHttp],
        ),
        isEmpty,
      );
    });
  });

  group('raw CDN 改写', () {
    AccelRoute route(String id) =>
        AccelRoute(id: id, name: id, template: '', uses: const {AccelUse.raw});

    test('含斜杠分支多段 ref 原序保留，query 保留', () {
      const raw =
          'https://raw.githubusercontent.com/o/r/feature/foo/docs/a.png?v=1&s=88';
      expect(
        route('jsdelivr').apply(raw),
        'https://cdn.jsdelivr.net/gh/o/r@feature/foo/docs/a.png?v=1&s=88',
      );
      expect(
        route('raw_githack').apply(raw),
        'https://raw.githack.com/o/r/feature/foo/docs/a.png?v=1&s=88',
      );
      expect(
        route('statically').apply(raw),
        'https://cdn.statically.io/gh/o/r/feature/foo/docs/a.png?v=1&s=88',
      );
    });

    test('解码段正确再编码：空格/中文/#/% 不改义', () {
      const raw =
          'https://raw.githubusercontent.com/o/r/main/my%20file%23%25.png';
      expect(
        route('jsdelivr').apply(raw),
        'https://cdn.jsdelivr.net/gh/o/r@main/my%20file%23%25.png',
      );
      const zh = 'https://raw.githubusercontent.com/o/r/main/%E5%9B%BE.png';
      expect(
        route('jsdmirror').apply(zh),
        'https://cdn.jsdmirror.com/gh/o/r@main/%E5%9B%BE.png',
      );
    });

    test('非 raw 主机回退不改写，private-user-images 不改写', () {
      const priv =
          'https://private-user-images.githubusercontent.com/1/2-abc.png?jwt=x';
      expect(route('jsdelivr').apply(priv), priv);
      expect(route('raw_githack').apply(priv), priv);
      const release = 'https://github.com/o/r/releases/download/v1/b.apk';
      expect(route('jsdelivr').apply(release), release);
      const evil = 'https://raw.githubusercontent.com.evil.com/o/r/main/a.png';
      expect(route('jsdelivr').apply(evil), evil);
      const httpRaw = 'http://raw.githubusercontent.com/o/r/main/a.png';
      expect(route('jsdelivr').apply(httpRaw), httpRaw);
    });
  });

  group('manifest 精确主机', () {
    InstalledApp app(String hint) => InstalledApp(
      label: 'X',
      packageName: 'com.example.x',
      manifestHint: hint,
    );

    test('evilgithub.com 等仿冒主机不匹配', () {
      expect(manifestFullName(app('https://evilgithub.com/o/r')), '');
      expect(manifestFullName(app('https://github.com.evil.com/o/r')), '');
      expect(manifestFullName(app('evilgithub.com/o/r')), '');
      expect(manifestFullName(app('https://sub.github.com/o/r')), '');
      expect(manifestFullName(app('https://github.com@evil.com/o/r')), '');
    });

    test('精确 github.com 与裸 owner/repo 仍认', () {
      expect(manifestFullName(app('https://github.com/Foo/Bar')), 'foo/bar');
      expect(
        manifestFullName(app('https://github.com/foo/bar/releases')),
        'foo/bar',
      );
      expect(manifestFullName(app('github.com/foo/bar.git')), 'foo/bar');
      expect(manifestFullName(app('foo/bar')), 'foo/bar');
    });
  });

  group('BYOK apiKey 不落盘', () {
    test('toJson 不含 apiKey，fromJson 兼容旧字段但不回写', () {
      const config = TranslationSearchConfig(
        enabled: true,
        onlineEnabled: true,
        endpoint: 'https://translate.example',
        apiKey: 'secret-key-123',
      );
      final json = config.toJson();
      expect(json.containsKey('apiKey'), isFalse);
      expect(jsonEncode(json), isNot(contains('secret-key-123')));
      final restored = TranslationSearchConfig.fromJson({
        ...json,
        'apiKey': 'old-secret-456',
      });
      expect(restored.apiKey, 'old-secret-456');
      expect(restored.toJson().containsKey('apiKey'), isFalse);
      expect(jsonEncode(restored.toJson()), isNot(contains('old-secret-456')));
    });
  });

  group('watch streak 去重与钳制', () {
    test('同轮次/同 atMs 多次成功只计一次，跨轮才转正且封顶', () {
      const t0 = 1000000;
      recordRouteLatency('gh_qninq', 100, atMs: t0);
      expect(watchProbeStreaks['gh_qninq'], 1);
      // 同 atMs 与同分钟内的另一探针成功不刷高。
      recordRouteLatency('gh_qninq', 90, atMs: t0);
      recordRouteLatency('gh_qninq', 80, atMs: t0 + 30000);
      expect(watchProbeStreaks['gh_qninq'], 1);
      expect(isWatchPromoted('gh_qninq'), isFalse);
      // 下一轮（间隔超过去重窗口）计数转正。
      recordRouteLatency(
        'gh_qninq',
        70,
        atMs: t0 + watchStreakDedupWindowMs + 1,
      );
      expect(watchProbeStreaks['gh_qninq'], watchPromoteStreak);
      expect(isWatchPromoted('gh_qninq'), isTrue);
      // 继续成功封顶不越上限。
      recordRouteLatency(
        'gh_qninq',
        60,
        atMs: t0 + watchStreakDedupWindowMs * 3,
      );
      expect(watchProbeStreaks['gh_qninq'], watchPromoteStreak);
      // 失败清零后同轮成功重新计数。
      recordRouteLatency('gh_qninq', -1, atMs: t0 + 999999);
      expect(isWatchPromoted('gh_qninq'), isFalse);
      recordRouteLatency('gh_qninq', 50, atMs: t0 + 999999);
      expect(watchProbeStreaks['gh_qninq'], 1);
    });

    test('restore 恢复值钳到 watchPromoteStreak 上限', () {
      restoreWatchProbeStreaksJson({'gh_qninq': 99, 'git_669966': 1});
      expect(watchProbeStreaks['gh_qninq'], watchPromoteStreak);
      expect(watchProbeStreaks['git_669966'], 1);
    });
  });
}
