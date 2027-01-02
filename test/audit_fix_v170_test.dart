// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// v1.7.0.0 审计修复回归：下载早停/慢网/seed/平行表/
/// 看门狗解耦、风险键绑定、PendingInstall apkPath、
/// 配置导入 replace、刷项目去重、相关推荐首张、数据
/// 不丢迁移、排版分档与溢出矩阵（尺寸×textScale×粗体
/// 每组合独立 testWidgets）。
library;

import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/config_import.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/install_collect.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/engine/swipe_feed_logic.dart';
import 'package:gitapps/engine/swipe_layout.dart';
import 'package:gitapps/engine/update_logic.dart';
import 'package:gitapps/ui/detail.dart';
import 'package:prism_ui/prism_ui.dart';

Repo repo(String full, {int stars = 0}) => Repo(
  name: full.split('/').last,
  fullName: full,
  ownerLogin: full.split('/').first,
  stars: stars,
);

void main() {
  group('下载错误分类早停（AdGuard 126 条轮换）', () {
    test('本地写入错误 1 次即停，有进度也停', () {
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.localWrite,
          consecutiveHtml: 0,
          deterministicFailures: 1,
          downloadedBytes: 1024,
        ),
        DownloadEarlyStop.localWrite,
      );
    });
    test('网页错误页连续 10 条停，9 条不停', () {
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.htmlErrorPage,
          consecutiveHtml: 9,
          deterministicFailures: 9,
          downloadedBytes: 0,
        ),
        DownloadEarlyStop.none,
      );
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.htmlErrorPage,
          consecutiveHtml: 10,
          deterministicFailures: 10,
          downloadedBytes: 0,
        ),
        DownloadEarlyStop.htmlErrorPages,
      );
    });
    test('确定性失败累计 30 停；已有进度不早停', () {
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.connectionRefused,
          consecutiveHtml: 0,
          deterministicFailures: 30,
          downloadedBytes: 0,
        ),
        DownloadEarlyStop.deterministic,
      );
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.connectionRefused,
          consecutiveHtml: 0,
          deterministicFailures: 99,
          downloadedBytes: 1,
        ),
        DownloadEarlyStop.none,
      );
    });
    test('慢网络不计入确定性早停', () {
      expect(
        isDeterministicFailureKind(DownloadFailureKind.slowNetwork),
        isFalse,
      );
      expect(
        downloadFailureKind(const SocketException('Connection refused')),
        DownloadFailureKind.connectionRefused,
      );
      expect(
        downloadFailureKind(const SocketException('Connection reset by peer')),
        DownloadFailureKind.slowNetwork,
      );
      expect(isConnectionResetError('Connection reset by peer'), isTrue);
    });
    test('写入失败提示给真实原因不一律查存储空间', () {
      final e = FileSystemException(
        'Permission denied',
        '/data/app.apk',
        const OSError('Permission denied', 13),
      );
      final msg = humanizeDownloadError(e);
      expect(msg, contains('13'));
      expect(msg.contains('权限') || msg.contains('permission'), isTrue);
      final full = FileSystemException(
        'No space left on device',
        '/data/app.apk',
        const OSError('No space left on device', 28),
      );
      expect(
        humanizeDownloadError(full).contains('存储空间不足') ||
            humanizeDownloadError(full).contains('Storage full'),
        isTrue,
      );
    });
  });

  group('竞速 seed 校验与平行表重排', () {
    const pk = [0x50, 0x4b, 1, 2, 3];
    test('206+范围覆盖+PK+身份锚（digest/强ETag）才可用', () {
      expect(
        const RaceResult(
          'u',
          1,
          pk,
          rangeEnd: 131071,
          rangeTotal: 1000,
          statusCode: 206,
          etag: '"v1"',
        ).seedUsable(expectedSize: 1000, isApk: true, probeEtag: '"v1"'),
        isTrue,
      );
      // 无 digest 无 ETag 锚：同大小异内容拼进去无从校验，不用。
      expect(
        const RaceResult(
          'u',
          1,
          pk,
          rangeEnd: 131071,
          rangeTotal: 1000,
          statusCode: 206,
        ).seedUsable(expectedSize: 1000, isApk: true),
        isFalse,
      );
    });
    test('200 整包/范围不足/total 不符/非 PK 一律不用', () {
      expect(
        const RaceResult(
          'u',
          1,
          pk,
          rangeEnd: 999,
          rangeTotal: 1000,
          statusCode: 200,
        ).seedUsable(expectedSize: 1000, isApk: true),
        isFalse,
      );
      expect(
        const RaceResult(
          'u',
          1,
          pk,
          rangeEnd: 2,
          rangeTotal: 1000,
          statusCode: 206,
        ).seedUsable(expectedSize: 1000, isApk: true),
        isFalse,
      );
      expect(
        const RaceResult(
          'u',
          1,
          pk,
          rangeEnd: 999,
          rangeTotal: 2000,
          statusCode: 206,
        ).seedUsable(expectedSize: 1000, isApk: true),
        isFalse,
      );
      expect(
        const RaceResult(
          'u',
          1,
          [60, 104, 116, 109, 108],
          rangeEnd: 999,
          rangeTotal: 1000,
          statusCode: 206,
        ).seedUsable(expectedSize: 1000, isApk: true),
        isFalse,
      );
    });
    test('平行表随 urls 同步重排', () {
      expect(reorderParallelByUrls(['a', 'b', 'c'], ['c', 'a'], [1, 2, 3], 0), [
        3,
        1,
      ]);
    });
  });

  group('慢网宽容与看门狗解耦', () {
    test('大陆慢网阈值：停滞60s/慢线24KB/竞速2s/并发4起步', () {
      expect(DownloadEngine.stallSwitchTimeout, const Duration(seconds: 60));
      expect(DownloadEngine.slowLineFloorBps, 24 * 1024);
      expect(raceTimeout, const Duration(milliseconds: 2000));
      expect(
        DownloadEngine.initialWorkers,
        DownloadEngine.maxConnections,
      ); // 首批开满设置线程数
    });
    test('lowSpeed 窗口独立计量可达（慢线窗口已重置）', () {
      final v = downloadStallVerdict(
        lineElapsed: const Duration(minutes: 2),
        hasNewData: true,
        sinceProgress: Duration.zero,
        speedWindowElapsed: const Duration(seconds: 60),
        speedWindowBytes: 1000,
        slowWindowElapsed: const Duration(seconds: 5),
        slowWindowBytes: 1000,
        hasAlternative: true,
        remainingBytes: 10 * 1024 * 1024,
      );
      expect(v, DownloadStall.lowSpeed);
    });
  });

  group('安装链', () {
    test('风险确认键绑定 digest/哈希，内容变键变', () {
      SignatureRiskPrompt p({String d = '', String h = ''}) =>
          SignatureRiskPrompt(
            block: InstallBlockReason.fingerprintMismatch,
            packageName: 'com.x',
            repoFullName: 'a/b',
            tag: 'v1',
            assetName: 'a.apk',
            expectedDigest: d,
            fileSha256: h,
          );
      expect(p(d: 'sha256:aa').confirmKey, isNot(p(d: 'sha256:bb').confirmKey));
      expect(p(h: 'aa').confirmKey, isNot(p(h: 'bb').confirmKey));
      expect(p(d: 'sha256:aa').confirmKey, p(d: 'sha256:aa').confirmKey);
    });
    test('PendingInstall apkPath 往返，旧记录无字段兼容', () {
      const pending = PendingInstall(
        packageName: 'com.x',
        fullName: 'a/b',
        tag: 'v1',
        assetName: 'a.apk',
        apkVersionName: '1',
        apkPath: '/data/dl/real-name.apk',
      );
      expect(
        PendingInstall.fromJson(pending.toJson()).apkPath,
        '/data/dl/real-name.apk',
      );
      final old = pending.toJson()..remove('apkPath');
      expect(PendingInstall.fromJson(old).apkPath, '');
    });
  });

  group('配置导入与去重', () {
    test('replace 仅含翻译不清镜像', () {
      final settings = AppSettings()
        ..customMirrors = const [
          CustomMirror(
            id: 'm1',
            name: 'm1',
            urlTemplate: 'https://m.example.com/{url}',
          ),
        ];
      final plan = parseConfigImport(
        '{"format":"gitapps-route-config","translate":{"engineOrder":["google"]}}',
      );
      expect(plan.hasMirrorSection, isFalse);
      applyConfigImport(settings, plan, replace: true);
      expect(settings.customMirrors.single.id, 'm1');
    });
    test('replace 含镜像段才替换镜像', () {
      final settings = AppSettings()
        ..customMirrors = const [
          CustomMirror(
            id: 'm1',
            name: 'm1',
            urlTemplate: 'https://m.example.com/{url}',
          ),
        ];
      final plan = parseConfigImport(
        '{"format":"gitapps-route-config","mirrors":[]}',
      );
      expect(plan.hasMirrorSection, isTrue);
      applyConfigImport(settings, plan, replace: true);
      expect(settings.customMirrors, isEmpty);
    });
    test('刷项目去重大小写不敏感保序', () {
      final out = filterSwipeItems([
        repo('A/B'),
        repo('a/b'),
        repo('c/d'),
      ], onlyAndroidApk: false);
      expect(out.map((e) => e.fullName), ['A/B', 'c/d']);
    });
    test('相关推荐首张=当前仓库且去重', () {
      final out = relatedFeedItems(repo('a/b'), [
        repo('A/B'),
        repo('c/d'),
        repo('C/D'),
      ]);
      expect(out.map((e) => e.fullName), ['a/b', 'c/d']);
    });
  });

  group('数据不丢（更新迁移纪律）', () {
    test('设置往返保留用户值，旧存档缺字段不重置已有值', () {
      final s = AppSettings()
        ..seedColor = 0xFF30D158
        ..mirrorAutoSwitch = false
        ..lockPortrait = false;
      final back = AppSettings.fromJson(s.toJson());
      expect(back.seedColor, 0xFF30D158);
      expect(back.mirrorAutoSwitch, isFalse);
      expect(back.lockPortrait, isFalse);
      // 旧版存档只有部分字段：已有值保留、缺失走默认。
      final old = AppSettings.fromJson({
        'seedColor': 0xFF30D158,
        'mirrorAutoSwitch': false,
      });
      expect(old.seedColor, 0xFF30D158);
      expect(old.mirrorAutoSwitch, isFalse);
    });
    test('横屏标签栏位置新键缺失默认左、已存右保留', () {
      expect(AppSettings.fromJson(const {}).landscapeDockSide, 'left');
      final s = AppSettings()..landscapeDockSide = 'right';
      expect(AppSettings.fromJson(s.toJson()).landscapeDockSide, 'right');
    });
    test('账号 Token 分键稳定（键名变更必须迁移旧值）', () {
      expect(githubTokenStorageKey('Alice'), githubTokenStorageKey('alice'));
      expect(githubTokenStorageKey('alice'), contains('alice'));
    });
    test('备份恢复危险设置降级且收藏/自定义镜像保留', () async {
      final dir = await Directory.systemTemp.createTemp('audit_fix_backup');
      addTearDown(() => dir.delete(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings
        ..autoInstall = true
        ..backgroundAutoUpdate = true
        ..customMirrors = const [
          CustomMirror(
            id: 'm1',
            name: 'm1',
            urlTemplate: 'https://m.example.com/{url}',
          ),
        ];
      state.favorites['a/b'] = repo('a/b');
      final text = state.exportBackup();
      final restored = AppState(supportDir: dir.path, downloadDir: dir.path);
      restored.importBackup(text);
      expect(restored.settings.autoInstall, isFalse);
      expect(restored.settings.backgroundAutoUpdate, isFalse);
      expect(restored.favorites.keys, contains('a/b'));
      expect(restored.settings.customMirrors.single.id, 'm1');
      expect(restored.backupImportNotice, isNotNull);
    });
  });

  group('排版分档（手机/平板/横屏）', () {
    test('宽度档与列数', () {
      expect(swipeWidthTierFor(360), SwipeWidthTier.compact);
      expect(swipeWidthTierFor(768), SwipeWidthTier.medium);
      expect(swipeWidthTierFor(1280), SwipeWidthTier.expanded);
      expect(heroStatColumns(360), 2);
      expect(heroStatColumns(768), 4);
      expect(detailStatColumns(360), 2);
      expect(detailStatColumns(768), 3);
      expect(swipeCardMaxWidth(1280), 1100);
    });
    test('高度档矮屏砍图不砍数字（intro/图高随档）', () {
      expect(swipeLayoutForHeight(500).tier, SwipeHeightTier.compact);
      expect(swipeLayoutForHeight(500).showDownloadBars, isFalse);
      expect(swipeLayoutForHeight(900).showDownloadBars, isTrue);
    });
  });

  group('横屏顶部空白', () {
    test('矮屏工具栏压缩 48→36，竖屏不变', () {
      expect(pageToolbarHeightFor(360), 36);
      expect(pageToolbarHeightFor(800), 48);
    });
    testWidgets('横屏内容顶部不留大片空白', (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        PrismApp(
          builder: (context, child) => ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: child ?? const SizedBox.shrink(),
          ),
          home: PrismScaffold(
            bar: ScaffoldBar(
              isCompact: false,
              listenable: Listenable.merge(const []),
              loading: ValueNotifier<bool>(false),
              builder: (_) => const AppBar(title: Text('GitApps')),
            ),
            body: Builder(
              builder: (context) => Padding(
                padding: EdgeInsets.only(top: context.contentTopPadding),
                child: const Text('内容首行', key: ValueKey('first')),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final top = tester.getTopLeft(find.byKey(const ValueKey('first'))).dy;
      expect(top, lessThan(80), reason: '横屏内容顶距 $top 应压缩');
    });
  });

  // 溢出矩阵：尺寸 × textScale × 粗体，每组合独立
  // testWidgets（同 test 内循环溢出只报一次会漏）。
  // 用与推荐卡同口径的 Hero 格（列数函数+FittedBox
  // 缩放+短标签）验证统计格不截断不溢出。
  final sizes = <(String, Size)>[
    ('手机矮屏360x560', const Size(360, 560)),
    ('手机360x800', const Size(360, 800)),
    ('窄屏320x640', const Size(320, 640)),
    ('手机横屏800x360', const Size(800, 360)),
    ('平板竖屏768x1024', const Size(768, 1024)),
    ('平板横屏1280x800', const Size(1280, 800)),
  ];
  for (final (name, size) in sizes) {
    for (final scale in [1.0, 1.3]) {
      for (final bold in [false, true]) {
        testWidgets('溢出矩阵 $name scale=$scale bold=$bold', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final cells = [
            ('下载', '123.4万'),
            ('★ 星标', '18.6万'),
            ('最新', 'v1.7.0.0'),
            ('更新', '2026-12-27'),
          ];
          final columns = heroStatColumns(size.width);
          await tester.pumpWidget(
            PrismApp(
              home: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(scale),
                  boldText: bold,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 80, 20),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'AdGuard for Android 超长软件名测试标题',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: bold
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                        const Text('介绍文字不应与标题重叠，功能标签与统计格完整显示。', maxLines: 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final t in ['广告拦截', '隐私保护', '开源', '安卓', '工具'])
                              Chip(label: t),
                          ],
                        ),
                        for (var i = 0; i < cells.length; i += columns)
                          Row(
                            children: [
                              for (var j = 0; j < columns; j++)
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                      right: 6,
                                      bottom: 6,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          cells[i + j].$1,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        FittedBox(
                                          fit: BoxFit.scaleDown,
                                          alignment: Alignment.centerLeft,
                                          child: Text(
                                            cells[i + j].$2,
                                            maxLines: 1,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(find.text('18.6万'), findsOneWidget);
          expect(find.text('v1.7.0.0'), findsOneWidget);
          expect(find.text('2026-12-27'), findsOneWidget);
        });
      }
    }
  }
}
