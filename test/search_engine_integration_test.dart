// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/search_logic.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/search/fuzzy_scorer.dart';
import 'package:gitapps/search/github_query_builder.dart';
import 'package:gitapps/search/search_filters.dart';
import 'package:gitapps/search/search_pipeline.dart';
import 'package:gitapps/search/translation_expander.dart';

Repo _r(String full) => Repo(
  name: full.split('/').last,
  fullName: full,
  ownerLogin: full.split('/').first,
);

void main() {
  test('子序列分级：连续命中高于跳字命中', () {
    const scorer = FuzzyScorer();
    final consecutive = scorer.subsequence('git', 'gitapps');
    final scattered = scorer.subsequence('git', 'g-i-t-apps');
    expect(consecutive.matched, isTrue);
    expect(scattered.matched, isTrue);
    expect(consecutive.score, greaterThan(scattered.score));
    final items = [_r('a/g-i-t-apps'), _r('b/gitapps')];
    expect(fuzzyRank('git', items).first.fullName, 'b/gitapps');
  });

  test('Damerau 换位计 1，纠错提示', () {
    expect(FuzzyScorer.boundedEditDistance('termxu', 'termux', 2), 1);
    expect(typoSuggestion('termxu'), 'termux');
    expect(typoSuggestion('termux'), isNull);
  });

  test('翻译扩展词典扩展（自动翻译默认开）', () {
    const off = TranslationExpander();
    expect(off.expandWithDictionary(['下载器']).expanded, isFalse);
    const on = TranslationExpander(
      config: TranslationSearchConfig(enabled: true),
    );
    final expanded = on.expandWithDictionary(['下载器']);
    expect(expanded.expansionTerms, contains('downloader'));
    expect(AppSettings().translationSearch, isTrue);
    final restored = AppSettings.fromJson(
      AppSettings(translationSearch: true).toJson(),
    );
    expect(restored.translationSearch, isTrue);
  });

  test('qualifier 拼装：OR 分组 + language/stars', () {
    final q = const GitHubQueryBuilder().buildQuery(
      terms: ['下载器'],
      expansionTerms: ['downloader', 'download manager'],
      filters: SearchFilters(language: 'Kotlin', minStars: 100),
    );
    expect(q, contains('(下载器 OR downloader OR "download manager")'));
    expect(q, contains('language:Kotlin'));
    expect(q, contains('stars:>=100'));
  });

  test('本地管线 BM25 命中 name 优先', () async {
    final pipeline = SearchPipeline();
    pipeline.localIndex.addAll([
      const SearchDocument(
        fullName: 'a/downloader',
        name: 'downloader',
        owner: 'a',
        description: 'tool',
      ),
      const SearchDocument(
        fullName: 'b/other',
        name: 'other',
        owner: 'b',
        description: 'a downloader inside',
      ),
    ]);
    final page = await pipeline.search('downloader');
    expect(page.hits.first.document.fullName, 'a/downloader');
  });
}
