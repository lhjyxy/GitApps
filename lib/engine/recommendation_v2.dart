// GitApps · 推荐算法 v2.2（纯 Dart，只依赖 dart:math；v2.1 核心 + v2.2 增量层）
// v2.1 supersede v2 参数：软件更图新鲜——探索提高、衰减加快、
// 多样性下限/熵守卫、长期使用按类别常态归一、分数识别置信度。
//
// 合并适配（主聊天照此写一个薄适配层即可，不要改本文件逻辑）：
//   RecoItem(
//     fullName: repo.fullName, owner: repo.ownerLogin,
//     language: repo.language, topics: repo.topics, stars: repo.stars,
//     forks: repo.forks, downloadCount: repo.downloadCount,
//     pushedAt: DateTime.tryParse(repo.pushedAt),
//     latestDate: DateTime.tryParse(repo.latestDate),
//     hasAndroidInstaller: repo.hasAndroidInstaller,
//     installerUnknown: repo.installerUnknown, isFork: repo.isFork,
//     description: repo.description, licenseName: repo.licenseName,
//   )
// 画像只存本机：RecoProfile.toMap()/fromMap() 给出可 JSON 编码的 Map，
// 由主源码用现有设置存储落盘；不外发。可查看/关闭/清除见 merge-guide.md。
//
// 设计依据：docs/behavior-and-algorithm-v2.md
// 核心区别于短视频：软件有“需求满足”状态——装了同类并长期用，
// 应大幅减少同类替代品、转推互补类，而不是越推越多同类。
library;

import 'dart:math' as math;

import 'tag_taxonomy.dart';

// ---------------------------------------------------------------- 配置

/// 全部可调参数集中于此，默认值按行为文档。调参只改这里。
class RecoConfig {
  const RecoConfig({
    this.shortHalfLifeDays = 3,
    this.longHalfLifeDays = 30,
    this.negativeHalfLifeDays = 30,
    this.categoryCap = 6,
    this.categoryFloor = -6,
    this.itemCap = 10,
    this.itemFloor = -10,
    this.authorCap = 8,
    this.authorFloor = -10,
    this.languageCap = 4,
    this.languageFloor = -4,
    this.marginalDecay = 0.6,
    this.satisfactionSuppression = 0.85,
    this.collectorThreshold = 3,
    this.collectorSatisfactionCap = 0.5,
    this.sameCategorySimilarity = 0.5,
    this.homeWindow = 20,
    this.homeSameCategoryMax = 3,
    this.homeSatisfiedMax = 1,
    this.relatedWindow = 10,
    this.relatedSameCategoryMax = 3,
    this.relatedSatisfiedMax = 1,
    this.maxConsecutiveSameCategory = 2,
    this.exploreEveryCold = 3, // 兼容旧接口，实际按 exploreRatio 调度
    this.exploreEveryNormal = 4,
    this.exploreEveryMature = 4,
    this.exploreRatioCold = 0.40,
    this.exploreRatioNormal = 0.30,
    this.exploreRatioMature = 0.25,
    this.exploreRatioPurpose = 0.10,
    this.exploreRatioFloor = 0.15,
    this.minCategoriesTop20 = 8,
    this.maxAuthorTop20 = 2,
    this.top3CategoryShareCap = 0.60,
    this.categoryRotationDays = 3,
    this.categoryCooldownDays = 2,
    this.longTermSubstituteFactor = 0.1,
    this.longTermComplementFactor = 1.4,
    this.mmrLambda = 0.75,
    this.wRelevance = 0.40,
    this.wQuality = 0.25,
    this.wFreshness = 0.10,
    this.wInstallable = 0.10,
    this.wExplore = 0.10,
    this.wComplement = 0.05,
    this.complementBoost = 0.15,
    this.batchThreshold = 5,
    this.batchFactor = 0.3,
    this.professionalThreshold = 0.6,
    this.hobbyistThreshold = 0.35,
    this.professionalSatisfactionCap = 0.25,
    this.professionalRelatedMax = 4,
    this.professionalHomeMax = 5,
    this.dissatisfiedRelatedMax = 2,
    this.dissatisfiedHomeMax = 2,
    this.dissatisfiedQualityGate = 0.6,
    this.reviewerCategoryPenaltyFactor = 0.3,
    this.maxCandidates = 500,
    this.dailyImpressionCap = 3,
    this.weeklyImpressionCap = 7,
    this.unknownCompatibilityFactor = 0.92,
    this.mobileLargePackageBytes = 50 * 1024 * 1024,
  });

  final double shortHalfLifeDays;
  final double longHalfLifeDays;
  final double negativeHalfLifeDays;
  final double categoryCap, categoryFloor;
  final double itemCap, itemFloor;
  final double authorCap, authorFloor;
  final double languageCap, languageFloor;

  /// 同类第 n 次正加分乘 marginalDecay^(n-1)，防正分霸榜。
  final double marginalDecay;

  /// 满足度 S 时同类替代品乘 (1 - satisfactionSuppression*S)。
  final double satisfactionSuppression;
  final int collectorThreshold;
  final double collectorSatisfactionCap;
  final double sameCategorySimilarity;
  final int homeWindow, homeSameCategoryMax, homeSatisfiedMax;
  final int relatedWindow, relatedSameCategoryMax, relatedSatisfiedMax;
  final int maxConsecutiveSameCategory;
  final int exploreEveryCold, exploreEveryNormal, exploreEveryMature;
  final double exploreRatioCold, exploreRatioNormal;
  final double exploreRatioMature, exploreRatioPurpose, exploreRatioFloor;
  final int minCategoriesTop20, maxAuthorTop20;
  final double top3CategoryShareCap;
  final int categoryRotationDays, categoryCooldownDays;
  final double longTermSubstituteFactor, longTermComplementFactor;
  final double mmrLambda;
  final double wRelevance, wQuality, wFreshness;
  final double wInstallable, wExplore, wComplement;
  final double complementBoost;

  /// 批量安装/卸载（恢复备份、腾空间）整批打折。
  final int batchThreshold;
  final double batchFactor;

  /// 专业用户判定（按类别）：专业分阈值与配额，见文档第八节。
  final double professionalThreshold;
  final double hobbyistThreshold;
  final double professionalSatisfactionCap;
  final int professionalRelatedMax;
  final int professionalHomeMax;
  final int dissatisfiedRelatedMax;
  final int dissatisfiedHomeMax;
  final double dissatisfiedQualityGate;
  final double reviewerCategoryPenaltyFactor;

  /// P0：性能预算与曝光频控、兼容性未知降权、流量大包门槛。
  final int maxCandidates;
  final int dailyImpressionCap;
  final int weeklyImpressionCap;
  final double unknownCompatibilityFactor;
  final int mobileLargePackageBytes;
}

/// A 类：按类别的用户状态（文档第十节 A1-A15）。
enum RecoCategoryState {
  a1Unknown,
  a2Interested,
  a3Shopping,
  a4Satisfied,
  a5Hobbyist,
  a6Professional,
  a7Reviewer,
  a8Dissatisfied,
  a9LeftAfterUse,
  a10DormantInstalled,
  a11Returning,
  a12Disliked,
  a13Blocked,
  a14Sensitive,
  a15FullOfSameCategory,
}

class RecoStateParams {
  const RecoStateParams({
    required this.coefficient,
    required this.quotaPer10,
    required this.homeQuota,
    required this.exploreRatio,
    required this.qualityGate,
    required this.negativeFactor,
  });
  final double coefficient;
  final int quotaPer10;
  final int homeQuota;
  final double exploreRatio;
  final double qualityGate;
  final double negativeFactor;
}

/// A1-A15 配置表，与文档第十节逐项一致（A14 为叠加标记，
/// 实际参数取其底层状态，见 effectiveStateParamsFor）。
const Map<RecoCategoryState, RecoStateParams> recoStateTable = {
  RecoCategoryState.a1Unknown: RecoStateParams(
    coefficient: 1.0,
    quotaPer10: 2,
    homeQuota: 3,
    exploreRatio: 0.40,
    qualityGate: 0.30,
    negativeFactor: 1.0,
  ),
  RecoCategoryState.a2Interested: RecoStateParams(
    coefficient: 1.3,
    quotaPer10: 3,
    homeQuota: 4,
    exploreRatio: 0.30,
    qualityGate: 0.30,
    negativeFactor: 0.8,
  ),
  RecoCategoryState.a3Shopping: RecoStateParams(
    coefficient: 1.5,
    quotaPer10: 3,
    homeQuota: 5,
    exploreRatio: 0.10,
    qualityGate: 0.50,
    negativeFactor: 0.8,
  ),
  RecoCategoryState.a4Satisfied: RecoStateParams(
    coefficient: 0.15,
    quotaPer10: 1,
    homeQuota: 1,
    exploreRatio: 0.30,
    qualityGate: 0.80,
    negativeFactor: 1.0,
  ),
  RecoCategoryState.a5Hobbyist: RecoStateParams(
    coefficient: 0.6,
    quotaPer10: 3,
    homeQuota: 4,
    exploreRatio: 0.25,
    qualityGate: 0.50,
    negativeFactor: 0.9,
  ),
  RecoCategoryState.a6Professional: RecoStateParams(
    coefficient: 1.2,
    quotaPer10: 4,
    homeQuota: 5,
    exploreRatio: 0.25,
    qualityGate: 0.50,
    negativeFactor: 0.7,
  ),
  RecoCategoryState.a7Reviewer: RecoStateParams(
    coefficient: 1.1,
    quotaPer10: 4,
    homeQuota: 5,
    exploreRatio: 0.30,
    qualityGate: 0.45,
    negativeFactor: 0.3,
  ),
  RecoCategoryState.a8Dissatisfied: RecoStateParams(
    coefficient: 0.5,
    quotaPer10: 2,
    homeQuota: 2,
    exploreRatio: 0.15,
    qualityGate: 0.65,
    negativeFactor: 1.3,
  ),
  RecoCategoryState.a9LeftAfterUse: RecoStateParams(
    coefficient: 0.4,
    quotaPer10: 1,
    homeQuota: 2,
    exploreRatio: 0.30,
    qualityGate: 0.50,
    negativeFactor: 0.6,
  ),
  RecoCategoryState.a10DormantInstalled: RecoStateParams(
    coefficient: 0.7,
    quotaPer10: 2,
    homeQuota: 3,
    exploreRatio: 0.25,
    qualityGate: 0.50,
    negativeFactor: 0.8,
  ),
  RecoCategoryState.a11Returning: RecoStateParams(
    coefficient: 1.4,
    quotaPer10: 3,
    homeQuota: 4,
    exploreRatio: 0.30,
    qualityGate: 0.50,
    negativeFactor: 0.7,
  ),
  RecoCategoryState.a12Disliked: RecoStateParams(
    coefficient: 0.5,
    quotaPer10: 1,
    homeQuota: 2,
    exploreRatio: 0.30,
    qualityGate: 0.50,
    negativeFactor: 1.0,
  ),
  RecoCategoryState.a13Blocked: RecoStateParams(
    coefficient: 0,
    quotaPer10: 0,
    homeQuota: 0,
    exploreRatio: 0,
    qualityGate: 1,
    negativeFactor: 1.0,
  ),
  RecoCategoryState.a14Sensitive: RecoStateParams(
    coefficient: 1.0,
    quotaPer10: 2,
    homeQuota: 3,
    exploreRatio: 0.20,
    qualityGate: 0.30,
    negativeFactor: 1.0,
  ),
  RecoCategoryState.a15FullOfSameCategory: RecoStateParams(
    coefficient: 0.8,
    quotaPer10: 3,
    homeQuota: 4,
    exploreRatio: 0.25,
    qualityGate: 0.75,
    negativeFactor: 0.7,
  ),
};

/// C 类：会话情境（当次有效，不进长期画像）。
enum RecoSessionContext {
  normal,
  exactSearch,
  categorySearch,
  home,
  related,
  justInstalled,
  justUninstalled,
  comparing,
  urgent,
  idleBrowsing,
  mobileNetwork,
  afterStorageCleanup,
  batchRestore,
  lateNight,
}

/// D 类：与单个软件的关系状态及系数（文档第十节 D1-D14）。
enum RecoItemRelation {
  d1Unseen,
  d2ExposedNoClick,
  d3ExposedManyNoClick,
  d4ViewedNoDownload,
  d5LongViewNoDownload,
  d6Starred,
  d7DownloadedNotInstalled,
  d8InstalledActive,
  d9InstalledDormant,
  d10SecUninstalled,
  d11LeftAfterLongUse,
  d12ReinstalledRetained,
  d13NotInterested,
  d14Shared,
}

const Map<RecoItemRelation, double> recoRelationTable = {
  RecoItemRelation.d1Unseen: 1.0,
  RecoItemRelation.d2ExposedNoClick: 0.9,
  RecoItemRelation.d3ExposedManyNoClick: 0.5,
  RecoItemRelation.d4ViewedNoDownload: 0.85,
  RecoItemRelation.d5LongViewNoDownload: 0.4,
  RecoItemRelation.d6Starred: 0,
  RecoItemRelation.d7DownloadedNotInstalled: 0.3,
  RecoItemRelation.d8InstalledActive: 0,
  RecoItemRelation.d9InstalledDormant: 0,
  RecoItemRelation.d10SecUninstalled: 0,
  RecoItemRelation.d11LeftAfterLongUse: 0.2,
  RecoItemRelation.d12ReinstalledRetained: 0,
  RecoItemRelation.d13NotInterested: 0,
  RecoItemRelation.d14Shared: 0.2,
};

/// B 类：全局用户特征参数接口（B1-B15，手动/推断由主聊天填入）。
class RecoUserFeatures {
  const RecoUserFeatures({
    this.isNewUser = false,
    this.browsingType = false,
    this.purposeType = false,
    this.isDeveloper = false,
    this.minimalist = false,
    this.collector = false,
    this.privacySensitive = false,
    this.sharedDevice = false,
    this.chineseOnly = false,
    this.hasRoot = false,
    this.noGms = false,
    this.lowEndDevice = false,
    this.isTablet = false,
    this.slowNetwork = false,
    this.returningAfter30Days = false,
  });
  final bool isNewUser; // B1
  final bool browsingType; // B2
  final bool purposeType; // B3
  final bool isDeveloper; // B4
  final bool minimalist; // B5
  final bool collector; // B6
  final bool privacySensitive; // B7
  final bool sharedDevice; // B8
  final bool chineseOnly; // B9
  final bool hasRoot; // B10
  final bool noGms; // B11
  final bool lowEndDevice; // B12
  final bool isTablet; // B13
  final bool slowNetwork; // B14
  final bool returningAfter30Days; // B15

  /// 全局系数：只调相对排序，不突破硬门槛。
  double factorFor(RecoItem item) {
    var f = 1.0;
    if (chineseOnly) {
      if (item.hasChinese == true) f *= 1.4;
      if (item.hasChinese == false) f *= 0.6;
    }
    if (hasRoot && item.requiresRoot == true) f *= 1.1;
    if (!hasRoot && item.requiresRoot == true) f *= 0.2;
    if (noGms && item.requiresGms == true) f *= 0.2;
    final size = item.sizeBytes ?? 0;
    if (lowEndDevice || slowNetwork) {
      if (size > 500 * 1024 * 1024) {
        f *= 0.25;
      } else if (size > 200 * 1024 * 1024) {
        f *= 0.5;
      }
    }
    if (isTablet) {
      if (item.tabletAdapted == true) f *= 1.2;
      if (item.tabletAdapted == false) f *= 0.85;
    }
    if (isDeveloper && item.isFork == true) f *= 1.15; // fork 不一刀切
    return f;
  }

  int get quotaDelta => (collector ? 1 : 0);
  double get exploreRatioOverride => isNewUser
      ? 0.40
      : browsingType
      ? 0.35
      : purposeType
      ? 0.10
      : minimalist
      ? 0.15
      : collector
      ? 0.25
      : returningAfter30Days
      ? 0.30
      : -1;
}

enum RecoNetworkType { wifi, mobile, offline, unknown }

/// 设备上下文（主聊天从系统读取传入；未知字段留 null 不乱排除）。
class RecoDeviceContext {
  const RecoDeviceContext({
    this.sdkInt,
    this.architecture = '',
    this.hasRoot,
    this.hasGms,
    this.freeStorageBytes,
    this.network = RecoNetworkType.unknown,
  });
  final int? sdkInt;
  final String architecture;
  final bool? hasRoot;
  final bool? hasGms;
  final int? freeStorageBytes;
  final RecoNetworkType network;
}

/// 多路召回八路（GPT建议形式化）：每路独立配额，探索禁止纯随机。
enum RecoRecallSource {
  functionalNeed, // 功能需求
  categoryInterest, // 类别兴趣
  designLanguage, // 设计语言
  techStack, // 技术栈
  similarProject, // 相似项目
  popularQuality, // 热门优质
  newProject, // 新项目
  exploration, // 质量门槛内探索（非纯随机）
  // 旧名兼容（合并层可逐步迁移）
  popular,
  recentActive,
  userTopic,
  complement,
  sameAuthor,
  nicheChinese,
}

class RecoCandidate {
  const RecoCandidate(this.item, this.source);
  final RecoItem item;
  final RecoRecallSource source;
}

enum RecoNotInterestedReason {
  generic,
  alreadyHave,
  tooLarge,
  noChinese,
  dislikeAuthor,
  notNow,
  hasAds,
  requiresRoot,
  dislikeDesign,
}

/// 本机效果度量（不外发）：没有度量就没法调参/回退。
class RecoMetrics {
  int impressions = 0;
  int clicks = 0;
  int downloads = 0;
  int installs = 0;
  int retained7 = 0;
  int secUninstalls = 0;
  int exploreImpressions = 0;
  int exploreClicks = 0;
  int sameCategoryImpressions = 0;
  int newAppDiscoveries = 0;
  int crossCategoryExplorations = 0;
  int designKnownImpressions = 0;
  int exploreAccepted = 0;
  int longTermEffectiveUses = 0;
  int longTermInstalled = 0;

  double get clickRate => impressions == 0 ? 0 : clicks / impressions;
  double get downloadConversion => clicks == 0 ? 0 : downloads / clicks;
  double get retentionRate => installs == 0 ? 0 : retained7 / installs;
  double get secUninstallRate => installs == 0 ? 0 : secUninstalls / installs;
  double get exploreHitRate =>
      exploreImpressions == 0 ? 0 : exploreClicks / exploreImpressions;
  double get sameCategoryRatio =>
      impressions == 0 ? 0 : sameCategoryImpressions / impressions;
  double get newAppDiscoveryRate =>
      clicks == 0 ? 0 : newAppDiscoveries / clicks;
  double get crossCategoryExplorationRate =>
      impressions == 0 ? 0 : crossCategoryExplorations / impressions;
  double get designCoverageRate =>
      impressions == 0 ? 0 : designKnownImpressions / impressions;
  double get exploreAcceptanceRate =>
      exploreImpressions == 0 ? 0 : exploreAccepted / exploreImpressions;
  double get longTermEffectiveUseRate =>
      longTermInstalled == 0 ? 0 : longTermEffectiveUses / longTermInstalled;

  Map<String, Object?> toMap() => {
    'impressions': impressions,
    'clicks': clicks,
    'downloads': downloads,
    'installs': installs,
    'retained7': retained7,
    'secUninstalls': secUninstalls,
    'exploreImpressions': exploreImpressions,
    'exploreClicks': exploreClicks,
    'sameCategoryImpressions': sameCategoryImpressions,
    'clickRate': clickRate,
    'downloadConversion': downloadConversion,
    'retentionRate': retentionRate,
    'secUninstallRate': secUninstallRate,
    'exploreHitRate': exploreHitRate,
    'sameCategoryRatio': sameCategoryRatio,
    'newAppDiscoveryRate': newAppDiscoveryRate,
    'crossCategoryExplorationRate': crossCategoryExplorationRate,
    'designCoverageRate': designCoverageRate,
    'exploreAcceptanceRate': exploreAcceptanceRate,
    'longTermEffectiveUseRate': longTermEffectiveUseRate,
  };
}

/// 会话内顺序冻结：已曝光顺序不动，只重排未曝光尾部，防跳回/重复。
class RecoSession {
  RecoSession(List<ScoredReco> ranked)
    : frozen = List.unmodifiable(ranked),
      _exposed = {};
  final List<ScoredReco> frozen;
  final Set<String> _exposed;
  void markExposed(String fullName) => _exposed.add(fullName.toLowerCase());
  bool isExposed(String fullName) => _exposed.contains(fullName.toLowerCase());

  /// 合并新排序：已曝光保持原顺序在前，未曝光按新排序接尾部，去重。
  List<ScoredReco> merge(List<ScoredReco> reranked) {
    final head = frozen.where((r) => _exposed.contains(r.item.key)).toList();
    final headKeys = head.map((r) => r.item.key).toSet();
    final tail = reranked.where((r) => !headKeys.contains(r.item.key)).toList();
    return [...head, ...tail];
  }
}

/// 按类别判定的用户类型（同一个人不同类别可以不同）。
enum RecoCategoryUserType {
  ordinarySatisfied, // 只装1个长期用，替代品压到约5%
  ordinaryShopping, // 顺序试用同时只留1个，正常给替代品
  hobbyist, // 专业分0.35~0.6，压制减半
  professional, // 专业/收藏型，满足度封顶0.25，配额放宽
  reviewer, // 测评型，卸载类别负分打三折，配额同专业型
  dissatisfied, // 频繁秒卸没打开，同类减半+质量门槛拉高
}

class _Activity {
  _Activity(
    this.type,
    this.itemKey,
    this.categories,
    this.at, {
    this.usedBefore = false,
    this.ageMinutes,
  });
  final RecoEventType type;
  final String itemKey;
  final Set<String> categories;
  final DateTime at;
  final bool usedBefore;
  final int? ageMinutes;
}

// ---------------------------------------------------------------- 输入

/// 设计语言画像（GPT建议采纳，安卓化转译）：与功能偏好分开建模。
enum RecoDesignFeature {
  visualStyle, // minimal/material/liquidGlass/retro
  layout, // bottomTabs/drawer/topTabs/singleColumn/doubleColumn
  interaction, // gesture/button
  density, // compact/comfortable/spacious
  colorScheme, // dark/light/dynamic/customTheme
  componentSystem, // material3/material2/custom
  customization, // high/low
}

class DesignFeatureValue {
  const DesignFeatureValue(
    this.value, {
    this.confidence = 0.5,
    this.source = 'rule',
    this.extractedAt,
  });
  final String value;
  final double confidence; // 0~1，低置信只弱加分
  final String source; // topic/readme/description/framework/screenshot
  final DateTime? extractedAt;
}

/// 单个软件的设计特征集：未知特征不出现，不猜、不罚。
class RecoDesignProfile {
  const RecoDesignProfile(this.features);
  final Map<RecoDesignFeature, DesignFeatureValue> features;
  bool get isEmpty => features.isEmpty;
  String get signature {
    final v = features[RecoDesignFeature.visualStyle]?.value ?? '';
    final l = features[RecoDesignFeature.layout]?.value ?? '';
    return (v.isEmpty && l.isEmpty) ? '' : '$v|$l';
  }
}

/// 软件身份类型（GPT建议采纳）：非应用默认不进精选。
enum RecoItemKind {
  app,
  plugin,
  theme,
  librarySdk,
  fork,
  mirror,
  multiPlatformVersion,
  unknown,
}

/// 软件间关系：分别走压制/加成/关联推荐。
enum RecoRelationKind {
  substitute,
  complement,
  pluginDependency,
  forkOfOriginal,
  sameAuthor,
  unrelated,
}

/// 长期使用按类别常态归一的四种常态（v2.1）。
enum RecoUsageKind {
  duration, // 播放器/浏览器/阅读：看时长
  frequency, // 工具类：看打开频次，单次短是正常
  backgroundRetention, // 后台类：前台时长≈0，看留存/默认状态
  essentialLowFrequency, // 必备低频：验证器/密码管理器，看留存跨度
}

class RecoItem {
  const RecoItem({
    required this.fullName,
    this.owner = '',
    this.language = '',
    this.topics = const [],
    this.stars = 0,
    this.forks = 0,
    this.downloadCount = 0,
    this.pushedAt,
    this.latestDate,
    this.hasAndroidInstaller = false,
    this.installerUnknown = false,
    this.isFork,
    this.description = '',
    this.licenseName = '',
    this.packageName = '',
    this.sizeBytes,
    this.minSdk,
    this.architectures = const {},
    this.requiresRoot,
    this.requiresGms,
    this.hasChinese,
    this.hasAds,
    this.tabletAdapted,
    this.createdAt,
    this.majorUpdateAt,
    this.starGrowth30d,
    this.maintainerAbandoned,
    this.usageKindOverride,
    this.designFeatures,
    this.hasScreenshots,
    this.readmeText = '',
    this.kindOverride,
    this.identityKey = '',
    this.pluginForKey = '',
    this.forkOfKey = '',
    this.manifestSignals = const {},
    this.recognizedSubcategory = '',
    this.systemCategory = '',
    this.fdroidCategories = const [],
    this.dependencies = const [],
    this.fileStructureSignals = const [],
    this.awesomeCategories = const [],
    this.authorExpertiseCategories = const [],
    this.snapshots = const [],
    this.dataFetchedAt,
    this.archived,
    this.openIssues = 0,
    this.contributors,
    this.trustSignals,
    this.permissionCount,
    this.updateCadenceDays,
    this.updateSizeBytes,
    this.backgroundResident,
    this.complexity,
  });

  final String fullName;
  final String owner;
  final String language;
  final List<String> topics;
  final int stars;
  final int forks;
  final int downloadCount;
  final DateTime? pushedAt;
  final DateTime? latestDate;
  final bool hasAndroidInstaller;
  final bool installerUnknown;
  final bool? isFork;
  final String description;
  final String licenseName;

  /// P0 兼容性/成本/去重字段，未知用 null/空，不冒充已知。
  final String packageName;
  final int? sizeBytes;
  final int? minSdk;
  final Set<String> architectures; // 如 {'arm64-v8a'}，空=未知
  final bool? requiresRoot;
  final bool? requiresGms;
  final bool? hasChinese;
  final bool? hasAds;
  final bool? tabletAdapted;

  /// v2.1 新鲜分字段：新发布/大版本/星标增速，未知留 null。
  final DateTime? createdAt;
  final DateTime? majorUpdateAt;
  final int? starGrowth30d;

  /// 作者弃坑/久不维护（主聊天由归档/推送时间判定后传入）。
  final bool? maintainerAbandoned;
  final RecoUsageKind? usageKindOverride;
  final RecoDesignProfile? designFeatures;
  final bool? hasScreenshots;
  final String readmeText;
  final RecoItemKind? kindOverride;

