// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 镜像/加速/翻译配置导入导出回归：JSON 主格式、纯文本
/// 一行一条、坏条目跳过、凭据忽略、合并/替换、回退、
/// 初始 14 条保留与恢复默认、老用户状态保留。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/config_import.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('初始 14 条线路保留且为默认开启优质线', () {
    expect(initialMirrorIds.length, 14);
    expect(initialMirrorIds.toSet().length, 14);
    for (final id in initialMirrorIds) {
      expect(mirrorById(id), isNotNull, reason: id);
      expect(defaultMirrorDisabled, isNot(contains(id)), reason: id);
    }
  });

  test('JSON 导入：镜像/加速/翻译三类，凭据字段忽略', () {
    final plan = parseConfigImport('''
{
  "format": "gitapps-route-config",
  "version": 1,
  "mirrors": [
    {"id": "my_mirror", "name": "我的镜像",
     "urlTemplate": "https://mirror.example.com/{url}",
     "token": "should-not-import"},
    {"id": "bad", "urlTemplate": "http://insecure.example.com/{url}"},
    {"id": "ad", "urlTemplate": "https://x.gitproxy.click/{url}"}
  ],
  "accel": {"customTemplate": "https://accel.example.com/{url}"},
  "translate": {
    "engineOrder": ["google", "bing", "unknown-engine"],
    "engineDisabled": ["youdao", "mozhi"]
  }
}
''');
    expect(plan.customMirrors.single.id, 'my_mirror');
    expect(plan.accelCustomTemplate, 'https://accel.example.com/{url}');
    expect(plan.translateEngineOrder, ['google', 'bing']);
    // youdao 为已失效死线引擎，导入过滤；有效引擎保留。
    expect(plan.translateEngineDisabled, ['mozhi']);
    expect(plan.skipped.join(' '), contains('凭据字段已忽略'));
    expect(plan.skipped.length, greaterThanOrEqualTo(3));
  });

  test('纯文本一行一条导入，坏行跳过报告', () {
    final plan = parseConfigImport('''
# 我的线路
https://a.example.com/
https://b.example.com/{url}
http://bad.example.com/{url}
not a url
''');
    expect(plan.customMirrors.length, 2);
    expect(plan.customMirrors.first.urlTemplate, 'https://a.example.com/{url}');
    expect(plan.skipped, isNotEmpty);
  });

  test('合并与替换：冲突更新、初始14与内置池不删', () {
    final settings = AppSettings(
      customMirrors: const [
        CustomMirror(
          id: 'old',
          name: '旧',
          urlTemplate: 'https://old.example.com/{url}',
        ),
      ],
    );
    final plan = parseConfigImport(
      '{"mirrors":[{"id":"old","name":"新",'
      '"urlTemplate":"https://new.example.com/{url}"},'
      '{"id":"extra","urlTemplate":"https://extra.example.com/{url}"}]}',
      existing: settings.customMirrors,
    );
    expect(plan.conflicts, 1);
    applyConfigImport(settings, plan, replace: false);
    expect(settings.customMirrors.length, 2);
    expect(settings.customMirrors.firstWhere((m) => m.id == 'old').name, '新');
    applyConfigImport(settings, plan, replace: true);
    expect(settings.customMirrors.length, 2);
    // 自定义线路进选线池，初始 14 条仍在。
    final resolved = resolveMirrors(
      settings.mirrorOrder,
      settings.mirrorDisabled,
    ).map((m) => m.id).toList();
    expect(resolved, contains('extra'));
    for (final id in initialMirrorIds) {
      expect(resolved, contains(id), reason: id);
    }
  });

  test('导出自己的配置可回导入，不含凭据', () {
    final settings = AppSettings(
      customMirrors: const [
        CustomMirror(
          id: 'mine',
          name: '我的',
          urlTemplate: 'https://mine.example.com/{url}',
        ),
      ],
    );
    settings.accelCustomTemplate = 'https://accel.example.com/{url}';
    final exported = exportRouteConfig(settings);
    expect(exported, isNot(contains('token')));
    final plan = parseConfigImport(exported);
    expect(plan.customMirrors.single.id, 'mine');
    expect(plan.accelCustomTemplate, 'https://accel.example.com/{url}');
    // 回退：导入后用导出快照替换恢复。
    final other = AppSettings();
    applyConfigImport(other, plan, replace: true);
    expect(other.customMirrors.single.id, 'mine');
  });

  test('恢复默认保留自定义，老用户开关状态迁移保留', () {
    final settings = AppSettings(
      customMirrors: const [
        CustomMirror(
          id: 'mine',
          name: '我的',
          urlTemplate: 'https://mine.example.com/{url}',
          enabled: false,
        ),
      ],
    );
    settings.mirrorDisabled = [initialMirrorIds.first];
    restoreDefaultMirrors(settings);
    expect(settings.mirrorDisabled, defaultMirrorDisabled);
    expect(settings.customMirrors.single.id, 'mine');
    expect(settings.customMirrors.single.enabled, isFalse);
    // 设置往返：自定义线路与关闭状态不丢。
    final back = AppSettings.fromJson(settings.toJson());
    expect(back.customMirrors.single.id, 'mine');
    expect(back.customMirrors.single.enabled, isFalse);
  });

  test('重复导入幂等：同配置合并两次不增条目', () {
    final settings = AppSettings();
    final plan = parseConfigImport('https://a.example.com/');
    applyConfigImport(settings, plan, replace: false);
    applyConfigImport(settings, plan, replace: false);
    expect(settings.customMirrors.length, 1);
  });

  test('签名直通无开关：旧字段忽略且不回写', () {
    final back = AppSettings.fromJson({
      'signatureUnverifiedAllowFirstInstall': false,
    });
    expect(back.toJson().containsKey('signatureUnverifiedAllowFirstInstall'),
        isFalse);
  });
}
