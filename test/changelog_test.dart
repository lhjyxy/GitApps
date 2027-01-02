// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/ui/changelog.dart';

void main() {
  test('最新更新条目就是当前版本（升版忘了写更新内容直接红）', () {
    expect(changelogEntries.first.version, AppState.selfVersion);
    expect(changelogEntries.first.versionCode, AppState.selfVersionCode);
    for (final e in changelogEntries) {
      expect(e.items, isNotEmpty, reason: '${e.version} 更新内容为空');
    }
    final codes = [for (final e in changelogEntries) e.versionCode];
    expect(
      codes,
      [...codes]..sort((a, b) => b.compareTo(a)),
      reason: '条目须最新在前且 versionCode 不重复递减',
    );
    // 测试版 versionCode 固定 101，多个 beta 同码，允许相邻重复
  });

  test('对比上次版本：只列其后到当前版的更新', () {
    final cur = AppState.selfVersionCode;
    final got = changelogFor(
      lastSeenVersionCode: cur - 1,
      currentVersionCode: cur,
    );
    // 正式版更新页不出现过渡版本流水：只列 v1.6.4.0 汇总条。
    expect(got.map((e) => e.versionCode), [cur]);
    expect(got.every((e) => !e.version.contains('beta')), isTrue);
  });

  test('跳过多个版本：中间各版逐版列出不漏', () {
    final cur = AppState.selfVersionCode;
    final got = changelogFor(
      lastSeenVersionCode: cur - 7,
      currentVersionCode: cur,
    );
    // 跳过中间正式版时各正式版都列，过渡条目不出现。
    // Windows 条目 versionCode 不连续（0.5.0/116 起与安卓
    // 历史条目衔接）：只断言降序、都在区间内、不漏最新。
    final codes = got.map((e) => e.versionCode).toList();
    expect(codes.first, cur);
    expect(codes, [...codes]..sort((a, b) => b.compareTo(a)));
    expect(codes.every((c) => c > cur - 7 && c <= cur), isTrue);
    expect(got.every((e) => !e.version.contains('beta')), isTrue);
  });

  test('更新版对比之前的正式版：分组汇总只讲最终状态，不提过渡版本', () {
    expect(formalComparisonSummary, isNotEmpty);
    for (final group in formalComparisonSummary) {
      expect(group.$2, isNotEmpty, reason: '分组 ${group.$1.$1} 为空');
      for (final item in group.$2) {
        expect(item.$1, isNotEmpty);
        expect(item.$2, isNotEmpty);
        // 中间过渡版本不介绍：汇总里不许出现 beta 版本号/中间版本字样。
        expect(item.$1.toLowerCase(), isNot(contains('beta')));
        expect(item.$2.toLowerCase(), isNot(contains('beta')));
        expect(item.$1, isNot(contains('中间版本')));
      }
    }
    expect(lastFormalVersion, '0.4.0');
    expect(lastFormalVersionCode, 115);
    expect(changelogEntries.first.items.first.$1, contains('v0.4.0'));
    expect(formalComparisonSummary.first.$1.$1, contains('v0.4.0'));
    final all = [for (final g in formalComparisonSummary) ...g.$2];
    expect(all.any((i) => i.$1.contains('应用库')), isTrue);
    expect(all.any((i) => i.$1.contains('保持登录')), isTrue);
    expect(all.any((i) => i.$1.contains('下载排队')), isTrue);
    expect(all.every((i) => i.$2.isNotEmpty), isTrue);
  });

  test('全新安装/重新打开/降级：只列当前版本不倒历史不空白', () {
    final cur = AppState.selfVersionCode;
    for (final last in [0, cur, cur + 5]) {
      final got = changelogFor(
        lastSeenVersionCode: last,
        currentVersionCode: cur,
      );
      expect(got.map((e) => e.versionCode), [cur], reason: 'last=$last');
    }
  });
}
