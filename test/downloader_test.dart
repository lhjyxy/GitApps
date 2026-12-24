import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';

void main() {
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
    test('小文件段数不超过字节数，空文件无段', () {
      expect(planSegments(2, 4).length, 2);
      expect(planSegments(0, 4), isEmpty);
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

  group('DownloadEngine 本地服务器', () {
    late HttpServer server;
    late Directory dir;
    // 首字节 PK\x03\x04：3.2.7 起 APK 下载验 zip 头，测试数据须像真包。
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
            ..headers.set(
              'content-range',
              'bytes $start-$end/${data.length}',
            )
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
      final dest = File('${dir.path}/app.apk');
      var lastProgress = 0;
      await DownloadEngine().download(
        ['http://127.0.0.1:${server.port}/app.apk'],
        dest,
        expectedSize: data.length,
        onProgress: (downloaded, total, speed, status, [segments = const []]) {
          lastProgress = downloaded;
        },
      );
      expect(await dest.readAsBytes(), data);
      expect(lastProgress, data.length);
      // 分片临时文件已清理
      expect(
        dir.listSync().where((e) => e.path.contains('.part')).length,
        0,
      );
    });

    test('断点续传：预置分片只补缺失部分', () async {
      final dest = File('${dir.path}/app.apk');
      final segs = planSegments(data.length, DownloadEngine.defaultConnections);
      // 预置第 0 段完整、第 1 段一半
      await File(
        '${dest.path}.part0',
      ).writeAsBytes(data.sublist(segs[0].start, segs[0].end + 1));
      final half = segs[1].start + (segs[1].end - segs[1].start) ~/ 2;
      await File(
        '${dest.path}.part1',
      ).writeAsBytes(data.sublist(segs[1].start, half));
      await DownloadEngine().download(
        ['http://127.0.0.1:${server.port}/app.apk'],
        dest,
        expectedSize: data.length,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), data);
    });

    test('第一条线路失败回退第二条', () async {
      final dest = File('${dir.path}/app.apk');
      await DownloadEngine().download(
        [
          'http://127.0.0.1:1/app.apk', // 连接被拒
          'http://127.0.0.1:${server.port}/app.apk',
        ],
        dest,
        expectedSize: data.length,
        onProgress: (_, _, _, _, [_ = const []]) {},
      );
      expect(await dest.readAsBytes(), data);
    });
  });
}
