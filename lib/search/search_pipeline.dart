/// GitApps 搜索管线：归一化/分词 → 翻译扩展（默认关）→ 过滤 →
/// 本地倒排+BM25+模糊 → 远程 GitHub → 合并 → bucket 排序 → 纠错提示。
///
/// 出处与借鉴边界（README §2/§3/§4.2）：
/// - 本地引擎形态借鉴 lucaong/minisearch（MIT）：内存倒排、字段 boost、
///   prefix/fuzzy；倒排与 BM25 概念出自 Apache Lucene（Apache-2.0）/
///   Tantivy（MIT），公式自写。
/// - bucket 排序规则链借鉴 Meilisearch（MIT）的 ranking rules 思想。
/// - 容错阈值借鉴 Typesense（GPL-3.0）分档思想，只借鉴数字、不复制代码。
/// - 子序列/纠错见 fuzzy_scorer.dart 头注。
/// - 上游 komi-store（Apache-2.0）：本管线在其仓库模型外侧适配接入，
///   不反向依赖 App 模型。
///
/// 纯 Dart、无第三方依赖；远程请求由 App 侧注入 [RemoteSearcher]，
/// 本文件负责防抖/串行/令牌桶/缓存的组装与结果合并排序。

library;

import 'dart:async';
import 'dart:math' as math;

import 'fuzzy_scorer.dart';
import 'github_query_builder.dart';
import 'search_filters.dart';
import 'translation_expander.dart';

/// 搜索文档：App 侧把现有 repo model 适配到此结构。
class SearchDocument implements FilterableRepo {
  @override
  final String name;
  @override
  final String fullName;
  @override
  final String owner;
  @override
  final String? description;
  @override
  final List<String> topics;
  @override
  final String? language;
  @override
  final String? licenseSpdxId;
  @override
  final int stars;
  @override
  final int forks;
  @override
  final DateTime? createdAt;
  @override
  final DateTime? pushedAt;
  @override
  final bool archived;
  @override
  final bool isFork;

  /// 是否来自本地（收藏/历史/缓存），合并去重与 UI 标记用。
  final bool isLocal;

  const SearchDocument({
    required this.name,
    required this.fullName,
    required this.owner,
    this.description,
    this.topics = const [],
    this.language,
    this.licenseSpdxId,
    this.stars = 0,
    this.forks = 0,
    this.createdAt,
    this.pushedAt,
    this.archived = false,
    this.isFork = false,
    this.isLocal = false,
  });

  /// 从 GitHub Search API 的 item JSON 构造（字段名按官方 API）。
  factory SearchDocument.fromGitHubJson(Map<String, Object?> json) {
    final owner = (json['owner'] as Map?)?.cast<String, Object?>();
    final license = (json['license'] as Map?)?.cast<String, Object?>();
    DateTime? parse(Object? v) => v is String ? DateTime.tryParse(v) : null;
    return SearchDocument(
      name: json['name'] as String? ?? '',
      fullName: json['full_name'] as String? ?? '',
      owner: owner?['login'] as String? ?? '',
      description: json['description'] as String?,
      topics: (json['topics'] as List?)?.cast<String>() ?? const [],
      language: json['language'] as String?,
      licenseSpdxId: license?['spdx_id'] as String?,
      stars: json['stargazers_count'] as int? ?? 0,
      forks: json['forks_count'] as int? ?? 0,
      createdAt: parse(json['created_at']),
      pushedAt: parse(json['pushed_at']),
      archived: json['archived'] as bool? ?? false,
      isFork: json['fork'] as bool? ?? false,
    );
  }

  SearchDocument asLocal() => SearchDocument(
    name: name,
    fullName: fullName,
    owner: owner,
    description: description,
    topics: topics,
    language: language,
    licenseSpdxId: licenseSpdxId,
    stars: stars,
    forks: forks,
    createdAt: createdAt,
    pushedAt: pushedAt,
    archived: archived,
    isFork: isFork,
    isLocal: true,
  );
}

/// 字段权重（MiniSearch/Orama 字段 boost 形态）：name 最高、description 最低。
/// 下标同时是 bucket 排序的 attributeRank（越小越优先）。
const List<(String, double)> _fieldBoosts = [
  ('name', 5),
  ('fullName', 4),
  ('topics', 3),
  ('owner', 2),
  ('description', 1),
  ('language', 1),
];

