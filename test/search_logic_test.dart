// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/search_logic.dart';

Repo _repo(
  String full, {
  String desc = '',
  List<String> topics = const [],
  int stars = 0,
  String language = '',
  bool installer = false,
  int downloads = 0,
  String latestDate = '',
}) => Repo(
  name: full.split('/').last,
  fullName: full,
  ownerLogin: full.split('/').first,
  description: desc,
  topics: topics,
  stars: stars,
  language: language,
  hasAndroidInstaller: installer,
  downloadCount: downloads,
  latestDate: latestDate,
);

void main() {
  test('归一化大小写与分隔符容错', () {
    expect(normalizeQuery('Termux-App'), 'termux app');
    expect(normalizeQuery('  Foo__Bar.Baz '), 'foo bar baz');
    expect(compactQuery('termux app'), compactQuery('termux-app'));
  });

  test('模糊排序：名称命中优先于描述命中', () {
    final items = [
      _repo('a/other', desc: 'a termux like terminal'),
      _repo('termux/termux-app'),
      _repo('b/unrelated'),
    ];
    final ranked = fuzzyRank('Termux App', items);
    expect(ranked.first.fullName, 'termux/termux-app');
    expect(ranked.last.fullName, 'b/unrelated');
  });

  test('标签命中加分', () {
    final items = [
      _repo('a/plain'),
      _repo('b/tagged', topics: ['android-terminal']),
    ];
    final ranked = fuzzyRank('terminal', items);
    expect(ranked.first.fullName, 'b/tagged');
  });

  test('严格模式过滤弱相关', () {
    final items = [
      _repo('termux/termux-app'),
      _repo('a/other', desc: 'termux like'),
      _repo('b/termux-tools'),
    ];
    final out = applySearchView('termux', items, strict: true);
    expect(out.map((r) => r.fullName), [
      'termux/termux-app',
      'b/termux-tools',
    ]);
  });

  test('排序与筛选真实生效', () {
    final items = [
      _repo('a/one', stars: 5, language: 'Kotlin', installer: true),
      _repo('b/two', stars: 50, language: 'Dart'),
      _repo(
        'c/three',
        stars: 20,
        language: 'Kotlin',
        installer: true,
        downloads: 99,
      ),
    ];
    expect(
      applySearchView('x', items, sort: SearchSort.stars).first.fullName,
      'b/two',
    );
    expect(
      applySearchView(
        'x',
        items,
        language: 'kotlin',
        onlyAndroidInstaller: true,
        sort: SearchSort.downloads,
      ).map((r) => r.fullName),
      ['c/three', 'a/one'],
    );
  });
}
// 搜索优化追加（白名单/模糊/严格关模糊）见 search_optimize_test.dart
