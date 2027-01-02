// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
// Windows rewrite 搜索纯逻辑测试：逐函数迁入的回归钉，
// 含 Windows 适配（安卓信号已换）专项断言。
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/search/concept_dictionary.dart';
import 'package:gitapps_windows/engine/search/fuzzy_scorer.dart';
import 'package:gitapps_windows/engine/search/github_query_builder.dart';
import 'package:gitapps_windows/engine/search/search_filters.dart';
import 'package:gitapps_windows/engine/search/search_logic.dart';
import 'package:gitapps_windows/engine/search/search_repo.dart';

SearchRepo repo(
  String fullName, {
  String description = '',
  List<String> topics = const [],
  String language = '',
  int stars = 0,
  bool isFork = false,
  bool archived = false,
  bool hasWindowsInstaller = false,
  bool installerUnknown = false,
  String latestDate = '',
  String updatedAt = '',
  int downloadCount = 0,
  DateTime? pushedAt,
}) {
  final parts = fullName.split('/');
  return SearchRepo(
    name: parts.last,
    fullName: fullName,
    owner: parts.first,
    description: description,
    topics: topics,
    language: language,
    stars: stars,
    isFork: isFork,
    archived: archived,
    hasWindowsInstaller: hasWindowsInstaller,
    installerUnknown: installerUnknown,
    latestDate: latestDate,
    updatedAt: updatedAt,
    downloadCount: downloadCount,
    pushedAt: pushedAt,
  );
}

