/// GitApps 搜索过滤器模型。
///
/// 一处定义、两处生效：同一 [SearchFilters] 既筛本地文档
/// （[SearchFilters.matchesLocal]），又被 github_query_builder 翻成
/// GitHub qualifier 筛远程，杜绝本地/远程语义漂移。
/// 「过滤与打分分离」的思想借鉴 Elasticsearch / OpenSearch（见 README §2），
/// 本文件为自写实现，未复制任何项目源码。
///
/// 纯 Dart、无依赖；可 JSON 持久化（设置做实：落盘、重启读回、改完立刻生效）。

/// 排序方式。bestMatch 不传 GitHub `sort` 参数，由相关度决定。
library;

enum RemoteSearchSort { bestMatch, stars, forks, updated }

/// fork 过滤：不限 / 仅 fork / 排除 fork。
/// 对应 GitHub qualifier `fork:true` / `fork:only` / `fork:false`。
enum ForkFilter { any, only, exclude }

/// 关键词限定字段，对应 GitHub `in:name,description,readme`。
enum SearchField { name, description, readme }

/// 仓库 owner 类型，对应 `user:` / `org:` qualifier。
enum OwnerType { user, org }

/// 本地文档的最小字段视图，供 [SearchFilters.matchesLocal] 使用。
/// App 侧把现有 repo model 适配到此接口即可，search 层不反向依赖 App 模型。

abstract interface class FilterableRepo {
  String get name;
  String get fullName; // owner/name
  String get owner;
  String? get description;
  List<String> get topics;
  String? get language;
  String? get licenseSpdxId;
  int get stars;
  int get forks;
  DateTime? get createdAt;
  DateTime? get pushedAt;
  bool get archived;
  bool get isFork;
}

class SearchFilters {
  final String? language;
  final List<String> topics; // AND 语义
  final String? license; // SPDX id，如 mit / apache-2.0 / gpl-3.0
  final int? minStars;
  final int? maxStars;
  final int? minForks;
  final int? maxSizeKb; // GitHub size: 单位 KB
  final DateTime? createdAfter;
  final DateTime? createdBefore;
  final DateTime? pushedAfter;
  final DateTime? pushedBefore;
  final bool? archived; // null = 不限
  final ForkFilter fork;
  final String? owner;
  final OwnerType? ownerType;
  final Set<SearchField> inFields; // 空 = 不限定
  final RemoteSearchSort sort;
  final bool descending;

  SearchFilters({
    this.language,
    this.topics = const [],
    this.license,
    this.minStars,
    this.maxStars,
    this.minForks,
    this.maxSizeKb,
    this.createdAfter,
    this.createdBefore,
    this.pushedAfter,
    this.pushedBefore,
    this.archived,
    this.fork = ForkFilter.any,
    this.owner,
    this.ownerType,
    this.inFields = const {},
    this.sort = RemoteSearchSort.bestMatch,
    this.descending = true,
  }) {
    if (minStars != null && maxStars != null && minStars! > maxStars!) {
      throw ArgumentError('minStars ($minStars) > maxStars ($maxStars)');
    }
    if (minStars != null && minStars! < 0) {
      throw ArgumentError.value(minStars, 'minStars', 'must be >= 0');
    }
    if (minForks != null && minForks! < 0) {
      throw ArgumentError.value(minForks, 'minForks', 'must be >= 0');
    }
    if (createdAfter != null &&
        createdBefore != null &&
        createdAfter!.isAfter(createdBefore!)) {
      throw ArgumentError('createdAfter is after createdBefore');
    }
    if (pushedAfter != null &&
        pushedBefore != null &&
        pushedAfter!.isAfter(pushedBefore!)) {
      throw ArgumentError('pushedAfter is after pushedBefore');
    }
  }

  static final SearchFilters none = SearchFilters();

  bool get isEmpty =>
      language == null &&
      topics.isEmpty &&
      license == null &&
      minStars == null &&
      maxStars == null &&
      minForks == null &&
      maxSizeKb == null &&
      createdAfter == null &&
      createdBefore == null &&
      pushedAfter == null &&
      pushedBefore == null &&
      archived == null &&
      fork == ForkFilter.any &&
      owner == null &&
      inFields.isEmpty;

