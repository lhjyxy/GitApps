// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 数据模型。字段对应上游 komi-store 后端 DTO（api.github-store.org/v1），
/// 解析为本工程自写实现；上游登录/Token 转发已按定版砍掉，只匿名只读。
library;

import 'l10n.dart';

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
    this.isFork,
    this.archived,
    this.presentFields = const {},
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

  /// GitHub 直连条目无安装包字段：未知，筛选时须核实 Release 后才保留。
  final bool installerUnknown;

  /// 是否别人的分支（fork）：true 是分支、false 本身就是主仓库、
  /// null 未知（后端条目常不给此字段，详情页再向 GitHub 核实）。
  /// 主仓库不显示「主仓库与其他派生」入口（lhj 定版），
  /// 未知时也不先显示，核实为 fork 才出现，不冒充。
  final bool? isFork;

  /// 仓库是否已归档（GitHub archived）：true 已归档、
  /// false 正常维护、null 接口没给未知。推荐 v2.2 生命周期
  /// 判定用，未知不罚不冒充。
  final bool? archived;

  /// GitHub 响应中明确出现的字段名（字段存在但值为 0/null/空
  /// 也算出现）。详情合并据此区分「真 0/真空」与「字段缺失」，
  /// 缺失才回退后端旧值（审查 BUG-005）。
  final Set<String> presentFields;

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
    bool? isFork,
    bool? archived,
    String? licenseName,
    String? language,
    List<String>? topics,
    String? defaultBranch,
    String? updatedAt,
    String? pushedAt,
    int? openIssues,
    String? homepage,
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
    licenseName: licenseName ?? this.licenseName,
    language: language ?? this.language,
    topics: topics ?? this.topics,
    latestTag: latestTag ?? this.latestTag,
    latestDate: latestDate ?? this.latestDate,
    downloadCount: downloadCount ?? this.downloadCount,
    defaultBranch: defaultBranch ?? this.defaultBranch,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    pushedAt: pushedAt ?? this.pushedAt,
    openIssues: openIssues ?? this.openIssues,
    homepage: homepage ?? this.homepage,
    hasAndroidInstaller: hasAndroidInstaller ?? this.hasAndroidInstaller,
    installerUnknown: installerUnknown ?? this.installerUnknown,
    isFork: isFork ?? this.isFork,
    archived: archived ?? this.archived,
    presentFields: presentFields,
  );

  /// 字段级 diff：刷新时内容未变的行复用旧对象，原地不重建。
  bool sameContent(Repo o) =>
      id == o.id &&
      fullName == o.fullName &&
      description == o.description &&
      ownerLogin == o.ownerLogin &&
      ownerAvatar == o.ownerAvatar &&
      htmlUrl == o.htmlUrl &&
      stars == o.stars &&
      forks == o.forks &&
      name == o.name &&
      licenseName == o.licenseName &&
      latestTag == o.latestTag &&
      latestDate == o.latestDate &&
      downloadCount == o.downloadCount &&
      language == o.language &&
      topics.length == o.topics.length &&
      topics.every(o.topics.contains) &&
      defaultBranch == o.defaultBranch &&
      createdAt == o.createdAt &&
      updatedAt == o.updatedAt &&
      pushedAt == o.pushedAt &&
      openIssues == o.openIssues &&
      homepage == o.homepage &&
      hasAndroidInstaller == o.hasAndroidInstaller &&
      installerUnknown == o.installerUnknown &&
      isFork == o.isFork &&
      archived == o.archived;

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
    'isFork': isFork,
    'archived': archived,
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
    isFork: j['isFork'] is bool ? safeBool(j['isFork']) : null,
    archived: j['archived'] is bool ? safeBool(j['archived']) : null,
  );
}

class ReleaseAsset {
  const ReleaseAsset({
    required this.name,
    required this.size,
    required this.url,
    this.contentType = '',
    this.digest = '',
    this.downloadCount = 0,
    this.updatedAt = '',
  });

  final String name;
  final int size;
  final String url;
  final String contentType;

  /// GitHub asset download_count（后端同名字段亦可）；缺失为 0，
  /// 识别候选补拉时汇总作下载量下限，不拿缺失冒充真实为零展示。
  final int downloadCount;

  /// GitHub asset digest（如 sha256:abc…），有则下载后强校验。
  final String digest;

  /// GitHub asset updated_at（后端同名字段亦可）：同名
  /// 重发热修复时资产更新时间变化，与 digest/size 一起
  /// 作资产身份比对（找茬 P1-5）；接口不给时为空，
  /// 不拿缺失冒充未变更。
  final String updatedAt;

  bool get isApk => name.toLowerCase().endsWith('.apk');
}