  /// 统一身份键：同一软件的 fork/镜像/多平台版本共用，去重折叠。
  final String identityKey;
  final String pluginForKey;
  final String forkOfKey;

  /// 证据源字段（主聊天合并时从 Manifest/识别库/F-Droid 等填入）。
  final Set<String> manifestSignals;
  final String recognizedSubcategory;
  final String systemCategory;
  final List<String> fdroidCategories;
  final List<String> dependencies;
  final List<String> fileStructureSignals;
  final List<String> awesomeCategories;
  final List<String> authorExpertiseCategories;

  /// 实时 GitHub 数据：本地快照差分算增速，带抓取时间判过期。
  final List<RepoSnapshot> snapshots;
  final DateTime? dataFetchedAt;
  final bool? archived;
  final int openIssues;
  final int? contributors;

  /// v2.2 信任/成本字段，未知留 null：未知不罚、只标注未知。
  final RecoTrustSignals? trustSignals;
  final int? permissionCount;
  final int? updateCadenceDays; // 平均更新间隔天数
  final int? updateSizeBytes; // 典型更新包大小
  final bool? backgroundResident; // 常驻后台/耗电倾向
  final double? complexity; // 0~1 学习成本，规则/人工标定

  /// 重复折叠键：同包名多仓库只推一个正主。
  String get duplicateKey => identityKey.isNotEmpty
      ? 'id:${identityKey.toLowerCase()}'
      : packageName.isNotEmpty
      ? 'pkg:${packageName.toLowerCase()}'
      : key;

  String get key => fullName.toLowerCase();
  String get ownerKey => owner.toLowerCase();
}

/// 技术话题不代表功能类别，归一时剔除（否则 android-app 会把一切算同类）。
const Set<String> _techTopics = {
  'android', 'android-app', 'android-application', 'android-apps',
  'kotlin', 'java', 'flutter', 'dart', 'compose', 'jetpack-compose',
  'material-design', 'material3', 'material-you', 'open-source',
  'opensource', 'foss', 'github', 'app', 'apps', 'mobile', 'mobile-app',
  'android-studio', 'gradle', 'mvvm', 'clean-architecture', 'hilt',
  'room', 'retrofit', 'coroutines', 'xml', 'jetpack', 'sdk', 'api',
  'library', 'framework', 'tool', 'tools', 'utility', 'utilities',
  'free', 'free-software', 'gpl', 'mit', 'apache', 'cross-platform',
  'multiplatform', 'react-native', 'xamarin', 'cordova', 'electron',
  'rust', 'go', 'golang', 'python', 'javascript', 'typescript',
  'c-plus-plus', 'cpp', 'csharp', 'swift', 'objective-c', 'shell',
  'linux', 'windows', 'macos', 'ios', 'web', 'webapp', 'pwa',
  'self-hosted', 'privacy', 'offline', 'lightweight', 'simple',
  'beautiful', 'modern', 'fast', 'secure', 'easy', 'powerful',
  // 设计语言话题不算功能类别（设计画像单独建模）
  'minimal', 'minimalist', 'dark-mode', 'dark-theme', 'liquid-glass',
  'glassmorphism', 'bottom-navigation', 'navigation-drawer',
  'dynamic-color', 'custom-theme', 'gesture', 'gestures', 'compact',
  'material-you-design', 'amoled', 'oled', 'rounded', 'flat-design',
};

/// 标签归一：同义词 -> 标准子类（tag_taxonomy 全表为准）。
String normalizeCategoryKey(String input) =>
    dispositionOf(input).subcategory ??
    normalizeTopic(input) ??
    input.trim().toLowerCase();

/// 功能类别集合 = 归一子类（按 topics 顺序，主类在前）。
/// 无归一命中时保留未知功能话题（弱匹配）；再无则退化语言类。
Set<String> categoryKeysOf(RecoItem item) {
  final out = <String>{};
  // Manifest/识别库定性覆盖 topics 猜测，主类排第一。
  for (final signal in item.manifestSignals) {
    final sub = _manifestSubcategory(signal);
    if (sub != null) out.add(sub);
  }
  if (item.recognizedSubcategory.isNotEmpty) {
    out.add(normalizeCategoryKey(item.recognizedSubcategory));
  }
  for (final t in item.topics) {
    final normalized = dispositionOf(t).subcategory ?? normalizeTopic(t);
    if (normalized != null) out.add(normalized);
  }
  if (out.isNotEmpty) return out;
  for (final t in item.topics) {
    final k = t.trim().toLowerCase();
    if (k.isEmpty ||
        _techTopics.contains(k) ||
        designTags.contains(k) ||
        featureTags.contains(k)) {
      continue;
    }
    out.add(k);
  }
  if (out.isEmpty && item.language.isNotEmpty) {
    out.add('lang:${item.language.toLowerCase()}');
  }
  return out;
}

/// 主类（满足/配额按主类）与副类（兴趣弱加，不重复计数）。
String? primaryCategoryOf(RecoItem item) {
  final cats = categoryKeysOf(item);
  return cats.isEmpty ? null : cats.first;
}

Set<String> secondaryCategoriesOf(RecoItem item) =>
    categoryKeysOf(item).skip(1).toSet();

/// 子类所属大类（配额双层/互补映射用）。
String? majorCategoryOf(String subcategory) =>
    subcategoryToCategory[normalizeCategoryKey(subcategory)];

String categoryZhName(String subcategory) {
  final sub = normalizeCategoryKey(subcategory);
  for (final cat in tagCategories) {
    for (final s in cat.subcategories) {
      if (s.id == sub) return s.zhName;
    }
    if (cat.id == sub) return cat.zhName;
  }
  return subcategory;
}

/// 标签置信度：归一命中1、未知话题0.5、推断0.35、无标签0。
/// 低置信不进满足度判定。
double tagConfidenceOf(RecoItem item) {
  if (item.manifestSignals.isNotEmpty ||
      item.recognizedSubcategory.isNotEmpty) {
    return 1;
  }
  if (item.topics.any((t) => normalizeTopic(t) != null)) return 1;
  if (categoryKeysOf(item).isNotEmpty &&
      !categoryKeysOf(item).first.startsWith('lang:')) {
    return 0.5;
  }
  if (inferCategories(item).isNotEmpty) return 0.35;
  return 0;
}

/// 缺标签推断：名称/简介/README/包名关键词匹配同义词表，低置信。
Set<String> inferCategories(RecoItem item) {
  final text =
      '${item.fullName} ${item.description} ${item.readmeText} ${item.packageName}'
          .toLowerCase();
  final out = <String>{};
  for (final entry in topicToSubcategory.entries) {
    if (entry.key.length < 4) continue;
    if (text.contains(entry.key.replaceAll('-', ' ')) ||
        text.contains(entry.key)) {
      out.add(entry.value);
      if (out.length >= 2) break;
    }
  }
  return out;
}

/// 刷标签可信度：话题>12且跨多个不相关大类降级，话题多不加分。
double tagCredibilityOf(RecoItem item) {
  final majors = categoriesOf(item.topics);
  if (item.topics.length > 12 && majors.length >= 4) return 0.4;
  if (item.topics.length > 12) return 0.7;
  if (item.topics.length > 8 && majors.length >= 3) return 0.8;
  return 1;
}

/// 标签 IDF：常见空标签近零，归一子类满权，未知弱权。
double tagIdf(String topic) {
  final k = topic.trim().toLowerCase();
  if (techDownweightTags.contains(k) || _techTopics.contains(k)) return 0.02;
  if (designTags.contains(k)) return 0.1;
  if (normalizeTopic(k) != null) return 1;
  if (featureTags.contains(k)) return 0.5;
  return 0.4;
}

/// 候选池语料 IDF：log((N+1)/(df+1)) 归一到0~1。
Map<String, double> computeTagIdf(List<RecoItem> items) {
  final df = <String, int>{};
  for (final item in items) {
    for (final c in categoryKeysOf(item)) {
      df[c] = (df[c] ?? 0) + 1;
    }
  }
  final n = items.length;
  return {
    for (final e in df.entries)
      e.key: n <= 1
          ? 1
          : (math.log((n + 1) / (e.value + 1)) / math.log(n + 1))
                .clamp(0, 1)
                .toDouble(),
  };
}

/// IDF 加权 Jaccard 相似度（归一子类权重1，未知0.4）。
double categorySimilarity(RecoItem a, RecoItem b) {
  final ca = categoryKeysOf(a);
  final cb = categoryKeysOf(b);
  if (ca.isEmpty || cb.isEmpty) return 0;
  double weight(String c) => subcategoryToCategory.containsKey(c) ? 1 : 0.4;
  var inter = 0.0;
  var union = 0.0;
  for (final c in ca.union(cb)) {
    union += weight(c);
    if (ca.contains(c) && cb.contains(c)) inter += weight(c);
  }
  return union == 0 ? 0 : inter / union;
}

/// 设计特征规则提取一期：话题/框架/README关键词/截图有无。
/// 截图视觉识别列 P2，本期不做；置信度低只弱加分。
/// 证据源（按可信度排序，第十四节）。
enum EvidenceSource {
  manifest,
  packageRecognition,
  systemCategory,
  fdroid,
  dependency,
  fileStructure,
  releaseAssets,
  awesomeList,
  nameDescription,
  readme,
  authorExpertise,
  topics,
}

double evidenceReliability(EvidenceSource source) => switch (source) {
  EvidenceSource.manifest => 1.0,
  EvidenceSource.packageRecognition => 1.0,
  EvidenceSource.systemCategory => 0.9,
  EvidenceSource.fdroid => 0.9,
  EvidenceSource.dependency => 0.85,
  EvidenceSource.fileStructure => 0.75,
  EvidenceSource.releaseAssets => 0.75,
  EvidenceSource.awesomeList => 0.75,
  EvidenceSource.nameDescription => 0.6,
  EvidenceSource.readme => 0.6,
  EvidenceSource.authorExpertise => 0.55,
  EvidenceSource.topics => 0.5,
};

class CategoryEvidence {
  const CategoryEvidence(
    this.source,
    this.subcategory, {
    this.confidence = 1,
    this.observedAt,
  });
  final EvidenceSource source;
  final String subcategory;
  final double confidence;
  final DateTime? observedAt;
}

class EvidenceFusionResult {
  const EvidenceFusionResult({
    required this.primary,
    required this.secondary,
    required this.confidence,
    required this.sources,
  });
  final String? primary;
  final Set<String> secondary;
  final double confidence;
  final List<EvidenceSource> sources;
}

const _manifestAliases = {
  'vpn-service': 'android.net.VpnService',
  'ime-service': 'android.inputmethodservice.InputMethodService',
  'home-category': 'android.intent.category.HOME',
  'wallpaper-service': 'android.service.wallpaper.WallpaperService',
  'accessibility-service': 'android.accessibilityservice.AccessibilityService',
  'device-admin': 'android.app.admin.DeviceAdminReceiver',
  'notification-listener':
      'android.service.notification.NotificationListenerService',
};

String? _manifestSubcategory(String signal) =>
    manifestServiceToSubcategory[signal] ??
    manifestServiceToSubcategory[_manifestAliases[signal.toLowerCase()]] ??
    manifestPermissionToSubcategory[signal];

/// 多源投票融合：投票×可信度，冲突时高可信源覆盖低可信
/// （Manifest 定性覆盖 topics 猜测）。低置信不进满足/配额。
EvidenceFusionResult fuseCategoryEvidence(RecoItem item) {
  final votes = <String, double>{};
  final sources = <EvidenceSource>[];
  void vote(EvidenceSource source, String subcategory, [double conf = 1]) {
    final sub = normalizeCategoryKey(subcategory);
    if (sub.isEmpty) return;
    votes[sub] = (votes[sub] ?? 0) + evidenceReliability(source) * conf;
    if (!sources.contains(source)) sources.add(source);
  }

  for (final signal in item.manifestSignals) {
    final sub = _manifestSubcategory(signal);
    if (sub != null) vote(EvidenceSource.manifest, sub);
  }
  if (item.recognizedSubcategory.isNotEmpty) {
    vote(EvidenceSource.packageRecognition, item.recognizedSubcategory);
  }
  if (item.systemCategory.isNotEmpty) {
    vote(EvidenceSource.systemCategory, item.systemCategory, 0.8);
  }
  for (final c in item.fdroidCategories) {
    vote(EvidenceSource.fdroid, c);
  }
  for (final dep in item.dependencies) {
    final sub = dependencyToSubcategory[dep.toLowerCase()];
    if (sub != null) vote(EvidenceSource.dependency, sub);
  }
  for (final c in item.fileStructureSignals) {
    vote(EvidenceSource.fileStructure, c, 0.7);
  }
  for (final c in item.awesomeCategories) {
    vote(EvidenceSource.awesomeList, c);
  }
  for (final c in item.authorExpertiseCategories) {
    vote(EvidenceSource.authorExpertise, c, 0.6);
  }
  for (final t in item.topics) {
    final sub = normalizeTopic(t);
    if (sub != null) vote(EvidenceSource.topics, sub, tagCredibilityOf(item));
  }
  if (votes.isEmpty) {
    final inferred = inferCategories(item);
    if (inferred.isEmpty) {
      return const EvidenceFusionResult(
        primary: null,
        secondary: {},
        confidence: 0,
        sources: [],
      );
    }
    return EvidenceFusionResult(
      primary: inferred.first,
      secondary: inferred.skip(1).toSet(),
      confidence: 0.35,
      sources: const [EvidenceSource.nameDescription],
    );
  }
  final sorted = votes.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final total = votes.values.fold<double>(0, (a, b) => a + b);
  final confidence = (sorted.first.value / (total + 0.5))
      .clamp(0, 1)
      .toDouble();
  return EvidenceFusionResult(
    primary: sorted.first.key,
    secondary: sorted.skip(1).map((e) => e.key).toSet(),
    confidence: math.max(
      confidence,
      sources.contains(EvidenceSource.manifest) ? 0.95 : 0,
    ),
    sources: sources,
  );
}

/// 本地快照（GitHub 不给历史曲线，本地定期存候选池快照差分）。
class RepoSnapshot {
  const RepoSnapshot({
    required this.at,
    this.stars = 0,
    this.forks = 0,
    this.downloadCount = 0,
    this.openIssues = 0,
    this.latestReleaseAt,
    this.contributors,
  });
  final DateTime at;
  final int stars;
  final int forks;
  final int downloadCount;
  final int openIssues;
  final DateTime? latestReleaseAt;
  final int? contributors;
}

class GrowthAssessment {
  const GrowthAssessment({
    required this.starVelocityPerDay,
    required this.downloadVelocityPerDay,
    required this.momentumScore,
    required this.releaseCadenceDays,
  });
  final double starVelocityPerDay;
  final double downloadVelocityPerDay;
  final double momentumScore; // 0~1 动量分
  final double? releaseCadenceDays;
}

/// 快照差分算增速：无快照不编造，动量为0。
GrowthAssessment snapshotGrowth(RecoItem item) {
  final snaps = [...item.snapshots]..sort((a, b) => a.at.compareTo(b.at));
  if (snaps.length < 2) {
    return const GrowthAssessment(
      starVelocityPerDay: 0,
      downloadVelocityPerDay: 0,
      momentumScore: 0,
      releaseCadenceDays: null,
    );
  }
  final first = snaps.first;
  final last = snaps.last;
  final days = math.max(1, last.at.difference(first.at).inDays).toDouble();
  final starVel = (last.stars - first.stars) / days;
  final dlVel = (last.downloadCount - first.downloadCount) / days;
  final momentum =
      (0.6 * (math.log(1 + math.max(0, starVel)) / math.log(101)).clamp(0, 1) +
              0.4 *
                  (math.log(1 + math.max(0, dlVel)) / math.log(10001)).clamp(
                    0,
                    1,
                  ))
          .clamp(0, 1)
          .toDouble();
  final releases =
      snaps.map((s) => s.latestReleaseAt).whereType<DateTime>().toSet().toList()
        ..sort();
  double? cadence;
  if (releases.length >= 2) {
    cadence =
        releases.last.difference(releases.first).inDays / (releases.length - 1);
  }
  return GrowthAssessment(
    starVelocityPerDay: starVel,
    downloadVelocityPerDay: dlVel,
    momentumScore: momentum,
    releaseCadenceDays: cadence,
  );
}

/// 维护健康分：最近推送/Release节奏/Issue积压/归档，0~1。
double maintenanceHealthScore(RecoItem item, DateTime now) {
  if (item.archived == true) return 0;
  var score = freshnessScore(item, now) * 0.5;
  final growth = snapshotGrowth(item);
  final cadence = growth.releaseCadenceDays;
  score += cadence == null
      ? 0.1
      : cadence <= 60
      ? 0.25
      : cadence <= 180
      ? 0.15
      : 0.05;
  final issueRatio = item.openIssues / math.max(100, item.stars);
  score += issueRatio < 0.05
      ? 0.15
      : issueRatio < 0.2
      ? 0.08
      : 0;
  if ((item.contributors ?? 0) >= 5) score += 0.1;
  return score.clamp(0, 1).toDouble();
}

/// 类别内百分位：同子类内比星标，不跨类比绝对数。
double categoryPercentile(RecoItem item, List<RecoItem> pool) {
  final primary = primaryCategoryOf(item);
  final peers = pool.where((e) => primaryCategoryOf(e) == primary).toList();
  if (peers.length <= 1) return 0.5;
  final below = peers.where((e) => e.stars < item.stars).length;
  return below / (peers.length - 1);
}

/// 数据新鲜度置信：过期降置信不冒充实时，TTL默认7天。
double dataFreshnessConfidence(RecoItem item, DateTime now, {int ttlDays = 7}) {
  final fetched = item.dataFetchedAt;
  if (fetched == null) return 0.5;
  final ageDays = now.difference(fetched).inDays;
  if (ageDays <= ttlDays) return 1;
  return math.exp(-(ageDays - ttlDays) / ttlDays).clamp(0.1, 1).toDouble();
}

final _designCache = <String, RecoDesignProfile>{};

RecoDesignProfile extractDesignFeatures(RecoItem item, {DateTime? at}) {
  final cacheKey =
      '${item.key}|${item.topics.join(',')}|${item.hasScreenshots}';
  final cached = _designCache[cacheKey];
  if (cached != null && item.designFeatures == null) return cached;
  final result = _extractDesignFeatures(item, at: at);
  if (_designCache.length > 2000) _designCache.clear();
  _designCache[cacheKey] = result;
  return result;
}

RecoDesignProfile _extractDesignFeatures(RecoItem item, {DateTime? at}) {
  if (item.designFeatures != null) return item.designFeatures!;
  final topics = item.topics.map((t) => t.toLowerCase()).toSet();
  final text = '${item.description} ${item.readmeText}'.toLowerCase();
  final out = <RecoDesignFeature, DesignFeatureValue>{};
  void put(RecoDesignFeature f, String v, double conf, String src) {
    final old = out[f];
    if (old == null || conf > old.confidence) {
      out[f] = DesignFeatureValue(
        v,
        confidence: conf,
        source: src,
        extractedAt: at,
      );
    }
  }

  bool hasTopic(List<String> keys) => keys.any(topics.contains);
  bool hasText(List<String> keys) => keys.any(text.contains);
  if (hasTopic(['liquid-glass', 'glassmorphism']) ||
      hasText(['liquid glass', 'glassmorphism', '液态玻璃'])) {
    put(RecoDesignFeature.visualStyle, 'liquidGlass', 0.8, 'topic');
  } else if (hasTopic(['minimal', 'minimalist']) ||
      hasText(['minimalist', '极简'])) {
    put(RecoDesignFeature.visualStyle, 'minimal', 0.7, 'topic');
  } else if (hasTopic(['material-you', 'material3', 'material-design'])) {
    put(RecoDesignFeature.visualStyle, 'material', 0.7, 'topic');
  }
  if (hasTopic(['material-you', 'material3', 'jetpack-compose', 'compose'])) {
    put(RecoDesignFeature.componentSystem, 'material3', 0.75, 'framework');
  } else if (hasText(['material design 3', 'material you'])) {
    put(RecoDesignFeature.componentSystem, 'material3', 0.6, 'readme');
  }
  if (hasTopic(['bottom-navigation']) ||
      hasText(['bottom navigation', '底部导航', '底部标签'])) {
    put(RecoDesignFeature.layout, 'bottomTabs', 0.75, 'topic');
  } else if (hasTopic(['navigation-drawer']) ||
      hasText(['navigation drawer', '抽屉'])) {
    put(RecoDesignFeature.layout, 'drawer', 0.7, 'topic');
  }
  if (hasText(['two-column', '双列', 'grid layout'])) {
    put(RecoDesignFeature.layout, 'doubleColumn', 0.6, 'readme');
  }
  if (hasTopic(['gesture', 'gestures']) || hasText(['gesture', '手势'])) {
    put(RecoDesignFeature.interaction, 'gesture', 0.65, 'topic');
  }
  if (hasTopic(['compact']) || hasText(['compact', '高密度', '紧凑'])) {
    put(RecoDesignFeature.density, 'compact', 0.6, 'topic');
  }
  if (hasTopic(['dark-mode', 'dark-theme', 'amoled', 'oled']) ||
      hasText(['dark mode', '深色模式'])) {
    put(RecoDesignFeature.colorScheme, 'dark', 0.7, 'topic');
  } else if (hasTopic(['dynamic-color']) ||
      hasText(['dynamic color', '动态取色'])) {
    put(RecoDesignFeature.colorScheme, 'dynamic', 0.7, 'topic');
  }
  if (hasTopic(['custom-theme']) ||
      hasText(['custom theme', '自定义主题', 'highly customizable', '高度自定义'])) {
    put(RecoDesignFeature.customization, 'high', 0.65, 'readme');
    put(RecoDesignFeature.colorScheme, 'customTheme', 0.55, 'readme');
  }
  // 截图有无只作弱信号：有截图说明重视视觉呈现，不猜具体风格。
  if (item.hasScreenshots == true && out.isEmpty) {
    put(RecoDesignFeature.visualStyle, 'polished', 0.3, 'screenshot');
  }
  return RecoDesignProfile(out);
}

/// 软件身份判定：话题/安装包/fork 标记规则版，未知不乱归类。
RecoItemKind classifyItemKind(RecoItem item) {
  if (item.kindOverride != null) return item.kindOverride!;
  final topics = item.topics.map((t) => t.toLowerCase()).toSet();
  if (topics.any({'plugin', 'extension', 'addon', 'add-on'}.contains)) {
    return RecoItemKind.plugin;
  }
  if (topics.any({'theme', 'icon-pack', 'wallpaper'}.contains)) {
    return RecoItemKind.theme;
  }
  if (topics.any({'library', 'sdk', 'framework', 'api'}.contains) &&
      !item.hasAndroidInstaller) {
    return RecoItemKind.librarySdk;
  }
  if (topics.contains('mirror')) return RecoItemKind.mirror;
  if (item.isFork == true) return RecoItemKind.fork;
  if (item.hasAndroidInstaller) return RecoItemKind.app;
  return RecoItemKind.unknown;
}

bool isSameCategory(
  RecoItem a,
  RecoItem b, [
  RecoConfig config = const RecoConfig(),
]) => categorySimilarity(a, b) >= config.sameCategorySimilarity;

// ---------------------------------------------------------------- 事件

/// 喜欢与讨厌行为全集。记账原则：按结果记账——点下载按钮不算下载，
/// 取消星标要回滚；失败类事件（网络/签名/空间）记 0 分，不误判讨厌。
enum RecoEventType {
  // 曝光与浏览（弱）
  impression,
  cardDwell,
  skip,
  detailOpen,
  detailDwell,
  detailBounce,
  deepBrowse, // 看截图/README/Release/话题/作者
  revisit, // 隔天主动再打开详情
  searchIntent, // 搜了某类（只进短期/会话）
  // 显式喜欢
  star,
  unstar,
  favorite,
  unfavorite,
  share,
  followAuthor,
  // 下载安装链
  downloadStart,
  downloadComplete,
  downloadCancel,
  downloadFail, // 0 分
  installSuccess,
  installFail, // 0 分
  retained7Days,
  usage, // 使用时长/打开次数（需权限，无权限不发此事件）
  updateKept, // 更新后继续用
  // 显式讨厌
  notInterested,
  hideAuthor,
  hideTopic,
  report,
  // 卸载链
  uninstall,
  reinstall,
  deleteInstaller, // 下载完不装还删安装包
}

class RecoEvent {
  const RecoEvent(
    this.type,
    this.item, {
    required this.at,
    this.dwellMs = 0,
    this.scrolled = false,
    this.batchSize = 1,
    this.exactNameSearch = false,
    this.forOther = false,
    this.afterUpdate = false,
    this.rollbackToOldVersion = false,
    this.usageMinutes = 0,
    this.weeklyOpens = 0,
    this.hideTopicKey = '',
    this.notInterestedReason = RecoNotInterestedReason.generic,
    this.isExplore = false,
    this.position,
    this.activeDays30 = 0,
    this.sessions30 = 0,
    this.isDefaultApp = false,
    this.updateInstalled = false,
    this.visibleRatio,
    this.isAutomatic = false,
    this.eventId = '',
  });

  final RecoEventType type;
  final RecoItem item;
  final DateTime at;
  final int dwellMs;
  final bool scrolled;

  /// 同一小时内同类批量事件总数（批量安装/卸载打折）。
  final int batchSize;

  /// 搜软件名直达：类别分只加一半。
  final bool exactNameSearch;

  /// 帮别人下载/分享：正分打 0.6 折。
  final bool forOther;

  /// 更新后卸载。
  final bool afterUpdate;

  /// 卸载新版装回旧版：讨厌新版不讨厌软件。
  final bool rollbackToOldVersion;

  final int usageMinutes;
  final int weeklyOpens;
  final String hideTopicKey;
  final RecoNotInterestedReason notInterestedReason;

  /// 曝光/点击来自探索位时标记，供探索命中率度量。
  final bool isExplore;

  /// 曝光位置（0 起）：位置偏差校正，排前面被点不全是喜欢。
  final int? position;
  final int activeDays30;
  final int sessions30;
  final bool isDefaultApp;
  final bool updateInstalled;

  /// 有效曝光：进入可视区比例（null=旧埋点，按有效处理）。
  final double? visibleRatio;

  /// 系统自动行为（自动更新/预加载）与主动操作分开记。
  final bool isAutomatic;

  /// 事件去重 ID：重复上报只记一次。
  final String eventId;
}

enum RecoSurface { home, related, search, categoryPage }

