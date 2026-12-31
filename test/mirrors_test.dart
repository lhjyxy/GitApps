// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');
  test('镜像目录全量：数量/唯一/地区备注齐全', () {
    expect(builtinMirrors.length, greaterThanOrEqualTo(60));
    expect(
      builtinMirrors.map((m) => m.id).toSet().length,
      builtinMirrors.length,
    );
    expect(
      builtinMirrors.map((m) => m.urlTemplate).toSet().length,
      builtinMirrors.length,
    );
    for (final m in builtinMirrors) {
      expect(m.region, isNotEmpty, reason: m.id);
      expect(m.note, isNotEmpty, reason: m.id);
      expect(m.urlTemplate, startsWith('https://'), reason: m.id);
    }
    // 各国适配覆盖抽查。
    final regions = builtinMirrors.map((m) => m.region).join(' ');
    for (final key in [
      '香港',
      '台湾',
      '日本',
      '韩国',
      '美国',
      '法国',
      '德国',
      '荷兰',
      '土耳其',
      '中国',
    ]) {
      expect(regions, contains(key), reason: key);
    }
  });

  test('默认顺序与启停：可靠组开、失效组关', () {
    final enabled = resolveMirrors(
      defaultMirrorOrder,
      defaultMirrorDisabled,
      forDownload: true,
    );
    expect(enabled.first.id, 'edgeone_gh_proxy_org');
    expect(enabled.map((m) => m.id), isNot(contains('ghfast_top')));
    expect(enabled.map((m) => m.id), isNot(contains('hackclub_api')));
    final search = resolveMirrors(
      defaultMirrorOrder,
      defaultMirrorDisabled,
      forSearch: true,
    );
    // 150镜像默认开定版：hackclub 为 API/搜索专用默认开进搜索候选，
    // 下载候选因 supportsDownload=false 不含它（上方已断言）。
    expect(search.map((m) => m.id), contains('hackclub_api'));
    expect(search.map((m) => m.id), contains('ghproxy_net'));
    expect(search.map((m) => m.id), isNot(contains('kkgithub')));
  });

  test('模板占位符：url/path/apiPath/urlWithoutScheme', () {
    const url = 'https://github.com/lhjyxy/GitApps/releases/download/v1/a.apk';
    expect(mirrorById('gh_proxy_org')!.apply(url), 'https://gh-proxy.org/$url');
    expect(
      mirrorById('kkgithub')!.apply(url),
      'https://kkgithub.com/lhjyxy/GitApps/releases/download/v1/a.apk',
    );
    expect(
      mirrorById('gitclone')!.apply(url),
      'https://gitclone.com/github.com/lhjyxy/GitApps/releases/download/v1/a.apk',
    );
    expect(
      mirrorById('hackclub_api')!
          .apply('https://api.github.com/search/repositories?q=troot'),
      'https://gh-proxy.hackclub.com/gh/search/repositories?q=troot',
    );
  });

  test('设置持久化与旧单选迁移', () {
    final legacy = AppSettings.fromJson({
      'mirrorEnabled': true,
      'mirrorId': 'wget_la',
      'mirrorName': 'wget.la',
      'mirrorTemplate': 'https://wget.la/{url}',
    });
    expect(legacy.mirrorOrder.first, 'wget_la');
    expect(legacy.mirrorOrder.length, builtinMirrors.length);
    expect(legacy.mirrorDisabled, defaultMirrorDisabled);

    final custom = AppSettings(
      mirrorOrder: ['tvv_tw', 'edgeone_gh_proxy_org'],
      mirrorDisabled: ['tvv_tw'],
    );
    final restored = AppSettings.fromJson(custom.toJson());
    expect(restored.mirrorOrder.first, 'tvv_tw');
    expect(restored.mirrorDisabled, ['tvv_tw']);
    expect(restored.mirrorOrder.length, builtinMirrors.length);
  });

  test('下载镜像默认打开、多线程默认 16 上限 128', () {
    final fresh = AppSettings();
    expect(fresh.mirrorEnabled, isTrue);
    expect(fresh.downloadThreads, 16);
    expect(fresh.threadsDefault16Applied, isTrue);
    // 旧数据缺字段按新默认，迁移标记未落（load 时一次性迁移）。
    final legacy = AppSettings.fromJson({});
    expect(legacy.mirrorEnabled, isTrue);
    expect(legacy.downloadThreads, 16);
    expect(legacy.mirrorDefaultApplied, isFalse);
    expect(legacy.threadsDefaultApplied, isFalse);
    expect(legacy.threadsDefault16Applied, isFalse);
    // 显式关镜像/改线程并落标记后尊重选择，不被默认顶回。
    final chosen = AppSettings.fromJson({
      'mirrorEnabled': false,
      'mirrorDefaultApplied': true,
      'downloadThreads': 8,
      'threadsDefaultApplied': true,
      'threadsDefault16Applied': true,
    });
    expect(chosen.mirrorEnabled, isFalse);
    expect(chosen.downloadThreads, 8);
    // 超上限钳制到 128。
    expect(AppSettings.fromJson({'downloadThreads': 999}).downloadThreads, 128);
    final restored = AppSettings.fromJson(fresh.toJson());
    expect(restored.mirrorEnabled, isTrue);
    expect(restored.downloadThreads, 16);
    expect(restored.mirrorDefaultApplied, isTrue);
    expect(restored.threadsDefault16Applied, isTrue);
  });

  test('默认连接数迁移：旧默认 32 迁 16，手动值保留，新装 16', () {
    // 已迁过 32 的老用户仍为旧默认 32 → 16，标记落盘后不再动。
    final oldDefault = AppSettings.fromJson({
      'downloadThreads': 32,
      'threadsDefaultApplied': true,
    });
    expect(
      migrateDownloadThreadsDefault(oldDefault, hadStoredSettings: true),
      isTrue,
    );
    expect(oldDefault.downloadThreads, 16);
    expect(oldDefault.threadsDefault16Applied, isTrue);
    // 迁移后用户再手动改回 32：标记已落，尊重选择不顶回。
    oldDefault.downloadThreads = 32;
    expect(
      migrateDownloadThreadsDefault(oldDefault, hadStoredSettings: true),
      isFalse,
    );
    expect(oldDefault.downloadThreads, 32);
    // 手动改过的值（64/8）保留，只补标记。
    for (final manual in [64, 8]) {
      final chosen = AppSettings.fromJson({
        'downloadThreads': manual,
        'threadsDefaultApplied': true,
      });
      migrateDownloadThreadsDefault(chosen, hadStoredSettings: true);
      expect(chosen.downloadThreads, manual);
      expect(chosen.threadsDefault16Applied, isTrue);
    }
    // 更老用户（无任何标记、旧值 4）：一路迁到新默认 16，
    // 不停在中间的 32。
    final ancient = AppSettings.fromJson({'downloadThreads': 4});
    migrateDownloadThreadsDefault(ancient, hadStoredSettings: true);
    expect(ancient.downloadThreads, 16);
    // 全新安装无存档：默认 16，只补标记。
    final fresh = AppSettings.fromJson({});
    migrateDownloadThreadsDefault(fresh, hadStoredSettings: false);
    expect(fresh.downloadThreads, 16);
    expect(fresh.threadsDefaultApplied, isTrue);
    expect(fresh.threadsDefault16Applied, isTrue);
  });

  test('Api 搜索候选按配置顺序并跳过关闭项', () {
    Api.instance.configureMirrors(
      ['tvv_tw', 'hk_gh_proxy_org', 'edgeone_gh_proxy_org'],
      ['hk_gh_proxy_org'],
    );
    final candidates = Api.instance.searchMirrorCandidates();
    expect(candidates.first.id, 'tvv_tw');
    expect(candidates.map((m) => m.id), isNot(contains('hk_gh_proxy_org')));
    Api.instance.configureMirrors(defaultMirrorOrder, defaultMirrorDisabled);
  });

  test('镜像按连接延迟排序：低延迟在前，失败/未测保持原序排后', () {
    mirrorLatencyMs
      ..clear()
      ..['b'] = 300
      ..['a'] = 50
      ..['c'] = -1;
    final sorted = sortMirrorsByLatency([
      mirrorById('edgeone_gh_proxy_org')!,
      const Mirror(id: 'b', name: 'b', urlTemplate: 'https://b/{url}'),
      const Mirror(id: 'a', name: 'a', urlTemplate: 'https://a/{url}'),
      const Mirror(id: 'c', name: 'c', urlTemplate: 'https://c/{url}'),
    ]);
    expect(sorted.map((m) => m.id).toList(), [
      'a',
      'b',
      'edgeone_gh_proxy_org',
      'c',
    ]);
    mirrorLatencyMs.clear();
  });

  test('后端补充镜像只收 https，http 拒绝、重复模板跳过', () {
    final extra = backendSupplementaryMirrors(const [
      Mirror(
        id: 'backend_http',
        name: '明文镜像',
        urlTemplate: 'http://mirror.example/{url}',
      ),
      Mirror(
        id: 'backend_https',
        name: '加密镜像',
        urlTemplate: 'https://mirror.example/{url}',
      ),
      Mirror(
        id: 'backend_dup',
        name: '重复镜像',
        urlTemplate: 'https://mirror.example/{url}',
      ),
    ], existingTemplates: const {});
    expect(extra.map((m) => m.id), ['backend_https']);
  });

  test('mirrors() 失败负缓存 90 秒内不重试，并发在途合并', () async {
    // flutter test 的 HttpClient 打桩回 400，后端列表必失败，
    // 正好验负缓存/在途合并的真发请求次数。
    Api.instance.resetMirrorsCacheForTest();
    addTearDown(Api.instance.resetMirrorsCacheForTest);
    final results = await Future.wait([
      Api.instance.mirrors(),
      Api.instance.mirrors(),
    ]);
    expect(results.first, isNotEmpty); // 失败也给内置目录
    expect(Api.instance.mirrorsBackendFetchCount, 1); // 在途合并
    await Api.instance.mirrors();
    expect(Api.instance.mirrorsBackendFetchCount, 1); // 负缓存窗口内不重试
  });

  test('探针判据：仅 200/206 且非 text/html 算通，UA 与 Api 同值', () {
    expect(isRouteProbeSuccess(200, 'image/x-icon'), isTrue);
    expect(isRouteProbeSuccess(206, 'application/octet-stream'), isTrue);
    expect(isRouteProbeSuccess(200, null), isTrue);
    // HTML 错误页/拦截页回 200 也不算通。
    expect(isRouteProbeSuccess(200, 'text/html'), isFalse);
    expect(isRouteProbeSuccess(206, 'text/html; charset=utf-8'), isFalse);
    for (final status in [301, 302, 403, 404, 416, 429, 500, 502, 503]) {
      expect(
        isRouteProbeSuccess(status, 'image/x-icon'),
        isFalse,
        reason: '$status',
      );
    }
    // api.dart 反向依赖 mirrors，探针 UA 存同值常量防循环依赖。
    expect(routeProbeUserAgent, Api.userAgent);
  });
}
