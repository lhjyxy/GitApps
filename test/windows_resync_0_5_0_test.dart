import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/github_auth.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/swipe_layout.dart';
import 'package:gitapps/ui/changelog.dart';
import 'package:gitapps/ui/motion.dart';

/// Windows resync 0.5.0 回归：settings schema 迁移不丢
/// Windows 键、旧存档四 bool 展开 15 板块、凭据刷新决策、
/// 动效配置同步、changelog 与版本号对齐。
void main() {
  test('旧存档迁移：sidebarExpanded 保留，新字段给默认值', () {
    final s = AppSettings.fromJson({
      'sidebarExpanded': false,
      'swipeShowStats': true,
      'swipeShowChart': true,
      'swipeShowDetail': false,
      'swipeShowTopics': true,
      'swipeChartMode': 'curve',
      'swipeBlockOrder': ['stats', 'chart', 'detail', 'topics'],
    });
    expect(s.sidebarExpanded, isFalse);
    expect(s.motionFlipCounter, isTrue);
    expect(s.motionLongPressConfirm, isFalse);
    expect(s.aiTranslateEnabled, isFalse);
    expect(s.parallelDownloads, 3);
    expect(s.searchThesaurus, isTrue);
    expect(s.searchMultilingual, isTrue);
    expect(s.searchFuzzy, isTrue);
    // chart 展开为 5 子块，detail 关保持关，新增块默认关
    expect(s.swipeShownBlocks, containsAll(swipeChartExpandedBlocks));
    expect(s.swipeShownBlocks.contains('detail'), isFalse);
    expect(s.swipeShownBlocks.contains('webstats'), isFalse);
    expect(s.swipeBlockOrder.length, allSwipeBlockIds.length);
    // 回写不丢 sidebar 与 shown set
    final back = AppSettings.fromJson(s.toJson());
    expect(back.sidebarExpanded, isFalse);
    expect(back.swipeShownBlocks, s.swipeShownBlocks);
  });

  test('未知键保留回写，安卓专属键不复活', () {
    final s = AppSettings.fromJson({
      'futureKey': 42,
      'doubleBackToHome': true,
      'tabBarAnimation': 'fade',
      'schemaVersion': 99,
    });
    final json = s.toJson();
    expect(json['futureKey'], 42);
    expect(json.containsKey('doubleBackToHome'), isFalse);
    expect(json.containsKey('tabBarAnimation'), isFalse);
    expect(json['schemaVersion'], 99);
  });

  test('parallelDownloads 钳制 1..5，search 开关可关', () {
    expect(
      AppSettings.fromJson({'parallelDownloads': 99}).parallelDownloads,
      5,
    );
    final s = AppSettings.fromJson({
      'searchFuzzy': false,
      'aiTranslateEnabled': true,
      'aiBaseUrl': 'https://example.invalid/v1',
      'aiModel': 'm',
    });
    expect(s.searchFuzzy, isFalse);
    expect(s.aiTranslateEnabled, isTrue);
    expect(s.aiModel, 'm');
  });

  test('凭据刷新决策：旧存档无 refresh 不刷（明示重登）', () {
    const old = GithubCredential(accessToken: 'a');
    expect(old.hasRefresh, isFalse);
    expect(shouldRefreshCredential(old, nowMs: 1 << 40), isFalse);
    expect(shouldRefreshCredential(old, nowMs: 1 << 40, force: true), isFalse);
    const fresh = GithubCredential(
      accessToken: 'a',
      refreshToken: 'r',
      expiresAtMs: 10000000,
    );
    expect(shouldRefreshCredential(fresh, nowMs: 0), isFalse);
    expect(shouldRefreshCredential(fresh, nowMs: 0, force: true), isTrue);
  });

  test('动效配置同步与叠卡阈值', () {
    final s = AppSettings(motionSwipeThreshold: true);
    syncMotionConfig(s);
    expect(swipeCommitThreshold(), 0.10);
    s.motionSwipeThreshold = false;
    syncMotionConfig(s);
    expect(swipeCommitThreshold(), 0.18);
    s.reduceMotion = true;
    s.motionSwipeThreshold = true;
    syncMotionConfig(s);
    expect(motionConfig.enabled, isFalse);
    expect(swipeCommitThreshold(), 0.18);
    syncMotionConfig(AppSettings());
  });

  test('15 板块规划全保留不折叠', () {
    final plan = planSwipeBlocks(
      allSwipeBlockIds,
      availableHeight: 800,
    );
    expect(plan.visible.length, 15);
    expect(plan.scale, lessThanOrEqualTo(1.0));
    expect(plan.scale, greaterThanOrEqualTo(0.30));
  });

  test('changelog 最新条目为 Windows 0.5.0/116', () {
    expect(changelogEntries.first.version, '0.5.0');
    expect(changelogEntries.first.versionCode, 116);
  });
}