/// 使用时长分：真对数封顶 5。60 分钟约 2.2，600 分钟封顶。
double usageScore(int minutes) {
  if (minutes <= 0) return 0;
  final v = 5 * math.log(1 + minutes / 15) / math.log(1 + 600 / 15);
  return v.clamp(0, 5).toDouble();
}

// ---------------------------------------------------------------- 画像

class _Weight {
  _Weight(this.value, this.updatedAt, {this.positiveCount = 0});
  double value;
  DateTime updatedAt;
  int positiveCount;
}

class InstalledState {
  InstalledState({
    required this.item,
    required this.installedAt,
    this.lastUsedAt,
    this.weeklyOpens = 0,
    this.usageMinutes = 0,
    this.activeDays30 = 0,
    this.sessions30 = 0,
    this.isDefaultApp = false,
    this.updateInstalls = 0,
    this.lastUpdateAt,
  });
  final RecoItem item;
  final DateTime installedAt;
  DateTime? lastUsedAt;
  int weeklyOpens;
  int usageMinutes;
  int activeDays30;
  int sessions30;
  bool isDefaultApp;
  int updateInstalls;
  DateTime? lastUpdateAt;
}

class _UninstallState {
  _UninstallState({
    required this.item,
    required this.at,
    required this.itemPenalty,
    required this.categoryPenalty,
  });
  final RecoItem item;
  final DateTime at;
  final double itemPenalty; // 正数表示已扣的量
  final double categoryPenalty;
  DateTime? reinstalledAt;
  bool halfRestored = false;
  bool fullyRestored = false;
}

/// 长期使用评估（v2.1）：忠诚分高但替代品价值最低。
class LongTermUseAssessment {
  const LongTermUseAssessment({
    required this.score,
    required this.tierDays,
    required this.kind,
    required this.confidence,
    required this.isLongTerm,
    required this.dissatisfiedLoyalty,
    required this.maintainerAbandoned,
  });
  final double score; // 0~1 忠诚/满足强度
  final int tierDays; // 0/7/30/90/180/365
  final RecoUsageKind kind;
  final double confidence; // 无使用权限时代理信号，标注低置信
  final bool isLongTerm; // >=90天
  final bool dissatisfiedLoyalty; // 长期用却频繁搜替代品
  final bool maintainerAbandoned;
}

/// 长期守卫指标（本机）：防信息茧房/热门锁死，见文档第十一节。
class RecoGuardMetrics {
  const RecoGuardMetrics({
    required this.distinctCategoriesTop20,
    required this.top3CategoryShare,
    required this.categoryEntropy,
    required this.exploreShare,
    required this.distinctAuthorsTop20,
  });
  final int distinctCategoriesTop20;
  final double top3CategoryShare;
  final double categoryEntropy;
  final double exploreShare;
  final int distinctAuthorsTop20;
}

RecoGuardMetrics guardMetricsOf(List<ScoredReco> ranked) {
  final top = ranked.take(20).toList();
  if (top.isEmpty) {
    return const RecoGuardMetrics(
      distinctCategoriesTop20: 0,
      top3CategoryShare: 0,
      categoryEntropy: 0,
      exploreShare: 0,
      distinctAuthorsTop20: 0,
    );
  }
  final counts = <String, int>{};
  final authors = <String>{};
  for (final r in top) {
    final cats = categoryKeysOf(r.item);
    final primary = cats.isEmpty ? 'unknown' : cats.first;
    counts[primary] = (counts[primary] ?? 0) + 1;
    if (r.item.ownerKey.isNotEmpty) authors.add(r.item.ownerKey);
  }
  final sorted = counts.values.toList()..sort((a, b) => b.compareTo(a));
  final top3 = sorted.take(3).fold<int>(0, (a, b) => a + b);
  var entropy = 0.0;
  for (final c in counts.values) {
    final prob = c / top.length;
    entropy -= prob * (math.log(prob) / math.ln2);
  }
  return RecoGuardMetrics(
    distinctCategoriesTop20: counts.length,
    top3CategoryShare: top3 / top.length,
    categoryEntropy: entropy,
    exploreShare: top.where((r) => r.isExplore).length / top.length,
    distinctAuthorsTop20: authors.length,
  );
}

/// 四层画像（软件/类别/作者/语言）× 短期/长期双画像。
/// 衰减按真实时间半衰期（长期 60 天、短期 1 天、负分 30 天回升），
/// 不是每次信号乘固定系数。所有状态只在本机。
class RecoProfile {
  RecoProfile({
    this.config = const RecoConfig(),
    Map<String, Set<String>>? complementMap,
  }) : complementMap = complementMap ?? const {};

  final RecoConfig config;

  /// 互补类别表（主聊天维护，如 {'music-player': {'lyrics','downloader'}}）。
  final Map<String, Set<String>> complementMap;

  final _itemShort = <String, _Weight>{};
  final _itemLong = <String, _Weight>{};
  final _catShort = <String, _Weight>{};
  final _catLong = <String, _Weight>{};
  final _authorShort = <String, _Weight>{};
  final _authorLong = <String, _Weight>{};
  final _langShort = <String, _Weight>{};
  final _langLong = <String, _Weight>{};
  final _attrShort = <String, _Weight>{};
  final _attrLong = <String, _Weight>{};

  /// 暂停学习（无痕模式）：不记录新行为。
  bool pausedLearning = false;

  /// 使用时长权限：无权限时不知道≠没用，不判沉睡。
  bool usagePermissionGranted = false;
  final metrics = RecoMetrics();
  final _snoozedUntil = <String, DateTime>{};

  // ---- v2.1：新鲜偏好/轮休/换口味/基线/新颖曝光 ----
  int _novelPositive = 0;
  int _familiarPositive = 0;
  int _familiarSkip = 0;
  final _seenCategoryExposures = <String, int>{};
  final _seenAuthorExposures = <String, int>{};
  final _categoryRecommendDays = <String, List<DateTime>>{};
  DateTime? _tasteRefreshUntil;

  /// 类别基线（主聊天可填目录级常态，如每类月均下载数），
  /// 用于类别基线归一；为空时退化为绝对数判定并标注低置信。
  final Map<String, double> categoryBaselines = {};

  /// 设计偏好：特征 -> 值 -> 权重。未知不猜，匹配加分封顶15%。
  final Map<RecoDesignFeature, Map<String, double>> designPreferences = {};
  final Set<String> blockedDesignValues = {}; // 'visualStyle:retro'
  final Set<RecoItemKind> explicitKindInterests = {};
  bool rollbackEnabled = false; // 算法回滚开关（走简单排序）
  final Set<String> _seenEventIds = {};
  final Map<String, DateTime> _lastClickAt = {};
  final Set<String> _downloadedOnce = {};
  final UnknownTopicCollector unknownTopics = UnknownTopicCollector();

  static const int profileVersion = 3;

  void blockDesignValue(RecoDesignFeature feature, String value) {
    blockedDesignValues.add('${feature.name}:$value');
  }

  /// 设计匹配分 0~1 与加分（封顶总分15%即0.15）。
  /// 未知特征跳过不罚；明确屏蔽才强降权（返回负加分）。
  double designBonusFor(RecoItem item) {
    final design = extractDesignFeatures(item);
    if (design.isEmpty) return 0;
    var weighted = 0.0;
    var totalWeight = 0.0;
    for (final entry in design.features.entries) {
      if (blockedDesignValues.contains(
        '${entry.key.name}:${entry.value.value}',
      )) {
        return -0.3;
      }
      final prefs = designPreferences[entry.key];
      if (prefs == null || prefs.isEmpty) continue;
      final maxPref = prefs.values.reduce(math.max);
      if (maxPref <= 0) continue;
      final pref = (prefs[entry.value.value] ?? 0) / maxPref;
      weighted += pref * entry.value.confidence;
      totalWeight += entry.value.confidence;
    }
    if (totalWeight == 0) return 0;
    final match = (weighted / totalWeight).clamp(0, 1).toDouble();
    return math.min(0.15, 0.15 * match);
  }

  void _learnDesign(RecoItem item, double strength) {
    final design = extractDesignFeatures(item);
    for (final entry in design.features.entries) {
      final prefs = designPreferences.putIfAbsent(entry.key, () => {});
      final delta = strength * entry.value.confidence;
      prefs[entry.value.value] = ((prefs[entry.value.value] ?? 0) + delta)
          .clamp(-5, 5)
          .toDouble();
    }
  }

  /// 软件间关系判定（替代/互补/插件/fork/同作者）。
  RecoRelationKind relationKindBetween(RecoItem a, RecoItem b) {
    if (a.pluginForKey.isNotEmpty && a.pluginForKey == b.key) {
      return RecoRelationKind.pluginDependency;
    }
    if (b.pluginForKey.isNotEmpty && b.pluginForKey == a.key) {
      return RecoRelationKind.pluginDependency;
    }
    if (a.forkOfKey == b.key || b.forkOfKey == a.key) {
      return RecoRelationKind.forkOfOriginal;
    }
    final aCats = categoryKeysOf(a);
    final bCats = categoryKeysOf(b);
    for (final entry in complementMap.entries) {
      if (aCats.contains(entry.key) && bCats.any(entry.value.contains)) {
        return RecoRelationKind.complement;
      }
      if (bCats.contains(entry.key) && aCats.any(entry.value.contains)) {
        return RecoRelationKind.complement;
      }
    }
    if (isSameCategory(a, b, config)) return RecoRelationKind.substitute;
    if (a.ownerKey.isNotEmpty && a.ownerKey == b.ownerKey) {
      return RecoRelationKind.sameAuthor;
    }
    return RecoRelationKind.unrelated;
  }

  /// “换换口味”：7 天内旧兴趣降权、探索提高（画像页一键）。
  void refreshTaste(DateTime at) {
    _profileVersion++;
    _tasteRefreshUntil = at.add(const Duration(days: 7));
  }

  bool tasteRefreshActive(DateTime now) =>
      _tasteRefreshUntil != null && _tasteRefreshUntil!.isAfter(now);

  /// 记录某日首页推荐过的类别（类别轮休判定）。UI 每天曝光后调一次，
  /// 不要在每次 rank 时自动记录，避免重复调用污染。
  void recordRecommendationExposure(Iterable<RecoItem> items, DateTime at) {
    final cats = <String>{};
    for (final item in items) {
      final c = categoryKeysOf(item);
      if (c.isNotEmpty) cats.add(c.first);
    }
    for (final c in cats) {
      final list = _categoryRecommendDays.putIfAbsent(c, () => []);
      final day = DateTime(at.year, at.month, at.day);
      if (!list.any((d) => d == day)) list.add(day);
      list.removeWhere((d) => at.difference(d).inDays > 14);
    }
  }

  /// 类别轮休：连续推荐满 rotationDays 天后冷却 cooldownDays 天。
  /// 专业/测评型与主动搜索在排序层豁免。
  bool categoryInCooldown(String category, DateTime now) {
    final days = [...?_categoryRecommendDays[category.toLowerCase()]]..sort();
    if (days.length < config.categoryRotationDays) return false;
    // 找最近一段连续天数
    var streak = 1;
    for (var i = days.length - 1; i > 0; i--) {
      if (days[i].difference(days[i - 1]).inDays == 1) {
        streak++;
      } else {
        break;
      }
    }
    if (streak < config.categoryRotationDays) return false;
    final sinceLast = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(days.last).inDays;
    return sinceLast >= 1 && sinceLast <= config.categoryCooldownDays;
  }

  /// 新鲜偏好 0~1：点开/下载陌生类别占比高、跳过熟悉重复多 => 爱新鲜。
  double noveltyScore(DateTime now) {
    final total = _novelPositive + _familiarPositive + _familiarSkip;
    if (total < 5) return 0.5; // 样本不足中性，不乱判
    final v = (_novelPositive + 0.5 * _familiarSkip) / total;
    return v.clamp(0, 1).toDouble();
  }

  bool _applyingExplore = false;
  int _profileVersion = 0;
  final Map<String, Object?> _judgeCache = {};

  T _cached<T>(String key, T Function() compute) {
    final full = '$_profileVersion|$key';
    final hit = _judgeCache[full];
    if (hit != null) return hit as T;
    final value = compute();
    if (_judgeCache.length > 500) _judgeCache.clear();
    _judgeCache[full] = value;
    return value;
  }

  bool get _noveltySampleEnough =>
      _novelPositive + _familiarPositive + _familiarSkip >= 5;

  /// 探索比例（v2.1）：冷40/普通30/成熟专业25/目的会话10，
  /// 爱新鲜+10%、爱稳定-10%（下限15%，目的会话除外），换口味+15%。
  double exploreRatio({
    RecoSessionContext sessionContext = RecoSessionContext.normal,
    RecoUserFeatures userFeatures = const RecoUserFeatures(),
    DateTime? now,
  }) {
    if (sessionContext == RecoSessionContext.urgent ||
        userFeatures.purposeType) {
      return config.exploreRatioPurpose;
    }
    var ratio = isEmpty || userFeatures.isNewUser
        ? config.exploreRatioCold
        : (strongEventCount >= 5
              ? config.exploreRatioMature
              : config.exploreRatioNormal);
    final override = userFeatures.exploreRatioOverride;
    if (override > 0) ratio = override;
    if (sessionContext == RecoSessionContext.idleBrowsing) ratio += 0.05;
    if (sessionContext == RecoSessionContext.batchRestore) ratio = 0.15;
    if (_noveltySampleEnough) {
      final n = noveltyScore(now ?? DateTime.now());
      if (n >= 0.65) ratio += 0.10;
      if (n <= 0.35) ratio -= 0.10;
    }
    if (now != null && tasteRefreshActive(now)) ratio += 0.15;
    return ratio.clamp(config.exploreRatioFloor, 0.55).toDouble();
  }

  int impressionCount30(String fullName, DateTime now) {
    final list = _impressions[fullName.toLowerCase()];
    if (list == null) return 0;
    return list.where((t) => now.difference(t).inDays < 30).length;
  }

  /// 信号可靠性：显式>安装留存>下载>星标>深挖>停留>曝光。
  static double signalReliability(RecoEventType type) => switch (type) {
    RecoEventType.notInterested ||
    RecoEventType.hideAuthor ||
    RecoEventType.hideTopic ||
    RecoEventType.report => 1.0,
    RecoEventType.uninstall ||
    RecoEventType.retained7Days ||
    RecoEventType.usage ||
    RecoEventType.reinstall => 0.95,
    RecoEventType.installSuccess || RecoEventType.downloadComplete => 0.9,
    RecoEventType.star ||
    RecoEventType.favorite ||
    RecoEventType.share ||
    RecoEventType.followAuthor => 0.8,
    RecoEventType.deepBrowse ||
    RecoEventType.revisit ||
    RecoEventType.searchIntent => 0.6,
    RecoEventType.detailDwell || RecoEventType.detailOpen => 0.45,
    RecoEventType.cardDwell || RecoEventType.skip => 0.3,
    RecoEventType.impression => 0.15,
    _ => 0.5,
  };

  /// 某类别证据样本量（活动+已装），置信度/贝叶斯收缩用。
  int categorySampleCount(String category) {
    final cat = category.toLowerCase();
    var n = _activity.where((a) => a.categories.contains(cat)).length;
    n +=
        installed.values
            .where((st) => categoryKeysOf(st.item).contains(cat))
            .length *
        3;
    return n;
  }

  /// 状态置信度：样本量收缩 × 新鲜度（90 天无新证据减半）。
  double categoryConfidence(String category, DateTime now) {
    final cat = category.toLowerCase();
    final samples = categorySampleCount(cat);
    var conf = samples / (samples + 5);
    DateTime? last;
    for (final a in _activity) {
      if (!a.categories.contains(cat)) continue;
      if (last == null || a.at.isAfter(last)) last = a.at;
    }
    if (last != null && now.difference(last).inDays > 90) conf *= 0.5;
    if (manualCategoryType.containsKey(cat)) conf = 1;
    return conf.clamp(0, 1).toDouble();
  }

  /// 贝叶斯收缩：样本<5 时系数向 1.0 收缩，样本够才拉满。
  double shrinkCoefficient(double coefficient, String category, DateTime now) {
    final samples = categorySampleCount(category);
    final w = samples / (samples + 2);
    return 1 + (coefficient - 1) * w;
  }

  /// 7/30/90 三时间窗类别强度：近窗为准、远窗做先验。
  Map<int, double> categoryWindowScores(String category, DateTime now) {
    final cat = category.toLowerCase();
    double window(int days) {
      var v = 0.0;
      for (final a in _activity) {
        if (!a.categories.contains(cat)) continue;
        if (now.difference(a.at).inDays > days) continue;
        v +=
            signalReliability(a.type) *
            (a.type == RecoEventType.uninstall ||
                    a.type == RecoEventType.notInterested
                ? -1
                : 1);
      }
      return v;
    }

    return {7: window(7), 30: window(30), 90: window(90)};
  }

  /// 个人基线：该用户近30天下载不同软件数（判“频繁”用相对基线）。
  int personalDownloadBaseline30(DateTime now) => _activity
      .where(
        (a) =>
            _downloadTypes.contains(a.type) &&
            now.difference(a.at).inDays <= 30,
      )
      .map((a) => a.itemKey)
      .toSet()
      .length;

  /// 类别基线归一后的专业分：有基线时按相对倍数修正，
  /// 无基线返回原分（置信度低，见 categoryConfidence）。
  double normalizedProfessionalScore(String category, DateTime now) {
    final raw = professionalScoreForCategory(category, now);
    final baseline = categoryBaselines[category.toLowerCase()];
    final personal = personalDownloadBaseline30(now);
    if (baseline == null || baseline <= 0) return raw;
    final catDownloads = _acts(
      category.toLowerCase(),
      now,
      30,
      _downloadTypes,
    ).map((a) => a.itemKey).toSet().length;
    // 该类下载占个人总下载比例高、且高于类别常态 => 更像专业。
    final share = personal == 0 ? 0.0 : catDownloads / personal;
    final relative = catDownloads / baseline;
    final factor = (0.7 + 0.3 * share + 0.2 * relative.clamp(0, 2))
        .clamp(0.7, 1.3)
        .toDouble();
    return (raw * factor).clamp(0, 1).toDouble();
  }

  static const sensitiveCategories = {
    'proxy',
    'vpn',
    'health',
    'finance',
    'banking',
    'password-manager',
    'crypto',
    'dating',
  };
  bool isSensitiveCategory(String category) {
    final sub = normalizeCategoryKey(category);
    final major = majorCategoryOf(sub);
    return sensitiveCategories.contains(sub) ||
        const {
          'network-proxy',
          'security-privacy',
          'finance',
          'health',
        }.contains(major);
  }

  double attributeWeight(String attribute, DateTime now) =>
      _combined(_attrShort, _attrLong, attribute, now).clamp(-6, 6).toDouble();

  /// 软件属性键：用户讨厌的可能不是类别而是属性。
  static Set<String> attributesOf(RecoItem item) {
    final out = <String>{};
    if ((item.sizeBytes ?? 0) > 100 * 1024 * 1024) out.add('size:large');
    if (item.hasChinese == false) out.add('no-chinese');
    if (item.requiresRoot == true) out.add('root');
    if (item.hasAds == true) out.add('ads');
    if (item.requiresGms == true) out.add('gms');
    return out;
  }

  /// 单删某类别画像（敏感类别保护），不影响其他类别。
  void deleteCategory(String category) {
    final cat = normalizeCategoryKey(category);
    _catShort.remove(cat);
    _catLong.remove(cat);
    manualCategoryType.remove(cat);
    sessionSearchCategories.remove(cat);
    _activity.removeWhere((a) => a.categories.contains(cat));
  }

  // 冷启动三路入口（都可跳过；没有就热门+质量+多样兜底）。
  void seedFromInterests(Iterable<String> topics, DateTime at) {
    for (final t in topics) {
      _add(
        _catShort,
        _catLong,
        normalizeCategoryKey(t),
        3,
        at,
        cap: config.categoryCap,
        floor: config.categoryFloor,
      );
    }
  }

  void seedFromInstalled(Iterable<RecoItem> items, DateTime at) {
    for (final item in items) {
      installed[item.key] = InstalledState(item: item, installedAt: at);
      _applyBase(item, 3, at);
    }
  }

  void seedFromStarred(Iterable<RecoItem> items, DateTime at) {
    for (final item in items) {
      starred.add(item.key);
      _applyBase(item, 3, at, authorFactor: 0.5);
    }
  }

  final installed = <String, InstalledState>{};
  final _uninstalled = <String, _UninstallState>{};
  final starred = <String>{};
  final favorited = <String>{};
  final notInterestedItems = <String>{};
  final hiddenAuthors = <String>{};
  final hiddenTopics = <String>{};
  final _impressions = <String, List<DateTime>>{};
  final _downloadCreditedAt = <String, DateTime>{};
  final _downloadCancels = <String, int>{};
  final _longDwellNoDownload = <String, int>{};
  final _usageCredited = <String, double>{};
  final _breakthroughDay = <String, String>{};
  final _activity = <_Activity>[];

  /// 手动设置覆盖推断（类别 -> 类型），手动优先、立即生效。
  final manualCategoryType = <String, RecoCategoryUserType>{};

  void setManualCategoryType(String category, RecoCategoryUserType? type) {
    _profileVersion++;
    final key = normalizeCategoryKey(category);
    if (type == null) {
      manualCategoryType.remove(key);
    } else {
      manualCategoryType[key] = type;
    }
  }

  /// 当次会话主动搜索的类别：解除满足压制，搜完由主聊天清除。
  final sessionSearchCategories = <String>{};

  int weakEventCount = 0;
  int strongEventCount = 0;
  String? _lastSkipCategory;
  DateTime? _lastSkipAt;
  int _skipStreak = 0;

  bool get isEmpty =>
      _catLong.isEmpty &&
      _itemLong.isEmpty &&
      installed.isEmpty &&
      starred.isEmpty;

  // ---- 衰减与读取 ----

  double _effective(
    Map<String, _Weight> map,
    String key,
    DateTime now,
    double halfLifeDays,
  ) {
    final w = map[key];
    if (w == null) return 0;
    final ageDays = now.difference(w.updatedAt).inMinutes / 1440.0;
    if (ageDays <= 0) return w.value;
    final hl = w.value < 0 && halfLifeDays > config.negativeHalfLifeDays
        ? config.negativeHalfLifeDays
        : halfLifeDays;
    return w.value * math.pow(0.5, ageDays / hl).toDouble();
  }

  double _combined(
    Map<String, _Weight> shortMap,
    Map<String, _Weight> longMap,
    String key,
    DateTime now,
  ) {
    final s = _effective(shortMap, key, now, config.shortHalfLifeDays);
    final l = _effective(longMap, key, now, config.longHalfLifeDays);
    // 兴趣突变：短期信号够强时临时压过长期；平时短期只做修正。
    final shortFactor = s.abs() >= 6 ? 1.2 : 0.7;
    return l + shortFactor * s;
  }

  double itemWeight(String fullName, DateTime now) => _combined(
    _itemShort,
    _itemLong,
    fullName.toLowerCase(),
    now,
  ).clamp(config.itemFloor, config.itemCap).toDouble();
  double categoryWeight(String category, DateTime now) => _combined(
    _catShort,
    _catLong,
    normalizeCategoryKey(category),
    now,
  ).clamp(config.categoryFloor, config.categoryCap).toDouble();
  double authorWeight(String owner, DateTime now) => _combined(
    _authorShort,
    _authorLong,
    owner.toLowerCase(),
    now,
  ).clamp(config.authorFloor, config.authorCap).toDouble();
  double languageWeight(String language, DateTime now) => _combined(
    _langShort,
    _langLong,
    language.toLowerCase(),
    now,
  ).clamp(config.languageFloor, config.languageCap).toDouble();

  // ---- 写入 ----

  void _add(
    Map<String, _Weight> shortMap,
    Map<String, _Weight> longMap,
    String key,
    double base,
    DateTime at, {
    required double cap,
    required double floor,
    bool marginal = true,
    bool forceLong = false,
  }) {
    if (key.isEmpty || base == 0) return;
    // 弱信号主要进短期，强信号进长期；避免一次乱刷污染长期画像。
    var longFactor = forceLong || base.abs() >= 3
        ? 1.0
        : (base.abs() >= 1 ? 0.6 : 0.3);
    // 探索位数据隔离：弱信号只以三成进长期画像，不污染主画像。
    if (_applyingExplore && base.abs() < 3) longFactor *= 0.3;
    for (final (map, factor) in [(shortMap, 1.0), (longMap, longFactor)]) {
      final w = map.putIfAbsent(key, () => _Weight(0, at));
      // 先把旧值衰减到当前时刻再叠加，避免旧分永不衰减地累积。
      final hl = identical(map, shortMap)
          ? config.shortHalfLifeDays
          : config.longHalfLifeDays;
      w.value = _effective(map, key, at, hl);
      var delta = base * factor;
      if (marginal && delta > 0 && identical(map, longMap)) {
        if (at.difference(w.updatedAt).inDays > 30) w.positiveCount = 0;
        delta *= math.pow(config.marginalDecay, w.positiveCount).toDouble();
        w.positiveCount++;
      }
      w.value = (w.value + delta).clamp(floor, cap).toDouble();
      w.updatedAt = at;
      if (w.value.abs() < 0.01) map.remove(key);
    }
  }

  /// 按层记账：软件全额、类别半额（按话题数归一防刷屏）、
  /// 作者四分之一、语言三分之一（语言是弱信号）。
  void _applyBase(
    RecoItem item,
    double base,
    DateTime at, {
    double categoryFactor = 0.5,
    double authorFactor = 0.25,
    bool itemOnly = false,
    bool marginal = true,
    bool forceLong = false,
  }) {
    // 长期因子按原始信号强度判定，不按分层切片大小（否则强信号被稀释）。
    final strong = forceLong || base.abs() >= 3;
    _add(
      _itemShort,
      _itemLong,
      item.key,
      base,
      at,
      cap: config.itemCap,
      floor: config.itemFloor,
      marginal: false,
      forceLong: strong,
    );
    if (itemOnly) return;
    final cats = categoryKeysOf(item);
    if (cats.isNotEmpty) {
      // 主类全额、副类四成，不重复计数；刷标签可信度降级。
      final credibility = tagCredibilityOf(item);
      final per = base * categoryFactor * credibility / math.sqrt(cats.length);
      var first = true;
      for (final c in cats) {
        _add(
          _catShort,
          _catLong,
          c,
          first ? per : per * 0.4,
          at,
          cap: config.categoryCap,
          floor: config.categoryFloor,
          marginal: marginal,
          forceLong: strong,
        );
        first = false;
      }
    }
    if (item.ownerKey.isNotEmpty) {
      _add(
        _authorShort,
        _authorLong,
        item.ownerKey,
        base * authorFactor,
        at,
        cap: config.authorCap,
        floor: config.authorFloor,
        forceLong: strong,
      );
    }
    if (item.language.isNotEmpty) {
      _add(
        _langShort,
        _langLong,
        item.language.toLowerCase(),
        base / 3,
        at,
        cap: config.languageCap,
        floor: config.languageFloor,
        forceLong: strong,
      );
    }
    for (final attr in attributesOf(item)) {
      _add(
        _attrShort,
        _attrLong,
        attr,
        base * 0.15,
        at,
        cap: 6,
        floor: -6,
        marginal: false,
      );
    }
  }