List<String> _fieldTexts(SearchDocument d) => [
  d.name,
  d.fullName,
  d.topics.join(' '),
  d.owner,
  d.description ?? '',
  d.language ?? '',
];

/// 文本归一化与分词：小写、全角转半角、分隔符切分、驼峰拆分、
/// CJK 单字+双字组（无词典分词依赖的折中，FlexSearch 编码器分层思想）。
class TextNormalizer {
  const TextNormalizer();

  static String normalize(String input) {
    final buf = StringBuffer();
    for (final rune in input.runes) {
      var r = rune;
      if (r >= 0xFF01 && r <= 0xFF5E) r -= 0xFEE0; // 全角 ASCII → 半角
      if (r == 0x3000) r = 0x20; // 全角空格
      buf.writeCharCode(r);
    }
    return buf.toString().toLowerCase();
  }

  static bool _isCjk(int rune) => rune >= 0x4E00 && rune <= 0x9FFF;

  /// 分词：先按非字母数字/CJK 切分，英文词再拆驼峰，CJK 出单字+相邻双字组。
  /// 保留原词本身（如 gitapps 与 git、apps 同时入索引）。
  List<String> tokenize(String input) {
    final tokens = <String>{};
    // 驼峰拆分须在小写化之前做，故先对原文切块。
    final chunks = input.split(RegExp(r'[^A-Za-z0-9\u4E00-\u9FFF]+'));
    for (final chunk in chunks) {
      if (chunk.isEmpty) continue;
      final normalized = normalize(chunk);
      tokens.add(normalized);
      // 驼峰拆分：gitApps → git, apps
      final camelParts = chunk
          .replaceAllMapped(
            RegExp(r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])'),
            (_) => ' ',
          )
          .split(' ');
      for (final part in camelParts) {
        if (part.isNotEmpty) tokens.add(normalize(part));
      }
      // CJK 单字 + 双字组
      final runes = normalized.runes.toList();
      for (var i = 0; i < runes.length; i++) {
        if (_isCjk(runes[i])) {
          tokens.add(String.fromCharCode(runes[i]));
          if (i + 1 < runes.length && _isCjk(runes[i + 1])) {
            tokens.add(String.fromCharCodes([runes[i], runes[i + 1]]));
          }
        }
      }
    }
    tokens.remove('');
    return tokens.toList();
  }
}

/// 单条命中及其排序键（bucket 排序用，README §3.3）。
class SearchHit {
  final SearchDocument document;
  final int typoCount; // 错字总数，升序优先
  final int matchedWords; // 命中查询词数，降序优先
  final double proximity; // 邻近度 0..1，降序优先
  final int attributeRank; // 最佳命中字段下标，升序优先
  final double exactness; // 精确度（含 BM25 细化），降序优先

  const SearchHit({
    required this.document,
    this.typoCount = 0,
    this.matchedWords = 0,
    this.proximity = 0,
    this.attributeRank = 99,
    this.exactness = 0,
  });
}

/// 远程搜索注入点：App 侧用现有 HTTP 栈（或 github.dart）实现，
/// 返回解析后的文档与限流信息；抛错由管线转成失败态、保留本地结果。
typedef RemoteSearcher = Future<RemoteSearchPage> Function(
  GitHubSearchRequest request, {
  String? etag,
  SearchCancelToken? cancelToken,
});

class RemoteSearchPage {
  final List<SearchDocument> documents;
  final int totalCount;
  final bool incompleteResults; // GitHub incomplete_results
  final RateLimitInfo? rateLimit;
  final String? etag;
  final bool notModified; // 304：用缓存

  const RemoteSearchPage({
    required this.documents,
    this.totalCount = 0,
    this.incompleteResults = false,
    this.rateLimit,
    this.etag,
    this.notModified = false,
  });
}

/// 一页搜索结果。
class SearchResultPage {
  final List<SearchHit> hits;

  /// 纠错提示（「你是不是想搜 X」），无则 null；只提示不自动改查询。
  final String? suggestion;

  /// 翻译扩展信息（开关关时 expanded=false），供 UI 明示扩展词。
  final ExpandedQuery expansion;

  final bool fromCache;
  final bool remoteFailed;
  final bool incompleteResults;
  final int? remoteTotalCount;