/// 资产原始下载直链：只认 http(s) 的 browser_download_url 原样，
/// 不做镜像改写、不拼 Token；无有效直链返回空，界面不显示复制入口。
String assetDirectLink(ReleaseAsset asset) {
  final url = asset.url.trim();
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    return '';
  }
  return url;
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
    this.region = '',
    this.note = '',
    this.supportsSearch = true,
    this.supportsDownload = true,
    this.defaultEnabled = true,
  });

  final String id;
  final String name;
  final String urlTemplate;
  final String type;
  final String status;

  /// 适配地区与小字备注（设置镜像优先级逐项展示）。
  final String region;
  final String note;
  final bool supportsSearch;
  final bool supportsDownload;
  final bool defaultEnabled;

  /// 模板占位符：{url} 完整地址、{urlWithoutScheme} 去协议、
  /// {path} 仅路径+查询（整站镜像）、{apiPath} 去 api.github.com 前缀
  /// （API 专用代理）；无占位符时直接拼接。
  String apply(String url) {
    if (!urlTemplate.contains('{')) return '$urlTemplate$url';
    final uri = Uri.tryParse(url);
    final path = uri == null
        ? ''
        : '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
    final apiPath = url.startsWith('https://api.github.com/')
        ? url.substring('https://api.github.com/'.length)
        : path.replaceFirst('/', '');
    return urlTemplate
        .replaceAll(
          '{urlWithoutScheme}',
          url.replaceFirst(RegExp(r'^https?://'), ''),
        )
        .replaceAll('{apiPath}', apiPath)
        .replaceAll('{path}', path)
        .replaceAll('{url}', url);
  }

  Mirror copyWith({String? status, String? type}) => Mirror(
    id: id,
    name: name,
    urlTemplate: urlTemplate,
    type: type ?? this.type,
    status: status ?? this.status,
    region: region,
    note: note,
    supportsSearch: supportsSearch,
    supportsDownload: supportsDownload,
    defaultEnabled: defaultEnabled,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'urlTemplate': urlTemplate,
    'type': type,
    'status': status,
    'region': region,
    'note': note,
    'supportsSearch': supportsSearch,
    'supportsDownload': supportsDownload,
    'defaultEnabled': defaultEnabled,
  };

  static Mirror fromJson(Map<String, dynamic> j) => Mirror(
    id: (safeStr(j['id']).isEmpty ? '' : safeStr(j['id'])),
    name: (safeStr(j['name']).isEmpty ? '' : safeStr(j['name'])),
    urlTemplate: (safeStr(j['urlTemplate']).isEmpty
        ? ''
        : safeStr(j['urlTemplate'])),
    type: (safeStr(j['type']).isEmpty ? '' : safeStr(j['type'])),
    status: (safeStr(j['status']).isEmpty ? '' : safeStr(j['status'])),
    region: safeStr(j['region']),
    note: safeStr(j['note']),
    supportsSearch: j['supportsSearch'] is bool
        ? safeBool(j['supportsSearch'])
        : true,
    supportsDownload: j['supportsDownload'] is bool
        ? safeBool(j['supportsDownload'])
        : true,
    defaultEnabled: j['defaultEnabled'] is bool
        ? safeBool(j['defaultEnabled'])
        : true,
  );
}

class InstalledApp {
  const InstalledApp({
    required this.label,
    required this.packageName,
    this.versionName = '',
    this.versionCode = 0,
    this.signingFingerprint = '',
    this.signingFingerprints = const [],
    this.installerKind = 'unknown',
    this.manifestHint = '',
    this.manifestHints = const [],
    this.lastUpdateTime = 0,
    this.isSystemApp = false,
  });

  final String label;
  final String packageName;
  final String versionName;
  final int versionCode;

  /// 签名证书 SHA-256 指纹（冒号分隔大写），自动识别匹配用。
  final String signingFingerprint;

  /// 全部签名指纹（全部 signers+轮换历史）：配对校验用，
  /// 指纹绝不能单独自动关联，必须配包名（komi #1369）。
  final List<String> signingFingerprints;

  /// 安装来源 wire 值（上游 InstallerKind 口径），自动识别匹配用。
  final String installerKind;

  /// manifest meta-data 里的仓库提示（github/repo/update 相关键值）。
  final String manifestHint;

  /// manifest 全量扫描弱档线索（任意键/组件级 GitHub URL）：
  /// 只作待确认候选，防 SDK 合并 manifest 误关联，不自动。
  final List<String> manifestHints;

  /// 最近安装/更新时间（毫秒），回前台优先识别最近安装。
  final int lastUpdateTime;

  /// 系统预装应用（FLAG_SYSTEM 或更新版系统应用）。
  final bool isSystemApp;
}