  double _batchFactor(RecoEvent e) =>
      e.batchSize >= config.batchThreshold ? config.batchFactor : 1.0;

  /// 逛街型用户（只看不下）停留分打折；目的型用户探索位减少。
  double get _dwellFactor =>
      (weakEventCount >= 20 && strongEventCount == 0) ? 0.5 : 1.0;

  int get exploreEvery {
    final ratio = exploreRatio();
    return ratio <= 0 ? 0 : (1 / ratio).round();
  }

  /// 位置偏差校正系数：位置越靠前点击越打折（0位=1，9位≈0.67）。
  static double positionBiasFactor(int? position) {
    if (position == null || position <= 0) return 1;
    return 1 / (1 + 0.15 * (math.log(position + 1) / math.ln2));
  }

  // ---- 满足度 ----

  static RecoUsageKind usageKindOf(RecoItem item) {
    if (item.usageKindOverride != null) return item.usageKindOverride!;
    final cats = categoryKeysOf(item);
    bool has(Set<String> keys) => cats.any(keys.contains);
    if (has({
      'password-manager',
      'authenticator',
      '2fa',
      'otp',
      'backup',
      'totp',
    })) {
      return RecoUsageKind.essentialLowFrequency;
    }
    if (has({
      'vpn',
      'proxy-client',
      'firewall',
      'dns-adblock',
      'keyboard-ime',
      'launcher',
    })) {
      return RecoUsageKind.backgroundRetention;
    }
    if (has({
      'local-music-player',
      'music-streaming',
      'video-player',
      'video-streaming',
      'podcast',
      'ebook-reader',
      'web-browser',
      'manga-reader',
      'messaging',
      'audiobook',
    })) {
      return RecoUsageKind.duration;
    }
    return RecoUsageKind.frequency;
  }

  /// 长期使用分重构：分档边际递减 + 按类别常态归一。
  /// 90天后主要影响满足度，不再继续涨兴趣分（见 usage 事件记账封顶）。
  LongTermUseAssessment longTermAssessment(InstalledState s, DateTime now) =>
      _cached(
        'lt|${s.item.key}|${now.year}-${now.month}-${now.day}',
        () => _longTermAssessment(s, now),
      );

  LongTermUseAssessment _longTermAssessment(InstalledState s, DateTime now) {
    final spanDays = now.difference(s.installedAt).inDays;
    final tier = spanDays >= 365
        ? 365
        : spanDays >= 180
        ? 180
        : spanDays >= 90
        ? 90
        : spanDays >= 30
        ? 30
        : spanDays >= 7
        ? 7
        : 0;
    final tierScore = switch (tier) {
      365 => 0.85,
      180 => 0.70,
      90 => 0.50,
      30 => 0.30,
      7 => 0.15,
      _ => 0.0,
    };
    final kind = usageKindOf(s.item);
    // 类别常态归一：工具单次短不扣分，后台/必备类不看前台时长。
    final intensity = switch (kind) {
      RecoUsageKind.duration =>
        (math.log(1 + s.usageMinutes) / math.log(601)).clamp(0, 1).toDouble(),
      RecoUsageKind.frequency =>
        ((s.weeklyOpens / 7) * 0.6 + (s.activeDays30 / 30) * 0.4)
            .clamp(0, 1)
            .toDouble(),
      RecoUsageKind.backgroundRetention =>
        (s.isDefaultApp ? 1.0 : 0.6) * (spanDays >= 30 ? 1.0 : 0.5),
      RecoUsageKind.essentialLowFrequency =>
        spanDays >= 90
            ? 0.9
            : spanDays >= 30
            ? 0.7
            : 0.4,
    };
    var score = (tierScore + 0.35 * intensity).clamp(0, 1).toDouble();
    // 沉睡回落：日常类30天不用明显回落；必备/后台类回落慢。
    final idleDays = s.lastUsedAt == null
        ? (usagePermissionGranted ? spanDays : 0)
        : now.difference(s.lastUsedAt!).inDays;
    final idleLimit = switch (kind) {
      RecoUsageKind.essentialLowFrequency => 365,
      RecoUsageKind.backgroundRetention => 180,
      _ => 30,
    };
    if (idleDays > idleLimit) score = math.min(score, 0.3);
    if (idleDays > idleLimit * 3) score = math.min(score, 0.1);
    // 不满的忠诚：长期用却近30天搜/深挖同类替代品（不同软件）。
    final cats = categoryKeysOf(s.item);
    final searchingAlternatives =
        spanDays >= 90 &&
        _activity.any(
          (a) =>
              a.itemKey != s.item.key &&
              a.categories.any(cats.contains) &&
              now.difference(a.at).inDays <= 30 &&
              (a.type == RecoEventType.searchIntent ||
                  a.type == RecoEventType.deepBrowse),
        );
    final abandoned =
        s.item.maintainerAbandoned == true ||
        (s.item.pushedAt != null &&
            now.difference(s.item.pushedAt!).inDays > 730);
    // 置信度：有使用权限=1；无权限靠留存跨度+更新安装代理，标注低。
    final confidence = usagePermissionGranted
        ? 1.0
        : (0.45 + 0.1 * math.min(s.updateInstalls, 3))
              .clamp(0, 0.75)
              .toDouble();
    return LongTermUseAssessment(
      score: score,
      tierDays: tier,
      kind: kind,
      confidence: confidence,
      isLongTerm: spanDays >= 90,
      dissatisfiedLoyalty: searchingAlternatives,
      maintainerAbandoned: abandoned,
    );
  }

  /// 单个已装软件带来的类别满足度 S∈[0,1]。
  double _installedSatisfaction(InstalledState s, DateTime now) {
    var v = 0.5;
    if (now.difference(s.installedAt).inDays >= 7) v += 0.2;
    if (s.weeklyOpens >= 3 || s.usageMinutes >= 60) v += 0.3;
    final lt = longTermAssessment(s, now);
    if (lt.isLongTerm) v = math.max(v, 0.9);
    if (lt.tierDays >= 30) v = math.max(v, 0.75);
    final lastUsed = s.lastUsedAt;
    final idleSensitive =
        lt.kind == RecoUsageKind.duration || lt.kind == RecoUsageKind.frequency;
    if (idleSensitive && lastUsed == null && usagePermissionGranted) {
      final idle = now.difference(s.installedAt).inDays;
      if (idle > 90) v = math.min(v, 0.1);
      if (idle > 30) v = math.min(v, 0.3);
    }
    if (idleSensitive && lastUsed != null) {
      final idle = now.difference(lastUsed).inDays;
      if (idle > 90) {
        v = math.min(v, 0.1);
      } else if (idle > 30) {
        v = math.min(v, 0.3);
      }
    }
    return v.clamp(0, 1).toDouble();
  }

  /// 候选软件作为“同类替代品”受到的满足度（取与已装同类的最大值）。
  /// 收藏家例外：同类在用 ≥3 个时封顶，降幅减半。
  double satisfactionFor(RecoItem candidate, DateTime now) {
    // 低置信标签不进满足判定（无标签推断不压制别人）。
    if (tagConfidenceOf(candidate) < 0.5) return 0;
    var best = 0.0;
    var similarActive = 0;
    for (final s in installed.values) {
      if (s.item.key == candidate.key) continue;
      if (tagConfidenceOf(s.item) < 0.5) continue;
      if (!isSameCategory(s.item, candidate, config)) continue;
      final sat = _installedSatisfaction(s, now);
      if (sat > 0.3) similarActive++;
      if (sat > best) best = sat;
    }
    if (similarActive >= config.collectorThreshold) {
      best = math.min(best, config.collectorSatisfactionCap);
    }
    // 不满的忠诚/作者弃坑：长期用也不压制替代品。
    for (final s in installed.values) {
      if (!isSameCategory(s.item, candidate, config)) continue;
      final lt = longTermAssessment(s, now);
      if (lt.dissatisfiedLoyalty) best = math.min(best, 0.35);
      if (lt.maintainerAbandoned && lt.isLongTerm) {
        best = math.min(best, 0.3);
      }
    }
    // 专业/测评型：频繁下载同类是工作需要，不是需求满足。
    final type = categoryUserTypeFor(candidate, now);
    if (type == RecoCategoryUserType.professional ||
        type == RecoCategoryUserType.reviewer) {
      best = math.min(best, config.professionalSatisfactionCap);
    } else if (type == RecoCategoryUserType.hobbyist) {
      best *= 0.5;
    } else if (type == RecoCategoryUserType.ordinaryShopping) {
      best = math.min(best, 0.35);
    }
    return best;
  }

  bool _isSatisfiedCategory(RecoItem candidate, DateTime now) =>
      satisfactionFor(candidate, now) >= 0.7;

  // ---- 专业用户判定（按类别，文档第八节） ----

  List<_Activity> _acts(
    String category,
    DateTime now,
    int days, [
    Set<RecoEventType>? types,
  ]) {
    return _activity.where((a) {
      if (!a.categories.contains(category)) return false;
      if (now.difference(a.at).inDays > days) return false;
      if (types != null && !types.contains(a.type)) return false;
      return true;
    }).toList();
  }

  static const _downloadTypes = {
    RecoEventType.downloadComplete,
    RecoEventType.installSuccess,
    RecoEventType.reinstall,
  };
  static const _usedTypes = {
    RecoEventType.usage,
    RecoEventType.deepBrowse,
    RecoEventType.star,
    RecoEventType.share,
    RecoEventType.retained7Days,
  };

  /// 某类别的专业分 0~1。只下载一个长期用的人分数接近 0；
  /// 频繁下载多个同类且留存/在用的人分数高。90 天无活动减半、180 天清零。
  double professionalScoreForCategory(String category, DateTime now) => _cached(
    'prof|$category|${now.year}-${now.month}-${now.day}',
    () => _professionalScoreForCategory(category, now),
  );

  double _professionalScoreForCategory(String category, DateTime now) {
    final cat = category.toLowerCase();
    final downloads30 = _acts(
      cat,
      now,
      30,
      _downloadTypes,
    ).map((a) => a.itemKey).toSet().length;
    final downloads90 = _acts(
      cat,
      now,
      90,
      _downloadTypes,
    ).map((a) => a.itemKey).toSet().length;
    final uninstalls30 = _acts(cat, now, 30, {RecoEventType.uninstall});
    final secUninstalls = uninstalls30
        .where((a) => (a.ageMinutes ?? 99999) <= 10 && !a.usedBefore)
        .length;
    final installedSame = installed.values
        .where((st) => categoryKeysOf(st.item).contains(cat))
        .toList();
    final retained = installedSame
        .where(
          (st) =>
              now.difference(st.installedAt).inDays >= 7 ||
              st.lastUsedAt != null ||
              st.usageMinutes > 0,
        )
        .length;

    var score = 0.0;
    var downloadContribution = downloads30 >= 5
        ? 0.7
        : downloads30 >= 3
        ? 0.5
        : downloads30 == 2
        ? 0.25
        : 0.0;
    if (downloads90 >= 5 && downloadContribution < 0.5) {
      downloadContribution = 0.5;
    }
    // 顺序试用（装新卸旧、同时只留1个）不加专业分，那是选购型；
    // 但每个都实际用过的测评型除外。
    final usedKeys = _acts(
      cat,
      now,
      90,
      _usedTypes,
    ).map((a) => a.itemKey).toSet();
    final downloadedKeys = _acts(
      cat,
      now,
      30,
      _downloadTypes,
    ).map((a) => a.itemKey).toSet();
    final usedRatio = downloadedKeys.isEmpty
        ? 0.0
        : downloadedKeys.where(usedKeys.contains).length /
              downloadedKeys.length;
    final sequential = installedSame.length <= 1 && uninstalls30.length >= 2;
    if (sequential && usedRatio < 0.5) downloadContribution *= 0.3;
    score += downloadContribution;
    if (installedSame.length >= 3) {
      score += 0.35;
    } else if (installedSame.length == 2) {
      score += 0.2;
    }
    if (retained >= 2) score += 0.25;
    final deepSearch = _acts(cat, now, 90, {
      RecoEventType.deepBrowse,
      RecoEventType.searchIntent,
    }).length;
    final starredSame = _acts(cat, now, 3650, {
      RecoEventType.star,
    }).map((a) => a.itemKey).toSet().length;
    if (deepSearch >= 5 || starredSame >= 3) score += 0.15;

    // 频繁秒卸没打开不是专业，是没找到合适的。
    if (downloads30 >= 3 &&
        uninstalls30.isNotEmpty &&
        secUninstalls / uninstalls30.length >= 0.6 &&
        starredSame == 0) {
      score = math.min(score, 0.3);
    }

    // 专业门槛：下载<3且同时装<3封顶爱好者档（A5装2个是爱好者不是专业）。
    if (downloads30 < 3 && installedSame.length < 3) {
      score = math.min(score, 0.55);
    }
    // 活动衰减：90 天无该类别活动减半，180 天清零。
    DateTime? lastActivity;
    for (final a in _activity) {
      if (!a.categories.contains(cat)) continue;
      if (lastActivity == null || a.at.isAfter(lastActivity)) {
        lastActivity = a.at;
      }
    }
    if (lastActivity != null) {
      final idle = now.difference(lastActivity).inDays;
      if (idle > 180) return 0;
      if (idle > 90) score *= 0.5;
    }
    return score.clamp(0, 1).toDouble();
  }

  double professionalScoreFor(RecoItem item, DateTime now) {
    var best = 0.0;
    for (final c in categoryKeysOf(item)) {
      final v = professionalScoreForCategory(c, now);
      if (v > best) best = v;
    }
    return best;
  }

  RecoCategoryUserType _typeForCategory(String cat, DateTime now) => _cached(
    'type|$cat|${now.year}-${now.month}-${now.day}',
    () => _typeForCategoryUncached(cat, now),
  );

  RecoCategoryUserType _typeForCategoryUncached(String cat, DateTime now) {
    final manual = manualCategoryType[cat];
    if (manual != null) return manual;
    final downloads30 = _acts(
      cat,
      now,
      30,
      _downloadTypes,
    ).map((a) => a.itemKey).toSet();
    final uninstalls30 = _acts(cat, now, 30, {RecoEventType.uninstall});
    final secUninstalls = uninstalls30
        .where((a) => (a.ageMinutes ?? 99999) <= 10 && !a.usedBefore)
        .length;
    final starredSame = _acts(cat, now, 3650, {
      RecoEventType.star,
    }).map((a) => a.itemKey).toSet().length;
    final usedKeys = _acts(
      cat,
      now,
      90,
      _usedTypes,
    ).map((a) => a.itemKey).toSet();
    final usedRatio = downloads30.isEmpty
        ? 0.0
        : downloads30.where(usedKeys.contains).length / downloads30.length;
    final installedSame = installed.values
        .where((st) => categoryKeysOf(st.item).contains(cat))
        .toList();
    final retainedActive = installedSame.any(
      (st) =>
          now.difference(st.installedAt).inDays >= 7 &&
          (st.weeklyOpens >= 1 || st.usageMinutes > 0 || st.lastUsedAt != null),
    );

    if (downloads30.length >= 3 &&
        uninstalls30.length >= 2 &&
        secUninstalls / uninstalls30.length >= 0.6 &&
        starredSame == 0) {
      return RecoCategoryUserType.dissatisfied;
    }
    if (downloads30.length >= 3 &&
        uninstalls30.length >= 2 &&
        usedRatio >= 0.5) {
      return RecoCategoryUserType.reviewer;
    }
    final score = professionalScoreForCategory(cat, now);
    if (score >= config.professionalThreshold) {
      return RecoCategoryUserType.professional;
    }
    if (score >= config.hobbyistThreshold) {
      return RecoCategoryUserType.hobbyist;
    }
    // 选购型：还在试、同时只留1个、尚未留存活跃。
    final recentSearch = _acts(cat, now, 30, {
      RecoEventType.searchIntent,
    }).isNotEmpty;
    if (!retainedActive &&
        installedSame.length <= 1 &&
        (uninstalls30.isNotEmpty || recentSearch) &&
        downloads30.isNotEmpty) {
      return RecoCategoryUserType.ordinaryShopping;
    }
    return RecoCategoryUserType.ordinarySatisfied;
  }

  /// 候选软件所属类别的用户类型（多类别取最“专业/特殊”的判定）。
  RecoCategoryUserType categoryUserTypeFor(RecoItem item, DateTime now) {
    const priority = [
      RecoCategoryUserType.dissatisfied,
      RecoCategoryUserType.reviewer,
      RecoCategoryUserType.professional,
      RecoCategoryUserType.hobbyist,
      RecoCategoryUserType.ordinaryShopping,
      RecoCategoryUserType.ordinarySatisfied,
    ];
    var best = RecoCategoryUserType.ordinarySatisfied;
    for (final c in categoryKeysOf(item)) {
      final t = _typeForCategory(c, now);
      if (priority.indexOf(t) < priority.indexOf(best)) best = t;
    }
    return best;
  }

  /// 画像页展示用：各类别推断结果（手动覆盖优先）。
  Map<String, RecoCategoryUserType> categoryUserTypes(
    DateTime now, {
    bool includeSensitive = false,
  }) {
    final cats = <String>{...manualCategoryType.keys};
    for (final a in _activity) {
      cats.addAll(a.categories);
    }
    for (final st in installed.values) {
      cats.addAll(categoryKeysOf(st.item));
    }
    return {
      for (final c in cats)
        if (!c.startsWith('lang:') &&
            !_techTopics.contains(c) &&
            (includeSensitive || !isSensitiveCategory(c)))
          c: _typeForCategory(c, now),
    };
  }

  /// 兴趣标签前五（画像页展示）：类别权重+已装/活动覆盖，
  /// 技术标签（lang:*/语言/框架）不混功能标签，同中文名
  /// 去重合并（如下载管理器多 key 只留权重最高一条）。
  List<({String key, String label, double weight})> topInterestTags(
    DateTime now, {
    int limit = 5,
  }) {
    final keys = <String>{
      ..._catShort.keys,
      ..._catLong.keys,
      for (final a in _activity) ...a.categories,
      for (final st in installed.values) ...categoryKeysOf(st.item),
    };
    final byLabel = <String, ({String key, String label, double weight})>{};
    for (final key in keys) {
      final k = normalizeCategoryKey(key);
      if (k.startsWith('lang:') ||
          _techTopics.contains(k) ||
          isSensitiveCategory(k)) {
        continue;
      }
      var weight = categoryWeight(k, now);
      // 已装覆盖加成：装了同类软件本身是兴趣证据。
      weight +=
          installed.values
              .where((st) => categoryKeysOf(st.item).contains(k))
              .length *
          0.5;
      if (weight <= 0) continue;
      final label = categoryZhName(k);
      final old = byLabel[label];
      if (old == null || weight > old.weight) {
        byLabel[label] = (key: k, label: label, weight: weight);
      }
    }
    final out = byLabel.values.toList()
      ..sort((a, b) => b.weight.compareTo(a.weight));
    return out.take(limit).toList();
  }

  // ---- A 类状态判定（文档第十节） ----

  final _stateCache = <String, (RecoCategoryState, DateTime)>{};

  RecoCategoryState categoryStateFor(RecoItem item, DateTime now) {
    final cats = categoryKeysOf(item);
    if (cats.isEmpty) return RecoCategoryState.a1Unknown;
    // 多类别取系数最低（最受限）的判定，避免借其他话题绕过压制；
    // 但专业/选购等正向状态取最高。折中：取第一个功能类别为主判定，
    // 其余类别若为屏蔽/满足则覆盖。
    var state = _stateForCategory(cats.first, item, now);
    for (final c in cats.skip(1)) {
      final other = _stateForCategory(c, item, now);
      if (other == RecoCategoryState.a13Blocked ||
          other == RecoCategoryState.a4Satisfied) {
        state = other;
      }
    }
    return state;
  }

  RecoCategoryState _stateForCategory(
    String cat,
    RecoItem item,
    DateTime now,
  ) => _cached(
    'state|$cat|${now.year}-${now.month}-${now.day}',
    () => _stateForCategoryUncached(cat, item, now),
  );

  RecoCategoryState _stateForCategoryUncached(
    String cat,
    RecoItem item,
    DateTime now,
  ) {
    if (hiddenTopics.contains(cat) ||
        (item.ownerKey.isNotEmpty && hiddenAuthors.contains(item.ownerKey))) {
      return RecoCategoryState.a13Blocked;
    }
    final installedSame = installed.values
        .where((st) => categoryKeysOf(st.item).contains(cat))
        .toList();
    if (installedSame.length >= 5) {
      return RecoCategoryState.a15FullOfSameCategory;
    }
    final type = _typeForCategory(cat, now);
    if (type == RecoCategoryUserType.reviewer) {
      return RecoCategoryState.a7Reviewer;
    }
    if (type == RecoCategoryUserType.dissatisfied) {
      return RecoCategoryState.a8Dissatisfied;
    }
    if (type == RecoCategoryUserType.professional) {
      return RecoCategoryState.a6Professional;
    }
    if (type == RecoCategoryUserType.hobbyist ||
        installedSame
                .where((st) => st.lastUsedAt != null || st.usageMinutes > 0)
                .length >=
            2) {
      return RecoCategoryState.a5Hobbyist;
    }
    // A10 沉睡已装：装了30天+不用。
    final dormant = installedSame.any(
      (st) =>
          now.difference(st.installedAt).inDays >= 30 &&
          ((st.lastUsedAt != null &&
                  now.difference(st.lastUsedAt!).inDays >= 30) ||
              (st.lastUsedAt == null && usagePermissionGranted)) &&
          st.usageMinutes == 0,
    );
    final activeRetained = installedSame.any(
      (st) =>
          now.difference(st.installedAt).inDays >= 7 &&
          (st.weeklyOpens >= 1 || st.usageMinutes > 0 || st.lastUsedAt != null),
    );
    if (activeRetained && installedSame.length == 1) {
      // 滞回：进满足靠留存7天；缓存满足状态，3天内不因弱信号退出。
      _stateCache[cat] = (RecoCategoryState.a4Satisfied, now);
      return RecoCategoryState.a4Satisfied;
    }
    final cached = _stateCache[cat];
    if (cached != null &&
        cached.$1 == RecoCategoryState.a4Satisfied &&
        now.difference(cached.$2).inDays < 3 &&
        installedSame.isNotEmpty) {
      return RecoCategoryState.a4Satisfied;
    }
    if (dormant) return RecoCategoryState.a10DormantInstalled;
    // A9 用后离开：长期用后卸载且同类无已装。
    final longUninstall = _acts(cat, now, 365, {
      RecoEventType.uninstall,
    }).where((a) => (a.ageMinutes ?? 0) >= 14 * 24 * 60).toList();
    if (longUninstall.isNotEmpty && installedSame.isEmpty) {
      return RecoCategoryState.a9LeftAfterUse;
    }
    // A11 回归：离开90天+后7天内主动搜/看。
    final acts = _activity.where((a) => a.categories.contains(cat)).toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    if (acts.length >= 2) {
      final recent = acts.where(
        (a) =>
            now.difference(a.at).inDays <= 7 &&
            (a.type == RecoEventType.searchIntent ||
                a.type == RecoEventType.detailOpen),
      );
      final before = acts.where((a) => now.difference(a.at).inDays > 90);
      if (recent.isNotEmpty && before.isNotEmpty) {
        return RecoCategoryState.a11Returning;
      }
    }
    // A12 明确讨厌该类某软件。
    if (_acts(cat, now, 365, {RecoEventType.notInterested}).isNotEmpty) {
      return RecoCategoryState.a12Disliked;
    }
    // A3 选购比较：7天看≥4个同类详情或顺序试用。
    final detail7 = _acts(cat, now, 7, {
      RecoEventType.detailOpen,
    }).map((a) => a.itemKey).toSet().length;
    if (detail7 >= 4 || type == RecoCategoryUserType.ordinaryShopping) {
      return RecoCategoryState.a3Shopping;
    }
    // A2 刚产生兴趣。
    final interest = _acts(cat, now, 90, {
      RecoEventType.detailOpen,
      RecoEventType.searchIntent,
      RecoEventType.deepBrowse,
    });
    if (interest.isNotEmpty) return RecoCategoryState.a2Interested;
    if (installedSame.isNotEmpty) return RecoCategoryState.a2Interested;
    return RecoCategoryState.a1Unknown;
  }

  /// A14 敏感类别为叠加标记：参数取底层状态，另行标注敏感。
  RecoStateParams effectiveStateParamsFor(RecoItem item, DateTime now) {
    final state = categoryStateFor(item, now);
    var params = recoStateTable[state]!;
    if (state == RecoCategoryState.a9LeftAfterUse) {
      // A9 系数90天内0.4、之后回升到0.8。
      final cats = categoryKeysOf(item);
      final last = _acts(cats.first, now, 3650, {RecoEventType.uninstall});
      if (last.isNotEmpty && now.difference(last.last.at).inDays > 90) {
        params = RecoStateParams(
          coefficient: 0.8,
          quotaPer10: params.quotaPer10,
          homeQuota: params.homeQuota,
          exploreRatio: params.exploreRatio,
          qualityGate: params.qualityGate,
          negativeFactor: params.negativeFactor,
        );
      }
    }
    return params;
  }

  bool isSensitiveItem(RecoItem item) =>
      categoryKeysOf(item).any(isSensitiveCategory);

  // ---- D 类关系判定 ----

  RecoItemRelation relationFor(RecoItem item, DateTime now) => _cached(
    'rel|${item.key}|${now.year}-${now.month}-${now.day}',
    () => _relationFor(item, now),
  );