  /// 已激活的过滤项数量，供 UI 显示「已筛选 N 项」。
  int get activeCount => [
    language != null,
    topics.isNotEmpty,
    license != null,
    minStars != null || maxStars != null,
    minForks != null,
    maxSizeKb != null,
    createdAfter != null || createdBefore != null,
    pushedAfter != null || pushedBefore != null,
    archived != null,
    fork != ForkFilter.any,
    owner != null,
    inFields.isNotEmpty,
  ].where((e) => e).length;

  /// 本地匹配：与远程 qualifier 同语义（见 README §5 对照表）。
  bool matchesLocal(FilterableRepo r) {
    if (language != null &&
        (r.language?.toLowerCase() != language!.toLowerCase())) {
      return false;
    }
    if (topics.isNotEmpty) {
      final have = r.topics.map((t) => t.toLowerCase()).toSet();
      for (final t in topics) {
        if (!have.contains(t.toLowerCase())) return false;
      }
    }
    if (license != null &&
        (r.licenseSpdxId?.toLowerCase() != license!.toLowerCase())) {
      return false;
    }
    if (minStars != null && r.stars < minStars!) return false;
    if (maxStars != null && r.stars > maxStars!) return false;
    if (minForks != null && r.forks < minForks!) return false;
    // maxSizeKb 本地文档通常无 size 字段，只在远程 qualifier 生效。
    if (createdAfter != null &&
        (r.createdAt == null || !r.createdAt!.isAfter(createdAfter!))) {
      return false;
    }
    if (createdBefore != null &&
        (r.createdAt == null || !r.createdAt!.isBefore(createdBefore!))) {
      return false;
    }
    if (pushedAfter != null &&
        (r.pushedAt == null || !r.pushedAt!.isAfter(pushedAfter!))) {
      return false;
    }
    if (pushedBefore != null &&
        (r.pushedAt == null || !r.pushedAt!.isBefore(pushedBefore!))) {
      return false;
    }
    if (archived != null && r.archived != archived) return false;
    switch (fork) {
      case ForkFilter.only:
        if (!r.isFork) return false;
      case ForkFilter.exclude:
        if (r.isFork) return false;
      case ForkFilter.any:
        break;
    }
    if (owner != null && r.owner.toLowerCase() != owner!.toLowerCase()) {
      return false;
    }
    return true;
  }

  SearchFilters copyWith({
    String? language,
    bool clearLanguage = false,
    List<String>? topics,
    String? license,
    bool clearLicense = false,
    int? minStars,
    bool clearMinStars = false,
    int? maxStars,
    bool clearMaxStars = false,
    int? minForks,
    bool clearMinForks = false,
    int? maxSizeKb,
    bool clearMaxSizeKb = false,
    DateTime? createdAfter,
    bool clearCreatedAfter = false,
    DateTime? createdBefore,
    bool clearCreatedBefore = false,
    DateTime? pushedAfter,
    bool clearPushedAfter = false,
    DateTime? pushedBefore,
    bool clearPushedBefore = false,
    bool? archived,
    bool clearArchived = false,
    ForkFilter? fork,
    String? owner,
    bool clearOwner = false,
    OwnerType? ownerType,
    bool clearOwnerType = false,
    Set<SearchField>? inFields,
    RemoteSearchSort? sort,
    bool? descending,
  }) {
    return SearchFilters(
      language: clearLanguage ? null : (language ?? this.language),
      topics: topics ?? this.topics,
      license: clearLicense ? null : (license ?? this.license),
      minStars: clearMinStars ? null : (minStars ?? this.minStars),
      maxStars: clearMaxStars ? null : (maxStars ?? this.maxStars),
      minForks: clearMinForks ? null : (minForks ?? this.minForks),
      maxSizeKb: clearMaxSizeKb ? null : (maxSizeKb ?? this.maxSizeKb),
      createdAfter: clearCreatedAfter
          ? null
          : (createdAfter ?? this.createdAfter),
      createdBefore: clearCreatedBefore
          ? null
          : (createdBefore ?? this.createdBefore),
      pushedAfter: clearPushedAfter ? null : (pushedAfter ?? this.pushedAfter),
      pushedBefore: clearPushedBefore
          ? null
          : (pushedBefore ?? this.pushedBefore),
      archived: clearArchived ? null : (archived ?? this.archived),
      fork: fork ?? this.fork,
      owner: clearOwner ? null : (owner ?? this.owner),
      ownerType: clearOwnerType ? null : (ownerType ?? this.ownerType),
      inFields: inFields ?? this.inFields,
      sort: sort ?? this.sort,
      descending: descending ?? this.descending,
    );
  }

