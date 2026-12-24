import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/update_logic.dart';

ReleaseAsset asset(String name, [int size = 10000000]) =>
    ReleaseAsset(name: name, size: size, url: 'https://example.com/$name');

void main() {
  group('pickAsset 挑包', () {
    test('arm64 默认挑 arm64-v8a 包', () {
      final result = pickAsset([
        asset('app-armeabi-v7a.apk'),
        asset('app-arm64-v8a.apk'),
        asset('app-x86_64.apk'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.apk');
    });

    test('arm64 写法变体都认', () {
      for (final name in [
        'app-arm64.apk',
        'app-aarch64.apk',
        'app-arm64_v8a-release.apk',
      ]) {
        final result = pickAsset([asset(name)], TargetArch.arm64);
        expect(result.asset?.name, name, reason: name);
      }
    });

    test('无 arm64 时退通用包', () {
      final result = pickAsset([
        asset('app-armeabi-v7a.apk'),
        asset('app-universal.apk'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-universal.apk');
    });

    test('无标记包当通用候选', () {
      final result = pickAsset([asset('app-release.apk')], TargetArch.arm64);
      expect(result.asset?.name, 'app-release.apk');
    });

    test('只有其他架构不乱下', () {
      final result = pickAsset([
        asset('app-armeabi-v7a.apk'),
        asset('app-x86_64.apk'),
      ], TargetArch.arm64);
      expect(result.found, isFalse);
      expect(result.reason, contains('手动选择'));
    });

    test('源码包与校验文件排除', () {
      final result = pickAsset([
        asset('source-code.zip'),
        asset('app-arm64-v8a.apk.sha256'),
        asset('app.aab'),
        asset('app-arm64-v8a.apk'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.apk');
      expect(result.candidates, 1);
    });

    test('同架构优先正式包而非 debug/beta', () {
      final result = pickAsset([
        asset('app-arm64-v8a-debug.apk', 5000000),
        asset('app-arm64-v8a.apk', 20000000),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.apk');
    });

    test('通用优先时先挑 universal', () {
      final result = pickAsset([
        asset('app-arm64-v8a.apk'),
        asset('app-universal.apk'),
      ], TargetArch.universal);
      expect(result.asset?.name, 'app-universal.apk');
    });

    test('armeabi-v7a 目标挑 32 位包', () {
      final result = pickAsset([
        asset('app-arm64-v8a.apk'),
        asset('app-armeabi-v7a.apk'),
      ], TargetArch.arm32);
      expect(result.asset?.name, 'app-armeabi-v7a.apk');
    });

    test('没有 APK 资产时明确说明', () {
      final result = pickAsset([asset('notes.txt')], TargetArch.arm64);
      expect(result.found, isFalse);
    });
  });

  group('compareVersions 版本比较', () {
    test('新版判定', () {
      final c = compareVersions(latestTag: 'v1.4.92', installedVersion: '1.4.91');
      expect(c.verdict, VersionVerdict.newer);
      expect(c.latest, '1.4.92');
    });

    test('已最新判定', () {
      expect(
        compareVersions(latestTag: 'v2.0', installedVersion: '2.0.0').verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(latestTag: '1.9', installedVersion: '2.0').verdict,
        VersionVerdict.upToDate,
      );
    });

    test('同版本 tag 不误报更新', () {
      expect(
        compareVersions(latestTag: 'v4.1.7', installedVersion: '4.1.7').verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(latestTag: '4.1.7', installedVersion: '4.1.7.0').verdict,
        VersionVerdict.upToDate,
      );
    });

    test('tag 带日期前缀不误报', () {
      expect(
        compareVersions(
          latestTag: '20261223-v4.1.7',
          installedVersion: '4.1.7',
        ).verdict,
        VersionVerdict.upToDate,
      );
      expect(normalizeVersion('2026.12.23-4.1.7'), '4.1.7');
    });

    test('带后缀 tag 抽数字段', () {
      expect(
        compareVersions(
          latestTag: 'release-3.1.0-beta',
          installedVersion: '3.0.9',
        ).verdict,
        VersionVerdict.newer,
      );
    });

    test('判不了不假报', () {
      expect(
        compareVersions(latestTag: 'latest', installedVersion: '1.0').verdict,
        VersionVerdict.unknown,
      );
      expect(
        compareVersions(latestTag: 'v1.0', installedVersion: '').verdict,
        VersionVerdict.unknown,
      );
    });

    test('normalizeVersion 去构建元数据', () {
      expect(normalizeVersion('v1.2.3+45'), '1.2.3');
      expect(normalizeVersion(''), '');
    });
  });

  group('parseRepoLink 链接解析', () {
    test('标准链接', () {
      expect(parseRepoLink('https://github.com/termux/termux-app')?.repo,
          'termux-app');
    });
    test('尾随路径与 .git', () {
      expect(
          parseRepoLink('https://github.com/a/b/releases/tag/v1')?.owner, 'a');
      expect(parseRepoLink('github.com/a/b.git')?.repo, 'b');
      expect(parseRepoLink('a/b')?.owner, 'a');
    });
    test('整段文字里抽链接', () {
      expect(parseRepoLink('看这个 https://github.com/a/b 很好')?.repo, 'b');
    });
    test('非法链接返回 null', () {
      expect(parseRepoLink('https://example.com/a/b'), isNull);
      expect(parseRepoLink('不是链接'), isNull);
      expect(parseRepoLink('https://github.com/settings/profile'), isNull);
    });
  });

  group('compareVersions 更新判定', () {
    test('已装等于最新不再误报', () {
      expect(
        compareVersions(latestTag: 'v3.1.5', installedVersion: '3.1.5').verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(latestTag: '3.1.5', installedVersion: 'v3.1.5').verdict,
        VersionVerdict.upToDate,
      );
    });
  });

  group('pickAsset 选择顺序', () {
    test('通用优先排第一时挑 universal 包', () {
      final result = pickAsset(
        [asset('app-arm64-v8a.apk'), asset('app-universal.apk')],
        TargetArch.arm64,
        order: const ['universal', 'arch', 'formal', 'size'],
      );
      expect(result.asset?.name, 'app-universal.apk');
    });
    test('体积优先排第一时挑小包', () {
      final result = pickAsset(
        [asset('app-arm64-v8a.apk', 50000000), asset('app-universal.apk', 9000000)],
        TargetArch.arm64,
        order: const ['size', 'arch', 'formal', 'universal'],
      );
      expect(result.asset?.name, 'app-universal.apk');
    });
  });

  group('User-Agent', () {
    test('UA 纯 ASCII（HTTP 头不允许中文）', () {
      expect(Api.userAgent.codeUnits.every((c) => c < 128), isTrue);
      expect(Api.userAgent, 'GitApps/3.2.7 (Android)');
    });
  });
}