  /// 限流等待时长（桶空/被限流时），UI 倒计时用；null 表示未受限。
  final Duration? rateLimitWait;

  const SearchResultPage({
    required this.hits,
    required this.expansion,
    this.suggestion,
    this.fromCache = false,
    this.remoteFailed = false,
    this.incompleteResults = false,
    this.remoteTotalCount,
    this.rateLimitWait,
  });
}

/// 本地倒排索引 + BM25（MiniSearch 式内存引擎，Lucene 公式）。
class LocalIndex {
  final TextNormalizer _normalizer = const TextNormalizer();
  final FuzzyScorer _fuzzy = const FuzzyScorer();

  /// term -> docKey -> (字段位掩码, 加权词频)
  final Map<String, Map<String, (int, double)>> _postings = {};
  final Map<String, SearchDocument> _docs = {};
  final Map<String, int> _docLength = {}; // docKey -> token 总数
  int _totalLength = 0;

  static const double _k1 = 1.2; // BM25 词频饱和（Lucene 默认量级）
  static const double _b = 0.75; // BM25 长度归一

  int get size => _docs.length;
  Iterable<String> get vocabulary => _postings.keys;

  static String _key(SearchDocument d) => d.fullName.toLowerCase();

  void add(SearchDocument doc) {
    final key = _key(doc);
    if (_docs.containsKey(key)) remove(doc.fullName);
    _docs[key] = doc;
    var length = 0;
    final texts = _fieldTexts(doc);
    for (var field = 0; field < texts.length; field++) {
      final boost = _fieldBoosts[field].$2;
      for (final token in _normalizer.tokenize(texts[field])) {
        length++;
        final posting = _postings.putIfAbsent(token, () => {});
        final existing = posting[key];
        posting[key] = (
          (existing?.$1 ?? 0) | (1 << field),
          (existing?.$2 ?? 0) + boost,
        );
      }
    }
    _docLength[key] = length;
    _totalLength += length;
  }

  void addAll(Iterable<SearchDocument> docs) {
    for (final d in docs) {
      add(d);
    }
  }

  void remove(String fullName) {
    final key = fullName.toLowerCase();
    final doc = _docs.remove(key);
    if (doc == null) return;
    _totalLength -= _docLength.remove(key) ?? 0;
    final texts = _fieldTexts(doc);
    final tokens = <String>{for (final t in texts) ..._normalizer.tokenize(t)};
    for (final token in tokens) {
      final posting = _postings[token];
      if (posting == null) continue;
      posting.remove(key);
      if (posting.isEmpty) _postings.remove(token);
    }
  }

  void clear() {
    _postings.clear();
    _docs.clear();
    _docLength.clear();
    _totalLength = 0;
  }

  double _idf(int docFreq) {
    final n = _docs.length;
    // Lucene BM25 IDF：ln(1 + (N - df + 0.5) / (df + 0.5))
    return math.log(1 + (n - docFreq + 0.5) / (docFreq + 0.5));
  }

