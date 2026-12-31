// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// v1.8.0.0 推荐 v2.2 适配层/埋点接线/画像落盘/振动/备份合并测试。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/haptics.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/recommendation_adapter.dart';
import 'package:gitapps/engine/recommendation_v2.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';

Repo repo(String name, List<String> topics) => Repo(
  name: name,
  fullName: 'o/$name',
  ownerLogin: 'o',
  topics: topics,
  stars: 5000,
  description: 'A useful app with Chinese support 中文',
  language: 'Kotlin',
  hasAndroidInstaller: true,
);

void main() {
  test('资产名解析架构与大小', () {
    expect(
      architecturesFromAssetNames([
        'app-arm64-v8a-release.apk',
        'app-x86_64.apk',
        'notes.txt',
      ]),
      {'arm64-v8a', 'x86_64'},
    );
    expect(architecturesFromAssetNames(['app.apk']), isEmpty);
    final size = apkSizeFromAssets(const [
      ReleaseAsset(name: 'a-arm64.apk', size: 100, url: ''),
      ReleaseAsset(name: 'a-universal.apk', size: 300, url: ''),
    ]);
    // 首选包大小：系统架构包优先（arm64），非 universal。
    expect(size, 100);
  });

  test('Repo->RecoItem 字段与未知不冒充', () {
    final item = recoItemOf(
      repo('player', ['music-player', 'root']),
      packageName: 'com.x.player',
      sizeBytes: 123,
      architectures: {'arm64-v8a'},
    );
    expect(item.packageName, 'com.x.player');
    expect(item.sizeBytes, 123);
    expect(item.hasChinese, isTrue);
    expect(item.requiresRoot, isTrue);
    expect(item.hasAds, isNull);
    expect(item.minSdk, isNull);
  });

  test('有效曝光与预翻译预算慢网降档', () {
    expect(isEffectiveImpression(visibleRatio: 0.5, dwellMs: 800), isTrue);
    expect(isEffectiveImpression(visibleRatio: 0.49, dwellMs: 2000), isFalse);
    expect(isEffectiveImpression(visibleRatio: 1, dwellMs: 799), isFalse);
    expect(pretranslateLimitForTier(2), 96);
    expect(pretranslateLimitForTier(2, slowNetwork: true), 24);
    expect(pretranslateLimitForTier(0), 0);
  });

  test('README 截图提取过滤徽章并解析相对路径', () {
    final urls = readmeScreenshotUrls(
      '![badge](https://img.shields.io/badge/x.svg)\n'
      '![shot](docs/screenshot1.png)\n'
      '<img src="https://example.com/preview.jpg">',
      repo('player', []),
    );
    expect(urls.length, 2);
    expect(urls.first, contains('screenshot1.png'));
    expect(
      urls.first,
      startsWith('https://raw.githubusercontent.com/o/player/HEAD/'),
    );
  });

  test('画像落盘往返与设置新键默认值', () {
    final s = AppSettings();
    expect(s.recommendV2Enabled, isTrue);
    expect(s.recoActionSide, 'right');
    final profile = RecoProfile();
    profile.applyEvent(
      RecoEvent(
        RecoEventType.installSuccess,
        recoItemOf(repo('player', ['music-player'])),
        at: DateTime(2026, 12, 27),
      ),
    );
    s.recommendProfileV2 = {...profile.toMap(), 'pausedLearning': true};
    final back = AppSettings.fromJson(s.toJson());
    expect(back.recommendProfileV2['pausedLearning'], isTrue);
    final restored = RecoProfile()..loadMap(back.recommendProfileV2);
    expect(restored.isEmpty, isFalse);
  });

  test('Windows 无振动恒不生效', () {
    expect(
      hapticsEffective(
        enabled: true,
        explicit: false,
        hasVibrator: true,
        hasAmplitudeControl: false,
      ),
      isFalse,
    );
    expect(
      hapticsEffective(
        enabled: true,
        explicit: true,
        hasVibrator: true,
        hasAmplitudeControl: false,
      ),
      isFalse,
    );
    expect(
      hapticsEffective(
        enabled: true,
        explicit: false,
        hasVibrator: true,
        hasAmplitudeControl: true,
      ),
      isFalse,
    );
    expect(
      hapticsEffective(
        enabled: true,
        explicit: true,
        hasVibrator: false,
        hasAmplitudeControl: true,
      ),
      isFalse,
    );
  });

  test('备份全数据预览/合并/回退且不含凭据', () async {
    final dir = await Directory.systemTemp.createTemp('backup_v2_test');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(supportDir: dir.path, downloadDir: dir.path);
    state.settings.hapticIntensity = 3;
    state.settings.recoActionSide = 'left';
    state.settings.recommendProfileV2 = {'pausedLearning': true};
    state.favorites['a/b'] = repo('b', ['music']);
    final text = state.exportBackup();
    expect(text.toLowerCase(), isNot(contains('token')));
    expect(text.toLowerCase(), isNot(contains('password')));
    final preview = state.backupPreview(text);
    expect(preview.favorites, 1);

    final restored = AppState(supportDir: dir.path, downloadDir: dir.path);
    restored.favorites['c/d'] = repo('d', ['video']);
    restored.importBackup(text, merge: true);
    expect(restored.favorites.keys, containsAll(['o/b', 'c/d']));
    expect(restored.settings.hapticIntensity, 3);
    expect(restored.settings.recoActionSide, 'left');
    expect(restored.hasBackupRollback, isTrue);
    restored.restoreBackupRollback();
    expect(restored.favorites.keys, contains('o/d'));
    expect(restored.favorites.keys, isNot(contains('o/b')));
  });

  test('v2.2 适配真实字段与未知不罚', () {
    final archived = recoItemOf(
      const Repo(
        name: 'old',
        fullName: 'o/old',
        ownerLogin: 'o',
        topics: ['calculator', 'ads', 'requires-account'],
        openIssues: 80,
        archived: true,
      ),
      sizeBytes: 50 * 1024 * 1024,
    );
    expect(archived.archived, isTrue);
    expect(archived.openIssues, 80);
    expect(archived.updateSizeBytes, 50 * 1024 * 1024);
    expect(archived.trustSignals?.hasAdSdk, isTrue);
    expect(archived.trustSignals?.requiresAccount, isTrue);
    // 拿不到的成本字段留 null 未知。
    expect(archived.permissionCount, isNull);
    expect(archived.updateCadenceDays, isNull);
    expect(archived.backgroundResident, isNull);
    expect(archived.complexity, isNull);
    final unknown = recoItemOf(repo('plain', ['notes']));
    expect(unknown.archived, isNull);
    expect(unknown.trustSignals, isNull);
    expect(assessTrust(unknown.trustSignals).factor, 1);
  });

  test('v2.2 搜索类别词识别只认类别', () {
    expect(searchCategoriesForQuery('音乐'), contains('local-music-player'));
    expect(searchCategoriesForQuery('浏览器'), contains('web-browser'));
    expect(searchCategoriesForQuery('video-player'), contains('video-player'));
    expect(searchCategoriesForQuery('music player'), isNotEmpty);
    // 普通软件名不误记类别意图。
    expect(searchCategoriesForQuery('xyzzyunknownapp'), isEmpty);
    expect(searchCategoriesForQuery(''), isEmpty);
  });

  test('v2.2 埋点接线：账本去重/隐藏撤销/搜索会话/留存/旧数据兼容', () async {
    final dir = await Directory.systemTemp.createTemp('reco_v22_test');
    addTearDown(() => dir.delete(recursive: true));
    final state = AppState(supportDir: dir.path, downloadDir: dir.path);
    // 旧画像无 eventLedger 键：恢复不丢、账本空起步。
    final oldProfile = RecoProfile();
    oldProfile.applyEvent(
      RecoEvent(
        RecoEventType.star,
        recoItemOf(repo('player', ['music-player'])),
        at: DateTime(2026, 12, 20),
      ),
    );
    state.settings.recommendProfileV2 = oldProfile.toMap();
    expect(state.recoProfile.isEmpty, isFalse);
    expect(state.recoLedger.droppedDuplicates, 0);

    final item = repo('player', ['music-player']);
    // 深浏览同日去重。
    state.recoDeepBrowse(item);
    final versionAfterDeep = state.recoProfile.weakEventCount;
    state.recoDeepBrowse(item);
    expect(state.recoProfile.weakEventCount, versionAfterDeep);
    expect(state.recoLedger.droppedDuplicates, greaterThan(0));

    // 搜索意图填会话类别，清词 clear。
    state.recoSearchIntent('音乐播放器');
    expect(state.recoProfile.sessionSearchCategories, isNotEmpty);
    state.recoClearSessionSearch();
    expect(state.recoProfile.sessionSearchCategories, isEmpty);
    // 普通软件名不填。
    state.recoSearchIntent('xyzzyunknownapp');
    expect(state.recoProfile.sessionSearchCategories, isEmpty);

    // 隐藏作者/话题 + 撤销。
    expect(state.recoHideAuthor(item), isTrue);
    expect(state.recoProfile.hiddenAuthors, contains('o'));
    expect(state.recoHideAuthor(item), isFalse);
    state.recoUnhideAuthor('o');
    expect(state.recoProfile.hiddenAuthors, isNot(contains('o')));
    expect(state.recoHideTopic(item), isTrue);
    expect(state.recoProfile.hiddenTopics, isNotEmpty);
    final hiddenTopic = state.recoProfile.hiddenTopics.first;
    state.recoUnhideTopic(hiddenTopic);
    expect(state.recoProfile.hiddenTopics, isNot(contains(hiddenTopic)));

    // 留存 7 天：装满 8 天记一次，重复检查账本去重。
    state.installedApps = const [
      InstalledApp(label: 'Player', packageName: 'com.x.player'),
    ];
    state.installRecords['com.x.player'] = InstallRecord(
      packageName: 'com.x.player',
      fullName: 'o/player',
      time: DateTime.now()
          .subtract(const Duration(days: 8))
          .millisecondsSinceEpoch,
    );
    final strongBefore = state.recoProfile.strongEventCount;
    state.recoCheckRetained7Days();
    expect(state.recoProfile.strongEventCount, strongBefore + 1);
    state.recoCheckRetained7Days();
    expect(state.recoProfile.strongEventCount, strongBefore + 1);

    // 账本随画像落盘，新状态恢复后仍去重。
    final persisted = state.settings.recommendProfileV2;
    expect(persisted['eventLedger'], isA<Map>());
    final restored = AppState(supportDir: dir.path, downloadDir: dir.path);
    restored.settings.recommendProfileV2 = persisted;
    final strongRestored = restored.recoProfile.strongEventCount;
    restored.installedApps = state.installedApps;
    restored.installRecords.addAll(state.installRecords);
    restored.recoCheckRetained7Days();
    expect(restored.recoProfile.strongEventCount, strongRestored);
  });
}
