// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 数据模型。字段对应上游 komi-store 后端 DTO（api.github-store.org/v1），
/// 解析为本工程自写实现；上游登录/Token 转发已按定版砍掉，只匿名只读。
library;

/// 安全解析助手：类型不对一律默认值，绝不强转崩溃（后端/缓存/备份畸形数据）。
String safeStr(Object? v) => v is String ? v : '';
int safeInt(Object? v) => v is num ? v.toInt() : 0;
double safeDouble(Object? v) => v is num ? v.toDouble() : 0;
bool safeBool(Object? v) => v is bool ? v : false;
List<String> safeStrList(Object? v) => v is List
    ? v.whereType<String>().where((e) => e.isNotEmpty).toList()
    : const [];
Map<String, dynamic>? safeMap(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

class Repo {
  const Repo({
    this.id = 0,
    required this.name,
    required this.fullName,
    required this.ownerLogin,
    this.ownerAvatar = '',
    this.description = '',
    this.htmlUrl = '',
    this.stars = 0,
    this.forks = 0,
    this.licenseName = '',
    this.language = '',
    this.topics = const [],
    this.latestTag = '',
    this.latestDate = '',
    this.downloadCount = 0,
    this.defaultBranch = '',
    this.createdAt = '',
    this.updatedAt = '',
    this.pushedAt = '',
    this.openIssues = 0,
    this.homepage = '',
    this.hasAndroidInstaller = false,
    this.installerUnknown = false,
  });

  final int id;
  final String name;
  final String fullName;
  final String ownerLogin;
  final String ownerAvatar;
  final String description;
  final String htmlUrl;
  final int stars;
  final int forks;
  final String licenseName;
  final String language;
  final List<String> topics;
  final String latestTag;
  final String latestDate;
  final int downloadCount;
  final String defaultBranch;
  final String createdAt;
  final String updatedAt;
  final String pushedAt;
  final int openIssues;
  final String homepage;
  final bool hasAndroidInstaller;

  /// GitHub 直连条目无安装包字段：未知而非没有，筛选时不误杀。
  final bool installerUnknown;

  Repo copyWith({
    String? description,
    String? ownerAvatar,
    int? stars,
    int? forks,
    String? latestTag,
    String? latestDate,
    int? downloadCount,
    bool? hasAndroidInstaller,
    bool? installerUnknown,
  }) => Repo(
    id: id,
    name: name,
    fullName: fullName,
    ownerLogin: ownerLogin,
    ownerAvatar: ownerAvatar ?? this.ownerAvatar,
    description: description ?? this.description,
    htmlUrl: htmlUrl,
    stars: stars ?? this.stars,
    forks: forks ?? this.forks,
    licenseName: licenseName,
    language: language,
    topics: topics,
    latestTag: latestTag ?? this.latestTag,
    latestDate: latestDate ?? this.latestDate,
    downloadCount: downloadCount ?? this.downloadCount,
    defaultBranch: defaultBranch,
    createdAt: createdAt,
    updatedAt: updatedAt,
    pushedAt: pushedAt,
    openIssues: openIssues,
    homepage: homepage,
    hasAndroidInstaller: hasAndroidInstaller ?? this.hasAndroidInstaller,
    installerUnknown: installerUnknown ?? this.installerUnknown,
  );

  /// 字段级 diff：刷新时内容未变的行复用旧对象，原地不重建。
  bool sameContent(Repo o) =>
      fullName == o.fullName &&
      description == o.description &&
      ownerAvatar == o.ownerAvatar &&
      stars == o.stars &&
      forks == o.forks &&
      name == o.name &&
      latestTag == o.latestTag &&
      latestDate == o.latestDate &&
      downloadCount == o.downloadCount &&
      language == o.language &&
      hasAndroidInstaller == o.hasAndroidInstaller &&
      installerUnknown == o.installerUnknown;

  String get owner =>
      fullName.contains('/') ? fullName.split('/').first : ownerLogin;
  String get repoName =>
      fullName.contains('/') ? fullName.split('/').sublist(1).join('/') : name;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'fullName': fullName,
    'ownerLogin': ownerLogin,
    'ownerAvatar': ownerAvatar,
    'description': description,
    'htmlUrl': htmlUrl,
    'stars': stars,
    'forks': forks,
    'licenseName': licenseName,
    'language': language,
    'topics': topics,
    'latestTag': latestTag,
    'latestDate': latestDate,
    'downloadCount': downloadCount,
    'defaultBranch': defaultBranch,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'pushedAt': pushedAt,
    'openIssues': openIssues,
    'homepage': homepage,
    'hasAndroidInstaller': hasAndroidInstaller,
    'installerUnknown': installerUnknown,
  };

  static Repo fromCacheJson(Map<String, dynamic> j) => Repo(
    id: safeInt(j['id']),
    name: safeStr(j['name']),
    fullName: safeStr(j['fullName']),
    ownerLogin: safeStr(j['ownerLogin']),
    ownerAvatar: safeStr(j['ownerAvatar']),
    description: safeStr(j['description']),
    htmlUrl: safeStr(j['htmlUrl']),
    stars: safeInt(j['stars']),
    forks: safeInt(j['forks']),
    licenseName: safeStr(j['licenseName']),
    language: safeStr(j['language']),
    topics: safeStrList(j['topics']),
    latestTag: safeStr(j['latestTag']),
    latestDate: safeStr(j['latestDate']),
    downloadCount: safeInt(j['downloadCount']),
    defaultBranch: safeStr(j['defaultBranch']),
    createdAt: safeStr(j['createdAt']),
    updatedAt: safeStr(j['updatedAt']),
    pushedAt: safeStr(j['pushedAt']),
    openIssues: safeInt(j['openIssues']),
    homepage: safeStr(j['homepage']),
    hasAndroidInstaller: safeBool(j['hasAndroidInstaller']),
    installerUnknown: safeBool(j['installerUnknown']),
  );
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    required this.url,
    this.contentType = '',
    this.digest = '',
  });

  final String name;
  final int size;
  final String url;
  final String contentType;

  /// GitHub asset digest（如 sha256:abc…），有则下载后强校验。
  final String digest;

  bool get isApk => name.toLowerCase().endsWith('.apk');
}

