// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/download/download.dart';

WindowsAsset asset(String name, {int size = 1000}) => WindowsAsset(
  name: name,
  url: 'https://github.com/o/r/releases/$name',
  size: size,
);

void main() {
  group('资产挑选：只认 Windows 包', () {
    test('优先级 Setup > msi/msix > exe > windows zip', () {
      final picked = pickBestWindowsAsset([
        asset('app-windows-x64.zip'),
        asset('app-x64.exe'),
        asset('app-x64.msix'),
        asset('app-x64.msi'),
        asset('app-Setup-x64.exe'),
      ]);
      expect(picked!.name, 'app-Setup-x64.exe');
      expect(
        pickBestWindowsAsset([
          asset('app-windows-x64.zip'),
          asset('app-x64.msi'),
        ])!.name,
        'app-x64.msi',
      );
      expect(
        pickBestWindowsAsset([
          asset('app-windows-x64.zip'),
          asset('app-x64.exe'),
        ])!.name,
        'app-x64.exe',
      );
      expect(
        pickBestWindowsAsset([
          asset('app-portable-x64.exe'),
          asset('app-x64.exe'),
        ])!.name,
        'app-x64.exe',
      );
    });

    test('绝不 apk：只有 apk 时返回 null，apk 不进排序列表', () {
      expect(pickBestWindowsAsset([asset('app-arm64-v8a.apk')]), isNull);
      final sorted = sortWindowsAssets([
        asset('app.apk'),
        asset('app-windows-x64.zip'),
      ]);
      expect(sorted.map((a) => a.name), ['app-windows-x64.zip']);
      expect(
        classifyWindowsAsset('app.apk').rejection,
        WindowsAssetRejection.androidPackage,
      );
    });

    test('其它平台包与无标记 zip/7z/校验文件一律拒绝', () {
      for (final name in [
        'app-linux-x64.zip',
        'app-macos-arm64.zip',
        'app-darwin-x64.tar.gz',
        'app-x64.deb',
        'app-arm64.dmg',
        'app.AppImage',
        'app-1.0.zip', // 裸 zip 无 Windows 证据
        'app-windows-x64.7z', // 本批只认 windows zip
        'app-windows-x64.zip.sha256',
        'app-source.zip',
        'checksums.txt',
      ]) {
        expect(isWindowsDownloadable(name), isFalse, reason: name);
      }
      expect(
        classifyWindowsAsset('app-1.0.zip').rejection,
        WindowsAssetRejection.archiveWithoutWindowsMarker,
      );
      expect(isWindowsDownloadable('app-win64.zip'), isTrue);
      expect(isWindowsDownloadable('app-msvc-x64.zip'), isTrue);
    });

    test('Setup 识别含驼峰粘连，setuptools 不误判', () {
      expect(
        classifyWindowsPackage('FooSetup.exe'),
        WindowsPackageKind.setupExe,
      );
      expect(
        classifyWindowsPackage('foo-installer.exe'),
        WindowsPackageKind.setupExe,
      );
      expect(classifyWindowsPackage('setuptools.exe'), WindowsPackageKind.exe);
    });
  });

  group('架构自动匹配', () {
    test('x64 本机选 x64，arm64 包不兼容绝不选中', () {
      final picked = pickBestWindowsAsset([
        asset('app-Setup-arm64.exe'),
        asset('app-windows-x64.zip'),
      ]);
      expect(picked!.name, 'app-windows-x64.zip');
      expect(pickBestWindowsAsset([asset('app-Setup-arm64.exe')]), isNull);
    });

    test('arm64 本机优先原生 arm64，同类型胜过 x64 模拟', () {
      final picked = pickBestWindowsAsset([
        asset('app-x64.msi'),
        asset('app-arm64.msi'),
      ], hostArch: WindowsHostArch.arm64);
      expect(picked!.name, 'app-arm64.msi');
      // 只有 x64 包时 arm64 本机可模拟运行，照常选中。
      expect(
        pickBestWindowsAsset([
          asset('app-Setup-x64.exe'),
        ], hostArch: WindowsHostArch.arm64)!.name,
        'app-Setup-x64.exe',
      );
    });

    test('环境值归一与架构分类', () {
      expect(windowsHostArchFromValue('AMD64'), WindowsHostArch.x64);
      expect(windowsHostArchFromValue('ARM64'), WindowsHostArch.arm64);
      expect(windowsHostArchFromValue(null), WindowsHostArch.x64);
      expect(classifyWindowsArch('app-x86_64.exe'), WindowsArch.x64);
      expect(classifyWindowsArch('app-win-arm64.zip'), WindowsArch.arm64);
      expect(classifyWindowsArch('app-x64-arm64.zip'), WindowsArch.universal);
      expect(classifyWindowsArch('app-riscv64.zip'), WindowsArch.other);
    });

    test('静默参数只认确证家族，安装计划分流', () {
      expect(silentArgsFor('app-x64.msi'), '/qn /norestart');
      expect(silentArgsFor('app-nsis-Setup.exe'), '/S');
      expect(silentArgsFor('app-Setup.exe'), isNull);
      expect(silentArgsFor('app-windows-x64.zip'), isNull);
      expect(
        planWindowsInstall('app-x64.msix').action,
        WindowsInstallAction.openMsix,
      );
      expect(
        planWindowsInstall('app-windows-x64.zip').action,
        WindowsInstallAction.extractArchive,
      );
      expect(
        planWindowsInstall('app.apk').action,
        WindowsInstallAction.openWithSystem,
      );
      expect(authenticodeStatusOf('signed'), AuthenticodeStatus.signed);
      expect(authenticodeStatusOf('???'), AuthenticodeStatus.unknown);
    });
  });

  group('镜像 URL 改写', () {
    const route = MirrorRoute(
      id: 'gh_proxy',
      urlTemplate: 'https://gh-proxy.org/{url}',
    );
    const assetUrl =
        'https://github.com/o/r/releases/download/v1/app-Setup-x64.exe';

    test('模板四种占位符改写', () {
      expect(route.tryApply(assetUrl), 'https://gh-proxy.org/$assetUrl');
      const pathRoute = MirrorRoute(
        id: 'p',
        urlTemplate: 'https://mirror.example/gh{path}',
      );
      expect(
        pathRoute.tryApply(assetUrl),
        'https://mirror.example/gh/o/r/releases/download/v1/app-Setup-x64.exe',
      );
      const noScheme = MirrorRoute(
        id: 'n',
        urlTemplate: 'https://mirror.example/{urlWithoutScheme}',
      );
      expect(
        noScheme.tryApply(assetUrl),
        'https://mirror.example/github.com/o/r/releases/download/v1/app-Setup-x64.exe',
      );
    });

    test('非法模板/黑名单/非 GitHub 目标 fail-closed 返回 null', () {
      expect(
        const MirrorRoute(
          id: 'x',
          urlTemplate: 'http://m.example/{url}',
        ).tryApply(assetUrl),
        isNull,
      );
      expect(
        const MirrorRoute(
          id: 'x',
          urlTemplate: 'https://gitproxy.click/{url}',
        ).tryApply(assetUrl),
        isNull,
      );
      expect(
        const MirrorRoute(
          id: 'x',
          urlTemplate: 'https://sub.ghpr.cc/{url}',
        ).tryApply(assetUrl),
        isNull,
      );
      expect(route.tryApply('https://example.com/file.exe'), isNull);
      expect(route.tryApply('http://github.com/o/r/file.exe'), isNull);
      expect(isValidMirrorTemplate('https://m.example/{url}{path}'), isFalse);
      expect(isValidMirrorTemplate('https://m.example/{bogus}'), isFalse);
      expect(isValidMirrorTemplate('https://github.com/{url}'), isFalse);
      expect(isBannedMirrorHost('notgitproxy.click'), isFalse);
      expect(isBannedMirrorHost('gitproxy.click.'), isTrue);
    });

    test('解析顺序/禁用/观察线门控', () {
      const routes = [
        MirrorRoute(id: 'a', urlTemplate: 'https://a.example/{url}'),
        MirrorRoute(id: 'b', urlTemplate: 'https://b.example/{url}'),
        MirrorRoute(id: 'c', urlTemplate: 'https://c.example/{url}'),
      ];
      final resolved = resolveMirrorRoutes(
        routes,
        order: ['c', 'a'],
        disabledIds: {'a'},
        unpromotedWatchIds: {'b'},
      );
      expect(resolved.map((r) => r.id), ['c']);
      final withWatch = resolveMirrorRoutes(
        routes,
        unpromotedWatchIds: {'b'},
        includeUnpromotedWatch: true,
      );
      expect(withWatch.map((r) => r.id), ['a', 'b', 'c']);
      expect(
        isWatchPromoted(isWatchPool: true, consecutiveProbeSuccesses: 2),
        isTrue,
      );
      expect(
        isWatchPromoted(isWatchPool: true, consecutiveProbeSuccesses: 1),
        isFalse,
      );
    });
  });

  group('竞速评分', () {
    test('三档+吞吐惩罚排序：测通快线 > 未测 > 测失败，滴漏线垫后', () {
      const routes = [
        MirrorRoute(id: 'dead', urlTemplate: 'https://d.example/{url}'),
        MirrorRoute(id: 'unmeasured', urlTemplate: 'https://u.example/{url}'),
        MirrorRoute(id: 'drip', urlTemplate: 'https://s.example/{url}'),
        MirrorRoute(id: 'fast', urlTemplate: 'https://f.example/{url}'),
      ];
      final sorted = sortRoutesByScore(
        routes,
        latencyMs: {'dead': -1, 'drip': 50, 'fast': 200},
        throughputBps: {'drip': 10 * 1024, 'fast': 1024 * 1024},
      );
      expect(sorted.map((r) => r.id), ['fast', 'drip', 'unmeasured', 'dead']);
      expect(routeScoreMs(100, null), 400);
      expect(
        routeSampleThroughputBps(
          bytes: 100,
          elapsed: const Duration(seconds: 1),
        ),
        0,
      );
      expect(ewmaThroughputBps(100, 0), 100);
      expect(ewmaThroughputBps(100, 300), 200);
    });

    test('竞速排序/重排/平行表对位', () {
      final ranked = rankRaceResults(const [
        RaceResult('direct', 100, []),
        RaceResult('mirror', 500, []),
        RaceResult('slow', 100, []),
      ]);
      expect(ranked.map((r) => r.url), ['mirror', 'direct', 'slow']);
      expect(reorderByRace(['direct', 'mirror', 'unraced'], ranked), [
        'mirror',
        'direct',
        'slow',
        'unraced',
      ]);
      expect(reorderParallelByUrls(['a', 'b'], ['b', 'c', 'a'], [1, 2], 0), [
        2,
        0,
        1,
      ]);
    });

    test('seed 复用身份锚定：无 digest 须强 ETag 一致，zip 查 PK', () {
      const seed = RaceResult(
        'u',
        100,
        [0x50, 0x4b, 1, 2],
        rangeEnd: 3,
        rangeTotal: 1000,
        statusCode: 206,
        etag: '"abc"',
      );
      expect(
        seed.seedUsable(
          expectedSize: 1000,
          requireZipHeader: true,
          probeEtag: 'abc',
        ),
        isTrue,
      );
      expect(
        seed.seedUsable(expectedSize: 1000, probeEtag: 'W/"abc"'),
        isFalse,
      );
      expect(seed.seedUsable(expectedSize: 999, probeEtag: 'abc'), isFalse);
      expect(
        seed.seedUsable(
          expectedSize: 1000,
          expectedDigest: 'sha256:${'0' * 64}',
        ),
        isTrue,
      );
      expect(strongEtagValue('W/"x"'), '');
      expect(isRouteProbeSuccess(200, 'text/html; charset=utf-8'), isFalse);
      expect(isProbeFaviconContent([0x89, 0x50, 0x4e, 0x47]), isTrue);
      expect(isProbeFaviconContent('<html>'.codeUnits), isFalse);
    });

    test('topMirrorDownloadLinks 去重并跳过非法线路', () {
      const url = 'https://github.com/o/r/releases/download/v1/app.exe';
      final links = topMirrorDownloadLinks(url, const [
        MirrorRoute(id: 'bad', urlTemplate: 'http://bad.example/{url}'),
        MirrorRoute(id: 'ok', urlTemplate: 'https://ok.example/{url}'),
        MirrorRoute(id: 'dup', urlTemplate: 'https://ok.example/{url}'),
      ]);
      expect(links.length, 1);
      expect(links.single.route.id, 'ok');
    });
  });

  group('停滞判定', () {
    test('零数据/尾部 5 秒/整线无进展', () {
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(seconds: 11),
          hasNewData: false,
          sinceProgress: Duration.zero,
          speedWindowElapsed: Duration.zero,
          speedWindowBytes: 0,
        ),
        DownloadStall.zeroByte,
      );
      // 尾部剩余 ≤1MB：5 秒无新字节即判停滞，不等 60 秒。
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(minutes: 1),
          hasNewData: true,
          sinceProgress: const Duration(seconds: 5),
          speedWindowElapsed: Duration.zero,
          speedWindowBytes: 0,
          remainingBytes: 512 * 1024,
        ),
        DownloadStall.noProgress,
      );
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(minutes: 1),
          hasNewData: true,
          sinceProgress: const Duration(seconds: 30),
          speedWindowElapsed: Duration.zero,
          speedWindowBytes: 0,
          remainingBytes: 50 * 1024 * 1024,
        ),
        DownloadStall.none,
      );
    });

    test('慢线相对阈值与低速假活，快下完不换线', () {
      // 45 秒窗口只下 45*10KB，远低于 24KB/s 下限且剩余大。
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(minutes: 2),
          hasNewData: true,
          sinceProgress: Duration.zero,
          speedWindowElapsed: const Duration(seconds: 45),
          speedWindowBytes: 45 * 10 * 1024,
          hasAlternative: true,
          remainingBytes: 100 * 1024 * 1024,
        ),
        DownloadStall.slowLine,
      );
      // 剩余按当前速度 3 分钟内能下完：不换。
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(minutes: 2),
          hasNewData: true,
          sinceProgress: Duration.zero,
          speedWindowElapsed: const Duration(seconds: 45),
          speedWindowBytes: 45 * 10 * 1024,
          hasAlternative: true,
          remainingBytes: 1024 * 1024,
        ),
        DownloadStall.none,
      );
      // 无备选时不判 slowLine，60 秒 <8KB/s 判 lowSpeed。
      expect(
        downloadStallVerdict(
          lineElapsed: const Duration(minutes: 2),
          hasNewData: true,
          sinceProgress: Duration.zero,
          speedWindowElapsed: const Duration(seconds: 60),
          speedWindowBytes: 60 * 4 * 1024,
        ),
        DownloadStall.lowSpeed,
      );
      expect(slowLineThresholdBps(0), 24 * 1024);
      expect(slowLineThresholdBps(4 * 1024 * 1024), 192 * 1024);
    });

    test('零字节时限：有备选 10 秒封顶，无备选自适应长等', () {
      expect(
        zeroByteTimeoutFor(
          hasAlternative: true,
          probeDone: true,
          isDirect: true,
        ),
        const Duration(seconds: 10),
      );
      expect(
        zeroByteTimeoutFor(
          hasAlternative: false,
          probeDone: false,
          isDirect: true,
        ),
        const Duration(seconds: 30),
      );
      expect(
        zeroByteTimeoutFor(hasAlternative: false, probeDone: true),
        const Duration(seconds: 40),
      );
    });

    test('早停与失败分类', () {
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.localWrite,
          consecutiveHtml: 0,
          deterministicFailures: 0,
          downloadedBytes: 999,
        ),
        DownloadEarlyStop.localWrite,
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
      expect(
        downloadEarlyStopVerdict(
          kind: DownloadFailureKind.slowNetwork,
          consecutiveHtml: 0,
          deterministicFailures: 99,
          downloadedBytes: 1,
        ),
        DownloadEarlyStop.none,
      );
      expect(
        downloadFailureKindOf(DownloadFailureSignal.timeout),
        DownloadFailureKind.slowNetwork,
      );
      expect(isFatalHttpStatus(404), isTrue);
      expect(isFatalHttpStatus(429), isFalse);
      expect(isRateLimitHttpStatus(403), isTrue);
      expect(isFatalHttpStatus(503), isFalse);
    });
  });

  group('分片规划与文件名', () {
    test('planChunks/effectiveConnections/tailSplitPoint', () {
      final chunks = planChunks(32 * 1024 * 1024, 16);
      expect(chunks.length, 128);
      expect(chunks.first.start, 0);
      expect(chunks.last.end, 32 * 1024 * 1024 - 1);
      expect(effectiveConnections(2 * 1024 * 1024, 16), 8);
      expect(effectiveConnections(100, 16), 1);
      expect(
        tailSplitPoint(
          chunkStart: 0,
          chunkEnd: 1024 * 1024 - 1,
          chunkReceived: 0,
        ),
        512 * 1024,
      );
      expect(
        tailSplitPoint(
          chunkStart: 0,
          chunkEnd: 32 * 1024 - 1,
          chunkReceived: 0,
        ),
        isNull,
      );
      expect(backoffDelay(1), const Duration(seconds: 1));
      expect(
        backoffDelay(99, jitterMs: 9999),
        const Duration(seconds: 8, milliseconds: 499),
      );
      expect(backoffDelay(0), const Duration(seconds: 1));
    });

    test('segmentCellFractions 切分前后一致', () {
      final whole = segmentCellFractions(1024, [
        (start: 0, received: 512),
      ], cells: 4);
      final split = segmentCellFractions(1024, [
        (start: 0, received: 256),
        (start: 256, received: 256),
      ], cells: 4);
      expect(whole, split);
      expect(whole, [1.0, 1.0, 0.0, 0.0]);
    });

    test('safeDownloadFileName 防穿越与 Windows 保留名', () {
      expect(safeDownloadFileName('../../evil.exe'), 'evil.exe');
      expect(safeDownloadFileName(r'C:\tmp\app-Setup.exe'), 'app-Setup.exe');
      expect(safeDownloadFileName('CON.exe'), 'CON.exe_file');
      expect(safeDownloadFileName('app.exe.part3'), 'app.exe.part3_file');
      expect(safeDownloadFileName(''), 'download.bin');
    });

    test('URL/digest/文件头纯判定', () {
      expect(isAllowedDownloadUrl('https://github.com/o/r/a.exe'), isTrue);
      expect(isAllowedDownloadUrl('http://mirror.example/a.exe'), isFalse);
      expect(
        isAllowedDownloadUrl(
          'http://mirror.example/a.exe',
          userApprovedPlainHttpUrls: {'http://mirror.example/a.exe'},
        ),
        isTrue,
      );
      final hex = 'a' * 64;
      expect(sha256HexMatchesDigest(hex, 'sha256:$hex'), isTrue);
      expect(sha256HexMatchesDigest(hex, 'md5:abc'), isFalse);
      expect(sha256HexMatchesDigest(hex, ''), isTrue);
      expect(hasZipHeaderBytes([0x50, 0x4b, 3, 4]), isTrue);
      expect(hasExeHeaderBytes([0x4d, 0x5a, 0x90]), isTrue);
      expect(hasExeHeaderBytes('<html>'.codeUnits), isFalse);
      expect(
        exceedsUnknownTotalCap(knownTotal: 0, bytes: 3 * 1024 * 1024 * 1024),
        isTrue,
      );
      expect(isAcceptedDownloadStatus(204), isFalse);
    });
  });

  group('并行队列调度', () {
    test('上限 FIFO、同名串行不堵队、去重', () {
      final q = ParallelDownloadQueue(maxConcurrent: 2);
      expect(q.enqueue('a', fileName: 'app.exe'), isTrue);
      expect(q.enqueue('a', fileName: 'app.exe'), isFalse);
      q.enqueue('b', fileName: 'app.exe'); // 同名，须等 a
      q.enqueue('c', fileName: 'other.exe');
      // a 开跑，b 被同名堵住，c 越过 b 开跑，不堵槽位。
      expect(q.drainStartable(), ['a', 'c']);
      expect(q.queuedIds, ['b']);
      expect(q.queuedIndexOf('b'), 0);
      q.finish('a');
      expect(q.drainStartable(), ['b']);
      expect(q.activeIds, ['c', 'b']);
    });

    test('取消排队与调上限', () {
      final q = ParallelDownloadQueue(maxConcurrent: 1);
      q.enqueue('a', fileName: 'a.exe');
      q.enqueue('b', fileName: 'b.exe');
      q.enqueue('c', fileName: 'c.exe');
      expect(q.drainStartable(), ['a']);
      expect(q.cancelQueued('b'), isTrue);
      q.setMaxConcurrent(99);
      expect(q.maxConcurrent, 5);
      expect(q.drainStartable(), ['c']);
      q.enqueue('d', fileName: 'd.exe');
      expect(q.cancelAllQueued(), ['d']);
    });

    test('安装串行门 FIFO', () {
      final gate = SerialInstallGate();
      expect(gate.acquire('a'), isTrue);
      expect(gate.acquire('b'), isFalse);
      expect(gate.acquire('b'), isFalse);
      expect(gate.waitingCount, 1);
      expect(gate.release('b'), 'a'); // 非持有者释放无效
      expect(gate.release('a'), 'b');
      expect(gate.release('b'), isNull);
    });
  });

  group('分片工作队列', () {
    test('领块/完成/续传已下满不入队', () {
      final q = ChunkWorkQueue(
        planChunks(1024 * 1024, 2),
        received: [256 * 1024, 0, 0, 0],
        workers: 2,
      );
      expect(q.queuedCount, 3);
      final first = q.claim()!;
      q.complete(first);
      expect(q.receivedOf(first), 256 * 1024);
      int? claimed;
      while ((claimed = q.claim()) != null) {
        q.complete(claimed!);
      }
      expect(q.isComplete, isTrue);
    });

    test('瞬时失败回队尾，3 轮整线失败；fatal 立即失败', () {
      final q = ChunkWorkQueue(planChunks(512 * 1024, 1), workers: 1);
      var chunk = q.claim()!;
      expect(q.fail(chunk, fatal: false, downloadedBytes: 100), isFalse);
      chunk = q.claim()!; // 另一块先领，回队尾不堵
      q.complete(chunk);
      chunk = q.claim()!;
      expect(q.fail(chunk, fatal: false, downloadedBytes: 100), isFalse);
      chunk = q.claim()!;
      expect(q.fail(chunk, fatal: false, downloadedBytes: 100), isTrue);
      expect(q.isFailed, isTrue);
      expect(q.isComplete, isFalse);
    });

    test('零进展连续失败超预算整线失败', () {
      final q = ChunkWorkQueue(planChunks(8 * 1024 * 1024, 4), workers: 1);
      var failed = false;
      for (var i = 0; i < 20 && !failed; i++) {
        final chunk = q.claim();
        if (chunk == null) break;
        failed = q.fail(chunk, fatal: false, downloadedBytes: 0);
      }
      expect(failed, isTrue);
    });

    test('切尾帮工：封顶原块、新块入队、区间不重叠', () {
      final q = ChunkWorkQueue([(start: 0, end: 1024 * 1024 - 1)], workers: 2);
      final chunk = q.claim()!;
      q.recordReceived(chunk, 256 * 1024);
      final candidate = q.stealCandidate()!;
      expect(candidate.from, chunk);
      expect(candidate.split, 256 * 1024 + 384 * 1024);
      final stolen = q.applySteal(
        from: candidate.from,
        split: candidate.split,
      )!;
      expect(q.segmentOf(chunk).end, candidate.split - 1);
      expect(q.segmentOf(stolen), (
        start: candidate.split,
        end: 1024 * 1024 - 1,
      ));
      expect(q.claim(), stolen);
    });

    test('限流降并发减半防连砍，成功逐步恢复', () {
      final c = WorkerConcurrency(target: 16);
      expect(c.onThrottleSignal(nowMs: 10000, activeWorkers: 16), isTrue);
      expect(c.limit, 8);
      expect(c.onThrottleSignal(nowMs: 10500, activeWorkers: 8), isFalse);
      expect(c.limit, 8);
      c.onChunkSuccess();
      expect(c.onChunkSuccess(), isTrue);
      expect(c.limit, 9);
    });
  });
}
