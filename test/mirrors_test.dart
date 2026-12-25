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
    expect(search.map((m) => m.id), isNot(contains('hackclub_api'))); // 扩池核实后默认关
    expect(search.map((m) => m.id), isNot(contains('kkgithub')));
  });

  test('模板占位符：url/path/apiPath/urlWithoutScheme', () {
    const url = 'https://github.com/lhjyxy/GitApps/releases/download/v1/a.ipa';
    expect(mirrorById('gh_proxy_org')!.apply(url), 'https://gh-proxy.org/$url');
    expect(
      mirrorById('kkgithub')!.apply(url),
      'https://kkgithub.com/lhjyxy/GitApps/releases/download/v1/a.ipa',
    );
    expect(
      mirrorById('gitclone')!.apply(url),
      'https://gitclone.com/github.com/lhjyxy/GitApps/releases/download/v1/a.ipa',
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

  test('下载镜像默认打开、多线程默认 32 上限 128', () {
    final fresh = AppSettings();
    expect(fresh.mirrorEnabled, isTrue);
    expect(fresh.downloadThreads, 32);
    // 旧数据缺字段按新默认，迁移标记未落（load 时一次性迁移）。
    final legacy = AppSettings.fromJson({});
    expect(legacy.mirrorEnabled, isTrue);
    expect(legacy.downloadThreads, 32);
    expect(legacy.mirrorDefaultApplied, isFalse);
    expect(legacy.threadsDefaultApplied, isFalse);
    // 显式关镜像/改线程并落标记后尊重选择，不被默认顶回。
    final chosen = AppSettings.fromJson({
      'mirrorEnabled': false,
      'mirrorDefaultApplied': true,
      'downloadThreads': 8,
      'threadsDefaultApplied': true,
    });
    expect(chosen.mirrorEnabled, isFalse);
    expect(chosen.downloadThreads, 8);
    // 超上限钳制到 128。
    expect(AppSettings.fromJson({'downloadThreads': 999}).downloadThreads, 128);
    final restored = AppSettings.fromJson(fresh.toJson());
    expect(restored.mirrorEnabled, isTrue);
    expect(restored.downloadThreads, 32);
    expect(restored.mirrorDefaultApplied, isTrue);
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
}
