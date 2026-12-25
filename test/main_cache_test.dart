import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/avatar_cache.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/state.dart';

class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

HttpClient _RealHttpClient() => _RealHttpOverrides().createHttpClient(null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('发现首屏旧缓存封顶30条落盘，空结果不覆盖', () async {
    final dir = await Directory.systemTemp.createTemp('main_cache_test');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(supportDir: dir.path, downloadDir: dir.path);
    state.saveDiscoverCache(0, [
      for (var i = 0; i < 40; i++)
        Repo(name: 'r$i', fullName: 'o/r$i', ownerLogin: 'o'),
    ]);
    state.saveDiscoverCache(0, const []); // 空结果不覆盖旧缓存
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final decoded = jsonDecode(
      await File('${dir.path}/main_page_cache.json').readAsString(),
    ) as Map<String, dynamic>;
    final discover = decoded['discover'] as Map<String, dynamic>;
    expect((discover['0'] as List).length, 30);
    expect(state.discoverCache[0]!.length, 30);
  });

  test('缓存时间戳落盘，新鲜度与预加载顺序（无缓存先补、最旧先刷）', () async {
    final dir = await Directory.systemTemp.createTemp('main_cache_at_test');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(supportDir: dir.path, downloadDir: dir.path);
    Repo r(String n) => Repo(name: n, fullName: 'o/$n', ownerLogin: 'o');
    state.saveDiscoverCache(1, [r('a')]);
    state.saveDiscoverCache(2, [r('b')]);
    // 手工拨旧：分类2 比分类1 旧，分类3/4 无缓存。
    final now = DateTime.now().millisecondsSinceEpoch;
    state.discoverCacheAt[1] = now - const Duration(minutes: 30).inMilliseconds;
    state.discoverCacheAt[2] = now - const Duration(hours: 2).inMilliseconds;
    expect(state.isDiscoverCacheFresh(1), isFalse);
    state.discoverCacheAt[1] = now;
    expect(state.isDiscoverCacheFresh(1), isTrue);
    expect(state.isDiscoverCacheFresh(3), isFalse);
    // 当前分类0：无缓存的3、4先补，其次最旧的2，新鲜的1最后。
    expect(state.preloadCategoryOrder(0), [3, 4, 2, 1]);
    // 当前分类1时不含自己，推荐(0)无缓存排最前。
    expect(state.preloadCategoryOrder(1).first, 0);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final decoded = jsonDecode(
      await File('${dir.path}/main_page_cache.json').readAsString(),
    ) as Map<String, dynamic>;
    expect((decoded['discoverAt'] as Map).containsKey('1'), isTrue);
  });

  test('头像预热与显示共用缓存：预热后内存命中、落盘可读', () async {
    final dir = await Directory.systemTemp.createTemp('avatar_warm_test');
    addTearDown(() => dir.delete(recursive: true));
    AvatarDiskCache.instance.configure(dir.path);
    await AvatarDiskCache.instance.clear();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var hits = 0;
    server.listen((req) {
      hits++;
      req.response.add([1, 2, 3, 4]);
      req.response.close();
    });
    final url = 'http://127.0.0.1:${server.port}/a.png';
    // flutter test 默认把 HttpClient 打桩成 400，绕开走真本地服务。
    await HttpOverrides.runZoned(() async {
      await AvatarDiskCache.instance.warm([url, url, '']);
      expect(hits, 1); // 去重
      expect(AvatarDiskCache.instance.memoryHit(url), isNotNull);
      // 已有旧图再预热不联网。
      await AvatarDiskCache.instance.warm([url]);
      expect(hits, 1);
    }, createHttpClient: (_) => _RealHttpClient());
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(await AvatarDiskCache.instance.readDisk(url), isNotNull);
  });

  test('账号公开资料缓存往返不含 Token', () {
    const user = GithubUser(
      login: 'lhjyxy',
      name: 'lhjyxy',
      avatarUrl: 'https://example.com/a.png',
      followers: 3,
    );
    final restored = GithubUser.fromJson(user.toJson());
    expect(restored.login, 'lhjyxy');
    expect(restored.avatarUrl, user.avatarUrl);
    expect(restored.followers, 3);
    expect(jsonEncode(user.toJson()).toLowerCase(), isNot(contains('token')));
  });

  test('头像缓存无旧图返回 null，清缓存不报错', () async {
    final dir = await Directory.systemTemp.createTemp('avatar_cache_test');
    addTearDown(() => dir.delete(recursive: true));
    AvatarDiskCache.instance.configure(dir.path);
    expect(
      await AvatarDiskCache.instance.readDisk('https://example.com/x.png'),
      isNull,
    );
    await AvatarDiskCache.instance.clear();
  });
}