class Release {
  const Release({
    required this.tag,
    this.name = '',
    this.body = '',
    this.publishedAt = '',
    this.prerelease = false,
    this.draft = false,
    this.htmlUrl = '',
    this.assets = const [],
  });

  final String tag;
  final String name;
  final String body;
  final String publishedAt;
  final bool prerelease;
  final bool draft;
  final String htmlUrl;
  final List<ReleaseAsset> assets;

  List<ReleaseAsset> get apkAssets => assets.where((a) => a.isApk).toList();
}

class Mirror {
  const Mirror({
    required this.id,
    required this.name,
    required this.urlTemplate,
    this.type = '',
    this.status = '',
  });

  final String id;
  final String name;
  final String urlTemplate;
  final String type;
  final String status;

  /// 模板形如 https://ghfast.top/{url}；无占位符时直接拼接。
  String apply(String url) => urlTemplate.contains('{url}')
      ? urlTemplate.replaceAll('{url}', url)
      : '$urlTemplate$url';

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'urlTemplate': urlTemplate,
    'type': type,
    'status': status,
  };

  static Mirror fromJson(Map<String, dynamic> j) => Mirror(
    id: (safeStr(j['id']).isEmpty ? '' : safeStr(j['id'])),
    name: (safeStr(j['name']).isEmpty ? '' : safeStr(j['name'])),
    urlTemplate: (safeStr(j['urlTemplate']).isEmpty
        ? ''
        : safeStr(j['urlTemplate'])),
    type: (safeStr(j['type']).isEmpty ? '' : safeStr(j['type'])),
    status: (safeStr(j['status']).isEmpty ? '' : safeStr(j['status'])),
  );
}

class InstalledApp {
  const InstalledApp({
    required this.label,
    required this.packageName,
    this.versionName = '',
    this.versionCode = 0,
    this.signingFingerprint = '',
    this.installerKind = 'unknown',
    this.manifestHint = '',
    this.lastUpdateTime = 0,
  });

  final String label;
  final String packageName;
  final String versionName;
  final int versionCode;

  /// 签名证书 SHA-256 指纹（冒号分隔大写），自动识别匹配用。
  final String signingFingerprint;

  /// 安装来源 wire 值（上游 InstallerKind 口径），自动识别匹配用。
  final String installerKind;

  /// manifest meta-data 里的仓库提示（github/repo/update 相关键值）。
  final String manifestHint;

  /// 最近安装/更新时间（毫秒），回前台优先识别最近安装。
  final int lastUpdateTime;
}

