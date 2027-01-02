// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 全局状态：设置/收藏/识别缓存/安装记录/更新缓存/下载任务。
/// 持久化为 supportDir 下 JSON，原子写（先写 .tmp 再 rename）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;

import 'accelerator.dart';
import 'api.dart';
import 'avatar_cache.dart';
import 'cache_cleaner.dart';
import 'downloader.dart';
import 'github_auth.dart';
import 'github_preload.dart';
import 'hidden_apps.dart';
import 'install_collect.dart';
import 'config_import.dart';
import 'mirrors.dart';
import 'models.dart';
import 'obtainium_io.dart';
import 'package_cleanup.dart';
import 'recheck_cache.dart';
import 'perf.dart';
import 'platform.dart';
import 'progressive_loading.dart'
    show shouldNotifyThrottled, updateCheckNotifyInterval;
import 'desktop_logic.dart';
import 'recognition_db.dart';
import 'recognition_logic.dart';
import 'recommendation.dart';
import 'recommendation_adapter.dart';
import 'recommendation_v2.dart' hide rankCandidates;
import 'haptics.dart';
import 'settings.dart';
import 'windows_install.dart';
import 'swipe_feed_logic.dart' show appendRecommendSeen;
import 'tiers.dart';
import 'l10n.dart';
import 'translate.dart';
import 'university_mirrors.dart';
import 'update_logic.dart';

/// 大 JSON 后台 isolate 编码（settings 含画像/仓库缓存可达
/// 数百 KB，主线程 jsonEncode 会卡帧；compute 拷贝入参后
/// 编码，调用方快照语义不变）。
String encodeJsonForWrite(Object? data) => jsonEncode(data);

/// 加速线路开关值（纯逻辑可单测）：只看单独关闭名单，
/// 不看总开关折算后的 enabled——总开关关时线路显示为
/// 关、用户一拨就把手动关闭记录抹掉，总开关重开后
/// 线路意外复活（假开关）。值恒等于名单状态。
bool accelRouteSwitchValue(String routeId, List<String> disabled) =>
    !disabled.contains(routeId);

/// 加速线路开关是否锁定（纯逻辑可单测）：直连恒锁定；
/// 加速总开关关时全部锁定；镜像总开关关时内置镜像/
/// CDN 线路锁定。锁定只禁用切换、不改关闭名单，
/// 手动关闭记录原样保留，总开关重开后恢复原状。
bool accelRouteSwitchLocked({
  required bool isDirect,
  required bool accelEnabled,
  required bool mirrorEnabled,
  required bool isMirrorRoute,
}) => isDirect || !accelEnabled || (!mirrorEnabled && isMirrorRoute);

/// 内置镜像/CDN 线路判定（受镜像总开关约束的线路）。
bool isMirrorAccelRouteId(String routeId) =>
    rawCdnRouteIds.contains(routeId) ||
    builtinMirrors.any((m) => m.id == routeId);

/// 明文 HTTP 下载标记集（审计接线，纯逻辑可单测）：只把
/// 用户手动添加的自定义镜像/加速线路生成的 URL 放进来，
/// 且该 URL 必须真在本次下载候选 [candidateUrls] 里；
/// 内置镜像、后端补充镜像、高校定向与资产直连 URL 即使
/// 是 http 也永不标记，下载器照常拒绝。https 自定义线路
/// 无需标记（下载器本就放行），不进集合免扩大放行面。
Set<String> approvedPlainHttpDownloadUrls({
  required Iterable<String> candidateUrls,
  required Iterable<String> userCustomUrls,
}) {
  final candidates = candidateUrls.toSet();
  return {
    for (final url in userCustomUrls)
      if (candidates.contains(url) &&
          Uri.tryParse(url)?.scheme.toLowerCase() == 'http')
        url,
  };
}

/// 反序列化强转防护（审计 P1）：只收字符串键条目，
/// 非字符串键/非 Map 一律丢弃不崩溃（cast 懒强转在
/// 访问时才抛，畸形存档会拖垮启动）。
Map<String, dynamic> stringKeyMap(Object? v) => v is Map
    ? {
        for (final e in v.entries)
          if (e.key is String) e.key as String: e.value,
      }
    : const {};

/// 单个应用的更新检查结果（缓存持久化）。
class UpdateInfo {
  const UpdateInfo({
    required this.packageName,
    required this.fullName,
    required this.latestTag,
    required this.verdict,
    this.assetName = '',
    this.assetUrl = '',
    this.assetSize = 0,
    this.altAssetName = '',
    this.altAssetUrl = '',
    this.altAssetSize = 0,
    this.assetVersionCode = 0,
    this.assetDigest = '',
    this.assetUpdatedAt = '',
    this.assetRecheckNeeded = false,
    this.assetRecheckInstalledVersion = '',
    this.assetRecheckInstalledVersionCode = 0,
    this.pickReason = '',
    this.checkedAt = 0,
  });

  final String packageName;
  final String fullName;
  final String latestTag;
  final VersionVerdict verdict;
  final String assetName;
  final String assetUrl;
  final int assetSize;

  /// 已知资产包真实 versionCode（下载/待确认解析过才有，
  /// 0=未知）：更新判定与 versionName 联合（找茬 P1-7），
  /// 停装降级包后靠它让缓存失效、不重复提示重复下载，
  /// 同名热修复 versionCode 更高靠它判新不漏报。
  final int assetVersionCode;

  /// 本次检查所见资产指纹（digest/updated_at，大小在
  /// [assetSize]）：下次检查与之比对检出同名重发
  /// （找茬 P1-5）；接口不给时为空，不冒充未变更。
  final String assetDigest;
  final String assetUpdatedAt;

  /// 明示未知态（找茬 P1-5/P1-6）：资产包
  /// versionCode 未知，结论待下载复核；同 tag 资产
  /// 已变更的疑似热修复靠它跨检查保留提示——缓存
  /// 指纹已更新为新资产后，下次比对是「未变更」，
  /// 没有这个标记提示会自己消失。已装版本变化
  /// （装上热修复/别的版本）后标记失效，见
  /// [recheckStillApplies]。
  final bool assetRecheckNeeded;
  final String assetRecheckInstalledVersion;
  final int assetRecheckInstalledVersionCode;

  /// 复核标记是否仍对应当前已装版本：已装
  /// versionCode/versionName 任一与标记时不同，
  /// 说明已装上新包或换了版本，旧疑似提示作废，
  /// 按新已装重新判定，不残留角标。
  bool recheckStillApplies({
    required String installedVersion,
    int installedVersionCode = 0,
  }) {
    if (!assetRecheckNeeded) return false;
    if (assetRecheckInstalledVersionCode > 0 && installedVersionCode > 0) {
      return assetRecheckInstalledVersionCode == installedVersionCode;
    }
    return assetRecheckInstalledVersion.isNotEmpty &&
        assetRecheckInstalledVersion == installedVersion;
  }

  /// 无可安装 APK 时的 zip 兜底资产（模块类应用用 zip 安装）：
  /// 只供应用库单独一栏下载，不算可更新提示。
  final String altAssetName;
  final String altAssetUrl;
  final int altAssetSize;
  final String pickReason;
  final int checkedAt;

  bool get hasUpdate => verdict == VersionVerdict.newer;

  /// 有新版且有可安装 APK：才算可更新提示（计数/角标/顶栏）。
  bool get hasApkUpdate => hasUpdate && assetUrl.isNotEmpty;

  /// 有新版但无可更新 APK 资产（zip 安装类）：不提示更新，
  /// 只在应用库可更新下方单独一栏（默认收缩）里列出。
  bool get hasNonApkUpdate => hasUpdate && assetUrl.isEmpty;

  bool get canOneTapUpdate => hasApkUpdate;
  bool get canDownloadAlt => hasNonApkUpdate && altAssetUrl.isNotEmpty;

  UpdateInfo copyWith({
    VersionVerdict? verdict,
    int? assetVersionCode,
    String? assetName,
    String? assetUrl,
    int? assetSize,
    String? assetDigest,
    String? assetUpdatedAt,
    bool? assetRecheckNeeded,
    String? pickReason,
  }) => UpdateInfo(
    packageName: packageName,
    fullName: fullName,
    latestTag: latestTag,
    verdict: verdict ?? this.verdict,
    assetName: assetName ?? this.assetName,
    assetUrl: assetUrl ?? this.assetUrl,
    assetSize: assetSize ?? this.assetSize,
    altAssetName: altAssetName,
    altAssetUrl: altAssetUrl,
    altAssetSize: altAssetSize,
    assetVersionCode: assetVersionCode ?? this.assetVersionCode,
    assetDigest: assetDigest ?? this.assetDigest,
    assetUpdatedAt: assetUpdatedAt ?? this.assetUpdatedAt,
    assetRecheckNeeded: assetRecheckNeeded ?? this.assetRecheckNeeded,
    assetRecheckInstalledVersion: assetRecheckInstalledVersion,
    assetRecheckInstalledVersionCode: assetRecheckInstalledVersionCode,
    pickReason: pickReason ?? this.pickReason,
    checkedAt: checkedAt,
  );

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'latestTag': latestTag,
    'verdict': verdict.name,
    'assetName': assetName,
    'assetUrl': assetUrl,
    'assetSize': assetSize,
    'altAssetName': altAssetName,
    'altAssetUrl': altAssetUrl,
    'altAssetSize': altAssetSize,
    'assetVersionCode': assetVersionCode,
    'assetDigest': assetDigest,
    'assetUpdatedAt': assetUpdatedAt,
    'assetRecheckNeeded': assetRecheckNeeded,
    'assetRecheckInstalledVersion': assetRecheckInstalledVersion,
    'assetRecheckInstalledVersionCode': assetRecheckInstalledVersionCode,
    'pickReason': pickReason,
    'checkedAt': checkedAt,
  };

  static UpdateInfo fromJson(Map<String, dynamic> j) => UpdateInfo(
    packageName: safeStr(j['packageName']),
    fullName: safeStr(j['fullName']),
    latestTag: safeStr(j['latestTag']),
    verdict: VersionVerdict.values.firstWhere(
      (v) => v.name == j['verdict'],
      orElse: () => VersionVerdict.unknown,
    ),
    assetName: safeStr(j['assetName']),
    assetUrl: safeStr(j['assetUrl']),
    assetSize: safeInt(j['assetSize']),
    altAssetName: safeStr(j['altAssetName']),
    altAssetUrl: safeStr(j['altAssetUrl']),
    altAssetSize: safeInt(j['altAssetSize']),
    assetVersionCode: safeInt(j['assetVersionCode']),
    assetDigest: safeStr(j['assetDigest']),
    assetUpdatedAt: safeStr(j['assetUpdatedAt']),
    assetRecheckNeeded: safeBool(j['assetRecheckNeeded']),
    assetRecheckInstalledVersion: safeStr(j['assetRecheckInstalledVersion']),
    assetRecheckInstalledVersionCode: safeInt(
      j['assetRecheckInstalledVersionCode'],
    ),
    pickReason: safeStr(j['pickReason']),
    checkedAt: safeInt(j['checkedAt']),
  );
}

/// 更新缓存条目是否已失效（纯判定，角标残留根因收口处）：
/// 应用已卸载、已解除/跳过关联、关联已改到别的仓库，或
/// 已装版本已不低于缓存的最新版（升级后旧「有新版」条目），
/// 都算失效须修剪——旧逻辑这些路径只跳过不删，条目留在
/// 缓存里被角标计数，红点/数字偶尔残留不消失。
/// 自身条目按自更新通道判定（同基数正式版对 beta 不是
/// 新版），不走普通版本比较。判不了新旧（unknown）不删，
/// 不误杀真更新。
bool updateInfoIsStale(
  UpdateInfo info, {
  required String? installedVersion,
  required String? linkedFullName,
  bool isSelf = false,
  bool selfTagIsNewer = false,
  int installedVersionCode = 0,
  int nowMs = 0,
}) {
  // 离线/限流缓存过期：超过 14 天未复查的「有新版」
  // 条目失效修剪，角标不长期残留旧结论；下次检查
  // 成功会重建。nowMs=0（单测/旧调用）不启用过期。
  if (nowMs > 0 &&
      info.checkedAt > 0 &&
      info.verdict == VersionVerdict.newer &&
      nowMs - info.checkedAt > 14 * 24 * 60 * 60 * 1000) {
    return true;
  }
  if (installedVersion == null) return true; // 已卸载
  if (linkedFullName == null ||
      linkedFullName.toLowerCase() != info.fullName.toLowerCase()) {
    return true; // 未关联/已改关联，旧仓库的更新不算数
  }
  if (info.verdict != VersionVerdict.newer) return false;
  if (isSelf) return !selfTagIsNewer;
  // 已知资产 versionCode 一并判定（找茬 P1-7）：tag 新但
  // 包 versionCode 不高于已装的误报条目失效修剪；同名
  // 热修复 versionCode 更高的真更新不被 versionName 误杀。
  // 同 tag 资产已变更的疑似热修复（P1-5）靠复核标记
  // 保留：已装未变时不修剪，已装变化（装上热修复）
  // 后标记失效、条目修剪，不残留角标。
  final recheckApplies = info.recheckStillApplies(
    installedVersion: installedVersion,
    installedVersionCode: installedVersionCode,
  );
  return compareVersions(
        latestTag: info.latestTag,
        installedVersion: installedVersion,
        latestVersionCode: info.assetVersionCode,
        installedVersionCode: installedVersionCode,
        assetChange: recheckApplies
            ? AssetIdentityChange.changed
            : AssetIdentityChange.unknown,
      ).verdict ==
      VersionVerdict.upToDate;
}

/// 应用库数字角标计数（纯判定）：已装列表读到后只数仍
/// 已装且关联仓库与缓存一致的条目，卸载/解除关联的残留
/// 条目不计数（修剪落盘前的防御层）；已装列表还没读到
/// 时按缓存原样数，不先闪成 0 再跳回来。
int countApkUpdateBadges(
  Iterable<UpdateInfo> infos, {
  required bool installedLoaded,
  required Set<String> installedPackages,
  required String? Function(String packageName) linkedFullNameFor,
}) {
  var count = 0;
  for (final info in infos) {
    if (!info.hasApkUpdate) continue;
    if (installedLoaded) {
      if (!installedPackages.contains(info.packageName)) continue;
      final linked = linkedFullNameFor(info.packageName);
      if (linked == null ||
          linked.toLowerCase() != info.fullName.toLowerCase()) {
        continue;
      }
    }
    count++;
  }
  return count;
}

/// 旧版公共 Downloads/GitApps 真实路径：由应用专属
/// 下载目录（.../Android/data/pkg/files/Download/GitApps）
/// 推导存储根，不硬编码 /storage/emulated/0（多用户/
/// 异形存储下错误）；推导不出返回 null 只用本地路径。
String? legacyPublicDownloadPath(String downloadDir, String fileName) {
  final marker = '/Android/data/';
  final idx = downloadDir.indexOf(marker);
  if (idx <= 0) return null;
  return '${downloadDir.substring(0, idx)}/Download/GitApps/$fileName';
}

/// 下载任务状态（单任务，叶子读取进度避免整树重建）。
class DownloadState {
  const DownloadState({
    this.fileName = '',
    this.repoFullName = '',
    this.downloaded = 0,
    this.total = 0,
    this.running = false,
    this.speedBps = 0,
    this.status = '',
    this.segments = const [],
    this.threads = const [],
    this.phase = 'downloading',
    this.race = const [],
    this.raceLines = const [],
    this.error,
    this.donePath,
  });

  final String fileName;

  /// 下载身份：所属仓库全名。按钮只认自己仓库的下载，
  /// 不再只按文件名/全局 running 全变下载中。
  final String repoFullName;
  final int downloaded;
  final int total;
  final bool running;
  final int speedBps;
  final String status;

  /// 各小块完成比例（分段色块条），单连接单元素。
  final List<double> segments;

  /// 活跃线程真实快照（线程数=长度，单连接一条）。
  final List<DownloadThreadProgress> threads;

  /// downloading/merging/verifying/installing/done：
  /// 合并/校验/安装阶段显示阶段状态，不假卡 100%。
  final String phase;
  final List<RaceResult> race;
  final List<RaceLineProgress> raceLines;
  final String? error;
  final String? donePath;

  double? get fraction => total > 0 && downloaded <= total
      ? (downloaded / total).clamp(0.0, 1.0)
      : null;

  /// 剩余秒数（真实速度算，速度为 0/已下满返回 null）。
  int? get etaSeconds {
    if (speedBps <= 0 || total <= 0 || downloaded >= total) return null;
    return ((total - downloaded) / speedBps).ceil();
  }
}

/// 下载任务记录（62/208）：单任务落盘，失败保留任务卡
/// 入口可重试；杀进程后启动恢复——running 态说明上次
/// 被中断（分片保留可续传），转失败态展示不假装还在下。
/// 成功/被否决停下即清记录，不留假任务。
class DownloadTaskRecord {
  const DownloadTaskRecord({
    required this.assetName,
    required this.assetUrl,
    this.assetSize = 0,
    this.assetDigest = '',
    this.assetUpdatedAt = '',
    this.repo = '',
    this.tag = '',
    this.packageName = '',
    this.expectedPackageName = '',
    this.line = 'auto',
    this.autoInstall,
    this.installMethod = 'installer',
    this.forUpdate = false,
    this.status = 'running', // running/failed/cancelled
    this.error = '',
    this.downloaded = 0,
    this.total = 0,
    this.updatedAt = 0,
  });

  final String assetName;
  final String assetUrl;
  final int assetSize;
  final String assetDigest;
  final String assetUpdatedAt;
  final String repo;
  final String tag;
  final String packageName;
  final String expectedPackageName;
  final String line;
  final bool? autoInstall;
  final String installMethod;
  final bool forUpdate;
  final String status;
  final String error;
  final int downloaded;
  final int total;
  final int updatedAt;

  ReleaseAsset get asset => ReleaseAsset(
    name: assetName,
    size: assetSize,
    url: assetUrl,
    digest: assetDigest,
    updatedAt: assetUpdatedAt,
  );

  DownloadTaskRecord copyWith({
    String? status,
    String? error,
    int? downloaded,
    int? total,
  }) => DownloadTaskRecord(
    assetName: assetName,
    assetUrl: assetUrl,
    assetSize: assetSize,
    assetDigest: assetDigest,
    assetUpdatedAt: assetUpdatedAt,
    repo: repo,
    tag: tag,
    packageName: packageName,
    expectedPackageName: expectedPackageName,
    line: line,
    autoInstall: autoInstall,
    installMethod: installMethod,
    forUpdate: forUpdate,
    status: status ?? this.status,
    error: error ?? this.error,
    downloaded: downloaded ?? this.downloaded,
    total: total ?? this.total,
    updatedAt: DateTime.now().millisecondsSinceEpoch,
  );

  Map<String, Object?> toJson() => {
    'assetName': assetName,
    'assetUrl': assetUrl,
    'assetSize': assetSize,
    'assetDigest': assetDigest,
    'assetUpdatedAt': assetUpdatedAt,
    'repo': repo,
    'tag': tag,
    'packageName': packageName,
    'expectedPackageName': expectedPackageName,
    'line': line,
    'autoInstall': autoInstall,
    'installMethod': installMethod,
    'forUpdate': forUpdate,
    'status': status,
    'error': error,
    'downloaded': downloaded,
    'total': total,
    'updatedAt': updatedAt,
  };

  static DownloadTaskRecord? fromJson(Map<String, Object?> j) {
    final name = '${j['assetName'] ?? ''}'.trim();
    final url = '${j['assetUrl'] ?? ''}'.trim();
    if (name.isEmpty || url.isEmpty) return null;
    int n(String k) => j[k] is num ? (j[k] as num).toInt() : 0;
    final status = '${j['status'] ?? ''}';
    return DownloadTaskRecord(
      assetName: name,
      assetUrl: url,
      assetSize: n('assetSize'),
      assetDigest: '${j['assetDigest'] ?? ''}',
      assetUpdatedAt: '${j['assetUpdatedAt'] ?? ''}',
      repo: '${j['repo'] ?? ''}',
      tag: '${j['tag'] ?? ''}',
      packageName: '${j['packageName'] ?? ''}',
      expectedPackageName: '${j['expectedPackageName'] ?? ''}',
      line: const ['auto', 'direct', 'mirror'].contains(j['line'])
          ? '${j['line']}'
          : 'auto',
      autoInstall: j['autoInstall'] is bool ? j['autoInstall'] as bool : null,
      installMethod: '${j['installMethod'] ?? 'installer'}',
      forUpdate: j['forUpdate'] == true,
      status: const ['running', 'failed', 'cancelled'].contains(status)
          ? status
          : 'failed',
      error: '${j['error'] ?? ''}',
      downloaded: n('downloaded'),
      total: n('total'),
      updatedAt: n('updatedAt'),
    );
  }
}

class AppState extends ChangeNotifier {
  AppState({required this.supportDir, required this.downloadDir}) {
    Api.instance.authTokenProvider = () => _githubToken;
  }

  final String supportDir;
  final String downloadDir;

  AppSettings settings = AppSettings();
  final Map<String, Repo> favorites = {};

  /// 收藏来源标记（防串账号）：fullName 小写 → 来源集，
  /// 'local'=本地收藏，其余为星标所属账号 login 小写。
  /// favorites 本体仍是全局镜像表（备份/旧版兼容），
  /// 可见性按来源判定：登录后只见本地+当前账号来源，
  /// 其它账号星标不冒充当前账号收藏、也不进一键加星标；
  /// 未登录见全部（退出保留本地收藏的旧口径不变）。
  /// 持久化 favorite_sources.json，随全备份导出。
  static const favoriteSourceLocal = 'local';
  final Map<String, Set<String>> favoriteSources = {};

  Set<String> favoriteSourcesOf(String fullName) =>
      favoriteSources[fullName.toLowerCase()] ?? const <String>{};

  /// 当前身份下该收藏是否可见（本地/当前账号/未登录全部；
  /// 无来源标记的旧数据按本地计，不凭空消失）。
  bool isFavoriteVisible(String fullName) {
    if (_favoriteKey(fullName) == null) return false;
    final sources = favoriteSourcesOf(fullName);
    if (sources.isEmpty || sources.contains(favoriteSourceLocal)) {
      return true;
    }
    final owner = _starredOwner;
    if (owner.isEmpty) return true;
    return sources.contains(owner);
  }

  /// 当前身份可见的收藏（收藏页/我的页/计数/画像共用）。
  List<Repo> get visibleFavorites =>
      favorites.values.where((r) => isFavoriteVisible(r.fullName)).toList();

  void _addFavoriteSource(String fullName, String source) {
    if (source.isEmpty) return;
    favoriteSources
        .putIfAbsent(fullName.toLowerCase(), () => <String>{})
        .add(source);
  }

  /// 移除一个来源；来源集空且无其它来源时才删镜像条目，
  /// 返回条目是否已删除。本地/其它账号来源保留不串删。
  bool _removeFavoriteSource(String fullName, String source) {
    final lower = fullName.toLowerCase();
    final sources = favoriteSources[lower];
    if (sources == null) {
      // 无标记旧数据：按本地条目处理，删条目本身。
      final key = _favoriteKey(fullName);
      if (key != null) favorites.remove(key);
      return true;
    }
    sources.remove(source);
    if (sources.isNotEmpty) return false;
    favoriteSources.remove(lower);
    final key = _favoriteKey(fullName);
    if (key != null) favorites.remove(key);
    return true;
  }

  /// 点赞（表示不错）：本地独立于收藏/星标，likes.json 持久化，
  /// 列表集成在收藏页下方。信号弱于下载/星标。
  final Map<String, Repo> likes = {};

  /// GitHub 登录态：Token 只在内存 + Keystore 安全存储，绝不转发后端、
  /// 不进备份。未登录收藏=本地；登录后收藏=GitHub 星标（本地镜像合并）。
  GithubUser? githubUser;
  String? _githubToken;

  /// 当前账号完整凭据束（含 refresh_token 与过期时刻）：
  /// 临过期/401 后自动刷新轮换落盘；旧存档无 refresh
  /// 时为空束，401 明示重新登录一次后才自动刷新。
  GithubCredential? _githubCredential;

  /// 多账号（lhj 2026-12-25）：账号索引只存公开资料
  /// （github_accounts.json），Token 按 login 分键进
  /// Keystore 安全存储，当前账号指针在索引里。添加账号
  /// 不退出旧账号，切换只换当前指针+Token，退出只删
  /// 当前账号并自动切到下一个已保存账号（没有才未登录）。
  List<GithubUser> githubAccounts = [];
  String activeGithubLogin = '';
  bool get isLoggedIn =>
      githubUser != null &&
      githubUser!.login.isNotEmpty &&
      _githubToken != null &&
      _githubToken!.isNotEmpty;
  String? authError;

  /// 401 登录失效留痕：失效账号 login 与失效时刻（毫秒），
  /// 落盘 auth_expired.json，重启仍可见并可一键重新登录；
  /// 该账号重新登录成功或用户手动关闭后清除。账号本身
  /// 已按 401 口径移除索引/凭据，留痕不保留 Token。
  String expiredGithubLogin = '';
  int expiredGithubAt = 0;
  bool get hasAuthExpiredNotice => expiredGithubLogin.isNotEmpty;

  String get authExpiredNotice => tr(
    '@$expiredGithubLogin 登录已失效（401），已保留账号与凭据，请重新登录确认',
    '@$expiredGithubLogin sign-in expired (401); account and credential kept; sign in again to confirm',
  );

  void _recordAuthExpired(String login) {
    if (login.trim().isEmpty) return;
    expiredGithubLogin = login.trim();
    expiredGithubAt = DateTime.now().millisecondsSinceEpoch;
    _writeJsonSync('auth_expired.json', {
      'login': expiredGithubLogin,
      'at': expiredGithubAt,
    });
    authError = authExpiredNotice;
  }

  /// 关闭失效留痕（用户手动关闭，或该账号已重新登录）。
  void clearAuthExpiredNotice() {
    if (expiredGithubLogin.isEmpty && expiredGithubAt == 0) return;
    expiredGithubLogin = '';
    expiredGithubAt = 0;
    try {
      final file = _file('auth_expired.json');
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
    notifyListeners();
  }

  /// 星标/收藏数据口径显示名（详情页星标按钮、数据概览等）：
  /// 登录后是 GitHub 星标，未登录是本地收藏。不是标签名——
  /// 旧登录态「星标」标签页已报废，标签名见 [favoritesTabLabel]。
  String get favoriteLabel =>
      isLoggedIn ? tr('星标', 'Stars') : tr('收藏', 'Favorites');

  /// 标签栏 3 号位显示名（定版）：未登录「收藏」，登录后同一
  /// 位置替换为「我的」，不新增项；收藏页保留，登录后从
  /// 设置主页快捷入口打开。
  String get favoritesTabLabel =>
      isLoggedIn ? tr('我的', 'Me') : tr('收藏', 'Favorites');

  /// 登录代次：退出/新登录递增，迟到的恢复结果不覆盖当前状态。
  int _authGeneration = 0;
  int _restoringGeneration = -1;

  /// 安全存储 Token 读写串行链：登录落盘/退出删除/失效清理
  /// 按发起顺序执行且执行前复查代次，杜绝「退出后迟到的登录
  /// 把 Token 写回」「新登录后迟到的删除把新 Token 删掉」。
  Future<void> _authStoreChain = Future<void>.value();

  Future<T> _serializedAuthStore<T>(Future<T> Function() op) {
    final task = _authStoreChain.then((_) => op());
    _authStoreChain = task.then((_) {}, onError: (_) {});
    return task;
  }

  /// 收藏本地变更序号：星标同步拉取期间本地收藏被切换时，
  /// 旧同步结果作废重拉，不复活已取消/不删刚收藏的条目。
  int _favoriteMutationSeq = 0;

  /// 已同步星标集按账号分存（审计 P1）：login 小写 →
  /// fullName 小写集。切换账号即切集，同步失败不暂显
  /// 上一账号星标；移除账号只删该账号集。sync 时据
  /// 当前账号集移除已取消星标，本地独有收藏不在集内。
  final Map<String, Set<String>> _starredKeysByAccount = {};

  String get _starredOwner =>
      (githubUser?.login ?? activeGithubLogin).trim().toLowerCase();

  Set<String> get _starredKeys => _starredOwner.isEmpty
      ? const <String>{}
      : _starredKeysByAccount.putIfAbsent(_starredOwner, () => <String>{});

  /// 持久化最近一次失败说明（写盘失败不静默吞）。
  /// 每次失败递增 [persistErrorSeq] 并通知，外壳据序号
  /// 逐次弹横幅，不再只在启动时显示一次。
  String? persistError;
  int persistErrorSeq = 0;

  void _reportPersistError(String message) {
    persistError = message;
    persistErrorSeq++;
    notifyListeners();
  }

  final Map<String, MatchRecord> matches = {};
  final Map<String, InstallRecord> installRecords = {};

  /// 待确认安装：拉起安装器前落盘，回前台确认真实装上才收录。
  final Map<String, PendingInstall> pendingInstalls = {};
  final Map<String, UpdateInfo> updateCache = {};

  /// 资产复核结论持久缓存（verified_assets.json）：
  /// 复核过的资产不二次复核，装后删包不删结论；
  /// digest 变才重验。键见 recheckCacheKey。
  final Map<String, VerifiedAsset> verifiedAssets = {};

  /// 后台更新否决/待安装/基线记录（BackgroundUpdate.kt
  /// 写 background_update_vetoes.json，包名 →
  /// {veto/awaiting/baseline: 资产身份记录}）：前台
  /// 检查更新时读它，已被后台校验否决的同一资产
  /// 不再亮角标/重复下载（找茬 P1-7）；后台可能在
  /// 应用运行期间写入，检查前刷新重读。
  Map<String, Map<String, Object?>> backgroundUpdateRecords = {};

  List<InstalledApp> installedApps = const [];
  bool installedLoaded = false;

  /// 已装关联修订号：主页/搜索/收藏等卡片只监听它原地刷新
  /// 已安装标记，不整页重刷；识别/关联/卸载确认后递增。
  /// 旧逻辑卡片不监听状态，识别完成后主页仍显示下载、
  /// 进详情页才显示已安装（lhj 2026-12-25 报告）。
  final ValueNotifier<int> installedRevision = ValueNotifier<int>(0);
  void _bumpInstalledRevision() => installedRevision.value++;
  bool recognizing = false;
  String? recognizeError;
  Timer? _recognitionRetryTimer;
  int _recognitionRetryAttempt = 0;

  /// 二轮召回持久化轮转队列：包名 → 上次二轮尝试时间。
  /// 旧逻辑每轮只取最近安装 12 个，老未识别永远排不到；
  /// 改按上次尝试时间轮转，人人有机会进二轮。
  final Map<String, int> _recognitionFallbackAt = {};

  /// 内置本地识别库 v3（包名哈希索引），refresh/启动时加载。
  RecognitionDb _recognitionDb = RecognitionDb.empty;

  /// 识别开关副标题收录数：开源从内置库实际条数生成，
  /// 闭源为内置精确名单实际长度，均不写死。
  int get recognitionOpenCount => _recognitionDb.packageCount;
  int get recognitionClosedCount => builtinHiddenApps.length;

  /// 开源库包名精确命中（判定顺序第 1 步，压过一切屏蔽）。
  bool hasOpenRecognitionHit(String packageName) =>
      _recognitionDb.hasHit(packageName);

  /// 闭源屏蔽判定（第 2/3 步）：开源命中恒放行。
  bool isClosedBlockedPackage(String packageName) =>
      isClosedBlocked(packageName, openHit: hasOpenRecognitionHit(packageName));
  bool checkingUpdates = false;

  /// 检查进度（已查/总数）：单独通知，批量检查期间不逐个
  /// notifyListeners 全页重建，界面只重绘进度文字防卡。
  final ValueNotifier<(int, int)> updateCheckProgress =
      ValueNotifier<(int, int)>((0, 0));

  /// 最近一次安装包名核实提示（待确认入口包名不一致时明确提示不关联）。
  String? installNotice;
  String? updateError;

  /// 最近一轮更新检查失败明细（应用名+原因），供界面
  /// 明示哪几个失败并只重试失败项（QQ 反馈）。
  List<({String packageName, String label, String reason})>
  updateCheckFailures = const [];

  /// 最近一次备份导入降级明示（静默安装方式被降为系统
  /// 安装器时非空，导入入口 banner 必须带上）；无降级为
  /// null，每次导入先清旧值不串提示。
  String? backupImportNotice;

  /// 最近一次 downloadAsset 停装原因（包名/降级/签名
  /// 校验阻断时非空）：自更新据此如实回传停装明示，
  /// 不假报已拉起安装。每次 downloadAsset 先清旧值。
  String? installBlockReason;

  /// 签名风险弹窗确认回调（UI 层 main 注册 prism Dialog）：
  /// 所有校验失败（首装无法验证/签名不一致/digest 不符
  /// 或畸形/自更新不一致）都经它弹窗，用户点「无视风险
  /// 继续安装」返回 true 才放行；取消/划掉/未注册（后台、
  /// 无界面）一律 false 不安装、保留安装包，绝不静默放行。
  /// 已装更新读不到签名与正常通过不走此回调、不弹窗。
  Future<SignatureRiskChoice> Function(SignatureRiskPrompt prompt)?
  signatureRiskConfirmer;

  /// 本进程已确认的签名风险键（同一应用同一版本/资产
  /// 不反复弹窗；换版本/换资产/换失败原因重新确认）。
  final Set<String> _confirmedSignatureRiskKeys = {};

  /// 最近一次签名校验结果（诊断页可见，持久化
  /// signature_check.json，不含指纹等敏感信息）。
  SignatureCheckRecord? lastSignatureCheck;

  void _recordSignatureCheck(
    InstallVerification verification, {
    required String packageName,
    String repoFullName = '',
    String tag = '',
    bool confirmedRisk = false,
  }) {
    lastSignatureCheck = SignatureCheckRecord(
      timeMs: DateTime.now().millisecondsSinceEpoch,
      packageName: packageName,
      repoFullName: repoFullName,
      tag: tag,
      block: verification.block,
      detail: verification.detail,
      reason: verification.reason,
      allowed: verification.allowed,
      confirmedRisk: confirmedRisk,
    );
    _writeJson('signature_check.json', lastSignatureCheck!.toJson());
  }

  /// 弹签名风险确认（或命中本次已确认记录）：确认后记键，
  /// 同一应用同一版本后续校验（下载前否决→下载后安装）
  /// 不再反复弹窗。无确认回调（后台/无界面）返回 false。
  /// 下载前选了卸载重装的确认键（绑定 digest/哈希）：
  /// 下载后校验命中同一键直接走卸载流程，一次性消费。
  final Set<String> _uninstallReinstallKeys = {};

  Future<SignatureRiskChoice> _confirmSignatureRisk(
    SignatureRiskPrompt prompt,
  ) => _serializedInstall(() => _confirmSignatureRiskNow(prompt));

  Future<SignatureRiskChoice> _confirmSignatureRiskNow(
    SignatureRiskPrompt prompt,
  ) async {
    if (_uninstallReinstallKeys.remove(prompt.confirmKey) &&
        prompt.canUninstallReinstall) {
      return SignatureRiskChoice.uninstallReinstall;
    }
    // 一次性：命中即消费作废，再装同资产重新弹窗确认。
    if (_confirmedSignatureRiskKeys.remove(prompt.confirmKey)) {
      return SignatureRiskChoice.installAtRisk;
    }
    final confirmer = signatureRiskConfirmer;
    if (confirmer == null) return SignatureRiskChoice.cancel;
    SignatureRiskChoice choice;
    try {
      choice = await confirmer(prompt);
    } catch (_) {
      return SignatureRiskChoice.cancel;
    }
    if (choice == SignatureRiskChoice.installAtRisk) {
      _confirmedSignatureRiskKeys.add(prompt.confirmKey);
    } else if (choice == SignatureRiskChoice.uninstallReinstall) {
      _uninstallReinstallKeys.add(prompt.confirmKey);
    }
    return choice;
  }

  /// 卸载原应用并等卸载完成：拉起系统卸载确认（用户在
  /// 系统界面确认，卸载会清原应用数据，弹窗已明示），
  /// 轮询已装列表确认包消失才返回 true；取消/失败/超时
  /// 返回 false，调用方保留安装包可重试。
  Future<bool> uninstallAndWait(String packageName) async {
    if (Platform.isWindows) {
      // Windows 卸载入口：注册表 UninstallString 提权拉起
      // 系统卸载向导，轮询注册表确认条目消失。
      InstalledApp? target;
      for (final a in installedApps) {
        if (a.packageName == packageName) target = a;
      }
      final parts = (target?.manifestHint ?? '').split('\n');
      final uninstallString = parts.length > 1 ? parts[1].trim() : '';
      if (uninstallString.isEmpty) return false;
      final (ok, _) = await PlatformBridge.instance.uninstallWindowsApp(
        uninstallString,
      );
      if (!ok) return false;
    } else if (!await PlatformBridge.instance.uninstallApp(packageName)) {
      return false;
    }
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      installedApps = await PlatformBridge.instance.installedApps();
      installedLoaded = true;
      if (uninstallCompleted(
        installedApps.map((a) => a.packageName),
        packageName,
      )) {
        notifyListeners();
        return true;
      }
    }
    return false;
  }

  /// GitApps 自身新版提示：后台静默检查发现的新版 tag（持久化，
  /// 重启后红点仍在）；只提示不自动下载，点关于页才下载安装。
  String? selfUpdateTag;
  List<String> searchHistory = [];

  /// 主要界面旧缓存（main_page_cache.json）：发现页各分类首屏 +
  /// 账号公开资料。网速慢/断网先显示旧的，联网后台更新替换；
  /// 次要界面（详情/搜索结果等）不缓存，省内存。发现每分类封顶 30 条。
  final Map<int, List<Repo>> discoverCache = {};

  /// 各分类缓存落盘时间（毫秒）：缓存与预加载结合的判据——
  /// 新鲜缓存不重复预加载/后台更新，预加载优先补无缓存与最旧的分类，
  /// 预加载拉到的新数据回写缓存，断网/重启先显示旧的。
  final Map<int, int> discoverCacheAt = {};
  GithubUser? _cachedProfile;

  /// 缓存新鲜窗口：窗口内切分类直接用缓存，不再联网后台更新。
  static const discoverCacheFreshWindow = Duration(minutes: 10);

  bool isDiscoverCacheFresh(int category, {DateTime? now}) {
    final at = discoverCacheAt[category];
    if (at == null || (discoverCache[category]?.isEmpty ?? true)) {
      return false;
    }
    final age = (now ?? DateTime.now()).millisecondsSinceEpoch - at;
    return age >= 0 && age < discoverCacheFreshWindow.inMilliseconds;
  }

  /// 预加载分类顺序：无缓存的先补，其次最旧的先刷新；
  /// 当前分类与新鲜缓存不占预加载名额（调用方跳过新鲜项）。
  List<int> preloadCategoryOrder(int current, {int categoryCount = 5}) {
    final order = [
      for (var c = 0; c < categoryCount; c++)
        if (c != current) c,
    ];
    order.sort((a, b) {
      final aAt = discoverCache[a]?.isNotEmpty == true
          ? (discoverCacheAt[a] ?? 0)
          : -1;
      final bAt = discoverCache[b]?.isNotEmpty == true
          ? (discoverCacheAt[b] ?? 0)
          : -1;
      return aAt != bAt ? aAt.compareTo(bAt) : a.compareTo(b);
    });
    return order;
  }

  void _saveMainCache() => _writeJson('main_page_cache.json', {
    'discover': {
      for (final e in discoverCache.entries)
        '${e.key}': [for (final r in e.value.take(30)) r.toJson()],
    },
    'discoverAt': {
      for (final e in discoverCacheAt.entries) '${e.key}': e.value,
    },
    if (_cachedProfile != null) 'profile': _cachedProfile!.toJson(),
  });

  /// 发现页某分类拿到新数据后落盘（空结果不覆盖旧缓存）。
  /// 预加载与正常加载共用此入口：谁先拉到新数据谁回写缓存并刷新时间戳。
  void saveDiscoverCache(int category, List<Repo> items) {
    if (items.isEmpty) return;
    discoverCache[category] = items.take(30).toList();
    discoverCacheAt[category] = DateTime.now().millisecondsSinceEpoch;
    _saveMainCache();
  }

  void _saveProfileCache(GithubUser user) {
    _cachedProfile = user;
    _saveMainCache();
  }

  void _clearProfileCache() {
    _cachedProfile = null;
    _saveMainCache();
  }

  int selfUpdateCheckedAt = 0;
  bool _selfChecking = false;
  int _lastSelfAttemptAt = 0;

  /// 已装版本串（带通道标签）：预览版拼 -preview，正式版不拼。
  static String get _installedSelfVersion =>
      selfVersion; // beta3 自带 prerelease 标签，不再拼 -preview

  /// 更新缓存条目所记资产是否命中后台否决（7.8 #4/#15）：
  /// 用缓存里的资产名/地址/大小/digest/updated_at 还原
  /// 资产身份过 [backgroundVetoFor]，与联网检查同一口径。
  /// 无可安装资产名/地址的条目（zip 兜底/旧缓存）不判
  /// 否决，不拿不完整身份误杀真更新。
  bool _cachedUpdateVetoed(
    String packageName,
    UpdateInfo info,
    int installedVersionCode,
  ) {
    if (info.assetName.isEmpty || info.assetUrl.isEmpty) return false;
    final veto = backgroundVetoFor(
      packageName: packageName,
      fullName: info.fullName,
      tag: info.latestTag,
      asset: ReleaseAsset(
        name: info.assetName,
        size: info.assetSize,
        url: info.assetUrl,
        digest: info.assetDigest,
        updatedAt: info.assetUpdatedAt,
      ),
      installedVersionCode: installedVersionCode,
    );
    if (veto == null) return false;
    // 签名/digest 类校验否决不藏更新：用户点更新时弹
    // 风险弹窗确认后继续下载（已装读不到不弹窗直通），
    // 角标/红点保留；非校验类否决才判已否决藏提示。
    return vetoRiskBlock(_recordStr(veto, 'reason')) == null;
  }

  /// 自更新 tag 是否真新版：通道判定（同基数正式版对 betaN
  /// 不是新版；正式版 1.5.0 对 3.2.x -preview 是通道升级）
  /// 之外，已知该 tag 资产包 versionCode 不高于已装时否决
  /// （找茬 P1-7：停装后红点/角标不残留、不重复下载），
  /// 后台已否决的同一资产同样否决（7.8 #4/#15：tag 真新
  /// 但资产被否决时红点与角标一致不亮，不只清一边）。
  /// 同 tag 热修复（7.8 #15）：已知资产 versionCode 高于
  /// 已装即判新版——检查时 newerRecheckNeeded=false（vc
  /// 已知无需复核）不能再把红点/关于页提示挡掉，角标/
  /// 红点/关于/checkSelfUpdateOnly 共用本判定一致；
  /// vc 未知时靠资产已变更的待复核标记（找茬 P1-5）
  /// 保留提示，已装未变才认。
  bool _selfTagIsNewer(String tag) {
    final cached = updateCache[selfPackage];
    if (cached != null && cached.latestTag == tag) {
      if (cached.assetVersionCode > 0 &&
          cached.assetVersionCode <= selfVersionCode) {
        return false;
      }
      if (_cachedUpdateVetoed(selfPackage, cached, selfVersionCode)) {
        return false;
      }
    }
    // 无同 tag 缓存条目可对资产身份时（条目已被失效
    // 修剪删除、只剩红点 tag），按否决记录的 tag 兜底：
    // 该 tag 的资产已被否决就不再亮红点，不被通道判定
    // 复活；同 tag 换新资产时联网检查会重写缓存条目，
    // 届时走上方资产级判定，新资产不命中否决自动恢复。
    if (cached == null ||
        cached.latestTag != tag ||
        cached.assetName.isEmpty ||
        cached.assetUrl.isEmpty) {
      final veto = _backgroundRecord(selfPackage, 'veto');
      if (veto != null &&
          vetoRiskBlock(_recordStr(veto, 'reason')) == null &&
          _recordStr(veto, 'tag') == tag &&
          assetVetoApplies(
            sameAsset: true,
            vetoAssetVersionCode: _recordInt(veto, 'assetVersionCode'),
            vetoInstalledVersionCode: _recordInt(veto, 'installedVersionCode'),
            installedVersionCode: selfVersionCode,
          )) {
        return false;
      }
    }
    if (isNewerSelfUpdate(tag: tag, installedVersion: _installedSelfVersion)) {
      return true;
    }
    if (cached == null ||
        cached.latestTag != tag ||
        compareVersionTags(tag, _installedSelfVersion) != 0) {
      return false;
    }
    if (cached.assetVersionCode > selfVersionCode) return true;
    return cached.verdict == VersionVerdict.newer &&
        cached.recheckStillApplies(
          installedVersion: _installedSelfVersion,
          installedVersionCode: selfVersionCode,
        );
  }

  bool get hasSelfUpdate {
    final tag = selfUpdateTag;
    if (tag == null || tag.isEmpty) return false;
    return _selfTagIsNewer(tag);
  }

  /// 应用库数字角标/顶栏可更新数（标签栏与顶栏共用同一口径，
  /// 见 countApkUpdateBadges）：残留条目不计数。
  int get apkUpdateBadgeCount => countApkUpdateBadges(
    updateCache.values,
    installedLoaded: installedLoaded,
    installedPackages: {for (final a in installedApps) a.packageName},
    linkedFullNameFor: linkedFullNameForPackage,
  );

  /// 修剪失效的更新缓存条目并落盘（卸载/解除关联/改关联/
  /// 已升级到最新版，见 updateInfoIsStale）；自身红点 tag
  /// 已不比当前版新时一并清掉。已装列表为空（首读失败保留
  /// 空表）时不修剪，防一次读失败把真角标全清掉。
  /// 返回是否删了条目。
  bool _pruneStaleUpdateCache() {
    if (installedApps.isEmpty) return false;
    final byPackage = {for (final a in installedApps) a.packageName: a};
    // 红点判定在删条目前捕获：自身条目被删后缓存里
    // 已无资产 vc/否决身份可查，只剩通道判定会把
    // 已否决/包不新于已装的 tag 复活成红点（7.8 #15）。
    final selfUpdateBeforePrune = hasSelfUpdate;
    var changed = false;
    for (final entry in updateCache.entries.toList()) {
      final info = entry.value;
      final stale = updateInfoIsStale(
        info,
        installedVersion: byPackage[entry.key]?.versionName,
        linkedFullName: linkedFullNameForPackage(entry.key),
        isSelf: entry.key == selfPackage,
        selfTagIsNewer:
            entry.key == selfPackage && _selfTagIsNewer(info.latestTag),
        installedVersionCode: byPackage[entry.key]?.versionCode ?? 0,
        nowMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (stale) {
        updateCache.remove(entry.key);
        changed = true;
      }
    }
    if (selfUpdateTag != null && !selfUpdateBeforePrune) {
      selfUpdateTag = null;
      _saveSelfUpdate();
      changed = true;
    }
    if (changed) _saveUpdateCache();
    return changed;
  }

  final ValueNotifier<DownloadState> download = ValueNotifier(
    const DownloadState(),
  );

  /// 当前/最近失败的下载任务（62/208）：应用库顶部任务
  /// 卡据此显示重试入口；启动时从落盘恢复。
  DownloadTaskRecord? downloadTask;

  /// 本次启动恢复出的未完成任务（主界面据此提示一次）。
  bool restoredDownloadTask = false;

  void _persistDownloadTask() {
    _writeJson('download_task.json', downloadTask?.toJson() ?? const {});
  }

  void _clearDownloadTask() {
    if (downloadTask == null) return;
    downloadTask = null;
    restoredDownloadTask = false;
    _persistDownloadTask();
    notifyListeners();
  }

  /// 关闭失败任务卡（用户明确不要了）：清记录与失败态，
  /// 已下分片保留，下次同资产下载仍可续传。
  void dismissDownloadTask() {
    final task = downloadTask;
    _clearDownloadTask();
    if (task != null &&
        !download.value.running &&
        download.value.fileName == task.assetName) {
      download.value = const DownloadState();
    }
  }

  /// 按记录重试下载（任务卡入口）：参数与原任务一致，
  /// 分片续传由下载器按已有 .part 接续。
  Future<String> retryDownloadTask() {
    final task = downloadTask;
    if (task == null) {
      throw ApiException(tr('没有可重试的下载任务', 'No download task to retry'));
    }
    return downloadAsset(
      task.asset,
      repoFullName: task.repo.isEmpty ? null : task.repo,
      tag: task.tag.isEmpty ? null : task.tag,
      packageName: task.packageName.isEmpty ? null : task.packageName,
      expectedPackageName: task.expectedPackageName.isEmpty
          ? null
          : task.expectedPackageName,
      line: task.line,
      autoInstall: task.autoInstall,
      installMethod: task.installMethod,
      forUpdate: task.forUpdate,
    );
  }

  /// 计费/弱网状态（原生检测，启动与回前台刷新）：真时预加载
  /// 自动降一档。读不到状态为 false 不误降级。
  bool networkMeteredOrWeak = false;

  /// 当前生效预加载计划：档位预算叠加自动降级（计费/弱网
  /// 降一档，下载中/登录暂停全停）。各页预取与启动调度
  /// 统一读它，设置改档立即生效不重启。
  /// 玻璃生效档即用户设置值（不按处理器封顶）。
  int get effectiveGlassTier => settings.glass.clamp(0, 3);

  /// 应用统一调度参数：翻译并发与图片缓存上限。
  void applyUnifiedPerf() {
    Translator.instance.maxConcurrency = unifiedTranslateConcurrency;
    try {
      PaintingBinding.instance.imageCache
        ..maximumSize = unifiedImageCacheCount
        ..maximumSizeBytes = unifiedImageCacheBytes;
    } catch (_) {
      // 无 binding（纯逻辑测试）时跳过。
    }
  }

  PreloadPlan get preloadPlan => effectivePreloadPlan(
    settings.preloadTier,
    meteredOrWeak: networkMeteredOrWeak,
    downloading: download.value.running,
    backgroundPaused: backgroundWorkPaused,
  );

  Future<void> refreshNetworkCost() async {
    // 选线分桶（beta34）：换网切桶，探针结果记进当前
    // 运营商+接入类型桶，排序优先本网成绩。
    currentRouteBucket = await PlatformBridge.instance.networkBucket();
    final weak = await PlatformBridge.instance.networkMeteredOrWeak();
    if (weak != networkMeteredOrWeak) {
      networkMeteredOrWeak = weak;
      notifyListeners();
    }
  }

  File _file(String name) => File('$supportDir/$name');

  /// 上次完成启动配置页时记录的版本（onboarding_version.json，
  /// 不进设置备份：导入旧配置不能冒充已看过新版引导）。
  /// 0/空 = 从未记录（全新安装，或本功能上线前的老用户）。
  int _lastSeenVersionCode = 0;
  String _lastSeenVersion = '';
  int get lastSeenVersionCode => _lastSeenVersionCode;
  String get lastSeenVersion => _lastSeenVersion;

  /// 本次弹引导是因为更新了软件（已有设置、版本与上次记录不同），
  /// 引导页据此提示已有设置已保留；全新安装/重装为 false。
  bool onboardingForUpdate = false;

  /// 是否需要弹启动配置页：未完成，或版本已变化（load 时判定）。
  bool get needsOnboarding => !settings.onboardingDone;

  /// 完成/跳过启动配置页：标记完成并记录当前版本，之后同版本
  /// 启动不再弹；下次更新（versionCode/version 任一变化）再弹一次。
  /// 只在完成时记录——中途杀进程下次启动仍会弹，不假装看过。
  void completeOnboarding() {
    _lastSeenVersionCode = selfVersionCode;
    _lastSeenVersion = selfVersion;
    onboardingForUpdate = false;
    _writeJson('onboarding_version.json', {
      'lastSeenVersionCode': _lastSeenVersionCode,
      'lastSeenVersion': _lastSeenVersion,
    });
    updateSettings((x) => x.onboardingDone = true);
  }

  Future<void> load() async {
    AvatarDiskCache.instance.configure(supportDir);
    applyUnifiedPerf();
    // 首次安装/重装后无 settings.json：必须弹启动配置页。
    // fromJson 缺字段默认 onboardingDone=false（审计 P0）：
    // 缺字段不跳过引导，显式完成标记才算看过。
    final settingsFileExisted = await _file('settings.json').exists();
    settings = AppSettings.fromJson(await _readJson('settings.json'));
    syncCustomMirrors(settings.customMirrors);
    // 审计 P0：老用户迁移只开安全档，绝不自动写
    // accelMode=full/accelFullAck=true 替用户确认风险；
    // 全部加速须用户在引导/设置里显式确认。老用户此前
    // 已显式确认过的（fromJson 显式 full+ack）保留不动。
    if (!settings.accelDefaultApplied) {
      settings.accelDefaultApplied = true;
      if (settingsFileExisted &&
          !(settings.accelMode == accelModeFull && settings.accelFullAck)) {
        settings.accelEnabled = true;
        settings.accelMode = accelModeSafe;
        settings.accelFullAck = false;
      }
      _writeJson('settings.json', settings.toJson());
    }
    // 加速池扩容迁移 V3（找茬 P1-5）：只开启新增默认开且
    // 用户没手动关过的线路，绝不清用户手动关闭名单（旧 V2
    // 清名单会无提示重开用户关掉的线路并波及下载/搜索
    // 镜像池）。历史无手动记录时保守保留关闭名单，引导页
    // 明示可到设置逐条开启/恢复默认。逻辑见 settings.dart
    // migrateAccelPoolPreservingUserClosed。
    if (migrateAccelPoolPreservingUserClosed(
      settings,
      hadStoredSettings: settingsFileExisted,
    )) {
      _writeJson('settings.json', settings.toJson());
    }
    // beta33 镜像池扩容迁移 V4：死线降级移出默认开启，
    // 新增优质线路默认开启（见 settings.dart
    // migrateMirrorPoolBeta33 与 fromJson 新线路口径）。
    if (migrateMirrorPoolBeta33(
      settings,
      hadStoredSettings: settingsFileExisted,
    )) {
      _writeJson('settings.json', settings.toJson());
    }
    // beta34 观察池默认开启迁移 V5（探活门控转正）。
    if (migrateMirrorPoolBeta34(
      settings,
      hadStoredSettings: settingsFileExisted,
    )) {
      _writeJson('settings.json', settings.toJson());
    }
    // 150 镜像默认开启迁移（手动关过的保留）。
    if (migrateMirrorPool150(
      settings,
      hadStoredSettings: settingsFileExisted,
    )) {
      _writeJson('settings.json', settings.toJson());
    }
    // 下载镜像默认打开 + 多线程默认 16（上限 128，lhj 定版；
    // 此前默认 32）：老用户一次性迁移并落盘标记，仍为旧
    // 默认 32 的迁到 16、手动改过的值保留（见
    // migrateDownloadThreadsDefault）；之后在设置/引导页
    // 关镜像或改线程数都尊重，不重复强制；全新安装构造
    // 默认已是开+16，只补标记。
    final threadsMigrated = migrateDownloadThreadsDefault(
      settings,
      hadStoredSettings: settingsFileExisted,
    );
    if (!settings.mirrorDefaultApplied || threadsMigrated) {
      if (settingsFileExisted && !settings.mirrorDefaultApplied) {
        settings.mirrorEnabled = true;
      }
      settings.mirrorDefaultApplied = true;
      _writeJson('settings.json', settings.toJson());
    }
    // 更新后重新弹启动配置页：已有设置原样保留，只把完成标记
    // 在内存里重置（不立即落盘，靠 lastSeen 不匹配下次仍能判定）；
    // 完成/跳过时 completeOnboarding 记录新版本后同版本不再弹。
    // 老用户无 lastSeen 记录（本功能上线前）同样视为版本变化弹一次，
    // 之后即有记录。降级安装 version 不同也弹（版本变化即弹）。
    final seen = await _readJson('onboarding_version.json');
    _lastSeenVersionCode = safeInt(seen['lastSeenVersionCode']);
    _lastSeenVersion = safeStr(seen['lastSeenVersion']);
    final versionChanged =
        _lastSeenVersionCode != selfVersionCode ||
        _lastSeenVersion != selfVersion;
    onboardingForUpdate = settingsFileExisted && versionChanged;
    if (!settingsFileExisted || versionChanged) {
      settings.onboardingDone = false;
    }
    lastSignatureCheck = SignatureCheckRecord.fromJson(
      await _readJson('signature_check.json'),
    );
    final mainCache = await _readJson('main_page_cache.json');
    final cachedDiscover = mainCache['discover'];
    if (cachedDiscover is Map) {
      for (final e in cachedDiscover.entries) {
        final category = int.tryParse('${e.key}');
        if (category == null || e.value is! List) continue;
        final items = [
          for (final item in e.value as List)
            if (item is Map) Repo.fromCacheJson(stringKeyMap(item)),
        ].where((r) => r.fullName.contains('/')).take(30).toList();
        if (items.isNotEmpty) discoverCache[category] = items;
      }
    }
    final cachedAt = mainCache['discoverAt'];
    if (cachedAt is Map) {
      for (final e in cachedAt.entries) {
        final category = int.tryParse('${e.key}');
        if (category == null || !discoverCache.containsKey(category)) {
          continue;
        }
        final at = safeInt(e.value);
        if (at > 0) discoverCacheAt[category] = at;
      }
    }
    final cachedProfile = mainCache['profile'];
    if (cachedProfile is Map) {
      final user = GithubUser.fromJson(stringKeyMap(cachedProfile));
      if (user.login.isNotEmpty) _cachedProfile = user;
    }
    // 多账号索引（公开资料+当前指针，Token 在安全存储分键）。
    final accountIndex = parseGithubAccounts(
      await _readJson('github_accounts.json'),
    );
    githubAccounts = accountIndex.accounts;
    activeGithubLogin = accountIndex.active;
    if (activeGithubLogin.isNotEmpty) {
      _cachedProfile = githubAccounts.firstWhere(
        (u) => u.login.toLowerCase() == activeGithubLogin.toLowerCase(),
        orElse: () => _cachedProfile ?? githubAccounts.first,
      );
    }
    syncCustomMirrors(settings.customMirrors);
    _syncSearchFlags();
    _applyTranslateConfig();
    unawaited(loadAiTranslateKey());
    _applyMirrorConfig();
    _applyAccelConfig();
    _configureHaptics();
    loadAccelServiceKeys();
    // 界面多语种运行时翻译：译文缓存落 supportDir，翻译走用户
    // 配置的引擎链（顺序/开关真生效，force 跳过文字系统粗判）。
    L10n.setting = settings.language;
    L10n.configureRuntime(
      cacheDir: supportDir,
      translator: (text, target) async => (await Translator.instance.translate(
        text,
        target: target,
        force: true,
      )).text,
    );
    for (final e in (await _readJson('favorites.json')).entries) {
      if (e.value is Map) {
        final repo = Repo.fromCacheJson(stringKeyMap(e.value));
        // 大小写去重：同仓库只留一份，key 用仓库自身 fullName。
        final key = repo.fullName.contains('/') ? repo.fullName : e.key;
        favorites.removeWhere((k, _) => k.toLowerCase() == key.toLowerCase());
        favorites[key] = repo;
      }
    }
    for (final e in (await _readJson('likes.json')).entries) {
      if (e.value is Map) {
        final repo = Repo.fromCacheJson(stringKeyMap(e.value));
        final key = repo.fullName.contains('/') ? repo.fullName : e.key;
        likes.removeWhere((k, _) => k.toLowerCase() == key.toLowerCase());
        likes[key] = repo;
      }
    }
    for (final e in (await _readJson('starred_keys.json')).entries) {
      if (e.value is Map) {
        // 新格式：{login: {fullName: true}} 分账号。
        final set = _starredKeysByAccount.putIfAbsent(
          e.key.toLowerCase(),
          () => <String>{},
        );
        for (final inner in (e.value as Map).entries) {
          if (inner.value == true && inner.key is String) {
            set.add((inner.key as String).toLowerCase());
          }
        }
      } else if (e.value == true && activeGithubLogin.isNotEmpty) {
        // 旧扁平格式迁移到当前账号名下，不串给其它账号。
        _starredKeysByAccount
            .putIfAbsent(activeGithubLogin.toLowerCase(), () => <String>{})
            .add(e.key.toLowerCase());
      }
    }
    // 收藏来源标记：有文件按文件读；缺失条目迁移推导——
    // 在某账号星标集内记该账号来源，否则记本地，不丢
    // 不串。推导后落盘，下次启动直接读标记。
    for (final e in (await _readJson('favorite_sources.json')).entries) {
      if (e.value is List) {
        final sources = {
          for (final s in e.value as List)
            if (s is String && s.trim().isNotEmpty) s.trim().toLowerCase(),
        };
        if (sources.isNotEmpty) {
          favoriteSources[e.key.toLowerCase()] = sources;
        }
      }
    }
    var favoriteSourcesMigrated = false;
    for (final repo in favorites.values) {
      final lower = repo.fullName.toLowerCase();
      if (favoriteSources.containsKey(lower)) continue;
      final owners = {
        for (final e in _starredKeysByAccount.entries)
          if (e.value.contains(lower)) e.key,
      };
      favoriteSources[lower] = owners.isEmpty ? {favoriteSourceLocal} : owners;
      favoriteSourcesMigrated = true;
    }
    if (favoriteSourcesMigrated) _saveFavoriteSources();
    // 401 失效留痕恢复：重启后仍提示重新登录。
    final authExpired = await _readJson('auth_expired.json');
    expiredGithubLogin = safeStr(authExpired['login']).trim();
    expiredGithubAt = safeInt(authExpired['at']);
    if (hasAuthExpiredNotice) authError = authExpiredNotice;
    for (final e in (await _readJson('matches.json')).entries) {
      if (e.value is Map) {
        final record = MatchRecord.fromJson(stringKeyMap(e.value));
        // key 以记录内包名为准：旧数据/导入若 key 与包名不一致，
        // 按文件 key 存会留一条查不到的幽灵记录（如自身 skipped
        // 躲在异名 key 下），归一后 ensureSelfAssociation 才能覆盖。
        final key = record.packageName.isNotEmpty ? record.packageName : e.key;
        matches[key] = record;
      }
    }
    for (final e in (await _readJson('recognition_fallback.json')).entries) {
      if (e.value is num) {
        _recognitionFallbackAt[e.key] = (e.value as num).toInt();
      }
    }
    for (final e in (await _readJson('install_records.json')).entries) {
      if (e.value is Map) {
        final record = InstallRecord.fromJson(stringKeyMap(e.value));
        final key = record.packageName.isNotEmpty ? record.packageName : e.key;
        installRecords[key] = record;
      }
    }
    ensureSelfAssociation();
    for (final e in (await _readJson('update_cache.json')).entries) {
      if (e.value is Map) {
        updateCache[e.key] = UpdateInfo.fromJson(stringKeyMap(e.value));
      }
    }
    for (final e in (await _readJson('pending_installs.json')).entries) {
      if (e.value is Map) {
        final pending = PendingInstall.fromJson(stringKeyMap(e.value));
        if (pending.packageName.isNotEmpty) {
          pendingInstalls[pending.packageName] = pending;
        }
      }
    }
    for (final e in (await _readJson('downloaded_packages.json')).entries) {
      if (e.value is Map) {
        downloadedPackages[e.key] = stringKeyMap(e.value);
      }
    }
    // 下载任务恢复（208）：上次 running 态=进程被杀/关
    // 闭时下载未完成，转失败态保留任务卡可续传重试；
    // failed/cancelled 原样恢复。已下载完成有记录的
    // 不恢复（成功时已清，此为异常残留兜底）。
    final taskJson = await _readJson('download_task.json');
    var restoredTask = DownloadTaskRecord.fromJson(stringKeyMap(taskJson));
    if (restoredTask != null &&
        isDownloaded(
          restoredTask.asset,
          repo: restoredTask.repo,
          tag: restoredTask.tag,
        )) {
      restoredTask = null;
      _writeJson('download_task.json', const {});
    }
    if (restoredTask != null) {
      if (restoredTask.status == 'running') {
        restoredTask = restoredTask.copyWith(
          status: 'failed',
          error: tr(
            '上次下载被中断（应用被关闭），已保留进度，可重试续传',
            'Last download was interrupted (app closed); progress kept, retry to resume',
          ),
        );
      }
      downloadTask = restoredTask;
      restoredDownloadTask = true;
      _persistDownloadTask();
      download.value = DownloadState(
        fileName: restoredTask.assetName,
        repoFullName: restoredTask.repo,
        downloaded: restoredTask.downloaded,
        total: restoredTask.total,
        error: restoredTask.error.isEmpty
            ? tr('下载未完成，可重试', 'Download incomplete; retry available')
            : restoredTask.error,
      );
    }
    for (final e in (await _readJson('verified_assets.json')).entries) {
      if (e.value is Map) {
        final v = VerifiedAsset.fromJson(stringKeyMap(e.value));
        if (v != null) verifiedAssets[v.key] = v;
      }
    }
    _refreshBackgroundUpdateRecords();
    final history = await _readJson('search_history.json');
    searchHistory = [
      for (final e
          in (history['items'] is List ? history['items'] as List : const []))
        if (e is String && e.trim().isNotEmpty) e.trim(),
    ].take(12).toList();
    final selfUpdate = await _readJson('self_update.json');
    selfUpdateTag = safeStr(selfUpdate['tag']).isEmpty
        ? null
        : safeStr(selfUpdate['tag']);
    selfUpdateCheckedAt = safeInt(selfUpdate['checkedAt']);
    if (!hasSelfUpdate && selfUpdateTag != null) {
      // 已升级到该版（或更高）：清掉旧提示，红点不残留。
      selfUpdateTag = null;
      _saveSelfUpdate();
    }
    // 自身更新缓存同口径失效：只清红点 tag 不清缓存时，
    // 应用库数字角标仍数着升级前的「有新版」条目残留。
    final selfCached = updateCache[selfPackage];
    if (selfCached != null &&
        selfCached.verdict == VersionVerdict.newer &&
        !_selfTagIsNewer(selfCached.latestTag)) {
      updateCache.remove(selfPackage);
      _saveUpdateCache();
    }
    // 上次测得的线路延迟先载入单一数据源（找茬 P1-4）：
    // 进软件第一下载就按旧序排，本轮后台静默重测完再更新
    // （官方直连仍默认优先）；恢复按测得时刻新值优先，
    // 不再同一旧值灌两表、合并时旧盖新。
    restoreRouteLatencyJson(await _readJson('mirror_latency.json'));
    restoreRouteLatencyBucketsJson(
      await _readJson('mirror_latency_buckets.json'),
    );
    restoreWatchProbeStreaksJson(await _readJson('mirror_watch.json'));
    // 上次测得的翻译引擎速度先载入：进软件第一次翻译就按旧测速
    // 优先最快的，本轮后台重测完再更新。
    Translator.instance.restoreNodeHealth(
      (await _readJson('translate_node_health.json')).cast<String, Object?>(),
    );
    Translator.instance.restoreLatencyMs({
      for (final e in (await _readJson('translate_latency.json')).entries)
        if (e.value is num) e.key: (e.value as num).toInt(),
    });
    notifyListeners();
    // 启动错峰分级（beta26 预加载第一批）：首屏数据与首屏
    // 头像最高优先级，后台任务全部延后到空闲且串行错峰，
    // 不再 2/3/4/6 秒扎堆抢慢网带宽。档位决定跑不跑：
    // 关闭/省流不启动测速（用上次持久化结果）、不预热网页；
    // 均衡测速+翻译测速+登录/设备码 2 页预热；极速更早、
    // 网页全量。计费/弱网自动降一档，下载中/登录中全停，
    // 每步执行前重读生效计划，设置改档立即生效。
    unawaited(refreshNetworkCost());
    unawaited(_startupIdleTasks());
    unawaited(maybeAutoCleanCache());
    unawaited(cleanupShareTempPackages());
    // 冷启动立即后台读已装列表并识别（本地 IPC 不占网络）：
    // 主页/搜索卡片第一时间标已安装，不必先进应用库。
    unawaited(refreshInstalled());
    // 识别库后台加载供副标题收录数与屏蔽判定（不阻塞启动）。
    unawaited(
      loadRecognitionDb().then((db) {
        _recognitionDb = db;
        notifyListeners();
      }),
    );
    // 恢复登录态（不阻塞启动）：Token 从 Keystore 读，
    // 本地账号索引先显示，联网回读随后合并。
    restoreGithubLogin();
  }

  /// 等到可跑后台任务：登录暂停解除且无下载进行中。
  /// 下载/登录都是用户正在做的事，预取与测速全让带宽；
  /// 等待有上限，超时放弃本轮（下次启动/手动入口再跑），
  /// 不无限挂起占调度。
  Future<bool> _waitForIdle({int maxSeconds = 120}) async {
    for (var waited = 0; waited < maxSeconds; waited += 2) {
      await waitForBackgroundResume();
      if (!download.value.running) return true;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    return !download.value.running && !backgroundWorkPaused;
  }

  /// 进入登录入口时触发登录外壳预热（慢问题 P0）：不等
  /// 启动错峰链排到最后，用户点登录即暖 /login 与设备码
  /// 页外壳。不被登录暂停门挡住（原生 loginIntent 口径，
  /// 授权浏览器真加载时停掉让带宽）；档位/计费弱网/下载中
  /// 仍按计划门控（省流/关闭不预热）。原生 6 小时节流
  /// 成功才写，失败下次入口可重试。fire-and-forget。
  void prewarmGithubLoginPages() {
    if (!settings.useBuiltInBrowser) return;
    final plan = effectivePreloadPlan(
      settings.preloadTier,
      meteredOrWeak: networkMeteredOrWeak,
      downloading: download.value.running,
      // 登录意图预热本身不算后台抢带宽：暂停门不挡它。
      backgroundPaused: false,
    );
    if (plan.webPages <= 0) return;
    unawaited(
      PlatformBridge.instance.preloadGithubWeb(
        githubPreloadUrlsForTier(1, login: githubUser?.login ?? ''),
        loginIntent: true,
      ),
    );
  }

  /// 启动后台任务串行错峰：测速 → 自更新检查 → 翻译测速 →
  /// 网页预热，每步间隔数秒且重读档位计划。任一步失败
  /// 静默不影响后续与首屏；旧缓存先上屏口径不变。网页
  /// 预热另提前并行发起（见下），串行链末尾保留作失败重试。
  Future<void> _startupIdleTasks() async {
    // 网页预热提前（慢问题 P0）：旧顺序排测速+更新+翻译
    // 测速之后，开软件马上登录预热还没开始。现启动 3 秒后
    // 并行发起（仍等空闲：登录/下载中让路，登录入口另有
    // loginIntent 触发），串行链末尾同口径重试一次——
    // 成功已被原生节流挡住，失败不烧节流可真重试。
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 20));
      final plan = preloadPlan;
      if (plan.webPages > 0 &&
          settings.useBuiltInBrowser &&
          await _waitForIdle() &&
          preloadPlan.webPages > 0 &&
          settings.useBuiltInBrowser) {
        await PlatformBridge.instance.preloadGithubWeb(
          githubPreloadUrlsForTier(
            preloadPlan.webPages,
            login: githubUser?.login ?? '',
          ),
        );
      }
    }());
    // 1) 线路测速：均衡延后 8 秒、极速 5 秒（首屏先行）；
    //    省流/关闭不测，用上次持久化延迟排序。
    final tier = settings.preloadTier;
    if (tier >= preloadTierBalanced) {
      await Future<void>.delayed(
        Duration(seconds: tier >= preloadTierTurbo ? 5 : 8),
      );
      if (await _waitForIdle() && preloadPlan.startupProbe) {
        if (settings.accelEnabled) {
          await probeAcceleratorNow();
        } else if (settings.mirrorEnabled &&
            (settings.mirrorAutoSwitch || settings.searchMirrorAuto)) {
          // 镜像总开关关：启动不测镜像（真直连不向镜像域名
          // 发测速请求），自动切换开关开着也不例外。
          final enabled = resolveMirrors(
            settings.mirrorOrder,
            settings.mirrorDisabled,
            forDownload: true,
            includeUnpromotedWatch: true,
          );
          currentRouteBucket = await PlatformBridge.instance.networkBucket();
          final result = await probeMirrorLatency(enabled);
          if (result.isNotEmpty) {
            _persistRouteLatency();
          }
        }
      }
    }
    // 2) 自身更新检查：延后到测速之后（旧 3 秒扎堆），
    //    节流见 checkSelfUpdateBackground，只亮红点。
    await Future<void>.delayed(const Duration(seconds: 4));
    if (await _waitForIdle()) await checkSelfUpdateBackground();
    // 3) 翻译测速：仅均衡/极速、自动翻译开着才测，延后
    //    空闲；省流/关闭用上次结果，实际翻译走现有通道
    //    不受影响。测速顺带预热必应会话/微软令牌。
    if (settings.autoTranslate && preloadPlan.translateProbeAtStartup) {
      await Future<void>.delayed(const Duration(seconds: 4));
      if (await _waitForIdle() && preloadPlan.translateProbeAtStartup) {
        final result = await Translator.instance.probeEngineSpeeds();
        if (result.isNotEmpty) {
          _writeJson('translate_latency.json', result);
          _writeJson(
            'translate_node_health.json',
            Translator.instance.exportNodeHealth(),
          );
          notifyListeners(); // 设置页引擎测速毫秒刷新
        }
      }
    }
    // 4) 网页预热：均衡只登录+设备码 2 页整页，极速全量
    //    常用位置；省流/关闭不预热。原生 6 小时节流与
    //    github.com 白名单不变，凭据页只暖外壳不预渲染本体
    //    （原生预热不带用户输入，登录仍官方直连）。
    final webPages = preloadPlan.webPages;
    if (webPages > 0 && settings.useBuiltInBrowser) {
      await Future<void>.delayed(const Duration(seconds: 4));
      final plan = preloadPlan;
      if (await _waitForIdle() &&
          plan.webPages > 0 &&
          settings.useBuiltInBrowser) {
        await PlatformBridge.instance.preloadGithubWeb(
          githubPreloadUrlsForTier(
            plan.webPages,
            login: githubUser?.login ?? '',
          ),
        );
      }
    }
  }

  /// 保存账号索引前统一按 login 大小写不敏感去重（内存与
  /// 落盘同口径）：同账号重复登录/并发回写不产生两条索引。
  void _saveGithubAccounts() {
    githubAccounts = dedupeGithubAccounts(githubAccounts);
    _writeJson('github_accounts.json', {
      'active': activeGithubLogin,
      'accounts': [for (final u in githubAccounts) u.toJson()],
    });
  }

  /// 账号资料 upsert+置顶并设为当前（索引落盘+资料缓存）。
  void _activateAccount(GithubUser user) {
    githubAccounts = upsertGithubAccount(githubAccounts, user);
    activeGithubLogin = user.login;
    githubUser = user;
    _saveGithubAccounts();
    _saveProfileCache(user);
  }

  /// 恢复当前账号登录态：按当前指针读该账号分键 Token；
  /// 旧单账号版的 github_token 自动迁移到分键（迁移成功
  /// 才删旧键）。Token 真失效只移除该账号并切下一个
  /// 已保存账号；断网保留登录待重试，绝不误清。
  Future<({SecureReadStatus status, String? value})> _secureReadRetryStatus(
    String key,
  ) async {
    var last = (status: SecureReadStatus.missing, value: null as String?);
    for (var i = 0; i < 3; i++) {
      last = await PlatformBridge.instance.secureReadStatus(key);
      if (last.status == SecureReadStatus.ok &&
          (last.value?.isNotEmpty ?? false)) {
        return last;
      }
      if (i < 2) await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return last;
  }

  /// 凭据过期前/401 后自动刷新（refresh_token 轮换后
  /// 立即落盘新束）；刷新失败保留原凭据不删不切号，
  /// 调用方按原 access 继续，401 再明示重新登录。
  Future<GithubCredential> _freshCredential(
    String login,
    GithubCredential credential, {
    bool force = false,
  }) async {
    if (!shouldRefreshCredential(
      credential,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      force: force,
    )) {
      return credential;
    }
    try {
      final next = await GithubAuth.instance.refreshCredential(credential);
      if (login.isNotEmpty) {
        await _serializedAuthStore(
          () => PlatformBridge.instance.secureStore(
            githubTokenStorageKey(login),
            next.encode(),
          ),
        );
      }
      return next;
    } catch (_) {
      return credential;
    }
  }

  Future<void> restoreGithubLogin() async {
    final generation = _authGeneration;
    if (_restoringGeneration == generation) return;
    _restoringGeneration = generation;
    try {
      var login = activeGithubLogin;
      String? token;
      var legacy = false;
      var credentialCorrupt = false;
      if (login.isNotEmpty) {
        final read = await _secureReadRetryStatus(githubTokenStorageKey(login));
        token = read.value;
        credentialCorrupt = read.status == SecureReadStatus.corrupt;
      }
      if ((token == null || token.isEmpty) && !credentialCorrupt) {
        final read = await _secureReadRetryStatus('github_token');
        token = read.value;
        credentialCorrupt = read.status == SecureReadStatus.corrupt;
        legacy = token != null && token.isNotEmpty;
      }
      if (generation != _authGeneration) return;
      if (token == null || token.isEmpty) {
        if (credentialCorrupt) {
          // 凭据在但解不开：不切号、不动当前指针，明示
          // 重新登录；索引与密文都保留。
          authError = tr(
            '已保存账号的登录凭据损坏或无法解密（系统密钥失效），已保留账号不自动切换，请重新登录该账号',
            'Saved credential is corrupt or cannot be decrypted (system key invalid); account kept without switching, please sign in again',
          );
          notifyListeners();
          return;
        }
        // 当前账号无 Token：索引里还有其它账号时切过去恢复。
        final others = githubAccounts
            .where((u) => u.login.toLowerCase() != login.toLowerCase())
            .toList();
        if (others.isNotEmpty && login.isNotEmpty) {
          activeGithubLogin = others.first.login;
          _saveGithubAccounts();
          _restoringGeneration = -1;
          await restoreGithubLogin();
          return;
        }
        if (githubAccounts.isNotEmpty) {
          // 账号索引还在但凭据读不到（清数据/卸载重装/
          // Keystore 失效）：明示原因保留索引，不静默掉登录。
          authError = tr(
            '已保存账号的登录凭据读不到（可能清过数据或卸载重装），请重新登录；覆盖安装不会掉登录',
            'Saved account credential could not be read (data may have been cleared or the app reinstalled). Please sign in again; updating in place keeps you signed in',
          );
          notifyListeners();
        }
        return;
      }
      var credential = GithubCredential.decode(token)!;
      credential = await _freshCredential(login, credential);
      if (generation != _authGeneration) return;
      token = credential.accessToken;
      _githubCredential = credential;
      final cached = _cachedProfile;
      if (cached != null &&
          (login.isEmpty ||
              cached.login.toLowerCase() == login.toLowerCase())) {
        _githubToken = token;
        githubUser = cached;
        notifyListeners();
      }
      try {
        GithubUser user;
        try {
          user = await GithubAuth.instance.fetchUser(token);
        } on GithubAuthException catch (e) {
          if (e.statusCode != 401 || !credential.hasRefresh) rethrow;
          credential = await _freshCredential(login, credential, force: true);
          token = credential.accessToken;
          _githubCredential = credential;
          user = await GithubAuth.instance.fetchUser(token);
        }
        if (generation != _authGeneration) return;
        _githubToken = token;
        _activateAccount(user);
        if (legacy) {
          // 旧单键迁移到分键，成功才删旧键防丢登录。
          final migrated = await _serializedAuthStore(() async {
            if (generation != _authGeneration) return false;
            final ok = await PlatformBridge.instance.secureStore(
              githubTokenStorageKey(user.login),
              credential.encode(),
            );
            if (ok) {
              await PlatformBridge.instance.secureDelete('github_token');
            }
            return ok;
          });
          if (!migrated && generation == _authGeneration) {
            authError = tr(
              '登录凭据迁移未完成，已保留原登录，下次启动重试',
              'Credential migration incomplete; original sign-in kept, will retry next launch',
            );
          }
        }
        if (authError == null || !legacy) authError = null;
        notifyListeners();
        await syncStarred();
      } on GithubAuthException catch (e) {
        if (generation != _authGeneration) return;
        if (e.statusCode == 401) {
          // 覆盖更新后首次联网 401 可能是线路误报：保留账号/Token/星标，
          // 只留痕提示，下次启动/回前台重试，绝不删登录数据。
          _recordAuthExpired(login.isNotEmpty ? login : (cached?.login ?? ''));
          _githubToken = token;
          if (githubUser == null && cached != null) githubUser = cached;
          authError = authExpiredNotice;
          notifyListeners();
        } else {
          _githubToken = token;
          if (githubUser == null && cached != null) githubUser = cached;
          authError = tr(
            '登录状态恢复失败（${e.message}），已保留登录，联网后自动重试',
            'Login status restoration failed (${e.message}), login has been retained, and will be automatically retried after connecting to the Internet.',
          );
          notifyListeners();
        }
      } catch (_) {
        if (generation != _authGeneration) return;
        _githubToken = token;
        if (githubUser == null && cached != null) githubUser = cached;
        authError = tr(
          '登录状态恢复失败，已保留登录，联网后自动重试',
          'Login status restoration failed. Login has been retained. Automatically retry after connecting to the Internet.',
        );
        notifyListeners();
      }
    } finally {
      if (_restoringGeneration == generation) _restoringGeneration = -1;
    }
  }

  /// 登录/添加账号成功：回读用户确定 login 后 Token 按
  /// 该账号分键落安全存储，账号入索引并设为当前；
  /// 旧账号不退出、Token 不动。取资料网络失败时不丢
  /// 已授权结果由调用方重试（Token 未落盘前不假登录）。
  /// 返回同号检测结果：alreadyExisted=true 表示该账号
  /// 本就已保存、本次未新增（只更新凭据并切换到它）；
  /// login 为空表示完成途中被退出/换号取代、未落定，
  /// 调用方不得报登录成功、也不得据此撤销退出。
  /// 作废在途的登录落定（令牌校验超时/关半屏时调用）：
  /// 递增代次后，迟到的 completeGithubLogin 不再入索引、
  /// 已落盘的分键按孤儿凭据清理并返回空 login；若迟到
  /// 结果已经入索引（作废前一刻落定），由调用方按
  /// Device Flow 口径撤销新增账号（见 profile）。
  void invalidatePendingGithubLogin() {
    _authGeneration++;
  }

  Future<({bool alreadyExisted, String login})> completeGithubLogin(
    String token, {
    GithubCredential? credential,
    // PAT 导入传 true：校验 /user 与随后的星标同步只走
    // 直连（系统解析+DoH），不经加速线路。
    bool directOnly = false,
  }) async {
    if (token.isEmpty) {
      throw GithubAuthException(
        tr('登录失败：未拿到有效令牌', 'Login failed: No valid token was obtained'),
      );
    }
    final generation = ++_authGeneration;
    final user = await GithubAuth.instance.fetchUser(
      token,
      directOnly: directOnly,
    );
    final stored = await _serializedAuthStore<bool?>(() async {
      if (generation != _authGeneration) return null;
      final ok = await PlatformBridge.instance.secureStore(
        githubTokenStorageKey(user.login),
        (credential ?? GithubCredential(accessToken: token)).encode(),
      );
      if (ok) {
        // 分键已落盘，旧单键清掉防恢复时串号。
        await PlatformBridge.instance.secureDelete('github_token');
      }
      return ok;
    });
    if (stored == null) return (alreadyExisted: false, login: '');
    if (!stored) {
      throw GithubAuthException(
        tr(
          '安全存储写入失败，未能保存登录状态，请重试',
          'Failed to write to secure storage, failed to save login status, please try again',
        ),
      );
    }
    if (generation != _authGeneration) {
      // 已落盘却被退出/换号取代：刚写入的分键是孤儿凭据
      // （账号未入索引，退出全部的删除名单也覆盖不到它），
      // 在串行链内删掉，不留可被后续恢复误认的 Token。
      // 删除前回读比对：同账号新登录已写入不同 Token 时
      // 绝不误删新凭据；账号已入索引（新登录已落定）同样
      // 不动。回读与删除同在串行链内，与其它落盘/删除
      // 按发起顺序执行，不交叉。
      await _serializedAuthStore(() async {
        if (githubAccountAlreadyExists(githubAccounts, user.login)) return;
        final key = githubTokenStorageKey(user.login);
        final current = await PlatformBridge.instance.secureRead(key);
        if (GithubCredential.decode(current)?.accessToken == token) {
          await PlatformBridge.instance.secureDelete(key);
        }
      });
      return (alreadyExisted: false, login: '');
    }
    // 同号检测以入索引前一刻的已保存名单为准（大小写
    // 不敏感）：已存在只更新凭据/资料并切换，不算新增。
    final alreadyExisted = githubAccountAlreadyExists(
      githubAccounts,
      user.login,
    );
    _githubToken = token;
    _githubCredential = credential ?? GithubCredential(accessToken: token);
    _activateAccount(user);
    authError = null;
    if (expiredGithubLogin.toLowerCase() == user.login.toLowerCase()) {
      clearAuthExpiredNotice();
    }
    notifyListeners();
    await syncStarred(directOnly: directOnly);
    return (alreadyExisted: alreadyExisted, login: user.login);
  }

  /// 切换到已保存账号：读该账号分键 Token，资料先用索引
  /// 缓存即时切换，联网回读+星标同步随后；断网保留切换
  /// 并明示。返回 null 成功，否则错误说明（不切换）。
  Future<String?> switchGithubAccount(String login) async {
    if (login.toLowerCase() == activeGithubLogin.toLowerCase() && isLoggedIn) {
      return null;
    }
    GithubUser? target;
    for (final u in githubAccounts) {
      if (u.login.toLowerCase() == login.toLowerCase()) target = u;
    }
    if (target == null) {
      return tr('账号不存在', 'Account not found');
    }
    // 先读凭据确认存在，再递增代次/取消轮询：凭据不存在
    // 时不切换、也不误杀在途的恢复/同步/登录轮询（旧逻辑
    // 先递增代次再读，切换失败也把当前账号在途操作作废）。
    // 读凭据走串行链，与在途的落盘/删除按序执行不交叉；
    // 读期间代次已变（退出/移除/新登录）则本次切换作废。
    final generationAtStart = _authGeneration;
    final targetLogin = target.login;
    final read = await _serializedAuthStore(
      () => PlatformBridge.instance.secureReadStatus(
        githubTokenStorageKey(targetLogin),
      ),
    );
    if (generationAtStart != _authGeneration) return null;
    final token = read.value;
    if (token == null || token.isEmpty) {
      return read.status == SecureReadStatus.corrupt
          ? tr(
              '@${target.login} 的登录凭据损坏或无法解密，已保留账号不切换，请重新登录该账号',
              'Credential for @${target.login} is corrupt or cannot be decrypted; account kept, sign in again',
            )
          : tr(
              '@${target.login} 的登录凭据不存在，请重新添加该账号',
              'No saved credential for @${target.login}; add the account again',
            );
    }
    final generation = ++_authGeneration;
    GithubAuth.instance.cancelPolling();
    var credential = GithubCredential.decode(token)!;
    credential = await _freshCredential(targetLogin, credential);
    if (generation != _authGeneration) return null;
    final accessToken = credential.accessToken;
    _githubToken = accessToken;
    _githubCredential = credential;
    _activateAccount(target);
    authError = null;
    notifyListeners();
    try {
      GithubUser user;
      try {
        user = await GithubAuth.instance.fetchUser(accessToken);
      } on GithubAuthException catch (e) {
        if (e.statusCode != 401 || !credential.hasRefresh) rethrow;
        credential = await _freshCredential(
          targetLogin,
          credential,
          force: true,
        );
        _githubToken = credential.accessToken;
        _githubCredential = credential;
        user = await GithubAuth.instance.fetchUser(credential.accessToken);
      }
      if (generation != _authGeneration ||
          _githubToken != credential.accessToken) {
        return null;
      }
      _activateAccount(user);
      notifyListeners();
      await syncStarred();
    } on GithubAuthException catch (e) {
      if (generation != _authGeneration) return null;
      if (e.statusCode == 401) {
        _recordAuthExpired(target.login);
        authError = authExpiredNotice;
        notifyListeners();
        return tr(
          '@${target.login} 登录校验未通过，已保留账号与凭据',
          '@${target.login} sign-in check failed; account and credential kept',
        );
      }
      authError = tr(
        '已切换到 @${target.login}，资料/星标同步失败（${e.message}），下拉可重试',
        'Switched to @${target.login}; profile/star sync failed (${e.message}), pull to retry',
      );
      notifyListeners();
    } catch (e) {
      if (generation != _authGeneration) return null;
      authError = tr(
        '已切换到 @${target.login}，同步失败，下拉可重试',
        'Switched to @${target.login}; sync failed, pull to retry',
      );
      notifyListeners();
    }
    return null;
  }

  /// 移除一个已保存账号（删其分键 Token+索引条目）；
  /// 移除当前账号时自动切下一个，没有则回到未登录。
  /// 返回安全存储删除是否成功。
  Future<bool> removeGithubAccount(String login) async {
    final isCurrent =
        login.toLowerCase() == activeGithubLogin.toLowerCase() ||
        login.toLowerCase() == (githubUser?.login.toLowerCase() ?? '');
    // 移除任何账号都递增代次（非当前也一样）：在途的切换
    // 读凭据/恢复/登录落定据此作废，防被移除账号在竞态
    // 里复活回索引或被切成当前账号。
    _authGeneration++;
    githubAccounts = githubAccounts
        .where((u) => u.login.toLowerCase() != login.toLowerCase())
        .toList();
    if (!isCurrent) {
      _starredKeysByAccount.remove(login.toLowerCase());
      _saveStarredKeys();
      _saveGithubAccounts();
      notifyListeners();
      return _serializedAuthStore(
        () =>
            PlatformBridge.instance.secureDelete(githubTokenStorageKey(login)),
      );
    }
    GithubAuth.instance.cancelPolling();
    _githubToken = null;
    _githubCredential = null;
    githubUser = null;
    activeGithubLogin = githubAccounts.isEmpty
        ? ''
        : githubAccounts.first.login;
    _saveGithubAccounts();
    // 只删被移除账号的星标集，其它账号保留。
    _starredKeysByAccount.remove(login.toLowerCase());
    _saveStarredKeys();
    if (githubAccounts.isEmpty) {
      _clearProfileCache();
    }
    notifyListeners();
    final deleted = await _serializedAuthStore(() async {
      final ok = await PlatformBridge.instance.secureDelete(
        githubTokenStorageKey(login),
      );
      await PlatformBridge.instance.secureDelete('github_token');
      return ok;
    });
    if (githubAccounts.isNotEmpty) {
      await switchGithubAccount(activeGithubLogin);
    }
    return deleted;
  }

  /// 刷新账号资料（头像/名称/简介/粉丝关注等真数据）：
  /// 在内置浏览器改完资料回来下拉刷新即同步；失败如实记 authError。
  Future<void> refreshGithubProfile() async {
    var token = _githubToken;
    if (token == null || token.isEmpty) return;
    final generation = _authGeneration;
    try {
      final credential = _githubCredential;
      if (credential != null && credential.expiringSoon) {
        final fresh = await _freshCredential(
          githubUser?.login ?? activeGithubLogin,
          credential,
        );
        if (generation != _authGeneration) return;
        _githubCredential = fresh;
        token = fresh.accessToken;
        _githubToken = token;
      }
      GithubUser user;
      try {
        user = await GithubAuth.instance.fetchUser(token);
      } on GithubAuthException catch (e) {
        final cred = _githubCredential;
        if (e.statusCode != 401 || cred == null || !cred.hasRefresh) {
          rethrow;
        }
        final fresh = await _freshCredential(
          githubUser?.login ?? activeGithubLogin,
          cred,
          force: true,
        );
        if (generation != _authGeneration) return;
        _githubCredential = fresh;
        token = fresh.accessToken;
        _githubToken = token;
        user = await GithubAuth.instance.fetchUser(token);
      }
      if (generation != _authGeneration || _githubToken != token) return;
      _activateAccount(user);
      authError = null;
      notifyListeners();
    } catch (e) {
      if (generation != _authGeneration) return;
      if (e is GithubAuthException && e.statusCode == 401) {
        _recordAuthExpired(githubUser?.login ?? activeGithubLogin);
        authError = authExpiredNotice;
      } else {
        authError = '$e';
      }
      notifyListeners();
    }
  }

  String? _favoriteKey(String fullName) {
    for (final key in favorites.keys) {
      if (key.toLowerCase() == fullName.toLowerCase()) return key;
    }
    return null;
  }

  void _saveStarredKeys() => _writeJson('starred_keys.json', {
    for (final e in _starredKeysByAccount.entries)
      if (e.key.isNotEmpty) e.key: {for (final key in e.value) key: true},
  });

  /// 星标同步：星标为准补齐但不覆盖本地更全字段；此前同步过、
  /// 现已取消星标的从收藏移除；本地独有收藏保留；大小写去重。
  Future<void> syncStarred({bool directOnly = false}) async {
    final token = _githubToken;
    if (token == null || token.isEmpty) return;
    final generation = _authGeneration;
    final mutationSeq = _favoriteMutationSeq;
    final owner = _starredOwner;
    try {
      final starred = await GithubAuth.instance.fetchStarred(
        token,
        directOnly: directOnly,
      );
      if (generation != _authGeneration || _githubToken != token) return;
      if (mutationSeq != _favoriteMutationSeq) {
        // 拉取期间本地收藏被切换：旧快照作废重拉，
        // 不复活刚取消的、不删刚收藏的。
        await syncStarred(directOnly: directOnly);
        return;
      }
      final newKeys = <String>{};
      for (final repo in starred) {
        final lower = repo.fullName.toLowerCase();
        newKeys.add(lower);
        // 来源标记记当前账号，切账号不串显。
        if (owner.isNotEmpty) _addFavoriteSource(repo.fullName, owner);
        final existingKey = _favoriteKey(repo.fullName);
        if (existingKey == null) {
          favorites[repo.fullName] = repo;
        } else {
          final local = favorites[existingKey]!;
          // 合并：星标侧刷新 stars/forks，本地 latestTag/下载量/
          // 安装包标记等更全字段不被贫字段覆盖。
          favorites.remove(existingKey);
          favorites[repo.fullName] = local.copyWith(
            description: repo.description.isNotEmpty
                ? repo.description
                : local.description,
            ownerAvatar: repo.ownerAvatar.isNotEmpty
                ? repo.ownerAvatar
                : local.ownerAvatar,
            stars: repo.stars,
            forks: repo.forks,
            latestTag: local.latestTag,
            latestDate: local.latestDate,
            downloadCount: local.downloadCount,
            hasAndroidInstaller: local.hasAndroidInstaller,
            installerUnknown:
                local.installerUnknown && !local.hasAndroidInstaller,
          );
        }
      }
      // 已取消星标（此前同步过、这次不在星标里）→ 只移除
      // 当前账号来源；本地/其它账号来源保留，来源空才删条目。
      for (final oldKey in _starredKeys.difference(newKeys)) {
        if (owner.isNotEmpty) {
          _removeFavoriteSource(oldKey, owner);
        } else {
          final key = _favoriteKey(oldKey);
          if (key != null) favorites.remove(key);
        }
      }
      _starredKeys
        ..clear()
        ..addAll(newKeys);
      authError = null;
      _saveStarredKeys();
      _saveFavorites();
      notifyListeners();
    } catch (e) {
      if (generation != _authGeneration) return;
      if (e is GithubAuthException && e.statusCode == 401) {
        _recordAuthExpired(githubUser?.login ?? activeGithubLogin);
        authError = authExpiredNotice;
        notifyListeners();
        return;
      }
      authError = '$e';
      notifyListeners();
    }
  }

  /// 退出当前账号：只删当前账号分键 Token 与索引条目，
  /// 有其它已保存账号自动切换过去，没有才未登录；
  /// 本地收藏保留。返回安全存储删除是否成功。
  Future<bool> logoutGithub() async {
    final login = githubUser?.login ?? activeGithubLogin;
    if (login.isEmpty) {
      _authGeneration++;
      GithubAuth.instance.cancelPolling();
      _githubToken = null;
      _githubCredential = null;
      githubUser = null;
      activeGithubLogin = '';
      _saveGithubAccounts();
      _clearProfileCache();
      _starredKeysByAccount.clear();
      _saveStarredKeys();
      notifyListeners();
      return _serializedAuthStore(
        () => PlatformBridge.instance.secureDelete('github_token'),
      );
    }
    final deleted = await removeGithubAccount(login);
    if (!deleted) {
      authError = tr(
        '已退出当前账号，但安全存储中的令牌删除失败，请重新添加后退出一次',
        'Signed out of the current account, but deleting its token failed; add it again and sign out once more.',
      );
      notifyListeners();
    }
    return deleted;
  }

  /// 退出全部账号：清全部账号分键 Token（含旧单键）、
  /// 账号索引、当前指针与星标同步集，回到未登录；
  /// 本地收藏保留（星标集清空后收藏只作本地收藏，
  /// 不被后续同步误删）。返回安全存储删除是否全部成功；
  /// 删除串行链执行，迟到的登录落盘因代次已变作废，
  /// 不会把已退出的 Token 写回。
  Future<bool> logoutAllGithub() async {
    final logins = [for (final u in githubAccounts) u.login];
    _authGeneration++;
    GithubAuth.instance.cancelPolling();
    _githubToken = null;
    _githubCredential = null;
    githubUser = null;
    githubAccounts = [];
    activeGithubLogin = '';
    _saveGithubAccounts();
    _clearProfileCache();
    _starredKeysByAccount.clear();
    _saveStarredKeys();
    authError = null;
    notifyListeners();
    final deleted = await _serializedAuthStore(() async {
      var ok = true;
      for (final login in logins) {
        final one = await PlatformBridge.instance.secureDelete(
          githubTokenStorageKey(login),
        );
        ok = one && ok;
      }
      final legacy = await PlatformBridge.instance.secureDelete('github_token');
      return legacy && ok;
    });
    if (!deleted) {
      authError = tr(
        '已退出全部账号，但安全存储中的部分令牌删除失败，请重新添加对应账号后再退出一次',
        'Signed out of all accounts, but deleting some tokens failed; add those accounts again and sign out once more.',
      );
      notifyListeners();
    }
    return deleted;
  }

  void _saveFavorites() {
    _writeJson(
      'favorites.json',
      favorites.map((k, v) => MapEntry(k, v.toJson())),
    );
    _saveFavoriteSources();
  }

  void _saveFavoriteSources() => _writeJson('favorite_sources.json', {
    for (final e in favoriteSources.entries)
      if (e.value.isNotEmpty) e.key: e.value.toList()..sort(),
  });

  /// 同步原子写小文件（回退快照/失效留痕：调用返回前
  /// 必须真落盘，杀进程/重启后仍在）。失败记
  /// persistError 可见，不静默。
  bool _writeJsonSync(String name, Object? data) {
    if (_readFailedFiles.contains(name)) {
      _reportPersistError(
        tr(
          '$name 读取失败未恢复，为防覆盖原数据已暂停保存，重启后重试',
          '$name could not be read; saving is paused to avoid overwriting '
              'the original data. Restart to retry.',
        ),
      );
      return false;
    }
    final tmp = _file('$name.${DateTime.now().microsecondsSinceEpoch}.tmp');
    try {
      tmp.parent.createSync(recursive: true);
      tmp.writeAsStringSync(jsonEncode(data), flush: true);
      tmp.renameSync(_file(name).path);
      return true;
    } catch (e) {
      _reportPersistError(tr('$name 保存失败：$e', '$name Save failed: $e'));
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      return false;
    }
  }

  /// 本次启动读失败（IO 错误）的文件：原文件可能完好只是
  /// 暂时读不到（如存储未就绪/权限抖动），绝不许后续保存
  /// 用空数据/旧备份覆盖它（_writeJson/_writeJsonSync 据此
  /// 拒绝写入并明示）；之后同名文件重读成功即解除。
  final Set<String> _readFailedFiles = {};

  Future<Map<String, dynamic>> _readJson(String name) async {
    final file = _file(name);
    try {
      if (!await file.exists()) {
        _readFailedFiles.remove(name);
        return {};
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        _readFailedFiles.remove(name);
        return stringKeyMap(decoded);
      }
      throw const FormatException('not a json object');
    } on FileSystemException catch (e) {
      // IO 错误≠数据损坏：主文件可能完好，不许拿 .bak 覆盖
      // 主文件、不许当损坏空启动后被迁移保存顶掉。能读到
      // .bak 就先用备份数据运行（只读内存、不回写主文件），
      // 本文件保存暂停到重读成功/重启，原数据原样保留。
      _readFailedFiles.add(name);
      _reportPersistError(
        tr(
          '$name 读取失败（$e），原数据已保留未覆盖，保存暂停，重启后重试',
          '$name could not be read ($e); original data kept untouched, '
              'saving paused. Restart to retry.',
        ),
      );
      try {
        final bak = _file('$name.bak');
        if (await bak.exists()) {
          final decoded = jsonDecode(await bak.readAsString());
          if (decoded is Map && decoded.isNotEmpty) {
            return stringKeyMap(decoded);
          }
        }
      } catch (_) {}
      return {};
    } catch (_) {
      // 能读到内容但 JSON 损坏：已按损坏流程处置（恢复/
      // 留原件），不再属 IO 读失败，解除保存暂停。
      _readFailedFiles.remove(name);
      // 损坏 JSON 先从 .bak 恢复上一份完好数据（更新后
      // 数据不掉纪律），恢复成功回写主文件；无可用
      // .bak 才备份损坏原件并空启动，绝不静默清数据。
      try {
        final bak = _file('$name.bak');
        if (await bak.exists()) {
          final decoded = jsonDecode(await bak.readAsString());
          if (decoded is Map && decoded.isNotEmpty) {
            final restored = stringKeyMap(decoded);
            await bak.copy(file.path);
            _reportPersistError(
              tr(
                '$name 数据损坏，已从备份恢复',
                '$name data was damaged and has been restored from backup',
              ),
            );
            return restored;
          }
        }
        if (await file.exists()) {
          final corrupt = _file('$name.corrupt');
          if (!await corrupt.exists()) await file.copy(corrupt.path);
        }
      } catch (_) {}
      _reportPersistError(
        tr(
          '$name 数据损坏，已保留原件并以空数据启动',
          '$name data is damaged; original kept, started with empty data',
        ),
      );
      return {};
    }
  }

  final Map<String, Future<void>> _writeChains = {};
  int _writeSeq = 0;

  /// 串行队列 + 唯一 tmp 原子写：并发保存不撞同一 tmp、不丢更新。
  /// 调用时即编码快照，避免排队期间数据被改。失败记 persistError。
  static const _largeJsonFiles = {
    'settings.json',
    'main_page_cache.json',
    'favorites.json',
    'matches.json',
  };

  Future<void> _writeJson(String name, Object? data) {
    // 大文件编码放后台 isolate，不占主线程帧；小文件同步
    // 编码省 isolate 启动开销。链内编码保写入顺序。
    // 编码必须与落盘同入 try：此前编码在 try 外抛错会让
    // 本任务 future 带错存入链尾，后续同名写入全部被
    // then 跳过、该文件此后永远存不进去且无人知晓。
    // catchError 兜底续链：前一任务即使带错也不毒化本任务
    // （错误已在出错处记 persistError 明示，不重复报）。
    final previous = _writeChains[name] ?? Future<void>.value();
    final task = previous.catchError((_) {}).then((_) async {
      File? tmp;
      try {
        if (_readFailedFiles.contains(name)) {
          throw StateError(
            tr(
              '读取失败未恢复，为防覆盖原数据已暂停保存，重启后重试',
              'could not be read earlier; saving paused to avoid '
                  'overwriting the original data. Restart to retry.',
            ),
          );
        }
        String encoded;
        if (_largeJsonFiles.contains(name)) {
          try {
            encoded = await compute(encodeJsonForWrite, data);
          } catch (_) {
            encoded = jsonEncode(data);
          }
        } else {
          encoded = jsonEncode(data);
        }
        tmp = _file(
          '$name.${DateTime.now().microsecondsSinceEpoch}.${_writeSeq++}.tmp',
        );
        await tmp.parent.create(recursive: true);
        await tmp.writeAsString(encoded, flush: true);
        // 关键用户数据写前留上一份 .bak：主文件损坏/
        // 迁移写坏时可恢复，账号/收藏/关联不掉。
        const critical = {
          'settings.json',
          'github_accounts.json',
          'favorites.json',
          'matches.json',
          'install_records.json',
          'pending_installs.json',
          'starred_keys.json',
          'favorite_sources.json',
        };
        final target = _file(name);
        if (critical.contains(name) && await target.exists()) {
          try {
            await target.copy(_file('$name.bak').path);
          } catch (_) {}
        }
        await tmp.rename(target.path);
        if (persistError != null && persistError!.startsWith('$name ')) {
          persistError = null;
        }
      } catch (e) {
        _reportPersistError(tr('$name 保存失败：$e', '$name Save failed: $e'));
        try {
          if (tmp != null && await tmp.exists()) await tmp.delete();
        } catch (_) {}
      }
    });
    _writeChains[name] = task;
    return task;
  }

  /// 目标架构变更后旧挑包缓存失效，避免一键更新仍下旧架构包。
  void invalidateUpdateCache() {
    updateCache.clear();
    notifyListeners();
    _saveUpdateCache();
  }

  /// 翻译配置同步：目标语种 auto 时按母语（系统语种）解析
  /// （不翻译母语，切界面语种不改变），引擎链随之特调。
  /// AI 翻译密钥只存安全存储，不进 settings/备份。
  String aiTranslateKey = '';

  Future<void> loadAiTranslateKey() async {
    aiTranslateKey =
        await PlatformBridge.instance.secureRead('ai_translate_key') ?? '';
    _applyTranslateConfig();
  }

  /// 密钥只存本机安全存储（Windows DPAPI / Android Keystore），
  /// 不进 settings/备份。返回是否真落盘：失败不更新内存值，
  /// 防界面报已保存、重启后密钥却没了。
  Future<bool> saveAiTranslateKey(String key) async {
    final ok = key.isEmpty
        ? await PlatformBridge.instance.secureDelete('ai_translate_key')
        : await PlatformBridge.instance.secureStore('ai_translate_key', key);
    if (!ok && key.isNotEmpty) return false;
    aiTranslateKey = key;
    _applyTranslateConfig();
    return true;
  }

  /// AI 翻译测试连接：用表单当前值（可未保存）真发一条
  /// OpenAI 兼容 chat/completions，返回译文样例；失败抛
  /// TranslateException 明示原因，不改已保存配置。
  Future<String> testAiTranslate({
    required String baseUrl,
    required String model,
    required String key,
  }) => Translator.instance.testAiConnection(
    baseUrl: baseUrl,
    model: model,
    key: key,
  );

  void _applyTranslateConfig() {
    final locale = L10n.systemLocale;
    Translator.instance.configure(
      settings.translateEngineOrder,
      settings.translateEngineDisabled,
      aiEnabled: settings.aiTranslateEnabled,
      aiBaseUrl: settings.aiBaseUrl,
      aiModel: settings.aiModel,
      aiKey: aiTranslateKey,
      target: resolveTranslateTarget(
        settings.translateTarget,
        L10n.effective,
        locale.languageCode,
        locale.countryCode ?? '',
      ),
    );
  }

  /// 镜像优先级同步到 Api，并把首个已开启下载镜像写回旧单选字段
  /// （mirrorId/Name/Template），兼容旧逻辑与备份口径。
  void _applyMirrorConfig() {
    // 自定义镜像运行态同步：备份恢复/配置导入后立即
    // 生效，不等重启（旧 importBackup 只改 settings
    // 对象，resolveMirrors 读的运行态仍是旧自定义表）。
    syncCustomMirrors(settings.customMirrors);
    Api.instance.configureMirrors(
      settings.mirrorOrder,
      settings.mirrorDisabled,
      mirrorEnabled: settings.mirrorEnabled,
    );
    final first = resolveMirrors(
      settings.mirrorOrder,
      settings.mirrorDisabled,
      forDownload: true,
    ).firstOrNull;
    if (first != null &&
        (settings.mirrorTemplate.isEmpty ||
            builtinMirrors.any(
              (m) => m.urlTemplate == settings.mirrorTemplate,
            ))) {
      settings.mirrorId = first.id;
      settings.mirrorName = first.name;
      settings.mirrorTemplate = first.urlTemplate;
    }
  }

  /// GitHub 加速配置同步到选线层（关时选线恒直连、不测速）。
  void _applyAccelConfig() {
    Accelerator.instance.configure(
      AccelConfig(
        enabled: settings.accelEnabled,
        mirrorEnabled: settings.mirrorEnabled,
        mode: settings.accelMode,
        customTemplate: settings.accelCustomTemplate,
        manualRouteId: settings.accelManualRouteId,
        mirrorOrder: settings.mirrorOrder,
        mirrorDisabled: settings.mirrorDisabled,
        routeOrder: settings.accelRouteOrder,
        routeDisabled: settings.accelRouteDisabled,
        serviceAddresses: settings.accelServiceAddresses,
        serviceKeys: _accelServiceKeys,
      ),
    );
  }

  /// 需注册加速服务密钥（安全存储，与 GitHub 令牌 分开）。
  final Map<String, String> _accelServiceKeys = {};

  Future<void> loadAccelServiceKeys() async {
    for (final svc in accelServices) {
      final key = await PlatformBridge.instance.secureRead(
        'accel_key_${svc.id}',
      );
      if (key != null && key.isNotEmpty) _accelServiceKeys[svc.id] = key;
    }
    _applyAccelConfig();
  }

  bool hasAccelServiceKey(String serviceId) =>
      (_accelServiceKeys[serviceId] ?? '').isNotEmpty;

  /// 保存/清除某加速服务密钥：只进安全存储，不进设置 JSON、
  /// 不进备份导出。
  Future<void> setAccelServiceKey(String serviceId, String key) async {
    if (key.trim().isEmpty) {
      _accelServiceKeys.remove(serviceId);
      await PlatformBridge.instance.secureDelete('accel_key_$serviceId');
    } else {
      _accelServiceKeys[serviceId] = key.trim();
      await PlatformBridge.instance.secureStore(
        'accel_key_$serviceId',
        key.trim(),
      );
    }
    _applyAccelConfig();
    notifyListeners();
  }

  bool accelProbing = false;
  int accelProbedAt = 0;

  /// 高校定向负缓存（beta34）：未命中 6 小时内不再探，
  /// 命中才走、非通用池。
  final UniversityNegativeCache _universityNegativeCache =
      UniversityNegativeCache();

  /// 线路延迟落盘：全局表+分桶表同写（beta34）。
  void _persistRouteLatency() {
    _writeJson('mirror_latency.json', routeLatencyToJson());
    _writeJson('mirror_latency_buckets.json', routeLatencyBucketsToJson());
    _writeJson('mirror_watch.json', watchProbeStreaksToJson());
  }

  /// 手动/进软件测速：含直连一起比，结果持久化并刷新界面。
  /// 加速关时不测（返回空），不偷偷发测速请求。
  /// [full] 透传 probeAccelerator：手动测速传 true 全量测，
  /// 启动/自动测速默认 false 只测 Top 线路不抢首屏带宽。
  Future<Map<String, int>> probeAcceleratorNow({bool full = false}) async {
    if (!settings.accelEnabled || accelProbing) return const {};
    accelProbing = true;
    notifyListeners();
    try {
      currentRouteBucket = await PlatformBridge.instance.networkBucket();
      final result = await probeAccelerator(full: full);
      accelProbedAt = DateTime.now().millisecondsSinceEpoch;
      if (result.isNotEmpty) {
        _persistRouteLatency();
      }
      return result;
    } finally {
      accelProbing = false;
      notifyListeners();
    }
  }

  /// 打开「版本+下载名称自动关联」开关时立即本地重判现有
  /// 待确认记录（不联网）：双相同且无歧义的直接自动关联；
  /// 已跳过/已解除/已确认的不动，用户决定不被开关覆盖。
  void _applyVersionNameAutoAssociate() {
    if (!settings.appRecognition) return;
    var changed = false;
    for (final app in installedApps) {
      if (app.packageName == selfPackage) continue;
      if (settings.skipSystemApps && app.isSystemApp) continue;
      final record = matches[app.packageName];
      if (record == null ||
          record.status != 'pending' ||
          record.candidates.isEmpty) {
        continue;
      }
      final ranked = rankCandidates(app, record.candidates);
      if (verdictFor(app, ranked, versionNameAutoAssociate: true) != 'auto') {
        continue;
      }
      matches[app.packageName] = MatchRecord(
        packageName: app.packageName,
        status: 'auto',
        fullName: ranked.first.fullName,
        confidence: adjustedConfidence(app, ranked.first),
        candidates: ranked,
        time: record.time,
      );
      changed = true;
    }
    if (changed) {
      _saveMatches();
      _pruneStaleUpdateCache(); // 关联变了，旧仓库更新条目失效
    }
  }

  void _configureHaptics() {
    HapticsService.instance.configure(
      enabled: settings.haptics,
      intensity: settings.hapticIntensity,
      explicit: settings.hapticsExplicit,
    );
  }

  void _syncSearchFlags() {
    Api.instance.searchThesaurus = settings.searchThesaurus;
    Api.instance.searchMultilingual = settings.searchMultilingual;
    Api.instance.searchFuzzy = settings.searchFuzzy;
  }

  void updateSettings(void Function(AppSettings s) change) {
    final versionNameAutoWas = settings.versionNameAutoAssociate;
    change(settings);
    // 并行下载数任何入口都钳 1~5；调大后排队任务立即补位，
    // 调小不杀正在下的（下完自然回落到新上限）。
    settings.parallelDownloads = settings.parallelDownloads.clamp(1, 5);
    _pumpDownloadQueue();
    _syncSearchFlags();
    // 应用识别单开关为唯一状态源，旧两字段只作镜像同步，
    // 防设置/引导/应用库读不同字段导致开关「动不了」。
    settings.autoRecognize = settings.appRecognition;
    settings.localRecognitionDb = settings.appRecognition;
    // 审计 P0 兜底：任何调用方把模式改 full 但未带显式
    // 风险确认，一律回安全档，不替用户确认。
    if (settings.accelMode == accelModeFull && !settings.accelFullAck) {
      settings.accelMode = accelModeSafe;
    }
    // 外发同意只由 UI 同意弹窗确认后显式写入
    // （setAppRecognition consentGranted），开关翻转本身
    // 不自动记同意，默认开也不外发。
    if (!versionNameAutoWas && settings.versionNameAutoAssociate) {
      _applyVersionNameAutoAssociate();
    }
    _applyTranslateConfig();
    _applyMirrorConfig();
    _applyAccelConfig();
    applyUnifiedPerf();
    notifyListeners();
    _writeJson('settings.json', settings.toJson());
  }

  /// 下拉刷新收藏：从磁盘重读（真刷新，不假装）。
  /// 先等收藏落盘队列排空：星标同步刚刷新的数据是异步落盘，
  /// 不等就重读会读到旧文件、把新星标/简介顶回旧值。
  Future<void> reloadFavorites() async {
    await _writeChains['favorites.json'];
    await _writeChains['favorite_sources.json'];
    // 来源标记一并重读（文件有内容才替换，防空文件清标记）。
    final sourceJson = await _readJson('favorite_sources.json');
    if (sourceJson.isNotEmpty) {
      favoriteSources
        ..clear()
        ..addAll({
          for (final e in sourceJson.entries)
            if (e.value is List)
              e.key.toLowerCase(): {
                for (final s in e.value as List)
                  if (s is String && s.trim().isNotEmpty)
                    s.trim().toLowerCase(),
              },
        });
    }
    // 先读完组装新表再一次性替换，刷新过程不闪空。
    final fresh = <String, Repo>{};
    for (final e in (await _readJson('favorites.json')).entries) {
      if (e.value is Map) {
        fresh[e.key] = Repo.fromCacheJson(stringKeyMap(e.value));
      }
    }
    favorites
      ..clear()
      ..addAll({
        for (final repo in fresh.values)
          (repo.fullName.contains('/') ? repo.fullName : repo.fullName): repo,
      });
    notifyListeners();
  }

  /// 当前身份是否已收藏（本地或当前账号星标）；其它账号
  /// 星标镜像不算当前账号收藏，不串显示/不串删除。
  bool isFavorite(String fullName) => isFavoriteVisible(fullName);

  bool isLiked(String fullName) =>
      likes.keys.any((k) => k.toLowerCase() == fullName.toLowerCase());

  List<Repo> get likedRepos =>
      likes.values.toList()..sort((a, b) => a.fullName.compareTo(b.fullName));

  /// 点赞切换：本地保存+推荐显式喜欢信号（favorite 档，
  /// 弱于星标/下载，不冒充强信号）。
  void toggleLike(Repo repo) {
    final existing = likes.keys
        .where((k) => k.toLowerCase() == repo.fullName.toLowerCase())
        .firstOrNull;
    if (existing != null) {
      likes.remove(existing);
      recoEvent(repo, RecoEventType.unfavorite);
    } else {
      likes[repo.fullName] = repo;
      recoEvent(repo, RecoEventType.favorite);
    }
    _writeJson('likes.json', likes.map((k, v) => MapEntry(k, v.toJson())));
    notifyListeners();
  }

  /// 是否真在 GitHub 星标集内（与本地独有收藏区分）。
  bool isStarred(String fullName) =>
      _starredOwner.isNotEmpty && _starredKeys.contains(fullName.toLowerCase());

  /// 本地独有收藏：已收藏但还没真加入 GitHub 星标的仓库。
  /// 登录后弹窗第 2 页 / 收藏页一键加入星标只处理这一批，
  /// 已星标的不重复打接口；未登录时全部收藏都在此列，
  /// 入口只在登录后显示。按仓库名排序，弹窗里顺序稳定。
  List<Repo> get localOnlyFavorites =>
      visibleFavorites.where((r) => !isStarred(r.fullName)).toList()..sort(
        (a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
      );

  /// 确保已星标（登录后给 GitApps 点星标用）：已星标直接成功；
  /// 本地独有收藏只补打 star 接口，绝不走 toggle 把收藏翻掉；
  /// 未收藏走 toggle 真加星标。返回 null=成功，否则错误说明。
  Future<String?> ensureStarred(Repo repo) async {
    if (!isLoggedIn) return tr('未登录', 'Not signed in');
    if (isStarred(repo.fullName)) return null;
    if (!isFavorite(repo.fullName)) {
      authError = null;
      await toggleFavorite(repo);
      return isStarred(repo.fullName)
          ? null
          : (authError ?? tr('星标失败，请稍后重试', 'Star failed; please retry later'));
    }
    final token = _githubToken!;
    final generation = _authGeneration;
    try {
      await GithubAuth.instance.star(token, repo.fullName);
      if (generation != _authGeneration || _githubToken != token) {
        return tr('登录状态已变化，请重新登录', 'Login state changed; please sign in again');
      }
      _starredKeys.add(repo.fullName.toLowerCase());
      if (_starredOwner.isNotEmpty) {
        _addFavoriteSource(repo.fullName, _starredOwner);
      }
      authError = null;
      _saveStarredKeys();
      _saveFavorites();
      notifyListeners();
      return null;
    } catch (e) {
      if (generation != _authGeneration) {
        return tr('登录状态已变化，请重新登录', 'Login state changed; please sign in again');
      }
      if (e is GithubAuthException && e.statusCode == 401) {
        _recordAuthExpired(githubUser?.login ?? activeGithubLogin);
      } else {
        // 星标失败人话（103）：已知异常取自带 message，
        // 未知不裸拼原始异常。
        final detail = e is GithubAuthException
            ? e.message
            : tr('网络或服务异常，稍后再试', 'network or service error; try again later');
        authError = tr('星标同步失败：$detail', 'Star sync failed: $detail');
      }
      notifyListeners();
      return authError;
    }
  }

  final Map<String, Future<void>> _toggleChains = {};

  /// 未登录：本地收藏。登录后：收藏=GitHub 星标（真 API），
  /// 本地镜像同步；API 失败回滚并报错，不假成功。
  /// 同仓库连点串行化：后一次等前一次完成再按最新状态翻转，防竞态。
  Future<void> toggleFavorite(Repo repo) {
    final key = repo.fullName.toLowerCase();
    final wasFavorite = isFavorite(repo.fullName);
    final previous = _toggleChains[key] ?? Future<void>.value();
    final task = previous
        .then((_) => _toggleFavoriteOnce(repo))
        .then((_) {
          // 星标/收藏按真实结果埋点，取消发 unstar 回滚。
          final nowFavorite = isFavorite(repo.fullName);
          if (nowFavorite != wasFavorite) {
            recoEvent(
              repo,
              nowFavorite
                  ? (isLoggedIn ? RecoEventType.star : RecoEventType.favorite)
                  : (isLoggedIn
                        ? RecoEventType.unstar
                        : RecoEventType.unfavorite),
            );
          }
        })
        .catchError((_) {});
    _toggleChains[key] = task;
    return task;
  }

  Future<void> _toggleFavoriteOnce(Repo repo) async {
    // 捕获账号代次+Token：await 星标接口期间切换/退出账号
    // 后，旧账号的结果绝不回写新账号的星标集/收藏镜像，
    // 也不把旧账号的失败记到新账号头上（新账号星标以其
    // 自己的 syncStarred 为准）。
    final generation = _authGeneration;
    final capturedToken = _githubToken;
    bool stillCurrent() =>
        generation == _authGeneration && _githubToken == capturedToken;
    _favoriteMutationSeq++;
    final lower = repo.fullName.toLowerCase();
    final owner = _starredOwner;
    // 可见口径判定已收藏：只有其它账号来源的镜像对当前
    // 账号算未收藏，点收藏是给当前账号加星标，不删对方的。
    final wasFavorite = isFavoriteVisible(repo.fullName);
    // 是否真在 GitHub 星标里（同步过/登录后加过）：本地独有
    // 收藏不在星标集内，取消时只删本地，绝不打 unstar 接口
    // ——旧逻辑对本地收藏也调 unstar，404/失败回滚导致
    // 登录后本地收藏删不掉。
    final wasStarred = _starredKeys.contains(lower);
    final existingKey = _favoriteKey(repo.fullName);
    final previousRepo = existingKey != null ? favorites[existingKey] : null;
    final previousSources = favoriteSources[lower] == null
        ? null
        : {...favoriteSources[lower]!};
    if (wasFavorite) {
      if (owner.isEmpty) {
        // 未登录可见全部，取消即删条目（旧口径）。
        if (existingKey != null) favorites.remove(existingKey);
        favoriteSources.remove(lower);
      } else {
        // 只删当前可见来源（本地+当前账号），其它账号
        // 来源保留条目，不串删。
        _removeFavoriteSource(repo.fullName, favoriteSourceLocal);
        _removeFavoriteSource(repo.fullName, owner);
      }
      if (owner.isNotEmpty) _starredKeys.remove(lower);
    } else {
      if (existingKey == null) favorites[repo.fullName] = repo;
      _addFavoriteSource(
        repo.fullName,
        capturedToken != null && capturedToken.isNotEmpty && owner.isNotEmpty
            ? owner
            : favoriteSourceLocal,
      );
    }
    notifyListeners();
    _saveFavorites();
    if (wasStarred) _saveStarredKeys();
    final token = capturedToken;
    if (token == null || token.isEmpty) return;
    if (wasFavorite && !wasStarred) return; // 本地独有：已删完
    try {
      if (wasFavorite) {
        await GithubAuth.instance.unstar(token, repo.fullName);
      } else {
        await GithubAuth.instance.star(token, repo.fullName);
        // 代次已变（已切换/退出）：不把旧账号星标写进
        // 新账号星标集，收藏镜像也不再动。
        if (!stillCurrent()) return;
        if (owner.isNotEmpty) _starredKeys.add(lower);
      }
      if (!stillCurrent()) return;
      _saveStarredKeys();
      _saveFavorites();
    } catch (e) {
      // 代次已变：不回滚新账号的收藏镜像/星标集，
      // 也不把旧账号失败记成新账号 authError。
      if (!stillCurrent()) return;
      // 回滚镜像+来源与真实星标一致（星标集只恢复原本真星标的）。
      if (previousRepo != null) {
        favorites[previousRepo.fullName] = previousRepo;
      } else {
        final key = _favoriteKey(repo.fullName);
        if (key != null) favorites.remove(key);
      }
      if (previousSources == null) {
        favoriteSources.remove(lower);
      } else {
        favoriteSources[lower] = previousSources;
      }
      if (owner.isNotEmpty) {
        if (wasStarred) {
          _starredKeys.add(lower);
        } else {
          _starredKeys.remove(lower);
        }
      }
      if (e is GithubAuthException && e.statusCode == 401) {
        _recordAuthExpired(githubUser?.login ?? activeGithubLogin);
      } else {
        // 星标失败人话（103）：已知异常取自带 message，
        // 未知不裸拼原始异常。
        final detail = e is GithubAuthException
            ? e.message
            : tr('网络或服务异常，稍后再试', 'network or service error; try again later');
        authError = tr('星标同步失败：$detail', 'Star sync failed: $detail');
      }
      _saveFavorites();
      _saveStarredKeys();
      notifyListeners();
    }
  }

  void _saveMatches() {
    _bumpInstalledRevision();
    _writeJson('matches.json', matches.map((k, v) => MapEntry(k, v.toJson())));
  }

  void _saveInstallRecords() {
    _bumpInstalledRevision();
    _writeJson(
      'install_records.json',
      installRecords.map((k, v) => MapEntry(k, v.toJson())),
    );
  }

  void _savePendingInstalls() => _writeJson(
    'pending_installs.json',
    pendingInstalls.map((k, v) => MapEntry(k, v.toJson())),
  );

  void _saveUpdateCache() {
    _bumpInstalledRevision();
    _writeJson(
      'update_cache.json',
      updateCache.map((k, v) => MapEntry(k, v.toJson())),
    );
  }

  /// GitApps 自身包名：应用库必须把自己关联到自家仓库，
  /// 不能靠后端识别（包名作者段 lhjyxy99 与仓库作者 lhjyxy
  /// 不一致，识别只会给待确认/未识别，lhj 2026-12-25 报告）。
  static const selfPackage = 'com.lhjyxy99.gitapps';

  /// 应用关联到的仓库：GitApps 安装记录优先，其次自动识别/用户确认；
  /// 自身包名确定性关联自家仓库（用户明确解除关联时尊重墓碑）。
  String? linkedFullName(InstalledApp app) =>
      linkedFullNameForPackage(app.packageName);

  /// 把自身关联落盘为 confirmed（已有正确关联/解除墓碑不动），
  /// 应用库列表、更新检查、详情已安装判定共用同一记录。
  /// skipped/pending/none/auto/关联到别的仓库一律覆盖——跳过
  /// 确认不是解除关联（lhj 2026-12-25 报告自身仍在待确认/
  /// 已跳过里、候选自家仓库只有 62%）；只有用户明确解除
  /// （unlinked 墓碑）才不认回。所有能回写 matches/
  /// installRecords 的路径（识别、跳过、确认、手动关联、
  /// 待确认安装收录、清除识别、导入备份、加载）都经此或
  /// 自身守卫，不许把自身写回非 confirmed 状态。
  void ensureSelfAssociation() {
    // 清掉异名 key 下的自身幽灵记录（key 大小写不同或记录内
    // 包名是自身但 key 不是），防列表/计数读到旧 skipped。
    final ghosts = matches.keys
        .where(
          (k) =>
              k != selfPackage &&
              (k.toLowerCase() == selfPackage ||
                  matches[k]?.packageName == selfPackage),
        )
        .toList();
    for (final k in ghosts) {
      matches.remove(k);
    }
    final record = matches[selfPackage];
    if (record?.status == 'unlinked') {
      if (ghosts.isNotEmpty) _saveMatches();
      return;
    }
    if (ghosts.isEmpty &&
        record?.status == 'confirmed' &&
        record?.fullName == selfRepo &&
        installRecords[selfPackage]?.fullName == selfRepo) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    matches[selfPackage] = MatchRecord(
      packageName: selfPackage,
      status: 'confirmed',
      fullName: selfRepo,
      confidence: 1,
      candidates: record?.candidates ?? const [],
      time: now,
    );
    installRecords[selfPackage] = InstallRecord(
      packageName: selfPackage,
      fullName: selfRepo,
      versionName: selfVersion,
      tag: 'v$selfVersion',
      time: now,
    );
    _saveMatches();
    _saveInstallRecords();
  }

  // ---- 识别候选补拉：星标/下载量/最新与历史版本/资产名 ----
  /// 已补拉候选缓存（fullName 小写 → 元信息模板 + 时间），
  /// 同仓库被多个应用/多轮识别引用不重复联网；失败不缓存可重试。
  /// 10 分钟过期：星标/最新版会变，会话内永久缓存会显示旧值
  /// （2026-12-25 同类问题复查）。
  final Map<String, ({DateTime at, MatchCandidate candidate})>
  _enrichedCandidateCache = {};
  static const _enrichedCandidateTtl = Duration(minutes: 10);

  MatchCandidate? _freshEnrichedCandidate(String key) {
    final hit = _enrichedCandidateCache[key];
    if (hit == null) return null;
    if (DateTime.now().difference(hit.at) >= _enrichedCandidateTtl) {
      _enrichedCandidateCache.remove(key);
      return null;
    }
    return hit.candidate;
  }

  final Set<String> _enrichingPackages = {};

  bool _candidateNeedsEnrichment(MatchCandidate c) =>
      c.latestTag.isEmpty ||
      c.historyTags.isEmpty ||
      c.assetNames.isEmpty ||
      c.downloads == 0;

  /// 补拉单个候选的仓库+Release 信息（两路并行、整体 12 秒封顶）。
  /// 任一路失败只用另一路；全失败/超时返回原候选，识别照常
  /// 按原置信度判定，不假数据、不拖垮整轮。
  Future<MatchCandidate> _enrichCandidate(
    MatchCandidate candidate, {
    bool force = false,
  }) async {
    final key = candidate.fullName.toLowerCase();
    final cached = _freshEnrichedCandidate(key);
    if (cached != null) {
      return mergeCandidateMeta(candidate, cached, otherFresher: true);
    }
    if (!force && !_candidateNeedsEnrichment(candidate)) return candidate;
    Repo? repo;
    var releases = const <Release>[];
    await Future.wait<void>([
      () async {
        try {
          repo = await Api.instance.repo(
            candidate.owner,
            candidate.repo,
            timeout: const Duration(seconds: 8),
          );
        } catch (_) {
          // 仓库信息补不到：保留候选原星标/简介，Release 路继续。
        }
      }(),
      () async {
        try {
          releases = await Api.instance.releases(
            candidate.owner,
            candidate.repo,
            timeout: const Duration(seconds: 8),
          );
        } catch (_) {
          // Release 补不到：历史版本保持空，不编造。
        }
      }(),
    ]).timeout(const Duration(seconds: 12), onTimeout: () => <void>[]);
    if (repo == null && releases.isEmpty) return candidate;
    final assetDownloads = releases.fold<int>(
      0,
      (sum, r) => sum + r.assets.fold<int>(0, (s, a) => s + a.downloadCount),
    );
    List<String> dedup(Iterable<String> values, int cap) {
      final seen = <String>{};
      return [
        for (final v in values)
          if (v.isNotEmpty && seen.add(v.toLowerCase())) v,
      ].take(cap).toList();
    }

    final enriched = mergeCandidateMeta(
      candidate,
      MatchCandidate(
        owner: candidate.owner,
        repo: candidate.repo,
        confidence: candidate.confidence,
        stars: repo?.stars ?? 0,
        description: repo?.description ?? '',
        // 下载量取后端汇总与近 100 个 Release 资产汇总的大者，
        // 两者都是真实观测下限，不相加防重复计数。
        downloads: assetDownloads > (repo?.downloadCount ?? 0)
            ? assetDownloads
            : (repo?.downloadCount ?? 0),
        // 最新版以官方 Release 列表为准：repo.latestTag 来自
        // 后端索引会滞后，不能盖过刚拉到的新版。
        latestTag: releases.isNotEmpty
            ? (releases.where((r) => !r.prerelease).firstOrNull ??
                      releases.first)
                  .tag
            : (repo?.latestTag ?? ''),
        historyTags: dedup(releases.map((r) => r.tag), 20),
        releaseNames: dedup(releases.map((r) => r.name), 20),
        // APK 资产名优先（下载详情名称判定最相关），其余资产随后。
        assetNames: dedup([
          for (final r in releases)
            for (final a in r.assets)
              if (a.isApk) a.name,
          for (final r in releases)
            for (final a in r.assets)
              if (!a.isApk) a.name,
        ], 40),
      ),
      otherFresher: true,
    );
    if (_enrichedCandidateCache.length >= 100) {
      _enrichedCandidateCache.remove(_enrichedCandidateCache.keys.first);
    }
    _enrichedCandidateCache[key] = (at: DateTime.now(), candidate: enriched);
    return enriched;
  }

  /// 对一批（应用, 候选列表）靠前候选有限并发补拉（4 路）。
  /// [tryConsume] 是本轮补拉预算闸：返回 false 的候选不再补拉，
  /// 防整表识别把匿名配额/网络拖垮；已自动关联的应用不补拉
  /// （候选列表不会展示），弱候选（加权 <0.20）不补拉。
  Future<void> _enrichCandidateLists(
    List<(InstalledApp, List<MatchCandidate>)> entries, {
    required bool Function() tryConsume,
    bool enrichEvenIfAuto = false,
    bool forceEnrich = false,
  }) async {
    final tasks = <(int, int)>[]; // (entries 下标, 候选下标)
    for (var i = 0; i < entries.length; i++) {
      final (app, candidates) = entries[i];
      if (!enrichEvenIfAuto &&
          verdictFor(
                app,
                candidates,
                versionNameAutoAssociate: settings.versionNameAutoAssociate,
              ) ==
              'auto') {
        continue;
      }
      for (var j = 0; j < candidates.length && j < 3; j++) {
        if (!forceEnrich && !_candidateNeedsEnrichment(candidates[j])) {
          continue;
        }
        if (adjustedConfidence(app, candidates[j]) < 0.20) continue;
        // 会话缓存命中不联网，不占本轮预算。
        final cached =
            _freshEnrichedCandidate(candidates[j].fullName.toLowerCase()) !=
            null;
        if (!cached && !tryConsume()) break;
        tasks.add((i, j));
      }
    }
    var next = 0;
    Future<void> worker() async {
      while (next < tasks.length) {
        final (i, j) = tasks[next++];
        entries[i].$2[j] = await _enrichCandidate(
          entries[i].$2[j],
          force: forceEnrich,
        );
      }
    }

    await Future.wait([
      for (var i = 0; i < 4 && i < tasks.length; i++) worker(),
    ]);
    // 补拉后按新证据重排序（版本+名称双相同者升到最前）。
    for (final (app, candidates) in entries) {
      final ranked = rankCandidates(app, candidates);
      candidates
        ..clear()
        ..addAll(ranked);
    }
  }

  /// 打开待确认/已跳过候选列表时补拉已存候选的元信息
  /// （旧版本存下的候选没有下载量/版本字段）：只填字段落盘，
  /// pending 且开关打开、补出版本+名称双相同无歧义时自动关联
  /// （开关默认关，关时只补字段展示、保持待确认）；
  /// skipped 是用户跳过确认，不借补拉自动关联（自身除外，
  /// 自身 skipped 由 ensureSelfAssociation 直接覆盖）。
  Future<void> enrichMatchCandidates(String packageName) async {
    if (packageName == selfPackage) {
      ensureSelfAssociation();
      return;
    }
    if (!_enrichingPackages.add(packageName)) return;
    try {
      final record = matches[packageName];
      if (record == null || record.candidates.isEmpty) return;
      final app = installedApps
          .where((a) => a.packageName == packageName)
          .firstOrNull;
      if (app == null) return;
      final candidates = [...record.candidates];
      var budget = 3;
      // 用户已打开列表要看元信息：即使判定已是 auto（如
      // skipped 记录补出强证据）也补字段展示，只是不借此
      // 改 skipped 状态。
      await _enrichCandidateLists(
        [(app, candidates)],
        tryConsume: () => budget-- > 0,
        enrichEvenIfAuto: true,
        // 用户打开列表看的就是当前星标/最新版：字段齐全但可能是
        // 旧索引值，也强制补拉校准（缓存新鲜时不联网）。
        forceEnrich: true,
      );
      // 补拉期间记录已被确认/解除/跳过：不覆盖用户新决定，
      // 只在状态未变时回写候选字段。
      final current = matches[packageName];
      if (current == null || current.status != record.status) return;
      var status = current.status;
      var fullName = current.fullName;
      var confidence = current.confidence;
      if (status == 'pending' &&
          verdictFor(
                app,
                candidates,
                versionNameAutoAssociate: settings.versionNameAutoAssociate,
              ) ==
              'auto') {
        status = 'auto';
        fullName = candidates.first.fullName;
        confidence = adjustedConfidence(app, candidates.first);
      }
      matches[packageName] = MatchRecord(
        packageName: packageName,
        status: status,
        fullName: fullName,
        confidence: confidence,
        candidates: candidates,
        time: current.time,
      );
      _saveMatches();
      notifyListeners();
    } finally {
      _enrichingPackages.remove(packageName);
    }
  }

  /// 回到前台/安装完成返回：重读已装版本，本地重算更新状态
  /// （已装=最新立即消角标，不依赖旧缓存），再按设置联网复查。
  bool _resuming = false;
  DateTime? _lastUpdateCheckAt;

  Future<void> refreshOnResume() async {
    if (_resuming) return; // 回前台竞态合并，不并发重入
    _resuming = true;
    try {
      await _refreshOnResume();
    } finally {
      _resuming = false;
    }
  }

  Future<void> _refreshOnResume() async {
    // 回前台清到期的分享临时包（宽限期策略，见 package_cleanup）。
    unawaited(cleanupShareTempPackages());
    // 回前台重读计费/弱网：切 Wi-Fi/流量后预加载降级即时跟随。
    unawaited(refreshNetworkCost());
    // 回前台必刷新应用库（增量 diff，不整界面重刷）：重读已装、
    // 确认刚安装的收录、最近安装优先识别、重算更新消误报。
    // 联网复查带 TTL 节流（见 checkAllUpdates force=false）。
    if (_githubToken != null && githubUser == null) {
      restoreGithubLogin(); // 断网保留的登录态回前台重试恢复
    }
    final previousInstalled = installedApps;
    installedApps = await PlatformBridge.instance.installedApps();
    installedLoaded = true;
    _detectUninstalls(previousInstalled, installedApps);
    _recognitionDb = await loadRecognitionDb();
    // 后台可能在应用不在前台时写入否决记录，先重读
    // 再走确认/关联/重算（7.8 #4）：只按 tag/vc 重算
    // 会把联网检查已判 upToDate 的否决资产翻回 newer
    // 复活角标，修剪路径同理须先看到否决记录。
    _refreshBackgroundUpdateRecords();
    // 红点 tag 在修剪路径删缓存条目前先按否决/已知 vc
    // 收口，条目删掉后只剩通道判定会复活红点（7.8 #15）。
    if (selfUpdateTag != null && !hasSelfUpdate) {
      selfUpdateTag = null;
      _saveSelfUpdate();
    }
    _confirmPendingInstalls();
    await _associateFromDownloadedPackages();
    final byPackage = {for (final a in installedApps) a.packageName: a};
    var changed = false;
    for (final entry in updateCache.entries.toList()) {
      final app = byPackage[entry.key];
      if (app == null) continue;
      // 自身按通道+已知 versionCode 判定，不走普通比较
      // （同基数正式版对 beta 不是新版；同 tag 已知资产
      // vc 高于已装的热修复判 newer 不翻回，7.8 #15）；
      // 其余已知资产 versionCode 与 versionName 联合
      // （找茬 P1-7）。同 tag 资产已变更的疑似热修复
      // （P1-5）靠复核标记保留，已装变化后标记失效
      // 自然清角标。后台否决的同一资产一律 upToDate，
      // 与联网检查同一口径，角标不复活。
      final vetoed = _cachedUpdateVetoed(
        entry.key,
        entry.value,
        app.versionCode,
      );
      final verdict = vetoed
          ? VersionVerdict.upToDate
          : entry.key == selfPackage
          ? (_selfTagIsNewer(entry.value.latestTag)
                ? VersionVerdict.newer
                : VersionVerdict.upToDate)
          : compareVersions(
              latestTag: entry.value.latestTag,
              installedVersion: app.versionName,
              latestVersionCode: entry.value.assetVersionCode,
              installedVersionCode: app.versionCode,
              assetChange:
                  entry.value.recheckStillApplies(
                    installedVersion: app.versionName,
                    installedVersionCode: app.versionCode,
                  )
                  ? AssetIdentityChange.changed
                  : AssetIdentityChange.unknown,
            ).verdict;
      // 版本判不了（unknown）不清真更新角标，只认明确 upToDate/newer；
      // 否决条目即使 verdict 已是 upToDate 也清待复核标记，
      // 不留可被后续路径误读的残留。
      if (verdict != VersionVerdict.unknown &&
          (verdict != entry.value.verdict ||
              (vetoed && entry.value.assetRecheckNeeded))) {
        updateCache[entry.key] = entry.value.copyWith(
          verdict: verdict,
          assetRecheckNeeded: verdict == VersionVerdict.newer ? null : false,
        );
        changed = true;
      }
    }
    if (changed) _saveUpdateCache();
    // 自身红点 tag 与角标同口径收口：资产被否决/已知 vc
    // 不高于已装时 hasSelfUpdate 已为假，tag 一并清掉
    // 落盘，不等重启修剪才消失（与加载时口径一致）。
    if (selfUpdateTag != null && !hasSelfUpdate) {
      selfUpdateTag = null;
      _saveSelfUpdate();
    }
    // 升级/回前台存量重跑：本地库已加载就立即对存量未识别
    // 跑本地匹配（零外发，不等外发同意），常用开源软件
    // 不再因旧 none 记录卡在未识别。
    _applyLocalRecognition();
    _reevaluatePendingMatches();
    _bumpInstalledRevision();
    notifyListeners();
    _schedulePendingRecheck();
    if (settings.appRecognition && settings.autoRecognizeConsent) {
      await recognizeInstalled(force: false);
    }
    if (settings.autoCheckUpdates) await checkAllUpdates(force: false);
    // 回前台也顺带后台查自身更新（内部节流，不打扰）。
    checkSelfUpdateBackground();
  }

  bool _pendingRecheckScheduled = false;

  /// 系统/第三方/打开方式安装是拉起外部安装器，返回时安装
  /// 可能还没完成、甚至应用没经历暂停/恢复。发起安装后与
  /// 回前台时都排一条有限轮询链重读已装列表确认收录，
  /// 装好立刻关联显示已安装，不等下次回前台/进应用库。
  /// 待确认清完即停；链只排一条，后来的安装共用同一条。
  void _schedulePendingRecheck() {
    if (_pendingRecheckScheduled || pendingInstalls.isEmpty) return;
    _pendingRecheckScheduled = true;
    () async {
      try {
        // 轮询链运行期间新加入的 pending 也要查满一轮：
        // 一轮查完仍有 pending（未过期）再排一轮，过期
        // 由 _confirmPendingInstalls 清理，不无限轮询
        // （最多 3 轮，之后等回前台/进应用库再确认）。
        for (var round = 0; round < 3; round++) {
          for (final delay in const [3, 8, 15, 30, 60]) {
            await Future<void>.delayed(Duration(seconds: delay));
            if (pendingInstalls.isEmpty) return;
            installedApps = await PlatformBridge.instance.installedApps();
            installedLoaded = true;
            _confirmPendingInstalls();
            await _associateFromDownloadedPackages();
            _bumpInstalledRevision();
            notifyListeners();
            if (pendingInstalls.isEmpty) return;
          }
          if (pendingInstalls.isEmpty) return;
        }
      } catch (e) {
        debugPrint('pending recheck failed: $e');
      } finally {
        _pendingRecheckScheduled = false;
      }
    }();
  }

  /// 安装收录确认：已装列表重读后，待确认安装真实装上/更新到位才
  /// 写安装记录+关联进应用库；取消/失败保留待确认，过期清理不假收录。
  /// 已收录同仓库的不重复写。返回本次新收录数。
  int _confirmPendingInstalls() {
    final byPackage = {for (final a in installedApps) a.packageName: a};
    final now = DateTime.now().millisecondsSinceEpoch;
    var collected = 0;
    var dirty = false;
    final confirmedPaths = <String>[];
    for (final pending in pendingInstalls.values.toList()) {
      final installed = byPackage[pending.packageName];
      if (pending.packageName == selfPackage &&
          installConfirmed(pending, installed)) {
        // 自身待确认安装（自更新/从别处装的同包名包）不许把
        // 关联写到别的仓库：确定性关联自家仓库（解除墓碑除外，
        // ensureSelfAssociation 内部尊重），只清待确认记录。
        pendingInstalls.remove(pending.packageName);
        dirty = true;
        confirmedPaths.add(
          pending.apkPath.isNotEmpty
              ? pending.apkPath
              : '$downloadDir/${safeDownloadFileName(pending.assetName)}',
        );
        settings.addInstallRecord(
          pending.fullName,
          installed?.versionName ?? '',
          pending.tag,
          'success',
        );
        updateSettings((_) {});
        recoEventByFullName(pending.fullName, RecoEventType.installSuccess);
        HapticsService.instance.play(HapticKind.installSuccess);
        ensureSelfAssociation();
      } else if (installConfirmed(pending, installed)) {
        final already =
            installRecords[pending.packageName]?.fullName == pending.fullName;
        installRecords[pending.packageName] = InstallRecord(
          packageName: pending.packageName,
          fullName: pending.fullName,
          versionName: installed!.versionName,
          tag: pending.tag,
          time: now,
        );
        matches[pending.packageName] = MatchRecord(
          packageName: pending.packageName,
          status: 'confirmed',
          fullName: pending.fullName,
          confidence: 1,
          candidates: matches[pending.packageName]?.candidates ?? const [],
          time: now,
        );
        pendingInstalls.remove(pending.packageName);
        dirty = true;
        confirmedPaths.add(
          pending.apkPath.isNotEmpty
              ? pending.apkPath
              : '$downloadDir/${safeDownloadFileName(pending.assetName)}',
        );
        settings.addInstallRecord(
          pending.fullName,
          installed.versionName,
          pending.tag,
          'success',
        );
        updateSettings((_) {});
        // 曾卸载又装回记重装，否则安装成功（按真实确认结果）。
        final wasUninstalled = settings.uninstallRecords.any(
          (r) => r.split('|').skip(1).join('|') == pending.fullName,
        );
        recoEventByFullName(
          pending.fullName,
          wasUninstalled
              ? RecoEventType.reinstall
              : RecoEventType.installSuccess,
        );
        HapticsService.instance.play(HapticKind.installSuccess);
        if (!already) collected++;
      } else if (installed != null &&
          pending.packageName != selfPackage &&
          matches[pending.packageName]?.status != 'unlinked') {
        // 未确认安装成功不关联：同包名签名不对无视风险
        // 安装失败时，已装旧应用不能误关联到新仓库。
        // 待确认保留到真确认（installConfirmed）或过期。
        if (pendingExpired(pending, now)) {
          pendingInstalls.remove(pending.packageName);
          dirty = true;
        }
      } else if (pendingExpired(pending, now)) {
        pendingInstalls.remove(pending.packageName);
        dirty = true;
      }
    }
    if (dirty) {
      _savePendingInstalls();
      _saveInstallRecords();
      _saveMatches();
    }
    // 确认真装上才删下载包（系统/第三方/打开方式/自更新
    // 都经这里确认；取消/失败/过期不删，保留可重试）。
    for (final path in confirmedPaths) {
      // 删真实路径：后台包在私有 background_updates 且
      // 文件名带唯一前缀，按 assetName 重构删不到/误删。
      deletePackageAfterConfirmedInstall(path, trustedAppPath: true);
    }
    // 更新装好/应用被卸载/关联已变：失效条目立即修剪，
    // 角标与可更新列表同步消失，不等联网复查（旧逻辑
    // 已卸载条目直接跳过，角标数字残留不消失）。
    _pruneStaleUpdateCache();
    // 收录回写后兜底：自身关联不被任何收录路径带偏。
    ensureSelfAssociation();
    return collected;
  }

  /// 本地重判已有待确认记录（不联网）：识别规则升级后，
  /// 旧 pending 里已有强证据的直接自动关联（如 LocalSend
  /// 包名尾段带 _app 后缀），不等手动重新识别。skipped/
  /// unlinked/confirmed 是用户决定，不动。
  void _reevaluatePendingMatches() {
    if (!settings.appRecognition) return;
    var changed = false;
    for (final app in installedApps) {
      if (app.packageName == selfPackage) continue;
      if (settings.skipSystemApps && app.isSystemApp) continue;
      if (installRecords.containsKey(app.packageName)) continue;
      if (pendingInstalls.containsKey(app.packageName)) continue;
      final record = matches[app.packageName];
      if (record == null ||
          record.status != 'pending' ||
          record.candidates.isEmpty) {
        continue;
      }
      final ranked = rankCandidates(app, record.candidates);
      if (verdictFor(
            app,
            ranked,
            versionNameAutoAssociate: settings.versionNameAutoAssociate,
          ) !=
          'auto') {
        continue;
      }
      matches[app.packageName] = MatchRecord(
        packageName: app.packageName,
        status: 'auto',
        fullName: ranked.first.fullName,
        confidence: adjustedConfidence(app, ranked.first),
        candidates: ranked,
        time: record.time,
      );
      changed = true;
    }
    if (changed) {
      _saveMatches();
      _pruneStaleUpdateCache(); // 关联变了，旧仓库更新条目失效
      _bumpInstalledRevision();
    }
  }

  /// 本地识别直达（零外发，不受自动识别同意开关限制），
  /// 按识别库 v3 判定顺序对存量重判：
  /// 1 开源库包名精确命中优先关联（auto 直接自动，
  /// pending 待确认/签名区分），不看版本号；
  /// 2 闭源精确名单、3 大厂前缀屏蔽：隐藏不再识别，
  /// 存量 pending/none 记录清除（已关联/用户决定不删）；
  /// 4 其余 manifest/io.github 本地线索候选，之后走
  /// 后端与搜索召回。已确认/跳过/解除/安装记录不覆盖。
  void _applyLocalRecognition() {
    // 识别单开关关：本地识别不自动关联（旧实现第 4 步
    // manifest 线索不受开关约束，关了仍写 auto/pending）。
    // 已有关联保留不删，开开关时再跑。
    if (!settings.appRecognition) return;
    var changed = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final app in installedApps) {
      if (app.packageName == selfPackage) continue;
      if (settings.skipSystemApps && app.isSystemApp) continue;
      if (installRecords.containsKey(app.packageName) ||
          pendingInstalls.containsKey(app.packageName)) {
        continue;
      }
      final record = matches[app.packageName];
      if (record?.status == 'confirmed' ||
          record?.status == 'skipped' ||
          record?.status == 'unlinked' ||
          record?.status == 'auto') {
        continue;
      }
      // Windows 隔离：安卓包名识别库/闭源名单不得作为
      // Windows 已装判定依据（packageName 是注册表/快捷方式
      // 身份，包名库永不命中且会误导）；只作仓库关联参考时
      // 须走名称/发布者搜索召回（recognizeInstalled）。
      if (Platform.isWindows) continue;
      // 第 1 步：开源库精确命中（单开关开才用库匹配）。
      if (settings.appRecognition && _recognitionDb.hasHit(app.packageName)) {
        final result = recognitionDbVerdict(_recognitionDb, app);
        final top = result.candidates.first;
        if (record?.status == result.verdict &&
            record?.fullName == top.fullName) {
          continue;
        }
        matches[app.packageName] = MatchRecord(
          packageName: app.packageName,
          status: result.verdict,
          fullName: top.fullName,
          confidence: top.confidence,
          candidates: result.candidates,
          time: record?.time ?? now,
        );
        changed = true;
        continue;
      }
      // 第 2/3 步：闭源精确/前缀屏蔽，存量待确认/未识别
      // 记录清除，不再进后端与搜索召回（隐藏由列表判定）。
      if (isClosedBlockedPackage(app.packageName)) {
        if (record != null &&
            (record.status == 'pending' || record.status == 'none')) {
          matches.remove(app.packageName);
          changed = true;
        }
        continue;
      }
      // 第 4 步前置：manifest/io.github 本地线索。
      final local = localRecognitionCandidates(app);
      if (local.isEmpty) continue;
      final merged = mergeCandidates(app, [
        ...?record?.candidates,
        ...local,
      ]).take(8).toList();
      final verdict = verdictFor(
        app,
        merged,
        versionNameAutoAssociate: settings.versionNameAutoAssociate,
      );
      if (verdict == 'none') continue;
      if (record?.status == verdict &&
          record?.fullName == merged.first.fullName) {
        continue;
      }
      matches[app.packageName] = MatchRecord(
        packageName: app.packageName,
        status: verdict,
        fullName: merged.first.fullName,
        confidence: adjustedConfidence(app, merged.first),
        candidates: merged,
        time: record?.time ?? now,
      );
      changed = true;
    }
    if (changed) {
      _saveMatches();
      _bumpInstalledRevision();
    }
  }

  /// 应用识别单开关切换：即时生效不需重启。开=立即跑
  /// 本地离线识别，已同意外发时再跑一轮后端识别；关=
  /// 停新识别（在飞批次跑完即停），已关联不删除。
  /// [consentGranted] 为 UI 同意弹窗确认结果，未同意
  /// 只开本地部分。
  Future<void> setAppRecognition(
    bool enabled, {
    bool consentGranted = false,
  }) async {
    updateSettings((s) {
      s.appRecognition = enabled;
      if (enabled && consentGranted) s.autoRecognizeConsent = true;
    });
    if (enabled) {
      _recognitionDb = await loadRecognitionDb();
      _applyLocalRecognition();
      notifyListeners();
      if (settings.autoRecognizeConsent) {
        await recognizeInstalled(force: false);
      }
    } else {
      notifyListeners();
    }
  }

  /// 旧入口兼容：转单开关。
  Future<void> setLocalRecognitionDb(bool enabled) =>
      setAppRecognition(enabled);

  /// 已装列表变化检测卸载：上次在、这次不在且有安装关联
  /// 记录的包记卸载记录（强负分在 settings 内）；首读
  /// previous 为空不误报，重复刷新不重复记（关联记录
  /// 保留但以最近一条卸载记录去重）。
  void _detectUninstalls(
    List<InstalledApp> previous,
    List<InstalledApp> current,
  ) {
    if (previous.isEmpty) return;
    final nowPkgs = {for (final a in current) a.packageName};
    var changed = false;
    for (final app in previous) {
      if (nowPkgs.contains(app.packageName)) continue;
      final fullName = installRecords[app.packageName]?.fullName;
      if (fullName == null || fullName.isEmpty) continue;
      // 去重：最近一条卸载记录新于最近一条安装记录才算
      // 已记过本次卸载；重装后再次卸载可再记。
      DateTime? latestOf(List<String> records, bool install) {
        for (final r in records) {
          final parts = r.split('|');
          final app = install
              ? (parts.length > 1 ? parts[1] : '')
              : parts.skip(1).join('|');
          if (app == fullName) return DateTime.tryParse(parts.first);
        }
        return null;
      }

      final lastUninstall = latestOf(settings.uninstallRecords, false);
      final lastInstall = latestOf(settings.installRecords, true);
      if (lastUninstall != null &&
          (lastInstall == null || lastUninstall.isAfter(lastInstall))) {
        continue;
      }
      settings.addUninstallRecord(fullName);
      // 卸载带该软件类别进画像，只动自己类别（修旧全话题减分）。
      recoEventByFullName(fullName, RecoEventType.uninstall);
      changed = true;
    }
    if (changed) updateSettings((_) {});
  }

  // ---- 推荐算法 v2.2（v2.1 核心+v2.2 增量，画像只存本机） ----
  RecoProfile? _recoProfile;

  /// v2.2 事件账本：入账去重（重复上报/备份恢复/乱序不重复
  /// 加分），随画像同键落盘 'eventLedger'；旧数据无此键时
  /// 空账本起步，画像其余字段原样保留不丢。
  RecoEventLedger? _recoLedger;
  String _lastSearchIntentQuery = '';
  Timer? _recoPersistTimer;

  /// 排序理由标签（fullName 小写 -> ScoredReco.reasons），
  /// 首页/相关推荐卡片直接展示，不自编套话。
  final Map<String, List<String>> recoReasons = {};

  /// README 截图 URL 缓存（fullName 小写 -> URL 列表），
  /// 推荐卡预加载填充，缺失时卡片用已有字段补位。
  final Map<String, List<String>> recoScreenshots = {};
  final Set<String> _recoPrefetching = {};

  /// rankReco 结果缓存：发现页 _body 每次 build 全量评分
  /// （含 recoRememberRepo 逐条 toJson、recoItemFor 逐条
  /// 关联查询）是滚动/全局卡顿主因。输入（条目集合哈希/
  /// 画像版本/设置键/已装修订/surface/seed）不变且未过
  /// TTL 时直接回缓存，不重算不重记。
  int _recoProfileVersion = 0;
  String _rankCacheKey = '';
  List<Repo>? _rankCacheResult;
  DateTime? _rankCacheAt;
  static const _rankCacheTtl = Duration(seconds: 60);

  /// 性能回归计数：真计算次数（缓存命中不增）。
  @visibleForTesting
  int debugRankComputeCount = 0;

  bool get recoV2Active =>
      settings.recommendV2Enabled && settings.personalizedRecommend;

  /// 画像懒加载：recommendProfileV2 落盘恢复（旧权重不迁移，
  /// 有全话题污染）；pausedLearning/metrics 与画像同键保存。
  RecoProfile get recoProfile {
    final existing = _recoProfile;
    if (existing != null) return existing;
    final profile = RecoProfile();
    final stored = settings.recommendProfileV2;
    if (stored.isNotEmpty) {
      try {
        profile.loadMap(stored);
      } catch (_) {
        // 画像损坏不阻断使用：冷启动重建，不清其他设置。
      }
      profile.pausedLearning = stored['pausedLearning'] == true;
      final ledger = stored['eventLedger'];
      if (ledger is Map) {
        try {
          _recoLedger = RecoEventLedger.fromMap({
            for (final e in ledger.entries) '${e.key}': e.value,
          });
        } catch (_) {
          _recoLedger = RecoEventLedger();
        }
      }
      final metrics = stored['metrics'];
      if (metrics is Map) {
        int m(String k) => (metrics[k] as num?)?.toInt() ?? 0;
        profile.metrics
          ..impressions = m('impressions')
          ..clicks = m('clicks')
          ..downloads = m('downloads')
          ..installs = m('installs')
          ..retained7 = m('retained7')
          ..secUninstalls = m('secUninstalls')
          ..exploreImpressions = m('exploreImpressions')
          ..exploreClicks = m('exploreClicks')
          ..sameCategoryImpressions = m('sameCategoryImpressions');
      }
    }
    profile.usagePermissionGranted = false;
    _recoProfile = profile;
    return profile;
  }

  RecoEventLedger get recoLedger {
    // 触发画像懒加载以恢复落盘账本（旧数据无键则空账本）。
    recoProfile;
    return _recoLedger ??= RecoEventLedger();
  }

  /// 账本落盘裁剪：确定性 ID（留存/搜索意图/深浏览，跨重启
  /// 去重靠它）全留；普通事件 ID 只留最近 6000 条防无限膨胀。
  Map<String, Object?> _ledgerMapForPersist() {
    final map = recoLedger.toMap();
    final ids = (map['seenIds'] as List).cast<String>();
    bool deterministic(String id) =>
        id.startsWith('retained7|') ||
        id.startsWith('searchIntent|') ||
        id.startsWith('deepBrowse|');
    final keep = ids.where(deterministic).toList();
    final rest = ids.where((id) => !deterministic(id)).toList();
    final trimmed = rest.length > 6000
        ? rest.sublist(rest.length - 6000)
        : rest;
    return {
      ...map,
      'seenIds': [...keep, ...trimmed],
    };
  }

  void _persistRecoProfile({bool immediate = false}) {
    void write() {
      final profile = recoProfile;
      settings.recommendProfileV2 = {
        ...profile.toMap(),
        'pausedLearning': profile.pausedLearning,
        'metrics': profile.metrics.toMap(),
        'eventLedger': _ledgerMapForPersist(),
      };
      updateSettings((_) {});
    }

    if (immediate) {
      _recoPersistTimer?.cancel();
      write();
    } else {
      // 弱信号（曝光/停留）合并落盘，防每卡写盘卡顿；
      // 强信号与设置变更走 immediate。
      _recoPersistTimer?.cancel();
      _recoPersistTimer = Timer(const Duration(seconds: 2), write);
    }
  }

  /// 记住仓库字段供安装/卸载/使用事件带类别（上限 300）。
  void recoRememberRepo(Repo repo) {
    if (!repo.fullName.contains('/')) return;
    final key = repo.fullName.toLowerCase();
    settings.recoRepoCache.remove(key);
    settings.recoRepoCache[key] = repo.toJson();
    while (settings.recoRepoCache.length > 300) {
      settings.recoRepoCache.remove(settings.recoRepoCache.keys.first);
    }
  }

  Repo? recoKnownRepo(String fullName) {
    final key = fullName.toLowerCase();
    for (final repo in favorites.values) {
      if (repo.fullName.toLowerCase() == key) return repo;
    }
    final cached = settings.recoRepoCache[key];
    if (cached is Map) {
      return Repo.fromCacheJson({
        for (final e in cached.entries) '${e.key}': e.value,
      });
    }
    if (fullName.contains('/')) {
      final parts = fullName.split('/');
      return Repo(
        name: parts.sublist(1).join('/'),
        fullName: fullName,
        ownerLogin: parts.first,
      );
    }
    return null;
  }

  /// 资产提示落盘：大小/架构/包名从 Release 资产解析后记住，
  /// 后续排序大包降权/架构适配有真实数据。
  void recoRememberAssets(Repo repo, Iterable<ReleaseAsset> assets) {
    final size = apkSizeFromAssets(assets);
    final archs = architecturesFromAssetNames(assets.map((a) => a.name));
    if (size == null && archs.isEmpty) return;
    final key = repo.fullName.toLowerCase();
    final pkg = linkedAppForRepo(repo.fullName)?.packageName ?? '';
    settings.recoAssetHints[key] = '${size ?? 0}|${archs.join(',')}|$pkg';
    recoRememberRepo(repo);
  }

  RecoItem recoItemFor(Repo repo) {
    var size = 0;
    var archs = const <String>{};
    var pkg = linkedAppForRepo(repo.fullName)?.packageName ?? '';
    final hint = settings.recoAssetHints[repo.fullName.toLowerCase()];
    if (hint != null) {
      final parts = hint.split('|');
      if (parts.isNotEmpty) size = int.tryParse(parts[0]) ?? 0;
      if (parts.length > 1 && parts[1].isNotEmpty) {
        archs = parts[1].split(',').toSet();
      }
      if (pkg.isEmpty && parts.length > 2) pkg = parts[2];
    }
    if (pkg.isEmpty) {
      for (final e in installRecords.entries) {
        if (e.value.fullName.toLowerCase() == repo.fullName.toLowerCase()) {
          pkg = e.key;
          break;
        }
      }
    }
    return recoItemOf(
      repo,
      packageName: pkg,
      sizeBytes: size > 0 ? size : null,
      architectures: archs,
      fetchedAt: DateTime.now(),
    );
  }

  /// 已装集合同步进画像（启动/排序前）：只增改不擅自删
  /// （卸载走事件带类别处理）。使用情况统计已删除。
  void _syncRecoInstalled() {
    final profile = recoProfile;
    final now = DateTime.now();
    for (final app in installedApps) {
      final fullName = linkedFullName(app);
      if (fullName == null) continue;
      final repo = recoKnownRepo(fullName);
      if (repo == null) continue;
      final item = recoItemFor(repo);
      final existing = profile.installed[item.key];
      if (existing == null) {
        final record = installRecords[app.packageName];
        profile.installed[item.key] = InstalledState(
          item: item,
          installedAt: record != null && record.time > 0
              ? DateTime.fromMillisecondsSinceEpoch(record.time)
              : app.lastUpdateTime > 0
              ? DateTime.fromMillisecondsSinceEpoch(app.lastUpdateTime)
              : now,
        );
      } else {}
    }
    // 画像星标只认当前身份可见收藏，其它账号星标不串画像。
    for (final repo in visibleFavorites) {
      profile.starred.add(repo.fullName.toLowerCase());
    }
  }

  /// 埋点统一入口：v2 关或个性化关时停记录（保留数据）；
  /// 暂停学习不入账。事件先过 v2.2 账本去重，重复（同
  /// eventId/同刻重复上报）不重复加分，返回是否真入账。
  bool recoEvent(
    Repo repo,
    RecoEventType type, {
    int dwellMs = 0,
    bool scrolled = false,
    int usageMinutes = 0,
    RecoNotInterestedReason reason = RecoNotInterestedReason.generic,
    bool isExplore = false,
    int? position,
    double? visibleRatio,
    String eventId = '',
    String hideTopicKey = '',
  }) {
    if (!recoV2Active) return false;
    if (recoProfile.pausedLearning) return false;
    recoRememberRepo(repo);
    final event = RecoEvent(
      type,
      recoItemFor(repo),
      at: DateTime.now(),
      dwellMs: dwellMs,
      scrolled: scrolled,
      usageMinutes: usageMinutes,
      notInterestedReason: reason,
      isExplore: isExplore,
      position: position,
      visibleRatio: visibleRatio,
      eventId: eventId,
      hideTopicKey: hideTopicKey,
    );
    if (!recoLedger.tryRecord(event, now: event.at)) return false;
    recoProfile.applyEvent(event);
    const strong = {
      RecoEventType.downloadComplete,
      RecoEventType.installSuccess,
      RecoEventType.installFail,
      RecoEventType.uninstall,
      RecoEventType.reinstall,
      RecoEventType.star,
      RecoEventType.unstar,
      RecoEventType.notInterested,
      RecoEventType.share,
      RecoEventType.hideAuthor,
      RecoEventType.hideTopic,
      RecoEventType.retained7Days,
    };
    _recoProfileVersion++;
    _persistRecoProfile(immediate: strong.contains(type));
    return true;
  }

  /// 已看标记（刷项目/相关推荐翻过即记）：写 recommendSeen
  /// 并合并落盘，下次打开未看优先、不再重复同一批。此前
  /// 该名单从不写入，是推荐每次重复的根因之一。暂停学习
  /// 时不记（无痕口径一致）。
  void recoMarkSeen(Repo repo) {
    if (recoProfile.pausedLearning) return;
    final before = settings.recommendSeen.length;
    settings.recommendSeen = appendRecommendSeen(
      settings.recommendSeen,
      repo.fullName,
    );
    if (settings.recommendSeen.length == before &&
        settings.recommendSeen.lastOrNull == repo.fullName.toLowerCase()) {
      return;
    }
    _recoProfileVersion++;
    _persistRecoProfile();
  }

  /// 已看键集：已看名单 + 近 7 天有有效曝光的仓库。
  Set<String> get recoSeenKeys {
    final now = DateTime.now();
    return {
      for (final e in settings.recommendSeen) e.toLowerCase(),
      for (final key in settings.recoRepoCache.keys)
        if (recoProfile.impressionCount(key, now) > 0) key.toLowerCase(),
    };
  }

  /// 搜索意图埋点：搜到类别词（音乐/浏览器/video-player 等）
  /// 才记，填 sessionSearchCategories 解除同类满足压制并
  /// 进短期权重；普通软件名不命中不记。同词重复搜不重复
  /// 入账（账本按类别+小时去重）。会话结束（清词/进程
  /// 重启）clear，见 recoClearSessionSearch；不落盘。
  void recoSearchIntent(String query, {String topic = ''}) {
    if (!recoV2Active || recoProfile.pausedLearning) return;
    final cats = <String>{
      ...searchCategoriesForQuery(query),
      if (topic.isNotEmpty) ...searchCategoriesForQuery(topic),
    };
    if (cats.isEmpty) return;
    final key = '${query.trim().toLowerCase()}|${topic.toLowerCase()}';
    if (key == _lastSearchIntentQuery) return;
    _lastSearchIntentQuery = key;
    final now = DateTime.now();
    final hour = '${now.year}-${now.month}-${now.day}-${now.hour}';
    final sorted = cats.toList()..sort();
    // 合成条目只带类别话题：applyEvent 把其类别填进
    // sessionSearchCategories 并记短期小分，不冒充真实仓库。
    final synthetic = Repo(
      name: 'intent',
      fullName: 'search/intent',
      ownerLogin: 'search',
      topics: sorted,
    );
    recoEvent(
      synthetic,
      RecoEventType.searchIntent,
      eventId: 'searchIntent|${sorted.join(',')}|$hour',
    );
    // 账本去重挡下重复入账时会话类别仍要生效（本会话内
    // 第二次搜同类），直接补填不重复加分。
    recoProfile.sessionSearchCategories.addAll(cats);
    _recoProfileVersion++;
  }

  /// 搜索会话结束：清会话搜索类别（清词时调用；进程重启
  /// 本就不落盘自动清）。
  void recoClearSessionSearch() {
    _lastSearchIntentQuery = '';
    if (recoProfile.sessionSearchCategories.isEmpty) return;
    recoProfile.clearSessionSearch();
    _recoProfileVersion++;
  }

  /// 深浏览埋点：看说明文档/截图/版本更新内容等。同一
  /// 仓库每天只记一次（账本确定性 ID 去重），防连点刷分。
  void recoDeepBrowse(Repo repo) {
    final now = DateTime.now();
    recoEvent(
      repo,
      RecoEventType.deepBrowse,
      eventId:
          'deepBrowse|${repo.fullName.toLowerCase()}|'
          '${now.year}-${now.month}-${now.day}',
    );
  }

  /// 隐藏作者/话题（不感兴趣菜单入口）：已隐藏不重复入账。
  bool recoHideAuthor(Repo repo) {
    final owner = (repo.ownerLogin.isNotEmpty ? repo.ownerLogin : repo.owner)
        .toLowerCase();
    if (owner.isEmpty || recoProfile.hiddenAuthors.contains(owner)) {
      return false;
    }
    return recoEvent(repo, RecoEventType.hideAuthor);
  }

  bool recoHideTopic(Repo repo) {
    final cats = categoryKeysOf(recoItemFor(repo));
    if (cats.isEmpty) return false;
    final key = cats.first;
    if (recoProfile.hiddenTopics.contains(key)) return false;
    return recoEvent(repo, RecoEventType.hideTopic, hideTopicKey: key);
  }

  /// 设置页撤销隐藏：移出隐藏集即恢复推荐（历史负权重
  /// 随时间衰减，不假装没发生过）；立即落盘。
  void recoUnhideAuthor(String author) {
    if (!recoProfile.hiddenAuthors.remove(author.toLowerCase())) return;
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  void recoUnhideTopic(String topic) {
    if (!recoProfile.hiddenTopics.remove(topic)) return;
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  /// 不感兴趣撤销快照（78）：操作前深拷贝画像+账本，
  /// 撤销时整表恢复——权重、隐藏集、已记事件一并回退，
  /// 不假装只移出隐藏集就算撤销。会话搜索类别/暂停
  /// 状态不落盘，恢复时从当前画像带回不丢。
  Map<String, Object?> recoUndoSnapshot() {
    final profile = recoProfile;
    return {
      'profile': jsonDecode(jsonEncode(profile.toMap())),
      'pausedLearning': profile.pausedLearning,
      'metrics': profile.metrics.toMap(),
      'ledger': jsonDecode(jsonEncode(recoLedger.toMap())),
      'sessionSearchCategories': profile.sessionSearchCategories.toList(),
    };
  }

  void recoRestoreSnapshot(Map<String, Object?> snapshot) {
    final stored = snapshot['profile'];
    if (stored is! Map) return;
    final profile = RecoProfile();
    try {
      profile.loadMap({for (final e in stored.entries) '${e.key}': e.value});
    } catch (_) {
      return;
    }
    profile.pausedLearning = snapshot['pausedLearning'] == true;
    final session = snapshot['sessionSearchCategories'];
    if (session is List) {
      profile.sessionSearchCategories.addAll(session.map((e) => '$e'));
    }
    final metrics = snapshot['metrics'];
    if (metrics is Map) {
      int m(String k) => (metrics[k] as num?)?.toInt() ?? 0;
      profile.metrics
        ..impressions = m('impressions')
        ..clicks = m('clicks')
        ..downloads = m('downloads')
        ..installs = m('installs')
        ..retained7 = m('retained7')
        ..secUninstalls = m('secUninstalls')
        ..exploreImpressions = m('exploreImpressions')
        ..exploreClicks = m('exploreClicks')
        ..sameCategoryImpressions = m('sameCategoryImpressions');
    }
    final ledger = snapshot['ledger'];
    if (ledger is Map) {
      try {
        _recoLedger = RecoEventLedger.fromMap({
          for (final e in ledger.entries) '${e.key}': e.value,
        });
      } catch (_) {}
    }
    _recoProfile = profile;
    // installed/starred 不序列化，按当前已装/收藏重建。
    _syncRecoInstalled();
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  /// 留存 7 天检查（启动/回前台刷新已装后调用）：已装满
  /// 7 天仍在装的关联软件记 retained7Days。安装时刻优先
  /// 本软件安装记录，其次系统最近更新时间（保守下限）；
  /// 两者都没有不猜。账本确定性 ID 保证每段安装只记
  /// 一次，卸载重装新时刻可再记。
  void recoCheckRetained7Days() {
    if (!recoV2Active) return;
    final now = DateTime.now();
    for (final app in installedApps) {
      final fullName = linkedFullName(app);
      if (fullName == null) continue;
      final record = installRecords[app.packageName];
      final installedMs =
          (record != null &&
              record.time > 0 &&
              record.fullName.toLowerCase() == fullName.toLowerCase())
          ? record.time
          : app.lastUpdateTime;
      if (installedMs <= 0) continue;
      final age = now.difference(
        DateTime.fromMillisecondsSinceEpoch(installedMs),
      );
      if (age.inDays < 7) continue;
      final repo = recoKnownRepo(fullName);
      if (repo == null) continue;
      recoEvent(
        repo,
        RecoEventType.retained7Days,
        eventId: 'retained7|${fullName.toLowerCase()}|$installedMs',
      );
    }
  }

  void recoEventByFullName(
    String fullName,
    RecoEventType type, {
    int usageMinutes = 0,
  }) {
    final repo = recoKnownRepo(fullName);
    if (repo != null) {
      recoEvent(repo, type, usageMinutes: usageMinutes);
    }
  }

  /// 首页精选/相关推荐排序：v2 开走新算法（surface 区分，
  /// 理由标签回填 recoReasons），关走旧 recommendation.dart。
  /// 搜索/类别不调用本入口压制（保持原顺序/原排序）。
  List<Repo> rankReco(
    List<Repo> items, {
    required RecoSurface surface,
    Repo? seed,
  }) {
    // 入口去重（大小写不敏感保序）：刷项目种子来自多
    // 分类缓存必重复，相关推荐多路召回也重叠，重复卡
    // 不进评分/展示。
    final seenKeys = <String>{};
    items = [
      for (final r in items)
        if (seenKeys.add(r.fullName.toLowerCase())) r,
    ];
    final cacheKey =
        '${Object.hashAll(items.map((r) => r.fullName.toLowerCase()))}'
        '|${items.length}|$surface|${seed?.fullName.toLowerCase() ?? ''}'
        '|v2=${settings.recommendV2Enabled}'
        '|pers=${settings.personalizedRecommend}'
        '|profile=$_recoProfileVersion'
        '|installed=${installedRevision.value}'
        '|fav=${favorites.length}|weak=$networkMeteredOrWeak'
        '|weights=${settings.recommendTopicWeights.length}'
        '|seen=${settings.recommendSeen.length}';
    final cached = _rankCacheResult;
    final cachedAt = _rankCacheAt;
    if (cached != null &&
        _rankCacheKey == cacheKey &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _rankCacheTtl) {
      return cached;
    }
    debugRankComputeCount++;
    final List<Repo> result;
    if (!settings.recommendV2Enabled) {
      result = rankRecommended(
        items,
        weights: settings.recommendTopicWeights,
        seen: settings.recommendSeen.toSet(),
        personalized: settings.personalizedRecommend,
      );
    } else {
      _syncRecoInstalled();
      for (final repo in items) {
        recoRememberRepo(repo);
      }
      final byKey = {for (final r in items) r.fullName.toLowerCase(): r};
      final rankedV21 = rankRecommendations(
        [for (final r in items) recoItemFor(r)],
        profile: recoProfile,
        now: DateTime.now(),
        personalized: settings.personalizedRecommend,
        surface: surface,
        seedItem: seed == null ? null : recoItemFor(seed),
        sessionContext: surface == RecoSurface.related
            ? RecoSessionContext.related
            : RecoSessionContext.normal,
        device: RecoDeviceContext(
          network: networkMeteredOrWeak
              ? RecoNetworkType.mobile
              : RecoNetworkType.unknown,
        ),
        userFeatures: RecoUserFeatures(slowNetwork: networkMeteredOrWeak),
      );
      // v2.2 后处理：信任/生命周期/成本系数 + 近重复折叠；
      // preserveOrder 保 v2.1 探索穿插顺序，只改分与理由。
      final scored = applyV22Adjustments(
        rankedV21,
        now: DateTime.now(),
        device: RecoDeviceContext(
          network: networkMeteredOrWeak
              ? RecoNetworkType.mobile
              : RecoNetworkType.unknown,
        ),
        preserveOrder: true,
      );
      for (final s in scored) {
        putBounded(recoReasons, s.item.key, s.reasons, 400);
      }
      result = [
        for (final s in scored)
          if (byKey[s.item.key] != null) byKey[s.item.key]!,
      ];
    }
    _rankCacheKey = cacheKey;
    _rankCacheResult = result;
    _rankCacheAt = DateTime.now();
    return result;
  }

  /// 推荐卡预取同批：后续多张卡简介/理由预翻译 + README
  /// 截图解析预加载 + 最新版资产大小/架构补全；慢网降档，
  /// 与预翻译档位联动，失败静默不抢下载带宽。
  Future<void> recoPrefetchCards(List<Repo> repos) async {
    final plan = preloadPlan;
    if (!plan.enabled) return;
    final limit = pretranslateLimitForTier(plan.tier);
    final st = settings;
    if (st.pretranslateEnabled && st.autoTranslate) {
      final texts = <String>[
        for (final r in repos) ...[
          r.description,
          ...?recoReasons[r.fullName.toLowerCase()],
        ],
      ];
      Translator.instance.pretranslate(texts, limit: limit);
    }
    // 截图/资产只补前若干张（预加载档位联动，慢网已降档，
    // 统一上限封顶）。旧实现 20 张全并发各发 README+
    // releases 共约 40 请求抢带宽与主线程，现限并发
    // 且滚动中暂停启动新任务。
    final tierEnrich = switch (plan.tier) {
      1 => 2,
      2 => 6,
      3 => 12,
      _ => 20,
    };
    final enrichCount = tierEnrich.clamp(0, unifiedRecoEnrichCap);
    final jobs = <Future<void> Function()>[];
    for (final repo in repos.take(enrichCount)) {
      final key = repo.fullName.toLowerCase();
      if (!_recoPrefetching.add(key)) continue;
      jobs.add(() async {
        try {
          if (!settings.recoAssetHints.containsKey(key)) {
            final releases = await Api.instance.releases(
              repo.owner,
              repo.repoName,
            );
            if (releases.isNotEmpty) {
              recoRememberAssets(repo, releases.first.assets);
              // 资产提示（安装包大小）到达后通知卡片原地
              // 刷新补字段：此前只落盘不通知，刷项目卡
              // 停在无大小、相关推荐因缓存已有而显示，
              // 两边看起来字段不一致。
              notifyListeners();
            }
          }
        } catch (_) {
          // 预取失败静默：卡片用已有字段补位，下次再试。
        } finally {
          _recoPrefetching.remove(key);
        }
      });
    }
    await runLimited(
      jobs,
      concurrency: unifiedRecoPrefetchConcurrency,
      waitScroll: true,
    );
  }

  /// 画像设置操作（查看/暂停/清除/手动类型/单删类别）。
  void recoSetPaused(bool paused) {
    recoProfile.pausedLearning = paused;
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  void recoClearProfile() {
    recoProfile.clearAll();
    _recoLedger = RecoEventLedger();
    _lastSearchIntentQuery = '';
    _recoProfileVersion++;
    settings.recommendTopicWeights = {};
    settings.recommendSeen = [];
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  void recoSetManualType(String category, RecoCategoryUserType? type) {
    recoProfile.setManualCategoryType(category, type);
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  void recoDeleteCategory(String category) {
    recoProfile.deleteCategory(category);
    _recoProfileVersion++;
    _persistRecoProfile(immediate: true);
    notifyListeners();
  }

  Future<void> refreshInstalled() async {
    final previousInstalled = installedApps;
    final nativeApps = await PlatformBridge.instance.installedApps();
    // Windows 便携补漏：zip 便携/exe/msi/msix 下载安装记录
    // 合并进应用库（注册表/快捷方式原生优先去重），
    // 安卓包名记录不冒充 Windows 已装。
    installedApps = Platform.isWindows
        ? mergeWindowsInstalled(nativeApps, [
            for (final r in installRecords.values)
              if (r.packageName.startsWith('portable|') ||
                  r.packageName.startsWith('windows-'))
                InstalledApp(
                  label: r.fullName.split('/').last,
                  packageName: r.packageName,
                  versionName: r.versionName,
                  installerKind: 'windows-portable',
                  manifestHint: r.fullName,
                  lastUpdateTime: r.time,
                ),
            for (final e in downloadedPackages.entries)
              if (RegExp(r'\.(exe|msi|msix|appx|zip)$', caseSensitive: false)
                      .hasMatch(e.key) &&
                  '${e.value['repo'] ?? ''}'.contains('/'))
                InstalledApp(
                  label: '${e.value['repo']}'.split('/').last,
                  packageName: 'portable|${e.value['repo']}',
                  versionName: '${e.value['tag'] ?? ''}',
                  installerKind: 'windows-portable',
                  manifestHint: '${e.value['repo']}',
                  lastUpdateTime: e.value['time'] is num
                      ? (e.value['time'] as num).toInt()
                      : 0,
                ),
          ])
        : nativeApps;
    _detectUninstalls(previousInstalled, installedApps);
    installedLoaded = true;
    // 列表到手立即通知上屏（渐进加载）：识别库加载/关联/
    // 本地识别等后续步骤后台补，不再等全部做完才通知。
    _bumpInstalledRevision();
    notifyListeners();
    _recognitionDb = await loadRecognitionDb();
    _confirmPendingInstalls();
    await _associateFromDownloadedPackages();
    ensureSelfAssociation();
    _applyLocalRecognition();
    _reevaluatePendingMatches();
    _bumpInstalledRevision();
    // 启动/回前台：已装满 7 天仍在装记留存（账本去重，
    // 重复刷新不重复加分）。
    recoCheckRetained7Days();
    notifyListeners();
    if (settings.appRecognition && settings.autoRecognizeConsent) {
      await recognizeInstalled(force: false);
    }
  }

  /// 自动识别：分批 ≤25 发 external-match。
  /// force=false 只认没有记录的；force=true 手动重新识别
  /// （用户确认过的不动，解除过关联的重新试）。隐私开关关时不发送。
  Future<void> recognizeInstalled({
    required bool force,
    bool includeNone = false,
  }) async {
    if (!settings.appRecognition ||
        !settings.autoRecognizeConsent ||
        recognizing) {
      return;
    }
    // 并发 guard 提前到入口同步置位：旧实现 loadDb/
    // 选目标之后才置位，两次并发调用都穿过检查重复跑。
    recognizing = true;
    try {
      await _recognizeInstalledInner(force: force, includeNone: includeNone);
    } finally {
      recognizing = false;
      notifyListeners();
    }
  }

  Future<void> _recognizeInstalledInner({
    required bool force,
    bool includeNone = false,
  }) async {
    // 手动重新识别是明确重新关联意图：清自身解除墓碑后
    // 确定性认回（与解除弹窗「手动重新识别才会再试」一致）；
    // 自动识别（force=false）尊重墓碑不复活。
    if (force && matches[selfPackage]?.status == 'unlinked') {
      matches.remove(selfPackage);
    }
    ensureSelfAssociation();
    _recognitionDb = await loadRecognitionDb();
    _applyLocalRecognition();
    final targets =
        installedApps.where((app) {
            if (app.packageName == selfPackage) return false;
            // 判定顺序：开源库精确命中已由本地直达决定
            // （auto/pending），后端与搜索不覆盖；闭源
            // 精确/前缀屏蔽隐藏不再识别，不外发不搜索。
            if (hasOpenRecognitionHit(app.packageName)) return false;
            if (isClosedBlockedPackage(app.packageName)) return false;
            if (settings.skipSystemApps && app.isSystemApp) return false;
            // 安装即关联/待确认安装是确定性关联，识别不许覆盖。
            if (installRecords.containsKey(app.packageName)) return false;
            if (pendingInstalls.containsKey(app.packageName)) return false;
            final record = matches[app.packageName];
            // 不确认：自动识别不再反复弹；手动重新识别（force）允许重试。
            if (record?.status == 'skipped' && !force) return false;
            // 手动重识别不降级已有自动关联：auto 已关联
            // 不进目标，后端弱候选不覆盖成 pending/none。
            if (force) {
              return record?.status != 'confirmed' && record?.status != 'auto';
            }
            if (record == null) return true;
            // 缓存：已识别/待确认不重复请求；未识别分级重试
            // （github 包名/侧载 1 天，Play/系统 7 天）。
            return record.status == 'none' &&
                (includeNone ||
                    DateTime.now().millisecondsSinceEpoch - record.time >
                        noneRetryAfter(app).inMilliseconds);
          }).toList()
          // 最近安装/更新的优先识别（刚装完返回先认它）。
          ..sort((a, b) => b.lastUpdateTime.compareTo(a.lastUpdateTime));
    if (targets.isEmpty) return;
    recognizeError = null;
    notifyListeners();
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      // 后端没认出/候选太弱的应用收集起来走搜索引擎二轮召回，
      // 最近安装优先、单轮限量，防匿名配额被整表搜索烧光。
      final fallbackTargets = <InstalledApp>[];
      ApiException? backendError;
      var backendSucceeded = false;
      // 本轮候选补拉预算（靠前候选补星标/下载量/版本/资产名）：
      // 手动重新识别给足，自动识别克制，防整表烧匿名配额。
      var enrichBudget = force ? 36 : 18;
      bool tryConsumeEnrich() => enrichBudget-- > 0;
      for (var i = 0; i < targets.length; i += 25) {
        if (!settings.appRecognition) break; // 中途关开关立即停
        final batch = targets.skip(i).take(25).toList();
        var batchFailed = false;
        var result = <String, List<MatchCandidate>>{};
        // Windows 不走安卓包名后端识别（packageName 是注册表
        // 身份，后端按安卓包名匹配必然漏报/误报）：直接进
        // 名称/发布者搜索召回二轮。
        if (Platform.isWindows) {
          fallbackTargets.addAll(batch);
          continue;
        }
        try {
          try {
            result = await Api.instance.externalMatch(batch);
          } on ApiException catch (e) {
            if (!isRetryableLoadFailure(e)) rethrow;
            // 瞬时失败自动重试一次（退避 2s）；400 等确定性失败不重试。
            await Future<void>.delayed(const Duration(seconds: 2));
            result = await Api.instance.externalMatch(batch);
          }
          backendSucceeded = true;
        } on ApiException catch (e) {
          // 单批后端失败不拖垮整轮：这批转搜索引擎二轮召回，
          // 其余批次照常走后端；全失败才在最后如实报错。
          backendError = e;
          batchFailed = true;
        }
        // 先整批收集候选并有限并发补拉元信息，再逐个判定落盘：
        // 补出的历史版本/资产名在开关打开时可能触发版本+名称
        // 自动关联（默认关，关时只进待确认），
        // 补拉失败保留原候选按原置信度判定，不拖垮整批。
        final batchEntries = <(InstalledApp, List<MatchCandidate>)>[
          for (final app in batch)
            (app, rankCandidates(app, result[app.packageName] ?? const [])),
        ];
        await _enrichCandidateLists(batchEntries, tryConsume: tryConsumeEnrich);
        for (final (app, candidates) in batchEntries) {
          // 识别期间用户已确认/跳过/解除，或刚从仓库页安装
          // 直写了关联：不覆盖。
          final currentStatus = matches[app.packageName]?.status;
          if (currentStatus == 'confirmed' ||
              currentStatus == 'auto' ||
              currentStatus == 'skipped' ||
              currentStatus == 'unlinked' ||
              installRecords.containsKey(app.packageName) ||
              pendingInstalls.containsKey(app.packageName)) {
            continue;
          }
          // 后端整批失败且无候选：是「未知」不是「未识别」，
          // 不写 none 时间戳（旧实现失败也落盘，7 天不重试）。
          if (batchFailed && candidates.isEmpty) {
            fallbackTargets.add(app);
            continue;
          }
          final top = candidates.isEmpty ? null : candidates.first;
          final verdict = verdictFor(
            app,
            candidates,
            versionNameAutoAssociate: settings.versionNameAutoAssociate,
          );
          matches[app.packageName] = MatchRecord(
            packageName: app.packageName,
            status: verdict,
            fullName: verdict == 'none' ? '' : (top?.fullName ?? ''),
            confidence: top == null ? 0 : adjustedConfidence(app, top),
            candidates: candidates,
            time: now,
          );
          if (verdict == 'none' ||
              (verdict == 'pending' &&
                  top != null &&
                  adjustedConfidence(app, top) < 0.55)) {
            fallbackTargets.add(app);
          }
        }
        _saveMatches();
        _bumpInstalledRevision();
        notifyListeners();
      }
      var fallbackFound = 0;
      final fallbackCap = force ? 20 : 12;
      // 持久化轮转：上次二轮尝试越久越优先（从未尝试最优先），
      // 同档最近安装优先；尝试后落盘，下轮轮到别人。
      fallbackTargets.sort((a, b) {
        final byAttempt = (_recognitionFallbackAt[a.packageName] ?? 0)
            .compareTo(_recognitionFallbackAt[b.packageName] ?? 0);
        return byAttempt != 0
            ? byAttempt
            : b.lastUpdateTime.compareTo(a.lastUpdateTime);
      });
      for (final app in fallbackTargets.take(fallbackCap)) {
        _recognitionFallbackAt[app.packageName] =
            DateTime.now().millisecondsSinceEpoch;
        _writeJson('recognition_fallback.json', _recognitionFallbackAt);
        if (!settings.appRecognition) break;
        // 二轮召回期间刚安装直写关联的，不被搜索候选覆盖。
        if (matches[app.packageName]?.status == 'confirmed' ||
            matches[app.packageName]?.status == 'auto' ||
            matches[app.packageName]?.status == 'unlinked' ||
            installRecords.containsKey(app.packageName) ||
            pendingInstalls.containsKey(app.packageName)) {
          continue;
        }
        final searched = await _searchRecognitionCandidates(app);
        if (searched.isEmpty) continue;
        final merged = mergeCandidates(app, [
          ...?matches[app.packageName]?.candidates,
          ...searched,
        ]).take(8).toList();
        // 搜索候选已带星标/下载量/最新版，补历史版本/资产名后
        // 再判定：开关打开时版本+名称双相同可自动关联（默认关）。
        await _enrichCandidateLists([
          (app, merged),
        ], tryConsume: tryConsumeEnrich);
        final top = merged.first;
        final verdict = verdictFor(
          app,
          merged,
          versionNameAutoAssociate: settings.versionNameAutoAssociate,
        );
        if (verdict == 'none') continue;
        matches[app.packageName] = MatchRecord(
          packageName: app.packageName,
          status: verdict,
          fullName: top.fullName,
          confidence: adjustedConfidence(app, top),
          candidates: merged,
          time: now,
        );
        fallbackFound++;
        _saveMatches();
        _bumpInstalledRevision();
        notifyListeners();
      }
      if (backendError != null && !backendSucceeded && fallbackFound == 0) {
        recognizeError = tr(
          '识别失败：${backendError.message}，将自动重试',
          'Recognition failed: ${backendError.message}; will retry automatically',
        );
      }
      // 识别失败/二轮未轮完自动尝试：退避 30 秒→2 分→10 分，
      // 最多 3 次，不用用户下拉/点重新识别；成功清零。
      if (backendError != null || fallbackTargets.length > fallbackCap) {
        _scheduleRecognitionRetry();
      } else {
        _recognitionRetryAttempt = 0;
        _recognitionRetryTimer?.cancel();
      }
    } finally {
      // 识别回写后兜底自身关联（识别期间用户明确解除的墓碑
      // 由 ensureSelfAssociation 内部尊重，不复活）；识别改了
      // 关联的，旧仓库更新条目修剪，角标不残留。
      ensureSelfAssociation();
      _pruneStaleUpdateCache();
    }
  }

  void _scheduleRecognitionRetry() {
    if (_recognitionRetryAttempt >= 3) return;
    _recognitionRetryTimer?.cancel();
    final delay = switch (_recognitionRetryAttempt) {
      0 => const Duration(seconds: 30),
      1 => const Duration(minutes: 2),
      _ => const Duration(minutes: 10),
    };
    _recognitionRetryAttempt++;
    _recognitionRetryTimer = Timer(delay, () {
      if (!settings.appRecognition || !settings.autoRecognizeConsent) return;
      recognizeInstalled(force: false, includeNone: true);
    });
  }

  /// 搜索引擎二轮召回：后端 external-match 没认出时，按软件名/
  /// 包名尾段/作者段多路走完整搜索链（后端索引→GitHub 直连→
  /// 镜像、翻译扩展、模糊排序），结果转候选合并。单路失败继续
  /// 下一路；找到强证据候选提前收工省配额。无强证据只进待确认。
  Future<List<MatchCandidate>> _searchRecognitionCandidates(
    InstalledApp app,
  ) async {
    final repos = <String, Repo>{};
    final readmeHits = <String>{};
    for (final query in recognitionSearchQueries(app)) {
      try {
        final items = await Api.instance.recognitionSearch(
          query,
          searchMirror: settings.mirrorEnabled && settings.searchMirrorAuto,
          preferredMirrorTemplate: settings.mirrorTemplate,
        );
        for (final repo in items) {
          repos.putIfAbsent(repo.fullName.toLowerCase(), () => repo);
          if (isReadmePackageQuery(query)) {
            readmeHits.add(repo.fullName.toLowerCase());
          }
        }
      } on ApiException {
        // 单路搜索失败继续下一路，不整单放弃。
        continue;
      }
      final ranked = rankRecognitionRepos(app, repos.values.toList());
      if (ranked.isNotEmpty &&
          hasStrongRecognitionEvidence(
            app,
            searchCandidate(
              app,
              ranked.first,
              packageInReadme: readmeHits.contains(
                ranked.first.fullName.toLowerCase(),
              ),
            ),
            versionNameAutoAssociate: settings.versionNameAutoAssociate,
          )) {
        break;
      }
    }
    final searched = rankRecognitionRepos(app, repos.values.toList())
        .map(
          (repo) => searchCandidate(
            app,
            repo,
            packageInReadme: readmeHits.contains(repo.fullName.toLowerCase()),
          ),
        )
        .where((c) => c.confidence >= 0.40)
        .take(8)
        .toList();
    // 本地候选（manifest/包名解析）一并合并，不依赖搜索成败；
    // 搜索无强证据时再查 fdroiddata 单包 YAML 在线补充。
    var extra = <MatchCandidate>[];
    final hasStrong = searched.any(
      (c) => hasStrongRecognitionEvidence(
        app,
        c,
        versionNameAutoAssociate: settings.versionNameAutoAssociate,
      ),
    );
    if (!hasStrong) {
      final yamlRepo = await Api.instance.fdroidYamlRepo(app.packageName);
      if (yamlRepo != null && yamlRepo.contains('/')) {
        extra = [
          MatchCandidate(
            owner: yamlRepo.split('/')[0],
            repo: yamlRepo.split('/')[1],
            confidence: 0.95,
            source: 'fdroidyaml',
          ),
        ];
      }
    }
    return mergeCandidates(app, [
      ...localRecognitionCandidates(app),
      ...extra,
      ...searched,
    ]).take(8).toList();
  }

  /// 不确认：跳过自动确认，状态持久化，之后可手动关联。
  /// GitApps 自身不认 skipped：跳过不是解除关联，自身永远
  /// 确定性关联自家仓库（已明确解除的墓碑保持不动）。
  void skipMatch(String packageName) {
    if (packageName == selfPackage) {
      ensureSelfAssociation();
      notifyListeners();
      return;
    }
    final old = matches[packageName];
    matches[packageName] = MatchRecord(
      packageName: packageName,
      status: 'skipped',
      fullName: old?.fullName ?? '',
      confidence: old?.confidence ?? 0,
      candidates: old?.candidates ?? const [],
      time: DateTime.now().millisecondsSinceEpoch,
    );
    // 跳过确认后不再关联的，旧更新条目一并清，角标不残留；
    // 仍有安装记录关联的保留（更新目标没变）。
    if (linkedFullNameForPackage(packageName) == null &&
        updateCache.remove(packageName) != null) {
      _saveUpdateCache();
    }
    _saveMatches();
    notifyListeners();
  }

  void confirmMatch(String packageName, MatchCandidate candidate) {
    // 自身只许确认自家仓库（解除墓碑后手动确认自家仓库即
    // 明确重新关联）；确认到别的仓库一律挡回确定性关联，
    // 不让旧候选列表/竞态把自身关联带偏。
    if (packageName == selfPackage &&
        candidate.fullName.toLowerCase() != selfRepo.toLowerCase()) {
      ensureSelfAssociation();
      notifyListeners();
      return;
    }
    if (matches[packageName]?.fullName != candidate.fullName) {
      updateCache.remove(packageName); // 改关联清旧更新缓存
      _saveUpdateCache();
    }
    matches[packageName] = MatchRecord(
      packageName: packageName,
      status: 'confirmed',
      fullName: candidate.fullName,
      confidence: candidate.confidence,
      candidates: matches[packageName]?.candidates ?? [candidate],
      time: DateTime.now().millisecondsSinceEpoch,
    );
    _saveMatches();
    // 自身确认自家仓库后补齐安装记录，两处口径一致。
    if (packageName == selfPackage) ensureSelfAssociation();
    notifyListeners();
  }

  /// 手动移除一条待确认安装记录（应用库垃圾桶）：连同
  /// 已下载安装包文件与已下载记录一起删——只删记录的话
  /// 下次点下载会复用旧包直接安装，用户以为卸载/删除
  /// 没成功。不卸载已装应用、不动关联。返回是否删掉包。
  Future<({bool deleted, String? error})> removePendingInstall(
    String packageName,
  ) async {
    final pending = pendingInstalls.remove(packageName);
    if (pending == null) return (deleted: false, error: null);
    var deleted = false;
    String? error;
    // 路径穿越校验：pending 记录来自落盘 JSON，assetName/
    // apkPath/已下载记录键都可能被改成 ../ 形式。此前只查
    // 字符串前缀，'$downloadDir/../../x' 前缀合格却删到
    // 目录外；文件名 '..' 也能拼出目录本身。先词法规范化
    // （消解 . 与 ..）再判是否仍在可信目录内，删除用
    // 规范化后的路径；裸文件名拒绝空/./../含分隔符。
    bool safeName(String n) =>
        n.isNotEmpty &&
        n != '.' &&
        n != '..' &&
        !n.contains('/') &&
        !n.contains('\\');
    String normalizePath(String p) {
      final s = p.replaceAll('\\', '/');
      final absolute = s.startsWith('/');
      final parts = <String>[];
      for (final seg in s.split('/')) {
        if (seg.isEmpty || seg == '.') continue;
        if (seg == '..') {
          if (parts.isNotEmpty && parts.last != '..') {
            parts.removeLast();
          } else if (!absolute) {
            parts.add(seg);
          }
        } else {
          parts.add(seg);
        }
      }
      return '${absolute ? '/' : ''}${parts.join('/')}';
    }

    final legacyDir = legacyPublicDownloadPath(downloadDir, '');
    final trustedRoots = [
      for (final r in [downloadDir, supportDir, ?legacyDir])
        if (normalizePath(r).isNotEmpty) normalizePath(r),
    ];
    String? trustedPath(String path) {
      final p = normalizePath(path);
      return trustedRoots.any((root) => p.startsWith('$root/')) ? p : null;
    }

    final names = <String>{
      if (pending.assetName.isNotEmpty) pending.assetName.split('/').last,
      if (pending.assetName.isNotEmpty) safeDownloadFileName(pending.assetName),
      if (pending.apkPath.isNotEmpty) pending.apkPath.split('/').last,
    }.where(safeName).toSet();
    final paths = <String>{
      if (pending.apkPath.isNotEmpty) pending.apkPath,
      for (final n in names) '$downloadDir/$n',
      for (final n in names)
        if (legacyPublicDownloadPath(downloadDir, n) != null)
          legacyPublicDownloadPath(downloadDir, n)!,
    };
    for (final rawPath in paths) {
      final path = trustedPath(rawPath);
      if (path == null) continue;
      for (final suffix in const ['', '.part', '.meta.json']) {
        final f = File('$path$suffix');
        try {
          if (f.existsSync()) {
            f.deleteSync();
            if (f.existsSync()) {
              error ??= tr('文件仍在：$path', 'File still exists: $path');
            } else if (suffix.isEmpty) {
              deleted = true;
            }
          }
        } catch (e) {
          error ??= '$e';
        }
      }
    }
    final stale = [
      for (final e in downloadedPackages.entries)
        if (names.contains(e.key) ||
            (e.value['repo'] == pending.fullName &&
                e.value['assetName'] == pending.assetName))
          e.key,
    ];
    for (final key in stale) {
      downloadedPackages.remove(key);
      deleted = true;
      // 记录键同样过穿越校验：键含 ../ 时只删记录、不碰
      // 下载目录外的文件。
      final path = trustedPath('$downloadDir/$key');
      if (path == null) continue;
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (e) {
        error ??= '$e';
      }
    }
    // 导出副本（公共 Downloads/GitApps / 自定义文件夹）一并真删，
    // 只删本地副本用户会看成没删掉。
    if (settings.downloadLocation != 'local') {
      for (final n in names) {
        final ok = await PlatformBridge.instance.deleteExportedFile(
          n,
          mode: settings.downloadLocation,
          treeUri: settings.downloadCustomTreeUri,
        );
        if (ok) deleted = true;
      }
    }
    _writeJson('downloaded_packages.json', downloadedPackages);
    _savePendingInstalls();
    notifyListeners();
    return (deleted: deleted, error: error);
  }

  /// 清除全部待确认安装记录（数据管理用）：只删记录并落盘，
  /// 不卸载应用、不删已下载包、不动关联。
  void clearPendingInstalls() {
    if (pendingInstalls.isEmpty) return;
    pendingInstalls.clear();
    _savePendingInstalls();
    notifyListeners();
  }

  void unlinkMatch(String packageName) {
    matches[packageName] = MatchRecord(
      packageName: packageName,
      status: 'unlinked',
      time: DateTime.now().millisecondsSinceEpoch,
    );
    installRecords.remove(packageName);
    pendingInstalls.remove(packageName);
    updateCache.remove(packageName);
    _savePendingInstalls();
    _saveMatches();
    _saveInstallRecords();
    _saveUpdateCache();
    notifyListeners();
  }

  /// 手动关联仓库↔已装应用（详情页关联/未识别粘贴链接共用同一存储）。
  /// 调用方须先经后端接口验证仓库存在，验证失败不许调用本方法假关联。
  void linkManually(String packageName, String fullName) {
    if (!fullName.contains('/')) return;
    // 自身只许手动关联自家仓库（解除墓碑后手动关联自家仓库
    // 即明确重新关联）；关联到别的仓库挡回确定性关联，
    // 调用方横幅须以 linkedFullNameForPackage 实际结果为准。
    if (packageName == selfPackage &&
        fullName.toLowerCase() != selfRepo.toLowerCase()) {
      ensureSelfAssociation();
      notifyListeners();
      return;
    }
    if (linkedFullNameForPackage(packageName) != fullName) {
      updateCache.remove(packageName); // 改关联清旧更新缓存
      _saveUpdateCache();
    }
    matches[packageName] = MatchRecord(
      packageName: packageName,
      status: 'confirmed',
      fullName: fullName,
      confidence: 1,
      time: DateTime.now().millisecondsSinceEpoch,
    );
    _saveMatches();
    if (packageName == selfPackage) ensureSelfAssociation();
    notifyListeners();
  }

  String? linkedFullNameForPackage(String packageName) {
    // 手动确认/关联优先于旧安装记录（改关联后更新目标
    // 必须跟着新仓库走，不被旧记录压过）；待确认安装是
    // 从仓库页发起安装的确定性意图，确认收录还没跑完
    // （系统/第三方安装器未返回、版本判定不可区分）也先认，
    // 搜索/详情/卡片立刻显示已安装，不等应用库识别。
    // 解除关联墓碑一律不认（见 directLinkedFullName）。
    final match = matches[packageName];
    return directLinkedFullName(
      isSelf: packageName == selfPackage,
      selfRepo: selfRepo,
      matchStatus: match?.status,
      matchFullName: match?.fullName,
      matchLinkedFullName: match?.linkedFullName,
      installRecordFullName: installRecords[packageName]?.fullName,
      pendingFullName: pendingInstalls[packageName]?.fullName,
    );
  }

  /// 安装即关联：从仓库页/卡片/应用库/浏览器等任何入口发起
  /// 安装已知仓库的包时，立刻把包名确定性关联到该仓库
  /// （confirmed + 安装记录落盘），完全不靠应用库识别——
  /// 假设识别认不出这个应用，搜索/详情/卡片照样显示已安装。
  /// 已安装显示仍以系统已装列表为准：取消安装且从未装过时
  /// 不会假报已安装；装的是旧版本时显示的也是真实已装版本。
  /// 用户此前解除过关联的，本次主动从仓库安装即明确重新关联。
  /// GitApps 自身只许关联自家仓库。
  void _directAssociateInstall({
    required String packageName,
    required String fullName,
    String tag = '',
    String versionName = '',
  }) {
    if (packageName.isEmpty || !fullName.contains('/')) return;
    if (packageName == selfPackage &&
        fullName.toLowerCase() != selfRepo.toLowerCase()) {
      ensureSelfAssociation();
      return;
    }
    // 已是同一确定性关联不重复落盘（刷新/轮询会反复走到这里）。
    final existingMatch = matches[packageName];
    final existingRecord = installRecords[packageName];
    if (existingMatch?.status == 'confirmed' &&
        existingMatch?.fullName.toLowerCase() == fullName.toLowerCase() &&
        existingRecord?.fullName.toLowerCase() == fullName.toLowerCase() &&
        (versionName.isEmpty || existingRecord?.versionName == versionName)) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final previous = linkedFullNameForPackage(packageName);
    if (previous != null &&
        previous.toLowerCase() != fullName.toLowerCase() &&
        updateCache.remove(packageName) != null) {
      _saveUpdateCache(); // 改关联清旧仓库更新缓存，角标不串仓
    }
    matches[packageName] = MatchRecord(
      packageName: packageName,
      status: 'confirmed',
      fullName: fullName,
      confidence: 1,
      candidates: matches[packageName]?.candidates ?? const [],
      time: now,
    );
    installRecords[packageName] = InstallRecord(
      packageName: packageName,
      fullName: fullName,
      versionName: versionName.isNotEmpty
          ? versionName
          : (installRecords[packageName]?.versionName ?? ''),
      tag: tag.isNotEmpty ? tag : (installRecords[packageName]?.tag ?? ''),
      time: now,
    );
    _saveMatches();
    _saveInstallRecords();
    _bumpInstalledRevision();
  }

  /// 记录一次从已知仓库发起的安装：只写待确认记录，
  /// 安装成功确认后才关联（失败不误关联同包名旧应用）。安装前快照取当前
  /// 已装列表，区分新装/更新/取消。
  void _recordInstallAssociation({
    required String packageName,
    required String fullName,
    required String tag,
    required String assetName,
    required String apkVersionName,
    required int apkVersionCode,
    String apkPath = '',
  }) {
    InstalledApp? before;
    for (final a in installedApps) {
      if (a.packageName == packageName) before = a;
    }
    pendingInstalls[packageName] = PendingInstall(
      packageName: packageName,
      fullName: fullName,
      tag: tag,
      assetName: assetName,
      apkVersionName: apkVersionName,
      apkVersionCode: apkVersionCode,
      beforeVersionName: before?.versionName ?? '',
      beforeVersionCode: before?.versionCode ?? 0,
      beforeLastUpdateTime: before?.lastUpdateTime ?? 0,
      time: DateTime.now().millisecondsSinceEpoch,
      apkPath: apkPath,
    );
    _savePendingInstalls();
    notifyListeners();
  }

  /// 已装关联索引缓存：fullName 小写 -> 已装应用。旧实现
  /// 每张卡 build 线性扫全部已装应用、installedRepoKeys
  /// 每次访问重建集合（隐藏已安装过滤里逐条访问即
  /// O(条目×已装)），是全局卡顿主因之一。索引按
  /// installedRevision+已装列表身份+关联表规模失效，
  /// 关联变更路径均递增 revision（见 _bumpInstalledRevision
  /// 调用点），同规模状态翻转另由 notifyListeners 清缓存。
  Map<String, InstalledApp>? _linkedIndex;
  String _linkedIndexKey = '';

  @override
  void notifyListeners() {
    _linkedIndex = null;
    super.notifyListeners();
  }

  Map<String, InstalledApp> get _linkedByRepo {
    final key =
        '${identityHashCode(installedApps)}|${installedRevision.value}'
        '|${matches.length}|${installRecords.length}|${pendingInstalls.length}';
    final cached = _linkedIndex;
    if (cached != null && _linkedIndexKey == key) return cached;
    final index = <String, InstalledApp>{};
    for (final app in installedApps) {
      final full = linkedFullName(app)?.toLowerCase();
      if (full != null) index.putIfAbsent(full, () => app);
    }
    _linkedIndex = index;
    _linkedIndexKey = key;
    return index;
  }

  /// 仓库当前关联的已装应用（无则 null，大小写不敏感）。
  InstalledApp? linkedAppForRepo(String fullName) =>
      _linkedByRepo[fullName.toLowerCase()];

  /// 已安装且已关联仓库的 fullName 小写集（首页/搜索页
  /// 隐藏已安装过滤与卡片已安装标记共用同一口径）。
  Set<String> get installedRepoKeys => _linkedByRepo.keys.toSet();

  bool isRepoInstalled(String fullName) =>
      installedRepoKeys.contains(fullName.toLowerCase());

  void clearRecognition() {
    // 只清自动识别结果；手动确认关联与解除关联墓碑保留，
    // 否则用户明确解除过的应用会被自动重新关联。
    matches.removeWhere(
      (_, r) => r.status != 'confirmed' && r.status != 'unlinked',
    );
    updateCache.clear();
    ensureSelfAssociation();
    _saveMatches();
    _saveUpdateCache();
    notifyListeners();
  }

  /// 检查全部已关联应用的更新：拉最新 Release、版本比较、按架构挑包。
  /// [force]=false 时 10 分钟 TTL 节流（回前台自动复查用）；
  /// 手动下拉/点检查走默认 force=true 立即联网。
  Future<void> checkAllUpdates({bool force = true}) async {
    if (checkingUpdates) return;
    if (!force &&
        _lastUpdateCheckAt != null &&
        DateTime.now().difference(_lastUpdateCheckAt!) <
            const Duration(minutes: 10)) {
      return;
    }
    // guard 提前到任何 await 之前：此前 checkingUpdates 在
    // 重读已装列表（await）之后才置 true，两次并发调用
    // （回前台自动+手动下拉）都能过 guard 重复全量检查、
    // 互相覆盖进度与失败名单。置位后全程 try/finally 复位，
    // 无可查对象提前 return/重读抛错都不把 guard 卡死。
    checkingUpdates = true;
    var successes = 0;
    try {
      // 先修剪失效条目：全部解除关联/卸载时也要清角标，
      // 不能因无可查对象直接返回留残留。检查失败的条目
      // 仍已装且关联一致，修剪不会误删、旧红点保留待重试。
      _pruneStaleUpdateCache();
      // 检查前重读 PackageManager（BUG-011）：已装快照
      // 可能已过期（外部更新/卸载后），用旧 versionName/
      // versionCode 判定会误报升旧版。批量只重读一次，
      // 单个 checkUpdate 不再逐个全量重读。
      final freshInstalled = await PlatformBridge.instance.installedApps();
      if (freshInstalled.isNotEmpty) {
        installedApps = freshInstalled;
      }
      final linked = installedApps
          .where((app) => linkedFullName(app) != null)
          .toList();
      if (linked.isEmpty) {
        return;
      }
      updateError = null;
      updateCheckFailures = const [];
      updateCheckProgress.value = (0, linked.length);
      notifyListeners();
      var failures = 0;
      final failureDetails =
          <({String packageName, String label, String reason})>[];
      try {
        // 有限并行（4 路）：逐个串行时每个应用后端+GitHub 兜底
        // 最长数十秒，应用多时检查像卡死；自身走自更新通道
        // 同步红点，不重复走普通仓库检查。
        var next = 0;
        DateTime? lastProgressNotify;
        Future<void> worker() async {
          while (next < linked.length) {
            final app = linked[next++];
            try {
              if (app.packageName == selfPackage) {
                // 自更新失败不抛错、回 (null, 错误文案) 且不更新
                // selfUpdateCheckedAt：据此判成败，不把全失败
                // 误记为查成（无 Release 时 checkedAt 会更新，
                // 算查成）。
                final checkedAtBefore = selfUpdateCheckedAt;
                final result = await _fetchLatestSelfRelease();
                if (result.$2 == null ||
                    selfUpdateCheckedAt != checkedAtBefore) {
                  successes++;
                } else {
                  failures++;
                  failureDetails.add((
                    packageName: app.packageName,
                    label: app.label,
                    reason: result.$2 ?? tr('检查失败', 'Check failed'),
                  ));
                }
              } else {
                await checkUpdate(app, rereadInstalled: false, batch: true);
                successes++;
              }
            } catch (e) {
              failures++;
              failureDetails.add((
                packageName: app.packageName,
                label: app.label,
                reason: '$e',
              ));
            }
            updateCheckProgress.value = (successes + failures, linked.length);
            // 增量结果节流通知：查完一个就让角标/列表更新，
            // 但 800ms 内合并，不逐个全页重建风暴。
            final notifyNow = DateTime.now();
            if (shouldNotifyThrottled(
              lastNotifiedAt: lastProgressNotify,
              now: notifyNow,
              interval: updateCheckNotifyInterval,
            )) {
              lastProgressNotify = notifyNow;
              notifyListeners();
            }
          }
        }

        await Future.wait([
          for (var i = 0; i < 4 && i < linked.length; i++) worker(),
        ]);
      } finally {
        // 全失败不记成功时间：至少一个查成才更新节流时间，
        // 否则断网一轮就把自动检查压住 10 分钟不重试。
        if (successes > 0) _lastUpdateCheckAt = DateTime.now();
      }
      updateCheckFailures = failureDetails;
      if (failures > 0) {
        final names = failureDetails
            .map((f) => '${f.label}（${f.reason}）')
            .join('、');
        updateError = tr(
          '$failures 个应用检查失败：$names，可点重试只查失败项',
          '$failures app checks failed: $names. Tap retry to recheck only these.',
        );
      }
      _saveUpdateCache();
    } finally {
      checkingUpdates = false;
      notifyListeners();
    }
  }

  /// 只重试上一轮失败的应用，不全量重查。
  Future<void> retryFailedUpdateChecks() async {
    final failed = updateCheckFailures.map((f) => f.packageName).toSet();
    if (failed.isEmpty || checkingUpdates) return;
    final targets = installedApps
        .where((a) => failed.contains(a.packageName))
        .toList();
    checkingUpdates = true;
    updateError = null;
    updateCheckProgress.value = (0, targets.length);
    notifyListeners();
    var done = 0;
    final stillFailed = <({String packageName, String label, String reason})>[];
    // try/finally 复位 guard：此前循环外任何抛错（进度通知
    // 监听器/落盘等）都会让 checkingUpdates 永远 true，
    // 之后所有检查与重试全被 guard 挡掉只能重启。
    try {
      for (final app in targets) {
        try {
          if (app.packageName == selfPackage) {
            final result = await _fetchLatestSelfRelease();
            if (result.$2 != null) {
              stillFailed.add((
                packageName: app.packageName,
                label: app.label,
                reason: result.$2!,
              ));
            }
          } else {
            await checkUpdate(app, rereadInstalled: false, batch: true);
          }
        } catch (e) {
          stillFailed.add((
            packageName: app.packageName,
            label: app.label,
            reason: '$e',
          ));
        }
        updateCheckProgress.value = (++done, targets.length);
      }
      updateCheckFailures = stillFailed;
      if (stillFailed.isNotEmpty) {
        updateError = tr(
          '${stillFailed.length} 个应用仍检查失败：${stillFailed.map((f) => '${f.label}（${f.reason}）').join('、')}',
          '${stillFailed.length} apps still failed: ${stillFailed.map((f) => '${f.label} (${f.reason})').join(', ')}',
        );
      }
      _saveUpdateCache();
    } finally {
      checkingUpdates = false;
      notifyListeners();
    }
  }

  /// 重读后台否决/待安装/基线记录（找茬 P1-7）：
  /// 后台服务可能在应用运行期间写入，检查更新与
  /// 更新意图下载前刷新；文件不存在/损坏保留旧
  /// 内存值，不把读失败当无否决记录放行重复下载。
  void _refreshBackgroundUpdateRecords() {
    try {
      final file = _file('background_update_vetoes.json');
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      backgroundUpdateRecords = {
        for (final e in decoded.entries)
          if (e.value is Map) '${e.key}': stringKeyMap(e.value),
      };
    } catch (_) {}
  }

  /// 后台记录里某一类（veto/awaiting/baseline）记录。
  Map<String, Object?>? _backgroundRecord(String packageName, String kind) {
    final entry = backgroundUpdateRecords[packageName]?[kind];
    return entry is Map ? stringKeyMap(entry) : null;
  }

  static int _recordInt(Map<String, Object?> r, String key) =>
      r[key] is num ? (r[key] as num).toInt() : 0;
  static String _recordStr(Map<String, Object?> r, String key) =>
      '${r[key] ?? ''}';

  /// 当前资产是否命中后台否决记录（找茬 P1-7）：
  /// 同一资产（digest 或仓库/tag/名/大小/
  /// updated_at/地址全同）且否决仍适用时返回记录，
  /// 调用方判已最新明示、不亮角标不重复下载；
  /// 新资产/digest 变化不命中，正常重试。
  Map<String, Object?>? backgroundVetoFor({
    required String packageName,
    required String fullName,
    required String tag,
    required ReleaseAsset asset,
    int installedVersionCode = 0,
  }) {
    final veto = _backgroundRecord(packageName, 'veto');
    if (veto == null) return null;
    final same = sameAssetIdentity(
      baselineFullName: _recordStr(veto, 'fullName'),
      baselineTag: _recordStr(veto, 'tag'),
      baselineAssetName: _recordStr(veto, 'assetName'),
      baselineDigest: _recordStr(veto, 'digest'),
      baselineSize: _recordInt(veto, 'size'),
      baselineUpdatedAt: _recordStr(veto, 'updatedAt'),
      baselineUrl: _recordStr(veto, 'url'),
      currentFullName: fullName,
      currentTag: tag,
      currentAssetName: asset.name,
      currentDigest: asset.digest,
      currentSize: asset.size,
      currentUpdatedAt: asset.updatedAt,
      currentUrl: asset.url,
    );
    if (!assetVetoApplies(
      sameAsset: same,
      vetoAssetVersionCode: _recordInt(veto, 'assetVersionCode'),
      vetoInstalledVersionCode: _recordInt(veto, 'installedVersionCode'),
      installedVersionCode: installedVersionCode,
    )) {
      return null;
    }
    return veto;
  }

  /// 当前资产与已装/上次记录的身份比对（找茬 P1-5）：
  /// 已下载记录（其包 versionCode 与已装一致，证明
  /// 已装的就是那份资产）→ 上次更新缓存（疑似热
  /// 修复复核标记跨检查保留、已装未变才认基线）→
  /// 后台基线记录。都无可比基线返回 unknown，
  /// 调用方明示本次无法确认同名重发并记录指纹。
  AssetIdentityChange assetChangeForCheck({
    required String packageName,
    required String fullName,
    required String tag,
    required ReleaseAsset asset,
    required String installedVersion,
    int installedVersionCode = 0,
  }) {
    bool sameRepo(String value) =>
        value.toLowerCase() == fullName.toLowerCase();
    // 已下载记录：包 versionCode 与已装一致才证明
    // 已装资产身份，资产已换即同名重发。
    for (final record in downloadedPackages.values) {
      if (!sameRepo(_recordStr(record, 'repo')) ||
          _recordStr(record, 'tag') != tag ||
          _recordStr(record, 'assetName') != asset.name) {
        continue;
      }
      final recordedPkg = _recordStr(record, 'packageName');
      if (recordedPkg.isNotEmpty && recordedPkg != packageName) continue;
      final recordVc = _recordInt(record, 'apkVersionCode');
      if (recordVc <= 0 ||
          installedVersionCode <= 0 ||
          recordVc != installedVersionCode) {
        continue;
      }
      final change = compareAssetIdentity(
        baselineDigest: _recordStr(record, 'digest'),
        currentDigest: asset.digest,
        baselineSize: _recordInt(record, 'size'),
        currentSize: asset.size,
        baselineUpdatedAt: _recordStr(record, 'assetUpdatedAt'),
        currentUpdatedAt: asset.updatedAt,
      );
      if (change != AssetIdentityChange.unknown) return change;
    }
    final prev = updateCache[packageName];
    if (prev != null &&
        sameRepo(prev.fullName) &&
        prev.latestTag == tag &&
        prev.assetName == asset.name) {
      // 疑似热修复已明示待复核且已装未变：缓存指纹
      // 已是新资产，比对会自证「未变更」，靠标记
      // 保留 changed 直到下载复核/已装变化。
      if (prev.verdict == VersionVerdict.newer &&
          prev.recheckStillApplies(
            installedVersion: installedVersion,
            installedVersionCode: installedVersionCode,
          ) &&
          compareVersionTags(tag, installedVersion) == 0) {
        return AssetIdentityChange.changed;
      }
      // 基线只在已装未变时代表已装资产；已装已换
      // 版本时旧指纹不作数，判 unknown 重新记录。
      final installedUnchanged =
          (prev.assetRecheckInstalledVersionCode <= 0 ||
              installedVersionCode <= 0 ||
              prev.assetRecheckInstalledVersionCode == installedVersionCode) &&
          (prev.assetRecheckInstalledVersion.isEmpty ||
              prev.assetRecheckInstalledVersion == installedVersion);
      if (installedUnchanged) {
        final change = compareAssetIdentity(
          baselineDigest: prev.assetDigest,
          currentDigest: asset.digest,
          baselineSize: prev.assetSize,
          currentSize: asset.size,
          baselineUpdatedAt: prev.assetUpdatedAt,
          currentUpdatedAt: asset.updatedAt,
        );
        if (change != AssetIdentityChange.unknown) return change;
      }
    }
    final baseline = _backgroundRecord(packageName, 'baseline');
    if (baseline != null &&
        sameRepo(_recordStr(baseline, 'fullName')) &&
        _recordStr(baseline, 'tag') == tag &&
        _recordStr(baseline, 'assetName') == asset.name) {
      final baselineInstalledVc = _recordInt(baseline, 'installedVersionCode');
      if (baselineInstalledVc <= 0 ||
          installedVersionCode <= 0 ||
          baselineInstalledVc == installedVersionCode) {
        final change = compareAssetIdentity(
          baselineDigest: _recordStr(baseline, 'digest'),
          currentDigest: asset.digest,
          baselineSize: _recordInt(baseline, 'size'),
          currentSize: asset.size,
          baselineUpdatedAt: _recordStr(baseline, 'updatedAt'),
          currentUpdatedAt: asset.updatedAt,
        );
        if (change != AssetIdentityChange.unknown) return change;
      }
    }
    return AssetIdentityChange.unknown;
  }

  /// 已知资产包真实 versionCode（0=未知）：待确认记录 →
  /// 已下载记录（新→旧）→ 更新缓存 → 后台否决/待安装
  /// 记录，逐级按仓库/tag/资产名/地址/大小/digest/
  /// updated_at 对证，资产已换（大小/digest/updated_at
  /// 变）的旧记录不冒充新资产版本。更新判定（找茬
  /// P1-7）与下载前防重复下载共用：解析过一次的包
  /// 不再靠 tag 猜，后台否决过的同一资产前台也不
  /// 重复下载。
  int knownAssetVersionCode({
    String packageName = '',
    required String fullName,
    required String tag,
    String assetName = '',
    String assetUrl = '',
    int assetSize = 0,
    String assetDigest = '',
    String assetUpdatedAt = '',
    int installedVersionCode = 0,
  }) {
    // 复核缓存优先：复核过的资产不二次复核，装后删包
    // 记录已清也直接用结论；digest/大小变未命中重验。
    final verified = lookupVerifiedAsset(
      verifiedAssets,
      url: assetUrl,
      digest: assetDigest,
      size: assetSize,
    );
    if (verified != null &&
        (packageName.isEmpty || verified.packageName == packageName)) {
      return verified.versionCode;
    }
    bool sameRepo(String? value) =>
        value != null && value.toLowerCase() == fullName.toLowerCase();
    // 待确认记录只有仓库/tag/资产名、无完整资产身份
    // （地址/大小/digest），不作已知 versionCode 来源
    // （BUG-010），缺失即重解析。
    final records = downloadedPackages.values.toList()
      ..sort((a, b) {
        int t(Map<String, Object?> r) =>
            r['time'] is num ? (r['time'] as num).toInt() : 0;
        return t(b).compareTo(t(a));
      });
    for (final record in records) {
      final vc = record['apkVersionCode'] is num
          ? (record['apkVersionCode'] as num).toInt()
          : 0;
      if (vc <= 0) continue;
      if (!sameRepo('${record['repo'] ?? ''}') ||
          '${record['tag'] ?? ''}' != tag) {
        continue;
      }
      final recordedPkg = '${record['packageName'] ?? ''}';
      if (packageName.isNotEmpty &&
          recordedPkg.isNotEmpty &&
          recordedPkg != packageName) {
        continue;
      }
      if (!completeAssetIdentityMatches(
        baselineName: '${record['assetName'] ?? ''}',
        baselineUrl: '${record['url'] ?? ''}',
        baselineSize: record['size'] is num
            ? (record['size'] as num).toInt()
            : 0,
        baselineDigest: '${record['digest'] ?? ''}',
        baselineUpdatedAt: '${record['assetUpdatedAt'] ?? ''}',
        currentName: assetName,
        currentUrl: assetUrl,
        currentSize: assetSize,
        currentDigest: assetDigest,
        currentUpdatedAt: assetUpdatedAt,
      )) {
        continue;
      }
      return vc;
    }
    final cached = packageName.isNotEmpty
        ? updateCache[packageName]
        : updateCache.values
              .where((i) => sameRepo(i.fullName) && i.latestTag == tag)
              .firstOrNull;
    if (cached != null &&
        cached.assetVersionCode > 0 &&
        sameRepo(cached.fullName) &&
        cached.latestTag == tag &&
        completeAssetIdentityMatches(
          baselineName: cached.assetName,
          baselineUrl: cached.assetUrl,
          baselineSize: cached.assetSize,
          baselineDigest: cached.assetDigest,
          baselineUpdatedAt: cached.assetUpdatedAt,
          currentName: assetName,
          currentUrl: assetUrl,
          currentSize: assetSize,
          currentDigest: assetDigest,
          currentUpdatedAt: assetUpdatedAt,
        )) {
      return cached.assetVersionCode;
    }
    // 后台否决/待安装记录（找茬 P1-7）：同一资产的
    // 真实 versionCode 后台已解析过，前台直接用，
    // 不重复下载复核。否决记录只在能证明不高于
    // 已装时作数（签名类否决 versionCode 可能高于
    // 已装，靠 backgroundVetoFor 单独判定，不在此
    // 冒充可装更新）；待安装记录 versionCode 已
    // 校验高于当时已装，可作已知版本。
    if (packageName.isNotEmpty && assetName.isNotEmpty) {
      for (final kind in const ['veto', 'awaiting']) {
        final record = _backgroundRecord(packageName, kind);
        if (record == null) continue;
        final vc = _recordInt(record, 'assetVersionCode');
        if (vc <= 0) continue;
        if (kind == 'veto' &&
            (installedVersionCode <= 0 || vc > installedVersionCode)) {
          continue;
        }
        if (sameAssetIdentity(
          baselineFullName: _recordStr(record, 'fullName'),
          baselineTag: _recordStr(record, 'tag'),
          baselineAssetName: _recordStr(record, 'assetName'),
          baselineDigest: _recordStr(record, 'digest'),
          baselineSize: _recordInt(record, 'size'),
          baselineUpdatedAt: _recordStr(record, 'updatedAt'),
          baselineUrl: _recordStr(record, 'url'),
          currentFullName: fullName,
          currentTag: tag,
          currentAssetName: assetName,
          currentDigest: assetDigest,
          currentSize: assetSize,
          currentUpdatedAt: assetUpdatedAt,
          currentUrl: assetUrl,
        )) {
          return vc;
        }
      }
    }
    return 0;
  }

  /// 前台停装记持久否决（与后台 BackgroundUpdate.kt
  /// 同文件同格式）：一键更新下载后复查发现旧包停装
  /// 时只清更新缓存不够——缓存被清/后台检查不认前台
  /// 缓存时同一资产还会再提示再下载。写
  /// background_update_vetoes.json 的 veto 记录（资产
  /// 身份+双方 versionCode），前台检查/下载前与后台
  /// 共用同一否决口径，同资产不再提示，新资产
  /// （digest/大小/updated_at 变化）自动重试。
  /// 写前重读文件合并他包/awaiting/baseline 记录，
  /// 同步原子写（tmp+rename），返回前即落盘，
  /// 不与后台检查竞态丢记录。写失败记 persistError
  /// 不阻断停装明示。
  void _recordAssetVeto({
    required String packageName,
    required String fullName,
    required String tag,
    required ReleaseAsset asset,
    required int assetVersionCode,
    required int installedVersionCode,
  }) {
    _refreshBackgroundUpdateRecords();
    final entry = Map<String, Object?>.from(
      backgroundUpdateRecords[packageName] ?? const {},
    );
    entry['veto'] = <String, Object?>{
      'fullName': fullName,
      'tag': tag,
      'assetName': asset.name,
      'url': asset.url,
      'size': asset.size,
      'digest': asset.digest.trim().toLowerCase(),
      'updatedAt': asset.updatedAt,
      'assetVersionCode': assetVersionCode,
      'installedVersionCode': installedVersionCode,
      'reason': '内部版本号 $assetVersionCode 不高于已装 $installedVersionCode',
    };
    backgroundUpdateRecords = {...backgroundUpdateRecords, packageName: entry};
    try {
      final file = _file('background_update_vetoes.json');
      final tmp = _file(
        'background_update_vetoes.json.'
        '${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      tmp.parent.createSync(recursive: true);
      tmp.writeAsStringSync(jsonEncode(backgroundUpdateRecords), flush: true);
      try {
        tmp.renameSync(file.path);
      } catch (_) {
        file.writeAsStringSync(
          jsonEncode(backgroundUpdateRecords),
          flush: true,
        );
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
    } catch (e) {
      _reportPersistError(
        tr(
          'background_update_vetoes.json 保存失败：$e',
          'background_update_vetoes.json Save failed: $e',
        ),
      );
    }
  }

  /// 自动更新路径停装（下载包 versionCode 不高于已装 /
  /// zip 资产版本旧于已装）后让更新缓存失效：条目改判
  /// 已最新并记已知资产 versionCode，角标/红点消掉，
  /// 下次检查靠已知 versionCode 仍判已最新，不重复提示
  /// 重复下载（找茬 P1-7）。APK 旧包同时记持久否决
  /// （见 [_recordAssetVeto]），缓存被清同资产也不
  /// 复活提示。只动同仓库同 tag 条目；自身同步清
  /// 红点 tag。
  void _markUpdateStoppedAsNonUpgrade({
    required String packageName,
    required String fullName,
    required String tag,
    int assetVersionCode = 0,
    int installedVersionCode = 0,
    ReleaseAsset? asset,
  }) {
    final cached = updateCache[packageName];
    // 待确认直装停装时调用方无资产对象：同仓同 tag
    // 缓存条目的资产指纹即该资产身份，借它记否决；
    // 无指纹（只有名字）不记，免得同名新资产被误杀。
    final vetoAsset =
        asset ??
        (cached != null &&
                cached.fullName.toLowerCase() == fullName.toLowerCase() &&
                (tag.isEmpty || cached.latestTag == tag) &&
                cached.assetName.isNotEmpty &&
                cached.assetUrl.isNotEmpty
            ? ReleaseAsset(
                name: cached.assetName,
                size: cached.assetSize,
                url: cached.assetUrl,
                digest: cached.assetDigest,
                updatedAt: cached.assetUpdatedAt,
              )
            : null);
    if (vetoAsset != null &&
        vetoAsset.isApk &&
        assetVersionCode > 0 &&
        installedVersionCode > 0 &&
        assetVersionCode <= installedVersionCode) {
      _recordAssetVeto(
        packageName: packageName,
        fullName: fullName,
        tag: tag.isEmpty ? (cached?.latestTag ?? tag) : tag,
        asset: vetoAsset,
        assetVersionCode: assetVersionCode,
        installedVersionCode: installedVersionCode,
      );
    }
    if (cached != null &&
        cached.fullName.toLowerCase() == fullName.toLowerCase() &&
        (tag.isEmpty || cached.latestTag == tag)) {
      updateCache[packageName] = cached.copyWith(
        verdict: VersionVerdict.upToDate,
        assetVersionCode: assetVersionCode > 0
            ? assetVersionCode
            : cached.assetVersionCode,
        // 停装资产指纹记入缓存并清复核标记：下次检查
        // 同一资产靠已知 versionCode/指纹判已最新，
        // 不重复提示重复下载；资产再变更（新 digest/
        // 大小/updated_at）才重新触发复核（P1-5/6）。
        assetName: asset?.name,
        assetUrl: asset?.url,
        assetSize: asset?.size,
        assetDigest: asset?.digest,
        assetUpdatedAt: asset?.updatedAt,
        assetRecheckNeeded: false,
      );
      _saveUpdateCache();
    }
    if (packageName == selfPackage &&
        selfUpdateTag != null &&
        (tag.isEmpty || selfUpdateTag == tag)) {
      selfUpdateTag = null;
      _saveSelfUpdate();
    }
    notifyListeners();
  }

  /// 忽略某个版本的更新提示：该 tag 不再报更新，
  /// 更新的 tag 发布后照常提示。落盘设置，前后台一致。
  void ignoreUpdateVersion(String packageName, String tag) {
    if (tag.isEmpty) return;
    settings.ignoredUpdateTags[packageName] = tag;
    final cached = updateCache[packageName];
    if (cached != null && cached.latestTag == tag) {
      updateCache[packageName] = cached.copyWith(
        verdict: VersionVerdict.upToDate,
        assetRecheckNeeded: false,
      );
      _saveUpdateCache();
    }
    _writeJson('settings.json', settings.toJson());
    notifyListeners();
  }

  /// 取消忽略（56 已忽略列表/撤销入口）：移除记录落盘，
  /// 调用方随后重查该应用恢复更新提示。
  void unignoreUpdateVersion(String packageName) {
    if (settings.ignoredUpdateTags.remove(packageName) == null) return;
    _writeJson('settings.json', settings.toJson());
    notifyListeners();
  }

  /// 每应用更新规则：tag 正则指定分支 + 强制预览版。
  void setRepoUpdateRule(
    String packageName, {
    required String tagRegex,
    required bool forcePrerelease,
  }) {
    final pattern = tagRegex.trim();
    if (pattern.isEmpty) {
      settings.repoTagRegex.remove(packageName);
    } else {
      settings.repoTagRegex[packageName] = pattern;
    }
    if (forcePrerelease) {
      settings.repoForcePrerelease[packageName] = true;
    } else {
      settings.repoForcePrerelease.remove(packageName);
    }
    updateCache.remove(packageName);
    _writeJson('settings.json', settings.toJson());
    _saveUpdateCache();
    notifyListeners();
  }

  Future<UpdateInfo> checkUpdate(
    InstalledApp app, {
    bool rereadInstalled = true,

    /// 批量检查：不逐个写盘/全页通知，调用方结束时统一
    /// 落盘通知一次（防检查中界面卡顿抽搐）。
    bool batch = false,
  }) async {
    // 重读 PackageManager 取当前已装信息（BUG-011）：
    // 调用方传的快照可能已过期；重读失败/空列表保留
    // 快照不误判卸载，重读到且包已不在则明示已卸载。
    if (rereadInstalled) {
      final fresh = await PlatformBridge.instance.installedApps();
      if (fresh.isNotEmpty) {
        installedApps = fresh;
        final current = fresh
            .where((a) => a.packageName == app.packageName)
            .firstOrNull;
        if (current == null) {
          throw ApiException(
            tr('应用已卸载，无法检查更新', 'App uninstalled; cannot check updates'),
          );
        }
        app = current;
      }
    }
    final fullName = linkedFullName(app);
    if (fullName == null) {
      throw ApiException(
        tr('尚未关联仓库', 'Not yet associated with the repository'),
      );
    }
    final parts = fullName.split('/');
    if (parts.length != 2 || parts.any((part) => part.trim().isEmpty)) {
      throw ApiException(
        tr(
          '关联仓库格式不对：$fullName',
          'The associated repository format is incorrect: $fullName',
        ),
      );
    }
    final releases = await Api.instance.releases(parts[0], parts[1]);
    if (releases.isEmpty) {
      throw ApiException(
        tr('该仓库没有发布版', 'There is no Release in this repository'),
      );
    }
    final tagRegex = settings.repoTagRegex[app.packageName] ?? '';
    final forcePrerelease =
        settings.repoForcePrerelease[app.packageName] == true;
    final ruledReleases = [
      for (final r in releases)
        if (releaseMatchesTagRegex(r, tagRegex)) r,
    ];
    if (ruledReleases.isEmpty) {
      final info = UpdateInfo(
        packageName: app.packageName,
        fullName: fullName,
        latestTag: '',
        verdict: VersionVerdict.unknown,
        pickReason: tr(
          '没有匹配正则「$tagRegex」的发布版，未推送更新',
          'No release matches the regex "$tagRegex"; no update offered',
        ),
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      updateCache[app.packageName] = info;
      if (!batch) {
        _saveUpdateCache();
        notifyListeners();
      }
      return info;
    }
    final stable = ruledReleases
        .where((r) => !r.prerelease && !r.draft)
        .toList();
    if (stable.isEmpty && !forcePrerelease) {
      // 只有预发布版：不误推更新，如实标待确认且不可一键更新。
      final info = UpdateInfo(
        packageName: app.packageName,
        fullName: fullName,
        latestTag: ruledReleases.first.tag,
        verdict: VersionVerdict.unknown,
        pickReason: tr(
          '只有预发布版 ${ruledReleases.first.tag}，未自动推送',
          'Only pre-release version ${ruledReleases.first.tag}, not automatically pushed',
        ),
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      updateCache[app.packageName] = info;
      if (!batch) {
        _saveUpdateCache();
        notifyListeners();
      }
      return info;
    }
    final latestOrNull = chooseUpdateRelease(
      releases,
      installedVersion: app.versionName,
      tagRegex: tagRegex,
      forcePrerelease: forcePrerelease,
    );
    if (latestOrNull == null) {
      // 全是草稿/预发布：不空指针崩溃，如实标待确认。
      final info = UpdateInfo(
        packageName: app.packageName,
        fullName: fullName,
        latestTag: releases.first.tag,
        verdict: VersionVerdict.unknown,
        pickReason: tr(
          forcePrerelease ? '强制预览版已开启，但没有预发布版，未推送更新' : '只有草稿/预发布版，未自动推送',
          forcePrerelease
              ? 'Force pre-release is on but there is no pre-release; no update offered'
              : 'Only draft/pre-release versions; not automatically pushed',
        ),
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      updateCache[app.packageName] = info;
      if (!batch) {
        _saveUpdateCache();
        notifyListeners();
      }
      return info;
    }
    final latest = latestOrNull;
    // 产品身份线索（lhj 2026-12-25 反馈）：同一 Release 有
    // 安装包与模块包两个 zip 时，更新必须跟随上次装的那个
    // 产品，不按最小体积误选模块包。上次资产取更新缓存与
    // 已下载记录（同仓库最近一条），仓库名/应用名作辅助。
    final previousInfo = updateCache[app.packageName];
    var previousAssetName = previousInfo == null
        ? ''
        : (previousInfo.assetName.isNotEmpty
              ? previousInfo.assetName
              : previousInfo.altAssetName);
    var previousTime = -1;
    for (final record in downloadedPackages.values) {
      if ('${record['repo'] ?? ''}' != fullName) continue;
      final time = record['time'] is num ? (record['time'] as num).toInt() : 0;
      final name = '${record['assetName'] ?? ''}';
      if (name.isNotEmpty && time >= previousTime) {
        previousTime = time;
        previousAssetName = name;
      }
    }
    final identityHints = [parts[1], app.label, app.packageName];
    // Windows 应用库更新判定只认 Windows 资产，绝不拿
    // apk 判定/下载更新（与自更新同口径）。
    final pick = Platform.isWindows
        ? pickPlatformAsset(
            latest.assets,
            DownloadPlatform.windows,
            settings.effectiveTargetArch,
            order: settings.pickOrder,
            identityHints: identityHints,
            previousAssetName: previousAssetName,
          )
        : pickAsset(
            latest.assets,
            settings.effectiveTargetArch,
            order: settings.pickOrder,
            identityHints: identityHints,
            previousAssetName: previousAssetName,
          );
    // 无可安装 APK（zip 安装的模块类应用）：记 zip 兜底资产供
    // 应用库单独一栏下载；这类不算可更新提示（见 hasNonApkUpdate）。
    // 多个 zip 变体身份无法判定时不乱选，原因明示手动选择。
    final zipPick = pick.asset == null
        ? pickZipAssetResult(
            latest.assets,
            settings.effectiveTargetArch,
            identityHints: identityHints,
            previousAssetName: previousAssetName,
          )
        : null;
    var alt = zipPick?.asset;
    var pickReason = alt == null && zipPick != null && zipPick.candidates > 0
        ? zipPick.reason
        : pick.reason;
    if (alt != null) {
      // zip 更新防线（找茬 P1-8）：解析 zip 资产文件名版本，
      // 明确旧于已装时不提供一键下载并明示原因（tag 新但
      // zip 资产是旧包时不让用户刷降级包）；解析不出不乱拦。
      final zipVersion = assetNameVersion(alt.name);
      final zipCmp = zipVersion == null
          ? null
          : compareVersionTags(zipVersion, app.versionName);
      if (zipCmp != null && zipCmp < 0) {
        pickReason = tr(
          'zip 资产版本 $zipVersion 旧于已装 ${app.versionName}，未提供一键下载',
          'ZIP asset version $zipVersion is older than installed ${app.versionName}; one-tap download not offered',
        );
        alt = null;
      }
    }
    // 已知资产包 versionCode 与 versionName 联合判定
    // （找茬 P1-7）：tag 新但包 versionCode 不高于已装
    // 不误报；同名热修复 versionCode 更高不漏报。
    // versionCode 未知时用资产 digest/updated_at/大小
    // 与已装/上次记录比对（beta13 找茬 P1-5/P1-6）：
    // 同 tag 资产已变更判疑似热修复待复核，不再漏报；
    // tag 新明示包版本未知、下载复核后才确认可装，
    // 不声称不误报。后台已否决的同一资产直接判
    // 已最新明示，不亮角标不重复下载（P1-7）。
    _refreshBackgroundUpdateRecords();
    final assetVersionCode = pick.asset == null
        ? 0
        : knownAssetVersionCode(
            packageName: app.packageName,
            fullName: fullName,
            tag: latest.tag,
            assetName: pick.asset!.name,
            assetUrl: pick.asset!.url,
            assetSize: pick.asset!.size,
            assetDigest: pick.asset!.digest,
            assetUpdatedAt: pick.asset!.updatedAt,
            installedVersionCode: app.versionCode,
          );
    final veto = pick.asset == null
        ? null
        : backgroundVetoFor(
            packageName: app.packageName,
            fullName: fullName,
            tag: latest.tag,
            asset: pick.asset!,
            installedVersionCode: app.versionCode,
          );
    final assetChange = pick.asset == null
        ? AssetIdentityChange.unknown
        : assetChangeForCheck(
            packageName: app.packageName,
            fullName: fullName,
            tag: latest.tag,
            asset: pick.asset!,
            installedVersion: app.versionName,
            installedVersionCode: app.versionCode,
          );
    // 已装版本对应 Release 的发版时间：候选发版更早即
    // 旧发版，数字大也不报更新（用户定版发版时间判定）。
    var installedPublishedAt = '';
    for (final r in releases) {
      if (compareVersionTags(r.tag, app.versionName) == 0 &&
          r.publishedAt.isNotEmpty) {
        installedPublishedAt = r.publishedAt;
        break;
      }
    }
    // 判定表三源交叉（tag/资产文件名版本/已知
    // versionCode + 发版时间 + 预发布渠道 + 忽略版本，
    // 宁漏不误升旧版，见 decideUpdate）。
    final decision = decideUpdate(
      latestTag: latest.tag,
      installedVersion: app.versionName,
      latestVersionCode: assetVersionCode,
      installedVersionCode: app.versionCode,
      assetName: pick.asset?.name ?? '',
      assetChange: assetChange,
      latestPublishedAt: latest.publishedAt,
      installedPublishedAt: installedPublishedAt,
      assetUpdatedAt: pick.asset?.updatedAt ?? '',
      installedAtMs: app.lastUpdateTime,
      candidatePrerelease: latest.prerelease,
      allowPrereleaseUpdates: settings.allowPrereleaseUpdates,
      ignoredTag: settings.ignoredUpdateTags[app.packageName] ?? '',
    );
    var verdict = decision.verdict;
    if (decision.reason == UpdateDecisionReason.ignoredVersion) {
      pickReason = tr(
        '已忽略版本 ${latest.tag}，该版不再提示更新',
        'Version ${latest.tag} is ignored; this release will not prompt again',
      );
    } else if (decision.reason == UpdateDecisionReason.prereleaseChannel) {
      pickReason = tr(
        '候选为预发布版 ${latest.tag}，未开启预发布更新不推送',
        'Candidate ${latest.tag} is a pre-release; enable pre-release updates to receive it',
      );
    } else if (decision.reason == UpdateDecisionReason.conflictingSources ||
        decision.reason == UpdateDecisionReason.assetVersionMismatch ||
        decision.reason == UpdateDecisionReason.archEncodedVersionCode) {
      pickReason =
          '$pickReason；${tr('版本信号互相冲突（tag/资产/内部版本号/发版时间不一致），待确认不报更新，避免升旧版', 'Version signals conflict (tag/asset/versionCode/release time disagree); not reported as an update to avoid upgrading to an older build')}';
    }
    // 复核标记只针对可安装 APK 资产；zip 兜底资产
    // 不算更新提示，不借此标记冒充待复核更新。
    var recheckNeeded = pick.asset != null && decision.recheckNeeded;
    if (veto != null && vetoRiskBlock(_recordStr(veto, 'reason')) == null) {
      verdict = VersionVerdict.upToDate;
      recheckNeeded = false;
      pickReason = tr(
        '该资产已校验失败被否决（${_recordStr(veto, 'reason')}），同一资产不再重复下载，新资产发布后自动重试',
        'This asset failed verification and was vetoed (${_recordStr(veto, 'reason')}); the same asset will not be downloaded again, a new asset will be retried automatically',
      );
    } else if (veto != null) {
      // 签名/digest 类否决：更新仍显示，点更新时弹风险
      // 弹窗确认后继续下载安装（已装读不到签名不弹窗）。
      pickReason =
          '$pickReason；${tr('该资产此前校验失败（${_recordStr(veto, 'reason')}），点更新将弹窗确认风险后继续', 'This asset previously failed verification (${_recordStr(veto, 'reason')}); tapping update will ask you to confirm the risk before continuing')}';
    } else if (recheckNeeded && verdict == VersionVerdict.newer) {
      pickReason =
          '$pickReason；${assetChange == AssetIdentityChange.changed && compareVersionTags(latest.tag, app.versionName) == 0 ? tr('同版本资产已变更（疑似同名热修复），安装包内部版本号未知，下载复核后才确认可装；若不高于已装将停装且不再重复提示同一资产', 'The asset for this version changed (possible same-tag hotfix); package versionCode unknown, download to verify before installing; if not newer than installed it will be stopped and the same asset will not prompt again') : tr('安装包内部版本号未知，下载复核后才确认可装；若不高于已装将停装且不再重复提示同一资产', 'Package versionCode unknown; download to verify before installing; if not newer than installed it will be stopped and the same asset will not prompt again')}';
    } else if (recheckNeeded && verdict == VersionVerdict.upToDate) {
      // 无资产指纹基线：本次无法确认同名重发，如实
      // 明示并记录本次指纹，下次变更可检出（P1-5）。
      pickReason =
          '$pickReason；${assetChange == AssetIdentityChange.changed ? tr('同版本资产指纹有变化，但安装包内部版本号未证实更高，不报更新', 'Same-version asset fingerprint changed, but package versionCode is not proven newer; not reported as an update') : tr('无资产指纹基线，本次无法确认同名重发，已记录资产指纹，下次变更可检出', 'No asset fingerprint baseline; a same-tag re-upload cannot be confirmed this time, fingerprint recorded so the next change is detected')}';
    }
    final info = UpdateInfo(
      packageName: app.packageName,
      fullName: fullName,
      latestTag: latest.tag,
      verdict: verdict,
      assetName: pick.asset?.name ?? '',
      assetUrl: pick.asset?.url ?? '',
      assetSize: pick.asset?.size ?? 0,
      altAssetName: alt?.name ?? '',
      altAssetUrl: alt?.url ?? '',
      altAssetSize: alt?.size ?? 0,
      assetVersionCode: assetVersionCode,
      assetDigest: pick.asset?.digest ?? '',
      assetUpdatedAt: pick.asset?.updatedAt ?? '',
      assetRecheckNeeded: recheckNeeded,
      assetRecheckInstalledVersion: app.versionName,
      assetRecheckInstalledVersionCode: app.versionCode,
      pickReason: pickReason,
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    updateCache[app.packageName] = info;
    if (!batch) {
      _saveUpdateCache();
      notifyListeners();
    }
    return info;
  }

  Mirror? get activeMirror =>
      settings.mirrorEnabled && settings.mirrorTemplate.isNotEmpty
      ? Mirror(
          id: settings.mirrorId,
          name: settings.mirrorName.isEmpty
              ? tr('镜像', 'Mirror')
              : settings.mirrorName,
          urlTemplate: settings.mirrorTemplate,
        )
      : null;

  /// 已下载包记录：safeName → {repo,tag,size,digest,assetName,time}。
  /// 复用必须绑定 repo/tag/大小（有 digest 再验哈希），同名同大小
  /// 的别仓包绝不复用装错；无记录的旧文件不信任、不复用。
  final Map<String, Map<String, Object?>> downloadedPackages = {};

  // 真并行下载（批 C）：同时下多个应用，上限
  // settings.parallelDownloads（1~5，默认 3），超限 FIFO
  // 排队；同落盘文件名串行（同名不同仓/版本不互踩 dest）；
  // 签名校验/风险弹窗/拉起安装走 _serializedInstall 串行。
  int _activeDownloadCount = 0;
  bool get _downloadBusy => _activeDownloadCount > 0;
  int get activeDownloadCount => _activeDownloadCount;
  final Map<String, DownloadCancelToken> _activeCancelTokens = {};
  final Map<String, DownloadState> _activeDownloadStates = {};
  final Map<String, Future<String>> _activeDownloadFutures = {};
  final Set<String> _activeDownloadFileNames = {};

  /// 全部在下任务的进度快照（应用库下载卡/状态栏聚合用）。
  List<DownloadState> get activeDownloadStates =>
      List.unmodifiable(_activeDownloadStates.values);

  // 安装串行链：验签/弹窗/Authenticode/拉起安装器逐个进行，
  // 下载本身不进链（真并行）。Zone 标记防嵌套死锁：已在
  // 串行区内（如下载安装段里再弹签名风险窗）直接执行。
  static const _installSerialZoneKey = #gitappsInstallSerial;
  Future<void> _installChain = Future<void>.value();
  int _installPendingCount = 0;

  /// 正在验签/安装 + 排队等安装的任务数（界面明示等待用）。
  int get installQueueCount => _installPendingCount;

  Future<T> _serializedInstall<T>(Future<T> Function() op) {
    if (Zone.current[_installSerialZoneKey] == true) return op();
    _installPendingCount++;
    final task = _installChain.then(
      (_) => runZoned(op, zoneValues: {_installSerialZoneKey: true}),
    );
    _installChain = task.then(
      (_) {
        _installPendingCount--;
      },
      onError: (_) {
        _installPendingCount--;
      },
    );
    return task;
  }

  String _downloadKey(ReleaseAsset asset) =>
      '${asset.url}|${asset.digest.trim().toLowerCase()}';

  /// 某资产自己的下载进度（并行时各按钮/进度条认自己那条，
  /// 不被全局最新进度串扰）。终态不在此表，查全局 download。
  DownloadState? downloadStateFor(String fileName, String? repoFullName) {
    for (final state in _activeDownloadStates.values) {
      if (state.fileName == fileName &&
          (repoFullName == null ||
              state.repoFullName.toLowerCase() == repoFullName.toLowerCase())) {
        return state;
      }
    }
    return null;
  }

  /// 某仓库正在下的进度（卡片下载按钮认自己仓库那条）。
  DownloadState? downloadStateForRepo(String repoFullName) {
    for (final state in _activeDownloadStates.values) {
      if (state.repoFullName.toLowerCase() == repoFullName.toLowerCase()) {
        return state;
      }
    }
    return null;
  }

  DownloadState _publishDownloadProgress(
    ReleaseAsset asset,
    DownloadState state,
  ) {
    final key = _downloadKey(asset);
    if (state.running) {
      _activeDownloadStates[key] = state;
      download.value = state;
    } else {
      _activeDownloadStates.remove(key);
      // 还有别的应用在下：全局进度切到仍在跑的那条，
      // 本条完成/失败不把别人的进度条清掉。
      download.value = _activeDownloadStates.isEmpty
          ? state
          : _activeDownloadStates.values.last;
    }
    return download.value;
  }

  void _clearDownloadTaskFor(ReleaseAsset asset) {
    if (downloadTask?.assetUrl == asset.url) _clearDownloadTask();
  }

  // 下载队列：超并行上限（或同名文件在下）时排队等候（FIFO）。
  final List<
    ({
      String name,
      String repoFullName,
      String dedupKey,
      String fileName,
      Future<String> Function() run,
      Completer<String> done,
    })
  >
  _downloadQueue = [];
  int get queuedDownloadCount => _downloadQueue.length;
  List<String> get queuedDownloadNames => [
    for (final q in _downloadQueue) q.name,
  ];

  /// 某资产在队列中的位置（0 起），不在队列返回 -1；
  /// 同名不同仓按仓库区分，不串排队提示。
  int queuedDownloadIndex(String fileName, String? repoFullName) =>
      _downloadQueue.indexWhere(
        (q) =>
            q.name == fileName &&
            (repoFullName == null ||
                q.repoFullName.toLowerCase() == repoFullName.toLowerCase()),
      );

  /// 是否有下载进行中（UI 取消按钮显隐用）。
  bool get downloadRunning => _downloadBusy;

  /// 取消全部下载（排队 + 在下）。返回是否真有下载被取消；
  /// 已进入安装串行段的任务在拉起安装前复核取消标记停装。
  bool cancelDownload() {
    // 取消同时清排队：排队任务以取消错误结束，不再逐个跑。
    for (final q in _downloadQueue) {
      if (!q.done.isCompleted) {
        q.done.completeError(
          ApiException(tr('排队下载已取消', 'Queued download canceled')),
        );
      }
    }
    _downloadQueue.clear();
    final tokens = _activeCancelTokens.values
        .where((t) => !t.isCancelled)
        .toList();
    if (tokens.isEmpty) return false;
    for (final token in tokens) {
      token.cancel();
    }
    final current = download.value;
    if (current.running) {
      download.value = DownloadState(
        fileName: current.fileName,
        repoFullName: current.repoFullName,
        downloaded: current.downloaded,
        total: current.total,
        // 取消中仍 running=true 显示「正在取消」，不让
        // 进度条瞬间消失误以为已取消完成。
        running: true,
        status: tr('正在取消…', 'Canceling…'),
        segments: current.segments,
        threads: current.threads,
        phase: current.phase,
      );
    }
    return true;
  }

  /// 取消单个下载（排队或在下）：进度条取消按钮用，
  /// 不误杀并行中的其它应用。返回是否真有任务被取消。
  bool cancelDownloadFor(String fileName, String? repoFullName) {
    var hit = false;
    for (final q in List.of(_downloadQueue)) {
      if (q.name == fileName &&
          (repoFullName == null ||
              q.repoFullName.toLowerCase() == repoFullName.toLowerCase())) {
        _downloadQueue.remove(q);
        if (!q.done.isCompleted) {
          q.done.completeError(
            ApiException(tr('排队下载已取消', 'Queued download canceled')),
          );
        }
        hit = true;
      }
    }
    for (final e in _activeDownloadStates.entries) {
      final state = e.value;
      if (state.fileName == fileName &&
          (repoFullName == null ||
              state.repoFullName.toLowerCase() == repoFullName.toLowerCase())) {
        final token = _activeCancelTokens[e.key];
        if (token != null && !token.isCancelled) {
          token.cancel();
          hit = true;
        }
      }
    }
    if (hit) notifyListeners();
    return hit;
  }

  /// 资产落盘安全文件名（basename 白名单净化，防穿越）。
  String downloadedFileName(ReleaseAsset asset) =>
      safeDownloadFileName(asset.name);

  File _downloadedFile(ReleaseAsset asset) {
    final local = File('$downloadDir/${downloadedFileName(asset)}');
    if (local.existsSync()) return local;
    // 旧版下载在公共 Downloads/GitApps 的包继续复用，
    // 不因改存本地就丢已下载文件被迫重下；新下载一律
    // 落本地（dest 不存在时返回本地路径）。
    final legacyPath = legacyPublicDownloadPath(
      downloadDir,
      downloadedFileName(asset),
    );
    if (legacyPath != null) {
      final legacy = File(legacyPath);
      if (legacy.existsSync()) return legacy;
    }
    return local;
  }

  /// 是否已下载且可复用：文件在、大小一致、记录绑定 repo/tag 一致
  /// （传了才比对；downloadAsset 内部必传）、APK 头为 PK。
  /// digest 哈希在 downloadAsset 复用前异步强校验。
  bool isDownloaded(ReleaseAsset asset, {String? repo, String? tag}) {
    final safeName = downloadedFileName(asset);
    final record = downloadedPackages[safeName];
    if (record == null) return false;
    if (repo != null && '${record['repo'] ?? ''}' != repo) return false;
    if (tag != null && '${record['tag'] ?? ''}' != tag) return false;
    // 复用绑定来源 URL：同名文件来自别的地址（浏览器下载
    // 同名包、资产地址已换）绝不复用旧文件冒充本次下载；
    // 无大小资产（浏览器下载）旧记录无 URL 时身份不可核实，
    // 不复用、重新下载。
    final recordedUrl = '${record['url'] ?? ''}';
    if (recordedUrl.isNotEmpty && recordedUrl != asset.url) return false;
    if (asset.size <= 0 && recordedUrl.isEmpty) return false;
    final recordedSize = record['size'];
    if (asset.size > 0 &&
        recordedSize is num &&
        recordedSize.toInt() != asset.size) {
      return false;
    }
    if (asset.digest.isNotEmpty &&
        '${record['digest'] ?? ''}'.isNotEmpty &&
        '${record['digest']}'.trim().toLowerCase() !=
            asset.digest.trim().toLowerCase()) {
      return false;
    }
    final f = _downloadedFile(asset);
    if (!f.existsSync()) return false;
    final len = f.lengthSync();
    if (asset.size > 0 ? len != asset.size : len <= 0) return false;
    if (asset.isApk && !hasZipHeaderSync(f)) return false;
    return true;
  }

  /// 保存已下载记录。[verifiedDigest] 必须是已对落盘文件校验
  /// 通过的 digest（复用时资产无 digest 则传记录里已验的旧
  /// digest，不被空值覆盖丢掉；新下载无 digest 传空，不沿用
  /// 同名旧文件的 digest 冒充新文件已校验）。
  void _recordDownloaded(
    ReleaseAsset asset,
    String? repo,
    String? tag, {
    required String verifiedDigest,
    String packageName = '',
    String apkVersionName = '',
    int apkVersionCode = 0,
  }) {
    final previous = downloadedPackages[downloadedFileName(asset)];
    downloadedPackages[downloadedFileName(asset)] = {
      'repo': repo ?? '',
      'tag': tag ?? '',
      'size': asset.size,
      'digest': verifiedDigest.trim().toLowerCase(),
      'assetName': asset.name,
      'url': asset.url,
      // 资产更新时间随记录保存：同名重发时与 digest/
      // 大小一起比对检出资产已变更（找茬 P1-5）。
      'assetUpdatedAt': asset.updatedAt,
      // 包内真实包名/版本：只下载后手动安装时，靠它把
      // 已装应用确定性关联回仓库，不靠识别猜。
      'packageName': packageName,
      'apkVersionName': apkVersionName,
      'apkVersionCode': apkVersionCode,
      'time': DateTime.now().millisecondsSinceEpoch,
      // 导出副本位置保留：复用同一文件不重复导出造副本。
      if (previous?['exportedLocation'] != null)
        'exportedLocation': previous!['exportedLocation'],
      if (previous?['exportedUri'] != null)
        'exportedUri': previous!['exportedUri'],
    };
    _writeJson('downloaded_packages.json', downloadedPackages);
  }

  bool _associatingDownloaded = false;

  /// 已下载包历史关联修复：旧版本只下载没自动安装、或从
  /// 文件管理器手动装的包，没有待确认记录，识别又认不出时
  /// 永远不显示已安装。这里按已下载记录（仓库+包内包名/
  /// 版本）与已装列表对证：版本一致或下载后装上的，
  /// 直写关联。只是下载过、已装还是旧版本的不断言关联。
  /// 旧记录没存包名的现场解析 APK 并回填记录，只解析一次。
  Future<void> _associateFromDownloadedPackages() async {
    if (_associatingDownloaded || downloadedPackages.isEmpty) return;
    _associatingDownloaded = true;
    try {
      final byPackage = {for (final a in installedApps) a.packageName: a};
      // 旧记录在前、新记录在后：同包多条都对证时最新下载的胜出。
      final entries = downloadedPackages.entries.toList()
        ..sort((a, b) {
          int t(Map<String, Object?> r) =>
              r['time'] is num ? (r['time'] as num).toInt() : 0;
          return t(a.value).compareTo(t(b.value));
        });
      var recordsDirty = false;
      for (final entry in entries) {
        final record = entry.value;
        var repo = '${record['repo'] ?? ''}';
        var tag = '${record['tag'] ?? ''}';
        if (!repo.contains('/')) {
          final parsed = githubReleaseFromUrl('${record['url'] ?? ''}');
          if (parsed == null) continue;
          repo = parsed.fullName;
          if (tag.isEmpty) tag = parsed.tag;
        }
        var pkg = '${record['packageName'] ?? ''}';
        var apkVersionName = '${record['apkVersionName'] ?? ''}';
        var apkVersionCode = record['apkVersionCode'] is num
            ? (record['apkVersionCode'] as num).toInt()
            : 0;
        if (pkg.isEmpty) {
          if (!entry.key.toLowerCase().endsWith('.apk')) continue;
          final file = File('$downloadDir/${entry.key}');
          if (!file.existsSync()) continue;
          final info = await PlatformBridge.instance.apkPackageInfo(file.path);
          if (info == null || info.packageName.isEmpty) continue;
          pkg = info.packageName;
          apkVersionName = info.versionName;
          apkVersionCode = info.versionCode;
          record['packageName'] = pkg;
          record['apkVersionName'] = apkVersionName;
          record['apkVersionCode'] = apkVersionCode;
          recordsDirty = true;
        }
        if (pkg == selfPackage) continue;
        if (matches[pkg]?.status == 'unlinked') continue;
        // 用户手动确认/安装记录已关联到别的仓库时，不被
        // 历史下载记录抢关联；只有识别猜测（auto）时下载
        // 记录是更强的确定性证据，直接覆盖。
        final confirmedOther =
            (matches[pkg]?.status == 'confirmed' &&
                matches[pkg]!.fullName.toLowerCase() != repo.toLowerCase()) ||
            (installRecords[pkg] != null &&
                installRecords[pkg]!.fullName.toLowerCase() !=
                    repo.toLowerCase());
        if (confirmedOther) continue;
        final installed = byPackage[pkg];
        final downloadedAt = record['time'] is num
            ? (record['time'] as num).toInt()
            : 0;
        if (!downloadedPackageMatchesInstalled(
          installed: installed,
          apkVersionCode: apkVersionCode,
          apkVersionName: apkVersionName,
          downloadedAtMs: downloadedAt,
        )) {
          continue;
        }
        _directAssociateInstall(
          packageName: pkg,
          fullName: repo,
          tag: tag,
          versionName: installed!.versionName,
        );
      }
      if (recordsDirty) {
        _writeJson('downloaded_packages.json', downloadedPackages);
      }
    } finally {
      _associatingDownloaded = false;
    }
  }

  /// digest 严格校验：为空=无从校验放行；非空但算法未知/格式
  /// 畸形一律不通过（fail-closed，旧逻辑对未知算法与畸形
  /// 长度直接放行）。见 downloader.matchesSha256Digest。
  Future<bool> _verifyDigest(File file, String digest) =>
      matchesSha256Digest(file, digest);

  /// 安装前签名/digest 校验接线：APK 指纹取
  /// apkPackageInfo().signingFingerprints（调用方解析时
  /// 传入，避免重复解析），已装指纹取
  /// installedSigningFingerprints(pkg)，读不到时回退已装
  /// 清单里同包的指纹（queryInstalledApps 已读过一份，
  /// 包可见性导致直查失败时仍能比对）；自更新传空取自身
  /// 证书并置 isSelfUpdate，判定只认自身指纹不认已装
  /// 列表同名条目。
  /// 口径（用户定版）：已装更新读不到签名不弹窗直接
  /// 通过；正常通过不弹窗；其余所有校验失败（首装无法
  /// 验证/签名不一致/digest 不符或畸形/自更新不一致）
  /// 弹风险弹窗，用户确认才放行并返回 confirmedRisk=true
  /// （静默链凭此标记才可继续，原生侧不再二次阻断签名
  /// 类问题；未确认绝不静默放行）。取消/无弹窗回调返回
  /// allowed=false，调用方必须停装明示 reason、不写关联、
  /// 保留安装包。镜像/直连不影响判定，来源仓库/版本
  /// 只进弹窗文案展示。
  Future<({InstallVerification verification, bool confirmedRisk})>
  _verifyInstallSignature({
    required File file,
    required String packageName,
    required String expectedDigest,
    required Iterable<String> apkFingerprints,
    String repoFullName = '',
    String tag = '',
    String assetName = '',
    String apkVersionName = '',
    int apkVersionCode = 0,
  }) async {
    final isSelfUpdate = packageName == selfPackage;
    var trusted = await PlatformBridge.instance.installedSigningFingerprints(
      isSelfUpdate ? '' : packageName,
    );
    if (!installedLoaded) {
      installedApps = await PlatformBridge.instance.installedApps();
      installedLoaded = true;
    }
    InstalledApp? installedApp;
    for (final app in installedApps) {
      if (app.packageName == packageName) installedApp = app;
    }
    if (trusted.isEmpty && !isSelfUpdate && installedApp != null) {
      trusted = [
        ...installedApp.signingFingerprints,
        if (installedApp.signingFingerprint.isNotEmpty)
          installedApp.signingFingerprint,
      ];
    }
    // 包名核实优先：包内真实包名 vs 已装包名，不同不得
    // 报签名不一致（不同应用/关联错误）。
    final apkRealPkg =
        (await PlatformBridge.instance.apkPackageInfo(file.path))
            ?.packageName ??
        '';
    Future<InstallVerification> run(bool confirmed) => verifyApkForInstall(
      file: file,
      expectedDigest: expectedDigest,
      apkFingerprints: apkFingerprints,
      installedFingerprints: isSelfUpdate ? const [] : trusted,
      isSelfUpdate: isSelfUpdate,
      selfFingerprints: isSelfUpdate ? trusted : const [],
      userConfirmedSignatureRisk: confirmed,
      installedPackageKnown: isSelfUpdate || installedApp != null,
      allowUnverifiedFirstInstall: true, // 首装无法验证直接放行是默认功能，无开关
      apkPackageName: apkRealPkg,
      installedPackageName: installedApp?.packageName ?? '',
    );
    var verification = await run(false);
    var confirmedRisk = false;
    if (!verification.allowed &&
        signatureBlockCanOverride(
          verification.block,
          isSelfUpdate: isSelfUpdate,
        )) {
      final prompt = SignatureRiskPrompt(
        block: verification.block,
        packageName: packageName,
        repoFullName: repoFullName,
        tag: tag,
        assetName: assetName,
        versionName: apkVersionName,
        versionCode: apkVersionCode,
        reason: verification.reason,
        isSelfUpdate: isSelfUpdate,
        expectedDigest: expectedDigest,
        // 无发布 digest 时以落盘文件实际哈希绑定确认，
        // 文件被同名替换后旧确认不放行。
        fileSha256: expectedDigest.trim().isEmpty
            ? await sha256HexOfFile(file)
            : '',
      );
      final choice = await _confirmSignatureRisk(prompt);
      if (choice == SignatureRiskChoice.installAtRisk) {
        verification = await run(true);
        confirmedRisk = verification.allowed;
      } else if (choice == SignatureRiskChoice.uninstallReinstall &&
          prompt.canUninstallReinstall) {
        // 卸载原应用后重新安装：系统界面确认卸载（清数据
        // 已明示），卸完按首装重新校验放行；卸载取消/
        // 失败保留安装包可重试，不假装已装。
        if (await uninstallAndWait(packageName)) {
          trusted = const [];
          verification = await run(false);
          confirmedRisk = verification.allowed;
        } else {
          installNotice = tr(
            '卸载未完成（已取消或失败），已停止安装，安装包已保留可重试',
            'Uninstall did not complete (cancelled or failed); installation stopped, package kept for retry',
          );
        }
      } else if (choice == SignatureRiskChoice.reassociate &&
          prompt.canReassociate) {
        // 重新关联：弹窗已走手动关联流程，本次停装保留包，
        // 关联到正确仓库后重新检查更新。
        installNotice = tr(
          '已转到重新关联，本次安装已停止，安装包已保留；关联到正确仓库后重新检查更新',
          'Switched to re-linking; this installation stopped and the package is kept. Re-check updates after linking to the correct repository',
        );
      }
    }
    _recordSignatureCheck(
      verification,
      packageName: packageName,
      repoFullName: repoFullName,
      tag: tag,
      confirmedRisk: confirmedRisk,
    );
    return (verification: verification, confirmedRisk: confirmedRisk);
  }

  /// 清除某包的后台否决记录（用户确认无视风险后继续
  /// 下载同一资产时调用）：只清 veto，awaiting/baseline
  /// 不动；落盘与 _recordAssetVeto 同口径原子写。
  void _clearAssetVeto(String packageName) {
    _refreshBackgroundUpdateRecords();
    final entry = Map<String, Object?>.from(
      backgroundUpdateRecords[packageName] ?? const {},
    );
    if (!entry.containsKey('veto')) return;
    entry.remove('veto');
    backgroundUpdateRecords = {...backgroundUpdateRecords, packageName: entry};
    try {
      final file = _file('background_update_vetoes.json');
      final tmp = _file(
        'background_update_vetoes.json.'
        '${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      tmp.parent.createSync(recursive: true);
      tmp.writeAsStringSync(jsonEncode(backgroundUpdateRecords), flush: true);
      try {
        tmp.renameSync(file.path);
      } catch (_) {
        file.writeAsStringSync(
          jsonEncode(backgroundUpdateRecords),
          flush: true,
        );
        try {
          tmp.deleteSync();
        } catch (_) {}
      }
    } catch (e) {
      _reportPersistError(
        tr(
          'background_update_vetoes.json 保存失败：$e',
          'background_update_vetoes.json Save failed: $e',
        ),
      );
    }
  }

  /// 记录资产复核结论（包名/versionCode/签名结论）：
  /// 同资产再次下载/更新直接用缓存零复核，digest 变
  /// 键变自然重验。只留最近 200 条防无限涨。
  void recordVerifiedAsset(VerifiedAsset v) {
    if (v.url.isEmpty || v.packageName.isEmpty || v.versionCode <= 0) {
      return;
    }
    verifiedAssets[v.key] = v;
    if (verifiedAssets.length > 200) {
      final sorted = verifiedAssets.values.toList()
        ..sort((a, b) => a.time.compareTo(b.time));
      for (final old in sorted.take(verifiedAssets.length - 200)) {
        verifiedAssets.remove(old.key);
      }
    }
    _writeJson('verified_assets.json', {
      for (final e in verifiedAssets.entries) e.key: e.value.toJson(),
    });
  }

  /// 安装确认后删下载包（选项默认开，数据管理可关）：
  /// 只认真实确认（静默成功/待确认核实装上/自更新新版
  /// 确认），只删下载目录内的包并同步清已下载记录；
  /// 失败/取消/只下载不安装不走这里，包保留可重试。
  /// [path] 为下载包全路径；目录外本地文件同名也不误删。
  bool deletePackageAfterConfirmedInstall(
    String path, {
    bool trustedAppPath = false,
  }) {
    if (!shouldDeleteInstalledPackage(
      enabled: settings.deletePackageAfterInstall,
      confirmedInstalled: true,
      inDownloadDir:
          isPathInDir(path, downloadDir) ||
          // 待确认记录里的真实路径（后台私有目录）：
          // 只认本软件 supportDir 内，外部路径不删。
          (trustedAppPath &&
              (isPathInDir(path, supportDir) ||
                  path.startsWith('$supportDir/'))),
    )) {
      return false;
    }
    final file = File(path);
    var deleted = false;
    try {
      if (file.existsSync()) {
        file.deleteSync();
        deleted = true;
      }
    } catch (_) {}
    final name = path.split('/').last;
    // 同步删导出副本：此前只删本地，公共 Downloads/GitApps
    // 副本还在，用户看成没删。legacy 真实路径文件一并删。
    final legacy = legacyPublicDownloadPath(downloadDir, name);
    if (legacy != null) {
      try {
        final f = File(legacy);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    if (settings.downloadLocation != 'local') {
      unawaited(
        PlatformBridge.instance.deleteExportedFile(
          name,
          mode: settings.downloadLocation,
          treeUri: settings.downloadCustomTreeUri,
        ),
      );
    }
    if (downloadedPackages.remove(name) != null) {
      _writeJson('downloaded_packages.json', downloadedPackages);
      deleted = true;
    }
    if (deleted) notifyListeners();
    return deleted;
  }

  Timer? _shareTempCleanupTimer;

  /// 清到期的分享临时包：系统分享无可靠读完回调，保守
  /// 宽限 1 小时（回前台/启动/分享后定时触发），不因
  /// 误删导致分享失败；选项关时不清。保存到下载目录的
  /// 用户文件不在临时目录，永不被清。
  Future<void> cleanupShareTempPackages() async {
    if (!settings.deletePackageAfterInstall) return;
    await PlatformBridge.instance.cleanupShareTemp(shareTempGraceMs);
  }

  /// 分享面板拉起后排宽限清理（分享完成/取消都到期清，
  /// 两者无可靠回调区分，统一保守策略）。
  void scheduleShareTempCleanup() {
    if (!settings.deletePackageAfterInstall) return;
    _shareTempCleanupTimer?.cancel();
    _shareTempCleanupTimer = Timer(
      const Duration(milliseconds: shareTempGraceMs),
      () => unawaited(cleanupShareTempPackages()),
    );
  }

  /// 清理已下载包（设置入口）：删下载目录 APK 及其分片/元数据与记录，
  /// 返回删除的 APK 数。下载进行中拒绝（返回 -1），防删正在写的文件。
  /// 可清理的已下载文件扩展名（不只 APK：zip/apks 等
  /// 下载资产与分片/元数据一并清，记录与文件同口径）。
  static bool isClearableDownloadFile(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.apk') ||
        lower.endsWith('.apks') ||
        lower.endsWith('.xapk') ||
        lower.endsWith('.aab') ||
        lower.endsWith('.zip') ||
        lower.contains('.part') ||
        lower.endsWith('.meta.json');
  }

  int clearDownloadedPackages() {
    if (_downloadBusy) return -1;
    var count = 0;
    final dir = Directory(downloadDir);
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        if (e is! File || !isClearableDownloadFile(e.path)) continue;
        try {
          e.deleteSync();
          if (!e.path.toLowerCase().contains('.part') &&
              !e.path.toLowerCase().endsWith('.meta.json')) {
            count++;
          }
        } catch (err) {
          debugPrint('clearDownloaded delete failed ${e.path}: $err');
        }
      }
    }
    downloadedPackages.clear();
    _writeJson('downloaded_packages.json', downloadedPackages);
    _clearDownloadTask();
    download.value = const DownloadState();
    notifyListeners();
    return count;
  }

  /// 异步清理（设置入口用，不阻塞 UI 线程逐个同步删）。
  Future<int> clearDownloadedPackagesAsync() async {
    if (_downloadBusy) return -1;
    var count = 0;
    final dir = Directory(downloadDir);
    if (await dir.exists()) {
      await for (final e in dir.list()) {
        if (e is! File || !isClearableDownloadFile(e.path)) continue;
        try {
          await e.delete();
          if (!e.path.toLowerCase().contains('.part') &&
              !e.path.toLowerCase().endsWith('.meta.json')) {
            count++;
          }
        } catch (err) {
          debugPrint('clearDownloaded delete failed ${e.path}: $err');
        }
      }
    }
    downloadedPackages.clear();
    _writeJson('downloaded_packages.json', downloadedPackages);
    _clearDownloadTask();
    download.value = const DownloadState();
    notifyListeners();
    return count;
  }

  /// 下载资产并（按设置）自动拉起安装；记录安装映射供更新检查。
  /// 返回下载文件路径，失败抛 ApiException。

  /// 下载先存本地（无需权限），完成后按设置导出副本到
  /// 公共下载目录/自定义文件夹。没有授予权限或导出失败
  /// 只明示并保留本地文件，安装/分享照常，不让下载
  /// 因保存位置权限整体失败（写入无权限根因修复）。
  Future<void> _exportDownloadedCopy(File dest, ReleaseAsset asset) async {
    final mode = settings.downloadLocation;
    if (mode == 'local') return;
    final record = downloadedPackages[downloadedFileName(asset)];
    final targetKey = mode == 'custom'
        ? 'custom:${settings.downloadCustomTreeUri}'
        : mode;
    if (record?['exportedLocation'] == targetKey) return;
    download.value = _publishDownloadProgress(
      asset,
      DownloadState(
        fileName: asset.name,
        repoFullName: (record?['repo'] as String?) ?? '',
        downloaded: asset.size,
        total: asset.size,
        running: true,
        donePath: dest.path,
        phase: 'installing',
        status: tr('正在保存到所选位置…', 'Saving to the chosen location…'),
      ),
    );
    final result = await PlatformBridge.instance.exportDownloadedFile(
      dest.path,
      mode: mode,
      treeUri: settings.downloadCustomTreeUri,
    );
    if (result.ok) {
      if (record != null) {
        record['exportedLocation'] = targetKey;
        _writeJson('downloaded_packages.json', downloadedPackages);
      }
      installNotice ??= tr(
        '已保存到${mode == 'public' ? '公共下载目录 Downloads/GitApps' : '自定义文件夹'}，本地副本保留可分享',
        'Saved to ${mode == 'public' ? 'public Downloads/GitApps' : 'the custom folder'}; the local copy is kept for sharing',
      );
    } else {
      installNotice ??= tr(
        '所选位置没有授予权限或保存失败，文件已保留在本地，可正常安装和分享；可在设置改回本地或重新选文件夹',
        'The chosen location has no permission or saving failed; the file is kept locally and can still be installed and shared. Change back to local or re-pick a folder in Settings',
      );
    }
  }

  /// 主动取消后真删：只删本软件下载目录内该资产的
  /// 包/分片/元数据与导出副本、记录，目录外同名不碰。
  void _deleteCancelledDownload(File dest, ReleaseAsset asset) {
    if (!isPathInDir(dest.path, downloadDir)) return;
    try {
      final dir = Directory(downloadDir);
      if (dir.existsSync()) {
        for (final e in dir.listSync()) {
          if (e is! File) continue;
          if (e.path == dest.path ||
              e.path.startsWith('${dest.path}.part') ||
              e.path == '${dest.path}.meta.json') {
            try {
              e.deleteSync();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    final name = dest.path.split('/').last;
    final legacy = legacyPublicDownloadPath(downloadDir, name);
    if (legacy != null) {
      try {
        final f = File(legacy);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
    if (settings.downloadLocation != 'local') {
      unawaited(
        PlatformBridge.instance.deleteExportedFile(
          name,
          mode: settings.downloadLocation,
          treeUri: settings.downloadCustomTreeUri,
        ),
      );
    }
    if (downloadedPackages.remove(downloadedFileName(asset)) != null ||
        downloadedPackages.remove(name) != null) {
      _writeJson('downloaded_packages.json', downloadedPackages);
    }
  }

  /// 失败任务卡认领（62/208）：单槽空闲或本就是本任务时
  /// 写失败记录供重试/杀进程恢复；被别的并行任务占用时
  /// 不覆盖它的记录（本任务失败已由横幅/进度条明示）。
  void _failDownloadTask(
    ReleaseAsset asset,
    String error,
    String? repoFullName,
    String? tag,
    String? packageName,
    String? expectedPackageName,
    String line,
    bool? autoInstall,
    String installMethod,
    bool forUpdate,
  ) {
    if (downloadTask != null && downloadTask!.assetUrl != asset.url) return;
    final mine = _activeDownloadStates[_downloadKey(asset)];
    downloadTask = DownloadTaskRecord(
      assetName: asset.name,
      assetUrl: asset.url,
      assetSize: asset.size,
      assetDigest: asset.digest,
      assetUpdatedAt: asset.updatedAt,
      repo: repoFullName ?? '',
      tag: tag ?? '',
      packageName: packageName ?? '',
      expectedPackageName: expectedPackageName ?? '',
      line: line,
      autoInstall: autoInstall,
      installMethod: installMethod,
      forUpdate: forUpdate,
      status: 'failed',
      error: error,
      downloaded: mine?.downloaded ?? 0,
      total: mine?.total ?? asset.size,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    _persistDownloadTask();
  }

  Future<String> downloadAsset(
    ReleaseAsset asset, {
    String? repoFullName,
    String? tag,
    String? packageName,
    String? expectedPackageName,
    String line = 'auto',
    bool? autoInstall,
    String installMethod = 'installer',
    int? connectionsOverride,
    bool forUpdate = false,
  }) {
    Future<String> run() => _downloadAssetNow(
      asset,
      repoFullName: repoFullName,
      tag: tag,
      packageName: packageName,
      expectedPackageName: expectedPackageName,
      line: line,
      autoInstall: autoInstall,
      installMethod: installMethod,
      connectionsOverride: connectionsOverride,
      forUpdate: forUpdate,
    );
    // 同资产已在下/排队不重复入队，返回同一结果。去重键
    // url+digest：同名不同仓/不同版本（url 不同）或同 url
    // 换包（digest 不同）不得误合并成同一下载结果。
    final dedupKey = _downloadKey(asset);
    final active = _activeDownloadFutures[dedupKey];
    if (active != null) return active;
    for (final q in _downloadQueue) {
      if (q.dedupKey == dedupKey) return q.done.future;
    }
    final done = Completer<String>();
    _downloadQueue.add((
      name: asset.name,
      repoFullName: repoFullName ?? '',
      dedupKey: dedupKey,
      fileName: downloadedFileName(asset),
      run: run,
      done: done,
    ));
    notifyListeners();
    _pumpDownloadQueue();
    return done.future;
  }

  void _pumpDownloadQueue() {
    final limit = settings.parallelDownloads.clamp(1, 5);
    while (_activeDownloadCount < limit && _downloadQueue.isNotEmpty) {
      // 同落盘文件名在下时该任务继续排队（dest/part 互踩），
      // 跳过它先跑后面可跑的，不让队头堵死并行槽位。
      final idx = _downloadQueue.indexWhere(
        (q) => !_activeDownloadFileNames.contains(q.fileName),
      );
      if (idx < 0) return;
      final q = _downloadQueue.removeAt(idx);
      _activeDownloadCount++;
      _activeDownloadFileNames.add(q.fileName);
      _activeDownloadFutures[q.dedupKey] = q.done.future;
      notifyListeners();
      q.run().then(
        (v) {
          _activeDownloadCount--;
          _activeDownloadFileNames.remove(q.fileName);
          _activeDownloadFutures.remove(q.dedupKey);
          if (!q.done.isCompleted) q.done.complete(v);
          _pumpDownloadQueue();
        },
        onError: (Object e, StackTrace st) {
          _activeDownloadCount--;
          _activeDownloadFileNames.remove(q.fileName);
          _activeDownloadFutures.remove(q.dedupKey);
          if (!q.done.isCompleted) q.done.completeError(e, st);
          _pumpDownloadQueue();
        },
      );
    }
  }

  Future<String> _downloadAssetNow(
    ReleaseAsset asset, {
    String? repoFullName,
    String? tag,
    String? packageName,
    String? expectedPackageName,
    String line = 'auto', // auto / direct / mirror（自定义安装）
    bool? autoInstall,
    String installMethod = 'installer', // installer=跟随设置 / system/root/shizuku/thirdParty/openWith/downloadOnly
    int? connectionsOverride,
    bool forUpdate =
        false, // 更新意图：自动更新路径全入口传 true，下载包不高于已装则停装明示+缓存失效；手动显式选旧版不传、降级放行
  }) async {
    // 并行首个任务才清全局安装提示；并行中后启动的任务
    // 不清掉先完成任务的停装明示（单槽防串扰）。
    if (_activeDownloadCount <= 1) {
      installBlockReason = null;
      installNotice = null;
    }
    // 任务记录先落盘（208）：进程被杀后启动能恢复
    // 任务卡续传；失败保留、成功清除（62）。任务卡单槽：
    // 已被别的并行任务占用时不覆盖（失败时再认领，见 catch）。
    if (downloadTask == null || downloadTask!.assetUrl == asset.url) {
      downloadTask = DownloadTaskRecord(
        assetName: asset.name,
        assetUrl: asset.url,
        assetSize: asset.size,
        assetDigest: asset.digest,
        assetUpdatedAt: asset.updatedAt,
        repo: repoFullName ?? '',
        tag: tag ?? '',
        packageName: packageName ?? '',
        expectedPackageName: expectedPackageName ?? '',
        line: line,
        autoInstall: autoInstall,
        installMethod: installMethod,
        forUpdate: forUpdate,
        total: asset.size,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      restoredDownloadTask = false;
      _persistDownloadTask();
    }
    notifyListeners();
    final cancelToken = DownloadCancelToken();
    _activeCancelTokens[_downloadKey(asset)] = cancelToken;
    final dest = _downloadedFile(asset);
    // 本任务进度发布助手：写自己的槽 + 全局最新槽，
    // 并行时不串扰别的应用进度条。
    void publish(DownloadState state) {
      download.value = _publishDownloadProgress(asset, state);
    }

    publish(
      DownloadState(
        fileName: asset.name,
        repoFullName: repoFullName ?? '',
        total: asset.size,
        running: true,
        // 风险弹窗/早期检查前不假装连接中：先准备阶段。
        status: tr('准备下载…', 'Preparing download…'),
      ),
    );
    try {
      // 更新意图下载前防线（找茬 P1-7/P1-8）：已知资产包
      // versionCode 不高于已装时不再重复下载/提示，直接
      // 明示停下并让更新缓存失效；zip 更新解析资产文件名
      // 版本，明确旧于已装时不下载。手动显式选旧版不传
      // forUpdate，不受此拦。
      if (forUpdate) {
        final parsedEarly = githubReleaseFromUrl(asset.url);
        final repoEarly = (repoFullName != null && repoFullName.contains('/'))
            ? repoFullName
            : parsedEarly?.fullName;
        final tagEarly = (tag != null && tag.isNotEmpty)
            ? tag
            : (parsedEarly?.tag ?? '');
        if (!installedLoaded) {
          installedApps = await PlatformBridge.instance.installedApps();
          installedLoaded = true;
        }
        final targetPkg =
            packageName ??
            expectedPackageName ??
            (repoEarly == null
                ? null
                : repoEarly.toLowerCase() == selfRepo.toLowerCase()
                ? selfPackage
                : linkedAppForRepo(repoEarly)?.packageName);
        InstalledApp? installedTarget;
        for (final app in installedApps) {
          if (app.packageName == targetPkg) installedTarget = app;
        }
        final installedVc = [
          installedTarget?.versionCode ?? 0,
          if (targetPkg == selfPackage) selfVersionCode,
        ].fold(0, (m, v) => v > m ? v : m);
        String? stopNotice;
        var stopClearsUpdate = true;
        var stopAssetVc = 0;
        var knownVcEarly = 0;
        if (asset.isApk && repoEarly != null && targetPkg != null) {
          _refreshBackgroundUpdateRecords();
          knownVcEarly = knownAssetVersionCode(
            packageName: targetPkg,
            fullName: repoEarly,
            tag: tagEarly,
            assetName: asset.name,
            assetUrl: asset.url,
            assetSize: asset.size,
            assetDigest: asset.digest,
            assetUpdatedAt: asset.updatedAt,
            installedVersionCode: installedVc,
          );
          final veto = backgroundVetoFor(
            packageName: targetPkg,
            fullName: repoEarly,
            tag: tagEarly,
            asset: asset,
            installedVersionCode: installedVc,
          );
          final vetoBlock = veto == null
              ? null
              : vetoRiskBlock(_recordStr(veto, 'reason'));
          if (veto != null && vetoBlock != null) {
            // 签名/digest 类校验否决（此前「就没有下载」
            // 的阻断点）：已装更新读不到签名不弹窗、清
            // 否决直接继续下载安装；其余失败弹风险弹窗，
            // 确认后清否决继续下载全流程，取消不下载、
            // 保留否决与更新提示可再点。手动显式选包
            // 不传 forUpdate，不受此拦、下载后照常校验。
            final isSelf = targetPkg == selfPackage;
            if (vetoBlock == InstallBlockReason.fingerprintUnreadable &&
                !isSelf &&
                installedTarget != null) {
              _clearAssetVeto(targetPkg);
            } else if (await _confirmSignatureRisk(
                  SignatureRiskPrompt(
                    block: vetoBlock,
                    packageName: targetPkg,
                    repoFullName: repoEarly,
                    tag: tagEarly,
                    assetName: asset.name,
                    versionCode: _recordInt(veto, 'assetVersionCode'),
                    reason: _recordStr(veto, 'reason'),
                    isSelfUpdate: isSelf,
                    expectedDigest: asset.digest,
                  ),
                ) !=
                SignatureRiskChoice.cancel) {
              _clearAssetVeto(targetPkg);
            } else {
              stopAssetVc = _recordInt(veto, 'assetVersionCode');
              stopClearsUpdate = false;
              stopNotice = tr(
                '该资产此前校验失败（${_recordStr(veto, 'reason')}），你已取消无视风险继续，已停止下载；更新提示保留，可再点更新确认',
                'This asset previously failed verification (${_recordStr(veto, 'reason')}); you cancelled continuing at risk, download stopped. The update prompt remains; tap update again to confirm',
              );
            }
          } else if (veto != null) {
            // 非校验类否决（版本/包名/解析/大小等）前台
            // 不重复下载（找茬 P1-7），如实明示。
            stopAssetVc = _recordInt(veto, 'assetVersionCode');
            stopNotice = tr(
              '该资产已校验失败被否决（${_recordStr(veto, 'reason')}），已停止下载，同一资产不再重复提示，新资产发布后自动重试',
              'This asset failed verification and was vetoed (${_recordStr(veto, 'reason')}); download stopped, the same asset will not prompt again, a new asset will be retried automatically',
            );
          } else if (knownVcEarly > 0 &&
              installedVc > 0 &&
              knownVcEarly <= installedVc) {
            stopAssetVc = knownVcEarly;
            stopNotice = tr(
              '该更新包版本（内部版本号 $knownVcEarly）不高于已装版本（内部版本号 $installedVc），已停止下载安装，更新提示已清除',
              'This update package (内部版本号 $knownVcEarly) is not newer than installed (内部版本号 $installedVc); download and installation stopped, update prompt cleared',
            );
          }
        } else if (!asset.isApk &&
            asset.name.toLowerCase().endsWith('.zip') &&
            installedTarget != null) {
          final zipVersion = assetNameVersion(asset.name);
          final zipCmp = zipVersion == null
              ? null
              : compareVersionTags(zipVersion, installedTarget.versionName);
          if (zipCmp != null && zipCmp < 0) {
            stopNotice = tr(
              'zip 资产版本 $zipVersion 旧于已装 ${installedTarget.versionName}，已停止下载，更新提示已清除',
              'ZIP asset version $zipVersion is older than installed ${installedTarget.versionName}; download stopped, update prompt cleared',
            );
          }
        }
        if (stopNotice != null) {
          installNotice = stopNotice;
          installBlockReason = stopNotice;
          if (stopClearsUpdate && targetPkg != null && repoEarly != null) {
            _markUpdateStoppedAsNonUpgrade(
              packageName: targetPkg,
              fullName: repoEarly,
              tag: tagEarly,
              assetVersionCode: stopAssetVc,
              installedVersionCode: installedVc,
              asset: asset.isApk ? asset : null,
            );
          }
          publish(
            DownloadState(
              fileName: asset.name,
              repoFullName: repoFullName ?? '',
              total: asset.size,
              status: stopNotice,
            ),
          );
          // 被否决/非升级停下不是下载失败，不留任务卡。
          _clearDownloadTaskFor(asset);
          return dest.path;
        }
        if (asset.isApk && installedVc > 0 && knownVcEarly <= 0) {
          // 下载前明示未知态（找茬 P1-5/P1-6）：包
          // versionCode 未知，本次下载即复核，下载后
          // 解析确认高于已装才安装；不高于已装停装
          // 并记录，同一资产不再重复提示/下载。
          publish(
            DownloadState(
              fileName: asset.name,
              repoFullName: repoFullName ?? '',
              total: asset.size,
              running: true,
              status: tr(
                '选线连接中…（安装包内部版本号未知，先下载、装前复核）',
                'Selecting route… (package versionCode unknown; downloading first, verifying before install)',
              ),
            ),
          );
        }
      }
      // 已下载复用：绑定 repo/tag/大小一致才复用（防同名同大小装错包），
      // 有 digest 再验 SHA-256，哈希对不上删文件重下。
      var reused = isDownloaded(
        asset,
        repo: repoFullName ?? '',
        tag: tag ?? '',
      );
      // 复用校验的 digest：资产自带优先；资产无 digest（后端
      // 列表）时用保存记录里的 digest 验文件，文件被同大小
      // 替换也能发现（旧逻辑只验资产 digest，记录 digest
      // 存了却从不校验）。
      final savedDigest =
          '${downloadedPackages[downloadedFileName(asset)]?['digest'] ?? ''}';
      var verifiedDigest = asset.digest.isNotEmpty
          ? asset.digest
          : (reused ? savedDigest : '');
      if (reused && !await _verifyDigest(dest, verifiedDigest)) {
        reused = false;
        try {
          await dest.delete();
        } catch (_) {}
        downloadedPackages.remove(downloadedFileName(asset));
        _writeJson('downloaded_packages.json', downloadedPackages);
        verifiedDigest = asset.digest;
      }
      if (!reused) {
        // 线路顺序按设置镜像优先级：已开启下载镜像（最多 12 个，
        // 后端探活不可用 的跳过）→ 直连；失败自动回退。
        // 自定义选「镜像」视为明确同意走镜像；自动模式仍受
        // mirrorEnabled 总开关约束，不绕过风险确认。
        final urls = <String>[];
        // URL -> 线路 id：下载时按探针吞吐评分给每条候选
        // 预期吞吐，低速相对阈值换线据此定阈值。
        final urlRouteIds = <String, String>{asset.url: 'direct'};
        // 用户手动添加的自定义镜像/加速线路生成的 URL
        // （来源追踪）：只有这些进明文 HTTP 标记集，
        // 内置/后端补充/高校/直连 URL 永不标记。
        final userCustomUrls = <String>{};
        bool isUserCustomRoute(AccelRoute route) =>
            route.isCustom ||
            (route.template.isNotEmpty &&
                settings.accelServiceAddresses.values.contains(route.template));
        // GitHub 镜像只适用于 GitHub 地址：浏览器下载的任意
        // 网页文件走镜像既下不到、又把地址发给第三方镜像，
        // 非 GitHub 地址一律直连（自定义选镜像也不例外）。
        final assetHost = Uri.tryParse(asset.url)?.host.toLowerCase() ?? '';
        final isGithubAsset =
            assetHost == 'github.com' ||
            assetHost.endsWith('.github.com') ||
            assetHost.endsWith('.githubusercontent.com');
        // 官方优先（lhj 定版）：自动模式默认先走官方直连，
        // 失败或 20 秒零数据后真切换到按连接延迟排序的镜像源；
        // 镜像自动切换关且未开镜像时只走官方。显式选镜像则
        // 镜像在前、官方兜底。
        // 镜像总开关是硬约束：关了就绝不走镜像池（加速线路
        // 单独组装，不借镜像兜底）；自动切换只是镜像开着时
        // 是否多线切换，不能单独把镜像打开。
        final useMirrors =
            isGithubAsset &&
            (line == 'mirror' || (line == 'auto' && settings.mirrorEnabled));
        final mirrorUrls = <String>[];
        if (useMirrors) {
          // 多线路切换：自动切换开，或用户显式选了镜像线路
          // （镜像重试/自定义安装）时，至多 12 个镜像依次切换、
          // 最终回退直连；自动模式且自动切换关才只走首选镜像。
          final multiLine = settings.mirrorAutoSwitch || line == 'mirror';
          var ordered = resolveMirrors(
            settings.mirrorOrder,
            settings.mirrorDisabled,
            forDownload: true,
          );
          if (multiLine) {
            try {
              // 选线不串行干等后端：900ms 没回来就用内置
              // 目录先开始下载，后端列表后台继续刷新缓存
              // 供下次用（复核/选线与下载并行，不卡 0%）。
              final probed = await Api.instance.mirrors().timeout(
                const Duration(milliseconds: 900),
                onTimeout: () => const <Mirror>[],
              );
              final down = {
                for (final m in probed)
                  if (m.status == 'down') m.id,
              };
              ordered = ordered.where((m) => !down.contains(m.id)).toList();
              // 后端补充镜像转正后才入下载池（审计 P0
              // 观察门控），未转正绝不参与选线。
              ordered.addAll(
                probed.where(
                  (m) =>
                      backendWatchMirrorIds.contains(m.id) &&
                      isWatchPromoted(m.id) &&
                      m.status != 'down' &&
                      m.supportsDownload,
                ),
              );
            } catch (_) {}
          }
          // 按进软件时后台测得的连接延迟排序（低延迟在前，
          // 测失败/未测的保持原优先级排后）。
          ordered = sortMirrorsByLatency(ordered);
          final custom = activeMirror;
          if (custom != null &&
              !builtinMirrors.any((m) => m.urlTemplate == custom.urlTemplate)) {
            final customUrl = custom.apply(asset.url);
            mirrorUrls.add(customUrl);
            urlRouteIds[customUrl] = custom.id;
            userCustomUrls.add(customUrl);
          }
          final limit = multiLine ? 150 : 1; // 150镜像默认开全入候选
          for (final m in ordered.take(limit)) {
            final u = m.apply(asset.url);
            if (!mirrorUrls.contains(u)) {
              mirrorUrls.add(u);
              urlRouteIds[u] = m.id;
            }
          }
        }
        if (line == 'mirror' && isGithubAsset) {
          if (mirrorUrls.isEmpty) {
            throw ApiException(
              tr(
                '没有已开启的下载镜像，先在设置镜像优先级里开启一个',
                'There is no open download mirror. First open one in setting mirror priority.',
              ),
            );
          }
          urls.addAll(mirrorUrls);
          urls.add(asset.url);
        } else if (line == 'direct' || !isGithubAsset) {
          urls.add(asset.url);
        } else if (settings.accelEnabled &&
            Accelerator.instance.selected(AccelUse.download).id != 'direct') {
          // 加速开启且测速选出非直连线路：所选线路优先，官方
          // 直连随后；镜像只有总开关开着时才作兜底加入。
          final route = Accelerator.instance.selected(AccelUse.download);
          final routeUrl = route.apply(asset.url);
          // 用户定版：下载优先直连且等待更长，直连失败
          // 再走加速/镜像（显式选镜像除外）。
          urls.add(asset.url);
          urls.add(routeUrl);
          urlRouteIds[routeUrl] = route.id;
          if (isUserCustomRoute(route)) userCustomUrls.add(routeUrl);
          // 加速其余候选也作兜底（旧实现只用所选一条，关
          // 镜像时只剩加速+直连 2 条，所选一死无路可换）。
          for (final cand
              in Accelerator.instance.candidates(AccelUse.download).take(6)) {
            final u = cand.apply(asset.url);
            if (!urls.contains(u)) {
              urls.add(u);
              urlRouteIds[u] = cand.id;
            }
            if (isUserCustomRoute(cand)) userCustomUrls.add(u);
          }
          for (final u in mirrorUrls) {
            if (!urls.contains(u)) urls.add(u);
          }
        } else if (settings.mirrorEnabled &&
            !settings.mirrorAutoSwitch &&
            mirrorUrls.isNotEmpty) {
          // 优先直连，首选镜像兜底（用户定版）。
          urls.add(asset.url);
          urls.addAll(mirrorUrls);
        } else {
          // 官方优先；镜像开着时按延迟真切换兜底，关着只直连。
          urls.add(asset.url);
          urls.addAll(mirrorUrls);
        }
        // 高校定向（beta34，默认开、命中才走）：至多 2 次
        // HEAD 探 TUNA/NJU github-release，200 且大小一致才
        // 插队（官方优先时排直连之后），通用池回退不变；
        // 下载仍走大小/digest 校验，错版会被引擎换线拦截。
        if (useMirrors) {
          final uniAsset = parseGithubReleaseAsset(asset.url);
          if (uniAsset != null) {
            // 高校探测同样短超时 hedge：900ms 没命中就先
            // 按通用池下载，不串行等满探测超时。
            final hit = await probeUniversityMirror(
              uniAsset,
              expectedSize: asset.size,
              cache: _universityNegativeCache,
            ).timeout(const Duration(milliseconds: 900), onTimeout: () => null);
            if (hit != null && !urls.contains(hit)) {
              urls.insert(urls.firstOrNull == asset.url ? 1 : 0, hit);
            }
          }
        }
        // 下载过程中并行后台测其余镜像连通性（2 并发小
        // 样本内容校验，不抢下载带宽）；测完按延迟重排
        // 尚未尝试的后续线路，当前线变慢换线时切已测通
        // 快线，已下分片保留。
        // 后台测速完成标记：引擎换线前经 reorderRemaining
        // 回调只重排尚未尝试线路（旧实现直接改 urls：
        // 竞速后引擎已换新列表改了无效，未竞速时把已试
        // 线路排回队列重复尝试/跳过未试）。
        var backgroundProbeDone = false;
        if (useMirrors && urls.length > 1) {
          final probePool = resolveMirrors(
            settings.mirrorOrder,
            settings.mirrorDisabled,
            forDownload: true,
            includeUnpromotedWatch: true,
          ).take(24).toList();
          unawaited(
            probeMirrorLatency(probePool, duringDownload: true)
                .then((_) {
                  backgroundProbeDone = true;
                })
                .catchError((_) {}),
          );
        }
        // 进度节流防抽搐：引擎高频回调只 250ms 发布一次
        // 到 UI（阶段/状态/线程数变化与下满立即发布），
        // 速度文字不再每帧跳、列表不再整页重排。
        var lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
        var lastProgressKey = '';
        var raceResults = const <RaceResult>[];
        var raceLines = const <RaceLineProgress>[];
        await Api.instance.download(
          urls,
          dest,
          expectedSize: asset.size,
          // 引擎内逐线路校验 digest：镜像给错包换下一条线路，
          // 不等全部下完才在安装前发现。
          expectedDigest: asset.digest,
          connections:
              connectionsOverride ??
              ((packageName == selfPackage ||
                      expectedPackageName == selfPackage ||
                      repoFullName == selfRepo)
                  ? 4
                  : settings.downloadThreads),
          cancelToken: cancelToken,
          onRaceSnapshot: (results, lines) {
            raceResults = results;
            raceLines = lines;
          },
          // 明文 HTTP 只放行用户自加自定义线路生成的 URL
          // （见 approvedPlainHttpDownloadUrls），其余
          // http 线路下载器逐条拒绝并明示。
          userApprovedPlainHttpUrls: approvedPlainHttpDownloadUrls(
            candidateUrls: urls,
            userCustomUrls: userCustomUrls,
          ),
          // 各候选预期吞吐（探针小样本评分，无样本 0 走
          // 48KB/s 绝对下限）：持续低速相对阈值换线。
          expectedBps: [
            for (final u in urls) routeThroughputBps[urlRouteIds[u]] ?? 0,
          ],
          routeLatencies: [
            for (final u in urls) routeLatencyMs[urlRouteIds[u]],
          ],
          reorderRemaining: (remaining) {
            if (!backgroundProbeDone) return remaining;
            backgroundProbeDone = false;
            final indexed = [
              for (var i = 0; i < remaining.length; i++) (i, remaining[i]),
            ];
            int latencyOf(String u) {
              final v = routeLatencyMs[urlRouteIds[u]];
              return (v == null || v < 0) ? 1 << 30 : v;
            }

            indexed.sort((a, b) {
              final c = latencyOf(a.$2).compareTo(latencyOf(b.$2));
              return c != 0 ? c : a.$1.compareTo(b.$1);
            });
            return [for (final e in indexed) e.$2];
          },
          onProgress:
              (
                downloaded,
                total,
                speedBps,
                status, [
                segments = const [],
                threads = const [],
                phase = 'downloading',
              ]) {
                final now = DateTime.now();
                final key = '$phase|$status|${threads.length}';
                final doneNow = total > 0 && downloaded >= total;
                if (!doneNow &&
                    key == lastProgressKey &&
                    now.difference(lastProgressAt).inMilliseconds < 250) {
                  return;
                }
                lastProgressAt = now;
                lastProgressKey = key;
                publish(
                  DownloadState(
                    fileName: asset.name,
                    repoFullName: repoFullName ?? '',
                    downloaded: downloaded,
                    total: effectiveDownloadTotal(
                      downloaded: downloaded,
                      reportedTotal: total,
                      assetSize: asset.size,
                    ),
                    running: true,
                    speedBps: speedBps,
                    status: status,
                    segments: segments,
                    threads: threads,
                    phase: phase,
                    race: raceResults,
                    raceLines: raceLines,
                  ),
                );
              },
        );
      }
      // 下载阶段不再重复校验：新下载已由引擎逐线路验过
      // digest（合并同遍哈希），复用路径已在上方验过。
      // 安装前签名校验在下方统一做（verifyApkForInstall
      // 带 digest 时会在后台 isolate 复核哈希，属审计
      // P0 必需成本，不在主 isolate 阻塞界面）。
      // 忙碌守卫在安装完成前不释放：running 保持 true 到安装结束。
      publish(
        DownloadState(
          fileName: asset.name,
          repoFullName: repoFullName ?? '',
          downloaded: asset.size,
          total: asset.size,
          running: true,
          donePath: dest.path,
          phase: 'installing',
          status: reused
              ? tr(
                  '已下载，正在校验签名并准备安装…',
                  'Downloaded; verifying signature before install…',
                )
              : tr(
                  '下载完成，正在校验签名并准备安装…',
                  'Download complete; verifying signature before install…',
                ),
        ),
      );
      // 仓库来源：调用方传的优先；没传时从 GitHub Release
      // 资产地址解析（浏览器下载手动装也认仓），不靠识别猜。
      final parsedRelease = githubReleaseFromUrl(asset.url);
      final effectiveRepo = (repoFullName != null && repoFullName.contains('/'))
          ? repoFullName
          : parsedRelease?.fullName;
      final effectiveTag = (tag != null && tag.isNotEmpty)
          ? tag
          : (parsedRelease?.tag ?? '');
      // Windows 本机可装资产（exe/msi/msix/zip/7z/portable）
      // 与 APK 同等进安装链；其他系统资产只下载保存。
      final windowsInstallable =
          Platform.isWindows && isWindowsInstallable(asset.name);
      final shouldInstall =
          (asset.isApk || windowsInstallable) &&
          (autoInstall ?? settings.autoInstall);
      // 安装方式：installer 跟随设置（系统默认/Root/Shizuku/第三方）。
      final method = installMethod == 'installer'
          ? settings.installMethod
          : installMethod;
      var willInstall = shouldInstall && method != 'downloadOnly';
      // 已知仓库的 APK 无论是否自动安装都解析包内包名并记进
      // 已下载记录：关自动安装/仅下载后手动装，刷新时也能
      // 按记录确定性关联。发起安装时包名 fail-closed：
      // 解析失败/与预期不一致一律停止安装且不关联。
      // 调用方声明的 packageName 只作预期参考，绝不冒充
      // APK 真实包名写入关联。
      String parsedPkg = '';
      String parsedVersionName = '';
      int parsedVersionCode = 0;
      List<String> parsedFingerprints = const [];
      if (asset.isApk && (willInstall || forUpdate || effectiveRepo != null)) {
        final apkInfo = await PlatformBridge.instance.apkPackageInfo(dest.path);
        final pkg = apkInfo?.packageName ?? '';
        final expected = expectedPackageName ?? packageName;
        if (pkg.isEmpty) {
          if (willInstall) {
            installNotice = tr(
              '无法解析下载包的包名，已停止安装，安装包已保留',
              'Could not parse the package name of the downloaded APK; installation stopped, package kept',
            );
            installBlockReason = installNotice;
            willInstall = false;
          }
        } else if (expected != null && pkg != expected) {
          installNotice = tr(
            '下载包包名 $pkg 与预期 $expected 不同，已停止安装且未自动关联',
            'The download package name $pkg is different from the expected $expected; installation stopped and not automatically associated.',
          );
          installBlockReason = installNotice;
          willInstall = false;
        } else {
          parsedPkg = pkg;
          parsedVersionName = apkInfo?.versionName ?? '';
          parsedVersionCode = apkInfo?.versionCode ?? 0;
          parsedFingerprints = apkInfo?.signingFingerprints ?? const [];
          // 降级防线全入口（lhj 2026-12-25 HMA-OSS、找茬
          // P1-8）：更新意图下不分自动安装/仅下载/打开方式，
          // 下载包 versionCode 低于已装同包即停装明示、不写
          // 待确认、安装包保留，并让更新缓存失效不重复提示
          // （P1-7）；versionCode 相等但 tag 声称新版同样
          // 不是可装更新，停装明示（同 tag 同 versionCode
          // 重装放行）。手动显式选旧版不传 forUpdate，放行。
          var stoppedAsNonUpgrade = false;
          if (forUpdate) {
            if (!installedLoaded) {
              installedApps = await PlatformBridge.instance.installedApps();
              installedLoaded = true;
            }
            InstalledApp? installedApp;
            for (final app in installedApps) {
              if (app.packageName == pkg) installedApp = app;
            }
            final installedVc = [
              installedApp?.versionCode ?? 0,
              if (pkg == selfPackage) selfVersionCode,
            ].fold(0, (m, v) => v > m ? v : m);
            final installedName =
                installedApp?.versionName ??
                (pkg == selfPackage ? selfVersion : '');
            final tagCmp = effectiveTag.isEmpty || installedName.isEmpty
                ? null
                : compareVersionTags(effectiveTag, installedName);
            final downgrade = isDowngradePackage(
              apkVersionCode: parsedVersionCode,
              installedVersionCode: installedVc,
            );
            final sameVcNotUpgrade =
                parsedVersionCode > 0 &&
                parsedVersionCode == installedVc &&
                tagCmp != 0;
            if (downgrade || sameVcNotUpgrade) {
              stoppedAsNonUpgrade = true;
              installNotice = downgrade
                  ? tr(
                      '下载包版本（内部版本号 $parsedVersionCode）低于已装版本（内部版本号 $installedVc），已停止安装，安装包已保留，更新提示已清除',
                      'Downloaded package (内部版本号 $parsedVersionCode) is older than installed (内部版本号 $installedVc); installation stopped, package kept, update prompt cleared',
                    )
                  : tr(
                      '下载包内部版本号 $parsedVersionCode 与已装相同，不是可安装的更新，已停止安装，安装包已保留，更新提示已清除',
                      'Downloaded package 内部版本号 $parsedVersionCode equals installed; not an installable update, installation stopped, package kept, update prompt cleared',
                    );
              installBlockReason = installNotice;
              willInstall = false;
              if (effectiveRepo != null) {
                _markUpdateStoppedAsNonUpgrade(
                  packageName: pkg,
                  fullName: effectiveRepo,
                  tag: effectiveTag,
                  assetVersionCode: parsedVersionCode,
                  installedVersionCode: installedVc,
                  asset: asset,
                );
              }
            }
          }
          // 停装明示不被包名核实文案覆盖（旧逻辑会盖掉降级提示）。
          if (!stoppedAsNonUpgrade &&
              expectedPackageName != null &&
              pkg == expectedPackageName) {
            installNotice = tr(
              '包名核实一致，装好后自动关联并收录到应用库',
              'The package names are verified to be consistent. After installation, they are automatically associated and included in the library.',
            );
          }
        }
      }
      if (effectiveRepo != null) {
        final known = recoKnownRepo(effectiveRepo);
        if (known != null) {
          recoRememberAssets(known, [asset]);
          // 下载完成按真实落盘结果埋点（点按钮不算）。
          if (!reused) {
            recoEvent(known, RecoEventType.downloadComplete);
            HapticsService.instance.play(HapticKind.downloadDone);
          }
        }
      }
      _recordDownloaded(
        asset,
        effectiveRepo,
        effectiveTag,
        verifiedDigest: verifiedDigest,
        packageName: parsedPkg,
        apkVersionName: parsedVersionName,
        apkVersionCode: parsedVersionCode,
      );
      // 下载完成后校验/解析期间点取消：不再拉起安装。
      // 已下载记录已落盘，之后手动装仍能按记录关联。
      if (cancelToken.isCancelled) {
        publish(
          DownloadState(
            fileName: asset.name,
            repoFullName: repoFullName ?? '',
            downloaded: asset.size,
            total: asset.size,
            donePath: dest.path,
            status: tr('已取消安装，安装包已保留', 'Install canceled, package kept'),
          ),
        );
        _clearDownloadTaskFor(asset);
        return dest.path;
      }
      // 签名校验与拉起安装串行化（批 C）：并行下载各自下完
      // 后逐个验签/弹窗/拉起安装器，不叠弹窗不抢 UAC；
      // 仅下载（不安装）也进链导出副本，防同名导出互踩。
      if (willInstall && installQueueCount > 0) {
        publish(
          DownloadState(
            fileName: asset.name,
            repoFullName: repoFullName ?? '',
            downloaded: asset.size,
            total: asset.size,
            running: true,
            donePath: dest.path,
            phase: 'installing',
            status: tr(
              '下载完成，等待前一个应用验签/安装…',
              'Download complete; waiting for the previous verification/install…',
            ),
          ),
        );
      }
      var installCancelled = false;
      String? localBlockReason;
      await _serializedInstall(() async {
        // 排队等安装期间点取消：不再验签/拉起，包保留可手动装。
        if (cancelToken.isCancelled) {
          installCancelled = true;
          return;
        }
        // 安装前签名/digest 校验（含复用已下载包路径）：
        // 在写关联与拉起任何安装方式（含静默）之前统一
        // 校验；已装更新读不到签名不弹窗直通，正常通过
        // 不弹窗，其余失败弹风险弹窗确认才放行，取消
        // 停装明示、不写关联、安装包保留。digest 取已
        // 核实的 verifiedDigest（资产自带或复用记录值）。
        var signatureRiskConfirmed = false;
        if (willInstall && asset.isApk) {
          if (parsedPkg.isEmpty) {
            installNotice = tr(
              '无法解析下载包的包名，已停止安装，安装包已保留',
              'Could not parse the package name of the downloaded APK; installation stopped, package kept',
            );
            installBlockReason = installNotice;
            localBlockReason = installNotice;
            willInstall = false;
          } else {
            final result = await _verifyInstallSignature(
              file: dest,
              packageName: parsedPkg,
              expectedDigest: verifiedDigest,
              apkFingerprints: parsedFingerprints,
              repoFullName: effectiveRepo ?? '',
              tag: effectiveTag,
              assetName: asset.name,
              apkVersionName: parsedVersionName,
              apkVersionCode: parsedVersionCode,
            );
            signatureRiskConfirmed = result.confirmedRisk;
            // 复核结论落缓存：同资产不二次复核（装后删包
            // 也不丢结论），digest 变才重验。
            recordVerifiedAsset(
              VerifiedAsset(
                url: asset.url,
                digest: verifiedDigest,
                size: asset.size,
                packageName: parsedPkg,
                versionCode: parsedVersionCode,
                versionName: parsedVersionName,
                repo: effectiveRepo ?? '',
                tag: effectiveTag,
                assetName: asset.name,
                signatureAllowed: result.verification.allowed,
                time: DateTime.now().millisecondsSinceEpoch,
              ),
            );
            if (!result.verification.allowed) {
              installNotice = result.verification.reason;
              installBlockReason = result.verification.reason;
              localBlockReason = result.verification.reason;
              willInstall = false;
            }
          }
        }
        if (!willInstall &&
            shouldInstall &&
            localBlockReason != null &&
            effectiveRepo != null) {
          // 安装被签名/包名校验拦下：记 installFail（0 分也要发，度量）。
          recoEventByFullName(effectiveRepo, RecoEventType.installFail);
          HapticsService.instance.play(HapticKind.failure);
        }
        // 校验后、安装前导出副本：未验包不外泄到公共目录；
        // 仅下载/非 APK 同样导出。失败保留本地不阻断。
        await _exportDownloadedCopy(dest, asset);
        if (willInstall && effectiveRepo != null && parsedPkg.isNotEmpty) {
          if (!installedLoaded) {
            installedApps = await PlatformBridge.instance.installedApps();
            installedLoaded = true;
          }
          // 安装即关联：拉起安装器前直写包名↔仓库，不等装好
          // 确认、更不靠应用库识别；装好刷新后搜索/详情/卡片
          // 立刻显示已安装。
          _recordInstallAssociation(
            packageName: parsedPkg,
            fullName: effectiveRepo,
            tag: effectiveTag,
            assetName: asset.name,
            apkVersionName: parsedVersionName,
            apkVersionCode: parsedVersionCode,
            apkPath: dest.path,
          );
        }
        if (willInstall) {
          publish(
            DownloadState(
              fileName: asset.name,
              repoFullName: repoFullName ?? '',
              downloaded: asset.size,
              total: asset.size,
              running: true,
              donePath: dest.path,
              status: tr('校验通过，正在拉起安装器…', 'Verified, opening installer…'),
            ),
          );
          if (windowsInstallable && !asset.isApk) {
            await installWindowsLocal(dest.path);
          } else {
            await _installByMethod(
              dest.path,
              method,
              signatureRiskConfirmed: signatureRiskConfirmed,
            );
          }
          // 系统/第三方/打开方式是外部安装器：排轮询确认装好
          // 收录；静默安装已在 _collectAfterSilentInstall 确认，
          // 待确认清完时轮询自动停。
          _schedulePendingRecheck();
        }
      });
      if (installCancelled) {
        publish(
          DownloadState(
            fileName: asset.name,
            repoFullName: repoFullName ?? '',
            downloaded: asset.size,
            total: asset.size,
            donePath: dest.path,
            status: tr('已取消安装，安装包已保留', 'Install canceled, package kept'),
          ),
        );
        _clearDownloadTaskFor(asset);
        return dest.path;
      }
      publish(
        DownloadState(
          fileName: asset.name,
          repoFullName: repoFullName ?? '',
          downloaded: asset.size,
          total: asset.size,
          donePath: dest.path,
          status: reused
              ? tr(
                  '已下载，可直接安装',
                  'Already downloaded and can be installed directly',
                )
              : tr('下载完成', 'Download completed'),
        ),
      );
      _clearDownloadTaskFor(asset);
      return dest.path;
    } on DownloadCancelledException {
      final cancelRepo = (repoFullName != null && repoFullName.contains('/'))
          ? repoFullName
          : githubReleaseFromUrl(asset.url)?.fullName;
      if (cancelRepo != null) {
        recoEventByFullName(cancelRepo, RecoEventType.downloadCancel);
      }
      // 主动取消真删干净（用户定版）：目标包、分片
      // .part/.partN、.meta.json、导出副本、已下载记录
      // 与任务卡全删，不保留续传残留。
      _deleteCancelledDownload(dest, asset);
      final cancelError = tr(
        '已取消下载，安装包已删除',
        'Download cancelled and the package has been deleted',
      );
      publish(
        DownloadState(
          fileName: asset.name,
          repoFullName: repoFullName ?? '',
          error: cancelError,
        ),
      );
      _clearDownloadTaskFor(asset);
      notifyListeners();
      throw ApiException(tr('已取消下载', 'Download canceled'));
    } on ApiException catch (e) {
      _failDownloadTask(
        asset,
        e.message,
        repoFullName,
        tag,
        packageName,
        expectedPackageName,
        line,
        autoInstall,
        installMethod,
        forUpdate,
      );
      publish(
        DownloadState(
          fileName: asset.name,
          repoFullName: repoFullName ?? '',
          downloaded:
              _activeDownloadStates[_downloadKey(asset)]?.downloaded ?? 0,
          total:
              _activeDownloadStates[_downloadKey(asset)]?.total ?? asset.size,
          error: e.message,
        ),
      );
      notifyListeners();
      rethrow;
    } catch (e) {
      // 非 ApiException 也复位 running，不永久假死拒绝后续下载。
      final message = humanizeDownloadError(e);
      _failDownloadTask(
        asset,
        message,
        repoFullName,
        tag,
        packageName,
        expectedPackageName,
        line,
        autoInstall,
        installMethod,
        forUpdate,
      );
      publish(
        DownloadState(
          fileName: asset.name,
          repoFullName: repoFullName ?? '',
          downloaded:
              _activeDownloadStates[_downloadKey(asset)]?.downloaded ?? 0,
          total:
              _activeDownloadStates[_downloadKey(asset)]?.total ?? asset.size,
          error: message,
        ),
      );
      notifyListeners();
      throw ApiException(message);
    } finally {
      _activeCancelTokens.remove(_downloadKey(asset));
      final mine = _activeDownloadStates[_downloadKey(asset)];
      if (mine != null && mine.running) {
        publish(
          DownloadState(
            fileName: mine.fileName,
            repoFullName: mine.repoFullName,
            downloaded: mine.downloaded,
            total: mine.total,
            donePath: mine.donePath,
            status: mine.status,
          ),
        );
      }
      // 槽位释放与补位在队列包装层（计数递减后 pump）。
    }
  }

  bool _pendingInstallBusy = false;

  /// 按指定安装方式安装本地 APK：下载后安装与应用库待安装包
  /// 旁置「安装」共用同一链路（自动优先级/Root/Shizuku/Dhizuku/
  /// 第三方/打开方式/系统），不另写一套假安装。
  /// 本地 APK 按指定/设置方式安装（浏览器手动确认后也走这里，
  /// 不再硬编码系统安装器绕过 Shizuku/第三方设置）。

  /// Windows 本地包安装闭环：Authenticode 明示（无效停装）、
  /// 按类型分流（UAC 安装器/msix/解压/portable）、状态记录、
  /// 装后轮询注册表收录。静默只用确证参数，未知走交互。
  Future<void> installWindowsLocal(String path, {bool silent = false}) =>
      _serializedInstall(() => _installWindowsLocalNow(path, silent: silent));

  Future<void> _installWindowsLocalNow(
    String path, {
    bool silent = false,
  }) async {
    final fileName = path.split(RegExp(r'[/\\]')).last;
    final plan = planWindowsInstall(fileName, silent: silent);
    final (status, signer) = await PlatformBridge.instance.authenticodeInfo(
      path,
    );
    final label = authenticodeLabel(status, signer);
    if (status == 'invalid') {
      installNotice = tr(
        '$label，已停止安装，安装包已保留',
        '$label. Installation stopped, package kept',
      );
      throw ApiException(installNotice!);
    }
    final (ok, error) = await PlatformBridge.instance.installWindowsPackage(
      path,
      action: plan.action.name,
      silentArgs: plan.silentArgs,
    );
    if (!ok) {
      installNotice = tr(
        '安装启动失败（$error），安装包已保留，可手动打开重试',
        'Install failed to start ($error); package kept, open it manually to retry',
      );
      throw ApiException(installNotice!);
    }
    installNotice = '${plan.description}。$label';
    notifyListeners();
    _schedulePendingRecheck();
  }

  Future<void> installLocalApk(String path, {String? method}) async {
    if (Platform.isWindows && !path.toLowerCase().endsWith('.apk')) {
      return installWindowsLocal(path);
    }
    return _serializedInstall(() => _installLocalApkNow(path, method: method));
  }

  Future<void> _installLocalApkNow(String path, {String? method}) async {
    // 浏览器下载手动确认安装：先解析包内包名（fail-closed），
    // 再按已下载记录绑定仓库（记录没有时按记录里的 GitHub
    // Release 地址解析）直写关联+待确认，不靠识别猜。
    final apkInfo = await PlatformBridge.instance.apkPackageInfo(path);
    final pkg = apkInfo?.packageName ?? '';
    if (pkg.isEmpty) {
      throw ApiException(
        tr(
          '无法解析安装包的包名，已停止安装，安装包已保留',
          'Could not parse the package name of the APK; installation stopped, package kept',
        ),
      );
    }
    final fileName = path.split('/').last;
    final record = downloadedPackages[fileName];
    // 关联判定（审计：文件名误关联）：同名命中记录不算
    // 证据，记录包名/版本码/大小须与包内真实值一致
    // （localApkMatchesDownloadRecord）才认仓库关联与
    // 记录 digest 锚点；不匹配只按普通本地包走签名
    // 校验，不写关联、不拿同名记录的 digest 误拦/误放。
    final file = File(path);
    final recordMatches = localApkMatchesDownloadRecord(
      record: record,
      parsedPackageName: pkg,
      parsedVersionCode: apkInfo?.versionCode ?? 0,
      fileSize: file.existsSync() ? file.lengthSync() : -1,
    );
    var repo = '';
    var tag = '';
    if (recordMatches) {
      repo = '${record?['repo'] ?? ''}';
      tag = '${record?['tag'] ?? ''}';
      if (!repo.contains('/')) {
        final parsed = githubReleaseFromUrl('${record?['url'] ?? ''}');
        if (parsed != null) {
          repo = parsed.fullName;
          if (tag.isEmpty) tag = parsed.tag;
        }
      }
    }
    // 安装前签名/digest 校验：在写关联与拉起任何安装
    // 方式（含静默）之前；失败弹风险弹窗确认才放行，
    // 取消明示 reason 并抛错停装、不写关联、包保留。
    final result = await _verifyInstallSignature(
      file: file,
      packageName: pkg,
      expectedDigest: recordMatches ? '${record?['digest'] ?? ''}' : '',
      apkFingerprints: apkInfo?.signingFingerprints ?? const [],
      repoFullName: repo,
      tag: tag,
      assetName: fileName,
      apkVersionName: apkInfo?.versionName ?? '',
      apkVersionCode: apkInfo?.versionCode ?? 0,
    );
    if (!result.verification.allowed) {
      installNotice = result.verification.reason;
      throw ApiException(result.verification.reason);
    }
    if (repo.contains('/')) {
      if (!installedLoaded) {
        installedApps = await PlatformBridge.instance.installedApps();
        installedLoaded = true;
      }
      _recordInstallAssociation(
        packageName: pkg,
        fullName: repo,
        tag: tag,
        assetName: '${record?['assetName'] ?? fileName}',
        apkVersionName: apkInfo?.versionName ?? '',
        apkVersionCode: apkInfo?.versionCode ?? 0,
        apkPath: path,
      );
    }
    await _installByMethod(
      path,
      method ?? settings.installMethod,
      signatureRiskConfirmed: result.confirmedRisk,
    );
    _schedulePendingRecheck();
  }

  Future<void> _installByMethod(
    String path,
    String method, {
    bool signatureRiskConfirmed = false,
  }) async {
    // Windows：安卓 Root/Shizuku/Dhizuku/第三方安装器已删除。
    if (!path.toLowerCase().endsWith('.apk')) {
      return installWindowsLocal(path);
    }
    throw ApiException(
      tr(
        'Windows 版不安装 APK，包已保留',
        'APK installation is not supported on Windows; package kept',
      ),
    );
  }

  /// 应用库未安装包列表旁置「安装」：用已下载的本地包按设置安装方式
  /// 重新拉起/静默安装，不重新下载。定位必须同时命中已下载记录
  /// （仓库/版本绑定）与包内包名/版本核实，文件被清理或同名包被
  /// 别的仓库覆盖时如实报错并保留记录，绝不装错包。
  Future<void> installPendingInstall(PendingInstall pending) async {
    if (_pendingInstallBusy) {
      throw ApiException(
        tr(
          '已有安装在进行，请等它完成',
          'An installation is already in progress; wait for it to finish.',
        ),
      );
    }
    if (_activeDownloadFileNames.contains(
      safeDownloadFileName(pending.assetName),
    )) {
      throw ApiException(
        tr(
          '这个安装包正在下载中，下完后再安装',
          'This package is still downloading; install it after it finishes.',
        ),
      );
    }
    _pendingInstallBusy = true;
    try {
      await _serializedInstall(() => _installPendingInstallNow(pending));
    } finally {
      _pendingInstallBusy = false;
    }
  }

  Future<void> _installPendingInstallNow(PendingInstall pending) async {
    try {
      if (!pending.assetName.toLowerCase().endsWith('.apk') &&
          !(Platform.isWindows && isWindowsInstallable(pending.assetName))) {
        throw ApiException(
          tr(
            '这条记录没有可安装的包，请进仓库详情重新下载',
            'There is no installable package for this record. Please go to the repository details to download again.',
          ),
        );
      }
      final safeName = safeDownloadFileName(pending.assetName);
      // 真实路径优先（后台私有目录/唯一前缀文件名），
      // 旧记录无 apkPath 才按 assetName 重构。
      final file =
          pending.apkPath.isNotEmpty && File(pending.apkPath).existsSync()
          ? File(pending.apkPath)
          : File('$downloadDir/$safeName');
      final record =
          downloadedPackages[file.path.split('/').last] ??
          downloadedPackages[safeName];
      if ((record == null && pending.apkPath.isEmpty) ||
          !file.existsSync() ||
          file.lengthSync() <= 0) {
        throw ApiException(
          tr(
            '安装包文件已不存在（可能已被清理），请进仓库详情重新下载',
            'The APK package file no longer exists (it may have been cleaned), please go to the repository for details and download it again.',
          ),
        );
      }
      final recordedSize = record?['size'];
      if (record != null &&
          ('${record['repo'] ?? ''}' != pending.fullName ||
              (pending.tag.isNotEmpty &&
                  '${record['tag'] ?? ''}' != pending.tag) ||
              (recordedSize is num &&
                  recordedSize.toInt() > 0 &&
                  file.lengthSync() != recordedSize.toInt()))) {
        throw ApiException(
          tr(
            '本地安装包与这条记录不一致，已停止安装，请进仓库详情重新下载',
            'The local APK package is inconsistent with this record. The installation has been stopped. Please go to the repository for details and download again.',
          ),
        );
      }
      if (Platform.isWindows &&
          !pending.assetName.toLowerCase().endsWith('.apk')) {
        await installWindowsLocal(file.path);
        return;
      }
      // 保存的 digest 在下方签名校验里一并真校验
      // （verifyApkForInstall）：文件被同大小替换（包名/
      // 版本都伪造一致）时靠哈希拦截，不再单独先算一遍。
      final savedDigest = '${record?['digest'] ?? ''}';
      final apkInfo = await PlatformBridge.instance.apkPackageInfo(file.path);
      if (apkInfo == null || apkInfo.packageName != pending.packageName) {
        throw ApiException(
          tr(
            '本地安装包包名核实不通过，已停止安装，请进仓库详情重新下载',
            'The local APK package name verification failed and the installation has been stopped. Please go to the repository for details and download again.',
          ),
        );
      }
      if (pending.apkVersionCode > 0 &&
          apkInfo.versionCode != pending.apkVersionCode) {
        throw ApiException(
          tr(
            '本地安装包版本与记录不一致，已停止安装，请进仓库详情重新下载',
            'The version of the local APK package is inconsistent with the record. The installation has been stopped. Please go to the repository for details and download again.',
          ),
        );
      }
      // 重新快照安装前版本并刷新时间，装好后仍走原确认链自动删记录。
      installedApps = await PlatformBridge.instance.installedApps();
      installedLoaded = true;
      InstalledApp? before;
      for (final app in installedApps) {
        if (app.packageName == pending.packageName) before = app;
      }
      // 待确认直装降级复核（找茬 P1-8）：源于自动更新
      // （更新缓存判新版同 tag / tag 新于下载前已装版本 /
      // 自更新红点同 tag）的待确认包，装前再比 versionCode，
      // 不高于当前已装即停装明示、清待确认与更新提示，
      // 不靠系统安装器事后拒绝。手动显式选旧版下载的
      // 待确认包无更新意图证据，降级仍放行。
      final installedVc = [
        before?.versionCode ?? 0,
        if (pending.packageName == selfPackage) selfVersionCode,
      ].fold(0, (m, v) => v > m ? v : m);
      final cached = updateCache[pending.packageName];
      final updateIntent =
          (cached != null &&
              cached.verdict == VersionVerdict.newer &&
              cached.fullName.toLowerCase() == pending.fullName.toLowerCase() &&
              cached.latestTag == pending.tag) ||
          (pending.tag.isNotEmpty &&
              pending.beforeVersionName.isNotEmpty &&
              (compareVersionTags(pending.tag, pending.beforeVersionName) ??
                      0) >
                  0) ||
          (pending.packageName == selfPackage && selfUpdateTag == pending.tag);
      if (updateIntent &&
          apkInfo.versionCode > 0 &&
          installedVc > 0 &&
          apkInfo.versionCode <= installedVc) {
        _markUpdateStoppedAsNonUpgrade(
          packageName: pending.packageName,
          fullName: pending.fullName,
          tag: pending.tag,
          assetVersionCode: apkInfo.versionCode,
          installedVersionCode: installedVc,
        );
        pendingInstalls.remove(pending.packageName);
        _savePendingInstalls();
        notifyListeners();
        throw ApiException(
          tr(
            '待安装包内部版本号 ${apkInfo.versionCode} 不高于已装 内部版本号 $installedVc，已停止安装，待确认记录与更新提示已清除，安装包已保留',
            'Pending package versionCode ${apkInfo.versionCode} is not newer than installed versionCode $installedVc; installation stopped, pending record and update prompt cleared, package kept',
          ),
        );
      }
      // 安装前签名/digest 校验：在刷新待确认快照、写
      // 关联与拉起任何安装方式（含静默）之前；失败弹
      // 风险弹窗确认才放行，取消明示 reason 并抛错
      // 停装，待确认记录原样保留可重试、不写关联。
      final result = await _verifyInstallSignature(
        file: file,
        packageName: pending.packageName,
        expectedDigest: savedDigest,
        apkFingerprints: apkInfo.signingFingerprints,
        repoFullName: pending.fullName,
        tag: pending.tag,
        assetName: pending.assetName,
        apkVersionName: apkInfo.versionName,
        apkVersionCode: apkInfo.versionCode,
      );
      if (!result.verification.allowed) {
        installNotice = result.verification.reason;
        throw ApiException(result.verification.reason);
      }
      pendingInstalls[pending.packageName] = PendingInstall(
        packageName: pending.packageName,
        fullName: pending.fullName,
        tag: pending.tag,
        assetName: pending.assetName,
        apkVersionName: apkInfo.versionName,
        apkVersionCode: apkInfo.versionCode,
        beforeVersionName: before?.versionName ?? '',
        beforeVersionCode: before?.versionCode ?? 0,
        beforeLastUpdateTime: before?.lastUpdateTime ?? 0,
        time: DateTime.now().millisecondsSinceEpoch,
        apkPath: file.path,
      );
      _savePendingInstalls();
      notifyListeners();
      await _installByMethod(
        file.path,
        settings.installMethod,
        signatureRiskConfirmed: result.confirmedRisk,
      );
      _schedulePendingRecheck();
    } finally {
      // _pendingInstallBusy 由外层 installPendingInstall 复位。
    }
  }

  Future<String> requestInstallPermissions() async => tr(
    'Windows 使用系统安装器与 UAC，无需额外授权',
    'Windows uses the system installer and UAC',
  );

  /// GitApps 自身更新：查 lhjyxy/GitApps 最新 Release（匿名只读），
  /// 有新版走现有下载安装链路；仓库未创建/无 Release 如实提示暂无更新源。
  static const selfVersion = '0.6.1';

  /// 当前构建通道：true=开发者预览版（自更新走正式版通道，
  /// 正式版 1.5.0 起为继任者）；升正式版构建时改 false。
  static const selfIsPreview = false;

  /// 与 android/app/build.gradle.kts 的 versionCode、pubspec 的
  /// build number 保持一致；升版时三处同改，启动配置页靠它与
  /// selfVersion 判定更新后是否重弹。
  static const selfVersionCode = 119;
  static const selfRepo = 'lhjyxy/GitApps';

  void _saveSelfUpdate() => _writeJson('self_update.json', {
    'tag': selfUpdateTag ?? '',
    'checkedAt': selfUpdateCheckedAt,
  });

  /// 自更新挑包按本机平台：Windows 挑 Windows 包，绝不下 APK
  /// 冒充更新（鸿蒙自更新认错平台教训）。
  PickResult _pickSelfAsset(List<ReleaseAsset> assets) => Platform.isWindows
      ? pickWindowsSelfUpdateAsset(
          assets,
          settings.effectiveTargetArch,
          order: settings.pickOrder,
        )
      : pickAsset(
          assets,
          settings.effectiveTargetArch,
          order: settings.pickOrder,
        );

  /// 拉自身 Release 并更新新版提示状态；失败返回 null 不动旧提示。
  Future<(Release?, String?)> _fetchLatestSelfRelease() async {
    List<Release> releases;
    // 总时限：加速多线路逐条 25 秒串行尝试最长可拖数分钟，
    // 界面停在「正在检查」像卡死（lhj 2026-12-25 仍报告）。
    // 自更新检查整体 20 秒封顶，超时如实报错可重试。
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    Duration remain() {
      final r = deadline.difference(DateTime.now());
      return r.isNegative ? Duration.zero : r;
    }

    try {
      // 自更新直连 GitHub 官方 API：后端索引对新仓库滞后，不能只靠后端。
      releases = await Api.instance
          .githubReleases(
            'lhjyxy',
            'GitApps',
            timeout: const Duration(seconds: 8),
          )
          .timeout(remain());
    } catch (_) {
      try {
        if (remain() == Duration.zero) throw TimeoutException('self check');
        releases = await Api.instance
            .releases('lhjyxy', 'GitApps', timeout: const Duration(seconds: 8))
            .timeout(remain());
      } catch (_) {
        return (
          null,
          tr(
            '检查更新失败（网络或 GitHub 限流，请稍后重试）',
            'Failed to check for updates (network or GitHub throttling, please try again later)',
          ),
        );
      }
    }
    if (releases.isEmpty) {
      // 查成功但已无 Release：旧红点/角标条目失效清掉，
      // 不无限残留；文案仍如实报暂无更新源。
      selfUpdateTag = null;
      selfUpdateCheckedAt = DateTime.now().millisecondsSinceEpoch;
      _saveSelfUpdate();
      if (updateCache.remove(selfPackage) != null) _saveUpdateCache();
      notifyListeners();
      return (
        null,
        tr(
          '暂无更新源（lhjyxy/GitApps 暂无发布版）',
          'There is no update source yet (lhjyxy/GitApps has no Release yet)',
        ),
      );
    }
    // 按已装通道筛候选：正式版构建只认正式版 Release；
    // beta/预览构建正式版与预发布版都看。候选按版本全序
    // 降序（等价返回 0，不用永不返回 0 的伪比较器破坏排序），
    // 再逐个过 isNewerSelfUpdate 取第一个真新版——不能只看
    // 排序第一：同基数正式版 1.5.0 阶段序高于 1.5.0beta3，
    // 只看第一会把 beta 用户误报到正式版、或漏掉真更新的
    // beta3。无真新版时返回排序第一供文案展示，红点清掉。
    final candidates =
        releases
            .where(
              (r) => selfIsPreview
                  ? normalizeVersion(r.tag).isNotEmpty
                  : (!r.prerelease && isFormalVersionTag(r.tag)),
            )
            .toList()
          ..sort((a, b) => -(compareVersionTags(a.tag, b.tag) ?? 0));
    selfUpdateCheckedAt = DateTime.now().millisecondsSinceEpoch;
    if (candidates.isEmpty) {
      // 只有旧预览版：本通道暂无更新，清红点如实报已最新；
      // 应用库角标条目同清，只清 tag 会留数字残留。
      selfUpdateTag = null;
      _saveSelfUpdate();
      if (updateCache.remove(selfPackage) != null) _saveUpdateCache();
      notifyListeners();
      return (releases.first, null);
    }
    _refreshBackgroundUpdateRecords();
    Release? newerRelease;
    var newerAssetVersionCode = 0;
    var newerRecheckNeeded = false;
    var newerSameTagHotfix = false;
    for (final r in candidates) {
      final candidatePick = _pickSelfAsset(r.assets);
      // Windows：无 Windows 包的 Release（如安卓 v1.8.0.17）
      // 不是 Windows 更新，绝不亮红点/报新版。
      if (Platform.isWindows && candidatePick.asset == null) continue;
      final knownVc = candidatePick.asset == null
          ? 0
          : knownAssetVersionCode(
              packageName: selfPackage,
              fullName: selfRepo,
              tag: r.tag,
              assetName: candidatePick.asset!.name,
              assetUrl: candidatePick.asset!.url,
              assetSize: candidatePick.asset!.size,
              assetDigest: candidatePick.asset!.digest,
              assetUpdatedAt: candidatePick.asset!.updatedAt,
              installedVersionCode: selfVersionCode,
            );
      // 已知资产包 versionCode 不高于已装、或后台已
      // 否决同一资产时否决该候选（找茬 P1-7）：tag 新
      // 但包不新不亮红点、不重复下载；versionCode
      // 只否决不提升，通道定版不扩大。
      if (knownVc > 0 && knownVc <= selfVersionCode) continue;
      final candidateVeto = candidatePick.asset == null
          ? null
          : backgroundVetoFor(
              packageName: selfPackage,
              fullName: selfRepo,
              tag: r.tag,
              asset: candidatePick.asset!,
              installedVersionCode: selfVersionCode,
            );
      if (candidateVeto != null &&
          vetoRiskBlock(_recordStr(candidateVeto, 'reason')) == null) {
        continue;
      }
      final channelNewer = isNewerSelfUpdate(
        tag: r.tag,
        prerelease: r.prerelease,
        installedVersion: _installedSelfVersion,
      );
      // 同 tag 资产已变更（疑似同名热修复，找茬
      // P1-5）或已知包 versionCode 高于已装：通道
      // 判定判同版也不漏报，明示待下载复核。
      final sameTag = compareVersionTags(r.tag, _installedSelfVersion) == 0;
      final sameTagHotfix =
          sameTag &&
          candidatePick.asset != null &&
          (knownVc > selfVersionCode ||
              assetChangeForCheck(
                    packageName: selfPackage,
                    fullName: selfRepo,
                    tag: r.tag,
                    asset: candidatePick.asset!,
                    installedVersion: _installedSelfVersion,
                    installedVersionCode: selfVersionCode,
                  ) ==
                  AssetIdentityChange.changed);
      if (!channelNewer && !sameTagHotfix) continue;
      newerRelease = r;
      newerAssetVersionCode = knownVc;
      newerRecheckNeeded = knownVc <= 0;
      newerSameTagHotfix = sameTagHotfix && !channelNewer;
      break;
    }
    final latest = newerRelease ?? candidates.first;
    // 同步应用库更新缓存：自身已关联进应用库，有新版时库内
    // 同样显示可更新并可一键更新（走中央守卫的系统安装器），
    // 不再只有关于页红点、库里看不到更新。
    if (newerRelease != null) {
      final pick = _pickSelfAsset(newerRelease.assets);
      updateCache[selfPackage] = UpdateInfo(
        packageName: selfPackage,
        fullName: selfRepo,
        latestTag: newerRelease.tag,
        verdict: VersionVerdict.newer,
        assetName: pick.asset?.name ?? '',
        assetUrl: pick.asset?.url ?? '',
        assetSize: pick.asset?.size ?? 0,
        assetVersionCode: newerAssetVersionCode,
        assetDigest: pick.asset?.digest ?? '',
        assetUpdatedAt: pick.asset?.updatedAt ?? '',
        assetRecheckNeeded: newerRecheckNeeded,
        assetRecheckInstalledVersion: _installedSelfVersion,
        assetRecheckInstalledVersionCode: selfVersionCode,
        pickReason: newerRecheckNeeded
            ? '${pick.reason}；${newerSameTagHotfix ? tr('同版本资产已变更（疑似同名热修复），安装包内部版本号未知，下载复核后才确认可装；若不高于已装将停装且不再重复提示同一资产', 'The asset for this version changed (possible same-tag hotfix); package versionCode unknown, download to verify before installing; if not newer than installed it will be stopped and the same asset will not prompt again') : tr('安装包内部版本号未知，下载复核后才确认可装；若不高于已装将停装且不再重复提示同一资产', 'Package versionCode unknown; download to verify before installing; if not newer than installed it will be stopped and the same asset will not prompt again')}'
            : pick.reason,
        checkedAt: selfUpdateCheckedAt,
      );
    } else {
      // 已最新条目保留已知资产 versionCode，下次检查仍
      // 能否决同一 tag 的误报，不靠红点残留。
      final latestPick = _pickSelfAsset(latest.assets);
      final latestKnownVc = latestPick.asset == null
          ? 0
          : knownAssetVersionCode(
              packageName: selfPackage,
              fullName: selfRepo,
              tag: latest.tag,
              assetName: latestPick.asset!.name,
              assetUrl: latestPick.asset!.url,
              assetSize: latestPick.asset!.size,
              assetDigest: latestPick.asset!.digest,
              assetUpdatedAt: latestPick.asset!.updatedAt,
              installedVersionCode: selfVersionCode,
            );
      final latestVeto = latestPick.asset == null
          ? null
          : backgroundVetoFor(
              packageName: selfPackage,
              fullName: selfRepo,
              tag: latest.tag,
              asset: latestPick.asset!,
              installedVersionCode: selfVersionCode,
            );
      // 同 tag 无资产指纹基线：本次无法确认同名
      // 重发，明示并记录指纹作下次基线（P1-5）。
      final noBaseline =
          latestVeto == null &&
          latestKnownVc <= 0 &&
          latestPick.asset != null &&
          compareVersionTags(latest.tag, _installedSelfVersion) == 0 &&
          assetChangeForCheck(
                packageName: selfPackage,
                fullName: selfRepo,
                tag: latest.tag,
                asset: latestPick.asset!,
                installedVersion: _installedSelfVersion,
                installedVersionCode: selfVersionCode,
              ) ==
              AssetIdentityChange.unknown;
      updateCache[selfPackage] = UpdateInfo(
        packageName: selfPackage,
        fullName: selfRepo,
        latestTag: latest.tag,
        verdict: VersionVerdict.upToDate,
        assetName: latestPick.asset?.name ?? '',
        assetUrl: latestPick.asset?.url ?? '',
        assetSize: latestPick.asset?.size ?? 0,
        assetVersionCode: latestKnownVc,
        assetDigest: latestPick.asset?.digest ?? '',
        assetUpdatedAt: latestPick.asset?.updatedAt ?? '',
        assetRecheckNeeded: noBaseline,
        assetRecheckInstalledVersion: _installedSelfVersion,
        assetRecheckInstalledVersionCode: selfVersionCode,
        pickReason: latestVeto != null
            ? tr(
                '该资产已校验失败被否决（${_recordStr(latestVeto, 'reason')}），同一资产不再重复下载，新资产发布后自动重试',
                'This asset failed verification and was vetoed (${_recordStr(latestVeto, 'reason')}); the same asset will not be downloaded again, a new asset will be retried automatically',
              )
            : noBaseline
            ? '${latestPick.reason}；${tr('无资产指纹基线，本次无法确认同名重发，已记录资产指纹，下次变更可检出', 'No asset fingerprint baseline; a same-tag re-upload cannot be confirmed this time, fingerprint recorded so the next change is detected')}'
            : latestPick.reason,
        checkedAt: selfUpdateCheckedAt,
      );
    }
    _saveUpdateCache();
    selfUpdateTag = newerRelease?.tag;
    _saveSelfUpdate();
    notifyListeners();
    return (latest, null);
  }

  void addSearchHistory(String query) {
    final q = query.trim();
    if (q.isEmpty || q.contains('://')) return;
    searchHistory = [
      q,
      ...searchHistory.where((e) => e.toLowerCase() != q.toLowerCase()),
    ].take(12).toList();
    _writeJson('search_history.json', {'items': searchHistory});
    notifyListeners();
  }

  /// 长按删单条搜索历史：大小写不敏感匹配（与
  /// [addSearchHistory] 去重口径一致）；没删到不写盘
  /// 不通知，返回是否真删掉。
  bool removeSearchHistory(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return false;
    final before = searchHistory.length;
    searchHistory = [
      for (final e in searchHistory)
        if (e.toLowerCase() != q) e,
    ];
    if (searchHistory.length == before) return false;
    _writeJson('search_history.json', {'items': searchHistory});
    notifyListeners();
    return true;
  }

  void clearSearchHistory() {
    searchHistory = [];
    _writeJson('search_history.json', {'items': searchHistory});
    notifyListeners();
  }

  /// 后台自动检查自身更新：进入软件/回前台触发，节流不打扰——
  /// 成功检查 6 小时内不重复联网，失败 30 分钟内不重试；
  /// 受「自动检查更新」开关控制；只更新红点提示，绝不自动下载/弹窗。
  Future<void> checkSelfUpdateBackground() async {
    if (!settings.autoCheckUpdates || _selfChecking) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - selfUpdateCheckedAt < 6 * 60 * 60 * 1000) return;
    if (now - _lastSelfAttemptAt < 30 * 60 * 1000) return;
    _selfChecking = true;
    _lastSelfAttemptAt = now;
    try {
      await _fetchLatestSelfRelease();
    } catch (_) {
      // 后台检查失败静默：不弹窗、不清旧红点，下次节流后重试。
    } finally {
      _selfChecking = false;
    }
  }

  /// 只检查不下载：结果供通知横幅显示「已是最新版」或「更新」按钮，
  /// 用户点更新按钮后才走 [downloadSelfUpdate] 自动下载安装。
  Future<({Release? release, bool hasUpdate, String message})>
  checkSelfUpdateOnly() async {
    if (_selfChecking) {
      return (
        release: null,
        hasUpdate: false,
        message: tr('正在检查更新，请稍候', 'Checking for updates, please wait.'),
      );
    }
    _selfChecking = true;
    _lastSelfAttemptAt = DateTime.now().millisecondsSinceEpoch;
    final (latest, error) = await _fetchLatestSelfRelease().whenComplete(
      () => _selfChecking = false,
    );
    if (latest == null) {
      return (
        release: null,
        hasUpdate: false,
        message:
            error ??
            tr(
              '检查更新失败，请稍后重试',
              'Failed to check for updates, please try again later',
            ),
      );
    }
    if (!hasSelfUpdate) {
      return (
        release: latest,
        hasUpdate: false,
        message: tr(
          '当前已是最新版本（当前版本 $selfVersion）',
          'It is currently the latest version (version $selfVersion)',
        ),
      );
    }
    return (
      release: latest,
      hasUpdate: true,
      message: tr(
        '有新版 ${latest.tag} 可更新（当前版本 $selfVersion）',
        'There is a new version ${latest.tag} that can be updated (current version $selfVersion)',
      ),
    );
  }

  /// 点通知「更新」按钮后：按架构选包，自动下载并拉起安装。
  Future<String> downloadSelfUpdate(
    Release latest, {
    String line = 'auto',
  }) async {
    // 根因修复：此前这里误用安卓 pickAsset（只挑 apk），
    // 与检查链 _pickSelfAsset 不一致，Windows 自更新下到 apk。
    final pick = _pickSelfAsset(latest.assets);
    if (pick.asset == null) {
      throw ApiException(
        tr(
          '发现新版 ${latest.tag}，但该版本没有 Windows 更新包（Setup/msi/windows zip），不会下载安卓包冒充更新',
          'A new version ${latest.tag} was found, but it has no Windows update package (Setup/msi/windows zip); an Android package will not be downloaded as an update.',
        ),
      );
    }
    _refreshBackgroundUpdateRecords();
    final knownVc = knownAssetVersionCode(
      packageName: selfPackage,
      fullName: selfRepo,
      tag: latest.tag,
      assetName: pick.asset!.name,
      assetUrl: pick.asset!.url,
      assetSize: pick.asset!.size,
      assetDigest: pick.asset!.digest,
      assetUpdatedAt: pick.asset!.updatedAt,
      installedVersionCode: selfVersionCode,
    );
    // 下载入口再守卫一次：预发布/旧预览 tag 或不比当前新的
    // 正式版绝不下载安装（防旧红点/旧横幅残留误触发降级）；
    // 同 tag 资产已变更的疑似热修复（找茬 P1-5）或已知
    // 包 versionCode 高于已装时放行下载复核。
    final sameTagHotfix =
        compareVersionTags(latest.tag, _installedSelfVersion) == 0 &&
        (knownVc > selfVersionCode ||
            assetChangeForCheck(
                  packageName: selfPackage,
                  fullName: selfRepo,
                  tag: latest.tag,
                  asset: pick.asset!,
                  installedVersion: _installedSelfVersion,
                  installedVersionCode: selfVersionCode,
                ) ==
                AssetIdentityChange.changed);
    if (!isNewerSelfUpdate(
          tag: latest.tag,
          prerelease: latest.prerelease,
          installedVersion: _installedSelfVersion,
        ) &&
        !sameTagHotfix) {
      throw ApiException(
        tr(
          '${latest.tag} 不是当前通道的新版，已停止更新',
          '${latest.tag} is not a newer release for the current channel; update stopped',
        ),
      );
    }
    // 已知资产包 versionCode 不高于已装、或后台已否决
    // 同一资产：不再重复下载，明示停下并清红点/角标
    // （找茬 P1-7/P1-8 自更新入口）。
    final veto = backgroundVetoFor(
      packageName: selfPackage,
      fullName: selfRepo,
      tag: latest.tag,
      asset: pick.asset!,
      installedVersionCode: selfVersionCode,
    );
    if (veto != null && vetoRiskBlock(_recordStr(veto, 'reason')) == null) {
      _markUpdateStoppedAsNonUpgrade(
        packageName: selfPackage,
        fullName: selfRepo,
        tag: latest.tag,
        assetVersionCode: _recordInt(veto, 'assetVersionCode'),
        installedVersionCode: selfVersionCode,
        asset: pick.asset,
      );
      throw ApiException(
        tr(
          '该资产已校验失败被否决（${_recordStr(veto, 'reason')}），已停止更新，同一资产不再重复提示，新资产发布后自动重试',
          'This asset failed verification and was vetoed (${_recordStr(veto, 'reason')}); update stopped, the same asset will not prompt again, a new asset will be retried automatically',
        ),
      );
    }
    // 签名/digest 类否决不先停：downloadAsset 下载前弹
    // 自更新强警告弹窗，确认后清否决继续下载安装，
    // 取消停下保留更新提示。
    if (knownVc > 0 && knownVc <= selfVersionCode) {
      _markUpdateStoppedAsNonUpgrade(
        packageName: selfPackage,
        fullName: selfRepo,
        tag: latest.tag,
        assetVersionCode: knownVc,
        installedVersionCode: selfVersionCode,
        asset: pick.asset,
      );
      throw ApiException(
        tr(
          '${latest.tag} 安装包内部版本号 $knownVc 不高于已装 内部版本号 $selfVersionCode，已停止更新，更新提示已清除',
          '${latest.tag} package 内部版本号 $knownVc is not newer than installed 内部版本号 $selfVersionCode; update stopped, update prompt cleared',
        ),
      );
    }
    installNotice = null;
    await downloadAsset(
      pick.asset!,
      repoFullName: selfRepo,
      tag: latest.tag,
      line: line,
      packageName: selfPackage,
      expectedPackageName: selfPackage,
      // 自更新固定系统安装器：Root/Shizuku/Dhizuku 静默替换自身
      // 包时系统会杀掉本进程，pm 子进程与等待链随之悬空，
      // 表现为卡死（lhj 2026-12-24 报告上版自更新卡死）；
      // 系统安装器独立进程完成替换，装完由用户点打开新版。
      installMethod: 'system',
      // 用户点更新即明确同意安装，不受 autoInstall 开关影响，
      // 完成文案才不假报已拉起安装。
      autoInstall: true,
      // 自更新同普通下载吃满网速：用设置线程数不限连接
      // （2026-12-30 定版，旧限 4 连接废除）。
      // 自更新是自动更新路径：下载包 versionCode 不高于
      // 已装停装明示+缓存失效（找茬 P1-8）。
      forUpdate: true,
    );
    // 下载后防线停装（降级/包名/签名校验）时
    // installBlockReason 是停装明示，如实回传，
    // 不假报已拉起安装（签名阻断不清红点，靠它区分）。
    if (installBlockReason != null) {
      return installBlockReason!;
    }
    if (selfUpdateTag == null && installNotice != null) {
      return installNotice!;
    }
    return tr(
      '新版 ${latest.tag} 已下载并拉起安装',
      'The new version ${latest.tag} has been downloaded and installed.',
    );
  }

  Future<String> checkSelfUpdate() async {
    final result = await checkSelfUpdateOnly();
    if (!result.hasUpdate || result.release == null) return result.message;
    return downloadSelfUpdate(result.release!);
  }

  /// 备份导出：设置/收藏/关联/安装记录（不含任何密码/令牌）。
  /// Obtainium 导出：已关联（auto/confirmed）与安装记录
  /// 按包名并集，异仓以安装记录为准；无包名收藏不编造。
  String exportObtainium() {
    final byPackage = <String, String>{};
    for (final e in matches.entries) {
      if ((e.value.status == 'auto' || e.value.status == 'confirmed') &&
          e.value.fullName.contains('/')) {
        byPackage[e.key] = e.value.fullName;
      }
    }
    for (final e in installRecords.entries) {
      if (e.value.fullName.contains('/')) byPackage[e.key] = e.value.fullName;
    }
    final labels = {for (final a in installedApps) a.packageName: a.label};
    return buildObtainiumExport([
      for (final e in byPackage.entries)
        ObtainiumEntry(
          packageName: e.key,
          fullName: e.value,
          name: labels[e.key] ?? '',
        ),
    ]);
  }

  /// Obtainium 导入（合并式）：用户跟踪清单为显式断言，
  /// 新建 confirmed；已有 confirmed 异仓/墓碑/跳过不覆盖。
  /// 返回 (新建, 冲突跳过, 无效跳过)。
  (int, int, int) importObtainium(String text) {
    final result = parseObtainiumExport(text);
    var added = 0;
    var conflict = 0;
    for (final e in result.entries) {
      final old = matches[e.packageName];
      if (old?.status == 'confirmed' ||
          old?.status == 'unlinked' ||
          old?.status == 'skipped') {
        if (old?.fullName.toLowerCase() != e.fullName.toLowerCase()) {
          conflict++;
        }
        continue;
      }
      matches[e.packageName] = MatchRecord(
        packageName: e.packageName,
        status: 'confirmed',
        fullName: e.fullName,
        confidence: 1,
        time: DateTime.now().millisecondsSinceEpoch,
      );
      added++;
    }
    if (added > 0) {
      _saveMatches();
      _bumpInstalledRevision();
      notifyListeners();
    }
    return (added, conflict, result.skipped);
  }

  /// 导入前自动备份的配置快照（回退用，落盘一份）。
  String? _configImportBackup;

  bool get hasConfigImportBackup =>
      _configImportBackup != null ||
      _file('config_import_backup.json').existsSync();

  /// 导入镜像/加速/翻译配置：先备份当前配置供回退，
  /// 预览计划由 UI 确认后传入，合并或替换自定义线路。
  /// 导入后探活新线路（后台，不阻塞）。
  void importRouteConfig(ConfigImportPlan plan, {required bool replace}) {
    _configImportBackup = exportRouteConfig(settings);
    _writeJson('config_import_backup.json', {'backup': _configImportBackup});
    updateSettings((s) => applyConfigImport(s, plan, replace: replace));
    unawaited(_probeCustomMirrors(plan.customMirrors));
  }

  Future<void> _probeCustomMirrors(List<CustomMirror> mirrors) async {
    final enabled = [
      for (final m in mirrors)
        if (m.enabled) m.toMirror(),
    ];
    if (enabled.isEmpty) return;
    try {
      await waitScrollSettled();
      await probeMirrorLatency(enabled);
      notifyListeners();
    } catch (_) {
      // 探活失败不回滚导入，线路保留待用户开关/删除。
    }
  }

  /// 回退到导入前配置。
  bool rollbackRouteConfig() {
    // 回退读落盘备份：重启后内存快照已丢，旧实现回退
    // 直接失败，落盘的 config_import_backup.json 从不读。
    var backup = _configImportBackup;
    if (backup == null) {
      try {
        final raw = _file('config_import_backup.json').readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['backup'] is String) {
          backup = decoded['backup'] as String;
        }
      } catch (_) {}
    }
    if (backup == null) return false;
    final plan = parseConfigImport(backup);
    updateSettings((s) {
      applyConfigImport(s, plan, replace: true);
      if (plan.accelCustomTemplate == null) s.accelCustomTemplate = '';
    });
    _configImportBackup = null;
    // 回退完成删落盘快照，入口不残留、重启不再误显可回退。
    try {
      final file = _file('config_import_backup.json');
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
    return true;
  }

  String exportRouteConfigText() => exportRouteConfig(settings);

  /// 全数据备份：设置（含推荐画像/安装卸载记录/镜像翻译
  /// 配置/振动与按钮侧）+收藏+识别关联+安装记录+待确认
  /// 安装+已下载包记录。不含任何凭据/Token（登录态只在
  /// Keystore，settings 本就不存凭据）。
  String exportBackup() => const JsonEncoder.withIndent('  ').convert({
    'format': 'gitapps-backup',
    'version': 2,
    'exportedAt': DateTime.now().toIso8601String(),
    'settings': settings.toJson(),
    'favorites': favorites.map((k, v) => MapEntry(k, v.toJson())),
    // 收藏来源标记随备份走，恢复后仍分账号不串；
    // 旧版导入忽略此段，新版导入旧备份缺段按本地计。
    'favoriteSources': {
      for (final e in favoriteSources.entries)
        if (e.value.isNotEmpty) e.key: e.value.toList()..sort(),
    },
    'matches': matches.map((k, v) => MapEntry(k, v.toJson())),
    'installRecords': installRecords.map((k, v) => MapEntry(k, v.toJson())),
    'pendingInstalls': pendingInstalls.map((k, v) => MapEntry(k, v.toJson())),
    'downloadedPackages': downloadedPackages,
  });

  /// 恢复预览：只解析计数不改数据，坏文件抛错。
  ({String exportedAt, int favorites, int matches, int records}) backupPreview(
    String text,
  ) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw FormatException(tr('备份文件格式不对', 'Backup file is not valid JSON'));
    }
    if (decoded is! Map) {
      throw FormatException(tr('备份文件格式不对', 'Backup file format is wrong'));
    }
    final o = stringKeyMap(decoded);
    if (o['format'] != 'gitapps-backup') {
      throw FormatException(tr('不是 GitApps 备份文件', 'Not a GitApps backup file'));
    }
    int count(String key) => o[key] is Map ? (o[key] as Map).length : 0;
    return (
      exportedAt: safeStr(o['exportedAt']),
      favorites: count('favorites'),
      matches: count('matches'),
      records: count('installRecords'),
    );
  }

  String? _backupRollbackText;

  /// 恢复回退快照落盘文件（重启/杀进程后仍可回退，
  /// 不再只存内存）。
  static const backupRollbackFile = 'backup_rollback.json';

  bool get hasBackupRollback =>
      _backupRollbackText != null || _file(backupRollbackFile).existsSync();

  /// 回退到上次恢复前的快照（恢复时自动保存并落盘）。
  /// 成功返回 true 并删快照；快照损坏/缺失返回 false
  /// 且不改现有数据（损坏文件清掉防入口残留）。
  bool restoreBackupRollback() {
    var text = _backupRollbackText;
    if (text == null) {
      try {
        final raw = _file(backupRollbackFile).readAsStringSync();
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['backup'] is String) {
          text = decoded['backup'] as String;
        }
      } catch (_) {}
    }
    if (text == null) {
      _clearBackupRollback();
      return false;
    }
    try {
      importBackup(text, saveRollback: false);
    } catch (_) {
      return false;
    }
    _clearBackupRollback();
    return true;
  }

  void _clearBackupRollback() {
    _backupRollbackText = null;
    try {
      final file = _file(backupRollbackFile);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {}
  }

  /// 备份恢复：先全量结构校验解析，成功才替换现有数据；失败抛错不破坏。
  /// 大小上限 10MB（原生选择器侧另有限制，引擎侧再兜底）。
  void importBackup(
    String text, {
    bool merge = false,
    bool saveRollback = true,
  }) {
    if (text.length > 10 * 1024 * 1024) {
      throw FormatException(
        tr('备份文件过大（超过 10MB）', 'Backup file too large (more than 10MB)'),
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw FormatException(tr('备份文件格式不对', 'Backup file is not valid JSON'));
    }
    if (decoded is! Map) {
      throw FormatException(tr('备份文件格式不对', 'Backup file format is wrong'));
    }
    final o = stringKeyMap(decoded);
    if (o['format'] != 'gitapps-backup') {
      throw FormatException(tr('不是 GitApps 备份文件', 'Not a GitApps backup file'));
    }
    if (o['version'] != 1 && o['version'] != 2) {
      throw FormatException(
        tr(
          '备份版本 ${o['version']} 不支持',
          'Backup version ${o['version']} Not supported',
        ),
      );
    }
    Map<String, dynamic> section(String key) {
      final v = o[key];
      if (v is! Map) {
        throw FormatException(
          tr('备份缺少 $key 部分', 'Backup is missing $key parts'),
        );
      }
      if (v.length > 5000) {
        throw FormatException(
          tr('备份 $key 条目过多', 'Backup $key Too many entries'),
        );
      }
      return stringKeyMap(v);
    }

    final settingsSection = section('settings');
    // 审计 P1：备份镜像配置校验——http 明文模板/广告
    // 黑名单（含子域）模板拒绝导入并明示，不静默生效
    // 也不静默丢弃让用户以为导入成功。
    for (final key in const ['mirrorTemplate', 'accelCustomTemplate']) {
      final t = safeStr(settingsSection[key]).trim();
      if (t.isNotEmpty &&
          (!isValidMirrorTemplate(t) || isBannedMirrorTemplate(t))) {
        throw FormatException(
          tr(
            '备份中的镜像模板不安全（须 https 且不在黑名单），已拒绝导入：$key',
            'Unsafe mirror template in backup (https required, blocklist rejected); import refused: $key',
          ),
        );
      }
    }
    final serviceAddrs = settingsSection['accelServiceAddresses'];
    if (serviceAddrs is Map) {
      for (final v in serviceAddrs.values) {
        final t = safeStr(v).trim();
        if (t.isNotEmpty &&
            (!isValidMirrorTemplate(t) || isBannedMirrorTemplate(t))) {
          throw FormatException(
            tr(
              '备份中的加速服务地址不安全（须 https 且不在黑名单），已拒绝导入',
              'Unsafe acceleration service address in backup; import refused',
            ),
          );
        }
      }
    }
    final newSettings = AppSettings.fromJson(settingsSection);
    // 导入静默安装降级（审计）：备份的 root/shizuku/
    // dhizuku/auto 安装方式与优先级静默项不得静默生效，
    // 降为 system 并剔除静默优先级，用户在本机重新
    // 选择才恢复。优先级取备份原始值判定——构造器会把
    // 缺失项（含静默项）补回，拿归一后列表判定会让
    // 无静默项的备份也误报降级。直接赋字段不经构造器，
    // 同理防静默项被补回。降级明示存
    // backupImportNotice，全部校验通过替换时才发布。
    final rawPriority = settingsSection['installPriority'];
    final sanitizedInstall = sanitizeImportedInstallSettings(
      method: newSettings.installMethod,
      priority: rawPriority is List
          ? rawPriority
                .whereType<String>()
                .where(defaultInstallPriority.contains)
                .toList()
          : const <String>[],
    );
    newSettings.installMethod = sanitizedInstall.method;
    newSettings.installPriority = sanitizedInstall.priority;
    final importNotices = <String>[
      if (sanitizedInstall.downgraded)
        tr(
          '备份中的静默安装方式（超级权限/Shizuku/Dhizuku/自动）已降级为系统安装器，如需使用请在本机设置里重新选择',
          'Silent install methods from the backup (Root/Shizuku/Dhizuku/auto) were downgraded to the system installer; re-select them in Settings on this device if needed',
        ),
    ];
    // 导入不带入外发同意：换设备/来源须重新同意外发
    // 已装清单；应用识别单开关按备份值（本地离线部分
    // 即时可用），未同意前不外发。
    newSettings.autoRecognizeConsent = false;
    newSettings.autoRecognize = newSettings.appRecognition;
    newSettings.localRecognitionDb = newSettings.appRecognition;
    // 导入配置不带入全部加速：换设备/换来源须在本机重新风险
    // 确认，导入后先回安全档（加速开关与线路选择保留）。
    if (newSettings.accelMode == accelModeFull) {
      newSettings.accelMode = accelModeSafe;
      newSettings.accelFullAck = false;
    }
    // 危险设置恢复降级（备份可来自他人/旧设备）：
    // 第三方安装器指向任意应用、自动安装、后台自动
    // 更新不得随备份静默生效，降级并明示，用户在本机
    // 重新选择/开启才恢复（与静默安装/全部加速同口径）。
    final dangerousDowngrades = <String>[];
    if (newSettings.thirdPartyInstallerPackage.isNotEmpty ||
        newSettings.thirdPartyInstallerActivity.isNotEmpty) {
      newSettings.thirdPartyInstallerPackage = '';
      newSettings.thirdPartyInstallerLabel = '';
      newSettings.thirdPartyInstallerActivity = '';
      dangerousDowngrades.add(tr('第三方安装器已清空', 'third-party installer cleared'));
    }
    // 缺字段走默认值不算备份带入危险设置，不误报降级。
    if (settingsSection['autoInstall'] == true && newSettings.autoInstall) {
      newSettings.autoInstall = false;
      dangerousDowngrades.add(tr('自动安装已关闭', 'auto-install turned off'));
    }
    if (settingsSection['backgroundAutoUpdate'] == true &&
        newSettings.backgroundAutoUpdate) {
      newSettings.backgroundAutoUpdate = false;
      dangerousDowngrades.add(
        tr('后台自动更新已关闭', 'background auto-update turned off'),
      );
    }
    if (dangerousDowngrades.isNotEmpty) {
      importNotices.add(
        tr(
          '备份中的危险设置已降级：${dangerousDowngrades.join('、')}，如需使用请在本机设置里重新开启/选择',
          'Dangerous settings from the backup were downgraded: ${dangerousDowngrades.join(', ')}; re-enable them in Settings on this device if needed',
        ),
      );
    }
    // 导入的加速选择即用户选择，不再被默认开+全局迁移顶回。
    newSettings.accelDefaultApplied = true;
    final importNotice = importNotices.isEmpty ? null : importNotices.join('；');
    // 导入的线路启停即用户选择：扩池迁移不再重开导入时
    // 关着的线路（找茬 P1-5，含下载/搜索镜像池）；备份无
    // 手动关闭记录时保守把「默认开却关着」记为手动关闭。
    newSettings.accelPoolV2Applied = true;
    newSettings.accelPoolV3Applied = true;
    seedUserClosedFromDisabled(newSettings);
    // 导入的镜像/线程选择即用户选择，不被默认迁移顶回。
    newSettings.mirrorDefaultApplied = true;
    newSettings.threadsDefaultApplied = true;
    newSettings.threadsDefault16Applied = true;
    final newFavorites = <String, Repo>{};
    for (final e in section('favorites').entries) {
      final map = safeMap(e.value);
      if (map == null) {
        throw FormatException(
          tr(
            '备份收藏条目格式不对',
            'The format of the backup favorites entries is incorrect',
          ),
        );
      }
      final repo = Repo.fromCacheJson(map);
      if (!repo.fullName.contains('/')) {
        throw FormatException(
          tr(
            '备份收藏条目缺少仓库名',
            'Backup collection entry is missing repository name',
          ),
        );
      }
      newFavorites.removeWhere(
        (k, _) => k.toLowerCase() == repo.fullName.toLowerCase(),
      );
      newFavorites[repo.fullName] = repo;
    }
    // 收藏来源标记（可选段）：有段按段恢复分账号；
    // 旧备份缺段全部按本地计（旧口径可见，不消失）。
    final newFavoriteSources = <String, Set<String>>{};
    final sourcesSection = o['favoriteSources'];
    if (sourcesSection is Map) {
      for (final e in sourcesSection.entries) {
        if (e.key is String && e.value is List) {
          final sources = {
            for (final v in e.value as List)
              if (v is String && v.trim().isNotEmpty) v.trim().toLowerCase(),
          };
          if (sources.isNotEmpty) {
            newFavoriteSources[(e.key as String).toLowerCase()] = sources;
          }
        }
      }
    }
    for (final repo in newFavorites.values) {
      final lower = repo.fullName.toLowerCase();
      // 合并旧备份（无来源段）且本机已有来源标记时不补
      // 本地来源，防把账号星标冲成全账号可见。
      if (merge && favoriteSources.containsKey(lower)) continue;
      newFavoriteSources.putIfAbsent(lower, () => {favoriteSourceLocal});
    }
    const matchStatuses = {
      'auto',
      'confirmed',
      'pending',
      'none',
      'unlinked',
      'skipped',
    };
    final newMatches = <String, MatchRecord>{};
    for (final e in section('matches').entries) {
      final map = safeMap(e.value);
      if (map == null) {
        throw FormatException(
          tr(
            '备份识别条目格式不对',
            'The format of the backup identification entry is incorrect.',
          ),
        );
      }
      final record = MatchRecord.fromJson(map);
      if (record.packageName.isEmpty ||
          !matchStatuses.contains(record.status)) {
        throw FormatException(
          tr(
            '备份识别条目内容不合法',
            'The content of the backup identification entry is illegal',
          ),
        );
      }
      newMatches[record.packageName] = record;
    }
    final newRecords = <String, InstallRecord>{};
    for (final e in section('installRecords').entries) {
      final map = safeMap(e.value);
      if (map == null) {
        throw FormatException(
          tr(
            '备份安装记录格式不对',
            'The backup installation record format is incorrect',
          ),
        );
      }
      final record = InstallRecord.fromJson(map);
      if (record.packageName.isEmpty || !record.fullName.contains('/')) {
        throw FormatException(
          tr(
            '备份安装记录内容不合法',
            'The content of the backup installation record is illegal',
          ),
        );
      }
      newRecords[record.packageName] = record;
    }
    // 校验全部通过后才替换并落盘；关联变了，旧更新缓存一并失效。
    // 恢复前自动存回退快照，恢复错了可一键回退。
    if (saveRollback) {
      _backupRollbackText = exportBackup();
      // 同步落盘：恢复后立即杀进程/重启也能回退。
      _writeJsonSync(backupRollbackFile, {
        'savedAt': DateTime.now().toIso8601String(),
        'backup': _backupRollbackText,
      });
    }
    if (merge) {
      // 合并：收藏/关联/记录取并集（备份同键优先），
      // 设置以备份为准（画像/振动/按钮侧随设置走）。
      newFavorites.addAll({
        for (final e in favorites.entries)
          if (!newFavorites.keys.any(
            (k) => k.toLowerCase() == e.key.toLowerCase(),
          ))
            e.key: e.value,
      });
      for (final e in matches.entries) {
        newMatches.putIfAbsent(e.key, () => e.value);
      }
      for (final e in installRecords.entries) {
        newRecords.putIfAbsent(e.key, () => e.value);
      }
      // 合并来源取并集：现有本地/账号来源不被备份冲掉。
      for (final e in favoriteSources.entries) {
        newFavoriteSources.putIfAbsent(e.key, () => <String>{}).addAll(e.value);
      }
    }
    settings = newSettings;
    _recoProfile = null; // 画像随备份恢复，下次读重新落盘恢复
    _recoLedger = null; // 事件账本随画像一并恢复
    _lastSearchIntentQuery = '';
    _configureHaptics();
    backupImportNotice = importNotice;
    _applyTranslateConfig();
    _applyMirrorConfig(); // 内含 syncCustomMirrors 运行态同步
    _applyAccelConfig();
    applyUnifiedPerf();
    L10n.setting = settings.language;
    // 后台自动更新运行态与恢复后设置同步（已降级关，
    // 原生侧旧开关必须真关，不等重启）。
    unawaited(
      PlatformBridge.instance
          .setBackgroundAutoUpdate(
            settings.backgroundAutoUpdate && settings.autoCheckUpdates,
          )
          .catchError((_) => false),
    );
    favorites
      ..clear()
      ..addAll(newFavorites);
    favoriteSources
      ..clear()
      ..addAll(newFavoriteSources);
    matches
      ..clear()
      ..addAll(newMatches);
    installRecords
      ..clear()
      ..addAll(newRecords);
    updateCache.clear();
    ensureSelfAssociation();
    // v2 新增段（旧备份没有则保留现状，合并时取并集）。
    final pendingSection = o['pendingInstalls'];
    if (pendingSection is Map) {
      final parsed = <String, PendingInstall>{};
      for (final e in pendingSection.entries) {
        final map = safeMap(e.value);
        if (map == null) continue;
        final pending = PendingInstall.fromJson(map);
        if (pending.packageName.isNotEmpty) {
          parsed[pending.packageName] = pending;
        }
      }
      if (!merge) pendingInstalls.clear();
      pendingInstalls.addAll(parsed);
      _savePendingInstalls();
    }
    final downloadedSection = o['downloadedPackages'];
    if (downloadedSection is Map) {
      if (!merge) downloadedPackages.clear();
      for (final e in downloadedSection.entries) {
        if (e.key is String && e.value is Map) {
          downloadedPackages[e.key as String] = {
            for (final kv in (e.value as Map).entries) '${kv.key}': kv.value,
          };
        }
      }
      _writeJson('downloaded_packages.json', downloadedPackages);
    }
    _writeJson('settings.json', settings.toJson());
    _saveFavorites();
    _saveMatches();
    _saveInstallRecords();
    _saveUpdateCache();
    notifyListeners();
  }

  /// 上次自动清缓存释放字节（设置页可见）。
  int lastCacheCleanedBytes = 0;
  DateTime? _lastCacheCheckAt;

  /// 应用缓存（白名单可重建缓存）当前大小。
  Future<int> appCacheBytes() => appCacheSizeBytes(supportDir);

  /// 自动清缓存：超上限按 LRU 清最久未调用，节流 10 分钟，
  /// 后台低优先（启动空闲/设置改档触发），不抢下载带宽。
  Future<void> maybeAutoCleanCache({bool force = false}) async {
    final limitMb = settings.cacheLimitMb;
    if (limitMb <= 0 || download.value.running) return;
    final now = DateTime.now();
    if (!force &&
        _lastCacheCheckAt != null &&
        now.difference(_lastCacheCheckAt!) < const Duration(minutes: 10)) {
      return;
    }
    _lastCacheCheckAt = now;
    final freed = await cleanCacheOverLimit(
      supportDir,
      limitBytes: limitMb * 1024 * 1024,
    );
    if (freed > 0) {
      lastCacheCleanedBytes = freed;
      notifyListeners();
    }
  }

  Future<int> cacheSizeBytes() async {
    var total = 0;
    final dir = Directory(downloadDir);
    if (await dir.exists()) {
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File) total += await entity.length();
      }
    }
    return total;
  }

  /// 清缓存与 clearDownloadedPackages 同口径：删下载目录全部文件
  /// 并清已下载记录。下载进行中拒绝（返回 false）。
  Future<bool> clearCache() async {
    if (_downloadBusy) return false;
    final dir = Directory(downloadDir);
    if (await dir.exists()) {
      // 公开 Download/GitApps 目录只删本软件下载产物，
      // 不递归删用户放进该目录的其他文件/子目录。
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final lower = entity.path.toLowerCase();
        if (!lower.endsWith('.apk') &&
            !lower.contains('.apk.part') &&
            !lower.endsWith('.apk.meta.json') &&
            !lower.endsWith('.zip') &&
            !lower.contains('.zip.part')) {
          continue;
        }
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
    downloadedPackages.clear();
    _writeJson('downloaded_packages.json', downloadedPackages);
    // 主要界面旧缓存一并清（发现首屏+头像）；账号资料保留，
    // 仍登录时设置/我的页不因清缓存变空白。
    discoverCache.clear();
    discoverCacheAt.clear();
    _saveMainCache();
    await AvatarDiskCache.instance.clear();
    download.value = const DownloadState();
    notifyListeners();
    return true;
  }
}
