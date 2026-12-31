// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 推荐算法 v2.2 薄适配层：Repo -> RecoItem、资产名解析
/// 大小/架构、有效曝光判定、预翻译预算。算法逻辑在
/// recommendation_v2.dart（支线原样合并，不改逻辑）；
/// 本文件只补主源码能拿到的真实字段，拿不到的传
/// null/空按“未知”处理，绝不冒充已知。
library;

import 'models.dart';
import 'recommendation_v2.dart';
import 'tag_taxonomy.dart';

/// 资产名里的架构标记（APK 分包命名常见写法）。
const _archMarkers = <String, List<String>>{
  'arm64-v8a': ['arm64-v8a', 'arm64_v8a', 'aarch64', 'arm64'],
  'armeabi-v7a': ['armeabi-v7a', 'armeabi_v7a', 'arm-v7', 'armv7'],
  'x86_64': ['x86_64', 'x86-64', 'amd64'],
  'x86': ['x86'],
};

/// 从 Release 资产名解析架构集合；无标记返回空（未知）。
Set<String> architecturesFromAssetNames(Iterable<String> names) {
  final out = <String>{};
  for (final name in names) {
    final lower = name.toLowerCase();
    if (!lower.endsWith('.apk')) continue;
    // 先匹配长标记，避免 x86 吞掉 x86_64、arm64 重复命中。
    var matched = false;
    for (final entry in _archMarkers.entries) {
      if (entry.value.any(lower.contains)) {
        out.add(entry.key);
        matched = true;
        break;
      }
    }
    if (!matched &&
        (lower.contains('universal') || lower.contains('all-arch'))) {
      out.addAll(_archMarkers.keys);
    }
  }
  return out;
}

/// 代表性包大小：优先 universal 包，否则最小 APK
/// （用户实际只下自己架构那一个）；无 APK 资产返回 null。
int? apkSizeFromAssets(Iterable<ReleaseAsset> assets) {
  final apks = assets.where((a) => a.isApk && a.size > 0).toList();
  if (apks.isEmpty) return null;
  // 要下载的安装包大小：系统架构包优先（arm64），
  // 其次 universal，最后最小包。
  for (final key in ['arm64', 'universal', 'all-arch']) {
    for (final a in apks) {
      if (a.name.toLowerCase().contains(key)) return a.size;
    }
  }
  apks.sort((a, b) => a.size.compareTo(b.size));
  return apks.first.size;
}

bool _hasTopic(Repo repo, Set<String> keys) =>
    repo.topics.any((t) => keys.contains(t.toLowerCase()));

bool _hasCjk(String text) => text.runes.any(
  (r) => (r >= 0x4E00 && r <= 0x9FFF) || (r >= 0x3400 && r <= 0x4DBF),
);

/// Repo -> RecoItem。能补的字段：
/// - 基础：fullName/owner/language/topics/stars/forks/
///   downloadCount/pushedAt/latestDate/installer/isFork/
///   description/license/openIssues/createdAt
/// - packageName/sizeBytes/architectures：调用方从识别库/
///   已装关联/Release 资产解析后传入（见 state 的
///   recoItemFor 与资产提示缓存）
/// - hasChinese/requiresRoot/hasAds/requiresGms/
///   tabletAdapted：仅话题/简介有明确证据才给 true/false，
///   否则 null（未知降权标注，不冒充）
/// - v2.2：archived/openIssues 真实传入；updateSizeBytes
///   用已知 APK 大小（典型更新包）；trustSignals 只填有
///   话题证据的 hasAdSdk/requiresAccount，两者都未知时
///   整体 null（未知不罚）；permissionCount/
///   updateCadenceDays/backgroundResident/complexity
///   主源码暂无可靠来源：留 null 未知不罚。
/// - minSdk/manifestSignals 等主源码暂无可靠来源：留空。
RecoItem recoItemOf(
  Repo repo, {
  String packageName = '',
  int? sizeBytes,
  Set<String> architectures = const {},
  String recognizedSubcategory = '',
  DateTime? fetchedAt,
}) {
  final hasChinese =
      _hasTopic(repo, const {'chinese', 'zh-cn', 'zh', '中文'}) ||
          _hasCjk(repo.description)
      ? true
      : null;
  final requiresRoot =
      _hasTopic(repo, const {
        'root',
        'magisk',
        'root-required',
        'requires-root',
      })
      ? true
      : null;
  final bool? hasAds = _hasTopic(repo, const {'ad-free', 'no-ads', 'ads-free'})
      ? false
      : _hasTopic(repo, const {'ads', 'ad-supported', 'advertising'})
      ? true
      : null;
  final bool? requiresGms =
      _hasTopic(repo, const {'no-gms', 'microg', 'degoogled'})
      ? false
      : _hasTopic(repo, const {'gms', 'google-play-services'})
      ? true
      : null;
  final tabletAdapted = _hasTopic(repo, const {'tablet', 'tablet-ui'})
      ? true
      : null;
  final bool? requiresAccount =
      _hasTopic(repo, const {
        'requires-account',
        'account-required',
        'login-required',
      })
      ? true
      : _hasTopic(repo, const {'no-account', 'no-login', 'account-free'})
      ? false
      : null;
  final trustSignals = (hasAds == null && requiresAccount == null)
      ? null
      : RecoTrustSignals(hasAdSdk: hasAds, requiresAccount: requiresAccount);
  return RecoItem(
    fullName: repo.fullName,
    owner: repo.ownerLogin.isNotEmpty ? repo.ownerLogin : repo.owner,
    language: repo.language,
    topics: repo.topics,
    stars: repo.stars,
    forks: repo.forks,
    downloadCount: repo.downloadCount,
    pushedAt: DateTime.tryParse(repo.pushedAt),
    latestDate: DateTime.tryParse(repo.latestDate),
    hasAndroidInstaller: repo.hasAndroidInstaller,
    installerUnknown: repo.installerUnknown,
    isFork: repo.isFork,
    description: repo.description,
    licenseName: repo.licenseName,
    packageName: packageName,
    sizeBytes: sizeBytes,
    architectures: architectures,
    requiresRoot: requiresRoot,
    requiresGms: requiresGms,
    hasChinese: hasChinese,
    hasAds: hasAds,
    tabletAdapted: tabletAdapted,
    createdAt: DateTime.tryParse(repo.createdAt),
    recognizedSubcategory: recognizedSubcategory,
    dataFetchedAt: fetchedAt,
    archived: repo.archived,
    openIssues: repo.openIssues,
    trustSignals: trustSignals,
    updateSizeBytes: sizeBytes,
  );
}

