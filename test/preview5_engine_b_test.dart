// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 预览版5 引擎同步 B 单测：新鲜度合并/releases 官方优先 100/
/// 真截止/镜像与探索缓存口径/身份分级挑包/修订段/资产身份否决/
/// 下载限流慢启动探针退单/install_collect 三函数（iOS 语义）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/install_collect.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recognition_logic.dart';
import 'package:gitapps/engine/update_logic.dart';

ReleaseAsset asset(String name, [int size = 10000000]) =>
    ReleaseAsset(name: name, size: size, url: 'https://example.com/$name');

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() {
    L10n.setting = 'system';
    routeLatencyMs.clear();
    routeLatencyAtMs.clear();
  });

  group('models copyWith/updatedAt', () {
    test('copyWith 可改新鲜度字段且不丢其余字段', () {
      const repo = Repo(
        name: 'Foo',
        fullName: 'a/Foo',
        ownerLogin: 'a',
        stars: 6,
        latestTag: 'v1',
        hasIosInstaller: true,
      );
      final merged = repo.copyWith(
        stars: 10,
        licenseName: 'MIT',
        language: 'Swift',
        topics: ['ios'],
        defaultBranch: 'main',
        updatedAt: '2026-12-25T00:00:00Z',
        pushedAt: '2026-12-24T00:00:00Z',
        openIssues: 3,
        homepage: 'https://example.com',
      );
      expect(merged.stars, 10);
      expect(merged.licenseName, 'MIT');
      expect(merged.updatedAt, contains('2026-12-25'));
      expect(merged.latestTag, 'v1');
      expect(merged.hasIosInstaller, isTrue);
    });
    test('ReleaseAsset.updatedAt 默认空、可携带', () {
      expect(asset('a.ipa').updatedAt, '');
      const a = ReleaseAsset(
        name: 'a.tipa',
        size: 1,
        url: 'u',
        updatedAt: '2026-12-25T00:00:00Z',
      );
      expect(a.isIpa, isTrue);
      expect(a.updatedAt, isNotEmpty);
    });
    test('formatCount 进位不出现 1000.0k/10000.0万', () {
      L10n.setting = 'en';
      expect(formatCount(999950), '1M');
      L10n.setting = 'zh';
      expect(formatCount(99999500), '1亿');
    });
  });

  group('api 新鲜度/releases/真截止/镜像补充', () {
    test('mergeRepoFreshness GitHub 为准、后端补最新版与安装包标记', () {
      const backend = Repo(
        name: 'Foo',
        fullName: 'a/Foo',
        ownerLogin: 'a',
        description: '旧简介',
        stars: 6,
        latestTag: 'v2',
        downloadCount: 100,
        hasIosInstaller: true,
      );
      const github = Repo(
        name: 'Foo',
        fullName: 'a/Foo',
        ownerLogin: 'a',
        description: '新简介',
        stars: 10,
        forks: 2,
        licenseName: 'MIT',
      );
      final merged = mergeRepoFreshness(backend, github);
      expect(merged.stars, 10);
      expect(merged.description, '新简介');
      expect(merged.latestTag, 'v2');
      expect(merged.downloadCount, 100);
      expect(merged.hasIosInstaller, isTrue);
      expect(mergeRepoFreshness(null, github).stars, 10);
      expect(mergeRepoFreshness(backend, null).stars, 6);
      // GitHub 侧 0（字段缺失口径）不覆盖后端真值。
      const githubZero = Repo(name: 'Foo', fullName: 'a/Foo', ownerLogin: 'a');
      expect(mergeRepoFreshness(backend, githubZero).stars, 6);
    });
    test('releases 官方与后端兜底同上限 100', () {
      expect(Api.releasesPerPage, 100);
      expect(
        Api.githubReleasesPath('a', 'Foo'),
        'repos/a/Foo/releases?per_page=100',
      );
      expect(
        Api.backendReleasesPath('a', 'Foo'),
        'releases/a/Foo?page=1&per_page=100',
      );
    });
    test('apiRouteBudget 三者取最小、剩余非正为零', () {
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: const Duration(seconds: 45),
        ),
        apiRouteBudgetCap,
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 5),
          remain: const Duration(seconds: 45),
        ),
        const Duration(seconds: 5),
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: const Duration(seconds: 3),
        ),
        const Duration(seconds: 3),
      );
      expect(
        apiRouteBudget(
          requested: const Duration(seconds: 25),
          remain: Duration.zero,
        ),
        Duration.zero,
      );
      expect(apiMaxBodyBytes, 16 * 1024 * 1024); // iOS 有界读保留
    });
    test('backendSupplementaryMirrors 只收 https 且去重', () {
      Mirror m(String id, String tpl) =>
          Mirror(id: id, name: id, urlTemplate: tpl);
      final out = backendSupplementaryMirrors(
        [
          m('new1', 'https://m1.example/{url}'),
          m('new2', 'http://m2.example/{url}'),
          m('new3', 'https://m1.example/{url}'),
          m('new4', 'https://existing.example/{url}'),
        ],
        existingTemplates: {'https://existing.example/{url}'},
      );
      expect(out.map((e) => e.id), ['new1']);
    });
    test('httpGetTextCapped 真截止/body 上限/状态码', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.uri.path == '/slow') {
          await Future<void>.delayed(const Duration(seconds: 2));
          req.response.write('{}');
        } else if (req.uri.path == '/big') {
          req.response.write('x' * 100);
        } else if (req.uri.path == '/404') {
          req.response.statusCode = 404;
          req.response.write('nope');
        } else {
          req.response.write('{"ok":true}');
        }
        await req.response.close();
      });
      final base = 'http://${server.address.host}:${server.port}';
      expect(
        await httpGetTextCapped(
          '$base/ok',
          timeout: const Duration(seconds: 5),
        ),
        '{"ok":true}',
      );
      final sw = Stopwatch()..start();
      await expectLater(
        httpGetTextCapped(
          '$base/slow',
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(isA<ApiException>()),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      await expectLater(
        httpGetTextCapped(
          '$base/big',
          timeout: const Duration(seconds: 5),
          maxBytes: 10,
        ),
        throwsA(isA<ApiException>()),
      );
      await expectLater(
        httpGetTextCapped('$base/404', timeout: const Duration(seconds: 5)),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'code', 404)),
      );
    });
  });

  group('mirrors 扩池/延迟单一数据源/探针收紧', () {
    test('扩池到 94 且 githubproxy_cc 默认开', () {
      expect(builtinMirrors.length, 94);
      expect(mirrorById('githubproxy_cc')?.defaultEnabled, isTrue);
      expect(routeProbeUserAgent, Api.userAgent);
    });
    test('mirrorLatencyMs 与 routeLatencyMs 同一对象、旧快照不盖新值', () {
      recordRouteLatency('m1', 120, atMs: 2000);
      expect(mirrorLatencyMs['m1'], 120);
      restoreRouteLatencyJson({
        'm1': 999,
        '_at': {'m1': 1000},
      });
      expect(routeLatencyMs['m1'], 120);
      restoreRouteLatencyJson({'m2': 50}); // 无时刻旧文件可填空缺
      expect(routeLatencyMs['m2'], 50);
      final json = routeLatencyToJson();
      expect(json['m1'], 120);
      expect((json['_at'] as Map)['m1'], 2000);
    });
    test('isRouteProbeSuccess 仅 200/206 非 html', () {
      expect(isRouteProbeSuccess(200, 'image/x-icon'), isTrue);
      expect(isRouteProbeSuccess(206, 'application/octet-stream'), isTrue);
      expect(isRouteProbeSuccess(200, 'text/html; charset=utf-8'), isFalse);
      expect(isRouteProbeSuccess(404, 'image/x-icon'), isFalse);
      expect(isRouteProbeSuccess(302, null), isFalse);
      expect(isRouteProbeSuccess(403, 'text/html'), isFalse);
    });
  });

  group('recognition 取新', () {
    test('mergeCandidateMeta 最新版取高、otherFresher 取实时星标简介', () {
      const base = MatchCandidate(
        owner: 'a',
        repo: 'Foo',
        confidence: 0.9,
        stars: 6,
        description: '旧',
        latestTag: 'v1.0',
      );
      const other = MatchCandidate(
        owner: 'a',
        repo: 'Foo',
        confidence: 0.5,
        stars: 10,
        description: '新',
        latestTag: 'v2.0',
      );
      final merged = mergeCandidateMeta(base, other);
      expect(merged.latestTag, 'v2.0');
      expect(merged.stars, 10);
      expect(merged.description, '旧');
      final fresher = mergeCandidateMeta(base, other, otherFresher: true);
      expect(fresher.description, '新');
      // 旧 latestTag 不盖新。
      expect(mergeCandidateMeta(other, base).latestTag, 'v2.0');
    });
  });

  group('update_logic 平台/身份/修订/资产身份', () {
    test('DownloadPlatform 默认 iOS、认 .ipa/.tipa、排除模拟器', () {
      expect(DownloadPlatform.fromId(null), DownloadPlatform.ios);
      expect(DownloadPlatform.fromId('bogus'), DownloadPlatform.ios);
      expect(
        assetMatchesPlatform(asset('Foo.ipa'), DownloadPlatform.ios),
        isTrue,
      );
      expect(
        assetMatchesPlatform(asset('Foo.tipa'), DownloadPlatform.ios),
        isTrue,
      );
      expect(
        assetMatchesPlatform(asset('Foo-simulator.ipa'), DownloadPlatform.ios),
        isFalse,
      );
      expect(
        assetMatchesPlatform(asset('Foo.apk'), DownloadPlatform.ios),
        isFalse,
      );
      expect(
        assetMatchesPlatform(asset('Foo.apk'), DownloadPlatform.android),
        isTrue,
      );
      final plan = cardDownloadPlan(
        hasUpdate: true,
        selectedPlatform: DownloadPlatform.windows,
      );
      expect(plan.platform, DownloadPlatform.ios);
      expect(plan.isUpdate, isTrue);
    });
    test('身份分级：安装包压模块包、跟随上次资产、变体歧义不乱选', () {
      final picked = pickAsset([
        asset('Foo-module.ipa', 1000),
        asset('Foo-installer.ipa', 9000000),
      ], TargetArch.arm64);
      expect(picked.asset?.name, 'Foo-installer.ipa');
      final follow = pickAsset(
        [asset('Foo-lite.ipa', 1000), asset('Foo-full.ipa', 9000000)],
        TargetArch.arm64,
        previousAssetName: 'Foo-v1-full.ipa',
      );
      expect(follow.asset?.name, 'Foo-full.ipa');
      final ambiguous = pickAsset([
        asset('Foo-trollstore.ipa'),
        asset('Foo-sideload.ipa'),
      ], TargetArch.arm64);
      expect(ambiguous.asset, isNull);
      expect(ambiguous.reason, contains('手动选择'));
      expect(
        assetIdentityRank('Foo-tweak.ipa'),
        greaterThan(assetIdentityRank('Foo.ipa')),
      );
    });
    test('pickPlatformAsset iOS 走 IPA 挑包、filterReleases 默认 iOS', () {
      final picked = pickPlatformAsset(
        [asset('Foo.apk'), asset('Foo.tipa')],
        DownloadPlatform.ios,
        TargetArch.arm64,
      );
      expect(picked.asset?.name, 'Foo.tipa');
      final releases = [
        Release(tag: 'v2', assets: [asset('Foo.ipa')]),
        Release(tag: 'v1', prerelease: true, assets: [asset('Foo.apk')]),
      ];
      expect(
        filterReleases(releases, ReleaseListFilter.withApk).map((r) => r.tag),
        ['v2'],
      );
    });
    test('版本修订段全序', () {
      expect(compareVersionTags('oss-179.r2', 'oss-179.r1'), greaterThan(0));
      expect(compareVersionTags('1.0-hotfix2', '1.0'), greaterThan(0));
      expect(compareVersionTags('1.0-hotfix2', '1.0.1'), lessThan(0));
      expect(compareVersionTags('1.0a2', '1.0a1'), greaterThan(0));
      expect(compareVersionTags('oss-98.r530', 'oss-179'), lessThan(0));
      expect(normalizeVersion('1.0-hotfix2'), '1.0');
    });
    test('资产身份/否决/build 语义', () {
      expect(
        compareAssetIdentity(
          baselineDigest: 'sha256:aa',
          currentDigest: 'aa',
          baselineUpdatedAt: '2026-01-01T00:00:00Z',
          currentUpdatedAt: '2026-02-01T00:00:00Z',
        ),
        AssetIdentityChange.unchanged,
      );
      expect(
        compareAssetIdentity(baselineSize: 10, currentSize: 11),
        AssetIdentityChange.changed,
      );
      expect(
        compareAssetIdentity(baselineSize: 10, currentSize: 10),
        AssetIdentityChange.unknown,
      );
      expect(
        sameAssetIdentity(
          baselineFullName: 'a/Foo',
          baselineTag: 'v1',
          baselineAssetName: 'Foo.ipa',
          baselineDigest: 'sha256:aa',
          currentFullName: 'a/Foo',
          currentTag: 'v2',
          currentAssetName: 'Bar.ipa',
          currentDigest: 'aa',
        ),
        isTrue,
      );
      // 降级类否决在已装降到资产 build 以下时放行，其余不放行。
      expect(
        assetVetoApplies(
          sameAsset: true,
          vetoAssetVersionCode: 5,
          vetoInstalledVersionCode: 9,
          installedVersionCode: 3,
        ),
        isFalse,
      );
      expect(
        assetVetoApplies(
          sameAsset: true,
          vetoAssetVersionCode: 5,
          vetoInstalledVersionCode: 3,
          installedVersionCode: 3,
        ),
        isTrue,
      );
      expect(assetVetoApplies(sameAsset: false), isFalse);
      expect(
        isDowngradePackage(ipaVersionCode: 3, installedVersionCode: 5),
        isTrue,
      );
      expect(
        isDowngradePackage(ipaVersionCode: 0, installedVersionCode: 5),
        isFalse,
      );
      expect(assetNameVersion('Foo-v1.9.2-release.ipa'), '1.9.2');
      expect(assetNameVersion('Foo-arm64-v8a.ipa'), isNull);
    });
    test('compareVersions build 已知定论、未知明示待复核', () {
      final hotfix = compareVersions(
        latestTag: 'v1.0',
        installedVersion: '1.0',
        latestVersionCode: 12,
        installedVersionCode: 10,
      );
      expect(hotfix.verdict, VersionVerdict.newer);
      expect(hotfix.assetRecheckNeeded, isFalse);
      final unknown = compareVersions(
        latestTag: 'v2.0',
        installedVersion: '1.0',
      );
      expect(unknown.verdict, VersionVerdict.newer);
      expect(unknown.assetRecheckNeeded, isTrue);
      final sameChanged = compareVersions(
        latestTag: 'v1.0',
        installedVersion: '1.0',
        assetChange: AssetIdentityChange.changed,
      );
      expect(sameChanged.verdict, VersionVerdict.upToDate);
      expect(sameChanged.assetRecheckNeeded, isTrue);
    });
  });

  group('downloader 文件名/限流/探针/autoUncompress', () {
    test('文件名 UTF-8 截断 ≤200 字节保留 .ipa', () {
      final name = safeDownloadFileName('${'应' * 100}.ipa');
      expect(utf8.encode(name).length, lessThanOrEqualTo(200));
      expect(name, endsWith('.ipa'));
    });
    test('限流错误不判整线死亡', () {
      for (final code in [403, 408, 416, 429]) {
        final e = HttpException('range not honored: $code');
        expect(isRateLimitLineError(e), isTrue, reason: '$code');
        expect(isFatalLineError(e), isFalse, reason: '$code');
      }
      expect(
        isFatalLineError(const HttpException('range not honored: 404')),
        isTrue,
      );
      expect(DownloadEngine.initialWorkers, 8);
    });
    test('探针被拒退单连接真试且 autoUncompress=false', () async {
      final body = <int>[0x50, 0x4b, 3, 4, ...List.filled(1000, 7)];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        if (req.headers.value(HttpHeaders.rangeHeader) == 'bytes=0-0') {
          req.response.statusCode = 403;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html>blocked</html>');
        } else {
          req.response.headers.contentType = ContentType.binary;
          req.response.contentLength = body.length;
          req.response.add(body);
        }
        await req.response.close();
      });
      final dir = await Directory.systemTemp.createTemp('p5b_probe');
      addTearDown(() => dir.delete(recursive: true));
      final clients = <HttpClient>[];
      final engine = DownloadEngine(
        clientFactory: () {
          final c = HttpClient();
          clients.add(c);
          return c;
        },
      );
      final dest = File('${dir.path}/Foo.ipa');
      await engine.download(
        ['http://${server.address.host}:${server.port}/Foo.ipa'],
        dest,
        expectedSize: body.length,
        connections: 4,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), body);
      expect(clients, isNotEmpty);
      expect(clients.every((c) => !c.autoUncompress), isTrue);
    });
    test('分片限流一块回队尾降并发后仍下满（慢启动）', () async {
      final total = 4 * 1024 * 1024 + 12345;
      final body = List<int>.generate(total, (i) => i % 251);
      body[0] = 0x50;
      body[1] = 0x4b;
      final rejected = <String>{};
      var concurrent = 0;
      var maxConcurrent = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader) ?? '';
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        if (range == 'bytes=0-0') {
          req.response.statusCode = 206;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-0/$total',
          );
          req.response.add([body[0]]);
          await req.response.close();
          return;
        }
        concurrent++;
        if (concurrent > maxConcurrent) maxConcurrent = concurrent;
        try {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          final start = int.parse(m!.group(1)!);
          final end = m.group(2)!.isEmpty ? total - 1 : int.parse(m.group(2)!);
          // 首块与第三块首次请求回 403 并发限流，之后正常；
          // 其余块正常进数据（整线零数据看门狗不误杀）。
          if ((start == 0 || start == 2 * 256 * 1024) && rejected.add(range)) {
            req.response.statusCode = 403;
            req.response.write('rate limited');
          } else {
            req.response.statusCode = 206;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$total',
            );
            req.response.add(body.sublist(start, end + 1));
          }
          await req.response.close();
        } finally {
          concurrent--;
        }
      });
      final dir = await Directory.systemTemp.createTemp('p5b_seg');
      addTearDown(() => dir.delete(recursive: true));
      final dest = File('${dir.path}/Foo.tipa');
      await DownloadEngine().download(
        ['http://${server.address.host}:${server.port}/Foo.tipa'],
        dest,
        expectedSize: total,
        connections: 32,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.length(), total);
      expect(maxConcurrent, lessThan(32));
    });
  });

  group('install_collect 三函数', () {
    test('githubReleaseFromUrl 只认 github.com Release 地址', () {
      expect(
        githubReleaseFromUrl(
          'https://github.com/a/Foo/releases/download/v1.0/Foo.ipa',
        ),
        (fullName: 'a/Foo', tag: 'v1.0'),
      );
      expect(
        githubReleaseFromUrl(
          'https://mirror.example/a/Foo/releases/download/v1/Foo.ipa',
        ),
        isNull,
      );
      expect(githubReleaseFromUrl('https://github.com/a/Foo'), isNull);
    });
    test('downloadedPackageMatchesInstalled build/时间证据', () {
      const installed = InstalledApp(
        label: 'Foo',
        packageName: 'com.a.foo',
        versionName: '1.0',
        versionCode: 12,
        lastUpdateTime: 2000,
      );
      expect(
        downloadedPackageMatchesInstalled(
          installed: installed,
          ipaVersionCode: 12,
          ipaVersionName: '1.0',
          downloadedAtMs: 3000,
        ),
        isTrue,
      );
      expect(
        downloadedPackageMatchesInstalled(
          installed: installed,
          ipaVersionCode: 99,
          ipaVersionName: '2.0',
          downloadedAtMs: 3000,
        ),
        isFalse,
      );
      expect(
        downloadedPackageMatchesInstalled(
          installed: installed,
          ipaVersionCode: 99,
          ipaVersionName: '2.0',
          downloadedAtMs: 1000,
        ),
        isTrue,
      );
      expect(
        downloadedPackageMatchesInstalled(
          installed: null,
          ipaVersionCode: 12,
          ipaVersionName: '1.0',
          downloadedAtMs: 1000,
        ),
        isFalse,
      );
    });
    test('directLinkedFullName 优先级与解除墓碑', () {
      String? link({
        bool isSelf = false,
        String? status,
        String? match,
        String? linked,
        String? record,
        String? pending,
      }) => directLinkedFullName(
        isSelf: isSelf,
        selfRepo: 'lhjyxy/GitApps',
        matchStatus: status,
        matchFullName: match,
        matchLinkedFullName: linked,
        installRecordFullName: record,
        pendingFullName: pending,
      );
      expect(link(isSelf: true), 'lhjyxy/GitApps');
      expect(link(isSelf: true, status: 'unlinked'), isNull);
      expect(
        link(status: 'confirmed', match: 'a/Foo', record: 'b/Bar'),
        'a/Foo',
      );
      expect(link(record: 'b/Bar', pending: 'c/Baz'), 'b/Bar');
      expect(link(pending: 'c/Baz', linked: 'd/Qux'), 'c/Baz');
      expect(link(linked: 'd/Qux'), 'd/Qux');
      expect(link(status: 'unlinked', pending: 'c/Baz'), isNull);
    });
  });
}
