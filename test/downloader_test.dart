import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/l10n.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');
  group('planSegments', () {
    test('切成 4 段且首尾相接覆盖全文件', () {
      final segs = planSegments(100, 4);
      expect(segs.length, 4);
      expect(segs.first.start, 0);
      expect(segs.last.end, 99);
      for (var i = 1; i < segs.length; i++) {
        expect(segs[i].start, segs[i - 1].end + 1);
      }
    });
    test('上限 128 段，超限钳制', () {
      expect(planSegments(128 * 1024 * 1024, 128).length, 128);
      expect(planSegments(128 * 1024 * 1024, 999).length, 128);
      expect(DownloadEngine.maxConnections, 128);
      expect(DownloadEngine.defaultConnections, 32);
    });
    test('小文件段数不超过字节数，空文件无段', () {
      expect(planSegments(2, 4).length, 2);
      expect(planSegments(0, 4), isEmpty);
    });
  });

  group('downloadStallVerdict 停滞换线判定', () {
    DownloadStall verdict({
      Duration lineElapsed = const Duration(seconds: 60),
      bool hasNewData = true,
      Duration sinceProgress = Duration.zero,
      Duration speedWindowElapsed = Duration.zero,
      int speedWindowBytes = 0,
    }) => downloadStallVerdict(
      lineElapsed: lineElapsed,
      hasNewData: hasNewData,
      sinceProgress: sinceProgress,
      speedWindowElapsed: speedWindowElapsed,
      speedWindowBytes: speedWindowBytes,
    );
    test('开头 5 秒零数据换线，未满不换', () {
      expect(
        verdict(hasNewData: false, lineElapsed: const Duration(seconds: 4)),
        DownloadStall.none,
      );
      expect(
        verdict(hasNewData: false, lineElapsed: const Duration(seconds: 5)),
        DownloadStall.zeroByte,
      );
    });
    test('中途 10 秒无新字节换线，仍在进数据不换', () {
      expect(
        verdict(sinceProgress: const Duration(seconds: 9)),
        DownloadStall.none,
      );
      expect(
        verdict(sinceProgress: const Duration(seconds: 10)),
        DownloadStall.noProgress,
      );
    });
    test('15 秒平均低于 16KB/s 判低速假活，合格不换', () {
      expect(
        verdict(
          speedWindowElapsed: const Duration(seconds: 15),
          speedWindowBytes: 15 * 8 * 1024,
        ),
        DownloadStall.lowSpeed,
      );
      expect(
        verdict(
          speedWindowElapsed: const Duration(seconds: 15),
          speedWindowBytes: 15 * 64 * 1024,
        ),
        DownloadStall.none,
      );
      // 窗口未满不判低速，避免慢启动误杀。
      expect(
        verdict(
          speedWindowElapsed: const Duration(seconds: 5),
          speedWindowBytes: 0,
        ),
        DownloadStall.none,
      );
    });
  });

  group('planChunks 尾部小块队列规划', () {
    test('32MB/32 连接切 128 小块，尾块只有 256KB', () {
      final chunks = planChunks(32 * 1024 * 1024, 32);
      expect(chunks.length, 128);
      for (final c in chunks) {
        expect(c.end - c.start + 1, lessThanOrEqualTo(256 * 1024));
      }
      expect(chunks.first.start, 0);
      expect(chunks.last.end, 32 * 1024 * 1024 - 1);
      for (var i = 1; i < chunks.length; i++) {
        expect(chunks[i].start, chunks[i - 1].end + 1);
      }
    });
    test('大文件块数封顶 512，小文件不切碎', () {
      expect(planChunks(2 * 1024 * 1024 * 1024, 128).length, 512);
      expect(planChunks(2 * 1024 * 1024 * 1024, 32).length, 256);
      expect(planChunks(5 * 1024 * 1024, 32).length, 20);
      expect(planChunks(0, 32), isEmpty);
    });
  });

  group('backoffDelay', () {
    test('1/2/4/8 秒封顶', () {
      expect(backoffDelay(1).inSeconds, 1);
      expect(backoffDelay(2).inSeconds, 2);
      expect(backoffDelay(3).inSeconds, 4);
      expect(backoffDelay(9).inSeconds, 8);
    });
  });

  group('humanizeDownloadError', () {
    test('Connection refused 人话化且不含原文', () {
      final msg = humanizeDownloadError(
        const SocketException('Connection refused'),
      );
      expect(msg, contains('连接被拒绝'));
      expect(msg, isNot(contains('SocketException')));
    });
  });

  group('isFatalLineError 线路确定性失败判定', () {
    test('连接被拒绝/域名解析/握手立即切线路，不退避重试', () {
      expect(
        isFatalLineError(const SocketException('Connection refused')),
        isTrue,
      );
      expect(
        isFatalLineError(const SocketException('Failed host lookup: x')),
        isTrue,
      );
      expect(isFatalLineError(const HandshakeException('bad')), isTrue);
      expect(isFatalLineError(DownloadException('HTTP 404')), isTrue);
    });
    test('连接重置/超时/5xx 为瞬时错误，仍退避重试', () {
      expect(
        isFatalLineError(const SocketException('Connection reset by peer')),
        isFalse,
      );
      expect(isFatalLineError(TimeoutException('stall')), isFalse);
      expect(
        isFatalLineError(const HttpException('range not honored: 503')),
        isFalse,
      );
      expect(
        isFatalLineError(const HttpException('range not honored: 403')),
        isFalse, // 403 按限流处理：降并发回队尾，不判整线死亡
      );
      expect(isFatalLineError(DownloadCancelledException()), isFalse);
    });
    test('连接类失败标记供一键镜像重试', () {
      expect(
        isConnectionFailure(const SocketException('Connection refused')),
        isTrue,
      );
      expect(isConnectionFailure(DownloadException('x')), isFalse);
      // HTTP 429/5xx 瞬时失败本线路可重试，不当确定性失败。
      expect(
        isFatalLineError(DownloadException('HTTP 503', transient: true)),
        isFalse,
      );
    });
  });

  group('DownloadEngine 本地服务器', () {
    late HttpServer server;
    late Directory dir;
    // 首字节 PK\x03\x04：3.2.7 起 IPA 下载验 zip 头，测试数据须像真包。
    final data = List<int>.generate(
      5 * 1024 * 1024 + 123,
      (i) => i < 4 ? [0x50, 0x4B, 0x03, 0x04][i] : i % 251,
    );

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('dl_test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        if (range != null) {
          final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
          final start = int.parse(m.group(1)!);
          final end = m.group(2)!.isEmpty
              ? data.length - 1
              : int.parse(m.group(2)!);
          request.response
            ..statusCode = 206
            ..headers.set('content-range', 'bytes $start-$end/${data.length}')
            ..contentLength = end - start + 1
            ..add(data.sublist(start, end + 1));
        } else {
          request.response
            ..contentLength = data.length
            ..add(data);
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    test('多线程分片下载并合并正确', () async {
      final dest = File('${dir.path}/app.ipa');
      var lastProgress = 0;
      await DownloadEngine().download(
        ['http://127.0.0.1:${server.port}/app.ipa'],
        dest,
        expectedSize: data.length,
        onProgress: (downloaded, total, speed, status, [segments = const []]) {
          lastProgress = downloaded;
        },
      );
      expect(await dest.readAsBytes(), data);
      expect(lastProgress, data.length);
      // 分片临时文件已清理
      expect(dir.listSync().where((e) => e.path.contains('.part')).length, 0);
    });

    test('合并同遍哈希：digest 对放行、错删包抛错', () async {
      final sha = Sha256()..add(data);
      final dest = File('${dir.path}/app.ipa');
      await DownloadEngine().download(
        ['http://127.0.0.1:${server.port}/app.ipa'],
        dest,
        expectedSize: data.length,
        expectedDigest: 'sha256:${sha.hexDigest()}',
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), data);
      final bad = File('${dir.path}/bad.ipa');
      await expectLater(
        DownloadEngine().download(
          ['http://127.0.0.1:${server.port}/app.ipa'],
          bad,
          expectedSize: data.length,
          expectedDigest: 'sha256:${'0' * 64}',
          onProgress: (_, _, _, _, [_ = const []]) {},
        ),
        throwsA(isA<DownloadException>()),
      );
      expect(await bad.exists(), isFalse);
    });

    test('断点续传：预置分片只补缺失部分', () async {
      final dest = File('${dir.path}/app.ipa');
      final segs = planChunks(data.length, DownloadEngine.defaultConnections);
      // 预置第 0 段完整、第 1 段一半
      await File('${dest.path}.part0')
          .writeAsBytes(data.sublist(segs[0].start, segs[0].end + 1));
      final half = segs[1].start + (segs[1].end - segs[1].start) ~/ 2;
      await File('${dest.path}.part1')
          .writeAsBytes(data.sublist(segs[1].start, half));
      await DownloadEngine().download(
        ['http://127.0.0.1:${server.port}/app.ipa'],
        dest,
        expectedSize: data.length,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), data);
    });

    test('5 秒零数据立即切线路，不被探针重试拖住', () async {
      // 挂死服务器：接受连接但永不响应，探针本会等满超时并重试。
      final hang = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      hang.listen((_) {});
      addTearDown(() => hang.close(force: true));
      final dest = File('${dir.path}/app.ipa');
      final watch = Stopwatch()..start();
      await DownloadEngine().download(
        [
          'http://127.0.0.1:${hang.port}/app.ipa',
          'http://127.0.0.1:${server.port}/app.ipa',
        ],
        dest,
        expectedSize: data.length,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      watch.stop();
      expect(await dest.readAsBytes(), data);
      // 约 5 秒看门狗 + 第二条下载，远小于探针 30 秒超时×重试。
      expect(watch.elapsed.inSeconds, lessThan(12));
    });

    test('单线路 5 秒零数据不谎称已切换镜像源', () async {
      // 镜像未启用时只有直连一条线路：看门狗失败文案不得
      // 声称已切换（根本没有下一条），且连接失败标记不丢失，
      // UI 才能据此给「镜像重试」按钮。
      final hang = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      hang.listen((_) {});
      addTearDown(() => hang.close(force: true));
      final dest = File('${dir.path}/app.ipa');
      await expectLater(
        DownloadEngine().download(
          ['http://127.0.0.1:${hang.port}/app.ipa'],
          dest,
          expectedSize: data.length,
          onProgress: (_, _, _, _, [_ = const []]) {},
        ),
        throwsA(
          isA<DownloadException>()
              .having((e) => e.message, 'message', contains('5 秒'))
              .having((e) => e.message, 'message', isNot(contains('已切换')))
              .having((e) => e.connectionFailure, 'connectionFailure', isTrue),
        ),
      );
    });

    test('全部线路失败如实报条数，连接标记不丢失', () async {
      final dest = File('${dir.path}/app.ipa');
      await expectLater(
        DownloadEngine().download(
          ['http://127.0.0.1:1/app.ipa', 'http://127.0.0.1:2/app.ipa'],
          dest,
          expectedSize: data.length,
          onProgress: (_, _, _, _, [_ = const []]) {},
        ),
        throwsA(
          isA<DownloadException>()
              .having((e) => e.message, 'message', contains('全部 2 条线路均失败'))
              .having((e) => e.connectionFailure, 'connectionFailure', isTrue),
        ),
      );
      expect(
        isConnectionFailure(DownloadException('x', connectionFailure: true)),
        isTrue,
      );
    });

    test('第一条线路失败回退第二条', () async {
      final dest = File('${dir.path}/app.ipa');
      await DownloadEngine().download(
        [
          'http://127.0.0.1:1/app.ipa', // 连接被拒
          'http://127.0.0.1:${server.port}/app.ipa',
        ],
        dest,
        expectedSize: data.length,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), data);
    });

    test('中途停滞自动换新线路，保留分片继续下完', () async {
      // 第一条线路：探针正常，分片只发一小块就挂死不发数据；
      // 旧实现要等分片 30 秒超时×重试，进度条卡住不换线。
      final stall = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      stall.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range ?? '')!;
        final start = int.parse(m.group(1)!);
        final end = m.group(2)!.isEmpty
            ? data.length - 1
            : int.parse(m.group(2)!);
        request.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes $start-$end/${data.length}')
          ..contentLength = end - start + 1;
        if (end == start) {
          request.response.add(data.sublist(start, end + 1));
          await request.response.close();
        } else {
          // 发一小块后挂死：有数据、随后整线停滞。
          request.response.add(data.sublist(start, start + 1024));
          await request.response.flush();
          // 不关闭、不再发数据，等看门狗断开。
        }
      });
      addTearDown(() => stall.close(force: true));
      final dest = File('${dir.path}/app.ipa');
      final sha = Sha256()..add(data);
      final watch = Stopwatch()..start();
      await DownloadEngine(
        stallSwitchTimeoutOverride: const Duration(seconds: 2),
      ).download(
        [
          'http://127.0.0.1:${stall.port}/app.ipa',
          'http://127.0.0.1:${server.port}/app.ipa',
        ],
        dest,
        expectedSize: data.length,
        expectedDigest: 'sha256:${sha.hexDigest()}',
        connections: 4,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      watch.stop();
      expect(await dest.readAsBytes(), data);
      expect(watch.elapsed.inSeconds, lessThan(12));
    });
  });
}