  Map<String, Object?> toJson() => {
    'language': language,
    'topics': topics,
    'license': license,
    'minStars': minStars,
    'maxStars': maxStars,
    'minForks': minForks,
    'maxSizeKb': maxSizeKb,
    'createdAfter': createdAfter?.toIso8601String(),
    'createdBefore': createdBefore?.toIso8601String(),
    'pushedAfter': pushedAfter?.toIso8601String(),
    'pushedBefore': pushedBefore?.toIso8601String(),
    'archived': archived,
    'fork': fork.name,
    'owner': owner,
    'ownerType': ownerType?.name,
    'inFields': inFields.map((e) => e.name).toList(),
    'sort': sort.name,
    'descending': descending,
  };

  factory SearchFilters.fromJson(Map<String, Object?> json) {
    DateTime? parseDate(Object? v) => v is String ? DateTime.tryParse(v) : null;
    T? enumByName<T extends Enum>(List<T> values, Object? name) {
      for (final v in values) {
        if (v.name == name) return v;
      }
      return null;
    }

    return SearchFilters(
      language: json['language'] as String?,
      topics: (json['topics'] as List?)?.cast<String>() ?? const [],
      license: json['license'] as String?,
      minStars: json['minStars'] as int?,
      maxStars: json['maxStars'] as int?,
      minForks: json['minForks'] as int?,
      maxSizeKb: json['maxSizeKb'] as int?,
      createdAfter: parseDate(json['createdAfter']),
      createdBefore: parseDate(json['createdBefore']),
      pushedAfter: parseDate(json['pushedAfter']),
      pushedBefore: parseDate(json['pushedBefore']),
      archived: json['archived'] as bool?,
      fork: enumByName(ForkFilter.values, json['fork']) ?? ForkFilter.any,
      owner: json['owner'] as String?,
      ownerType: enumByName(OwnerType.values, json['ownerType']),
      inFields: ((json['inFields'] as List?) ?? const [])
          .map((e) => enumByName(SearchField.values, e))
          .whereType<SearchField>()
          .toSet(),
      sort:
          enumByName(RemoteSearchSort.values, json['sort']) ??
          RemoteSearchSort.bestMatch,
      descending: json['descending'] as bool? ?? true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SearchFilters &&
      other.language == language &&
      _listEq(other.topics, topics) &&
      other.license == license &&
      other.minStars == minStars &&
      other.maxStars == maxStars &&
      other.minForks == minForks &&
      other.maxSizeKb == maxSizeKb &&
      other.createdAfter == createdAfter &&
      other.createdBefore == createdBefore &&
      other.pushedAfter == pushedAfter &&
      other.pushedBefore == pushedBefore &&
      other.archived == archived &&
      other.fork == fork &&
      other.owner == owner &&
      other.ownerType == ownerType &&
      other.inFields.length == inFields.length &&
      other.inFields.containsAll(inFields) &&
      other.sort == sort &&
      other.descending == descending;

  @override
  int get hashCode => Object.hashAll([
    language,
    Object.hashAll(topics),
    license,
    minStars,
    maxStars,
    minForks,
    maxSizeKb,
    createdAfter,
    createdBefore,
    pushedAfter,
    pushedBefore,
    archived,
    fork,
    owner,
    ownerType,
    Object.hashAllUnordered(inFields),
    sort,
    descending,
  ]);

  static bool _listEq(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
