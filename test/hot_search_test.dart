// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// 热门搜索真数据聚合：只来自后端热门仓库 topics/名称，
// 空输入返回空（页面如实报错），绝不回退内置词表。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/search_logic.dart';

Repo _repo(
  String full, {
  List<String> topics = const [],
  int stars = 0,
  int downloads = 0,
}) => Repo(
  name: full.split('/').last,
  fullName: full,
  ownerLogin: full.split('/').first,
  topics: topics,
  stars: stars,
  downloadCount: downloads,
);

void main() {
  test('空榜单聚合为空，不冒充内置热门词', () {
    expect(
      aggregateHotSearchTerms(trending: const [], popular: const []),
      isEmpty,
    );
  });

  test('主题按两榜权重聚合，泛化主题被过滤', () {
    final terms = aggregateHotSearchTerms(
      trending: [
        _repo(
          'a/alpha',
          topics: ['android', 'file-manager', 'kotlin'],
          stars: 5000,
        ),
        _repo('b/beta', topics: ['file-manager', 'downloader'], stars: 200),
      ],
      popular: [
        _repo('c/gamma', topics: ['file-manager', 'browser'], stars: 90000),
        _repo('d/delta', topics: ['browser'], stars: 100),
      ],
    );
    final topics = terms.where((t) => t.kind == HotSearchKind.topic).toList();
    expect(topics.first.label, 'file-manager');
    expect(topics.first.repoCount, 3);
    expect(topics.map((t) => t.label), isNot(contains('android')));
    expect(topics.map((t) => t.label), isNot(contains('kotlin')));
  });

  test('同一仓库两榜都上只计一次主题支撑数', () {
    final repo = _repo('a/alpha', topics: ['terminal'], stars: 1000);
    final terms = aggregateHotSearchTerms(trending: [repo], popular: [repo]);
    final topic = terms.firstWhere((t) => t.label == 'terminal');
    expect(topic.repoCount, 1);
  });

  test('名称词补足名额且与主题同词不重复', () {
    final terms = aggregateHotSearchTerms(
      trending: [
        _repo('a/termux', topics: ['termux', 'terminal'], stars: 40000),
        _repo('b/reader-app', topics: ['ebook'], stars: 3000),
        _repo('c/music-player', topics: ['music'], stars: 2000),
        _repo('d/video-player', topics: ['video'], stars: 1000),
      ],
      popular: const [],
      limit: 6,
    );
    expect(terms.length, lessThanOrEqualTo(6));
    expect(
      terms.where((t) => t.label.toLowerCase() == 'termux').length,
      1,
      reason: '主题词与仓库名同词只保留一条',
    );
    expect(
      terms.any((t) => t.kind == HotSearchKind.repoName),
      isTrue,
      reason: '热门仓库名应占保留名额',
    );
  });

  test('无主题时只用真实仓库名，不编造词', () {
    final terms = aggregateHotSearchTerms(
      trending: [_repo('a/alpha-app', stars: 10)],
      popular: [_repo('b/beta-app', stars: 99999)],
    );
    expect(terms.map((t) => t.label), containsAll(['alpha-app', 'beta-app']));
    expect(terms.every((t) => t.kind == HotSearchKind.repoName), isTrue);
  });
}