  /// 本地搜索：倒排召回（精确/前缀/容错）→ BM25 打分 → 子序列补位。
  /// [weightedTerms] 为 (词, 权重)：原词 1.0、翻译扩展词 0.85。
  List<SearchHit> search(
    List<(String, double)> weightedTerms, {
    SearchFilters? filters,
    int limit = 50,
  }) {
    // 返回可变空表：调用方会对结果 sort，const [] 会崩。
    if (_docs.isEmpty || weightedTerms.isEmpty) return [];
    // 字段筛选本地同实施（审查：远程传 in: 限定、本地曾绕过）：
    // name=字段0、description=字段4；本地文档无 readme 字段，
    // 只选 readme 时本地无命中（远程仍可命中），不冒充。
    final inFields = filters?.inFields ?? const <SearchField>{};
    int? allowedFieldMask;
    if (inFields.isNotEmpty) {
      allowedFieldMask = 0;
      if (inFields.contains(SearchField.name)) allowedFieldMask |= 1 << 0;
      if (inFields.contains(SearchField.description)) {
        allowedFieldMask |= 1 << 4;
      }
    }
    final avgdl = _totalLength / _docs.length;

    // docKey -> 累计状态
    final scores = <String, double>{};
    final typoCounts = <String, int>{};
    final matched = <String, Set<int>>{}; // 命中的查询词下标
    final bestField = <String, int>{};

    void accumulate(
      String docKey,
      int termIndex,
      double termWeight,
      double bm25,
      int typos,
      int fieldMask,
    ) {
      scores[docKey] = (scores[docKey] ?? 0) + bm25 * termWeight;
      final prevTypos = typoCounts[docKey];
      if (prevTypos == null || typos < prevTypos) {
        typoCounts[docKey] = typos;
      }
      (matched[docKey] ??= {}).add(termIndex);
      for (var f = 0; f < _fieldBoosts.length; f++) {
        if (fieldMask & (1 << f) != 0) {
          final prev = bestField[docKey];
          if (prev == null || f < prev) bestField[docKey] = f;
          break;
        }
      }
    }

    for (var i = 0; i < weightedTerms.length; i++) {
      final (term, weight) = weightedTerms[i];
      final queryTokens = _normalizer.tokenize(term);
      for (final qt in queryTokens) {
        // 精确 + 前缀 + 容错三种召回统一扫词表（本地词表千级，可接受；
        // 万级以上再加前缀树，接口不变）。
        for (final entry in _postings.entries) {
          final indexTerm = entry.key;
          final typos = FuzzyScorer.typoCount(qt, indexTerm);
          if (typos == null) continue;
          final isPrefix = indexTerm != qt && indexTerm.startsWith(qt);
          final discount = isPrefix ? 0.8 : (typos > 0 ? 0.6 : 1.0);
          final idf = _idf(entry.value.length);
          entry.value.forEach((docKey, posting) {
            final (fieldMask, weightedTf) = posting;
            if (allowedFieldMask != null && fieldMask & allowedFieldMask == 0) {
              return;
            }
            final dl = _docLength[docKey] ?? 1;
            final tfNorm =
                weightedTf *
                (_k1 + 1) /
                (weightedTf + _k1 * (1 - _b + _b * dl / avgdl));
            accumulate(
              docKey,
              i,
              weight,
              idf * tfNorm * discount,
              typos,
              fieldMask,
            );
          });
        }
      }
    }

    final hits = <SearchHit>[];
    scores.forEach((docKey, score) {
      final doc = _docs[docKey]!;
      if (filters != null && !filters.matchesLocal(doc)) return;
      hits.add(
        SearchHit(
          document: doc,
          typoCount: typoCounts[docKey] ?? 0,
          matchedWords: matched[docKey]?.length ?? 0,
          proximity: _proximity(doc, weightedTerms),
          attributeRank: bestField[docKey] ?? 99,
          exactness: score,
        ),
      );
    });

    // 子序列补位：BM25 命中过少时，对未命中文档跑 fzf 式子序列打分
    // （缩写/跳字场景，如 gapps → git-apps）。
    // 子序列补位只匹配 name：限定字段不含 name 时不补位绕过筛选。
    if (hits.length < limit &&
        (inFields.isEmpty || inFields.contains(SearchField.name))) {
      final hitKeys = hits.map((h) => _key(h.document)).toSet();
      final query = weightedTerms.map((e) => e.$1).join(' ');
      for (final doc in _docs.values) {
        if (hitKeys.contains(_key(doc))) continue;
        if (filters != null && !filters.matchesLocal(doc)) continue;
        final m = _fuzzy.subsequence(
          query.replaceAll(' ', ''),
          doc.name.replaceAll(RegExp(r'[-_./ ]'), ''),
        );
        if (m.matched) {
          hits.add(
            SearchHit(
              document: doc,
              typoCount: 1, // 子序列补位排在精确命中之后
              matchedWords: 1,
              attributeRank: 0,
              exactness: m.score / 100, // 压到 BM25 量级以下作细化分
            ),
          );
        }
      }
    }
    return hits;
  }

  /// 邻近度简化版：全部查询词在 name+description 中的最小跨度倒数。
  double _proximity(SearchDocument doc, List<(String, double)> weightedTerms) {
    if (weightedTerms.length < 2) return 1;
    final text = TextNormalizer.normalize(
      '${doc.name} ${doc.description ?? ''}',
    );
    final positions = <int>[];
    for (final (term, _) in weightedTerms) {
      final idx = text.indexOf(TextNormalizer.normalize(term));
      if (idx < 0) return 0;
      positions.add(idx);
    }
    positions.sort();
    final span = positions.last - positions.first + 1;
    return 1 / (1 + span / 50);
  }
}