/// 有效曝光：可视比例 ≥50% 且停留 ≥800ms（merge-guide 口径）。
bool isEffectiveImpression({
  required double visibleRatio,
  required int dwellMs,
}) => visibleRatio >= 0.5 && dwellMs >= 800;

/// 预翻译量（条）：随预加载档位给足——预加载到的发现/搜索/
/// 详情预取/推荐卡简介与理由都提前翻；慢网/计费降一档量，
/// 关闭档为 0。档位本身已含自动降级时不要重复降。
int pretranslateLimitForTier(int tier, {bool slowNetwork = false}) {
  var t = tier.clamp(0, 5);
  if (slowNetwork && t > 0) t -= 1;
  return switch (t) {
    1 => 24,
    2 => 96,
    3 => 288,
    4 => 576,
    5 => 1152,
    _ => 0,
  };
}

/// 说明文档截图/预览图提取：Markdown 图片 + <img src>，
/// 过滤徽章/CI/SVG，相对路径解析到 raw HEAD，
/// 含 screenshot/preview/demo 的优先，最多 4 张。
List<String> readmeScreenshotUrls(String markdown, Repo repo) {
  if (markdown.trim().isEmpty) return const [];
  final urls = <String>[];
  final mdImage = RegExp(r'!\[[^\]]*\]\(([^)\s]+)');
  final htmlImage = RegExp(r'''<img[^>]+src=["']([^"']+)["']''');
  for (final m in mdImage.allMatches(markdown)) {
    urls.add(m.group(1)!);
  }
  for (final m in htmlImage.allMatches(markdown)) {
    urls.add(m.group(1)!);
  }
  const badgeMarkers = [
    'shields.io',
    'badge',
    'codecov',
    'coveralls',
    'travis',
    'circleci',
    'actions/workflows',
    'star-history',
    'visitor',
    'wakatime',
    'sonar',
    '.svg',
  ];
  String? resolve(String raw) {
    var url = raw.trim();
    if (url.startsWith('<') && url.endsWith('>')) {
      url = url.substring(1, url.length - 1);
    }
    if (url.isEmpty || url.startsWith('data:')) return null;
    final lower = url.toLowerCase();
    if (badgeMarkers.any(lower.contains)) return null;
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      // github.com/.../blob/... 图片页转 raw 直链。
      final blob = RegExp(r'^https://github\.com/([^/]+)/([^/]+)/blob/(.+)$')
          .firstMatch(url);
      if (blob != null) {
        return 'https://raw.githubusercontent.com/${blob.group(1)}/${blob.group(2)}/${blob.group(3)}';
      }
      return url;
    }
    final path = url
        .replaceFirst(RegExp(r'^\./'), '')
        .replaceFirst(RegExp(r'^/'), '');
    if (path.isEmpty || path.contains('..')) return null;
    return 'https://raw.githubusercontent.com/${repo.owner}/${repo.repoName}/HEAD/$path';
  }

  final resolved = <String>[];
  for (final raw in urls) {
    final url = resolve(raw);
    if (url != null && !resolved.contains(url)) resolved.add(url);
  }
  int rank(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('screenshot') || lower.contains('screen-shot')) {
      return 0;
    }
    if (lower.contains('preview') || lower.contains('demo')) return 1;
    if (lower.contains('screen') || lower.contains('capture')) return 2;
    return 3;
  }

  resolved.sort((a, b) => rank(a).compareTo(rank(b)));
  return resolved.take(4).toList();
}

/// 搜索词 -> 功能子类集合（searchIntent 埋点用）：只认类别词，
/// 普通软件名/关键词不命中不记，避免把搜某个软件误当类别兴趣。
/// 命中来源：英文 topic/同义词归一、子类中文名、大类中文
/// 搜索词（命中大类时展开其全部子类，解除满足压制口径一致）。
Set<String> searchCategoriesForQuery(String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const {};
  final out = <String>{};
  // 英文/拼音词元逐个归一（连字符词组先整体试，再拆词）。
  for (final token in q.split(RegExp(r'[\s,，/]+'))) {
    if (token.isEmpty) continue;
    final sub = dispositionOf(token).subcategory ?? normalizeTopic(token);
    if (sub != null) out.add(sub);
  }
  // 中文：子类名/大类搜索词子串命中（长词优先防短词误吞）。
  for (final cat in tagCategories) {
    for (final sub in cat.subcategories) {
      if (sub.zhName.length >= 2 && q.contains(sub.zhName)) {
        out.add(sub.id);
      }
    }
    if (cat.searchTerms.any((t) => t.length >= 2 && q.contains(t)) ||
        (cat.zhName.length >= 2 && q.contains(cat.zhName))) {
      out.addAll(cat.subcategories.map((e) => e.id));
    }
  }
  return out;
}