/// 自动识别候选仓库（上游 external-match / 搜索引擎召回）。
/// 除置信度/星标/简介外带下载量、最新与历史版本、Release 名称与
/// 下载资产文件名，供关联列表辅助判断与「版本+下载详情名称」强判定；
/// 后端常不给这些字段，识别时对靠前候选补拉仓库/Release 填充，
/// 补不到保持空/0 如实不展示，绝不编造。旧 JSON 缺字段兼容为空/0。
class MatchCandidate {
  const MatchCandidate({
    required this.owner,
    required this.repo,
    required this.confidence,
    this.source = '',
    this.stars = 0,
    this.description = '',
    this.downloads = 0,
    this.latestTag = '',
    this.historyTags = const [],
    this.releaseNames = const [],
    this.assetNames = const [],
  });

  final String owner;
  final String repo;
  final double confidence;
  final String source;
  final int stars;
  final String description;

  /// 下载量（后端 downloadCount 与 Release 资产 download_count
  /// 汇总取大者）；0 表示未知或真实为零，界面只在 >0 时展示。
  final int downloads;

  /// 最新 Release tag（仓库 latestReleaseTag 或 Release 列表首项）。
  final String latestTag;

  /// 历史 Release tag（新→旧，去重封顶 20，含最新）。
  final List<String> historyTags;

  /// 历史 Release 名称（下载详情页标题，去重封顶 20）。
  final List<String> releaseNames;

  /// 历史下载资产文件名（APK 优先，去重封顶 40）。
  final List<String> assetNames;

  String get fullName => '$owner/$repo';

  MatchCandidate copyWith({
    double? confidence,
    String? source,
    int? stars,
    String? description,
    int? downloads,
    String? latestTag,
    List<String>? historyTags,
    List<String>? releaseNames,
    List<String>? assetNames,
  }) => MatchCandidate(
    owner: owner,
    repo: repo,
    confidence: confidence ?? this.confidence,
    source: source ?? this.source,
    stars: stars ?? this.stars,
    description: description ?? this.description,
    downloads: downloads ?? this.downloads,
    latestTag: latestTag ?? this.latestTag,
    historyTags: historyTags ?? this.historyTags,
    releaseNames: releaseNames ?? this.releaseNames,
    assetNames: assetNames ?? this.assetNames,
  );

  Map<String, Object?> toJson() => {
    'owner': owner,
    'repo': repo,
    'confidence': confidence,
    'source': source,
    'stars': stars,
    'description': description,
    'downloads': downloads,
    'latestTag': latestTag,
    'historyTags': historyTags,
    'releaseNames': releaseNames,
    'assetNames': assetNames,
  };

  static MatchCandidate fromJson(Map<String, dynamic> j) => MatchCandidate(
    owner: safeStr(j['owner']),
    repo: safeStr(j['repo']),
    confidence: safeDouble(j['confidence']),
    source: safeStr(j['source']),
    stars: safeInt(j['stars']),
    description: safeStr(j['description']),
    // 兼容后端/旧备份可能用的下载量键名，取到哪个用哪个。
    downloads: safeInt(
      j['downloads'] ?? j['downloadCount'] ?? j['download_count'],
    ),
    latestTag: safeStr(
      j['latestTag'] ?? j['latestReleaseTag'] ?? j['latest_tag'],
    ),
    historyTags: safeStrList(j['historyTags'] ?? j['releaseTags'] ?? j['tags'])
        .take(20)
        .toList(),
    releaseNames: safeStrList(j['releaseNames']).take(20).toList(),
    assetNames: safeStrList(j['assetNames']).take(40).toList(),
  );
}

/// 自动识别结果（持久化缓存）。
/// status：auto 高置信自动关联 / confirmed 用户确认 / pending 待用户确认 /
/// skipped 用户跳过确认（不是解除，仍可手动关联；GitApps 自身不认
/// skipped，确定性关联自家仓库）/ none 未识别 /
/// unlinked 用户解除（不再自动认回，手动重新识别才再试）。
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
  // 简体万/亿、繁體萬/億，其余语种 k/M/B。
  final (value, unit) = switch (L10n.effective) {
    'zh' => switch (n) {
      >= 100000000 => (n / 100000000, '亿'),
      >= 10000 => (n / 10000, '万'),
      _ => (n / 1000, 'k'),
    },
    'zh-TW' => switch (n) {
      >= 100000000 => (n / 100000000, '億'),
      >= 10000 => (n / 10000, '萬'),
      _ => (n / 1000, 'k'),
    },
    _ => switch (n) {
      >= 1000000000 => (n / 1000000000, 'B'),
      >= 1000000 => (n / 1000000, 'M'),
      _ => (n / 1000, 'k'),
    },
  };
  var text = value.toStringAsFixed(1);
  // 999950 → 1000.0k 不规范：进位到下一档（1M/100万）。
  if (text == '1000.0' && unit == 'k') {
    return L10n.effective.startsWith('zh') ? '100万' : '1M';
  }
  if (text == '10000.0' && (unit == '万' || unit == '萬')) {
    return unit == '万' ? '1亿' : '1億';
  }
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