  RecoItemRelation _relationFor(RecoItem item, DateTime now) {
    if (notInterestedItems.contains(item.key) ||
        hiddenAuthors.contains(item.ownerKey)) {
      return RecoItemRelation.d13NotInterested;
    }
    final st = installed[item.key];
    if (st != null) {
      final dormant =
          now.difference(st.installedAt).inDays >= 30 &&
          (st.lastUsedAt == null ||
              now.difference(st.lastUsedAt!).inDays >= 30);
      return dormant
          ? RecoItemRelation.d9InstalledDormant
          : RecoItemRelation.d8InstalledActive;
    }
    if (starred.contains(item.key) || favorited.contains(item.key)) {
      return RecoItemRelation.d6Starred;
    }
    final un = _uninstalled[item.key];
    if (un != null && un.reinstalledAt != null && un.fullyRestored) {
      return RecoItemRelation.d12ReinstalledRetained;
    }
    if (un != null) {
      final ageAtUninstall = un.itemPenalty >= 8;
      if (ageAtUninstall && now.difference(un.at).inDays < 90) {
        return RecoItemRelation.d10SecUninstalled;
      }
      if (un.itemPenalty <= 4) return RecoItemRelation.d11LeftAfterLongUse;
    }
    final acts = _activity.where((a) => a.itemKey == item.key).toList();
    if (acts.any((a) => a.type == RecoEventType.share)) {
      return RecoItemRelation.d14Shared;
    }
    if (acts.any((a) => a.type == RecoEventType.downloadComplete) &&
        !acts.any((a) => a.type == RecoEventType.installSuccess)) {
      return RecoItemRelation.d7DownloadedNotInstalled;
    }
    if ((_longDwellNoDownload[item.key] ?? 0) >= 3) {
      return RecoItemRelation.d5LongViewNoDownload;
    }
    if (acts.any((a) => a.type == RecoEventType.detailOpen)) {
      return RecoItemRelation.d4ViewedNoDownload;
    }
    final impressions = impressionCount(item.key, now);
    if (impressions >= 5) return RecoItemRelation.d3ExposedManyNoClick;
    if (impressions >= 1) return RecoItemRelation.d2ExposedNoClick;
    return RecoItemRelation.d1Unseen;
  }

  int impressionCount(String fullName, DateTime now) {
    final list = _impressions[fullName.toLowerCase()];
    if (list == null) return 0;
    return list.where((t) => now.difference(t).inDays < 7).length;
  }

  // ---- 事件记账 ----

  void applyEvent(RecoEvent e) {
    if (pausedLearning) return; // 无痕：不记录、不学习
    // 事件去重：重复上报只记一次。
    if (e.eventId.isNotEmpty && !_seenEventIds.add(e.eventId)) return;
    if (_seenEventIds.length > 5000) _seenEventIds.clear();
    // 有效曝光定义：可视比例>=50%且停留>=800ms才算（旧埋点null按有效）。
    if (e.type == RecoEventType.impression &&
        e.visibleRatio != null &&
        (e.visibleRatio! < 0.5 || e.dwellMs < 800)) {
      return;
    }
    // 系统自动行为不冒充主动喜欢：弱信号自动事件不学习。
    if (e.isAutomatic &&
        const {
          RecoEventType.impression,
          RecoEventType.detailOpen,
          RecoEventType.cardDwell,
          RecoEventType.skip,
          RecoEventType.detailDwell,
          RecoEventType.deepBrowse,
        }.contains(e.type)) {
      return;
    }
    // 点击去重：同一软件30秒内重复点开只记一次。
    if (e.type == RecoEventType.detailOpen) {
      final last = _lastClickAt[e.item.key];
      if (last != null && e.at.difference(last).inSeconds < 30) return;
      _lastClickAt[e.item.key] = e.at;
    }
    final item = e.item;
    final at = e.at;
    _applyingExplore = e.isExplore;
    _profileVersion++;
    checkPendingRestores(at);
    // 新鲜偏好识别计数（在记账前判定陌生/熟悉）。
    final catsNow = categoryKeysOf(item);
    final knownCats = <String>{
      ..._seenCategoryExposures.keys,
      for (final st in installed.values) ...categoryKeysOf(st.item),
    };
    final isNovelCategory =
        catsNow.isNotEmpty && !catsNow.any(knownCats.contains);
    const positiveTypes = {
      RecoEventType.detailOpen,
      RecoEventType.deepBrowse,
      RecoEventType.downloadComplete,
      RecoEventType.installSuccess,
      RecoEventType.star,
      RecoEventType.favorite,
    };
    if (positiveTypes.contains(e.type)) {
      if (isNovelCategory) {
        _novelPositive++;
      } else {
        _familiarPositive++;
      }
    }
    if ((e.type == RecoEventType.skip ||
            (e.type == RecoEventType.cardDwell && e.dwellMs < 800)) &&
        !isNovelCategory) {
      _familiarSkip++;
    }
    if (e.type == RecoEventType.impression) {
      unknownTopics.recordAll(item.topics);
      for (final c in catsNow) {
        _seenCategoryExposures[c] = (_seenCategoryExposures[c] ?? 0) + 1;
      }
      if (item.ownerKey.isNotEmpty) {
        _seenAuthorExposures[item.ownerKey] =
            (_seenAuthorExposures[item.ownerKey] ?? 0) + 1;
      }
    }
    switch (e.type) {
      case RecoEventType.impression:
        metrics.impressions++;
        if (extractDesignFeatures(item).features.isNotEmpty) {
          metrics.designKnownImpressions++;
        }
        if (e.isExplore) metrics.exploreImpressions++;
        if (installed.values.any(
          (st) => isSameCategory(st.item, item, config),
        )) {
          metrics.sameCategoryImpressions++;
        }
      case RecoEventType.detailOpen:
        metrics.clicks++;
        if (e.isExplore) {
          metrics.exploreClicks++;
          metrics.exploreAccepted++;
          metrics.crossCategoryExplorations++;
        }
      case RecoEventType.downloadComplete:
        metrics.downloads++;
        if (_downloadedOnce.add(item.key)) metrics.newAppDiscoveries++;
        if (e.isExplore) metrics.exploreAccepted++;
      case RecoEventType.installSuccess:
      case RecoEventType.reinstall:
        metrics.installs++;
      case RecoEventType.retained7Days:
        metrics.retained7++;
      case RecoEventType.usage:
        final st = installed[item.key];
        if (st != null && at.difference(st.installedAt).inDays >= 90) {
          metrics.longTermInstalled++;
          if (e.weeklyOpens >= 1 || e.usageMinutes > 0) {
            metrics.longTermEffectiveUses++;
          }
        }
      case RecoEventType.uninstall:
        final st = installed[item.key];
        if (st != null && at.difference(st.installedAt).inMinutes <= 10) {
          metrics.secUninstalls++;
        }
      default:
        break;
    }
    // 活动账本（专业判定用，只存本机，保留上限防无限增长）。
    const tracked = {
      RecoEventType.downloadComplete,
      RecoEventType.installSuccess,
      RecoEventType.reinstall,
      RecoEventType.uninstall,
      RecoEventType.deepBrowse,
      RecoEventType.searchIntent,
      RecoEventType.star,
      RecoEventType.share,
      RecoEventType.usage,
      RecoEventType.retained7Days,
      RecoEventType.detailOpen,
      RecoEventType.notInterested,
    };
    if (tracked.contains(e.type) ||
        (e.type == RecoEventType.detailDwell && e.dwellMs >= 15000)) {
      final usedBefore = _activity.any(
        (a) => a.itemKey == item.key && _usedTypes.contains(a.type),
      );
      final installedState = installed[item.key];
      _activity.add(
        _Activity(
          e.type == RecoEventType.detailDwell
              ? RecoEventType.deepBrowse
              : e.type,
          item.key,
          categoryKeysOf(item),
          at,
          usedBefore: usedBefore,
          ageMinutes: installedState == null
              ? null
              : at.difference(installedState.installedAt).inMinutes,
        ),
      );
      if (_activity.length > 1000) {
        _activity.removeRange(0, _activity.length - 1000);
      }
    }
    // 设计偏好学习：强正信号学设计，明确讨厌设计才负学。
    final designStrength = switch (e.type) {
      RecoEventType.installSuccess || RecoEventType.reinstall => 1.0,
      RecoEventType.star || RecoEventType.share => 0.8,
      RecoEventType.favorite || RecoEventType.downloadComplete => 0.6,
      RecoEventType.retained7Days => 0.8,
      _ => 0.0,
    };
    if (designStrength > 0 && !e.isAutomatic) {
      _learnDesign(item, designStrength);
    }
    if (e.type == RecoEventType.notInterested &&
        e.notInterestedReason == RecoNotInterestedReason.dislikeDesign) {
      _learnDesign(item, -1.0);
    }
    switch (e.type) {
      case RecoEventType.impression:
        (_impressions[item.key] ??= []).add(at);
        if (_impressions[item.key]!.length > 50) {
          _impressions[item.key] = _impressions[item.key]!.sublist(25);
        }
      case RecoEventType.cardDwell:
        weakEventCount++;
        if (e.dwellMs < 800) {
          _applySkip(e);
        } else if (e.dwellMs >= 4000) {
          _applyBase(
            item,
            0.8 * _dwellFactor * positionBiasFactor(e.position),
            at,
          );
        } else if (e.dwellMs >= 1500) {
          _applyBase(
            item,
            0.3 * _dwellFactor * positionBiasFactor(e.position),
            at,
          );
        }
      case RecoEventType.skip:
        weakEventCount++;
        _applySkip(e);
      case RecoEventType.detailOpen:
        weakEventCount++;
        _applyBase(item, 1 * positionBiasFactor(e.position), at);
      case RecoEventType.detailDwell:
        weakEventCount++;
        if (e.dwellMs < 2000 && !e.scrolled) {
          _applyBase(item, -1.5, at, categoryFactor: 0.2, authorFactor: 0);
        } else {
          var base = e.dwellMs >= 15000 ? 2.0 : 1.0;
          if (!e.scrolled) base *= 0.6;
          base *= _dwellFactor * positionBiasFactor(e.position);
          final count = (_longDwellNoDownload[item.key] ?? 0) + 1;
          _longDwellNoDownload[item.key] = count;
          if (e.dwellMs >= 15000 && count >= 3) {
            // 反复久看不下：有顾虑，转弱负并减少该软件曝光（类别保留）。
            _applyBase(item, -0.8, at, itemOnly: true);
          } else {
            _applyBase(item, base, at);
          }
        }
      case RecoEventType.detailBounce:
        _applyBase(item, -1.5, at, categoryFactor: 0.2, authorFactor: 0);
      case RecoEventType.deepBrowse:
        weakEventCount++;
        _applyBase(
          item,
          1.5 * positionBiasFactor(e.position),
          at,
          authorFactor: 0.5,
        );
      case RecoEventType.revisit:
        _applyBase(item, 2, at);
      case RecoEventType.searchIntent:
        sessionSearchCategories.addAll(categoryKeysOf(item));
        // 只进短期：用小分 + 弱信号长期因子自然实现。
        _applyBase(item, 0.5, at, authorFactor: 0);
      case RecoEventType.star:
        strongEventCount++;
        starred.add(item.key);
        _applyBase(item, 4, at, authorFactor: 0.5);
      case RecoEventType.unstar:
        // 回滚原加分，不额外重罚。
        starred.remove(item.key);
        _applyBase(item, -3, at, authorFactor: 0.5);
      case RecoEventType.favorite:
        strongEventCount++;
        favorited.add(item.key);
        _applyBase(item, 3, at);
      case RecoEventType.unfavorite:
        favorited.remove(item.key);
        _applyBase(item, -2.5, at);
      case RecoEventType.share:
        strongEventCount++;
        _applyBase(item, 4 * (e.forOther ? 0.6 : 1), at);
      case RecoEventType.followAuthor:
        strongEventCount++;
        if (item.ownerKey.isNotEmpty) {
          _add(
            _authorShort,
            _authorLong,
            item.ownerKey,
            4,
            at,
            cap: config.authorCap,
            floor: config.authorFloor,
          );
        }
      case RecoEventType.downloadStart:
        // 只是意图，记小分；完成/安装再补，取消不重罚。
        _applyBase(item, 1, at);
      case RecoEventType.downloadComplete:
        _creditDownload(e, 2.5);
      case RecoEventType.downloadCancel:
        final n = (_downloadCancels[item.key] ?? 0) + 1;
        _downloadCancels[item.key] = n;
        if (n >= 2) _applyBase(item, -3, at, categoryFactor: 0.3);
      case RecoEventType.downloadFail:
      case RecoEventType.installFail:
        // 网络/签名/空间问题不是讨厌，记 0 分。
        break;
      case RecoEventType.installSuccess:
        _applyInstall(e);
      case RecoEventType.reinstall:
        _applyInstall(e, isReinstall: true);
      case RecoEventType.retained7Days:
        strongEventCount++;
        final s = installed[item.key];
        if (s != null) s.lastUsedAt ??= at;
        _applyBase(item, 4, at);
        checkPendingRestores(at);
      case RecoEventType.usage:
        final s = installed[item.key];
        if (s != null) {
          s.lastUsedAt = at;
          s.weeklyOpens = e.weeklyOpens;
          s.usageMinutes = e.usageMinutes;
          s.activeDays30 = e.activeDays30;
          s.sessions30 = e.sessions30;
          if (e.isDefaultApp) s.isDefaultApp = true;
          if (e.updateInstalled) {
            s.updateInstalls++;
            s.lastUpdateAt = at;
          }
        }
        // 按类别常态归一记分，只记增量；90天后封顶，主要影响满足度。
        final kind = usageKindOf(item);
        var score = switch (kind) {
          RecoUsageKind.duration =>
            usageScore(e.usageMinutes) + (e.weeklyOpens >= 3 ? 1.0 : 0.0),
          RecoUsageKind.frequency =>
            (e.weeklyOpens.clamp(0, 14) / 14 * 3) +
                (e.activeDays30.clamp(0, 30) / 30 * 2),
          RecoUsageKind.backgroundRetention => (e.isDefaultApp ? 3.0 : 1.5),
          RecoUsageKind.essentialLowFrequency => 2.0,
        };
        if (s != null && at.difference(s.installedAt).inDays >= 90) {
          score = math.min(score, 3.0);
        }
        final credited = _usageCredited[item.key] ?? 0;
        if (score > credited) {
          _applyBase(item, score - credited, at);
          _usageCredited[item.key] = score;
        }
      case RecoEventType.updateKept:
        final s = installed[item.key];
        if (s != null) {
          s.updateInstalls++;
          s.lastUpdateAt = at;
          s.lastUsedAt ??= at;
        }
        _applyBase(item, 2, at);
      case RecoEventType.notInterested:
        notInterestedItems.add(item.key);
        // 原因决定罚哪一层，不一刀切罚类别。
        switch (e.notInterestedReason) {
          case RecoNotInterestedReason.alreadyHave:
            _applyBase(item, -8, at, itemOnly: true);
          case RecoNotInterestedReason.tooLarge:
            _add(
              _attrShort,
              _attrLong,
              'size:large',
              -4,
              at,
              cap: 6,
              floor: -6,
              marginal: false,
            );
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.noChinese:
            _add(
              _attrShort,
              _attrLong,
              'no-chinese',
              -4,
              at,
              cap: 6,
              floor: -6,
              marginal: false,
            );
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.hasAds:
            _add(
              _attrShort,
              _attrLong,
              'ads',
              -4,
              at,
              cap: 6,
              floor: -6,
              marginal: false,
            );
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.requiresRoot:
            _add(
              _attrShort,
              _attrLong,
              'root',
              -4,
              at,
              cap: 6,
              floor: -6,
              marginal: false,
            );
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.dislikeAuthor:
            if (item.ownerKey.isNotEmpty) {
              _add(
                _authorShort,
                _authorLong,
                item.ownerKey,
                -6,
                at,
                cap: config.authorCap,
                floor: config.authorFloor,
                marginal: false,
              );
            }
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.notNow:
            notInterestedItems.remove(item.key);
            _snoozedUntil[item.key] = at.add(const Duration(days: 7));
            _applyBase(item, -2, at, itemOnly: true);
          case RecoNotInterestedReason.dislikeDesign:
            _applyBase(item, -4, at, categoryFactor: 0.125, authorFactor: 0);
          case RecoNotInterestedReason.generic:
            _applyBase(item, -8, at, categoryFactor: 0.375, authorFactor: 0.1);
        }
      case RecoEventType.hideAuthor:
        if (item.ownerKey.isNotEmpty) {
          hiddenAuthors.add(item.ownerKey);
          _add(
            _authorShort,
            _authorLong,
            item.ownerKey,
            -10,
            at,
            cap: config.authorCap,
            floor: config.authorFloor,
            marginal: false,
          );
        }
      case RecoEventType.hideTopic:
        final key = e.hideTopicKey.isNotEmpty
            ? normalizeCategoryKey(e.hideTopicKey)
            : (categoryKeysOf(item).isEmpty ? '' : categoryKeysOf(item).first);
        if (key.isNotEmpty) {
          hiddenTopics.add(key);
          _add(
            _catShort,
            _catLong,
            key,
            -10,
            at,
            cap: config.categoryCap,
            floor: config.categoryFloor,
            marginal: false,
          );
        }
      case RecoEventType.report:
        notInterestedItems.add(item.key);
        _applyBase(item, -10, at, itemOnly: true);
      case RecoEventType.deleteInstaller:
        _applyBase(item, -3, at, categoryFactor: 0.3);
      case RecoEventType.uninstall:
        _applyUninstall(e);
    }
    _applyingExplore = false;
  }

  void _applySkip(RecoEvent e) {
    final cats = categoryKeysOf(e.item);
    final primary = cats.isEmpty ? '' : cats.first;
    final sameStreak =
        primary.isNotEmpty &&
        primary == _lastSkipCategory &&
        _lastSkipAt != null &&
        e.at.difference(_lastSkipAt!).inMinutes < 30;
    _skipStreak = sameStreak ? _skipStreak + 1 : 1;
    _lastSkipCategory = primary;
    _lastSkipAt = e.at;
    if (_skipStreak == 1) {
      _applyBase(
        e.item,
        -0.6 * effectiveStateParamsFor(e.item, e.at).negativeFactor,
        e.at,
        authorFactor: 0,
      );
    } else {
      // 快速连刷同类整串只记一次类别负分，后续只记软件小分。
      _applyBase(e.item, -0.2, e.at, itemOnly: true);
    }
  }

  void _creditDownload(RecoEvent e, double base) {
    final last = _downloadCreditedAt[e.item.key];
    if (last != null && e.at.difference(last).inDays < 7) return; // 7 天去重
    _downloadCreditedAt[e.item.key] = e.at;
    var b = base * _batchFactor(e) * (e.forOther ? 0.6 : 1);
    _applyBase(
      e.item,
      b,
      e.at,
      categoryFactor: e.exactNameSearch ? 0.25 : 0.5,
      forceLong: true,
    );
  }

  void _applyInstall(RecoEvent e, {bool isReinstall = false}) {
    final item = e.item;
    strongEventCount++;
    installed[item.key] = InstalledState(item: item, installedAt: e.at);
    _longDwellNoDownload.remove(item.key);
    final prior = _uninstalled[item.key];
    if (isReinstall || prior != null) {
      // 重装：先回补一半惩罚，留存 7 天回满再 +1（checkPendingRestores）。
      if (prior != null && !prior.halfRestored) {
        prior.reinstalledAt = e.at;
        prior.halfRestored = true;
        _applyBase(
          item,
          prior.itemPenalty / 2,
          e.at,
          categoryFactor: prior.itemPenalty == 0
              ? 0.5
              : (prior.categoryPenalty / prior.itemPenalty),
          authorFactor: 0.25,
        );
      } else {
        _applyBase(item, 3, e.at);
      }
      return;
    }
    // 下载已记 2.5 时安装只补 3.5，总量 6，不重复记满分。
    final credited = _downloadCreditedAt[item.key];
    final alreadyCredited =
        credited != null && e.at.difference(credited).inDays < 7;
    final base =
        (alreadyCredited ? 3.5 : 6.0) *
        _batchFactor(e) *
        (e.forOther ? 0.6 : 1);
    _applyBase(
      item,
      base,
      e.at,
      categoryFactor: e.exactNameSearch ? 0.25 : 0.5,
      marginal: !alreadyCredited,
    );
  }

  void _applyUninstall(RecoEvent e) {
    final item = e.item;
    // 可靠性冲突覆盖：秒卸/卸载（0.95）覆盖此前停留弱加分（0.45）。
    // 旧版回滚/批量卸载不是讨厌，不覆盖。
    if (!e.rollbackToOldVersion && e.batchSize < config.batchThreshold) {
      final shortW = _itemShort[item.key];
      if (shortW != null && shortW.value > 0) shortW.value = 0;
      for (final c in categoryKeysOf(item)) {
        final cw = _catShort[c];
        if (cw != null && cw.value > 0) cw.value *= 0.5;
      }
    }
    final state = installed.remove(item.key);
    _usageCredited.remove(item.key);
    final age = state == null ? null : e.at.difference(state.installedAt);

    // 换代：已有同类替代品在装（装 B 卸 A）→ 类别不降反升。
    final hasReplacement = installed.values.any(
      (s) => isSameCategory(s.item, item, config),
    );

    double itemPenalty;
    double categoryPenalty;
    if (e.rollbackToOldVersion) {
      itemPenalty = 1;
      categoryPenalty = 0;
    } else if (e.batchSize >= config.batchThreshold) {
      itemPenalty = 1;
      categoryPenalty = 0.5;
    } else if (e.afterUpdate) {
      itemPenalty = 5;
      categoryPenalty = 1.5;
    } else if (age != null && age.inMinutes <= 10) {
      itemPenalty = 8; // 秒卸：软件罚最重
      categoryPenalty = 4; // 类别可减成负（用户定版占比高）
    } else if (age != null && age.inDays < 1) {
      itemPenalty = 7;
      categoryPenalty = 3.5;
    } else if (age != null && age.inDays >= 14) {
      itemPenalty = 4; // 长期用后卸载：多半需求结束，负分衰减更快
      categoryPenalty = 2;
    } else {
      itemPenalty = 6;
      categoryPenalty = 3;
    }
    if (e.forOther) categoryPenalty *= 0.5;
    // A类状态负分倍率：测评型类别负×0.3、不满意型×1.3 等（第十节）。
    categoryPenalty *= effectiveStateParamsFor(item, e.at).negativeFactor;

    if (hasReplacement && !e.rollbackToOldVersion) {
      // 只罚被换掉的软件，类别需求被确认。
      _applyBase(item, -itemPenalty, e.at, itemOnly: true);
      final cats = categoryKeysOf(item);
      for (final c in cats) {
        _add(
          _catShort,
          _catLong,
          c,
          1 / math.sqrt(cats.length),
          e.at,
          cap: config.categoryCap,
          floor: config.categoryFloor,
        );
      }
      _uninstalled[item.key] = _UninstallState(
        item: item,
        at: e.at,
        itemPenalty: itemPenalty,
        categoryPenalty: 0,
      );
      return;
    }

    // 只动该软件的类别/作者/语言——修掉 v1 全话题减分 bug。
    final cats = categoryKeysOf(item);
    _add(
      _itemShort,
      _itemLong,
      item.key,
      -itemPenalty,
      e.at,
      cap: config.itemCap,
      floor: config.itemFloor,
      marginal: false,
    );
    if (cats.isNotEmpty && categoryPenalty > 0) {
      final per = -categoryPenalty / math.sqrt(cats.length);
      for (final c in cats) {
        _add(
          _catShort,
          _catLong,
          c,
          per,
          e.at,
          cap: config.categoryCap,
          floor: config.categoryFloor,
          marginal: false,
        );
      }
    }
    if (item.ownerKey.isNotEmpty) {
      _add(
        _authorShort,
        _authorLong,
        item.ownerKey,
        -itemPenalty * 0.15,
        e.at,
        cap: config.authorCap,
        floor: config.authorFloor,
        marginal: false,
      );
    }
    _uninstalled[item.key] = _UninstallState(
      item: item,
      at: e.at,
      itemPenalty: itemPenalty,
      categoryPenalty: categoryPenalty,
    );
  }

  /// 重装留存满 7 天：回补剩余一半惩罚并额外 +1（略高于正常）。
  void checkPendingRestores(DateTime now) {
    for (final u in _uninstalled.values) {
      if (!u.halfRestored || u.fullyRestored || u.reinstalledAt == null) {
        continue;
      }
      if (now.difference(u.reinstalledAt!).inDays < 7) continue;
      if (!installed.containsKey(u.item.key)) continue;
      u.fullyRestored = true;
      _applyBase(
        u.item,
        u.itemPenalty / 2 + 1,
        now,
        categoryFactor: u.itemPenalty == 0
            ? 0.5
            : (u.categoryPenalty / u.itemPenalty),
        authorFactor: 0.25,
      );
    }
  }

  void clearSessionSearch() => sessionSearchCategories.clear();

  void clearAll() {
    _itemShort.clear();
    _itemLong.clear();
    _catShort.clear();
    _catLong.clear();
    _authorShort.clear();
    _authorLong.clear();
    _langShort.clear();
    _langLong.clear();
    installed.clear();
    _uninstalled.clear();
    starred.clear();
    favorited.clear();
    notInterestedItems.clear();
    hiddenAuthors.clear();
    hiddenTopics.clear();
    _impressions.clear();
    sessionSearchCategories.clear();
    weakEventCount = 0;
    strongEventCount = 0;
    _activity.clear();
    manualCategoryType.clear();
    _attrShort.clear();
    _attrLong.clear();
    _snoozedUntil.clear();
    _novelPositive = 0;
    _familiarPositive = 0;
    _familiarSkip = 0;
    _seenCategoryExposures.clear();
    _seenAuthorExposures.clear();
    _categoryRecommendDays.clear();
    _tasteRefreshUntil = null;
    designPreferences.clear();
    blockedDesignValues.clear();
    explicitKindInterests.clear();
    _seenEventIds.clear();
    _lastClickAt.clear();
    _downloadedOnce.clear();
  }

  // ---- 持久化（Map 可直接 JSON 编码，由主源码落盘） ----

