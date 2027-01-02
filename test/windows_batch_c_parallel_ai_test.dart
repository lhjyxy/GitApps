// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 批 C 回归：parallelDownloads 真并行（上限/排队/同名串行/
/// 去重）、签名校验与拉起安装串行化、AI 翻译设置入口与
/// 测试连接（OpenAI 兼容，密钥只存本机安全存储）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/engine/translate.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 本地 HttpServer 真请求：绕开 flutter_test 的 400 mock。
  HttpOverrides.global = _RealHttpOverrides();

  group('parallelDownloads 真并行', () {
    late Directory dir;
    late HttpServer server;
    late AppState state;
    final payload = List<int>.filled(64 * 1024, 7);
    var inFlightPaths = <String>{};
    var maxDistinctInFlight = 0;
    var intervals = <String, List<(int, int)>>{};

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('batch_c_');
      inFlightPaths = {};
      maxDistinctInFlight = 0;
      intervals = {};
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        final path = request.uri.path;
        final started = DateTime.now().millisecondsSinceEpoch;
        inFlightPaths.add(path);
        if (inFlightPaths.length > maxDistinctInFlight) {
          maxDistinctInFlight = inFlightPaths.length;
        }
        try {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          final range = request.headers.value(HttpHeaders.rangeHeader);
          final match = range == null
              ? null
              : RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
          if (match != null) {
            final from = int.parse(match.group(1)!);
            final to = match.group(2)!.isEmpty
                ? payload.length - 1
                : int.parse(match.group(2)!).clamp(0, payload.length - 1);
            request.response
              ..statusCode = 206
              ..headers.set(
                'content-range',
                'bytes $from-$to/${payload.length}',
              )
              ..contentLength = to - from + 1
              ..add(payload.sublist(from, to + 1));
          } else {
            request.response
              ..statusCode = 200
              ..contentLength = payload.length
              ..add(payload);
          }
          await request.response.close();
        } catch (_) {
          // 客户端取消/断开不影响断言。
        } finally {
          inFlightPaths.remove(path);
          intervals.putIfAbsent(path, () => []).add((
            started,
            DateTime.now().millisecondsSinceEpoch,
          ));
        }
      });
      state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings
        ..parallelDownloads = 2
        ..autoInstall = false
        ..downloadLocation = 'local'
        ..mirrorEnabled = false;
    });

    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    ReleaseAsset asset(String name, String path) => ReleaseAsset(
      name: name,
      size: payload.length,
      url: 'http://127.0.0.1:${server.port}$path',
    );

    test('上限 2 真并发，超限排队，全部下完', () async {
      final futures = [
        for (var i = 0; i < 4; i++)
          state.downloadAsset(
            asset('app$i.zip', '/app$i.zip'),
            repoFullName: 'o/r$i',
            line: 'direct',
            autoInstall: false,
            connectionsOverride: 1,
          ),
      ];
      // 入队即泵：2 个在下、2 个排队（不是串行逐个）。
      expect(state.activeDownloadCount, 2);
      expect(state.queuedDownloadCount, 2);
      final paths = await Future.wait(futures);
      expect(maxDistinctInFlight, greaterThanOrEqualTo(2));
      expect(state.activeDownloadCount, 0);
      expect(state.queuedDownloadCount, 0);
      for (final path in paths) {
        expect(File(path).lengthSync(), payload.length);
      }
    });

    test('同资产重复发起返回同一结果不重复下载', () async {
      final a = asset('dup.zip', '/dup.zip');
      final f1 = state.downloadAsset(
        a,
        repoFullName: 'o/dup',
        line: 'direct',
        autoInstall: false,
        connectionsOverride: 1,
      );
      final f2 = state.downloadAsset(
        a,
        repoFullName: 'o/dup',
        line: 'direct',
        autoInstall: false,
        connectionsOverride: 1,
      );
      expect(identical(f1, f2), isTrue);
      await f1;
    });

    test('同落盘文件名串行，不互踩 dest', () async {
      state.settings.parallelDownloads = 3;
      final f1 = state.downloadAsset(
        asset('same.zip', '/a/same.zip'),
        repoFullName: 'o/a',
        line: 'direct',
        autoInstall: false,
        connectionsOverride: 1,
      );
      final f2 = state.downloadAsset(
        asset('same.zip', '/b/same.zip'),
        repoFullName: 'o/b',
        line: 'direct',
        autoInstall: false,
        connectionsOverride: 1,
      );
      expect(state.activeDownloadCount, 1);
      expect(state.queuedDownloadCount, 1);
      await Future.wait([f1, f2]);
      final a = intervals['/a/same.zip']!;
      final b = intervals['/b/same.zip']!;
      // b 的首个请求不早于 a 的末个请求结束（串行）。
      expect(
        b.first.$1,
        greaterThanOrEqualTo(a.last.$2 - 50),
        reason: 'same-name downloads must not overlap: a=$a b=$b',
      );
    });

    test('parallelDownloads 设置钳制 1~5 且默认 3', () {
      expect(AppSettings().parallelDownloads, 3);
      state.updateSettings((s) => s.parallelDownloads = 99);
      expect(state.settings.parallelDownloads, 5);
      state.updateSettings((s) => s.parallelDownloads = 0);
      expect(state.settings.parallelDownloads, 1);
    });
  });

  group('签名校验与拉起安装串行化', () {
    test('installWindowsLocal 并发调用逐个验签/拉起', () async {
      const channel = MethodChannel('com.lhjyxy99.gitapps/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var authInFlight = 0;
      var maxAuthInFlight = 0;
      var launches = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'authenticodeInfo':
            authInFlight++;
            if (authInFlight > maxAuthInFlight) {
              maxAuthInFlight = authInFlight;
            }
            await Future<void>.delayed(const Duration(milliseconds: 120));
            authInFlight--;
            return {'status': 'valid', 'signer': 'Test'};
          case 'installWindowsPackage':
            launches++;
            return {'ok': true, 'error': ''};
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final dir = await Directory.systemTemp.createTemp('batch_c_inst_');
      addTearDown(() => dir.delete(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      await Future.wait([
        state.installWindowsLocal('${dir.path}/a-setup.exe'),
        state.installWindowsLocal('${dir.path}/b-setup.exe'),
        state.installWindowsLocal('${dir.path}/c-setup.exe'),
      ]);
      expect(maxAuthInFlight, 1, reason: '验签不得并发');
      expect(launches, 3);
      expect(state.installQueueCount, 0);
    });
  });

  group('AI 翻译设置与测试连接', () {
    test('默认关，baseUrl/model 进设置，密钥不进设置 JSON', () {
      final s = AppSettings();
      expect(s.aiTranslateEnabled, isFalse);
      s
        ..aiTranslateEnabled = true
        ..aiBaseUrl = 'https://example.invalid/v1'
        ..aiModel = 'm1';
      final json = s.toJson();
      expect(json['aiBaseUrl'], 'https://example.invalid/v1');
      expect(json['aiModel'], 'm1');
      expect(json.keys.any((k) => k.toLowerCase().contains('key')), isFalse);
      final back = AppSettings.fromJson(json);
      expect(back.aiTranslateEnabled, isTrue);
      expect(back.aiModel, 'm1');
    });

    test('测试连接真发 OpenAI 兼容请求并返回样例', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      String? auth;
      String? path;
      Map<String, dynamic>? body;
      server.listen((request) async {
        auth = request.headers.value(HttpHeaders.authorizationHeader);
        path = request.uri.path;
        body = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, dynamic>;
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': '你好，世界！'},
                },
              ],
            }),
          );
        await request.response.close();
      });
      final sample = await Translator.instance.testAiConnection(
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        model: 'test-model',
        key: 'sk-test',
      );
      expect(sample, '你好，世界！');
      expect(path, '/v1/chat/completions');
      expect(auth, 'Bearer sk-test');
      expect(body?['model'], 'test-model');
    });

    test('测试连接 401 明示密钥问题，无效地址明示', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = 401;
        await request.response.close();
      });
      await expectLater(
        Translator.instance.testAiConnection(
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          model: 'm',
          key: 'bad',
        ),
        throwsA(
          isA<TranslateException>().having(
            (e) => e.message,
            'message',
            contains('401'),
          ),
        ),
      );
      await expectLater(
        Translator.instance.testAiConnection(
          baseUrl: 'not-a-url',
          model: 'm',
          key: 'k',
        ),
        throwsA(isA<TranslateException>()),
      );
      await expectLater(
        Translator.instance.testAiConnection(
          baseUrl: 'https://example.invalid/v1',
          model: '',
          key: 'k',
        ),
        throwsA(isA<TranslateException>()),
      );
    });

    test('设置页入口存在（同时下载数 + AI 翻译 + 测试连接）', () {
      final src = File('lib/ui/settings_about.dart').readAsStringSync();
      expect(src, contains('同时下载应用数'));
      expect(src, contains('自定义 AI 翻译'));
      expect(src, contains('测试连接'));
      expect(src, contains('parallelDownloads'));
      expect(src, contains('aiTranslateEnabled'));
    });
  });
}
