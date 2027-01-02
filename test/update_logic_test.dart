import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
import 'package:gitapps/engine/install_collect.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/link_parse.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/engine/update_logic.dart';

ReleaseAsset asset(String name, [int size = 10000000]) =>
    ReleaseAsset(name: name, size: size, url: 'https://example.com/$name');

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');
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

    test('Keyguard 手机默认 Mobile 不选 Watch 小包', () {
      final result = pickAsset(
        [
          asset('Keyguard-Watch-3.15.0.apk', 9000000),
          asset('Keyguard-Mobile-3.15.0.apk', 95000000),
        ],
        TargetArch.arm64,
        identityHints: const ['keyguard-app', 'Keyguard'],
      );
      expect(result.asset?.name, 'Keyguard-Mobile-3.15.0.apk');
      // 上次误选 Watch 的缓存不得毒化手机更新。
      final poisoned = pickAsset(
        [
          asset('Keyguard-Watch-3.15.0.apk', 9000000),
          asset('Keyguard-Mobile-3.15.0.apk', 95000000),
        ],
        TargetArch.arm64,
        identityHints: const ['keyguard-app', 'Keyguard'],
        previousAssetName: 'Keyguard-Watch-3.14.0.apk',
      );
      expect(poisoned.asset?.name, 'Keyguard-Mobile-3.15.0.apk');
    });

    test('非手机形态判定表：wear/tv/desktop 让位手机与无标记', () {
      for (final bad in [
        'Foo-Watch-1.0.apk',
        'Foo-WearOS-1.0.apk',
        'Foo-AndroidTV-1.0.apk',
        'Foo-TV-1.0.apk',
        'Foo-Desktop-1.0.apk',
      ]) {
        expect(
          pickAsset([
            asset(bad, 1000000),
            asset('Foo-Android-1.0.apk', 50000000),
          ], TargetArch.arm64).asset?.name,
          'Foo-Android-1.0.apk',
          reason: bad,
        );
        expect(
          pickAsset([
            asset(bad, 1000000),
            asset('Foo-1.0.apk', 50000000),
          ], TargetArch.arm64).asset?.name,
          'Foo-1.0.apk',
          reason: bad,
        );
      }
      // 只有 Watch 包时仍可选，手动/手表场景不堵死。
      expect(
        pickAsset([asset('Foo-Watch-1.0.apk')], TargetArch.arm64).asset?.name,
        'Foo-Watch-1.0.apk',
      );
      // watchtower 是功能名不是手表形态，不误伤。
      expect(isNonPhoneAsset('Foo-Watchtower-1.0.apk'), isFalse);
      expect(assetFormFactorRank('Foo-Mobile-1.0.apk'), 0);
      expect(assetFormFactorRank('Foo-1.0.apk'), 1);
      expect(assetFormFactorRank('Foo-Watch-1.0.apk'), 2);
    });

    test('没有 APK 资产时明确说明', () {
      final result = pickAsset([asset('notes.txt')], TargetArch.arm64);
      expect(result.found, isFalse);
    });
  });

  group('compareVersions 版本比较', () {
    test('新版判定', () {
      final c = compareVersions(
        latestTag: 'v1.4.92',
        installedVersion: '1.4.91',
      );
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
        compareVersions(
          latestTag: '4.1.7',
          installedVersion: '4.1.7.0',
        ).verdict,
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

    test('单整数主版带 .r修订.哈希 不误报降级为更新（HMA-OSS）', () {
      expect(normalizeVersion('oss-98.r530.6183b01'), '98');
      expect(normalizeVersion('oss-179'), '179');
      expect(
        compareVersions(
          latestTag: 'oss-98.r530.6183b01',
          installedVersion: 'oss-179',
        ).verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersionTags('oss-179', 'oss-98.r530.6183b01'),
        greaterThan(0),
      );
      // 反向不漏报：真更新的单整数主版仍判新。
      expect(
        compareVersions(
          latestTag: 'oss-180.r1.2',
          installedVersion: 'oss-179',
        ).verdict,
        VersionVerdict.newer,
      );
      expect(isPrereleaseVersionTag('oss-98.r530.6183b01'), isFalse);
      // 名字带数字不回归。
      expect(normalizeVersion('app2-v1.0'), '1.0');
      expect(normalizeVersion('build123-v2.0'), '2.0');
    });

    test('isDowngradePackage versionCode 防线', () {
      expect(
        isDowngradePackage(
          apkVersionCode: 7304581,
          installedVersionCode: 7304662,
        ),
        isTrue,
      );
      expect(
        isDowngradePackage(
          apkVersionCode: 7304662,
          installedVersionCode: 7304662,
        ),
        isFalse,
      );
      expect(
        isDowngradePackage(apkVersionCode: 0, installedVersionCode: 7304662),
        isFalse,
      );
    });

    test('同主版本修订/热修复判新（找茬 P1-9）', () {
      // r 修订：r2 > r1 > 无修订，基础段仍最优先不回退 beta9 修复。
      expect(compareVersionTags('oss-179.r2', 'oss-179.r1'), greaterThan(0));
      expect(compareVersionTags('oss-179.r1', 'oss-179'), greaterThan(0));
      expect(
        compareVersions(
          latestTag: 'oss-179.r2',
          installedVersion: 'oss-179.r1',
        ).verdict,
        VersionVerdict.newer,
      );
      expect(compareVersionTags('oss-98.r530.6183b01', 'oss-179'), lessThan(0));
      expect(compareVersionTags('oss-180.r1.2', 'oss-179'), greaterThan(0));
      expect(compareVersionTags('oss-180.r1.2', 'oss-180.r1'), greaterThan(0));
      // 修订段后的哈希尾巴不冒充主版本。
      expect(normalizeVersion('oss-98.r530.6183.9999'), '98');
      expect(
        compareVersionTags('oss-98.r530.6183.9999', 'oss-179'),
        lessThan(0),
      );
      // hotfix 修订：hotfix2 > hotfix1 > 正式版，仍旧于下一基础版。
      expect(compareVersionTags('1.0-hotfix2', '1.0-hotfix1'), greaterThan(0));
      expect(compareVersionTags('1.0-hotfix1', '1.0'), greaterThan(0));
      expect(compareVersionTags('1.0-hotfix2', '1.0.1'), lessThan(0));
      expect(isFormalVersionTag('1.0-hotfix2'), isTrue);
      // 字母后缀：数字作次序，字母序优先于数字。
      expect(compareVersionTags('1.0a2', '1.0a1'), greaterThan(0));
      expect(compareVersionTags('1.0a1', '1.0'), greaterThan(0));
      expect(compareVersionTags('1.0b1', '1.0a9'), greaterThan(0));
      // prerelease 阶段序不被修订段顶翻：rc 仍旧于正式版。
      expect(compareVersionTags('1.0-rc1', '1.0'), lessThan(0));
      expect(compareVersionTags('1.0-hotfix1', '1.0-rc9'), greaterThan(0));
      // 架构/名字后缀不冒充修订。
      expect(compareVersionTags('1.0-arm64', '1.0'), 0);
    });

    test('versionCode 联合判定（找茬 P1-7）', () {
      // tag 新但包 versionCode 低/相等：不是可装更新，不误报。
      expect(
        compareVersions(
          latestTag: 'v2.0',
          installedVersion: '1.0',
          latestVersionCode: 90,
          installedVersionCode: 100,
        ).verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(
          latestTag: 'v2.0',
          installedVersion: '1.0',
          latestVersionCode: 100,
          installedVersionCode: 100,
        ).verdict,
        VersionVerdict.upToDate,
      );
      // 同名热修复 versionCode 高：判新不漏报。
      expect(
        compareVersions(
          latestTag: 'v1.0',
          installedVersion: '1.0',
          latestVersionCode: 101,
          installedVersionCode: 100,
        ).verdict,
        VersionVerdict.newer,
      );
      // tag 判不了时 versionCode 补位；未知时退回 versionName。
      expect(
        compareVersions(
          latestTag: 'latest',
          installedVersion: '1.0',
          latestVersionCode: 101,
          installedVersionCode: 100,
        ).verdict,
        VersionVerdict.newer,
      );
      expect(
        compareVersions(
          latestTag: 'v2.0',
          installedVersion: '1.0',
          installedVersionCode: 100,
        ).verdict,
        VersionVerdict.newer,
      );
    });

    test('assetNameVersion zip 资产版本解析（找茬 P1-8）', () {
      expect(assetNameVersion('LSPosed-v1.9.2-release.zip'), '1.9.2');
      expect(assetNameVersion('mod-v179.zip'), '179');
      expect(assetNameVersion('mod-arm64-v8a.zip'), isNull);
      expect(assetNameVersion('mod-release.zip'), isNull);
      expect(
        compareVersionTags(assetNameVersion('mod-v1.0-hotfix2.zip')!, '1.0'),
        greaterThan(0),
      );
      // 单整数主版带 .r修订.哈希：修订/哈希尾巴不冒充
      // 主版本（zip 资产名与 tag 同口径，HMA-OSS）。
      for (final name in [
        'mod-v98.r530.6183b01.zip',
        'mod-v98.r530.6183.9999.zip',
        'mod-v98-r530.6183b01.zip',
      ]) {
        final v = assetNameVersion(name);
        expect(v, isNotNull, reason: name);
        expect(normalizeVersion(v!), '98', reason: name);
        expect(compareVersionTags(v, '179'), lessThan(0), reason: name);
        expect(
          compareVersions(latestTag: v, installedVersion: '179').verdict,
          VersionVerdict.upToDate,
          reason: name,
        );
      }
      // tag 侧其他分隔形态同口径：哈希后缀不进主版本，
      // 真更新的单整数主版仍判新。
      expect(normalizeVersion('oss-98-r530.6183b01'), '98');
      expect(normalizeVersion('v98-6183b01'), '98');
      expect(normalizeVersion('98+530.6183'), '98');
      expect(
        compareVersions(
          latestTag: 'oss-180.r530.6183b01',
          installedVersion: 'oss-179',
        ).verdict,
        VersionVerdict.newer,
      );
    });

    test('normalizeVersion 去构建元数据', () {
      expect(normalizeVersion('v1.2.3+45'), '1.2.3');
      expect(normalizeVersion(''), '');
    });
  });

  group('parseRepoLink 链接解析', () {
    test('标准链接', () {
      expect(
        parseRepoLink('https://github.com/termux/termux-app')?.repo,
        'termux-app',
      );
    });
    test('尾随路径与 .git', () {
      expect(
        parseRepoLink('https://github.com/a/b/releases/tag/v1')?.owner,
        'a',
      );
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
        [
          asset('app-arm64-v8a.apk', 50000000),
          asset('app-universal.apk', 9000000),
        ],
        TargetArch.arm64,
        order: const ['size', 'arch', 'formal', 'universal'],
      );
      expect(result.asset?.name, 'app-universal.apk');
    });
  });

  group('自更新预览通道', () {
    test('同版 -preview 不误报，下一预览版判新', () {
      expect(
        compareVersions(
          latestTag: 'v3.2.8-preview',
          installedVersion: '3.2.8-preview',
        ).verdict,
        VersionVerdict.upToDate,
      );
      expect(
        compareVersions(
          latestTag: 'v3.2.8-preview',
          installedVersion: '3.2.7-preview',
        ).verdict,
        VersionVerdict.newer,
      );
    });
  });

  group('自更新 beta 通道不误报同基数正式版', () {
    test('betaN 不被同基数正式版误报（真机 beta2 提示 v1.5.0）', () {
      for (final installed in ['1.5.0beta1', '1.5.0beta2', '1.5.0beta6']) {
        expect(
          isNewerSelfUpdate(tag: 'v1.5.0', installedVersion: installed),
          isFalse,
          reason: installed,
        );
      }
      expect(
        isNewerSelfUpdate(tag: 'v1.4.9', installedVersion: '1.5.0beta2'),
        isFalse,
      );
    });

    test('beta 用户仍能收到更新的 beta 与更高基数正式版', () {
      expect(
        isNewerSelfUpdate(
          tag: 'v1.5.0beta3',
          prerelease: true,
          installedVersion: '1.5.0beta2',
        ),
        isTrue,
      );
      expect(
        isNewerSelfUpdate(
          tag: 'v1.5.0beta2',
          prerelease: true,
          installedVersion: '1.5.0beta2',
        ),
        isFalse,
      );
      expect(
        isNewerSelfUpdate(
          tag: 'v1.5.0beta1',
          prerelease: true,
          installedVersion: '1.5.0beta2',
        ),
        isFalse,
      );
      expect(
        isNewerSelfUpdate(tag: 'v1.5.1', installedVersion: '1.5.0beta6'),
        isTrue,
      );
      expect(
        isNewerSelfUpdate(
          tag: 'v1.6.0beta1',
          prerelease: true,
          installedVersion: '1.5.0beta6',
        ),
        isTrue,
      );
    });

    test('正式版用户不被 beta 回推，旧预览通道继任不变', () {
      expect(
        isNewerSelfUpdate(
          tag: 'v1.5.0beta2',
          prerelease: true,
          installedVersion: '1.5.0',
        ),
        isFalse,
      );
      expect(
        isNewerSelfUpdate(tag: 'v1.5.1', installedVersion: '1.5.0'),
        isTrue,
      );
      expect(
        isNewerSelfUpdate(tag: 'v1.5.0', installedVersion: '3.2.24-preview'),
        isTrue,
      );
    });
  });

  group('自更新红点提示', () {
    test('新版 tag 亮红点，同版/旧版/空不亮（升级后自动失效）', () {
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v${AppState.selfVersion}-preview';
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v0.4.0-preview';
      expect(state.hasSelfUpdate, isFalse);
      // 通道口径：正式版用户不收预发布提示；预览版用户收预发布。
      // Windows 版号 0.5.0：旧版 tag 不亮。
      state.selfUpdateTag = 'v0.4.0';
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v99.0.0-preview';
      expect(state.hasSelfUpdate, AppState.selfIsPreview);
      state.selfUpdateTag = 'v0.4.9';
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v${AppState.selfVersion}';
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v99.0.0';
      expect(state.hasSelfUpdate, isTrue);
    });
  });

  group('zip 更新（无 APK 资产）', () {
    test('pickZipAsset 正式 zip 优先于 debug，源码/校验 zip 排除', () {
      final picked = pickZipAsset([
        asset('LSPosed-v2.2.3-debug.zip'),
        asset('source-code.zip'),
        asset('checksums.zip'),
        asset('LSPosed-v2.2.3-release.zip'),
      ], TargetArch.arm64);
      expect(picked?.name, 'LSPosed-v2.2.3-release.zip');
    });

    test('pickZipAsset 只有其他架构 zip 不乱选，无 zip 返回空', () {
      expect(pickZipAsset([asset('mod-x86_64.zip')], TargetArch.arm64), isNull);
      expect(
        pickZipAsset([
          asset('mod.tar.gz'),
          asset('notes.txt'),
        ], TargetArch.arm64),
        isNull,
      );
      expect(
        pickZipAsset([
          asset('mod-x86_64.zip'),
          asset('mod-arm64-v8a.zip'),
        ], TargetArch.arm64)?.name,
        'mod-arm64-v8a.zip',
      );
    });

    test('安装包与模块包两个 zip 并存时选安装包，不按最小体积选模块', () {
      // lhj 2026-12-25 真机反馈：模块 zip 体积小被误选为更新包。
      final picked = pickZipAsset(
        [
          asset('Foo-v2.0-module.zip', 1000000),
          asset('Foo-v2.0-installer.zip', 20000000),
        ],
        TargetArch.arm64,
        identityHints: const ['Foo'],
      );
      expect(picked?.name, 'Foo-v2.0-installer.zip');
      // 主包 zip 与模块 zip 并存选主包；只有模块包仍可选。
      expect(
        pickZipAsset(
          [
            asset('Foo-v2.0-module.zip', 1000000),
            asset('Foo-v2.0.zip', 20000000),
          ],
          TargetArch.arm64,
          identityHints: const ['Foo'],
        )?.name,
        'Foo-v2.0.zip',
      );
      expect(
        pickZipAsset([
          asset('LSPosed-v2.2.3-release.zip'),
        ], TargetArch.arm64)?.name,
        'LSPosed-v2.2.3-release.zip',
      );
    });

    test('更新跟随上次资产身份，APK 同理不挑错变体', () {
      final picked = pickAsset(
        [
          asset('Foo-manager-arm64-v8a.apk', 5000000),
          asset('Foo-companion-arm64-v8a.apk', 1000000),
        ],
        TargetArch.arm64,
        identityHints: const ['Foo'],
        previousAssetName: 'Foo-manager-arm64-v8a.apk',
      );
      expect(picked.asset?.name, 'Foo-manager-arm64-v8a.apk');
      // 主包不被 lite 小包冒充。
      expect(
        pickAsset(
          [
            asset('Foo-lite-arm64-v8a.apk', 1000000),
            asset('Foo-arm64-v8a.apk', 20000000),
          ],
          TargetArch.arm64,
          identityHints: const ['Foo'],
        ).asset?.name,
        'Foo-arm64-v8a.apk',
      );
    });

    test('同档不同变体无法判定身份时不乱选，明示手动选择', () {
      final result = pickAsset(
        [
          asset('Foo-foss-arm64-v8a.apk', 1000000),
          asset('Foo-gms-arm64-v8a.apk', 20000000),
        ],
        TargetArch.arm64,
        identityHints: const ['Foo'],
      );
      expect(result.found, isFalse);
      expect(result.reason, contains('手动选择'));
      final zip = pickZipAssetResult(
        [asset('Foo-foss.zip', 1000000), asset('Foo-gms.zip', 20000000)],
        TargetArch.arm64,
        identityHints: const ['Foo'],
      );
      expect(zip.found, isFalse);
      expect(zip.reason, contains('手动选择'));
    });

    test('无 APK 新版不算可更新提示，只算 zip 单独栏', () {
      const zipOnly = UpdateInfo(
        packageName: 'org.lsposed.manager',
        fullName: 'LSPosed/LSPosed',
        latestTag: 'v2.2.3',
        verdict: VersionVerdict.newer,
        altAssetName: 'LSPosed-v2.2.3-release.zip',
        altAssetUrl: 'https://example.com/LSPosed-v2.2.3-release.zip',
        altAssetSize: 123,
      );
      expect(zipOnly.hasUpdate, isTrue);
      expect(zipOnly.hasApkUpdate, isFalse);
      expect(zipOnly.canOneTapUpdate, isFalse);
      expect(zipOnly.hasNonApkUpdate, isTrue);
      expect(zipOnly.canDownloadAlt, isTrue);
      // alt 资产随缓存持久化往返不丢。
      final restored = UpdateInfo.fromJson(zipOnly.toJson());
      expect(restored.altAssetName, zipOnly.altAssetName);
      expect(restored.hasNonApkUpdate, isTrue);

      const apk = UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v2',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
      );
      expect(apk.hasApkUpdate, isTrue);
      expect(apk.hasNonApkUpdate, isFalse);
    });
  });

  group('User-Agent', () {
    test('UA 纯 ASCII（HTTP 头不允许中文）', () {
      expect(Api.userAgent.codeUnits.every((c) => c < 128), isTrue);
      expect(Api.userAgent, 'GitApps/${AppState.selfVersion} (Windows)');
    });
  });

  group('Release 列表 100 上限与筛选', () {
    test('官方与后端兜底同为 per_page=100，不截断 20', () {
      expect(Api.releasesPerPage, 100);
      expect(
        Api.githubReleasesPath('lhjyxy', 'GitApps'),
        'repos/lhjyxy/GitApps/releases?per_page=100',
      );
      expect(
        Api.backendReleasesPath('lhjyxy', 'GitApps'),
        'releases/lhjyxy/GitApps?page=1&per_page=100',
      );
    });

    test('全部/稳定版/预发布/有安装包筛选真实生效且保序', () {
      Release rel(String tag, {bool pre = false, bool apk = false}) => Release(
        tag: tag,
        prerelease: pre,
        assets: apk ? [asset('$tag.apk')] : const [],
      );
      final releases = [
        rel('v3', pre: true, apk: true),
        rel('v2', apk: true),
        rel('v1'),
        rel('v0', pre: true),
      ];
      List<String> tags(ReleaseListFilter f) =>
          filterReleases(releases, f).map((r) => r.tag).toList();
      expect(tags(ReleaseListFilter.all), ['v3', 'v2', 'v1', 'v0']);
      expect(tags(ReleaseListFilter.stable), ['v2', 'v1']);
      expect(tags(ReleaseListFilter.prerelease), ['v3', 'v0']);
      expect(tags(ReleaseListFilter.withApk), ['v3', 'v2']);
    });
  });

  group('角标残留清理', () {
    UpdateInfo info({
      String pkg = 'a.b',
      String repo = 'a/b',
      String tag = 'v2.0.0',
      VersionVerdict verdict = VersionVerdict.newer,
    }) => UpdateInfo(
      packageName: pkg,
      fullName: repo,
      latestTag: tag,
      verdict: verdict,
      assetName: 'b.apk',
      assetUrl: 'https://example.com/b.apk',
    );

    test('卸载/解除关联/改关联/已升级条目判失效，真更新保留', () {
      // 已卸载。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: null,
          linkedFullName: 'a/b',
        ),
        isTrue,
      );
      // 已解除/跳过关联。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '1.0.0',
          linkedFullName: null,
        ),
        isTrue,
      );
      // 关联已改到别的仓库，旧仓库条目失效。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '1.0.0',
          linkedFullName: 'c/d',
        ),
        isTrue,
      );
      // 已升级到最新版（或更高）：旧「有新版」失效。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '2.0.0',
          linkedFullName: 'a/b',
        ),
        isTrue,
      );
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '2.1.0',
          linkedFullName: 'A/B',
        ),
        isTrue,
      );
      // 真更新保留；判不了新旧不误删。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '1.0.0',
          linkedFullName: 'a/b',
        ),
        isFalse,
      );
      expect(
        updateInfoIsStale(
          info(tag: 'release-x'),
          installedVersion: '1.0.0',
          linkedFullName: 'a/b',
        ),
        isFalse,
      );
      // 已是最新条目保留（应用库显示已最新），不算残留。
      expect(
        updateInfoIsStale(
          info(verdict: VersionVerdict.upToDate),
          installedVersion: '2.0.0',
          linkedFullName: 'a/b',
        ),
        isFalse,
      );
      // 自身按通道判定：tag 不比当前版新即失效。
      expect(
        updateInfoIsStale(
          info(pkg: AppState.selfPackage, repo: AppState.selfRepo),
          installedVersion: AppState.selfVersion,
          linkedFullName: AppState.selfRepo,
          isSelf: true,
          selfTagIsNewer: false,
        ),
        isTrue,
      );
    });

    test('角标计数只数仍已装且关联一致的条目', () {
      final infos = [
        info(), // 真更新
        info(pkg: 'gone.app', repo: 'gone/app'), // 已卸载残留
        info(pkg: 'c.d', repo: 'c/d'), // 已解除关联残留
        info(
          pkg: 'e.f',
          repo: 'e/f',
          verdict: VersionVerdict.upToDate,
        ), // 无更新不数
      ];
      final linked = {'a.b': 'a/b', 'gone.app': 'gone/app', 'e.f': 'e/f'};
      expect(
        countApkUpdateBadges(
          infos,
          installedLoaded: true,
          installedPackages: {'a.b', 'c.d', 'e.f'},
          linkedFullNameFor: (pkg) => linked[pkg],
        ),
        1,
      );
      // 已装列表未读到时按缓存原样数，不闪成 0。
      expect(
        countApkUpdateBadges(
          infos,
          installedLoaded: false,
          installedPackages: const {},
          linkedFullNameFor: (_) => null,
        ),
        3,
      );
    });

    test('跳过关联后旧更新条目清掉，角标归零', () {
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      state.installedApps = const [
        InstalledApp(label: 'B', packageName: 'a.b', versionName: '1.0.0'),
      ];
      state.installedLoaded = true;
      state.matches['a.b'] = const MatchRecord(
        packageName: 'a.b',
        status: 'auto',
        fullName: 'a/b',
        confidence: 0.9,
      );
      state.updateCache['a.b'] = info();
      expect(state.apkUpdateBadgeCount, 1);
      state.skipMatch('a.b');
      expect(state.updateCache.containsKey('a.b'), isFalse);
      expect(state.apkUpdateBadgeCount, 0);
    });
  });

  group('versionCode 进判定与防线全入口（找茬 P1-7/P1-8）', () {
    UpdateInfo info({
      String tag = 'v2.0',
      int assetVersionCode = 90,
      VersionVerdict verdict = VersionVerdict.newer,
    }) => UpdateInfo(
      packageName: 'a.b',
      fullName: 'a/b',
      latestTag: tag,
      verdict: verdict,
      assetName: 'b.apk',
      assetUrl: 'https://example.com/b.apk',
      assetSize: 1000,
      assetVersionCode: assetVersionCode,
    );

    test('缓存失效按 versionCode：误报修剪、热修复保留', () {
      // tag 新但包 versionCode 低：条目失效。
      expect(
        updateInfoIsStale(
          info(),
          installedVersion: '1.0',
          linkedFullName: 'a/b',
          installedVersionCode: 100,
        ),
        isTrue,
      );
      // 同名热修复 versionCode 高：真更新不修剪。
      expect(
        updateInfoIsStale(
          info(tag: 'v1.0', assetVersionCode: 101),
          installedVersion: '1.0',
          linkedFullName: 'a/b',
          installedVersionCode: 100,
        ),
        isFalse,
      );
      // assetVersionCode 随缓存持久化往返不丢。
      expect(UpdateInfo.fromJson(info().toJson()).assetVersionCode, 90);
    });

    test('knownAssetVersionCode 按仓库/tag/资产对证', () {
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v2.0',
        'size': 1000,
        'digest': '',
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'packageName': 'a.b',
        'apkVersionCode': 90,
        'time': 1,
      };
      expect(
        state.knownAssetVersionCode(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v2.0',
          assetName: 'b.apk',
          assetUrl: 'https://example.com/b.apk',
          assetSize: 1000,
        ),
        90,
      );
      // 资产已换（大小变）旧记录不冒充；tag 不同也不认。
      expect(
        state.knownAssetVersionCode(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v2.0',
          assetName: 'b.apk',
          assetUrl: 'https://example.com/b.apk',
          assetSize: 2000,
        ),
        0,
      );
      expect(
        state.knownAssetVersionCode(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v3.0',
          assetName: 'b.apk',
          assetUrl: 'https://example.com/b.apk',
          assetSize: 1000,
        ),
        0,
      );
    });

    test('更新路径已知 versionCode 不高于已装：不下载、缓存失效', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.installedApps = const [
        InstalledApp(
          label: 'B',
          packageName: 'a.b',
          versionName: '1.0',
          versionCode: 100,
        ),
      ];
      state.installedLoaded = true;
      state.matches['a.b'] = const MatchRecord(
        packageName: 'a.b',
        status: 'confirmed',
        fullName: 'a/b',
        confidence: 1,
      );
      state.updateCache['a.b'] = info();
      expect(state.apkUpdateBadgeCount, 1);
      await state.downloadAsset(
        const ReleaseAsset(
          name: 'b.apk',
          size: 1000,
          url: 'https://example.com/b.apk',
        ),
        repoFullName: 'a/b',
        tag: 'v2.0',
        packageName: 'a.b',
        forUpdate: true,
      );
      expect(state.installNotice, contains('不高于已装'));
      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
      expect(state.apkUpdateBadgeCount, 0);
      // 未真下载：下载目录无该文件。
      expect(File('${dir.path}/b.apk').existsSync(), isFalse);
    });

    test('zip 一键更新资产版本旧于已装：不下载、缓存失效', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.installedApps = const [
        InstalledApp(
          label: 'B',
          packageName: 'a.b',
          versionName: '2.0',
          versionCode: 100,
        ),
      ];
      state.installedLoaded = true;
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v3.0',
        verdict: VersionVerdict.newer,
        altAssetName: 'mod-v1.0.zip',
        altAssetUrl: 'https://example.com/mod-v1.0.zip',
        altAssetSize: 1000,
      );
      await state.downloadAsset(
        const ReleaseAsset(
          name: 'mod-v1.0.zip',
          size: 1000,
          url: 'https://example.com/mod-v1.0.zip',
        ),
        repoFullName: 'a/b',
        tag: 'v3.0',
        packageName: 'a.b',
        forUpdate: true,
      );
      expect(state.installNotice, contains('旧于已装'));
      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
      expect(File('${dir.path}/mod-v1.0.zip').existsSync(), isFalse);
    });

    test('待确认直装更新意图降级包停装明示并清记录', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/b.apk').writeAsBytesSync([1, 2, 3]);
      const channel = MethodChannel('com.lhjyxy99.gitapps/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return switch (call.method) {
          'apkPackageInfo' => {
            'packageName': 'a.b',
            'versionName': '3.0',
            'versionCode': 90,
          },
          'installedApps' => [
            {
              'label': 'B',
              'packageName': 'a.b',
              'versionName': '2.0',
              'versionCode': 100,
            },
          ],
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v3.0',
        'size': 3,
        'digest': '',
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'packageName': 'a.b',
        'apkVersionCode': 90,
        'time': 1,
      };
      const pending = PendingInstall(
        packageName: 'a.b',
        fullName: 'a/b',
        tag: 'v3.0',
        assetName: 'b.apk',
        apkVersionName: '3.0',
        apkVersionCode: 90,
        beforeVersionName: '2.0',
        beforeVersionCode: 100,
        time: 1,
      );
      state.pendingInstalls['a.b'] = pending;
      state.updateCache['a.b'] = info(tag: 'v3.0');
      await expectLater(
        state.installPendingInstall(pending),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('不高于已装'),
          ),
        ),
      );
      expect(state.pendingInstalls.containsKey('a.b'), isFalse);
      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
    });
  });

  group('同名重发/包版本未知明示复核（beta13 找茬 P1-5/P1-6）', () {
    test('compareAssetIdentity：digest 定论，大小/时间变化判变更', () {
      // digest 相同：重传 updated_at 变了也还是同一内容。
      expect(
        compareAssetIdentity(
          baselineDigest: 'sha256:aa',
          currentDigest: 'SHA256:AA',
          baselineUpdatedAt: '2026-12-24T00:00:00Z',
          currentUpdatedAt: '2026-12-25T00:00:00Z',
        ),
        AssetIdentityChange.unchanged,
      );
      expect(
        compareAssetIdentity(
          baselineDigest: 'sha256:aa',
          currentDigest: 'sha256:bb',
        ),
        AssetIdentityChange.changed,
      );
      // 无 digest：大小变或 updated_at 变都判已变更。
      expect(
        compareAssetIdentity(baselineSize: 1000, currentSize: 1001),
        AssetIdentityChange.changed,
      );
      expect(
        compareAssetIdentity(
          baselineSize: 1000,
          currentSize: 1000,
          baselineUpdatedAt: '2026-12-24T00:00:00Z',
          currentUpdatedAt: '2026-12-25T00:00:00Z',
        ),
        AssetIdentityChange.changed,
      );
      expect(
        compareAssetIdentity(
          baselineSize: 1000,
          currentSize: 1000,
          baselineUpdatedAt: '2026-12-24T00:00:00Z',
          currentUpdatedAt: '2026-12-24T00:00:00Z',
        ),
        AssetIdentityChange.unchanged,
      );
      // 只有大小相同判不了，不冒充未变更。
      expect(
        compareAssetIdentity(baselineSize: 1000, currentSize: 1000),
        AssetIdentityChange.unknown,
      );
      expect(compareAssetIdentity(), AssetIdentityChange.unknown);
    });

    test('compareVersions：同 tag 资产变更不报更新，tag 新明示复核', () {
      // 同版本误报纠正：同 tag 资产已变更、vc 未知，判已最新。
      final hotfix = compareVersions(
        latestTag: 'v1.0',
        installedVersion: '1.0',
        installedVersionCode: 100,
        assetChange: AssetIdentityChange.changed,
      );
      expect(hotfix.verdict, VersionVerdict.upToDate);
      expect(hotfix.assetRecheckNeeded, isTrue);
      // 同 tag 资产未变更：确认已最新，不明示复核。
      final same = compareVersions(
        latestTag: 'v1.0',
        installedVersion: '1.0',
        installedVersionCode: 100,
        assetChange: AssetIdentityChange.unchanged,
      );
      expect(same.verdict, VersionVerdict.upToDate);
      expect(same.assetRecheckNeeded, isFalse);
      // 同 tag 无基线：判已最新但明示本次无法确认重发。
      final noBaseline = compareVersions(
        latestTag: 'v1.0',
        installedVersion: '1.0',
        installedVersionCode: 100,
      );
      expect(noBaseline.verdict, VersionVerdict.upToDate);
      expect(noBaseline.assetRecheckNeeded, isTrue);
      // P1-6：tag 新但包 vc 未知，判更新并明示待复核，
      // 不声称已确认可装。
      final tagNew = compareVersions(
        latestTag: 'v2.0',
        installedVersion: '1.0',
        installedVersionCode: 100,
      );
      expect(tagNew.verdict, VersionVerdict.newer);
      expect(tagNew.assetRecheckNeeded, isTrue);
      // vc 已知时定论，不明示复核（停装后不重复提示靠它）。
      final known = compareVersions(
        latestTag: 'v2.0',
        installedVersion: '1.0',
        latestVersionCode: 90,
        installedVersionCode: 100,
        assetChange: AssetIdentityChange.changed,
      );
      expect(known.verdict, VersionVerdict.upToDate);
      expect(known.assetRecheckNeeded, isFalse);
    });

    test('sameAssetIdentity/assetVetoApplies：同资产否决，新资产重试', () {
      bool same({
        String digest = '',
        int size = 1000,
        String updatedAt = '2026-12-24T00:00:00Z',
        String tag = 'v2.0',
      }) => sameAssetIdentity(
        baselineFullName: 'a/b',
        baselineTag: 'v2.0',
        baselineAssetName: 'b.apk',
        baselineDigest: 'sha256:aa',
        baselineSize: 1000,
        baselineUpdatedAt: '2026-12-24T00:00:00Z',
        baselineUrl: 'https://example.com/b.apk',
        currentFullName: 'a/b',
        currentTag: tag,
        currentAssetName: 'b.apk',
        currentDigest: digest,
        currentSize: size,
        currentUpdatedAt: updatedAt,
        currentUrl: 'https://example.com/b.apk',
      );
      // digest 相同即同一资产（换 tag 重发同一内容也算）。
      expect(same(digest: 'sha256:aa', tag: 'v2.1'), isTrue);
      // digest 变化是新资产，可重试。
      expect(same(digest: 'sha256:bb'), isFalse);
      // 无 digest 时大小/updated_at 任一变化是新资产。
      expect(same(size: 1001), isFalse);
      expect(same(updatedAt: '2026-12-25T00:00:00Z'), isFalse);
      // BUG-010：digest 一边缺失身份不完整，不认同一资产。
      expect(same(), isFalse);
      // 否决适用：同一资产默认否决；已装降到否决时
      // 以下且该包高于当前已装才放行（重装旧版）。
      expect(
        assetVetoApplies(
          sameAsset: true,
          vetoAssetVersionCode: 90,
          vetoInstalledVersionCode: 100,
          installedVersionCode: 100,
        ),
        isTrue,
      );
      expect(
        assetVetoApplies(
          sameAsset: true,
          vetoAssetVersionCode: 90,
          vetoInstalledVersionCode: 100,
          installedVersionCode: 80,
        ),
        isFalse,
      );
      // 签名类否决（vc 高于已装）不因已装变化放行。
      expect(
        assetVetoApplies(
          sameAsset: true,
          vetoAssetVersionCode: 110,
          vetoInstalledVersionCode: 100,
          installedVersionCode: 90,
        ),
        isTrue,
      );
      expect(assetVetoApplies(sameAsset: false), isFalse);
    });

    test('assetChangeForCheck：已下载记录/缓存基线/复核标记保留', () {
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      const changedAsset = ReleaseAsset(
        name: 'b.apk',
        size: 2000,
        url: 'https://example.com/b.apk',
        digest: 'sha256:bb',
        updatedAt: '2026-12-25T00:00:00Z',
      );
      // 无基线判不了。
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 100,
        ),
        AssetIdentityChange.unknown,
      );
      // 已下载记录包 vc 与已装一致、资产已换：同名重发。
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v1.0',
        'size': 1000,
        'digest': 'sha256:aa',
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'assetUpdatedAt': '2026-12-24T00:00:00Z',
        'packageName': 'a.b',
        'apkVersionCode': 100,
        'time': 1,
      };
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 100,
        ),
        AssetIdentityChange.changed,
      );
      // 已下载记录 vc 与已装不一致不证明已装身份。
      state.downloadedPackages['b.apk']!['apkVersionCode'] = 90;
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 100,
        ),
        AssetIdentityChange.unknown,
      );
      // 上次缓存指纹基线：资产已换判变更。
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v1.0',
        verdict: VersionVerdict.upToDate,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 1000,
        assetDigest: 'sha256:aa',
        assetUpdatedAt: '2026-12-24T00:00:00Z',
        assetRecheckInstalledVersion: '1.0',
        assetRecheckInstalledVersionCode: 100,
      );
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 100,
        ),
        AssetIdentityChange.changed,
      );
      // 疑似热修复标记跨检查保留：缓存指纹已是新资产
      // 也仍判变更，已装变化（装上热修复）后失效。
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v1.0',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 2000,
        assetDigest: 'sha256:bb',
        assetUpdatedAt: '2026-12-25T00:00:00Z',
        assetRecheckNeeded: true,
        assetRecheckInstalledVersion: '1.0',
        assetRecheckInstalledVersionCode: 100,
      );
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 100,
        ),
        AssetIdentityChange.changed,
      );
      expect(
        state.assetChangeForCheck(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v1.0',
          asset: changedAsset,
          installedVersion: '1.0',
          installedVersionCode: 101,
        ),
        AssetIdentityChange.unknown,
      );
      // 新指纹字段随缓存持久化往返不丢。
      final restored = UpdateInfo.fromJson(state.updateCache['a.b']!.toJson());
      expect(restored.assetDigest, 'sha256:bb');
      expect(restored.assetUpdatedAt, '2026-12-25T00:00:00Z');
      expect(restored.assetRecheckNeeded, isTrue);
      expect(restored.assetRecheckInstalledVersionCode, 100);
    });

    test('updateInfoIsStale：同版本旧误报条目修剪', () {
      const info = UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v1.0',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 2000,
        assetRecheckNeeded: true,
        assetRecheckInstalledVersion: '1.0',
        assetRecheckInstalledVersionCode: 100,
      );
      expect(
        updateInfoIsStale(
          info,
          installedVersion: '1.0',
          linkedFullName: 'a/b',
          installedVersionCode: 100,
        ),
        isTrue,
      );
      expect(
        updateInfoIsStale(
          info,
          installedVersion: '1.0',
          linkedFullName: 'a/b',
          installedVersionCode: 101,
        ),
        isTrue,
      );
    });

    test('后台否决记录：前台判否决且更新意图不重复下载', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.installedApps = const [
        InstalledApp(
          label: 'B',
          packageName: 'a.b',
          versionName: '1.0',
          versionCode: 100,
        ),
      ];
      state.installedLoaded = true;
      state.matches['a.b'] = const MatchRecord(
        packageName: 'a.b',
        status: 'confirmed',
        fullName: 'a/b',
        confidence: 1,
      );
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v2.0',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 1000,
        assetRecheckNeeded: true,
        assetRecheckInstalledVersion: '1.0',
        assetRecheckInstalledVersionCode: 100,
      );
      state.backgroundUpdateRecords = {
        'a.b': {
          'veto': {
            'fullName': 'a/b',
            'tag': 'v2.0',
            'assetName': 'b.apk',
            'url': 'https://example.com/b.apk',
            'size': 1000,
            'digest': 'sha256:aa',
            'updatedAt': '2026-12-24T00:00:00Z',
            'assetVersionCode': 90,
            'installedVersionCode': 100,
            'reason': 'versionCode 90 不高于已装 100',
          },
        },
      };
      const vetoedAsset = ReleaseAsset(
        name: 'b.apk',
        size: 1000,
        url: 'https://example.com/b.apk',
        digest: 'sha256:aa',
        updatedAt: '2026-12-24T00:00:00Z',
      );
      expect(
        state.backgroundVetoFor(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v2.0',
          asset: vetoedAsset,
          installedVersionCode: 100,
        ),
        isNotNull,
      );
      // digest 变化的新资产不命中否决，可重试。
      expect(
        state.backgroundVetoFor(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v2.0',
          asset: const ReleaseAsset(
            name: 'b.apk',
            size: 1000,
            url: 'https://example.com/b.apk',
            digest: 'sha256:bb',
            updatedAt: '2026-12-25T00:00:00Z',
          ),
          installedVersionCode: 100,
        ),
        isNull,
      );
      // 否决资产 vc 前台已知，不重复下载复核。
      expect(
        state.knownAssetVersionCode(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v2.0',
          assetName: 'b.apk',
          assetUrl: 'https://example.com/b.apk',
          assetSize: 1000,
          assetDigest: 'sha256:aa',
          assetUpdatedAt: '2026-12-24T00:00:00Z',
          installedVersionCode: 100,
        ),
        90,
      );
      await state.downloadAsset(
        vetoedAsset,
        repoFullName: 'a/b',
        tag: 'v2.0',
        packageName: 'a.b',
        forUpdate: true,
      );
      expect(state.installNotice, contains('否决'));
      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
      expect(state.updateCache['a.b']?.assetRecheckNeeded, isFalse);
      expect(state.updateCache['a.b']?.assetDigest, 'sha256:aa');
      expect(File('${dir.path}/b.apk').existsSync(), isFalse);
    });
  });

  group('角标/后台余项（7.8 #3/#4/#15 前台侧）', () {
    void mockInstalled(List<Map<String, Object>> apps) {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.lhjyxy99.gitapps/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        return call.method == 'installedApps' ? apps : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    AppState resumeState(Directory dir) {
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.settings.autoRecognize = false;
      state.settings.autoCheckUpdates = false;
      return state;
    }

    test('回前台重算查后台否决：否决资产不复活角标，未否决照常翻 newer，'
        '自身同 tag 已知 vc 热修复不翻回', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      // 否决记录模拟后台在应用不在前台时写入文件，
      // 内存里没有，回前台必须重读才查得到。
      File('${dir.path}/background_update_vetoes.json').writeAsStringSync(
        jsonEncode({
          'a.b': {
            'veto': {
              'fullName': 'a/b',
              'tag': 'v2.0',
              'assetName': 'b.apk',
              'url': 'https://example.com/b.apk',
              'size': 1000,
              'digest': 'sha256:aa',
              'updatedAt': '2026-12-24T00:00:00Z',
              'assetVersionCode': 90,
              'installedVersionCode': 100,
              'reason': 'versionCode 90 不高于已装 100',
            },
          },
        }),
      );
      mockInstalled([
        {
          'label': 'B',
          'packageName': 'a.b',
          'versionName': '1.0',
          'versionCode': 100,
        },
        {
          'label': 'D',
          'packageName': 'c.d',
          'versionName': '1.0',
          'versionCode': 100,
        },
        {
          'label': 'GitApps',
          'packageName': AppState.selfPackage,
          'versionName': AppState.selfVersion,
          'versionCode': AppState.selfVersionCode,
        },
      ]);
      final state = resumeState(dir);
      for (final (pkg, full) in [('a.b', 'a/b'), ('c.d', 'c/d')]) {
        state.matches[pkg] = MatchRecord(
          packageName: pkg,
          status: 'confirmed',
          fullName: full,
          confidence: 1,
        );
      }
      // 联网检查已判 upToDate 的否决资产（带残留复核标记）：
      // 只按 tag 重算会翻回 newer 复活角标。
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v2.0',
        verdict: VersionVerdict.upToDate,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 1000,
        assetDigest: 'sha256:aa',
        assetUpdatedAt: '2026-12-24T00:00:00Z',
        assetRecheckNeeded: true,
        assetRecheckInstalledVersion: '1.0',
        assetRecheckInstalledVersionCode: 100,
      );
      // 对照组：无否决的同形态条目回前台照常翻 newer。
      state.updateCache['c.d'] = const UpdateInfo(
        packageName: 'c.d',
        fullName: 'c/d',
        latestTag: 'v2.0',
        verdict: VersionVerdict.upToDate,
        assetName: 'd.apk',
        assetUrl: 'https://example.com/d.apk',
        assetSize: 1000,
      );
      // 自身同 tag 热修复：已知资产 vc 高于已装、复核
      // 标记为假（vc 已知无需复核），角标/红点须一致亮。
      state.updateCache[AppState.selfPackage] = UpdateInfo(
        packageName: AppState.selfPackage,
        fullName: 'lhjyxy/GitApps',
        latestTag: 'v${AppState.selfVersion}',
        verdict: VersionVerdict.newer,
        assetName: 'gitapps.apk',
        assetUrl: 'https://example.com/gitapps.apk',
        assetSize: 1000,
        assetVersionCode: AppState.selfVersionCode + 1,
      );
      state.selfUpdateTag = 'v${AppState.selfVersion}';
      expect(state.hasSelfUpdate, isTrue);

      await state.refreshOnResume();

      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
      expect(state.updateCache['a.b']?.assetRecheckNeeded, isFalse);
      expect(state.updateCache['c.d']?.verdict, VersionVerdict.newer);
      expect(
        state.updateCache[AppState.selfPackage]?.verdict,
        VersionVerdict.newer,
      );
      expect(state.hasSelfUpdate, isTrue);
      expect(state.selfUpdateTag, 'v${AppState.selfVersion}');
      // 角标只数对照组 + 自身，否决资产不计数。
      expect(state.apkUpdateBadgeCount, 2);
    });

    test('自身 tag 真新但资产被否决：红点与角标一致不亮，回前台清 tag', () async {
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      mockInstalled([
        {
          'label': 'GitApps',
          'packageName': AppState.selfPackage,
          'versionName': AppState.selfVersion,
          'versionCode': AppState.selfVersionCode,
        },
      ]);
      final state = resumeState(dir);
      state.updateCache[AppState.selfPackage] = const UpdateInfo(
        packageName: AppState.selfPackage,
        fullName: 'lhjyxy/GitApps',
        latestTag: 'v99.0.0',
        verdict: VersionVerdict.newer,
        assetName: 'gitapps.apk',
        assetUrl: 'https://example.com/gitapps.apk',
        assetSize: 1000,
        assetDigest: 'sha256:aa',
        assetUpdatedAt: '2026-12-24T00:00:00Z',
      );
      state.backgroundUpdateRecords = {
        AppState.selfPackage: {
          'veto': {
            'fullName': 'lhjyxy/GitApps',
            'tag': 'v99.0.0',
            'assetName': 'gitapps.apk',
            'url': 'https://example.com/gitapps.apk',
            'size': 1000,
            'digest': 'sha256:aa',
            'updatedAt': '2026-12-24T00:00:00Z',
            'assetVersionCode': 0,
            'installedVersionCode': AppState.selfVersionCode,
            'reason': '包名不一致（期望 a，实际 b）',
          },
        },
      };
      state.selfUpdateTag = 'v99.0.0';
      // 通道判定本会判新版，否决须压过它。
      expect(state.hasSelfUpdate, isFalse);

      await state.refreshOnResume();

      // 条目翻 upToDate 或被失效修剪删除都可，唯独不能
      // 仍是 newer 让角标复活。
      expect(
        state.updateCache[AppState.selfPackage]?.verdict,
        isNot(VersionVerdict.newer),
      );
      expect(state.hasSelfUpdate, isFalse);
      expect(state.selfUpdateTag, isNull);
      expect(state.apkUpdateBadgeCount, 0);
    });

    test('自身同 tag 已知 vc 高于已装判 newer，vc 不高于/被否决不判', () {
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      state.selfUpdateTag = 'v${AppState.selfVersion}';
      UpdateInfo selfInfo(int assetVc) => UpdateInfo(
        packageName: AppState.selfPackage,
        fullName: 'lhjyxy/GitApps',
        latestTag: 'v${AppState.selfVersion}',
        // 即使缓存 verdict 曾被翻回 upToDate，已知 vc
        // 高于已装的同 tag 热修复仍须判 newer。
        verdict: VersionVerdict.upToDate,
        assetName: 'gitapps.apk',
        assetUrl: 'https://example.com/gitapps.apk',
        assetSize: 1000,
        assetDigest: 'sha256:aa',
        assetUpdatedAt: '2026-12-24T00:00:00Z',
        assetVersionCode: assetVc,
      );
      state.updateCache[AppState.selfPackage] = selfInfo(
        AppState.selfVersionCode + 1,
      );
      expect(state.hasSelfUpdate, isTrue);
      state.updateCache[AppState.selfPackage] = selfInfo(
        AppState.selfVersionCode,
      );
      expect(state.hasSelfUpdate, isFalse);
      state.updateCache[AppState.selfPackage] = selfInfo(
        AppState.selfVersionCode + 1,
      );
      state.backgroundUpdateRecords = {
        AppState.selfPackage: {
          'veto': {
            'fullName': 'lhjyxy/GitApps',
            'tag': 'v${AppState.selfVersion}',
            'assetName': 'gitapps.apk',
            'url': 'https://example.com/gitapps.apk',
            'size': 1000,
            'digest': 'sha256:aa',
            'updatedAt': '2026-12-24T00:00:00Z',
            'assetVersionCode': AppState.selfVersionCode + 1,
            'installedVersionCode': AppState.selfVersionCode,
            'reason': '包名不一致（期望 a，实际 b）',
          },
        },
      };
      expect(state.hasSelfUpdate, isFalse);
    });
  });

  group('zip 不计提示/一键更新下载后复查记 veto', () {
    test('zip-only 更新不计角标/红点计数，与 APK 更新混合只数 APK', () {
      const zipOnly = UpdateInfo(
        packageName: 'org.lsposed.manager',
        fullName: 'LSPosed/LSPosed',
        latestTag: 'v2.2.3',
        verdict: VersionVerdict.newer,
        altAssetName: 'LSPosed-v2.2.3-release.zip',
        altAssetUrl: 'https://example.com/LSPosed-v2.2.3-release.zip',
        altAssetSize: 123,
      );
      const apk = UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v2',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
      );
      final linked = {'org.lsposed.manager': 'LSPosed/LSPosed', 'a.b': 'a/b'};
      expect(
        countApkUpdateBadges(
          const [zipOnly],
          installedLoaded: true,
          installedPackages: {'org.lsposed.manager'},
          linkedFullNameFor: (pkg) => linked[pkg],
        ),
        0,
      );
      expect(
        countApkUpdateBadges(
          const [zipOnly, apk],
          installedLoaded: true,
          installedPackages: {'org.lsposed.manager', 'a.b'},
          linkedFullNameFor: (pkg) => linked[pkg],
        ),
        1,
      );
      // 已装列表未读到时按缓存数也不把 zip 数进去。
      expect(
        countApkUpdateBadges(
          const [zipOnly, apk],
          installedLoaded: false,
          installedPackages: const {},
          linkedFullNameFor: (_) => null,
        ),
        1,
      );
      final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
      state.installedApps = const [
        InstalledApp(
          label: 'LSPosed',
          packageName: 'org.lsposed.manager',
          versionName: '2.2.2',
          versionCode: 10,
        ),
      ];
      state.installedLoaded = true;
      state.matches['org.lsposed.manager'] = const MatchRecord(
        packageName: 'org.lsposed.manager',
        status: 'confirmed',
        fullName: 'LSPosed/LSPosed',
        confidence: 1,
      );
      state.updateCache['org.lsposed.manager'] = zipOnly;
      expect(state.apkUpdateBadgeCount, 0);
    });

    test('一键更新下载后复查 versionCode 旧于已装：停装、记 veto、'
        '同资产不再提示，新资产不误杀', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = Directory.systemTemp.createTempSync('gitapps-test-');
      addTearDown(() => dir.deleteSync(recursive: true));
      // 已下载复用模拟下载完成：PK 头 + 记录绑定同仓/tag，
      // 记录里无已知 versionCode，须下载后解析复查。
      File('${dir.path}/b.apk').writeAsBytesSync([0x50, 0x4B, 3, 4]);
      const digest =
          'sha256:8dcc7e601606217f3b754766511182a916b17e9a26a94c9d887104eba92e9bb2';
      const asset = ReleaseAsset(
        name: 'b.apk',
        size: 4,
        url: 'https://example.com/b.apk',
        digest: digest,
        updatedAt: '2026-12-24T00:00:00Z',
      );
      final calls = <String>[];
      const channel = MethodChannel('com.lhjyxy99.gitapps/platform');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return switch (call.method) {
          'apkPackageInfo' => {
            'packageName': 'a.b',
            'versionName': '3.0',
            'versionCode': 90,
          },
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final state = AppState(supportDir: dir.path, downloadDir: dir.path);
      state.installedApps = const [
        InstalledApp(
          label: 'B',
          packageName: 'a.b',
          versionName: '2.0',
          versionCode: 100,
        ),
      ];
      state.installedLoaded = true;
      state.matches['a.b'] = const MatchRecord(
        packageName: 'a.b',
        status: 'confirmed',
        fullName: 'a/b',
        confidence: 1,
      );
      state.updateCache['a.b'] = const UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v3.0',
        verdict: VersionVerdict.newer,
        assetName: 'b.apk',
        assetUrl: 'https://example.com/b.apk',
        assetSize: 4,
        assetDigest: digest,
        assetUpdatedAt: '2026-12-24T00:00:00Z',
        assetRecheckNeeded: true,
        assetRecheckInstalledVersion: '2.0',
        assetRecheckInstalledVersionCode: 100,
      );
      state.downloadedPackages['b.apk'] = {
        'repo': 'a/b',
        'tag': 'v3.0',
        'size': 4,
        'digest': digest,
        'assetName': 'b.apk',
        'url': 'https://example.com/b.apk',
        'assetUpdatedAt': '2026-12-24T00:00:00Z',
        'packageName': '',
        'apkVersionCode': 0,
        'time': 1,
      };
      // 既有后台记录（他包 awaiting）记 veto 时不得被冲掉。
      File('${dir.path}/background_update_vetoes.json').writeAsStringSync(
        jsonEncode({
          'c.d': {
            'awaiting': {'fullName': 'c/d', 'tag': 'v1.0'},
          },
        }),
      );
      expect(state.apkUpdateBadgeCount, 1);

      await state.downloadAsset(
        asset,
        repoFullName: 'a/b',
        tag: 'v3.0',
        packageName: 'a.b',
        forUpdate: true,
      );

      // 停装明示、不拉起安装、提示清掉。
      expect(state.installNotice, contains('低于已装'));
      // Windows 无振动：停装只默认导出 Downloads/GitApps。
      expect(calls, ['apkPackageInfo', 'exportDownloadedFile']);
      expect(state.updateCache['a.b']?.verdict, VersionVerdict.upToDate);
      expect(state.updateCache['a.b']?.assetVersionCode, 90);
      expect(state.apkUpdateBadgeCount, 0);
      // 记 veto：内存与落盘一致，他包记录保留。
      expect(
        state.backgroundVetoFor(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v3.0',
          asset: asset,
          installedVersionCode: 100,
        ),
        isNotNull,
      );
      final saved = jsonDecode(
        File('${dir.path}/background_update_vetoes.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final veto = (saved['a.b'] as Map)['veto'] as Map;
      expect(veto['assetVersionCode'], 90);
      expect(veto['installedVersionCode'], 100);
      expect(veto['digest'], digest);
      expect((saved['c.d'] as Map).containsKey('awaiting'), isTrue);
      // 新资产（digest 变）不命中 veto，可重试。
      expect(
        state.backgroundVetoFor(
          packageName: 'a.b',
          fullName: 'a/b',
          tag: 'v3.0',
          asset: const ReleaseAsset(
            name: 'b.apk',
            size: 5,
            url: 'https://example.com/b.apk',
            digest: 'sha256:bb',
            updatedAt: '2026-12-25T00:00:00Z',
          ),
          installedVersionCode: 100,
        ),
        isNull,
      );
      // 同资产再次一键更新：下载前即被 veto 停下，
      // 不再解析/安装、不复活提示。
      calls.clear();
      await state.downloadAsset(
        asset,
        repoFullName: 'a/b',
        tag: 'v3.0',
        packageName: 'a.b',
        forUpdate: true,
      );
      expect(state.installNotice, contains('否决'));
      expect(calls, isEmpty);
      expect(state.apkUpdateBadgeCount, 0);
    });
  });
}
