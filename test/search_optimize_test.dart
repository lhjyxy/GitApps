// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/search_logic.dart';

Repo _r(String full, {int stars = 0}) => Repo(
  name: full.split('/').last,
  fullName: full,
  ownerLogin: full.split('/').first,
  stars: stars,
);

void main() {
  test('搜 TROOT 白名单置顶第一（跨排序）', () {
    final items = [
      _r('a/TROOT', stars: 9999),
      _r('lhjyxy/TROOT'),
      _r('b/root'),
    ];
    expect(fuzzyRank('TROOT', items).first.fullName, 'lhjyxy/TROOT');
    expect(
      applySearchView('troot', items, sort: SearchSort.stars).first.fullName,
      'lhjyxy/TROOT',
    );
    expect(
      applySearchView('TROOT', items, strict: true).first.fullName,
      'lhjyxy/TROOT',
    );
  });

  test('开发者名置顶旗下产品', () {
    final items = [_r('x/lhjyxy'), _r('lhjyxy/GitApps'), _r('lhjyxy/other')];
    final out = fuzzyRank('雪鉴憬潜', items);
    expect(out.first.fullName, 'lhjyxy/GitApps');
    expect(isWhitelistQuery('lhjyxy99'), isTrue);
    expect(isWhitelistQuery('AeroDM'), isTrue);
  });

  test('模糊：编辑距离与子序列', () {
    expect(editDistance('trooot', 'troot'), 1);
    final items = [_r('a/unrelated'), _r('b/termux')];
    expect(fuzzyRank('termx', items).first.fullName, 'b/termux');
    expect(fuzzyRank('tmx', items).first.fullName, 'b/termux');
  });

  test('严格模式关模糊：拼写偏差不保留', () {
    final items = [_r('b/termux'), _r('termux/termux-app')];
    final out = applySearchView('termx', items, strict: true);
    expect(out, isEmpty);
  });
  test('中文文件管理器扩展到 file manager', () {
    expect(queryExpansionTerms('文件管理器'), contains('file manager'));
    expect(queryExpansionTerms('资源管理器'), contains('file manager'));
    expect(queryExpansionTerms('音乐播放器'), contains('music player'));
  });

  test('中文搜英文仓库相关度排序与严格模式保留', () {
    final items = [
      _r('a/unrelated'),
      const Repo(
        name: 'AmazeFileManager',
        fullName: 'TeamAmaze/AmazeFileManager',
        ownerLogin: 'TeamAmaze',
        description: 'Material design file manager for Android',
        topics: ['file-manager', 'android'],
      ),
    ];
    expect(
      fuzzyRank('文件管理器', items).first.fullName,
      'TeamAmaze/AmazeFileManager',
    );
    final strict = applySearchView('文件管理器', items, strict: true);
    expect(strict.map((r) => r.fullName), ['TeamAmaze/AmazeFileManager']);
  });
}