/// bucket 排序比较器（Meilisearch ranking rules 思想，README §3.3）。
int bucketCompare(SearchHit a, SearchHit b, RemoteSearchSort sort) {
  var c = a.typoCount.compareTo(b.typoCount);
  if (c != 0) return c;
  c = b.matchedWords.compareTo(a.matchedWords);
  if (c != 0) return c;
  c = b.proximity.compareTo(a.proximity);
  if (c != 0) return c;
  c = a.attributeRank.compareTo(b.attributeRank);
  if (c != 0) return c;
  c = b.exactness.compareTo(a.exactness);
  if (c != 0) return c;
  // 用户所选排序只作同桶内次序。
  c = switch (sort) {
    RemoteSearchSort.stars => b.document.stars.compareTo(a.document.stars),
    RemoteSearchSort.forks => b.document.forks.compareTo(a.document.forks),
    RemoteSearchSort.updated => (b.document.pushedAt ?? DateTime(0)).compareTo(
      a.document.pushedAt ?? DateTime(0),
    ),
    RemoteSearchSort.bestMatch => 0,
  };
  if (c != 0) return c;
  c = b.document.stars.compareTo(a.document.stars); // 最终兜底，稳定序
  if (c != 0) return c;
  return a.document.fullName.compareTo(b.document.fullName);
}

/// 搜索管线组装：本地即时 + 远程防抖/串行/限流/缓存。
class SearchPipeline {
  final LocalIndex localIndex;
  final TranslationExpander translationExpander;
  final GitHubQueryBuilder queryBuilder;
  final RemoteSearcher? remoteSearcher;
  final TokenBucket searchBucket;
  final SearchCache<RemoteSearchPage> cache;
  final Debouncer debouncer;
  final SerialExecutor _serial = SerialExecutor();
  final TypoSuggester _suggester = TypoSuggester();
  final TextNormalizer _normalizer = const TextNormalizer();

  SearchPipeline({
    LocalIndex? localIndex,
    this.translationExpander = const TranslationExpander(),
    this.queryBuilder = const GitHubQueryBuilder(),
    this.remoteSearcher,
    TokenBucket? searchBucket,
    SearchCache<RemoteSearchPage>? cache,
    Debouncer? debouncer,
  }) : localIndex = localIndex ?? LocalIndex(),
       searchBucket = searchBucket ?? TokenBucket.anonymousSearch(),
       cache = cache ?? SearchCache<RemoteSearchPage>(),
       debouncer = debouncer ?? Debouncer() {
    // 纠错词表：内置技术词典先行，本地词表随索引增删时调用 refreshSuggester。
    _suggester.addTerms(TranslationExpander.dictionaryTerms, frequency: 5);
  }

  /// 本地索引变化后刷新纠错词表（收藏/历史增删时调用）。
  void refreshSuggester() {
    _suggester.addTerms(localIndex.vocabulary);
  }

  List<String> _termsOf(String rawQuery) =>
      rawQuery.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();

  /// 仅本地搜索（即时出结果，不等远程；翻译只走词典同步扩展）。
  SearchResultPage searchLocalOnly(
    String rawQuery, {
    SearchFilters? filters,
    int limit = 50,
  }) {
    final terms = _termsOf(rawQuery);
    final expansion = translationExpander.expandWithDictionary(terms);
    final weighted = <(String, double)>[
      for (final t in expansion.originalTerms) (t, 1.0),
      for (final t in expansion.expansionTerms)
        (t, translationExpander.config.expansionWeight),
    ];
    final hits = localIndex.search(weighted, filters: filters, limit: limit)
      ..sort(
        (a, b) =>
            bucketCompare(a, b, filters?.sort ?? RemoteSearchSort.bestMatch),
      );
    return SearchResultPage(
      hits: hits.take(limit).toList(),
      expansion: expansion,
      suggestion: hits.isEmpty ? _suggest(terms) : null,
    );
  }

  String? _suggest(List<String> terms) {
    for (final term in terms) {
      final candidates = _suggester.suggest(term);
      if (candidates.isNotEmpty) {
        return terms.map((t) => t == term ? candidates.first : t).join(' ');
      }
    }
    return null;
  }