  Map<String, Object?> toMap() {
    Map<String, Object?> dump(Map<String, _Weight> m) => {
      for (final e in m.entries)
        e.key: [
          e.value.value,
          e.value.updatedAt.toIso8601String(),
          e.value.positiveCount,
        ],
    };
    return {
      'v': profileVersion,
      'itemShort': dump(_itemShort), 'itemLong': dump(_itemLong),
      'catShort': dump(_catShort), 'catLong': dump(_catLong),
      'authorShort': dump(_authorShort), 'authorLong': dump(_authorLong),
      'langShort': dump(_langShort), 'langLong': dump(_langLong),
      'attrShort': dump(_attrShort), 'attrLong': dump(_attrLong),
      'starred': starred.toList(), 'favorited': favorited.toList(),
      'notInterested': notInterestedItems.toList(),
      'hiddenAuthors': hiddenAuthors.toList(),
      'hiddenTopics': hiddenTopics.toList(),
      'weak': weakEventCount, 'strong': strongEventCount,
      'novelPositive': _novelPositive,
      'familiarPositive': _familiarPositive,
      'familiarSkip': _familiarSkip,
      'seenCategoryExposures': _seenCategoryExposures,
      'seenAuthorExposures': _seenAuthorExposures,
      'categoryRecommendDays': {
        for (final e in _categoryRecommendDays.entries)
          e.key: [for (final d in e.value) d.toIso8601String()],
      },
      'tasteRefreshUntil': _tasteRefreshUntil?.toIso8601String(),
      'designPreferences': {
        for (final e in designPreferences.entries) e.key.name: e.value,
      },
      'blockedDesignValues': blockedDesignValues.toList(),
      'explicitKindInterests': explicitKindInterests
          .map((k) => k.name)
          .toList(),
      'downloadedOnce': _downloadedOnce.toList(),
      'manualCategoryType': {
        for (final e in manualCategoryType.entries) e.key: e.value.index,
      },
      'activity': [
        for (final a in _activity)
          [
            a.type.index,
            a.itemKey,
            a.categories.toList(),
            a.at.toIso8601String(),
            a.usedBefore,
            a.ageMinutes,
          ],
      ],
      // installed/uninstalled 含 RecoItem，由主源码用现有安装记录重建，
      // 避免在本模块里重复序列化仓库字段。
    };
  }

  void loadMap(Map<String, Object?> map) {
    // 画像迁移：v1旧权重有全话题减分污染，乘0.3打折迁入；
    // v2缺设计字段时默认空，不猜。回滚开关见 rollbackEnabled。
    final legacy = map['recommendTopicWeights'];
    if (legacy is Map && map['catLong'] == null) {
      legacy.forEach((k, v) {
        if (v is num) {
          _catLong[normalizeCategoryKey('$k')] = _Weight(
            v.toDouble() * 0.3,
            DateTime.now(),
          );
        }
      });
    }
    final designPrefs = map['designPreferences'];
    if (designPrefs is Map) {
      designPrefs.forEach((k, v) {
        final feature = RecoDesignFeature.values
            .where((f) => f.name == '$k')
            .firstOrNull;
        if (feature != null && v is Map) {
          designPreferences[feature] = {
            for (final e in v.entries) '${e.key}': (e.value as num).toDouble(),
          };
        }
      });
    }
    final blocked = map['blockedDesignValues'];
    if (blocked is List) {
      blockedDesignValues.addAll(blocked.map((e) => '$e'));
    }
    final kinds = map['explicitKindInterests'];
    if (kinds is List) {
      for (final k in kinds) {
        final kind = RecoItemKind.values
            .where((v) => v.name == '$k')
            .firstOrNull;
        if (kind != null) explicitKindInterests.add(kind);
      }
    }
    final downloaded = map['downloadedOnce'];
    if (downloaded is List) {
      _downloadedOnce.addAll(downloaded.map((e) => '$e'));
    }
    void load(String name, Map<String, _Weight> target) {
      final raw = map[name];
      if (raw is! Map) return;
      raw.forEach((k, v) {
        if (v is List && v.length >= 2) {
          target['$k'] = _Weight(
            (v[0] as num).toDouble(),
            DateTime.tryParse('${v[1]}') ?? DateTime.now(),
            positiveCount: v.length > 2 ? (v[2] as num).toInt() : 0,
          );
        }
      });
    }

    load('itemShort', _itemShort);
    load('itemLong', _itemLong);
    load('catShort', _catShort);
    load('catLong', _catLong);
    load('authorShort', _authorShort);
    load('authorLong', _authorLong);
    load('langShort', _langShort);
    load('langLong', _langLong);
    load('attrShort', _attrShort);
    load('attrLong', _attrLong);
    void loadSet(String name, Set<String> target) {
      final raw = map[name];
      if (raw is List) target.addAll(raw.map((e) => '$e'));
    }

    loadSet('starred', starred);
    loadSet('favorited', favorited);
    loadSet('notInterested', notInterestedItems);
    loadSet('hiddenAuthors', hiddenAuthors);
    loadSet('hiddenTopics', hiddenTopics);
    weakEventCount = (map['weak'] as num?)?.toInt() ?? 0;
    _novelPositive = (map['novelPositive'] as num?)?.toInt() ?? 0;
    _familiarPositive = (map['familiarPositive'] as num?)?.toInt() ?? 0;
    _familiarSkip = (map['familiarSkip'] as num?)?.toInt() ?? 0;
    void loadCounts(String name, Map<String, int> target) {
      final raw = map[name];
      if (raw is Map) {
        raw.forEach((k, v) => target['$k'] = (v as num).toInt());
      }
    }

    loadCounts('seenCategoryExposures', _seenCategoryExposures);
    loadCounts('seenAuthorExposures', _seenAuthorExposures);
    final recDays = map['categoryRecommendDays'];
    if (recDays is Map) {
      recDays.forEach((k, v) {
        if (v is List) {
          _categoryRecommendDays['$k'] = [
            for (final d in v)
              if (DateTime.tryParse('$d') != null) DateTime.parse('$d'),
          ];
        }
      });
    }
    _tasteRefreshUntil = DateTime.tryParse('${map['tasteRefreshUntil'] ?? ''}');
    strongEventCount = (map['strong'] as num?)?.toInt() ?? 0;
    final manual = map['manualCategoryType'];
    if (manual is Map) {
      manual.forEach((k, v) {
        final idx = (v as num).toInt();
        if (idx >= 0 && idx < RecoCategoryUserType.values.length) {
          manualCategoryType['$k'] = RecoCategoryUserType.values[idx];
        }
      });
    }
    final activity = map['activity'];
    if (activity is List) {
      for (final row in activity) {
        if (row is List && row.length >= 4) {
          final idx = (row[0] as num).toInt();
          if (idx < 0 || idx >= RecoEventType.values.length) continue;
          _activity.add(
            _Activity(
              RecoEventType.values[idx],
              '${row[1]}',
              (row[2] as List).map((e) => '$e').toSet(),
              DateTime.tryParse('${row[3]}') ?? DateTime.now(),
              usedBefore: row.length > 4 && row[4] == true,
              ageMinutes: row.length > 5 ? (row[5] as num?)?.toInt() : null,
            ),
          );
        }
      }
    }
  }
}

// ---------------------------------------------------------------- 打分与重排

class ScoredReco {
  ScoredReco({
    required this.item,
    required this.score,
    required this.reasons,
    required this.isExplore,
    required this.breakdown,
  });
  final RecoItem item;
  final double score;
  final List<String> reasons;
  final bool isExplore;
  final Map<String, double> breakdown;
}

double _tanh(double x) {
  final e = math.exp(2 * x.clamp(-10, 10));
  return (e - 1) / (e + 1);
}

/// 质量分 0~1：只用可核实字段，无数据不编造。
double qualityScore(RecoItem item) {
  var q = 0.0;
  q += 0.40 * (math.log(item.stars + 1) / math.log(100000)).clamp(0, 1);
  q +=
      0.20 * (math.log(item.downloadCount + 1) / math.log(1000000)).clamp(0, 1);
  q += 0.10 * (math.log(item.forks + 1) / math.log(10000)).clamp(0, 1);
  if (item.description.trim().length >= 20) q += 0.10;
  if (item.licenseName.isNotEmpty) q += 0.05;
  if (item.hasAndroidInstaller) q += 0.15;
  if (item.isFork == true) q -= 0.15;
  return q.clamp(0, 1).toDouble();
}

double freshnessScore(RecoItem item, DateTime now) {
  final dates = [item.pushedAt, item.latestDate].whereType<DateTime>().toList();
  double base;
  if (dates.isEmpty) {
    base = 0.3;
  } else {
    dates.sort();
    final ageDays = now.difference(dates.last).inDays;
    base = ageDays < 0
        ? 1
        : ageDays > 730
        ? 0
        : math.exp(-ageDays / 270).toDouble();
  }
  // v2.1 新鲜分：新发布/大版本30天内加成、星标增速加成。
  var bonus = 0.0;
  for (final d in [item.createdAt, item.majorUpdateAt]) {
    if (d == null) continue;
    final age = now.difference(d).inDays;
    if (age >= 0 && age <= 30) bonus += 0.25 * (1 - age / 30);
  }
  final growth = item.starGrowth30d;
  if (growth != null && growth > 0) {
    bonus +=
        0.15 * (math.log(1 + growth) / math.log(10001)).clamp(0, 1).toDouble();
  }
  return (base + bonus).clamp(0, 1).toDouble();
}

bool isFreshRelease(RecoItem item, DateTime now) {
  for (final d in [item.createdAt, item.majorUpdateAt, item.latestDate]) {
    if (d == null) continue;
    final age = now.difference(d).inDays;
    if (age >= 0 && age <= 30) return true;
  }
  return false;
}

double _installableScore(RecoItem item) {
  if (item.hasAndroidInstaller) return 1;
  if (item.installerUnknown) return 0.4;
  return 0;
}

/// 多目标打分 + MMR 重排 + 滑动窗口配额 + 探索位穿插。
///
/// - 已装/已星标/已收藏/不感兴趣/屏蔽作者话题：排除（种子场景除外，
///   种子本身由调用方处理，不应混进候选）。
/// - personalized=false 或画像为空：热门+质量+新鲜+多样性兜底。
/// - surface=search/categoryPage：不限量、不压制（明确意图优先）。
/// - seedItem 非空（相关推荐）：与种子同类者相关性加成且不受配额限，
///   其余仍受窗口配额。
List<ScoredReco> rankRecommendations(
  List<RecoItem> items, {
  required RecoProfile profile,
  required DateTime now,
  bool personalized = true,
  RecoSurface surface = RecoSurface.home,
  RecoItem? seedItem,
  int? limit,
  RecoDeviceContext device = const RecoDeviceContext(),
  Map<String, RecoRecallSource> sourceByKey = const {},
  Map<RecoRecallSource, int> recallQuotas = const {},
  RecoSessionContext sessionContext = RecoSessionContext.normal,
  RecoUserFeatures userFeatures = const RecoUserFeatures(),
  String searchQuery = '',
  RecoItem? contextItem,
}) {
  final config = profile.config;
  profile.checkPendingRestores(now);
  final useProfile = personalized && !profile.isEmpty;
  final intentSurface =
      surface == RecoSurface.search || surface == RecoSurface.categoryPage;

  // 重复折叠：同包名多仓库只保留质量最高的一个正主。
  final deduped = <String, RecoItem>{};
  for (final item in items) {
    final existing = deduped[item.duplicateKey];
    if (existing == null || qualityScore(item) > qualityScore(existing)) {
      deduped[item.duplicateKey] = item;
    }
  }
  var candidates = deduped.values.toList();
  if (candidates.length > config.maxCandidates) {
    candidates.sort((a, b) => qualityScore(b).compareTo(qualityScore(a)));
    candidates = candidates.sublist(0, config.maxCandidates);
  }

  if (profile.rollbackEnabled) {
    // 算法回滚：热门质量+新鲜简单排序，不用画像。
    final simple =
        candidates
            .where((item) => !profile.installed.containsKey(item.key))
            .map(
              (item) => ScoredReco(
                item: item,
                score:
                    qualityScore(item) * 0.6 + freshnessScore(item, now) * 0.4,
                reasons: const ['热门软件'],
                isExplore: false,
                breakdown: {'quality': qualityScore(item)},
              ),
            )
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));
    return limit != null && simple.length > limit
        ? simple.sublist(0, limit)
        : simple;
  }
  final scored = <ScoredReco>[];
  final fatiguedFallback = <RecoItem>[];
  // 按类别签名缓存状态判定，500候选/长期模拟不重复扫账本。
  final stateCacheRank = <String, RecoCategoryState>{};
  final typeCacheRank = <String, RecoCategoryUserType>{};
  final satCacheRank = <String, double>{};
  final profCacheRank = <String, double>{};
  final paramsCacheRank = <String, RecoStateParams>{};
  final confCacheRank = <String, double>{};
  final longTermInstalled = <(InstalledState, LongTermUseAssessment)>[
    for (final st in profile.installed.values)
      if (profile.longTermAssessment(st, now).isLongTerm)
        (st, profile.longTermAssessment(st, now)),
  ];
  String sigOf(RecoItem item) =>
      (categoryKeysOf(item).toList()..sort()).join(',');
  for (final item in candidates) {
    if (profile.installed.containsKey(item.key)) continue;
    if (profile.starred.contains(item.key)) continue;
    if (profile.favorited.contains(item.key)) continue;
    if (profile.notInterestedItems.contains(item.key)) continue;
    if (profile.hiddenAuthors.contains(item.ownerKey)) continue;
    final cats = categoryKeysOf(item);
    if (cats.any(profile.hiddenTopics.contains)) continue;
    if (seedItem != null && item.key == seedItem.key) continue;
    // 软件身份：非应用默认不进精选/相关，明确兴趣或搜索除外。
    final kind = classifyItemKind(item);
    if (!intentSurface &&
        const {
          RecoItemKind.plugin,
          RecoItemKind.theme,
          RecoItemKind.librarySdk,
          RecoItemKind.mirror,
        }.contains(kind) &&
        !profile.explicitKindInterests.contains(kind)) {
      continue;
    }
    final snoozed = profile._snoozedUntil[item.key];
    if (snoozed != null && snoozed.isAfter(now)) continue;
    if (!intentSurface) {
      final today =
          profile._impressions[item.key]
              ?.where((t) => now.difference(t).inHours < 24)
              .length ??
          0;
      if (today >= config.dailyImpressionCap) continue;
      if (profile.impressionCount(item.key, now) >=
          config.weeklyImpressionCap) {
        continue;
      }
      // v2.1 重复疲劳：30天曝光5次没点冷却（关系已变则不冷却）。
      if (profile.impressionCount30(item.key, now) >= 5 &&
          profile.relationFor(item, now) ==
              RecoItemRelation.d3ExposedManyNoClick) {
        fatiguedFallback.add(item);
        continue;
      }
    }
    // 兼容性硬门槛：已知不兼容直接排除，未知降权不冒充。
    if (device.sdkInt != null &&
        item.minSdk != null &&
        item.minSdk! > device.sdkInt!) {
      continue;
    }
    if (device.architecture.isNotEmpty &&
        item.architectures.isNotEmpty &&
        !item.architectures.contains(device.architecture) &&
        !item.architectures.contains('universal')) {
      continue;
    }
    if (item.requiresRoot == true && device.hasRoot == false) continue;
    if (item.requiresGms == true && device.hasGms == false) continue;
    if (device.freeStorageBytes != null &&
        item.sizeBytes != null &&
        item.sizeBytes! > device.freeStorageBytes!) {
      continue;
    }

    var quality = qualityScore(item);
    // 实时数据：有快照时动量/维护分小幅修正质量，过期降置信。
    final growth = snapshotGrowth(item);
    if (item.snapshots.length >= 2) {
      quality =
          (quality * 0.85 +
                  growth.momentumScore * 0.075 +
                  maintenanceHealthScore(item, now) * 0.075)
              .clamp(0, 1)
              .toDouble();
    }
    if (item.archived == true) quality *= 0.3;
    final fresh = freshnessScore(item, now);
    final installable = _installableScore(item);

    // 相关性：类别均值（话题数归一）+ 软件 + 作者 + 语言/3。
    var relevanceRaw = 0.0;
    var bestCategoryWeight = 0.0;
    if (useProfile) {
      if (cats.isNotEmpty) {
        var sum = 0.0;
        for (final c in cats) {
          final w = profile.categoryWeight(c, now);
          sum += w;
          if (w > bestCategoryWeight) bestCategoryWeight = w;
        }
        var catComponent = sum / math.sqrt(cats.length);
        if (profile.tasteRefreshActive(now) && catComponent > 0) {
          catComponent *= 0.5; // 换换口味：旧兴趣降权7天
        }
        relevanceRaw += catComponent;
      }
      relevanceRaw += profile.itemWeight(item.key, now) * 0.8;
      relevanceRaw += profile.authorWeight(item.owner, now) * 0.6;
      relevanceRaw += profile.languageWeight(item.language, now) / 3;
      for (final attr in RecoProfile.attributesOf(item)) {
        relevanceRaw += profile.attributeWeight(attr, now) * 0.5;
      }
      if (seedItem != null) {
        relevanceRaw += categorySimilarity(item, seedItem) * 4;
        if (item.ownerKey.isNotEmpty && item.ownerKey == seedItem.ownerKey) {
          relevanceRaw += 1.5;
        }
      }
    } else if (seedItem != null) {
      relevanceRaw += categorySimilarity(item, seedItem) * 4;
    }
    final relevance = 0.5 + 0.5 * _tanh(relevanceRaw / 6);

    // 探索/新颖：画像外类别 + 质量合格才有探索价值。
    final isExplore = useProfile && bestCategoryWeight <= 0.5;
    final novelty = isExplore ? quality : quality * 0.3;

    // 互补加成：已满足类别的互补类 +15%。
    var complement = 0.0;
    if (useProfile) {
      // 自定义互补表（归一后）+ 标签全表大类互补映射。
      for (final entry in profile.complementMap.entries) {
        final key = normalizeCategoryKey(entry.key);
        final values = entry.value.map(normalizeCategoryKey).toSet();
        final satisfied = profile.installed.values.any(
          (s) => categoryKeysOf(s.item).contains(key),
        );
        if (satisfied && cats.any(values.contains)) complement = 1;
      }
      final candidateMajors = cats
          .map(majorCategoryOf)
          .whereType<String>()
          .toSet();
      for (final st in profile.installed.values) {
        for (final c in categoryKeysOf(st.item)) {
          final major = majorCategoryOf(c);
          if (major == null) continue;
          final complements = categoryComplements[major] ?? const [];
          if (candidateMajors.any(complements.contains)) complement = 1;
        }
      }
    }

    var score =
        config.wRelevance * relevance +
        config.wQuality * quality +
        config.wFreshness * fresh +
        config.wInstallable * installable +
        config.wExplore * novelty +
        config.wComplement * complement;
    if (complement > 0) score *= 1 + config.complementBoost;
    // v2.1 新颖加成：没见过的类别/作者加成，曝光后快速衰减。
    var noveltyBonus = 0.0;
    if (useProfile && !intentSurface) {
      final unseenCats = cats
          .where((c) => (profile._seenCategoryExposures[c] ?? 0) == 0)
          .length;
      if (cats.isNotEmpty && unseenCats == cats.length) noveltyBonus += 0.06;
      if (item.ownerKey.isNotEmpty &&
          (profile._seenAuthorExposures[item.ownerKey] ?? 0) == 0) {
        noveltyBonus += 0.03;
      }
      final seenCount = cats.isEmpty
          ? 0
          : cats
                .map((c) => profile._seenCategoryExposures[c] ?? 0)
                .reduce(math.min);
      noveltyBonus *= math.exp(-seenCount / 3);
      score += noveltyBonus * quality;
    }

    // 设计语言匹配加分封顶15%，未知不罚，跨类别生效。
    final designBonus = useProfile ? profile.designBonusFor(item) : 0.0;
    score += designBonus;
    // A类状态系数：A4 用满足度公式 1-0.85S（S=1 时=0.15 与表一致），
    // 其余状态用配置表系数；主动搜索该类解除压制。
    var satisfaction = 0.0;
    var state = RecoCategoryState.a1Unknown;
    var stateFactor = 1.0;
    var qualityGate = 0.0;
    var longTermFactor = 1.0;
    var dissatisfiedRelease = false;
    if (useProfile && !intentSurface) {
      final sig = sigOf(item);
      state = stateCacheRank.putIfAbsent(
        sig,
        () => profile.categoryStateFor(item, now),
      );
      final params = paramsCacheRank.putIfAbsent(
        sig,
        () => profile.effectiveStateParamsFor(item, now),
      );
      qualityGate = params.qualityGate;
      satisfaction = satCacheRank.putIfAbsent(
        sig,
        () => profile.satisfactionFor(item, now),
      );
      stateFactor = state == RecoCategoryState.a4Satisfied
          ? 1 - config.satisfactionSuppression * satisfaction
          : params.coefficient;
      // 贝叶斯收缩：样本少时系数向1.0收缩（满足/屏蔽等强证据不收缩）。
      if (state != RecoCategoryState.a4Satisfied &&
          state != RecoCategoryState.a13Blocked &&
          cats.isNotEmpty) {
        stateFactor = profile.shrinkCoefficient(stateFactor, cats.first, now);
      }
      // 长期使用：替代品系数0.1，互补/相邻×1.4；
      // 不满忠诚/作者弃坑解除压制。
      for (final (st, lt) in longTermInstalled) {
        if (isSameCategory(st.item, item, config)) {
          if (lt.dissatisfiedLoyalty || lt.maintainerAbandoned) {
            dissatisfiedRelease = true;
          } else {
            longTermFactor = math.min(
              longTermFactor,
              config.longTermSubstituteFactor,
            );
          }
        }
      }
      if (complement > 0) {
        longTermFactor = math.max(
          longTermFactor,
          config.longTermComplementFactor,
        );
      }
      if (dissatisfiedRelease) {
        stateFactor = math.max(stateFactor, 0.9);
        longTermFactor = math.max(longTermFactor, 0.9);
      }
      final searchingThis = cats.any(profile.sessionSearchCategories.contains);
      if (searchingThis ||
          sessionContext == RecoSessionContext.categorySearch) {
        stateFactor = math.max(stateFactor, 1.0);
        longTermFactor = math.max(longTermFactor, 1.0);
      }
      if (state == RecoCategoryState.a13Blocked) continue;
    }
    // B全局 × C情境 × D关系，与A状态叠乘钳制0~2（第十节组合规则）。
    var userType = RecoCategoryUserType.ordinarySatisfied;
    if (useProfile) {
      userType = typeCacheRank.putIfAbsent(
        sigOf(item),
        () => profile.categoryUserTypeFor(item, now),
      );
    }
    // 专业/测评型不吃长期替代压制（他们就要多备同类）。
    if (userType == RecoCategoryUserType.professional ||
        userType == RecoCategoryUserType.reviewer) {
      longTermFactor = math.max(longTermFactor, 1.0);
    }
    if (useProfile &&
        (userType == RecoCategoryUserType.professional ||
            userType == RecoCategoryUserType.reviewer)) {
      if (item.isFork == true && !userFeatures.isDeveloper) score *= 0.3;
      final clone = profile.installed.values.any((st) {
        final a = categoryKeysOf(st.item);
        final b = categoryKeysOf(item);
        return a.length >= 2 && a.length == b.length && a.containsAll(b);
      });
      if (clone && !_clearlyBetter(item, profile, now)) score *= 0.5;
    }
    if (quality < qualityGate) {
      score *= state == RecoCategoryState.a8Dissatisfied ? 0.25 : 0.5;
    }
    var globalFactor = userFeatures.factorFor(item);
    if (userFeatures.isNewUser) globalFactor *= 1 + 0.5 * quality;
    if (userFeatures.returningAfter30Days) globalFactor *= 1 + 0.5 * fresh;
    if (userFeatures.isDeveloper && profile.authorWeight(item.owner, now) > 0) {
      globalFactor *= 1.3;
    }
    if (userFeatures.minimalist && quality < 0.6) globalFactor *= 0.5;
    final sessionFactor = _sessionFactor(
      sessionContext,
      item,
      profile: profile,
      now: now,
      seedItem: seedItem,
      contextItem: contextItem,
      searchQuery: searchQuery,
      complement: complement > 0,
    );
    final relation = profile.relationFor(item, now);
    final relationFactor = recoRelationTable[relation]!;
    if (relationFactor == 0) continue;
    // 类别轮休：连续推3天冷却2天（搜索/专业/测评豁免）。
    var rotationFactor = 1.0;
    if (useProfile &&
        !intentSurface &&
        surface == RecoSurface.home &&
        cats.isNotEmpty &&
        userType != RecoCategoryUserType.professional &&
        userType != RecoCategoryUserType.reviewer &&
        sessionContext != RecoSessionContext.categorySearch &&
        !cats.any(profile.sessionSearchCategories.contains) &&
        profile.categoryInCooldown(cats.first, now)) {
      rotationFactor = 0.35;
    }
    final totalFactor =
        (stateFactor *
                globalFactor *
                sessionFactor *
                relationFactor *
                longTermFactor *
                rotationFactor)
            .clamp(0, 2)
            .toDouble();
    score *= totalFactor;
    // 兼容性未知降权标注；下载成本：流量大包/存储紧张降权。
    var compatUnknown = false;
    if (item.minSdk == null || item.architectures.isEmpty) {
      compatUnknown = true;
      score *= config.unknownCompatibilityFactor;
    }
    var downloadCostFactor = 1.0;
    if (item.sizeBytes != null) {
      if (device.network == RecoNetworkType.mobile &&
          item.sizeBytes! > config.mobileLargePackageBytes) {
        final over = item.sizeBytes! / config.mobileLargePackageBytes;
        downloadCostFactor = 1 / (1 + 0.15 * over);
      }
      if (device.freeStorageBytes != null &&
          item.sizeBytes! * 2 > device.freeStorageBytes!) {
        downloadCostFactor *= 0.7;
      }
      if (device.network == RecoNetworkType.offline) {
        downloadCostFactor *= 0.5;
      }
    }
    score *= downloadCostFactor;
    score *= 0.7 + 0.3 * tagCredibilityOf(item);

    // v2.1 重复疲劳加重：3次0.6、5次0.35（5次已在上方冷却排除）。
    final impressions = profile.impressionCount30(item.key, now);
    final fatigueFactor = impressions >= 5
        ? 0.35
        : impressions >= 3
        ? 0.6
        : impressions > 0
        ? 1 / (1 + 0.25 * impressions)
        : 1.0;
    score *= fatigueFactor;

    // 负分惩罚已含在 relevanceRaw；显式负类别再硬压一档。
    if (useProfile && cats.any((c) => profile.categoryWeight(c, now) <= -4)) {
      score *= 0.4;
    }

    scored.add(
      ScoredReco(
        item: item,
        score: score,
        reasons: [
          ..._reasons(
            item,
            profile,
            now,
            useProfile: useProfile,
            isExplore: isExplore,
            complement: complement > 0,
            seedItem: seedItem,
            bestCategoryWeight: bestCategoryWeight,
            userType: userType,
          ),
          if (designBonus >= 0.08) '设计风格合你口味',
          if (compatUnknown) '兼容性未知',
          if (device.network == RecoNetworkType.mobile &&
              (item.sizeBytes ?? 0) > config.mobileLargePackageBytes)
            '安装包较大 ${(item.sizeBytes! / 1048576).round()}MB',
        ],
        isExplore: isExplore,
        breakdown: {
          'relevance': relevance,
          'quality': quality,
          'freshness': fresh,
          'installable': installable,
          'novelty': novelty,
          'complement': complement,
          'satisfaction': satisfaction,
          'impressions': impressions.toDouble(),
          'compatUnknown': compatUnknown ? 1 : 0,
          'downloadCostFactor': downloadCostFactor,
          'professionalScore': useProfile
              ? profCacheRank.putIfAbsent(
                  sigOf(item),
                  () => profile.professionalScoreFor(item, now),
                )
              : 0,
          'noveltyBonus': noveltyBonus,
          'longTermFactor': longTermFactor,
          'rotationFactor': rotationFactor,
          'fatigueFactor': fatigueFactor,
          'confidence': cats.isEmpty
              ? 0
              : confCacheRank.putIfAbsent(
                  cats.first,
                  () => profile.categoryConfidence(cats.first, now),
                ),
          'dissatisfiedRelease': dissatisfiedRelease ? 1 : 0,
          'designBonus': designBonus,
          'momentum': growth.momentumScore,
          'maintenance': maintenanceHealthScore(item, now),
          'dataFreshness': dataFreshnessConfidence(item, now),
          'tagCredibility': tagCredibilityOf(item),
          'itemKind': kind.index.toDouble(),
          'stateCoefficient': stateFactor,
          'globalFactor': globalFactor,
          'sessionFactor': sessionFactor,
          'relationFactor': relationFactor,
          'totalFactor': totalFactor,
        },
      ),
    );
  }

  scored.sort((a, b) => b.score.compareTo(a.score));
  final selected = _rerank(
    scored,
    profile,
    now,
    limit: limit,
    surface: surface,
    seedItem: seedItem,
    useProfile: useProfile,
    sourceByKey: sourceByKey,
    recallQuotas: recallQuotas,
    sessionContext: sessionContext,
    userFeatures: userFeatures,
  );
  var result = selected;
  // 疲劳冷却不能把信息流清空：不足时用疲劳项按质量补位。
  if (limit != null && result.length < limit && fatiguedFallback.isNotEmpty) {
    final fillers =
        fatiguedFallback
            .where((item) {
              // 补位也守满足配额：已满足类别在结果中已有1个就不再补。
              final primary = primaryCategoryOf(item);
              final already = result
                  .where((r) => primaryCategoryOf(r.item) == primary)
                  .length;
              return !(already >= 1 &&
                  profile.satisfactionFor(item, now) >= 0.7);
            })
            .map(
              (item) => ScoredReco(
                item: item,
                score: qualityScore(item) * 0.35,
                reasons: const ['为你推荐'],
                isExplore: false,
                breakdown: {
                  'quality': qualityScore(item),
                  'fatigueFactor': 0.35,
                },
              ),
            )
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));
    result = [...result, ...fillers];
  }
  if (limit != null && result.length > limit) {
    return result.sublist(0, limit);
  }
  return result;
}

