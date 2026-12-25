import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/api.dart';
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
        asset('app-armeabi-v7a.ipa'),
        asset('app-arm64-v8a.ipa'),
        asset('app-x86_64.ipa'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.ipa');
    });

    test('arm64 写法变体都认', () {
      for (final name in [
        'app-arm64.ipa',
        'app-aarch64.ipa',
        'app-arm64_v8a-release.ipa',
      ]) {
        final result = pickAsset([asset(name)], TargetArch.arm64);
        expect(result.asset?.name, name, reason: name);
      }
    });

    test('无 arm64 时退通用包', () {
      final result = pickAsset([
        asset('app-armeabi-v7a.ipa'),
        asset('app-universal.ipa'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-universal.ipa');
    });

    test('无标记包当通用候选', () {
      final result = pickAsset([asset('app-release.ipa')], TargetArch.arm64);
      expect(result.asset?.name, 'app-release.ipa');
    });

    test('只有其他架构不乱下', () {
      final result = pickAsset([
        asset('app-armeabi-v7a.ipa'),
        asset('app-x86_64.ipa'),
      ], TargetArch.arm64);
      expect(result.found, isFalse);
      expect(result.reason, contains('手动选择'));
    });

    test('源码包与校验文件排除', () {
      final result = pickAsset([
        asset('source-code.zip'),
        asset('app-arm64-v8a.ipa.sha256'),
        asset('app.aab'),
        asset('app-arm64-v8a.ipa'),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.ipa');
      expect(result.candidates, 1);
    });

    test('同架构优先正式包而非 debug/beta', () {
      final result = pickAsset([
        asset('app-arm64-v8a-debug.ipa', 5000000),
        asset('app-arm64-v8a.ipa', 20000000),
      ], TargetArch.arm64);
      expect(result.asset?.name, 'app-arm64-v8a.ipa');
    });

    test('通用优先时先挑 universal', () {
      final result = pickAsset([
        asset('app-arm64-v8a.ipa'),
        asset('app-universal.ipa'),
      ], TargetArch.universal);
      expect(result.asset?.name, 'app-universal.ipa');
    });

    test('armeabi-v7a 目标挑 32 位包', () {
      final result = pickAsset([
        asset('app-arm64-v8a.ipa'),
        asset('app-armeabi-v7a.ipa'),
      ], TargetArch.arm32);
      expect(result.asset?.name, 'app-armeabi-v7a.ipa');
    });

    test('没有 IPA 资产时明确说明', () {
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
        [asset('app-arm64-v8a.ipa'), asset('app-universal.ipa')],
        TargetArch.arm64,
        order: const ['universal', 'arch', 'formal', 'size'],
      );
      expect(result.asset?.name, 'app-universal.ipa');
    });
    test('体积优先排第一时挑小包', () {
      final result = pickAsset(
        [
          asset('app-arm64-v8a.ipa', 50000000),
          asset('app-universal.ipa', 9000000),
        ],
        TargetArch.arm64,
        order: const ['size', 'arch', 'formal', 'universal'],
      );
      expect(result.asset?.name, 'app-universal.ipa');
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
      state.selfUpdateTag = 'v1.4.0-preview';
      expect(state.hasSelfUpdate, isFalse);
      // 通道口径：正式版用户不收预发布提示；预览版用户收预发布。
      state.selfUpdateTag = 'v1.5.0';
      expect(state.hasSelfUpdate, isFalse); // 旧版不亮
      state.selfUpdateTag = 'v99.0.0-preview';
      expect(state.hasSelfUpdate, AppState.selfIsPreview);
      state.selfUpdateTag = 'v1.5.1';
      expect(state.hasSelfUpdate, isFalse);
      state.selfUpdateTag = 'v1.5.2';
      expect(state.hasSelfUpdate, isTrue);
    });
  });

  group('zip 更新（无 IPA 资产）', () {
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

    test('无 IPA 新版不算可更新提示，只算 zip 单独栏', () {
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
      expect(zipOnly.hasIpaUpdate, isFalse);
      expect(zipOnly.canOneTapUpdate, isFalse);
      expect(zipOnly.hasNonIpaUpdate, isTrue);
      expect(zipOnly.canDownloadAlt, isTrue);
      // alt 资产随缓存持久化往返不丢。
      final restored = UpdateInfo.fromJson(zipOnly.toJson());
      expect(restored.altAssetName, zipOnly.altAssetName);
      expect(restored.hasNonIpaUpdate, isTrue);

      const ipa = UpdateInfo(
        packageName: 'a.b',
        fullName: 'a/b',
        latestTag: 'v2',
        verdict: VersionVerdict.newer,
        assetName: 'b.ipa',
        assetUrl: 'https://example.com/b.ipa',
      );
      expect(ipa.hasIpaUpdate, isTrue);
      expect(ipa.hasNonIpaUpdate, isFalse);
    });
  });

  group('User-Agent', () {
    test('UA 纯 ASCII（HTTP 头不允许中文）', () {
      expect(Api.userAgent.codeUnits.every((c) => c < 128), isTrue);
      expect(Api.userAgent, 'GitApps/${AppState.selfVersion} (iOS)');
    });
  });
}