/// 自动识别候选仓库（上游 external-match 返回）。
class MatchCandidate {
  const MatchCandidate({
    required this.owner,
    required this.repo,
    required this.confidence,
    this.source = '',
    this.stars = 0,
    this.description = '',
  });

  final String owner;
  final String repo;
  final double confidence;
  final String source;
  final int stars;
  final String description;

  String get fullName => '$owner/$repo';

  Map<String, Object?> toJson() => {
    'owner': owner,
    'repo': repo,
    'confidence': confidence,
    'source': source,
    'stars': stars,
    'description': description,
  };

  static MatchCandidate fromJson(Map<String, dynamic> j) => MatchCandidate(
    owner: (safeStr(j['owner']).isEmpty ? '' : safeStr(j['owner'])),
    repo: (safeStr(j['repo']).isEmpty ? '' : safeStr(j['repo'])),
    confidence: safeDouble(j['confidence']),
    source: (safeStr(j['source']).isEmpty ? '' : safeStr(j['source'])),
    stars: safeInt(j['stars']),
    description: (safeStr(j['description']).isEmpty
        ? ''
        : safeStr(j['description'])),
  );
}

/// 自动识别结果（持久化缓存）。
/// status：auto 高置信自动关联 / confirmed 用户确认 / pending 待用户确认 /
/// none 未识别 / unlinked 用户解除（不再自动认回，手动重新识别才再试）。
class MatchRecord {
  const MatchRecord({
    required this.packageName,
    required this.status,
    this.fullName = '',
    this.confidence = 0,
    this.candidates = const [],
    this.time = 0,
  });

  final String packageName;
  final String status;
  final String fullName;
  final double confidence;
  final List<MatchCandidate> candidates;
  final int time;

  String? get linkedFullName =>
      (status == 'auto' || status == 'confirmed') && fullName.contains('/')
      ? fullName
      : null;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'status': status,
    'fullName': fullName,
    'confidence': confidence,
    'candidates': candidates.map((c) => c.toJson()).toList(),
    'time': time,
  };

  static MatchRecord fromJson(Map<String, dynamic> j) => MatchRecord(
    packageName: (safeStr(j['packageName']).isEmpty
        ? ''
        : safeStr(j['packageName'])),
    status: (safeStr(j['status']).isEmpty ? 'none' : safeStr(j['status'])),
    fullName: (safeStr(j['fullName']).isEmpty ? '' : safeStr(j['fullName'])),
    confidence: safeDouble(j['confidence']),
    candidates: (j['candidates'] is List ? j['candidates'] as List : const [])
        .whereType<Map>()
        .map((e) => MatchCandidate.fromJson(e.cast<String, dynamic>()))
        .where((c) => c.owner.isNotEmpty && c.repo.isNotEmpty)
        .toList(),
    time: safeInt(j['time']),
  );
}

/// GitApps 安装记录：package → 仓库映射，供应用库更新检查。
class InstallRecord {
  const InstallRecord({
    required this.packageName,
    required this.fullName,
    this.versionName = '',
    this.tag = '',
    this.time = 0,
  });

  final String packageName;
  final String fullName;
  final String versionName;
  final String tag;
  final int time;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'versionName': versionName,
    'tag': tag,
    'time': time,
  };

  static InstallRecord fromJson(Map<String, dynamic> j) => InstallRecord(
    packageName: (safeStr(j['packageName']).isEmpty
        ? ''
        : safeStr(j['packageName'])),
    fullName: (safeStr(j['fullName']).isEmpty ? '' : safeStr(j['fullName'])),
    versionName: (safeStr(j['versionName']).isEmpty
        ? ''
        : safeStr(j['versionName'])),
    tag: (safeStr(j['tag']).isEmpty ? '' : safeStr(j['tag'])),
    time: safeInt(j['time']),
  );
}

/// 星标/下载量等计数显示：亿/万/k 分级，整数时去掉多余的「.0」
/// （2.6万、6.4k、1万、10k），短而完整，不被元数据行挤压截断。
String formatCount(int n) {
  if (n < 0) return '0';
  if (n < 1000) return '$n';
  final (value, unit) = switch (n) {
    >= 100000000 => (n / 100000000, '亿'),
    >= 10000 => (n / 10000, '万'),
    _ => (n / 1000, 'k'),
  };
  final text = value.toStringAsFixed(1);
  return '${text.endsWith('.0') ? text.substring(0, text.length - 2) : text}$unit';
}

String formatBytes(int bytes) {
  if (bytes < 0) return '0 B';
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / 1073741824).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}