double _sessionFactor(
  RecoSessionContext context,
  RecoItem item, {
  required RecoProfile profile,
  required DateTime now,
  RecoItem? seedItem,
  RecoItem? contextItem,
  String searchQuery = '',
  bool complement = false,
}) {
  switch (context) {
    case RecoSessionContext.exactSearch:
      final q = searchQuery.toLowerCase();
      return (q.isNotEmpty &&
              (item.fullName.toLowerCase().contains(q) ||
                  item.description.toLowerCase().contains(q)))
          ? 2.0
          : 0.5;
    case RecoSessionContext.categorySearch:
      return categoryKeysOf(item).any(profile.sessionSearchCategories.contains)
          ? 1.8
          : 1.0;
    case RecoSessionContext.related:
      return seedItem == null
          ? 1.0
          : 1 + 0.6 * categorySimilarity(item, seedItem);
    case RecoSessionContext.justInstalled:
      if (complement) return 1.5;
      if (contextItem != null && isSameCategory(item, contextItem)) {
        return 0.3;
      }
      return 1.0;
    case RecoSessionContext.justUninstalled:
      if (contextItem != null && isSameCategory(item, contextItem)) {
        return qualityScore(item) >= 0.5 ? 1.3 : 0.6;
      }
      return 1.0;
    case RecoSessionContext.comparing:
      return contextItem != null && isSameCategory(item, contextItem)
          ? 1.4
          : 1.0;
    case RecoSessionContext.urgent:
      return (item.hasAndroidInstaller ? 1.5 : 0.7) *
          (0.5 + qualityScore(item));
    case RecoSessionContext.idleBrowsing:
      return 1.0; // 探索比例在重排层处理
    case RecoSessionContext.mobileNetwork:
      return (item.sizeBytes ?? 0) > 50 * 1024 * 1024 ? 0.5 : 1.0;
    case RecoSessionContext.afterStorageCleanup:
      return (item.sizeBytes ?? 0) > 100 * 1024 * 1024 ? 0.6 : 1.0;
    case RecoSessionContext.batchRestore:
      return 1.0; // 探索降频在重排层处理
    case RecoSessionContext.lateNight:
      return 1.0; // 弱信号微调±5%以内，不做主导
    case RecoSessionContext.normal:
    case RecoSessionContext.home:
      return 1.0;
  }
}

bool _clearlyBetter(RecoItem candidate, RecoProfile profile, DateTime now) {
  if (!candidate.hasAndroidInstaller) return false;
  if (freshnessScore(candidate, now) < 0.5) return false;
  for (final s in profile.installed.values) {
    if (!isSameCategory(s.item, candidate, profile.config)) continue;
    if (candidate.stars >= math.max(1000, s.item.stars * 10)) return true;
  }
  return false;
}

List<String> _reasons(
  RecoItem item,
  RecoProfile profile,
  DateTime now, {
  required bool useProfile,
  required bool isExplore,
  required bool complement,
  required RecoItem? seedItem,
  required double bestCategoryWeight,
  RecoCategoryUserType userType = RecoCategoryUserType.ordinarySatisfied,
}) {
  final reasons = <String>[];
  if (seedItem != null &&
      item.ownerKey.isNotEmpty &&
      item.ownerKey == seedItem.ownerKey) {
    reasons.add('同作者');
  } else if (seedItem != null && categorySimilarity(item, seedItem) >= 0.5) {
    reasons.add('与当前软件同类');
  }
  if (complement) reasons.add('与你已装软件互补');
  if (userType == RecoCategoryUserType.professional ||
      userType == RecoCategoryUserType.reviewer) {
    reasons.add('同类新品，功能有差异');
  }
  if (useProfile && bestCategoryWeight >= 2) reasons.add('你常看这类');
  if (useProfile &&
      item.ownerKey.isNotEmpty &&
      profile.authorWeight(item.owner, now) >= 2) {
    reasons.add('你关注的作者');
  }
  if (item.hasAndroidInstaller) reasons.add('有安卓安装包');
  if (freshnessScore(item, now) >= 0.8 && item.stars >= 1000) {
    reasons.add('热门新作');
  } else if (item.stars >= 10000) {
    reasons.add('热门软件');
  }
  if (isExplore && reasons.isEmpty) reasons.add('探索新类别');
  if (reasons.isEmpty) reasons.add('为你推荐');
  return reasons.take(2).toList();
}

/// MMR + 滑动窗口配额 + 探索位。配额冲突时先延后候选；
/// 全部剩余都冲突时放行最优者，避免丢内容。
List<ScoredReco> _rerank(
  List<ScoredReco> scored,
  RecoProfile profile,
  DateTime now, {
  int? limit,
  required RecoSurface surface,
  required RecoItem? seedItem,
  required bool useProfile,
  Map<String, RecoRecallSource> sourceByKey = const {},
  Map<RecoRecallSource, int> recallQuotas = const {},
  RecoSessionContext sessionContext = RecoSessionContext.normal,
  RecoUserFeatures userFeatures = const RecoUserFeatures(),
}) {
  final config = profile.config;
  final intentSurface =
      surface == RecoSurface.search || surface == RecoSurface.categoryPage;
  final window = surface == RecoSurface.related
      ? config.relatedWindow
      : config.homeWindow;
  final sameMax = surface == RecoSurface.related
      ? config.relatedSameCategoryMax
      : config.homeSameCategoryMax;
  final satisfiedMax = surface == RecoSurface.related
      ? config.relatedSatisfiedMax
      : config.homeSatisfiedMax;

  final pool = [...scored];
  final out = <ScoredReco>[];
  final catSets = <String, Set<String>>{
    for (final r in scored) r.item.key: categoryKeysOf(r.item),
  };
  double simOf(RecoItem a, RecoItem b) {
    final ca = catSets[a.key] ?? categoryKeysOf(a);
    final cb = catSets[b.key] ?? categoryKeysOf(b);
    if (ca.isEmpty || cb.isEmpty) return 0;
    final inter = ca.intersection(cb).length;
    final union = ca.union(cb).length;
    return union == 0 ? 0 : inter / union;
  }

  final designSigs = <String, String>{
    for (final r in scored) r.item.key: extractDesignFeatures(r.item).signature,
  };
  bool sameCat(RecoItem a, RecoItem b) =>
      simOf(a, b) >= config.sameCategorySimilarity;

  String primaryCat(RecoItem item) {
    final cats = categoryKeysOf(item);
    return cats.isEmpty ? 'unknown' : cats.first;
  }

  final quotaParamsCache = <String, RecoStateParams>{};
  final quotaSatisfiedCache = <String, bool>{};
  bool quotaOk(ScoredReco candidate) {
    if (intentSurface) return true;
    final seedSimilar =
        seedItem != null &&
        simOf(candidate.item, seedItem) >= config.sameCategorySimilarity;
    // 多路召回配额：防一路霸榜（窗口内该来源上限）。
    final source = sourceByKey[candidate.item.key];
    if (source != null && recallQuotas.containsKey(source)) {
      final inWindow = out.length <= window
          ? out
          : out.sublist(out.length - window);
      final count = inWindow
          .where((r) => sourceByKey[r.item.key] == source)
          .length;
      if (count >= recallQuotas[source]!) return false;
    }
    final recent = out.length <= window
        ? out
        : out.sublist(out.length - window);
    var same = 0;
    for (final s in recent) {
      if (sameCat(s.item, candidate.item)) same++;
    }
    final satisfied =
        useProfile &&
        quotaSatisfiedCache.putIfAbsent(
          primaryCat(candidate.item),
          () => profile._isSatisfiedCategory(candidate.item, now),
        );
    // 配额按A类状态表 + B全局/C情境调整（第十节）。
    var candidateMax = sameMax;
    if (useProfile) {
      final params = quotaParamsCache.putIfAbsent(
        primaryCat(candidate.item),
        () => profile.effectiveStateParamsFor(candidate.item, now),
      );
      candidateMax = surface == RecoSurface.related
          ? params.quotaPer10
          : params.homeQuota;
    }
    if (seedSimilar) candidateMax = 5; // C4 相关推荐同类放宽到5/10
    candidateMax += userFeatures.quotaDelta;
    if (userFeatures.minimalist) {
      candidateMax = (candidateMax / 2).ceil();
    }
    if (sessionContext == RecoSessionContext.idleBrowsing) {
      candidateMax -= 1;
    }
    if (candidateMax < 1) candidateMax = 1;
    if (same >= candidateMax) {
      if (satisfied && candidateMax == satisfiedMax) {
        // 明显更好可突破配额，但每个已满足类别每天最多 1 次。
        final dayKey = '${now.year}-${now.month}-${now.day}';
        final cats = categoryKeysOf(candidate.item);
        final alreadyUsed = cats.any(
          (c) => profile._breakthroughDay[c] == dayKey,
        );
        if (!alreadyUsed && _clearlyBetter(candidate.item, profile, now)) {
          return true;
        }
      }
      return false;
    }
    // v2.1 多样性下限：首页前20同一作者最多2个。
    if (surface == RecoSurface.home &&
        out.length < 20 &&
        candidate.item.ownerKey.isNotEmpty) {
      final authorCount = out
          .where((r) => r.item.ownerKey == candidate.item.ownerKey)
          .length;
      if (authorCount >= config.maxAuthorTop20 &&
          pool.any((c) => c.item.ownerKey != candidate.item.ownerKey)) {
        return false;
      }
    }
    // 同设计语言集中度：前20同设计签名最多6个（防设计茧房）。
    if (surface == RecoSurface.home && out.length < 20) {
      final sig = designSigs[candidate.item.key] ?? '';
      if (sig.isNotEmpty) {
        final sameDesign = out
            .where((r) => designSigs[r.item.key] == sig)
            .length;
        if (sameDesign >= 6 &&
            pool.any((c) => designSigs[c.item.key] != sig)) {
          return false;
        }
      }
    }
    // 配额双层：大类上限=子类上限+3（同大类不同子类是相邻，可多给）。
    if (surface == RecoSurface.home && out.length < 20) {
      final major = majorCategoryOf(primaryCat(candidate.item));
      if (major != null) {
        final majorCount = recent
            .where((r) => majorCategoryOf(primaryCat(r.item)) == major)
            .length;
        if (majorCount >= candidateMax + 3 &&
            pool.any((c) => majorCategoryOf(primaryCat(c.item)) != major)) {
          return false;
        }
      }
    }
    // 不连续超过 2 个同类。
    if (out.length >= config.maxConsecutiveSameCategory) {
      final tail = out.sublist(out.length - config.maxConsecutiveSameCategory);
      if (tail.every((s) => sameCat(s.item, candidate.item))) {
        return false;
      }
    }
    return true;
  }

  double mmrValue(ScoredReco candidate) {
    var maxSim = 0.0;
    for (final s in out) {
      final sim = simOf(s.item, candidate.item);
      if (sim > maxSim) maxSim = sim;
    }
    // 专业/测评/选购型少打散（他们就要同类），满足/不满意型多打散。
    var lambda = config.mmrLambda;
    if (useProfile) {
      final state = profile.categoryStateFor(candidate.item, now);
      lambda = switch (state) {
        RecoCategoryState.a6Professional ||
        RecoCategoryState.a7Reviewer => 0.92,
        RecoCategoryState.a3Shopping => 0.85,
        RecoCategoryState.a4Satisfied ||
        RecoCategoryState.a8Dissatisfied => 0.6,
        _ => config.mmrLambda,
      };
    }
    return lambda * candidate.score - (1 - lambda) * maxSim;
  }

  // v2.1 探索比例调度：冷40/普通30/成熟专业25/目的10，
  // 按比例落位（floor差分），不是固定每N张。
  final exploreRatio = intentSurface
      ? 0.0
      : profile.exploreRatio(
          sessionContext: sessionContext,
          userFeatures: userFeatures,
          now: now,
        );
  while (pool.isNotEmpty && (limit == null || out.length < limit)) {
    final nextPos = out.length + 1;
    final wantExplore =
        exploreRatio > 0 &&
        (nextPos * exploreRatio).floor() >
            ((nextPos - 1) * exploreRatio).floor() &&
        pool.any((c) => c.isExplore && c.breakdown['quality']! >= 0.35);
    // 多样性下限/熵守卫（仅首页前20）。
    final outCats = out.map((r) => primaryCat(r.item)).toSet();
    final needNewCategory =
        surface == RecoSurface.home &&
        out.length < 20 &&
        (20 - out.length) <= (config.minCategoriesTop20 - outCats.length) &&
        outCats.length < config.minCategoriesTop20;
    var entropyGuard = false;
    if (surface == RecoSurface.home && out.length >= 6 && out.length < 20) {
      final counts = <String, int>{};
      for (final r in out) {
        counts[primaryCat(r.item)] = (counts[primaryCat(r.item)] ?? 0) + 1;
      }
      final sorted = counts.values.toList()..sort((a, b) => b.compareTo(a));
      final top3 = sorted.take(3).fold<int>(0, (a, b) => a + b);
      entropyGuard = top3 / out.length > config.top3CategoryShareCap;
    }
    // 每4张至少1张新类别或新发布。
    final wantFreshSlot =
        surface == RecoSurface.home &&
        nextPos % 4 == 0 &&
        pool.any(
          (c) =>
              !outCats.contains(primaryCat(c.item)) ||
              isFreshRelease(c.item, now),
        );

    bool guardOk(ScoredReco c) {
      if (needNewCategory && outCats.contains(primaryCat(c.item))) {
        return false;
      }
      if (entropyGuard &&
          outCats.contains(primaryCat(c.item)) &&
          !c.isExplore) {
        return false;
      }
      if (wantFreshSlot &&
          outCats.contains(primaryCat(c.item)) &&
          !isFreshRelease(c.item, now)) {
        return false;
      }
      return true;
    }

    ScoredReco? pick;
    var bestValue = double.negativeInfinity;
    for (final c in pool) {
      if (wantExplore && !c.isExplore) continue;
      if (!guardOk(c)) continue;
      if (!quotaOk(c)) continue;
      final v = mmrValue(c);
      if (v > bestValue) {
        bestValue = v;
        pick = c;
      }
    }
    // 守卫无候选时逐级放宽：先放探索/新鲜，再放守卫，最后放配额。
    if (pick == null) {
      final guarded = pool.where((c) => guardOk(c) && quotaOk(c)).toList();
      final quotaPassed = pool.where(quotaOk).toList();
      final fallbackPool = guarded.isNotEmpty ? guarded : quotaPassed;
      if (fallbackPool.isNotEmpty) {
        pick = fallbackPool.first;
      } else {
        // 配额全冲突：选来源在已选中最少的，防一路垄断式回退。
        pick = pool.reduce((a, b) {
          int sourceCount(ScoredReco c) => out
              .where((r) => sourceByKey[r.item.key] == sourceByKey[c.item.key])
              .length;
          return sourceCount(a) <= sourceCount(b) ? a : b;
        });
      }
    }
    final sameBefore = out.where((s) => sameCat(s.item, pick!.item)).length;
    out.add(pick);
    pool.remove(pick);
    if (useProfile &&
        sameBefore >= satisfiedMax &&
        profile._isSatisfiedCategory(pick.item, now)) {
      final dayKey = '${now.year}-${now.month}-${now.day}';
      for (final c in categoryKeysOf(pick.item)) {
        profile._breakthroughDay[c] = dayKey;
      }
    }
  }
  return out;
}

/// 多路召回八路入口：功能/类别/设计/技术栈/相似/热门/新项目/探索，
/// 每路独立配额防垄断；探索路只收质量门槛内候选，禁止纯随机。
List<ScoredReco> rankCandidates(
  List<RecoCandidate> candidates, {
  required RecoProfile profile,
  required DateTime now,
  bool personalized = true,
  RecoSurface surface = RecoSurface.home,
  RecoItem? seedItem,
  int? limit,
  RecoDeviceContext device = const RecoDeviceContext(),
  Map<RecoRecallSource, int>? recallQuotas,
}) {
  final gated = candidates.where((c) {
    if (c.source == RecoRecallSource.exploration) {
      return qualityScore(c.item) >= 0.35 && c.item.hasAndroidInstaller;
    }
    return true;
  }).toList();
  return rankRecommendations(
    gated.map((c) => c.item).toList(),
    profile: profile,
    now: now,
    personalized: personalized,
    surface: surface,
    seedItem: seedItem,
    limit: limit,
    device: device,
    sourceByKey: {for (final c in gated) c.item.key: c.source},
    recallQuotas:
        recallQuotas ??
        const {
          RecoRecallSource.functionalNeed: 8,
          RecoRecallSource.categoryInterest: 8,
          RecoRecallSource.designLanguage: 5,
          RecoRecallSource.techStack: 5,
          RecoRecallSource.similarProject: 6,
          RecoRecallSource.popularQuality: 8,
          RecoRecallSource.newProject: 5,
          RecoRecallSource.exploration: 5,
          // 旧名兼容配额
          RecoRecallSource.popular: 8,
          RecoRecallSource.userTopic: 8,
          RecoRecallSource.complement: 5,
          RecoRecallSource.sameAuthor: 3,
          RecoRecallSource.recentActive: 6,
          RecoRecallSource.nicheChinese: 4,
        },
  );
}

// ================================================================ v2.2
// v2.1 后复查（文档第十六节）增量层：不改 v2.1 排序核心，
// 主聊天合并时在 rankRecommendations 结果上调用 applyV22Adjustments，
// 或单独用各 assess* 接口。未知一律不罚、只标注未知。

// ------------------------------------------------ 1 信任与风险分（独立）
/// 信任信号输入：null=未知（不罚、标未知），false/0=已核实无此风险。
class RecoTrustSignals {
  const RecoTrustSignals({
    this.signatureChanged,
    this.packageImpersonationSuspected,
    this.repoTransferred,
    this.maintainerChanged,
    this.permissionSurge,
    this.trackerCount,
    this.hasAdSdk,
    this.requiresAccount,
    this.closedSourceRatio,
    this.securityAdvisories,
    this.outdatedDependencies,
  });
  final bool? signatureChanged; // 签名与历史不一致
  final bool? packageImpersonationSuspected; // 包名仿冒/抢注嫌疑
  final bool? repoTransferred; // 仓库转移换主
  final bool? maintainerChanged; // 维护者接管
  final bool? permissionSurge; // 近版权限突增
  final int? trackerCount; // 追踪器数量
  final bool? hasAdSdk;
  final bool? requiresAccount;
  final double? closedSourceRatio; // 0~1 闭源组件比例
  final int? securityAdvisories; // 未修复安全公告/CVE 数
  final bool? outdatedDependencies;
}

enum RecoTrustLevel { trusted, normal, caution, highRisk, unknown }

class TrustAssessment {
  const TrustAssessment({
    required this.risk,
    required this.factor,
    required this.level,
    required this.reasons,
    required this.unknowns,
  });
  final double risk; // 0~1，只降权不与质量混算
  final double factor; // 乘到总分的系数 0.25~1
  final RecoTrustLevel level;
  final List<String> reasons;
  final List<String> unknowns;
  bool get hasUnknown => unknowns.isNotEmpty;
}

/// 风险加权：签名/仿冒/安全公告最重，账号/广告轻。未知不罚。
TrustAssessment assessTrust(RecoTrustSignals? s) {
  if (s == null) {
    return const TrustAssessment(
      risk: 0,
      factor: 1,
      level: RecoTrustLevel.unknown,
      reasons: [],
      unknowns: ['信任信号未知'],
    );
  }
  var risk = 0.0;
  final reasons = <String>[];
  final unknowns = <String>[];
  void flag(bool? v, double w, String reason, String unknown) {
    if (v == null) {
      unknowns.add(unknown);
    } else if (v) {
      risk += w;
      reasons.add(reason);
    }
  }

  flag(s.signatureChanged, 0.45, '签名与历史不一致', '签名连续性未知');
  flag(s.packageImpersonationSuspected, 0.50, '包名仿冒嫌疑', '包名归属未知');
  flag(s.repoTransferred, 0.15, '仓库近期转移换主', '仓库归属未知');
  flag(s.maintainerChanged, 0.15, '维护者近期变更', '维护者连续性未知');
  flag(s.permissionSurge, 0.20, '近期版本权限突增', '权限变化未知');
  flag(s.hasAdSdk, 0.08, '含广告 SDK', '广告 SDK 未知');
  flag(s.requiresAccount, 0.05, '需注册账号', '是否需账号未知');
  flag(s.outdatedDependencies, 0.10, '依赖长期未更新', '依赖新鲜度未知');
  if (s.trackerCount == null) {
    unknowns.add('追踪器未知');
  } else if (s.trackerCount! > 0) {
    risk += 0.15 * (math.log(1 + s.trackerCount!) / math.log(21)).clamp(0, 1);
    reasons.add('含 ${s.trackerCount} 个追踪器');
  }
  if (s.closedSourceRatio == null) {
    unknowns.add('闭源比例未知');
  } else if (s.closedSourceRatio! > 0.3) {
    risk += 0.15 * s.closedSourceRatio!.clamp(0, 1);
    reasons.add('闭源组件比例较高');
  }
  if (s.securityAdvisories == null) {
    unknowns.add('安全公告未知');
  } else if (s.securityAdvisories! > 0) {
    risk += 0.35 + 0.05 * math.min(s.securityAdvisories! - 1, 4);
    reasons.add('有 ${s.securityAdvisories} 条未修复安全公告');
  }
  risk = risk.clamp(0, 0.95).toDouble();
  final knownCount = 11 - unknowns.length;
  final level = knownCount == 0
      ? RecoTrustLevel.unknown
      : risk >= 0.45
      ? RecoTrustLevel.highRisk
      : risk >= 0.18
      ? RecoTrustLevel.caution
      : risk > 0
      ? RecoTrustLevel.normal
      : RecoTrustLevel.trusted;
  return TrustAssessment(
    risk: risk,
    factor: 1 - 0.75 * risk,
    level: level,
    reasons: reasons,
    unknowns: unknowns,
  );
}

// ------------------------------------------------ 2 完成型稳定 vs 烂尾停更
enum RecoLifecycle { active, completedStable, staleRisk, abandoned, unknown }

class LifecycleAssessment {
  const LifecycleAssessment(this.kind, this.factor, this.reasons);
  final RecoLifecycle kind;
  final double factor;
  final List<String> reasons;
}

/// 久不更新不等于弃坑：Issue 少、无安全公告、兼容新系统、
/// 功能完整者判「完成型稳定」只轻降；积压/公告/不兼容判烂尾。
LifecycleAssessment assessLifecycle(
  RecoItem item,
  DateTime now, {
  bool? androidCompatIssue, // 新安卓版本不兼容（null=未知）
  int? securityAdvisories,
}) {
  if (item.archived == true) {
    return const LifecycleAssessment(RecoLifecycle.abandoned, 0.35, ['仓库已归档']);
  }
  final dates = [item.pushedAt, item.latestDate].whereType<DateTime>().toList()
    ..sort();
  if (dates.isEmpty) {
    return const LifecycleAssessment(RecoLifecycle.unknown, 0.9, ['更新时间未知']);
  }
  final ageDays = now.difference(dates.last).inDays;
  if (ageDays <= 180) {
    return const LifecycleAssessment(RecoLifecycle.active, 1, ['持续维护中']);
  }
  final advisories =
      securityAdvisories ?? item.trustSignals?.securityAdvisories;
  final issuePressure =
      item.openIssues >= 50 ||
      (item.stars > 0 &&
          item.openIssues > item.stars * 0.02 &&
          item.openIssues >= 20);
  final broken = androidCompatIssue == true || (advisories ?? 0) > 0;
  final complete =
      item.hasAndroidInstaller &&
      item.licenseName.isNotEmpty &&
      item.description.trim().length >= 20;
  if (ageDays > 730) {
    if (broken || issuePressure) {
      return LifecycleAssessment(RecoLifecycle.abandoned, 0.45, [
        '长期停更且${broken ? '有安全/兼容问题' : 'Issue 积压'}',
      ]);
    }
    if (complete) {
      return const LifecycleAssessment(RecoLifecycle.completedStable, 0.92, [
        '功能完整、长期稳定',
      ]);
    }
    return const LifecycleAssessment(RecoLifecycle.staleRisk, 0.7, [
      '长期未更新，状态不明',
    ]);
  }
  // 181~730 天
  if (broken) {
    return const LifecycleAssessment(RecoLifecycle.staleRisk, 0.6, [
      '停更且有安全/兼容问题',
    ]);
  }
  if (complete && !issuePressure) {
    return const LifecycleAssessment(RecoLifecycle.completedStable, 0.95, [
      '更新不频繁但功能完整',
    ]);
  }
  return const LifecycleAssessment(RecoLifecycle.staleRisk, 0.8, ['半年以上未更新']);
}