  /// 完整搜索：本地 + 远程合并。远程走缓存 → 令牌桶 → 串行队列；
  /// 桶空/失败时保留本地结果并明示状态，绝不空白。
  Future<SearchResultPage> search(
    String rawQuery, {
    SearchFilters? filters,
    int page = 1,
    int perPage = 30,
    int localLimit = 50,
    SearchCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    final generation = _serial.nextGeneration();
    final terms = _termsOf(rawQuery);
    // 翻译扩展受开关门控（expander 配置），取消令牌贯穿
    // 到在线翻译底层请求。
    final expansion = await translationExpander.expand(
      terms,
      cancelToken: cancelToken,
    );
    cancelToken?.throwIfCancelled();
    final f = filters ?? SearchFilters.none;

    final weighted = <(String, double)>[
      for (final t in expansion.originalTerms) (t, 1.0),
      for (final t in expansion.expansionTerms)
        (t, translationExpander.config.expansionWeight),
    ];
    final localHits = localIndex.search(
      weighted,
      filters: f,
      limit: localLimit,
    );

    if (remoteSearcher == null || terms.isEmpty) {
      localHits.sort((a, b) => bucketCompare(a, b, f.sort));
      return SearchResultPage(
        hits: localHits.take(localLimit).toList(),
        expansion: expansion,
        suggestion: localHits.isEmpty ? _suggest(terms) : null,
      );
    }

    final request = queryBuilder.build(
      terms: expansion.originalTerms,
      expansionTerms: expansion.expansionTerms,
      filters: f,
      perPage: perPage,
      page: page,
    );

    // 1) 缓存命中直接合并，不打 API、不扣令牌。
    final cached = cache.get(request.cacheKey);
    if (cached != null) {
      return _merge(
        localHits: localHits,
        remote: cached,
        expansion: expansion,
        filters: f,
        terms: terms,
        fromCache: true,
      );
    }

    // 2) 令牌桶：桶空不发请求，本地结果 + 倒计时。
    if (!searchBucket.tryAcquire()) {
      localHits.sort((a, b) => bucketCompare(a, b, f.sort));
      return SearchResultPage(
        hits: localHits.take(localLimit).toList(),
        expansion: expansion,
        suggestion: localHits.isEmpty ? _suggest(terms) : null,
        rateLimitWait: searchBucket.waitTime,
      );
    }

    // 3) 串行执行；旧 generation 结果作废（返回当前本地结果占位，
    //    UI 以最新一次 search 的返回为准）。
    try {
      final remote = await _serial.enqueue(() async {
        // 排队期间被取消：不发起底层请求，直接作废。
        cancelToken?.throwIfCancelled();
        final pending = remoteSearcher!(
          request,
          etag: cache.etagOf(request.cacheKey),
          cancelToken: cancelToken,
        );
        // 取消贯穿到底层：令牌已传给实现方 abort HTTP；
        // 这里竞速保证实现方忽略令牌时也不挂住串行队列，
        // 迟到结果丢弃、错误吞掉不 unhandled。
        return _raceCancel(pending, cancelToken);
      });
      cancelToken?.throwIfCancelled();
      if (!_serial.isCurrent(generation)) {
        localHits.sort((a, b) => bucketCompare(a, b, f.sort));
        return SearchResultPage(
          hits: localHits.take(localLimit).toList(),
          expansion: expansion,
        );
      }
      if (remote.rateLimit != null) {
        searchBucket.syncFromHeaders(
          remaining: remote.rateLimit!.remaining,
          reset: remote.rateLimit!.reset,
        );
      }
      if (!remote.notModified) {
        cache.put(request.cacheKey, remote, etag: remote.etag);
      }
      return _merge(
        localHits: localHits,
        remote: remote,
        expansion: expansion,
        filters: f,
        terms: terms,
        fromCache: remote.notModified,
      );
    } on SearchCancelledException {
      rethrow;
    } catch (_) {
      if (cancelToken?.isCancelled ?? false) {
        throw const SearchCancelledException();
      }
      // 远程失败（断网/限流 403/429 等）：保留本地结果，明示失败态。
      localHits.sort((a, b) => bucketCompare(a, b, f.sort));
      return SearchResultPage(
        hits: localHits.take(localLimit).toList(),
        expansion: expansion,
        suggestion: localHits.isEmpty ? _suggest(terms) : null,
        remoteFailed: true,
        rateLimitWait: searchBucket.available <= 0
            ? searchBucket.waitTime
            : null,
      );
    }
  }

  /// 输入防抖版：停顿 400ms 后才跑完整搜索，期间 UI 先用
  /// [searchLocalOnly] 即时渲染。返回的 Future 在被新输入取代时
  /// 以本地结果完成（不悬挂）。
  Future<SearchResultPage> searchDebounced(
    String rawQuery, {
    SearchFilters? filters,
    int page = 1,
    int perPage = 30,
    SearchCancelToken? cancelToken,
  }) {
    final completer = Completer<SearchResultPage>();
    void completeLocal() {
      if (completer.isCompleted) return;
      try {
        completer.complete(searchLocalOnly(rawQuery, filters: filters));
      } catch (e, st) {
        completer.completeError(e, st);
      }
    }

    if (cancelToken?.isCancelled ?? false) {
      completer.completeError(const SearchCancelledException());
      return completer.future;
    }
    final generation = debouncer.run(
      () async {
        if (completer.isCompleted) return;
        try {
          final result = await search(
            rawQuery,
            filters: filters,
            page: page,
            perPage: perPage,
            cancelToken: cancelToken,
          );
          if (!completer.isCompleted) completer.complete(result);
        } catch (e, st) {
          // 搜索抛错也必须完成 Future（旧实现挂起+unhandled）。
          if (!completer.isCompleted) completer.completeError(e, st);
        }
      },
      // 被新输入取代：以本地结果完成，不悬挂（旧实现旧
      // 任务被防抖器丢弃，等待方永远等不到结果）。
      onSuperseded: completeLocal,
    );
    cancelToken?.onCancel(() {
      if (completer.isCompleted) return;
      // 仍在防抖等待：撤下待执行任务并以取消完成；已在
      // 执行则由 search 内部令牌贯穿到底层请求收尾。
      if (debouncer.isCurrent(generation)) {
        completer.completeError(const SearchCancelledException());
        debouncer.cancel();
      }
    });
    return completer.future;
  }

  Future<RemoteSearchPage> _raceCancel(
    Future<RemoteSearchPage> pending,
    SearchCancelToken? cancelToken,
  ) {
    if (cancelToken == null) return pending;
    if (cancelToken.isCancelled) {
      pending.then((_) {}, onError: (_) {});
      throw const SearchCancelledException();
    }
    final completer = Completer<RemoteSearchPage>();
    cancelToken.onCancel(() {
      if (!completer.isCompleted) {
        completer.completeError(const SearchCancelledException());
      }
    });
    pending.then(
      (v) {
        if (!completer.isCompleted) completer.complete(v);
      },
      onError: (Object e, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      },
    );
    return completer.future;
  }

  SearchResultPage _merge({
    required List<SearchHit> localHits,
    required RemoteSearchPage remote,
    required ExpandedQuery expansion,
    required SearchFilters filters,
    required List<String> terms,
    required bool fromCache,
  }) {
    // 以 fullName 去重：本地命中保留本地标记与本地排序键，
    // 远程独有结果以中性排序键入桶（远程页内相对序靠 exactness 递减保留）。
    final byKey = <String, SearchHit>{};
    for (final hit in localHits) {
      byKey[hit.document.fullName.toLowerCase()] = hit;
    }
    final remoteDocs = remote.documents;
    for (var i = 0; i < remoteDocs.length; i++) {
      final doc = remoteDocs[i];
      final key = doc.fullName.toLowerCase();
      if (byKey.containsKey(key)) continue;
      byKey[key] = SearchHit(
        document: doc,
        typoCount: 0,
        matchedWords: terms.length,
        proximity: 0.5,
        attributeRank: 1,
        exactness: (remoteDocs.length - i).toDouble(),
      );
    }
    final hits = byKey.values.toList()
      ..sort((a, b) => bucketCompare(a, b, filters.sort));
    return SearchResultPage(
      hits: hits,
      expansion: expansion,
      suggestion: hits.isEmpty ? _suggest(terms) : null,
      fromCache: fromCache,
      incompleteResults: remote.incompleteResults,
      remoteTotalCount: remote.totalCount,
    );
  }

  // 供 UI/单测的归一化入口（与索引同一套规则）。
  List<String> tokenize(String input) => _normalizer.tokenize(input);
}
