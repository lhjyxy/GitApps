// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// beta24 账号竞态与低风险 P0 回归：保存索引前统一去重、
/// 版本口径、下载未知总长硬上限、204 换线不动已有 .part。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/downloader.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/state.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');

  test('版本口径 v0.5.0 / 116（Windows 正式版）', () {
    expect(AppState.selfVersion, '0.5.0');
    expect(AppState.selfVersionCode, 116);
    expect(AppState.selfIsPreview, isFalse);
  });

  group('dedupeGithubAccounts 保存索引前统一去重', () {
    test('同 login 大小写不敏感只留首次（最近使用序靠前）', () {
      final out = dedupeGithubAccounts(const [
        GithubUser(login: 'Alice', name: 'new'),
        GithubUser(login: 'bob'),
        GithubUser(login: 'alice', name: 'old'),
        GithubUser(login: 'BOB', name: 'old2'),
      ]);
      expect(out.map((u) => u.login), ['Alice', 'bob']);
      expect(out.first.name, 'new');
    });

    test('空 login 丢弃，无重复时顺序不变', () {
      final out = dedupeGithubAccounts(const [
        GithubUser(login: ''),
        GithubUser(login: '  '),
        GithubUser(login: 'carol'),
        GithubUser(login: 'dave'),
      ]);
      expect(out.map((u) => u.login), ['carol', 'dave']);
    });
  });

  group('下载未知总长硬上限与状态码接受口径', () {
    test('上限 2GiB，仅总长未知时适用', () {
      expect(maxUnknownTotalDownloadBytes, 2 * 1024 * 1024 * 1024);
      expect(
        exceedsUnknownTotalCap(
          knownTotal: 0,
          bytes: maxUnknownTotalDownloadBytes,
        ),
        isFalse,
      );
      expect(
        exceedsUnknownTotalCap(
          knownTotal: 0,
          bytes: maxUnknownTotalDownloadBytes + 1,
        ),
        isTrue,
      );
      // 已知总长由 expectedSize/探针总长逐字节封顶，不走此上限。
      expect(
        exceedsUnknownTotalCap(
          knownTotal: maxUnknownTotalDownloadBytes + 1,
          bytes: maxUnknownTotalDownloadBytes + 1,
        ),
        isFalse,
      );
    });

    test('只接受 200 与 206，204/其它 2xx 不接受', () {
      expect(isAcceptedDownloadStatus(200), isTrue);
      expect(isAcceptedDownloadStatus(206), isTrue);
      for (final status in [201, 202, 203, 204, 205, 226, 301, 404]) {
        expect(isAcceptedDownloadStatus(status), isFalse, reason: '$status');
      }
    });
  });

  group('204/超上限探针换线不动已有 .part', () {
    late Directory dir;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('gitapps_p0_');
    });
    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    Future<HttpServer> serve(void Function(HttpRequest) handler) async {
      final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      srv.listen((request) async {
        handler(request);
        await request.response.close();
      });
      addTearDown(() => srv.close(force: true));
      return srv;
    }

    test('探针回 204：判线失败，已有 .part 原样保留', () async {
      final srv = await serve((request) {
        request.response.statusCode = 204;
      });
      final dest = File('${dir.path}/app.apk');
      final part = File('${dest.path}.part');
      await part.writeAsBytes([1, 2, 3, 4, 5]);
      await expectLater(
        DownloadEngine().download(
          ['http://127.0.0.1:${srv.port}/app.apk'],
          dest,
          onProgress: (
            _,
            _,
            _,
            _, [
            _ = const [],
            _ = const [],
            _ = 'downloading',
          ]) {},
        ),
        throwsA(isA<DownloadException>()),
      );
      expect(await part.readAsBytes(), [1, 2, 3, 4, 5]);
      expect(await dest.exists(), isFalse);
    });

    test('探针报超上限总长（期望未知）：判线失败，.part 保留', () async {
      final srv = await serve((request) {
        request.response
          ..statusCode = 206
          ..headers.contentType = ContentType.binary
          ..headers.set(
            'content-range',
            'bytes 0-0/${maxUnknownTotalDownloadBytes + 1}',
          )
          ..contentLength = 1
          ..add([0x50]);
      });
      final dest = File('${dir.path}/app.apk');
      final part = File('${dest.path}.part');
      await part.writeAsBytes([9, 9, 9]);
      await expectLater(
        DownloadEngine().download(
          ['http://127.0.0.1:${srv.port}/app.apk'],
          dest,
          onProgress: (
            _,
            _,
            _,
            _, [
            _ = const [],
            _ = const [],
            _ = 'downloading',
          ]) {},
        ),
        throwsA(isA<DownloadException>()),
      );
      expect(await part.readAsBytes(), [9, 9, 9]);
    });
  });
}