// ------------------------------------------------ 3 分数组相关性阻尼/封顶
/// 四组分数各 0~1：人气与质量高度相关（星标同时进两组），
/// 合成时对相关组阻尼 + 平方根边际递减，防热门重复计数。
class RecoScoreGroups {
  const RecoScoreGroups({
    this.popularity = 0,
    this.quality = 0,
    this.freshness = 0,
    this.personal = 0,
  });
  final double popularity;
  final double quality;
  final double freshness;
  final double personal;
}

class GroupedScore {
  const GroupedScore(this.total, this.contributions);
  final double total; // 0~1
  final Map<String, double> contributions; // 各组实际贡献（封顶后）
}

/// 权重默认人气/质量/新鲜/个性 = .25/.30/.15/.30，各组贡献封顶于权重。
/// 人气贡献再乘 (1-0.5*quality)：质量已高时人气增量打折，单调不回退。
GroupedScore combineScoreGroups(
  RecoScoreGroups g, {
  Map<String, double> weights = const {
    'popularity': 0.25,
    'quality': 0.30,
    'freshness': 0.15,
    'personal': 0.30,
  },
}) {
  double c01(double v) => v.clamp(0, 1).toDouble();
  final pop = c01(g.popularity), qual = c01(g.quality);
  final contributions = <String, double>{
    'popularity':
        (weights['popularity'] ?? 0.25) * math.sqrt(pop) * (1 - 0.5 * qual),
    'quality': (weights['quality'] ?? 0.30) * math.sqrt(qual),
    'freshness': (weights['freshness'] ?? 0.15) * math.sqrt(c01(g.freshness)),
    'personal': (weights['personal'] ?? 0.30) * math.sqrt(c01(g.personal)),
  };
  final total = contributions.values.fold(0.0, (a, b) => a + b);
  final weightSum = weights.values.fold(0.0, (a, b) => a + b);
  return GroupedScore(
    weightSum <= 0 ? 0 : (total / weightSum).clamp(0, 1).toDouble(),
    contributions,
  );
}

// ------------------------------------------------ 4 召回诊断
class RecallSourceStats {
  int pool = 0; // 入池数
  int deduped = 0; // 去重后数
  int exposed = 0; // 最终曝光数
  int hits = 0; // 命中（点击/下载）
  double get exposureRate => deduped == 0 ? 0 : exposed / deduped;
  double get hitRate => exposed == 0 ? 0 : hits / exposed;
  Map<String, Object?> toMap() => {
    'pool': pool,
    'deduped': deduped,
    'exposed': exposed,
    'hits': hits,
    'exposureRate': exposureRate,
    'hitRate': hitRate,
  };
}

/// 每路召回入池/去重/曝光/命中诊断：防某一路名义有配额实际霸池。
class RecallDiagnostics {
  final Map<RecoRecallSource, RecallSourceStats> bySource = {};

  RecallSourceStats _of(RecoRecallSource s) =>
      bySource.putIfAbsent(s, RecallSourceStats.new);

  /// 用候选列表一次记录入池与去重（按 duplicateKey），
  /// exposedKeys/hitKeys 为 item.key 集合。
  void recordCandidates(
    List<RecoCandidate> candidates, {
    Set<String> exposedKeys = const {},
    Set<String> hitKeys = const {},
  }) {
    final seenBySource = <RecoRecallSource, Set<String>>{};
    for (final c in candidates) {
      final st = _of(c.source);
      st.pool++;
      final seen = seenBySource.putIfAbsent(c.source, () => {});
      if (seen.add(c.item.duplicateKey)) st.deduped++;
      if (exposedKeys.contains(c.item.key)) st.exposed++;
      if (hitKeys.contains(c.item.key)) st.hits++;
    }
  }

  int get totalExposed => bySource.values.fold(0, (a, s) => a + s.exposed);

  double exposureShare(RecoRecallSource s) =>
      totalExposed == 0 ? 0 : (_of(s).exposed / totalExposed);

  /// 霸池/零曝光/零命中告警，供本机度量与调配额。
  List<String> warnings({double dominateShare = 0.5}) {
    final out = <String>[];
    for (final e in bySource.entries) {
      if (totalExposed >= 20 && exposureShare(e.key) > dominateShare) {
        out.add(
          '${e.key.name} 曝光占比 '
          '${(exposureShare(e.key) * 100).round()}%，疑似霸池',
        );
      }
      if (e.value.deduped >= 5 && e.value.exposed == 0) {
        out.add('${e.key.name} 入池 ${e.value.deduped} 个但零曝光');
      }
      if (e.value.exposed >= 20 && e.value.hits == 0) {
        out.add('${e.key.name} 曝光 ${e.value.exposed} 次零命中');
      }
    }
    return out;
  }

  Map<String, Object?> toMap() => {
    for (final e in bySource.entries) e.key.name: e.value.toMap(),
  };
}

// ------------------------------------------------ 5 延迟反馈/删失
enum RecoFeedbackKind {
  impressionNoClick,
  click,
  download,
  install,
  retained7,
  secUninstall,
  uninstall,
}

/// 各标签成熟所需等待：未成熟样本不进参数评估。
Duration feedbackMaturity(RecoFeedbackKind kind) => switch (kind) {
  RecoFeedbackKind.impressionNoClick => const Duration(hours: 24),
  RecoFeedbackKind.click => Duration.zero,
  RecoFeedbackKind.download => const Duration(days: 1),
  RecoFeedbackKind.install => const Duration(days: 1),
  RecoFeedbackKind.retained7 => const Duration(days: 7),
  RecoFeedbackKind.secUninstall => const Duration(days: 1),
  RecoFeedbackKind.uninstall => const Duration(days: 7),
};

class FeedbackSample {
  const FeedbackSample({
    required this.kind,
    required this.occurredAt,
    required this.exposed,
    this.itemKey = '',
  });
  final RecoFeedbackKind kind;
  final DateTime occurredAt;
  final bool exposed; // 没曝光就没有负反馈
  final String itemKey;
  DateTime get maturesAt => occurredAt.add(feedbackMaturity(kind));
  bool isMature(DateTime now) => !now.isBefore(maturesAt);
  bool get isNegative =>
      kind == RecoFeedbackKind.impressionNoClick ||
      kind == RecoFeedbackKind.secUninstall ||
      kind == RecoFeedbackKind.uninstall;
}

class EvaluationFilterResult {
  const EvaluationFilterResult(
    this.usable,
    this.excludedImmature,
    this.excludedUnexposed,
  );
  final List<FeedbackSample> usable;
  final int excludedImmature;
  final int excludedUnexposed;
}

/// 评估样本过滤：未成熟剔除；未曝光的负样本剔除（不能当讨厌）。
EvaluationFilterResult filterEvaluationSamples(
  List<FeedbackSample> samples,
  DateTime now,
) {
  final usable = <FeedbackSample>[];
  var immature = 0, unexposed = 0;
  for (final s in samples) {
    if (s.isNegative && !s.exposed) {
      unexposed++;
    } else if (!s.isMature(now)) {
      immature++;
    } else {
      usable.add(s);
    }
  }
  return EvaluationFilterResult(usable, immature, unexposed);
}

// ------------------------------------------------ 6 事件账本幂等
/// 事件账本：备份恢复/换机导入/重复上报/乱序/时钟回拨不重复加分。
/// 仓库改名/转移/包名变更用 identity 别名串联旧画像。
class RecoEventLedger {
  RecoEventLedger({Set<String>? seenIds, Map<String, String>? aliases})
    : _seenIds = seenIds ?? {},
      _aliases = aliases ?? {};
  final Set<String> _seenIds;
  final Map<String, String> _aliases; // 旧 identity/key -> 新 identity/key
  int droppedDuplicates = 0;
  int droppedFuture = 0;

  String resolveIdentity(String key) {
    var k = key.toLowerCase();
    final guard = <String>{};
    while (_aliases.containsKey(k) && guard.add(k)) {
      k = _aliases[k]!;
    }
    return k;
  }

  /// 登记改名/转移：旧键事件与画像归到新键。
  void registerIdentityAlias(String oldKey, String newKey) {
    if (oldKey.isEmpty || newKey.isEmpty) return;
    _aliases[oldKey.toLowerCase()] = newKey.toLowerCase();
  }

  String _eventIdOf(RecoEvent e) {
    if (e.eventId.isNotEmpty) return e.eventId;
    final identity = e.item.identityKey.isNotEmpty
        ? e.item.identityKey
        : e.item.duplicateKey;
    return '${e.type.name}|${resolveIdentity(identity)}|'
        '${e.at.toIso8601String()}';
  }

  /// 尝试记账：重复返回 false。now 非空时，未来超过 1 天的事件
  /// 视为时钟异常丢弃（回拨/乱序的过去事件照常接受）。
  bool tryRecord(RecoEvent e, {DateTime? now}) {
    if (now != null && e.at.isAfter(now.add(const Duration(days: 1)))) {
      droppedFuture++;
      return false;
    }
    if (!_seenIds.add(_eventIdOf(e))) {
      droppedDuplicates++;
      return false;
    }
    return true;
  }

  /// 批量导入（备份恢复）：去重后按时间升序返回可入账事件。
  List<RecoEvent> ingest(Iterable<RecoEvent> events, {DateTime? now}) {
    final accepted = <RecoEvent>[];
    for (final e in events) {
      if (tryRecord(e, now: now)) accepted.add(e);
    }
    accepted.sort((a, b) => a.at.compareTo(b.at));
    return accepted;
  }

  Map<String, Object?> toMap() => {
    'seenIds': _seenIds.toList(),
    'aliases': Map<String, String>.from(_aliases),
  };

  factory RecoEventLedger.fromMap(Map<String, Object?> map) {
    return RecoEventLedger(
      seenIds: ((map['seenIds'] as List?) ?? const [])
          .map((e) => e.toString())
          .toSet(),
      aliases: ((map['aliases'] as Map?) ?? const {}).map(
        (k, v) => MapEntry(k.toString(), v.toString()),
      ),
    );
  }
}

// ------------------------------------------------ 7 近重复折叠/多维 MMR
double _jaccard(Set<String> a, Set<String> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final inter = a.intersection(b).length;
  final union = a.union(b).length;
  return union == 0 ? 0 : inter / union;
}

Set<String> _designTokens(RecoItem item) {
  final p = item.designFeatures ?? extractDesignFeatures(item);
  return {for (final e in p.features.entries) '${e.key.name}=${e.value.value}'};
}

Set<String> _techTokens(RecoItem item) => {
  if (item.language.isNotEmpty) 'lang:${item.language.toLowerCase()}',
  for (final d in item.dependencies) 'dep:${d.toLowerCase()}',
  for (final t in item.topics)
    if (techDownweightTags.contains(t.toLowerCase())) 'tech:${t.toLowerCase()}',
};

/// 多维相似度 0~1：功能类别 .45 / 设计 .20 / 作者 .15 / 技术栈 .20。
double itemSimilarityV22(RecoItem a, RecoItem b) {
  if (a.duplicateKey == b.duplicateKey) return 1;
  final category = categorySimilarity(a, b);
  final design = _jaccard(_designTokens(a), _designTokens(b));
  final author = (a.ownerKey.isNotEmpty && a.ownerKey == b.ownerKey)
      ? 1.0
      : 0.0;
  final tech = _jaccard(_techTokens(a), _techTokens(b));
  return (0.45 * category + 0.20 * design + 0.15 * author + 0.20 * tech)
      .clamp(0, 1)
      .toDouble();
}

class NearDuplicateResult {
  const NearDuplicateResult(this.kept, this.foldedInto);
  final List<ScoredReco> kept;
  final Map<String, String> foldedInto; // 被折叠 item.key -> 保留 item.key
}

/// 近重复折叠（fork 搬运/换皮）：相似度≥阈值只留分高者。
/// 插件与其宿主不折叠（关系不同）；同作者不同功能靠多维相似度区分。
NearDuplicateResult foldNearDuplicates(
  List<ScoredReco> ranked, {
  double threshold = 0.82,
}) {
  final sorted = [...ranked]..sort((a, b) => b.score.compareTo(a.score));
  final kept = <ScoredReco>[];
  final folded = <String, String>{};
  for (final candidate in sorted) {
    ScoredReco? dupOf;
    for (final k in kept) {
      final pluginHost =
          (candidate.item.pluginForKey.isNotEmpty &&
              candidate.item.pluginForKey == k.item.identityKey) ||
          (k.item.pluginForKey.isNotEmpty &&
              k.item.pluginForKey == candidate.item.identityKey);
      if (pluginHost) continue;
      if (itemSimilarityV22(candidate.item, k.item) >= threshold) {
        dupOf = k;
        break;
      }
    }
    if (dupOf == null) {
      kept.add(candidate);
    } else {
      folded[candidate.item.key] = dupOf.item.key;
    }
  }
  // 保持原排序相对顺序输出保留项。
  final keptKeys = kept.map((r) => r.item.key).toSet();
  return NearDuplicateResult(
    ranked.where((r) => keptKeys.contains(r.item.key)).toList(),
    folded,
  );
}

/// 多维 MMR 重排：lambda 越大越重相关性，越小越重多样性。
List<ScoredReco> mmrRerankV22(
  List<ScoredReco> ranked, {
  double lambda = 0.7,
  int? limit,
}) {
  final pool = [...ranked];
  final out = <ScoredReco>[];
  final maxScore = pool.isEmpty
      ? 1.0
      : pool.map((r) => r.score).reduce(math.max).abs();
  while (pool.isNotEmpty && (limit == null || out.length < limit)) {
    ScoredReco? best;
    var bestValue = double.negativeInfinity;
    for (final c in pool) {
      final relevance = maxScore == 0 ? 0.0 : c.score / maxScore;
      var maxSim = 0.0;
      for (final s in out) {
        maxSim = math.max(maxSim, itemSimilarityV22(c.item, s.item));
      }
      final value = lambda * relevance - (1 - lambda) * maxSim;
      if (value > bestValue) {
        bestValue = value;
        best = c;
      }
    }
    out.add(best!);
    pool.remove(best);
  }
  return out;
}

// ------------------------------------------------ 8 成本分显式化
/// 用户成本偏好（设置页可调）：默认全关时成本只轻降。
class RecoCostPreferences {
  const RecoCostPreferences({
    this.saveData = false, // 省流量
    this.lightweight = false, // 轻量/省存储
    this.fewUpdates = false, // 少更新
    this.lowPermissions = false, // 少权限
    this.simpleOnly = false, // 只要简单易上手
  });
  final bool saveData;
  final bool lightweight;
  final bool fewUpdates;
  final bool lowPermissions;
  final bool simpleOnly;
}

class CostAssessment {
  const CostAssessment({
    required this.cost,
    required this.factor,
    required this.components,
    required this.reasons,
    required this.unknowns,
  });
  final double cost; // 0~1 综合成本
  final double factor; // 乘到总分
  final Map<String, double> components;
  final List<String> reasons;
  final List<String> unknowns;
}

/// 成本与收益分开算：包大小/流量/存储/更新负担/常驻/权限/学习成本。
/// 未知组件不罚、标未知；偏好打开时对应组件权重放大。
CostAssessment assessCost(
  RecoItem item, {
  RecoDeviceContext device = const RecoDeviceContext(),
  RecoCostPreferences prefs = const RecoCostPreferences(),
}) {
  final components = <String, double>{};
  final reasons = <String>[];
  final unknowns = <String>[];
  double sizeCost(int bytes) =>
      (math.log(1 + bytes / (1024 * 1024)) / math.log(1 + 1024))
          .clamp(0, 1)
          .toDouble(); // 1GB≈1，100MB≈0.66，10MB≈0.35

  if (item.sizeBytes == null) {
    unknowns.add('包大小未知');
  } else {
    var c = sizeCost(item.sizeBytes!);
    if (device.network == RecoNetworkType.mobile) c = math.min(1, c * 1.4);
    if (device.freeStorageBytes != null && device.freeStorageBytes! > 0) {
      final ratio = item.sizeBytes! / device.freeStorageBytes!;
      if (ratio > 0.1) c = math.min(1, c + ratio);
    }
    components['size'] = c;
    if (item.sizeBytes! >= 100 * 1024 * 1024) {
      reasons.add('安装包 ${(item.sizeBytes! / (1024 * 1024)).round()}MB');
    }
  }
  if (item.updateCadenceDays == null && item.updateSizeBytes == null) {
    unknowns.add('更新负担未知');
  } else {
    final freq = item.updateCadenceDays == null
        ? 0.3
        : (7 / math.max(item.updateCadenceDays!, 1)).clamp(0, 1).toDouble();
    final updSize = item.updateSizeBytes == null
        ? 0.3
        : sizeCost(item.updateSizeBytes!);
    components['update'] = (0.5 * freq + 0.5 * updSize).clamp(0, 1).toDouble();
    if (components['update']! >= 0.6) reasons.add('更新频繁或更新包大');
  }
  if (item.backgroundResident == null) {
    unknowns.add('后台常驻未知');
  } else {
    components['resident'] = item.backgroundResident! ? 0.7 : 0.1;
    if (item.backgroundResident!) reasons.add('后台常驻');
  }
  if (item.permissionCount == null) {
    unknowns.add('权限数量未知');
  } else {
    components['permissions'] = (item.permissionCount! / 40)
        .clamp(0, 1)
        .toDouble();
    if (item.permissionCount! >= 25) {
      reasons.add('权限较多（${item.permissionCount} 个）');
    }
  }
  if (item.complexity == null) {
    unknowns.add('学习成本未知');
  } else {
    components['complexity'] = item.complexity!.clamp(0, 1).toDouble();
    if (item.complexity! >= 0.7) reasons.add('功能复杂，上手成本高');
  }
  if (components.isEmpty) {
    return CostAssessment(
      cost: 0,
      factor: 1,
      components: components,
      reasons: reasons,
      unknowns: unknowns,
    );
  }
  final weights = <String, double>{
    'size': 1.0 + (prefs.saveData ? 1.5 : 0) + (prefs.lightweight ? 1.0 : 0),
    'update': 0.7 + (prefs.fewUpdates ? 1.5 : 0) + (prefs.saveData ? 0.7 : 0),
    'resident': 0.7 + (prefs.lightweight ? 0.8 : 0),
    'permissions': 0.6 + (prefs.lowPermissions ? 1.5 : 0),
    'complexity': 0.6 + (prefs.simpleOnly ? 1.5 : 0),
  };
  var weighted = 0.0, weightSum = 0.0;
  for (final e in components.entries) {
    final w = weights[e.key] ?? 1;
    weighted += w * e.value;
    weightSum += w;
  }
  final cost = (weighted / weightSum).clamp(0, 1).toDouble();
  final strength =
      (prefs.saveData ||
          prefs.lightweight ||
          prefs.fewUpdates ||
          prefs.lowPermissions ||
          prefs.simpleOnly)
      ? 0.45
      : 0.25;
  return CostAssessment(
    cost: cost,
    factor: 1 - strength * cost,
    components: components,
    reasons: reasons,
    unknowns: unknowns,
  );
}

// ------------------------------------------------ P1 按类别不确定性探索
/// UCB 式不确定性加成：证据少的类别多探，证据足的少探。
/// evidenceCount=该类别已有行为证据数，totalImpressions=总曝光。
double categoryUncertaintyBonus(
  int evidenceCount,
  int totalImpressions, {
  double c = 0.35,
  double cap = 0.25,
}) {
  if (totalImpressions <= 0) return cap;
  final bonus =
      c * math.sqrt(math.log(totalImpressions + 2) / (evidenceCount + 1));
  return bonus.clamp(0, cap).toDouble();
}

/// 探索加成带质量门槛：低质量不因不确定性被推上来。
double explorationBonusFor(
  RecoItem item, {
  required Map<String, int> categoryEvidence,
  required int totalImpressions,
  double qualityGate = 0.30,
}) {
  if (qualityScore(item) < qualityGate) return 0;
  final cats = categoryKeysOf(item);
  if (cats.isEmpty) {
    return categoryUncertaintyBonus(0, totalImpressions) * 0.5;
  }
  var best = 0.0;
  for (final cat in cats) {
    best = math.max(
      best,
      categoryUncertaintyBonus(categoryEvidence[cat] ?? 0, totalImpressions),
    );
  }
  return best;
}

// ------------------------------------------------ P1 装完下一步（顺序推荐）
/// 刚装完一个软件后推互补/插件/套装补全，不推同类替代
/// （装完立刻推替代是最差时机）。与首页精选分开参数。
List<ScoredReco> nextStepRecommendations(
  RecoItem installedItem,
  List<RecoItem> candidates, {
  int limit = 10,
}) {
  final installedCats = categoryKeysOf(installedItem);
  final installedMajors = installedCats
      .map(majorCategoryOf)
      .whereType<String>()
      .toSet();
  final complementMajors = <String>{
    for (final m in installedMajors) ...(categoryComplements[m] ?? const []),
  };
  final scored = <ScoredReco>[];
  for (final item in candidates) {
    if (item.key == installedItem.key ||
        item.duplicateKey == installedItem.duplicateKey) {
      continue;
    }
    final cats = categoryKeysOf(item);
    final majors = cats.map(majorCategoryOf).whereType<String>().toSet();
    final isPlugin =
        item.pluginForKey.isNotEmpty &&
        (item.pluginForKey == installedItem.identityKey ||
            item.pluginForKey == installedItem.key);
    final isComplement = majors.any(complementMajors.contains);
    final isSubstitute = cats.any(installedCats.contains) && !isPlugin;
    if (isSubstitute) continue; // 同类替代此时不推
    if (!isPlugin && !isComplement) continue;
    final score =
        qualityScore(item) * 0.6 +
        (isPlugin ? 0.5 : 0.25) +
        (item.hasChinese == true ? 0.05 : 0);
    scored.add(
      ScoredReco(
        item: item,
        score: score,
        reasons: [
          if (isPlugin) '可配合刚装的软件使用',
          if (isComplement && !isPlugin) '与刚装的软件互补',
        ],
        isExplore: false,
        breakdown: {
          'quality': qualityScore(item),
          'plugin': isPlugin ? 1 : 0,
          'complement': isComplement ? 1 : 0,
        },
      ),
    );
  }
  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.length > limit ? scored.sublist(0, limit) : scored;
}

// ------------------------------------------------ P1 分数校准档位
enum RecoScoreBand { high, medium, low }

class CalibrationSample {
  const CalibrationSample(this.score, this.retained7);
  final double score;
  final bool retained7; // 安装且 7 天留存
}

class CalibrationResult {
  const CalibrationResult({
    required this.band,
    required this.estimatedRate,
    required this.sampleCount,
    required this.calibrated,
  });
  final RecoScoreBand band;
  final double? estimatedRate; // 本机历史同档留存率，未校准为 null
  final int sampleCount;
  final bool calibrated;
}

/// 总分映射到「安装且7天留存」概率档：有足够本机历史用同档
/// 实际留存率定档，没有就用固定阈值且标未校准，不给假精确。
CalibrationResult calibrateScore(
  double score, {
  List<CalibrationSample> history = const [],
  int minSamples = 30,
}) {
  final bucket = history.where((s) => (s.score - score).abs() <= 0.1).toList();
  if (bucket.length >= minSamples) {
    final rate = bucket.where((s) => s.retained7).length / bucket.length;
    return CalibrationResult(
      band: rate >= 0.5
          ? RecoScoreBand.high
          : rate >= 0.25
          ? RecoScoreBand.medium
          : RecoScoreBand.low,
      estimatedRate: rate,
      sampleCount: bucket.length,
      calibrated: true,
    );
  }
  return CalibrationResult(
    band: score >= 0.75
        ? RecoScoreBand.high
        : score >= 0.5
        ? RecoScoreBand.medium
        : RecoScoreBand.low,
    estimatedRate: null,
    sampleCount: bucket.length,
    calibrated: false,
  );
}

// ------------------------------------------------ v2.2 后处理入口
/// 在 v2.1 排序结果上叠加信任/生命周期/成本系数并折叠近重复。
/// preserveOrder=true 时不重排（保探索穿插），只改分与理由；
/// 默认按调整后分数重排。breakdown 写入 trustRisk/cost/lifecycle。
List<ScoredReco> applyV22Adjustments(
  List<ScoredReco> ranked, {
  required DateTime now,
  RecoDeviceContext device = const RecoDeviceContext(),
  RecoCostPreferences costPrefs = const RecoCostPreferences(),
  bool foldDuplicates = true,
  bool preserveOrder = false,
}) {
  final adjusted = <ScoredReco>[];
  for (final r in ranked) {
    final trust = assessTrust(r.item.trustSignals);
    final lifecycle = assessLifecycle(r.item, now);
    final cost = assessCost(r.item, device: device, prefs: costPrefs);
    final reasons = [...r.reasons];
    if (trust.level == RecoTrustLevel.highRisk ||
        trust.level == RecoTrustLevel.caution) {
      reasons.addAll(trust.reasons.take(2));
    }
    if (lifecycle.kind == RecoLifecycle.completedStable) {
      reasons.add('功能完整、长期稳定');
    } else if (lifecycle.kind == RecoLifecycle.abandoned) {
      reasons.addAll(lifecycle.reasons.take(1));
    }
    if (cost.cost >= 0.6) reasons.addAll(cost.reasons.take(1));
    adjusted.add(
      ScoredReco(
        item: r.item,
        score: r.score * trust.factor * lifecycle.factor * cost.factor,
        reasons: reasons,
        isExplore: r.isExplore,
        breakdown: {
          ...r.breakdown,
          'trustRisk': trust.risk,
          'trustFactor': trust.factor,
          'lifecycleFactor': lifecycle.factor,
          'cost': cost.cost,
          'costFactor': cost.factor,
        },
      ),
    );
  }
  final folded = foldDuplicates ? foldNearDuplicates(adjusted).kept : adjusted;
  if (!preserveOrder) {
    folded.sort((a, b) => b.score.compareTo(a.score));
  }
  return folded;
}