void main() {
  group('FuzzyScorer/TypoSuggester', () {
    test('子序列命中与词首加分', () {
      const scorer = FuzzyScorer();
      final hit = scorer.subsequence('fm', 'file-manager');
      expect(hit.matched, isTrue);
      expect(hit.positions, [0, 5]);
      expect(scorer.subsequence('zz', 'file-manager').matched, isFalse);
      expect(scorer.subsequence('', 'x').matched, isTrue);
    });
    test('容错分档与有界编辑距离（换位计1）', () {
      expect(FuzzyScorer.maxTyposFor('abc'), 0);
      expect(FuzzyScorer.maxTyposFor('abcd'), 1);
      expect(FuzzyScorer.maxTyposFor('abcdefgh'), 2);
      expect(FuzzyScorer.boundedEditDistance('magpie', 'mapgie', 2), 1);
      expect(FuzzyScorer.boundedEditDistance('abc', 'xyz', 1), 2);
      expect(FuzzyScorer.typoCount('magpi', 'magpie'), 0); // 前缀
      expect(FuzzyScorer.typoCount('magpiee', 'magpie'), 1);
      expect(FuzzyScorer.typoCount('ab', 'ac'), isNull); // 短词零容错
    });
    test('纠错提示按距离/词频', () {
      final s = TypoSuggester()
        ..addTerms(['magpie', 'magpies'], frequency: 1)
        ..addTerm('github', frequency: 5);
      expect(s.suggest('magpiee').first, 'magpie');
      expect(s.suggest('magpie'), isEmpty); // 本身在词表
      expect(s.vocabularySize, 3);
    });
  });

  group('SearchFilters', () {
    test('matchesLocal 与远程同语义', () {
      final f = SearchFilters(
        language: 'Dart',
        topics: ['windows'],
        minStars: 10,
        fork: ForkFilter.exclude,
      );
      expect(
        f.matchesLocal(
          repo('a/b', language: 'dart', topics: ['Windows'], stars: 20),
        ),
        isTrue,
      );
      expect(
        f.matchesLocal(
          repo('a/b', language: 'dart', topics: ['windows'], stars: 5),
        ),
        isFalse,
      );
      expect(f.activeCount, 4);
      expect(SearchFilters.none.isEmpty, isTrue);
    });
    test('构造校验与 JSON 往返', () {
      expect(
        () => SearchFilters(minStars: 5, maxStars: 1),
        throwsArgumentError,
      );
      final f = SearchFilters(
        language: 'C#',
        topics: ['windows'],
        minStars: 3,
        sort: RemoteSearchSort.stars,
        inFields: {SearchField.name},
      );
      expect(SearchFilters.fromJson(f.toJson()), f);
      expect(f.copyWith(clearLanguage: true).language, isNull);
    });
  });

  group('GitHubQueryBuilder 与限流原语', () {
    test('qualifier 拼装与扩展 OR 分组', () {
      const b = GitHubQueryBuilder();
      final q = b.buildQuery(
        terms: ['file manager'],
        expansionTerms: ['explorer'],
        filters: SearchFilters(
          language: 'C#',
          topics: ['windows'],
          minStars: 100,
          fork: ForkFilter.exclude,
          archived: false,
        ),
      );
      expect(q, contains('("file manager" OR explorer)'));
      expect(q, contains('language:"C#"'));
      expect(q, contains('topic:windows'));
      expect(q, contains('stars:>=100'));
      expect(q, contains('fork:false'));
      expect(q, contains('archived:false'));
      expect(
        b.buildQuery(terms: [], exactRepo: 'lhjyxy/GitApps'),
        'repo:lhjyxy/GitApps',
      );
      expect(GitHubQueryBuilder.escapeTerm('a  b"c'), '"a b c"');
    });
    test('build 请求参数钳制', () {
      const b = GitHubQueryBuilder();
      final r = b.build(
        terms: ['x'],
        filters: SearchFilters(sort: RemoteSearchSort.stars, descending: false),
        perPage: 500,
        page: 0,
      );
      expect(r.sort, 'stars');
      expect(r.order, 'asc');
      expect(r.perPage, 100);
      expect(r.page, 1);
      expect(r.toUri().host, 'api.github.com');
      expect(r.cacheKey, contains('stars'));
    });
    test('令牌桶与响应头校准', () {
      final bucket = TokenBucket(
        capacity: 1,
        refillInterval: const Duration(hours: 1),
      );
      expect(bucket.tryAcquire(), isTrue);
      expect(bucket.tryAcquire(), isFalse);
      expect(bucket.waitTime, greaterThan(Duration.zero));
      bucket.syncFromHeaders(remaining: 0);
      expect(bucket.available, 0);
      final info = RateLimitInfo.fromHeaders({
        'x-ratelimit-limit': '30',
        'x-ratelimit-remaining': '0',
        'x-ratelimit-reset': '1893456000',
        'retry-after': '60',
      });
      expect(info.exhausted, isTrue);
      expect(info.retryAfter, const Duration(seconds: 60));
      expect(info.reset, isNotNull);
    });
    test('取消令牌/防抖/串行/缓存', () async {
      final token = SearchCancelToken();
      var fired = false;
      token.onCancel(() => fired = true);
      token.cancel();
      expect(fired, isTrue);
      expect(token.throwIfCancelled, throwsA(isA<SearchCancelledException>()));

      final debouncer = Debouncer(delay: const Duration(milliseconds: 10));
      var superseded = false;
      debouncer.run(() {}, onSuperseded: () => superseded = true);
      final gen = debouncer.run(() {});
      expect(superseded, isTrue);
      expect(debouncer.isCurrent(gen), isTrue);
      debouncer.dispose();

      final serial = SerialExecutor();
      final order = <int>[];
      await Future.wait([
        serial.enqueue(() async => order.add(1)),
        serial.enqueue(() async => order.add(2)),
      ]);
      expect(order, [1, 2]);
      expect(serial.isCurrent(serial.nextGeneration()), isTrue);

      final cache = SearchCache<String>(capacity: 2);
      cache.put('a', '1', etag: 'e1');
      cache.put('b', '2');
      expect(cache.get('a'), '1');
      cache.put('c', '3'); // 淘汰最久未用 b
      expect(cache.get('b'), isNull);
      expect(cache.etagOf('a'), 'e1');
      expect(cache.length, 2);
      cache.clear();
      expect(cache.length, 0);
    });
  });

  group('概念词典（Windows 适配）', () {
    test('母语命中概念与多语种扩展', () {
      final exp = conceptExpansion('文件管理器');
      expect(exp.keywords, contains('file manager'));
      expect(exp.topics, contains('file-manager'));
      expect(foldDiacritics('Café'), 'cafe');
      final multi = multilingualExpansion('音乐播放器');
      expect(multi, contains('music player'));
      expect(multi.length, lessThanOrEqualTo(14));
    });
    test('词典数据无安卓残留 topic/关键词', () {
      for (final c in searchConcepts) {
        for (final t in c.topics) {
          expect(t.contains('android'), isFalse, reason: t);
          expect(t.contains('fdroid'), isFalse, reason: t);
        }
        for (final k in c.keywords) {
          expect(k.contains('fdroid'), isFalse, reason: k);
        }
      }
      // 启动器/游戏/应用商店概念保留，topic 已去安卓限定。
      expect(conceptExpansion('启动器').topics, contains('launcher'));
      expect(conceptExpansion('游戏').topics, contains('game'));
      expect(conceptExpansion('应用商店').keywords, contains('app store'));
    });
  });

  group('search_logic 归一/白名单/星标分', () {
    test('normalize/compact', () {
      expect(normalizeQuery('File_Manager.Pro'), 'file manager pro');
      expect(compactQuery('termux-app'), 'termuxapp');
    });
    test('白名单只认旗下产品全名', () {
      expect(isWhitelistQuery('GitApps'), isTrue);
      expect(isDeveloperRepo(repo('lhjyxy/GitApps')), isTrue);
      expect(isDeveloperRepo(repo('evil/GitApps')), isFalse);
      expect(whitelistPinScore('gitapps', repo('lhjyxy/GitApps')), 100000);
      expect(whitelistPinScore('gitapps', repo('evil/GitApps')), 0);
    });
    test('popularityScore 有界对数', () {
      expect(popularityScore(0), 0);
      expect(popularityScore(100), 15); // 旧注释约14，实际公式15
      expect(popularityScore(50000), lessThanOrEqualTo(42));
      expect(editDistance('kitten', 'sitting'), 3);
    });
    test('queryExpansionTerms 走概念词典+注入', () {
      expect(queryExpansionTerms('文件管理器'), contains('file manager'));
      expect(
        queryExpansionTerms('zzz', extraTerms: ['injected']),
        contains('injected'),
      );
    });
  });

  group('fuzzyScore Windows 口径', () {
    test('精确名压倒、错一字母仍排前', () {
      final exact = repo('a/magpie', stars: 10);
      final other = repo('b/magpie-tools', stars: 99999);
      expect(
        fuzzyScore('magpie', exact),
        greaterThan(fuzzyScore('magpie', other)),
      );
      // 错一字母：无关高星仓不埋正确项目（同词元仓也会吃容错分，不在此比）。
      final unrelated = repo('c/unrelated', stars: 99999);
      expect(fuzzyRank('magpiee', [unrelated, exact]).first, exact);
    });
    test('windows 信号加分、其他平台降权、查该平台不降', () {
      final win = repo(
        'a/player',
        topics: ['windows'],
        hasWindowsInstaller: true,
      );
      final plain = repo('b/player');
      final android = repo('c/player', topics: ['android']);
      expect(
        fuzzyScore('player', win),
        greaterThan(fuzzyScore('player', plain)),
      );
      expect(
        fuzzyScore('player', android),
        lessThan(fuzzyScore('player', plain)),
      );
      // 查询本身找 android 时不降权：同名仓带 android topic 反超无 topic 仓。
      final toolAndroid = repo('c/tool', topics: ['android']);
      final toolPlain = repo('b/tool');
      expect(
        fuzzyScore('tool', toolAndroid),
        lessThan(fuzzyScore('tool', toolPlain)),
      );
      expect(
        fuzzyScore('android tool', toolAndroid),
        greaterThan(fuzzyScore('android tool', toolPlain)),
      );
      // 名称含 windows 不再被桌面降权（旧安卓口径会降）。
      final winNamed = repo('a/player-windows');
      final androidNamed = repo('c/player-android', topics: ['android']);
      expect(
        fuzzyScore('player', winNamed),
        greaterThan(fuzzyScore('player', androidNamed)),
      );
    });
    test('中文类别词靠扩展+星标浮高星本体', () {
      final big = repo(
        'a/music-player',
        stars: 50000,
        topics: ['music-player'],
      );
      final tiny = repo('b/music-tiny', stars: 3);
      expect(fuzzyRank('音乐', [tiny, big]).first, big);
    });
    test('strictMatch 与 descContains', () {
      expect(strictMatch('magpie', repo('a/magpie')), isTrue);
      expect(strictMatch('magpie', repo('a/unrelated')), isFalse);
      expect(
        descContains(repo('a/b', topics: ['file-manager']), 'file'),
        isTrue,
      );
    });
  });

  group('applySearchView', () {
    test('仅 Windows 包筛选不放行核实中', () {
      final confirmed = repo('a/x', hasWindowsInstaller: true);
      final unknown = repo('b/x', installerUnknown: true);
      final none = repo('c/x');
      final out = applySearchView('x', [
        confirmed,
        unknown,
        none,
      ], onlyWindowsInstaller: true);
      expect(out, [confirmed]);
    });
    test('语言/星标/最近更新/排序', () {
      final a = repo(
        'a/x',
        language: 'Dart',
        stars: 5,
        latestDate: '2027-01-01',
      );
      final b = repo(
        'b/x',
        language: 'Rust',
        stars: 50,
        latestDate: '2020-01-01',
      );
      expect(applySearchView('x', [a, b], language: 'dart', minStars: 1), [a]);
      expect(
        applySearchView(
          'x',
          [a, b],
          updatedWithinDays: 30,
          now: DateTime(2027, 1, 2),
        ),
        [a],
      );
      expect(applySearchView('x', [a, b], sort: SearchSort.stars).first, b);
      expect(applySearchView('x', [b, a], sort: SearchSort.updated).first, a);
      final dl = repo('c/x', downloadCount: 99);
      expect(
        applySearchView('x', [a, dl], sort: SearchSort.downloads).first,
        dl,
      );
    });
  });

  group('纠错', () {
    test('phoneticFold/邻键/召回路/提示', () {
      expect(phoneticFold('phone'), phoneticFold('fone'));
      expect(isKeyboardNeighbor('a', 's'), isTrue);
      expect(isKeyboardNeighbor('a', 'p'), isFalse);
      final routes = typoRecallQueries('magpiee');
      expect(routes, isNotEmpty);
      expect(routes.length, lessThanOrEqualTo(7));
      expect(typoRecallQueries('ab'), isEmpty);
      expect(typoSuggestion('githb'), 'github');
      expect(typoSuggestion('ab'), isNull);
    });
  });

  group('热门/场景/相关', () {
    test('热门聚合剔除平台泛化主题（含 windows/android）', () {
      final terms = aggregateHotSearchTerms(
        trending: [
          repo('a/player', topics: ['windows', 'music-player'], stars: 5000),
          repo('b/player2', topics: ['android', 'music-player'], stars: 3000),
        ],
        popular: const [],
        limit: 10,
      );
      final labels = terms.map((t) => t.label).toList();
      expect(labels, contains('music-player'));
      expect(labels, isNot(contains('windows')));
      expect(labels, isNot(contains('android')));
      expect(
        aggregateHotSearchTerms(trending: const [], popular: const []),
        isEmpty,
      );
    });
    test('场景查询与相关排序', () {
      expect(topicSceneQueries('Music Player'), [
        'topic:music-player',
        'music-player',
      ]);
      final seed = repo('a/player', topics: ['music-player'], language: 'C#');
      expect(relatedSceneQueries(seed), contains('topic:music-player'));
      final kin = repo(
        'b/player2',
        topics: ['music-player'],
        language: 'C#',
        hasWindowsInstaller: true,
        pushedAt: DateTime.now(),
      );
      final far = repo('c/unrelated', language: 'Go');
      expect(relatedScore(seed, seed), -100000);
      expect(relatedRank(seed, [seed, far, kin]).first, kin);
      expect(topicRank('music-player', [far, kin]).first, kin);
    });
  });

  group('配额/续载/融合', () {
    test('预算与路数', () {
      expect(searchBudgetPerMinute(loggedIn: true), 24);
      expect(searchBudgetPerMinute(loggedIn: false), 8);
      expect(searchRouteLimit(loggedIn: true, firstPage: true), 5);
      expect(searchRouteLimit(loggedIn: false, firstPage: false), 2);
      final picked = selectSearchRoutes([
        (q: 'a', weight: 1.0, sort: ''),
        (q: 'b', weight: 2.0, sort: ''),
      ], 1);
      expect(picked.single.q, 'b');
    });
    test('续载分页/变体/哨兵/判定', () {
      expect(searchContinuationPage(0), 1);
      expect(searchContinuationPage(100), 2);
      expect(searchContinuationPage(150), 3);
      expect(searchApiPageVariant(1), (apiPage: 1, sort: ''));
      expect(searchApiPageVariant(11).sort, 'stars');
      expect(
        searchContinuationTotal(
          offset: 0,
          returned: 10,
          reportedTotal: 5,
          hasMore: true,
        ),
        60,
      );
      expect(
        searchContinuationTotal(
          offset: 0,
          returned: 10,
          reportedTotal: 5,
          hasMore: false,
        ),
        10,
      );
      expect(searchPoolTooSmall(5), isTrue);
      expect(
        searchShouldAutoFill(
          visibleCount: 3,
          hasMore: true,
          loadingMore: false,
        ),
        isTrue,
      );
      expect(
        searchContinuationHasMore(
          backendMore: false,
          ghMore: false,
          supplementFailed: true,
          mergedCount: 10,
        ),
        isTrue,
      );
      expect(
        searchContinuationHasMore(
          backendMore: true,
          ghMore: false,
          supplementFailed: false,
          mergedCount: 0,
        ),
        isFalse,
      );
    });
    test('RRF 融合去重保已确认包、首屏池保确认条目', () {
      final confirmed = repo('a/player', hasWindowsInstaller: true, stars: 100);
      final unknownSame = repo('a/player', stars: 100);
      final other = repo('b/player', stars: 10);
      final fused = rrfFuse('player', [
        (items: [unknownSame, other], weight: 1.0),
        (items: [confirmed], weight: 1.0),
      ]);
      expect(fused.length, 2);
      expect(fused.first.hasWindowsInstaller, isTrue);

      final pool = [
        for (var i = 0; i < 5; i++) repo('o/r$i'),
        repo('o/confirmed', hasWindowsInstaller: true),
      ];
      final kept = ensureConfirmedInPool(pool, 5);
      expect(kept.length, 5);
      expect(kept.any((r) => r.hasWindowsInstaller), isTrue);
    });
    test('核实优先序认 Windows 信号不认安卓信号', () {
      final win = repo('a/app-windows', topics: ['windows'], language: 'C#');
      final and = repo(
        'b/app-android',
        topics: ['android'],
        language: 'Kotlin',
      );
      expect(
        installerVerifyPriority(win),
        greaterThan(installerVerifyPriority(and)),
      );
      expect(installerVerifyPriority(and), 0);
    });
    test('网页多路查询与结果解析', () {
      final qs = webSearchQueries(
        'player',
        expansionTerms: ['music player'],
        topics: ['music-player'],
      );
      expect(qs.map((e) => e.q), contains('player in:name'));
      expect(qs.any((e) => e.starsSort), isTrue);

      final parsed = parseGitHubWebSearchRepos(
        '{"hl_name":"a/player","hl_trunc_description":"A player","followers":42}',
      );
      expect(parsed.single.fullName, 'a/player');
      expect(parsed.single.stars, 42);
      expect(parsed.single.installerUnknown, isTrue);
      final anchors = parseGitHubWebSearchRepos(
        '<a href="/search/foo">x</a><a href="/b/tool">y</a>',
      );
      expect(anchors.map((r) => r.fullName), ['b/tool']);
    });
  });
}
