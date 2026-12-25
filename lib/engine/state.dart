// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 全局状态：设置/收藏/识别缓存/安装记录/更新缓存/下载任务。
/// 持久化为 supportDir 下 JSON，原子写（先写 .tmp 再 rename）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'accelerator.dart';
import 'api.dart';
import 'avatar_cache.dart';
import 'downloader.dart';
import 'github_auth.dart';
import 'github_preload.dart';
import 'install_collect.dart';
import 'ios_install.dart' as ios;
import 'ios_records.dart' as iosr;
import 'mirrors.dart';
import 'models.dart';
import 'platform.dart';
import 'recognition_logic.dart';
import 'settings.dart';
import 'l10n.dart';
import 'translate.dart';
import 'update_logic.dart';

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

  /// 无可安装 IPA 时的 zip 兜底资产（模块类应用用 zip 安装）：
  /// 只供应用库单独一栏下载，不算可更新提示。
  final String altAssetName;
  final String altAssetUrl;
  final int altAssetSize;
  final String pickReason;
  final int checkedAt;

  bool get hasUpdate => verdict == VersionVerdict.newer;

  /// 有新版且有可安装 IPA：才算可更新提示（计数/角标/顶栏）。
  bool get hasIpaUpdate => hasUpdate && assetUrl.isNotEmpty;

  /// 有新版但无可更新 IPA 资产（zip 安装类）：不提示更新，
  /// 只在应用库可更新下方单独一栏（默认收缩）里列出。
  bool get hasNonIpaUpdate => hasUpdate && assetUrl.isEmpty;

  bool get canOneTapUpdate => hasIpaUpdate;
  bool get canDownloadAlt => hasNonIpaUpdate && altAssetUrl.isNotEmpty;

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
    pickReason: safeStr(j['pickReason']),
    checkedAt: safeInt(j['checkedAt']),
  );
}

/// 下载任务状态（单任务，叶子读取进度避免整树重建）。
class DownloadState {
  const DownloadState({
    this.fileName = '',
    this.downloaded = 0,
    this.total = 0,
    this.running = false,
    this.speedBps = 0,
    this.status = '',
    this.segments = const [],
    this.error,
    this.donePath,
  });

  final String fileName;
  final int downloaded;
  final int total;
  final bool running;
  final int speedBps;
  final String status;

  /// 各分片完成比例（分片小条），单连接单元素。
  final List<double> segments;
  final String? error;
  final String? donePath;

  double? get fraction =>
      total > 0 ? (downloaded / total).clamp(0.0, 1.0) : null;
}

class AppState extends ChangeNotifier {
  AppState({required this.supportDir, required this.downloadDir});

  final String supportDir;
  final String downloadDir;

  AppSettings settings = AppSettings();
  final Map<String, Repo> favorites = {};

  /// GitHub 登录态：Token 只在内存 + Keychain 安全存储，绝不转发后端、
  /// 不进备份。未登录收藏=本地；登录后收藏=GitHub 星标（本地镜像合并）。
  GithubUser? githubUser;
  String? _githubToken;

  /// 多账号：账号索引只存公开资料（github_accounts.json），
  /// Token 按 login 分键进 Keychain 安全存储，当前账号指针
  /// 在索引里。添加账号不退出旧账号，切换只换当前指针+
  /// Token，退出只删当前账号并自动切到下一个已保存账号
  /// （没有才未登录）；退出全部见 [logoutAllGithub]。
  List<GithubUser> githubAccounts = [];
  String activeGithubLogin = '';
  bool get isLoggedIn =>
      githubUser != null &&
      githubUser!.login.isNotEmpty &&
      _githubToken != null &&
      _githubToken!.isNotEmpty;
  String? authError;

  /// 收藏入口显示名：登录后是 GitHub 星标，未登录是本地收藏。
  String get favoriteLabel =>
      isLoggedIn ? tr('星标', 'Stars') : tr('收藏', 'Favorites');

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

  /// 已同步星标的 fullName 小写集（持久化）：sync 时据此移除已取消星标，
  /// 本地独有收藏不在此集内、不会被误删。
  final Set<String> _starredKeys = {};

  /// 持久化最近一次失败说明（写盘失败不静默吞）。
  String? persistError;
  final Map<String, MatchRecord> matches = {};
  final Map<String, InstallRecord> installRecords = {};

  /// 待确认安装：拉起安装器前落盘，回前台确认真实装上才收录。
  final Map<String, PendingInstall> pendingInstalls = {};

  /// iOS 安装/续签记录（bundleId → 记录）：iOS 读不到已装列表，
  /// 应用库以此为准，到期提醒与一键续签都走这里。
  final Map<String, iosr.IosInstallRecord> iosRecords = {};
  final Map<String, UpdateInfo> updateCache = {};

  List<InstalledApp> installedApps = const [];
  bool installedLoaded = false;

  /// 两阶段加载：收藏等次级数据未载完前收藏页显示骨架，
  /// 与「真没有收藏」区分，不闪空状态。
  bool favoritesLoaded = false;
  bool secondaryLoaded = false;

  /// 低电量（main 同步系统状态）：启动预取/测速跳过省电。
  bool lowPowerMode = false;

  /// 已装关联修订号：主页/搜索/收藏等卡片只监听它原地刷新
  /// 已安装标记，不整页重刷；识别/关联/卸载确认后递增。
  /// 旧逻辑卡片不监听状态，识别完成后主页仍显示下载、
  /// 进详情页才显示已安装（lhj 2026-12-25 报告）。
  final ValueNotifier<int> installedRevision = ValueNotifier<int>(0);
  void _bumpInstalledRevision() => installedRevision.value++;
  bool recognizing = false;
  String? recognizeError;
  bool checkingUpdates = false;

  /// 最近一次安装包名核实提示（待确认入口包名不一致时明确提示不关联）。
  String? installNotice;
  String? updateError;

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
      selfIsPreview ? '$selfVersion-preview' : selfVersion;

  bool get hasSelfUpdate {
    final tag = selfUpdateTag;
    if (tag == null || tag.isEmpty) return false;
    // 按已装通道判定：同基数正式版对 betaN 不是新版不亮红点
    // （旧版存下的 v1.5.0 误报提示靠这里失效并在启动时清掉）；
    // 正式版 1.5.0 对 3.2.x -preview 是通道升级，数字更小也算新版。
    return isNewerSelfUpdate(tag: tag, installedVersion: _installedSelfVersion);
  }

  final ValueNotifier<DownloadState> download = ValueNotifier(
    const DownloadState(),
  );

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
    // 首次安装/重装后无 settings.json：必须弹启动配置页。
    // fromJson 缺字段默认 onboardingDone=true 是给老用户升级（文件在、
    // 只是旧版没这个字段）用的，不能套到全新安装头上。
    final settingsFileExisted = await _file('settings.json').exists();
    settings = AppSettings.fromJson(await _readJson('settings.json'));
    // v1.5.1.1 定版：加速默认打开且全局模式，引导页可关闭。
    // 老用户一次性迁移到开+全部加速并落盘标记，之后用户在
    // 引导页/设置里关掉或改安全档都尊重，不再重复强制；
    // 全新安装构造默认已是开+全局，只补标记防关后被顶回。
    if (!settings.accelDefaultApplied) {
      settings.accelDefaultApplied = true;
      if (settingsFileExisted) {
        settings.accelEnabled = true;
        settings.accelMode = accelModeFull;
        settings.accelFullAck = true;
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
    // 下载镜像默认打开 + 多线程默认 32（上限 128，lhj
    // 2026-12-25 定版）：老用户一次性迁移并落盘标记，
    // 之后在设置/引导页关镜像或改线程数都尊重，不重复
    // 强制；全新安装构造默认已是开+32，只补标记。
    if (!settings.mirrorDefaultApplied || !settings.threadsDefaultApplied) {
      if (settingsFileExisted) {
        if (!settings.mirrorDefaultApplied) settings.mirrorEnabled = true;
        if (!settings.threadsDefaultApplied) settings.downloadThreads = 32;
      }
      settings.mirrorDefaultApplied = true;
      settings.threadsDefaultApplied = true;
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
    final mainCache = await _readJson('main_page_cache.json');
    final cachedDiscover = mainCache['discover'];
    if (cachedDiscover is Map) {
      for (final e in cachedDiscover.entries) {
        final category = int.tryParse('${e.key}');
        if (category == null || e.value is! List) continue;
        final items = [
          for (final item in e.value as List)
            if (item is Map) Repo.fromCacheJson(item.cast<String, dynamic>()),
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
      final user = GithubUser.fromJson(cachedProfile.cast<String, dynamic>());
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
    _applyTranslateConfig();
    _applyMirrorConfig();
    _applyAccelConfig();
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
    // 两阶段首帧：settings+onboarding+主缓存先行返回渲染首帧，
    // 收藏/记录/历史等次级数据并行填充（下一事件循环启动，
    // 不阻塞首帧），填充完 notifyListeners 原地刷新。
    unawaited(_loadSecondary());
  }

  bool _secondaryStarted = false;

  Future<void> _loadSecondary() async {
    if (_secondaryStarted) return;
    _secondaryStarted = true;
    try {
      for (final e in (await _readJson('favorites.json')).entries) {
        if (e.value is Map) {
          final repo = Repo.fromCacheJson(
            (e.value as Map).cast<String, dynamic>(),
          );
          // 大小写去重：同仓库只留一份，key 用仓库自身 fullName。
          final key = repo.fullName.contains('/') ? repo.fullName : e.key;
          favorites.removeWhere((k, _) => k.toLowerCase() == key.toLowerCase());
          favorites[key] = repo;
        }
      }
      for (final e in (await _readJson('starred_keys.json')).entries) {
        if (e.value == true) _starredKeys.add(e.key.toLowerCase());
      }
      favoritesLoaded = true;
      notifyListeners();
      for (final e in (await _readJson('matches.json')).entries) {
        if (e.value is Map) {
          final record = MatchRecord.fromJson(
            (e.value as Map).cast<String, dynamic>(),
          );
          // key 以记录内包名为准：旧数据/导入若 key 与包名不一致，
          // 按文件 key 存会留一条查不到的幽灵记录（如自身 skipped
          // 躲在异名 key 下），归一后 ensureSelfAssociation 才能覆盖。
          final key = record.packageName.isNotEmpty
              ? record.packageName
              : e.key;
          matches[key] = record;
        }
      }
      for (final e in (await _readJson('install_records.json')).entries) {
        if (e.value is Map) {
          final record = InstallRecord.fromJson(
            (e.value as Map).cast<String, dynamic>(),
          );
          final key = record.packageName.isNotEmpty
              ? record.packageName
              : e.key;
          installRecords[key] = record;
        }
      }
      for (final e in (await _readJson('ios_install_records.json')).entries) {
        if (e.value is Map) {
          final record = iosr.IosInstallRecord.fromJson(
            (e.value as Map).cast<String, dynamic>(),
          );
          if (record.bundleId.isNotEmpty) iosRecords[record.bundleId] = record;
        }
      }
      ensureSelfAssociation();
      for (final e in (await _readJson('update_cache.json')).entries) {
        if (e.value is Map) {
          updateCache[e.key] = UpdateInfo.fromJson(
            (e.value as Map).cast<String, dynamic>(),
          );
        }
      }
      for (final e in (await _readJson('pending_installs.json')).entries) {
        if (e.value is Map) {
          final pending = PendingInstall.fromJson(
            (e.value as Map).cast<String, dynamic>(),
          );
          if (pending.packageName.isNotEmpty) {
            pendingInstalls[pending.packageName] = pending;
          }
        }
      }
      for (final e in (await _readJson('downloaded_packages.json')).entries) {
        if (e.value is Map) {
          downloadedPackages[e.key] = (e.value as Map).cast<String, Object?>();
        }
      }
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
      unawaited(syncIosSystemSurfaces());
      // 上次测得的镜像延迟先载入：进软件第一下载就按旧序排，
      // 本轮后台静默重测完再更新（官方直连仍默认优先）。
      for (final e in (await _readJson('mirror_latency.json')).entries) {
        if (e.value is num) {
          mirrorLatencyMs[e.key] = (e.value as num).toInt();
          accelLatencyMs[e.key] = (e.value as num).toInt();
        }
      }
      // 上次测得的翻译引擎速度先载入：进软件第一次翻译就按旧测速
      // 优先最快的，本轮后台重测完再更新。
      Translator.instance.restoreLatencyMs({
        for (final e in (await _readJson('translate_latency.json')).entries)
          if (e.value is num) e.key: (e.value as num).toInt(),
      });
      notifyListeners();
      // 每次进软件后台静默连接性测试（lhj 定版）：延迟 2 秒不抢
      // 首屏，只测已开启的下载镜像，结果持久化供下次先用。
      Future<void>.delayed(const Duration(seconds: 2), () async {
        if (lowPowerMode) return; // 低电量跳过启动测速预取
        // 加速开启：含直连一起测、自动选线；加速关时不做加速
        // 测速，仅当镜像功能本身开启才沿旧口径测镜像延迟排序。
        if (settings.accelEnabled) {
          await probeAcceleratorNow();
          return;
        }
        if (!settings.mirrorEnabled &&
            !settings.mirrorAutoSwitch &&
            !settings.searchMirrorAuto) {
          return;
        }
        final enabled = resolveMirrors(
          settings.mirrorOrder,
          settings.mirrorDisabled,
          forDownload: true,
        );
        final result = await probeMirrorLatency(enabled);
        if (result.isNotEmpty) _writeJson('mirror_latency.json', result);
      });
      // 冷启动立即后台读已装列表并识别（不阻塞首屏）：主页/
      // 搜索卡片第一时间就能标已安装，不必先进应用库/详情页
      // 才触发（lhj 2026-12-25：已装 LocalSend 主页仍显示下载）。
      unawaited(refreshInstalled());
      // 恢复登录态（不阻塞启动）：Token 从 Keychain 读，回读用户与星标合并。
      restoreGithubLogin();
      // 进入软件后台自动检查自身更新：延迟几秒不抢启动网络，
      // 节流见 checkSelfUpdateBackground，只亮红点不弹窗不下载。
      Future<void>.delayed(
        const Duration(seconds: 3),
        checkSelfUpdateBackground,
      );
      // 内置浏览器 GitHub 常用位置预下载：延迟不抢启动，预加载与
      // 内置浏览器任一关掉都不预热（设置真生效）；原生 6 小时节流，
      // 外壳资源进 WebView 共享缓存，慢网打开只补页面内容。
      // 翻译测速+预加载：打开软件延迟 4 秒不抢首屏，后台测速
      // 各类翻译（已开启引擎并发短句真翻译计时），之后优先用
      // 测速最快的；测速顺带预热必应会话/微软令牌。预加载关时
      // 不发后台测速请求（设置真生效），全部引擎关闭时无可测。
      Future<void>.delayed(const Duration(seconds: 4), () async {
        if (lowPowerMode || !settings.preloadEnabled) return;
        final result = await Translator.instance.probeEngineSpeeds();
        if (result.isNotEmpty) {
          _writeJson('translate_latency.json', result);
          notifyListeners(); // 设置页引擎测速毫秒刷新
        }
      });
      Future<void>.delayed(const Duration(seconds: 6), () {
        if (lowPowerMode ||
            !settings.preloadEnabled ||
            !settings.useBuiltInBrowser) {
          return;
        }
        PlatformBridge.instance.preloadGithubWeb(
          commonGithubPreloadUrls(login: githubUser?.login ?? ''),
        );
      });
      secondaryLoaded = true;
      notifyListeners();
    } catch (_) {
      // 次级数据损坏不拖垮首帧：已载部分保留，未载按空处理，
      // 收藏骨架解除避免永久骨架。
      favoritesLoaded = true;
      secondaryLoaded = true;
      notifyListeners();
    }
  }

  void _saveGithubAccounts() => _writeJson('github_accounts.json', {
    'active': activeGithubLogin,
    'accounts': [for (final u in githubAccounts) u.toJson()],
  });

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
  Future<void> restoreGithubLogin() async {
    final generation = _authGeneration;
    if (_restoringGeneration == generation) return;
    _restoringGeneration = generation;
    try {
      var login = activeGithubLogin;
      String? token;
      var legacy = false;
      if (login.isNotEmpty) {
        token = await PlatformBridge.instance.secureRead(
          githubTokenStorageKey(login),
        );
      }
      if (token == null || token.isEmpty) {
        token = await PlatformBridge.instance.secureRead('github_token');
        legacy = token != null && token.isNotEmpty;
      }
      if (generation != _authGeneration) return;
      if (token == null || token.isEmpty) {
        // 当前账号无 Token：索引里还有其它账号时切过去恢复。
        final others = githubAccounts
            .where((u) => u.login.toLowerCase() != login.toLowerCase())
            .toList();
        if (others.isNotEmpty && login.isNotEmpty) {
          activeGithubLogin = others.first.login;
          _saveGithubAccounts();
          _restoringGeneration = -1;
          await restoreGithubLogin();
        }
        return;
      }
      final cached = _cachedProfile;
      if (cached != null &&
          (login.isEmpty ||
              cached.login.toLowerCase() == login.toLowerCase())) {
        _githubToken = token;
        githubUser = cached;
        notifyListeners();
      }
      try {
        final user = await GithubAuth.instance.fetchUser(token);
        if (generation != _authGeneration) return;
        _githubToken = token;
        _activateAccount(user);
        if (legacy) {
          // 旧单键迁移到分键，成功才删旧键防丢登录。
          final migrated = await _serializedAuthStore(() async {
            if (generation != _authGeneration) return false;
            final ok = await PlatformBridge.instance.secureStore(
              githubTokenStorageKey(user.login),
              token!,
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
          // Token 真失效：只移除这个账号，切下一个已保存账号。
          final deadLogin = login.isNotEmpty ? login : (cached?.login ?? '');
          _githubToken = null;
          githubUser = null;
          if (deadLogin.isNotEmpty) {
            githubAccounts = githubAccounts
                .where((u) => u.login.toLowerCase() != deadLogin.toLowerCase())
                .toList();
          }
          activeGithubLogin = githubAccounts.isEmpty
              ? ''
              : githubAccounts.first.login;
          _saveGithubAccounts();
          if (githubAccounts.isEmpty) _clearProfileCache();
          await _serializedAuthStore(() async {
            if (generation != _authGeneration) return;
            if (deadLogin.isNotEmpty) {
              await PlatformBridge.instance.secureDelete(
                githubTokenStorageKey(deadLogin),
              );
            }
            if (legacy) {
              await PlatformBridge.instance.secureDelete('github_token');
            }
          });
          notifyListeners();
          if (githubAccounts.isNotEmpty && generation == _authGeneration) {
            _restoringGeneration = -1;
            await restoreGithubLogin();
          }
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
  Future<({bool alreadyExisted, String login})> completeGithubLogin(
    String token,
  ) async {
    if (token.isEmpty) {
      throw GithubAuthException(
        tr('登录失败：未拿到有效 Token', 'Login failed: No valid token was obtained'),
      );
    }
    final generation = ++_authGeneration;
    final user = await GithubAuth.instance.fetchUser(token);
    final stored = await _serializedAuthStore<bool?>(() async {
      if (generation != _authGeneration) return null;
      final ok = await PlatformBridge.instance.secureStore(
        githubTokenStorageKey(user.login),
        token,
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
      return (alreadyExisted: false, login: '');
    }
    // 同号检测以入索引前一刻的已保存名单为准（大小写
    // 不敏感）：已存在只更新凭据/资料并切换，不算新增。
    final alreadyExisted = githubAccountAlreadyExists(
      githubAccounts,
      user.login,
    );
    _githubToken = token;
    _activateAccount(user);
    authError = null;
    notifyListeners();
    await syncStarred();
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
    final generation = ++_authGeneration;
    GithubAuth.instance.cancelPolling();
    final token = await PlatformBridge.instance.secureRead(
      githubTokenStorageKey(target.login),
    );
    if (generation != _authGeneration) return null;
    if (token == null || token.isEmpty) {
      return tr(
        '@${target.login} 的登录凭据不存在，请重新添加该账号',
        'No saved credential for @${target.login}; add the account again',
      );
    }
    _githubToken = token;
    _activateAccount(target);
    authError = null;
    notifyListeners();
    try {
      final user = await GithubAuth.instance.fetchUser(token);
      if (generation != _authGeneration || _githubToken != token) {
        return null;
      }
      _activateAccount(user);
      notifyListeners();
      await syncStarred();
    } on GithubAuthException catch (e) {
      if (generation != _authGeneration) return null;
      if (e.statusCode == 401) {
        await removeGithubAccount(target.login);
        return tr(
          '@${target.login} 登录已失效，已移除该账号',
          '@${target.login} sign-in expired; account removed',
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
    githubAccounts = githubAccounts
        .where((u) => u.login.toLowerCase() != login.toLowerCase())
        .toList();
    if (!isCurrent) {
      _saveGithubAccounts();
      notifyListeners();
      return _serializedAuthStore(
        () =>
            PlatformBridge.instance.secureDelete(githubTokenStorageKey(login)),
      );
    }
    _authGeneration++;
    GithubAuth.instance.cancelPolling();
    _githubToken = null;
    githubUser = null;
    activeGithubLogin = githubAccounts.isEmpty
        ? ''
        : githubAccounts.first.login;
    _saveGithubAccounts();
    if (githubAccounts.isEmpty) {
      _clearProfileCache();
      _starredKeys.clear();
      _saveStarredKeys();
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
    final token = _githubToken;
    if (token == null || token.isEmpty) return;
    final generation = _authGeneration;
    try {
      final user = await GithubAuth.instance.fetchUser(token);
      if (generation != _authGeneration || _githubToken != token) return;
      _activateAccount(user);
      authError = null;
      notifyListeners();
    } catch (e) {
      if (generation != _authGeneration) return;
      authError = '$e';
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
    for (final key in _starredKeys) key: true,
  });

  /// 星标同步：星标为准补齐但不覆盖本地更全字段；此前同步过、
  /// 现已取消星标的从收藏移除；本地独有收藏保留；大小写去重。
  Future<void> syncStarred() async {
    final token = _githubToken;
    if (token == null || token.isEmpty) return;
    final generation = _authGeneration;
    final mutationSeq = _favoriteMutationSeq;
    try {
      final starred = await GithubAuth.instance.fetchStarred(token);
      if (generation != _authGeneration || _githubToken != token) return;
      if (mutationSeq != _favoriteMutationSeq) {
        // 拉取期间本地收藏被切换：旧快照作废重拉，
        // 不复活刚取消的、不删刚收藏的。
        await syncStarred();
        return;
      }
      final newKeys = <String>{};
      for (final repo in starred) {
        final lower = repo.fullName.toLowerCase();
        newKeys.add(lower);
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
            hasIosInstaller: local.hasIosInstaller,
            installerUnknown: local.installerUnknown && !local.hasIosInstaller,
          );
        }
      }
      // 已取消星标（此前同步过、这次不在星标里）→ 移除收藏镜像。
      for (final oldKey in _starredKeys.difference(newKeys)) {
        final key = _favoriteKey(oldKey);
        if (key != null) favorites.remove(key);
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
      githubUser = null;
      activeGithubLogin = '';
      _saveGithubAccounts();
      _clearProfileCache();
      _starredKeys.clear();
      _saveStarredKeys();
      notifyListeners();
      return _serializedAuthStore(
        () => PlatformBridge.instance.secureDelete('github_token'),
      );
    }
    final deleted = await removeGithubAccount(login);
    if (!deleted) {
      authError = tr(
        '已退出当前账号，但安全存储中的 Token 删除失败，请重新添加后退出一次',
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
    githubUser = null;
    githubAccounts = [];
    activeGithubLogin = '';
    _saveGithubAccounts();
    _clearProfileCache();
    _starredKeys.clear();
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
        '已退出全部账号，但安全存储中的部分 Token 删除失败，请重新添加对应账号后再退出一次',
        'Signed out of all accounts, but deleting some tokens failed; add those accounts again and sign out once more.',
      );
      notifyListeners();
    }
    return deleted;
  }

  void _saveFavorites() {
    unawaited(syncIosSystemSurfaces());
    _writeJson(
      'favorites.json',
      favorites.map((k, v) => MapEntry(k, v.toJson())),
    );
  }

  Future<Map<String, dynamic>> _readJson(String name) async {
    final file = _file(name);
    try {
      if (!await file.exists()) return {};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) return decoded.cast<String, dynamic>();
      throw const FormatException('not a json object');
    } catch (_) {
      // 损坏 JSON 不静默覆盖：先备份 .bak 保留原件，再返回空表。
      try {
        if (await file.exists()) {
          final bak = _file('$name.bak');
          if (!await bak.exists()) await file.copy(bak.path);
        }
      } catch (_) {}
      persistError = tr(
        '$name 数据损坏，已备份为 $name.bak 并以空数据启动',
        '$name data is damaged, has been backed up as $name.bak and started with empty data',
      );
      return {};
    }
  }

  final Map<String, Future<void>> _writeChains = {};
  int _writeSeq = 0;

  /// 串行队列 + 唯一 tmp 原子写：并发保存不撞同一 tmp、不丢更新。
  /// 调用时即编码快照，避免排队期间数据被改。失败记 persistError。
  Future<void> _writeJson(String name, Object? data) {
    final encoded = jsonEncode(data);
    final previous = _writeChains[name] ?? Future<void>.value();
    final task = previous.then((_) async {
      final tmp = _file(
        '$name.${DateTime.now().microsecondsSinceEpoch}.${_writeSeq++}.tmp',
      );
      try {
        await tmp.parent.create(recursive: true);
        await tmp.writeAsString(encoded, flush: true);
        await tmp.rename(_file(name).path);
      } catch (e) {
        persistError = tr('$name 保存失败：$e', '$name Save failed: $e');
        try {
          if (await tmp.exists()) await tmp.delete();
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

  /// 翻译配置同步：目标语种 auto 时按界面语言/系统语种解析
  /// （各国用户默认译到自己的语言），引擎链随之特调。
  void _applyTranslateConfig() {
    final locale = PlatformDispatcher.instance.locale;
    Translator.instance.configure(
      settings.translateEngineOrder,
      settings.translateEngineDisabled,
      target: resolveTranslateTarget(
        settings.translateTarget,
        settings.language,
        locale.languageCode,
        locale.countryCode ?? '',
      ),
    );
  }

  /// 镜像优先级同步到 Api，并把首个已开启下载镜像写回旧单选字段
  /// （mirrorId/Name/Template），兼容旧逻辑与备份口径。
  void _applyMirrorConfig() {
    Api.instance.configureMirrors(
      settings.mirrorOrder,
      settings.mirrorDisabled,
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

  /// 需注册加速服务密钥（安全存储，与 GitHub Token 分开）。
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

  /// 手动/进软件测速：含直连一起比，结果持久化并刷新界面。
  /// 加速关时不测（返回空），不偷偷发测速请求。
  Future<Map<String, int>> probeAcceleratorNow() async {
    if (!settings.accelEnabled || accelProbing) return const {};
    accelProbing = true;
    notifyListeners();
    try {
      final result = await probeAccelerator();
      accelProbedAt = DateTime.now().millisecondsSinceEpoch;
      if (result.isNotEmpty) _writeJson('mirror_latency.json', result);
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
    var changed = false;
    for (final app in installedApps) {
      if (app.packageName == selfPackage) continue;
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
    if (changed) _saveMatches();
  }

  void updateSettings(void Function(AppSettings s) change) {
    final versionNameAutoWas = settings.versionNameAutoAssociate;
    change(settings);
    if (!versionNameAutoWas && settings.versionNameAutoAssociate) {
      _applyVersionNameAutoAssociate();
    }
    _applyTranslateConfig();
    _applyMirrorConfig();
    _applyAccelConfig();
    notifyListeners();
    _writeJson('settings.json', settings.toJson());
  }

  /// 下拉刷新收藏：从磁盘重读（真刷新，不假装）。
  Future<void> reloadFavorites() async {
    // 先读完组装新表再一次性替换，刷新过程不闪空。
    final fresh = <String, Repo>{};
    for (final e in (await _readJson('favorites.json')).entries) {
      if (e.value is Map) {
        fresh[e.key] = Repo.fromCacheJson(
          (e.value as Map).cast<String, dynamic>(),
        );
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

  bool isFavorite(String fullName) => _favoriteKey(fullName) != null;

  /// 是否真在 GitHub 星标集内（与本地独有收藏区分）。
  bool isStarred(String fullName) =>
      _starredKeys.contains(fullName.toLowerCase());

  /// 本地独有收藏：已收藏但还没真加入 GitHub 星标的仓库。
  /// 登录后弹窗第 2 页 / 收藏页一键加入星标只处理这一批，
  /// 已星标的不重复打接口；未登录时全部收藏都在此列，
  /// 入口只在登录后显示。按仓库名排序，弹窗里顺序稳定。
  List<Repo> get localOnlyFavorites =>
      favorites.values.where((r) => !isStarred(r.fullName)).toList()..sort(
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
      authError = null;
      _saveStarredKeys();
      notifyListeners();
      return null;
    } catch (e) {
      if (generation != _authGeneration) {
        return tr('登录状态已变化，请重新登录', 'Login state changed; please sign in again');
      }
      authError = tr('星标同步失败：$e', 'Star sync failed: $e');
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
    final previous = _toggleChains[key] ?? Future<void>.value();
    final task = previous
        .then((_) => _toggleFavoriteOnce(repo))
        .catchError((_) {});
    _toggleChains[key] = task;
    return task;
  }

  Future<void> _toggleFavoriteOnce(Repo repo) async {
    _favoriteMutationSeq++;
    final lower = repo.fullName.toLowerCase();
    final existingKey = _favoriteKey(repo.fullName);
    final wasFavorite = existingKey != null;
    // 是否真在 GitHub 星标里（同步过/登录后加过）：本地独有
    // 收藏不在星标集内，取消时只删本地，绝不打 unstar 接口
    // ——旧逻辑对本地收藏也调 unstar，404/失败回滚导致
    // 登录后本地收藏删不掉。
    final wasStarred = _starredKeys.contains(lower);
    final previousRepo = wasFavorite ? favorites[existingKey] : null;
    if (wasFavorite) {
      favorites.remove(existingKey);
      _starredKeys.remove(lower);
    } else {
      favorites[repo.fullName] = repo;
    }
    notifyListeners();
    _saveFavorites();
    if (wasStarred) _saveStarredKeys();
    final token = _githubToken;
    if (token == null || token.isEmpty) return;
    if (wasFavorite && !wasStarred) return; // 本地独有：已删完
    try {
      if (wasFavorite) {
        await GithubAuth.instance.unstar(token, repo.fullName);
      } else {
        await GithubAuth.instance.star(token, repo.fullName);
        _starredKeys.add(lower);
      }
      _saveStarredKeys();
    } catch (e) {
      // 回滚本地镜像与真实星标一致（星标集只恢复原本真星标的）。
      if (wasFavorite) {
        favorites[repo.fullName] = previousRepo ?? repo;
        if (wasStarred) _starredKeys.add(lower);
      } else {
        final key = _favoriteKey(repo.fullName);
        if (key != null) favorites.remove(key);
        _starredKeys.remove(lower);
      }
      authError = tr('星标同步失败：$e', 'Star sync failed: $e');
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
  /// 会话内已补拉候选缓存（fullName 小写 → 元信息模板），
  /// 同仓库被多个应用/多轮识别引用不重复联网；失败不缓存可重试。
  final Map<String, MatchCandidate> _enrichedCandidateCache = {};
  final Set<String> _enrichingPackages = {};

  bool _candidateNeedsEnrichment(MatchCandidate c) =>
      c.latestTag.isEmpty ||
      c.historyTags.isEmpty ||
      c.assetNames.isEmpty ||
      c.downloads == 0;

  /// 补拉单个候选的仓库+Release 信息（两路并行、整体 12 秒封顶）。
  /// 任一路失败只用另一路；全失败/超时返回原候选，识别照常
  /// 按原置信度判定，不假数据、不拖垮整轮。
  Future<MatchCandidate> _enrichCandidate(MatchCandidate candidate) async {
    final key = candidate.fullName.toLowerCase();
    final cached = _enrichedCandidateCache[key];
    if (cached != null) return mergeCandidateMeta(candidate, cached);
    if (!_candidateNeedsEnrichment(candidate)) return candidate;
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
        // 下载量取后端汇总与近 20 个 Release 资产汇总的大者，
        // 两者都是真实观测下限，不相加防重复计数。
        downloads: assetDownloads > (repo?.downloadCount ?? 0)
            ? assetDownloads
            : (repo?.downloadCount ?? 0),
        latestTag: (repo?.latestTag.isNotEmpty ?? false)
            ? repo!.latestTag
            : (releases.isEmpty ? '' : releases.first.tag),
        historyTags: dedup(releases.map((r) => r.tag), 20),
        releaseNames: dedup(releases.map((r) => r.name), 20),
        // IPA 资产名优先（下载详情名称判定最相关），其余资产随后。
        assetNames: dedup([
          for (final r in releases)
            for (final a in r.assets)
              if (a.isIpa) a.name,
          for (final r in releases)
            for (final a in r.assets)
              if (!a.isIpa) a.name,
        ], 40),
      ),
    );
    if (_enrichedCandidateCache.length >= 100) {
      _enrichedCandidateCache.remove(_enrichedCandidateCache.keys.first);
    }
    _enrichedCandidateCache[key] = enriched;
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
        if (!_candidateNeedsEnrichment(candidates[j])) continue;
        if (adjustedConfidence(app, candidates[j]) < 0.20) continue;
        // 会话缓存命中不联网，不占本轮预算。
        final cached = _enrichedCandidateCache.containsKey(
          candidates[j].fullName.toLowerCase(),
        );
        if (!cached && !tryConsume()) break;
        tasks.add((i, j));
      }
    }
    var next = 0;
    Future<void> worker() async {
      while (next < tasks.length) {
        final (i, j) = tasks[next++];
        entries[i].$2[j] = await _enrichCandidate(entries[i].$2[j]);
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
    // 回前台必刷新应用库（增量 diff，不整界面重刷）：重读已装、
    // 确认刚安装的收录、最近安装优先识别、重算更新消误报。
    // 联网复查带 TTL 节流（见 checkAllUpdates force=false）。
    if (_githubToken != null && githubUser == null) {
      restoreGithubLogin(); // 断网保留的登录态回前台重试恢复
    }
    installedApps = await PlatformBridge.instance.installedApps();
    installedLoaded = true;
    _confirmPendingInstalls();
    final byPackage = {for (final a in installedApps) a.packageName: a};
    var changed = false;
    for (final entry in updateCache.entries.toList()) {
      final app = byPackage[entry.key];
      if (app == null) continue;
      final verdict = compareVersions(
        latestTag: entry.value.latestTag,
        installedVersion: app.versionName,
      ).verdict;
      // 版本判不了（unknown）不清真更新角标，只认明确 upToDate/newer。
      if (verdict != VersionVerdict.unknown && verdict != entry.value.verdict) {
        final old = entry.value;
        updateCache[entry.key] = UpdateInfo(
          packageName: old.packageName,
          fullName: old.fullName,
          latestTag: old.latestTag,
          verdict: verdict,
          assetName: old.assetName,
          assetUrl: old.assetUrl,
          assetSize: old.assetSize,
          altAssetName: old.altAssetName,
          altAssetUrl: old.altAssetUrl,
          altAssetSize: old.altAssetSize,
          pickReason: old.pickReason,
          checkedAt: old.checkedAt,
        );
        changed = true;
      }
    }
    if (changed) _saveUpdateCache();
    _reevaluatePendingMatches();
    _bumpInstalledRevision();
    notifyListeners();
    _schedulePendingRecheck();
    if (settings.autoRecognize) await recognizeInstalled(force: false);
    if (settings.autoCheckUpdates) await checkAllUpdates(force: false);
    // 回前台也顺带后台查自身更新（内部节流，不打扰）。
    checkSelfUpdateBackground();
  }

  bool _pendingRecheckScheduled = false;

  /// 系统安装器返回时安装可能还没落盘：回前台首读没确认到
  /// 待确认安装时，延迟再读一次确认，避免装好了界面还停在
  /// 「直接安装/待确认」要等下次回前台才变。
  void _schedulePendingRecheck() {
    if (_pendingRecheckScheduled || pendingInstalls.isEmpty) return;
    _pendingRecheckScheduled = true;
    Future<void>.delayed(const Duration(seconds: 3), () async {
      _pendingRecheckScheduled = false;
      if (pendingInstalls.isEmpty) return;
      installedApps = await PlatformBridge.instance.installedApps();
      installedLoaded = true;
      _confirmPendingInstalls();
      notifyListeners();
    });
  }

  /// 安装收录确认：已装列表重读后，待确认安装真实装上/更新到位才
  /// 写安装记录+关联进应用库；取消/失败保留待确认，过期清理不假收录。
  /// 已收录同仓库的不重复写。返回本次新收录数。
  int _confirmPendingInstalls() {
    final byPackage = {for (final a in installedApps) a.packageName: a};
    final now = DateTime.now().millisecondsSinceEpoch;
    var collected = 0;
    var dirty = false;
    for (final pending in pendingInstalls.values.toList()) {
      final installed = byPackage[pending.packageName];
      if (pending.packageName == selfPackage &&
          installConfirmed(pending, installed)) {
        // 自身待确认安装（自更新/从别处装的同包名包）不许把
        // 关联写到别的仓库：确定性关联自家仓库（解除墓碑除外，
        // ensureSelfAssociation 内部尊重），只清待确认记录。
        pendingInstalls.remove(pending.packageName);
        dirty = true;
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
        if (!already) collected++;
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
    // 更新装好立即清更新缓存：已装不低于最新 tag 的条目直接移除，
    // 角标与可更新列表同步消失，不等联网复查。
    var cacheDirty = false;
    for (final entry in updateCache.entries.toList()) {
      final app = byPackage[entry.key];
      if (app == null) continue;
      final verdict = compareVersions(
        latestTag: entry.value.latestTag,
        installedVersion: app.versionName,
      ).verdict;
      if (verdict == VersionVerdict.upToDate) {
        updateCache.remove(entry.key);
        cacheDirty = true;
      }
    }
    if (cacheDirty) _saveUpdateCache();
    // 收录回写后兜底：自身关联不被任何收录路径带偏。
    ensureSelfAssociation();
    return collected;
  }

  /// 本地重判已有待确认记录（不联网）：识别规则升级后，
  /// 旧 pending 里已有强证据的直接自动关联（如 LocalSend
  /// 包名尾段带 _app 后缀），不等手动重新识别。skipped/
  /// unlinked/confirmed 是用户决定，不动。
  void _reevaluatePendingMatches() {
    var changed = false;
    for (final app in installedApps) {
      if (app.packageName == selfPackage) continue;
      if (installRecords.containsKey(app.packageName)) continue;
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
      _bumpInstalledRevision();
    }
  }

  Future<void> refreshInstalled() async {
    installedApps = await PlatformBridge.instance.installedApps();
    installedLoaded = true;
    _confirmPendingInstalls();
    ensureSelfAssociation();
    _reevaluatePendingMatches();
    _bumpInstalledRevision();
    notifyListeners();
    if (settings.autoRecognize) {
      await recognizeInstalled(force: false);
    }
  }

  /// 自动识别：分批 ≤25 发 external-match。
  /// force=false 只认没有记录的；force=true 手动重新识别
  /// （用户确认过的不动，解除过关联的重新试）。隐私开关关时不发送。
  Future<void> recognizeInstalled({required bool force}) async {
    if (recognizing || (!force && !settings.autoRecognize)) return;
    // 手动重新识别是明确重新关联意图：清自身解除墓碑后
    // 确定性认回（与解除弹窗「手动重新识别才会再试」一致）；
    // 自动识别（force=false）尊重墓碑不复活。
    if (force && matches[selfPackage]?.status == 'unlinked') {
      matches.remove(selfPackage);
    }
    ensureSelfAssociation();
    final targets =
        installedApps.where((app) {
            if (app.packageName == selfPackage) return false;
            if (installRecords.containsKey(app.packageName)) return false;
            final record = matches[app.packageName];
            // 不确认：自动识别不再反复弹；手动重新识别（force）允许重试。
            if (record?.status == 'skipped' && !force) return false;
            if (force) return record?.status != 'confirmed';
            if (record == null) return true;
            // 缓存：已识别/待确认不重复请求；未识别的 7 天后才重试。
            return record.status == 'none' &&
                DateTime.now().millisecondsSinceEpoch - record.time >
                    7 * 24 * 3600 * 1000;
          }).toList()
          // 最近安装/更新的优先识别（刚装完返回先认它）。
          ..sort((a, b) => b.lastUpdateTime.compareTo(a.lastUpdateTime));
    if (targets.isEmpty) return;
    recognizing = true;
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
        final batch = targets.skip(i).take(25).toList();
        var result = <String, List<MatchCandidate>>{};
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
      for (final app in fallbackTargets.take(fallbackCap)) {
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
          '识别失败：${backendError.message}，可下拉刷新或点重新识别',
          'Recognition failed: ${backendError.message}, you can pull down to refresh or tap to re-identify',
        );
      }
    } finally {
      // 识别回写后兜底自身关联（识别期间用户明确解除的墓碑
      // 由 ensureSelfAssociation 内部尊重，不复活）。
      ensureSelfAssociation();
      recognizing = false;
      notifyListeners();
    }
  }

  /// 搜索引擎二轮召回：后端 external-match 没认出时，按软件名/
  /// 包名尾段/作者段多路走完整搜索链（后端索引→GitHub 直连→
  /// 镜像、翻译扩展、模糊排序），结果转候选合并。单路失败继续
  /// 下一路；找到强证据候选提前收工省配额。无强证据只进待确认。
  Future<List<MatchCandidate>> _searchRecognitionCandidates(
    InstalledApp app,
  ) async {
    final repos = <String, Repo>{};
    for (final query in recognitionSearchQueries(app)) {
      try {
        final result = await Api.instance.search(
          query,
          0,
          translationSearch:
              settings.autoTranslate && settings.translationSearch,
          searchMirror: settings.searchMirrorAuto,
          preferredMirrorTemplate: settings.mirrorTemplate,
        );
        for (final repo in result.items) {
          repos.putIfAbsent(repo.fullName.toLowerCase(), () => repo);
        }
      } on ApiException {
        // 单路搜索失败继续下一路，不整单放弃。
        continue;
      }
      final ranked = rankRecognitionRepos(app, repos.values.toList());
      if (ranked.isNotEmpty &&
          hasStrongRecognitionEvidence(
            app,
            searchCandidate(app, ranked.first),
            versionNameAutoAssociate: settings.versionNameAutoAssociate,
          )) {
        break;
      }
    }
    return rankRecognitionRepos(app, repos.values.toList())
        .map((repo) => searchCandidate(app, repo))
        .where((c) => c.confidence >= 0.40)
        .take(8)
        .toList();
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

  /// 手动移除一条待确认安装记录（取消安装后清理用）：
  /// 只删记录并落盘，不卸载应用、不删已下载包、不动关联。
  /// 正常装好时由 _confirmPendingInstalls 自动删除，无需手动。
  void removePendingInstall(String packageName) {
    if (pendingInstalls.remove(packageName) == null) return;
    _savePendingInstalls();
    notifyListeners();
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
    if (packageName == selfPackage &&
        matches[packageName]?.status != 'unlinked') {
      return selfRepo;
    }
    return installRecords[packageName]?.fullName ??
        matches[packageName]?.linkedFullName;
  }

  /// 仓库当前关联的已装应用（无则 null，大小写不敏感）。
  InstalledApp? linkedAppForRepo(String fullName) {
    final key = fullName.toLowerCase();
    for (final app in installedApps) {
      if (linkedFullName(app)?.toLowerCase() == key) return app;
    }
    return null;
  }

  /// 已安装且已关联仓库的 fullName 小写集（首页/搜索页
  /// 隐藏已安装过滤与卡片已安装标记共用同一口径）。
  Set<String> get installedRepoKeys => {
    for (final app in installedApps)
      if (linkedFullName(app) != null) linkedFullName(app)!.toLowerCase(),
  };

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
    final linked = installedApps
        .where((app) => linkedFullName(app) != null)
        .toList();
    if (linked.isEmpty) return;
    checkingUpdates = true;
    updateError = null;
    notifyListeners();
    var failures = 0;
    try {
      // 有限并行（4 路）：逐个串行时每个应用后端+GitHub 兜底
      // 最长数十秒，应用多时检查像卡死；自身走自更新通道
      // 同步红点，不重复走普通仓库检查。
      var next = 0;
      Future<void> worker() async {
        while (next < linked.length) {
          final app = linked[next++];
          try {
            if (app.packageName == selfPackage) {
              await _fetchLatestSelfRelease();
            } else {
              await checkUpdate(app);
            }
          } catch (_) {
            failures++;
          }
        }
      }

      await Future.wait([
        for (var i = 0; i < 4 && i < linked.length; i++) worker(),
      ]);
    } finally {
      checkingUpdates = false;
      _lastUpdateCheckAt = DateTime.now();
    }
    if (failures > 0)
      updateError = tr(
        '$failures 个应用检查失败，稍后重试',
        '$failures app checks failed, try again later',
      );
    _saveUpdateCache();
    notifyListeners();
  }

  Future<UpdateInfo> checkUpdate(InstalledApp app) async {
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
        tr('该仓库没有 Release', 'There is no Release in this repository'),
      );
    }
    final stable = releases.where((r) => !r.prerelease).toList();
    if (stable.isEmpty) {
      // 只有预发布版：不误推更新，如实标待确认且不可一键更新。
      final info = UpdateInfo(
        packageName: app.packageName,
        fullName: fullName,
        latestTag: releases.first.tag,
        verdict: VersionVerdict.unknown,
        pickReason: tr(
          '只有预发布版 ${releases.first.tag}，未自动推送',
          'Only pre-release version ${releases.first.tag}, not automatically pushed',
        ),
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      updateCache[app.packageName] = info;
      _saveUpdateCache();
      notifyListeners();
      return info;
    }
    // 不假设列表顺序（后端可能按发布时间排、维护版排在新版前）：
    // 按版本全序取最高正式版，判不了版本的排最后。
    final latest =
        ([...stable]..sort((a, b) {
              final cmp = compareVersionTags(a.tag, b.tag);
              if (cmp == null) {
                return compareVersionTags(a.tag, a.tag) == null ? 1 : -1;
              }
              return -cmp;
            }))
            .first;
    final compare = compareVersions(
      latestTag: latest.tag,
      installedVersion: app.versionName,
    );
    final pick = pickAsset(
      latest.assets,
      settings.targetArch,
      order: settings.pickOrder,
    );
    // 无可安装 IPA（zip 安装的模块类应用）：记 zip 兜底资产供
    // 应用库单独一栏下载；这类不算可更新提示（见 hasNonIpaUpdate）。
    final alt = pick.asset == null
        ? pickZipAsset(latest.assets, settings.targetArch)
        : null;
    final info = UpdateInfo(
      packageName: app.packageName,
      fullName: fullName,
      latestTag: latest.tag,
      verdict: compare.verdict,
      assetName: pick.asset?.name ?? '',
      assetUrl: pick.asset?.url ?? '',
      assetSize: pick.asset?.size ?? 0,
      altAssetName: alt?.name ?? '',
      altAssetUrl: alt?.url ?? '',
      altAssetSize: alt?.size ?? 0,
      pickReason: pick.reason,
      checkedAt: DateTime.now().millisecondsSinceEpoch,
    );
    updateCache[app.packageName] = info;
    _saveUpdateCache();
    notifyListeners();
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

  bool _downloadBusy = false;
  DownloadCancelToken? _activeCancelToken;
  String _liveActivityId = '';
  int _liveActivityLastUpdateMs = 0;

  /// 同步 iOS 系统面：小组件快照（最近到期记录+热门仓库）与
  /// Spotlight 索引（收藏仓库）。只写真实已有数据，缺失显示空状态。
  Future<void> syncIosSystemSurfaces() async {
    try {
      await _syncIosSystemSurfacesInner();
    } catch (_) {
      // 系统面同步失败不影响主功能（测试环境无通道、扩展被剥离等）。
    }
  }

  Future<void> _syncIosSystemSurfacesInner() async {
    final records = iosr.sortedByUrgency(iosRecords.values.toList());
    final expiring = records
        .where((r) => !r.isPermanent && r.expiresAt != null)
        .firstOrNull;
    final hot = <String>[
      for (final category in [1, 0, 3])
        for (final repo in discoverCache[category] ?? const <Repo>[])
          repo.fullName,
    ];
    final seen = <String>{};
    hot.retainWhere(seen.add);
    await PlatformBridge.instance.updateWidgetSnapshot(
      expiryAppName: expiring?.repoFullName,
      expiryAtMs: expiring?.expiresAt?.millisecondsSinceEpoch,
      hotRepos: hot.take(3).toList(),
    );
    await PlatformBridge.instance.indexSpotlight([
      for (final repo in favorites.values.take(100))
        {
          'id': 'repo:${repo.fullName}',
          'title': repo.fullName,
          'description': repo.description,
          'keywords': [repo.name, repo.owner, ...repo.topics.take(5)],
        },
    ]);
  }

  /// 是否有下载/安装进行中（UI 取消按钮显隐用）。
  bool get downloadRunning => _downloadBusy;

  /// 取消当前下载（UI 线接按钮调此 API）。返回是否真有下载被取消；
  /// 已进入安装阶段时返回 false（安装不可取消）。分片保留可续传。
  bool cancelDownload() {
    final token = _activeCancelToken;
    if (token == null || token.isCancelled) return false;
    token.cancel();
    download.value = DownloadState(
      fileName: download.value.fileName,
      downloaded: download.value.downloaded,
      total: download.value.total,
      status: tr('正在取消…', 'Canceling…'),
      segments: download.value.segments,
    );
    return true;
  }

  /// 资产落盘安全文件名（basename 白名单净化，防穿越）。
  String downloadedFileName(ReleaseAsset asset) =>
      safeDownloadFileName(asset.name);

  File _downloadedFile(ReleaseAsset asset) =>
      File('$downloadDir/${downloadedFileName(asset)}');

  /// 是否已下载且可复用：文件在、大小一致、记录绑定 repo/tag 一致
  /// （传了才比对；downloadAsset 内部必传）、IPA 头为 PK。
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
    final f = File('$downloadDir/$safeName');
    if (!f.existsSync()) return false;
    final len = f.lengthSync();
    if (asset.size > 0 ? len != asset.size : len <= 0) return false;
    if (asset.isIpa && !hasZipHeaderSync(f)) return false;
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
  }) {
    downloadedPackages[downloadedFileName(asset)] = {
      'repo': repo ?? '',
      'tag': tag ?? '',
      'size': asset.size,
      'digest': verifiedDigest.trim().toLowerCase(),
      'assetName': asset.name,
      'url': asset.url,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    _writeJson('downloaded_packages.json', downloadedPackages);
  }

  /// digest 严格校验：为空=无从校验放行；非空但算法未知/格式
  /// 畸形一律不通过（fail-closed，旧逻辑对未知算法与畸形
  /// 长度直接放行）。见 downloader.matchesSha256Digest。
  Future<bool> _verifyDigest(File file, String digest) =>
      matchesSha256Digest(file, digest);

  /// 清理已下载包（设置入口）：删下载目录 IPA 及其分片/元数据与记录，
  /// 返回删除的 IPA 数。下载进行中拒绝（返回 -1），防删正在写的文件。
  int clearDownloadedPackages() {
    if (_downloadBusy) return -1;
    var count = 0;
    final dir = Directory(downloadDir);
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (lower.endsWith('.ipa')) {
          try {
            e.deleteSync();
            count++;
          } catch (_) {}
        } else if (lower.contains('.ipa.part') ||
            lower.endsWith('.ipa.meta.json')) {
          try {
            e.deleteSync();
          } catch (_) {}
        }
      }
    }
    downloadedPackages.clear();
    _writeJson('downloaded_packages.json', downloadedPackages);
    download.value = const DownloadState();
    notifyListeners();
    return count;
  }

  /// 下载资产并（按设置）自动拉起安装；记录安装映射供更新检查。
  /// 返回下载文件路径，失败抛 ApiException。
  Future<String> downloadAsset(
    ReleaseAsset asset, {
    String? repoFullName,
    String? tag,
    String? packageName,
    String? expectedPackageName,
    String line = 'auto', // auto / direct / mirror（自定义安装）
    bool? autoInstall,
    String installMethod = 'installer', // installer=跟随设置 / system/root/shizuku/thirdParty/openWith/downloadOnly
    int? connectionsOverride,
  }) async {
    if (_downloadBusy || _pendingInstallBusy) {
      throw ApiException(
        tr(
          '已有下载在进行，请等它完成',
          'The download is already in progress, please wait for it to complete',
        ),
      );
    }
    _downloadBusy = true;
    if (settings.liveActivities) {
      final started = await PlatformBridge.instance.startLiveActivity(
        enabled: true,
        kind: 'download',
        title: repoFullName ?? asset.name,
        progress: 0,
        statusText: tr('下载中', 'Downloading'),
        bundleId: packageName ?? expectedPackageName ?? '',
      );
      _liveActivityId = started.ok ? started.id : '';
    } else {
      _liveActivityId = '';
    }
    final cancelToken = DownloadCancelToken();
    _activeCancelToken = cancelToken;
    final dest = _downloadedFile(asset);
    download.value = DownloadState(
      fileName: asset.name,
      total: asset.size,
      running: true,
      status: tr('连接中…', 'Connecting…'),
    );
    try {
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
        // 线路顺序按设置镜像优先级：已开启下载镜像（最多 8 个，
        // 后端探活 down 的跳过）→ 直连；失败自动回退。
        // 自定义选「镜像」视为明确同意走镜像；自动模式仍受
        // mirrorEnabled 总开关约束，不绕过风险确认。
        final urls = <String>[];
        // GitHub 镜像只适用于 GitHub 地址：浏览器下载的任意
        // 网页文件走镜像既下不到、又把地址发给第三方镜像，
        // 非 GitHub 地址一律直连（自定义选镜像也不例外）。
        final assetHost = Uri.tryParse(asset.url)?.host.toLowerCase() ?? '';
        final isGithubAsset =
            assetHost == 'github.com' ||
            assetHost.endsWith('.github.com') ||
            assetHost.endsWith('.githubusercontent.com');
        // 官方优先（lhj 定版）：自动模式默认先走官方直连，
        // 失败或 5 秒零数据后真切换到按连接延迟排序的镜像源；
        // 镜像自动切换关且未开镜像时只走官方。显式选镜像则
        // 镜像在前、官方兜底。
        final useMirrors =
            isGithubAsset &&
            (line == 'mirror' ||
                (line == 'auto' &&
                    (settings.accelEnabled ||
                        settings.mirrorEnabled ||
                        settings.mirrorAutoSwitch)));
        if (useMirrors) {
          // 多线路切换：自动切换开，或用户显式选了镜像线路
          // （镜像重试/自定义安装）时，至多 8 个镜像依次切换、
          // 最终回退直连；自动模式且自动切换关才只走首选镜像。
          final multiLine = settings.mirrorAutoSwitch || line == 'mirror';
          var ordered = resolveMirrors(
            settings.mirrorOrder,
            settings.mirrorDisabled,
            forDownload: true,
          );
          if (multiLine) {
            try {
              final probed = await Api.instance.mirrors();
              final down = {
                for (final m in probed)
                  if (m.status == 'down') m.id,
              };
              ordered = ordered.where((m) => !down.contains(m.id)).toList();
            } catch (_) {}
          }
          // 按进软件时后台测得的连接延迟排序（低延迟在前，
          // 测失败/未测的保持原优先级排后）。
          ordered = sortMirrorsByLatency(ordered);
          final mirrorUrls = <String>[];
          final custom = activeMirror;
          if (custom != null &&
              !builtinMirrors.any((m) => m.urlTemplate == custom.urlTemplate)) {
            mirrorUrls.add(custom.apply(asset.url));
          }
          final limit = multiLine ? 8 : 1;
          for (final m in ordered.take(limit)) {
            final u = m.apply(asset.url);
            if (!mirrorUrls.contains(u)) mirrorUrls.add(u);
          }
          if (line == 'mirror') {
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
          } else if (!multiLine) {
            // 开了镜像但关了自动切换：只走首选镜像（用户定版）。
            urls.addAll(mirrorUrls.isEmpty ? [asset.url] : mirrorUrls);
          } else if (settings.accelEnabled &&
              Accelerator.instance.selected(AccelUse.download).id != 'direct') {
            // 加速开启且测速选出非直连线路：所选线路优先，
            // 官方直连与镜像随后真切换兜底（5 秒零数据换线
            // 沿用下载引擎）。校验口径不变。
            final route = Accelerator.instance.selected(AccelUse.download);
            urls.add(route.apply(asset.url));
            urls.add(asset.url);
            for (final u in mirrorUrls) {
              if (!urls.contains(u)) urls.add(u);
            }
          } else {
            // 官方优先，镜像按延迟真切换兜底。
            urls.add(asset.url);
            urls.addAll(mirrorUrls);
          }
        } else {
          urls.add(asset.url);
        }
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
          onProgress:
              (downloaded, total, speedBps, status, [segments = const []]) {
                if (settings.liveActivities && _liveActivityId.isNotEmpty) {
                  final nowMs = DateTime.now().millisecondsSinceEpoch;
                  if (nowMs - _liveActivityLastUpdateMs >= 1000) {
                    _liveActivityLastUpdateMs = nowMs;
                    final denom = total > 0 ? total : asset.size;
                    unawaited(
                      PlatformBridge.instance.updateLiveActivity(
                        id: _liveActivityId,
                        title: repoFullName ?? asset.name,
                        progress: denom > 0 ? downloaded / denom : -1,
                        statusText: status,
                      ),
                    );
                  }
                }
                download.value = DownloadState(
                  fileName: asset.name,
                  downloaded: downloaded,
                  total: total > 0 ? total : asset.size,
                  running: true,
                  speedBps: speedBps,
                  status: status,
                  segments: segments,
                );
              },
        );
      }
      // 不再重复校验：新下载已由引擎逐线路验过 digest
      // （合并同遍哈希），复用路径已在上方验过——旧逻辑
      // 这里再读全文件算一遍哈希，下载到 100% 后还要
      // 干等数秒才拉起安装（lhj 2026-12-25 尾部等半天）。
      // 忙碌守卫在安装完成前不释放：running 保持 true 到安装结束。
      download.value = DownloadState(
        fileName: asset.name,
        downloaded: asset.size,
        total: asset.size,
        running: true,
        donePath: dest.path,
        status: reused
            ? tr('已下载，准备安装…', 'Downloaded, ready to install…')
            : tr('下载完成，准备安装…', 'Download completed, ready to install...'),
      );
      _recordDownloaded(
        asset,
        repoFullName,
        tag,
        verifiedDigest: verifiedDigest,
      );
      // 非 IPA 资产永不触发安装链，只下载保存。
      final shouldInstall =
          asset.isIpa && (autoInstall ?? settings.autoInstall);
      // 安装方式：installer 跟随设置中的 iOS 安装方式。
      final method = installMethod == 'installer'
          ? settings.installMethod
          : installMethod;
      // 下载完成后校验/解析期间点取消：不再拉起安装。
      if (cancelToken.isCancelled) {
        download.value = DownloadState(
          fileName: asset.name,
          downloaded: asset.size,
          total: asset.size,
          donePath: dest.path,
          status: tr('已取消安装，安装包已保留', 'Install canceled, package kept'),
        );
        return dest.path;
      }
      var willInstall = shouldInstall && method != 'downloadOnly';
      var installPkg = '';
      if (willInstall) {
        // 包名 fail-closed：安装前必须从 IPA 本身解析出包名；
        // 解析失败/包名为空一律停止安装（旧逻辑解析失败时
        // pkg=null 不算不一致，照样拉起安装，未核实包可被
        // 静默通道装上；且 repoFullName 为空时整段核实被跳过）。
        // 调用方声明的 packageName 只作预期参考，绝不冒充
        // IPA 真实包名写入待确认关联。
        final ipaInfo = await PlatformBridge.instance.ipaPackageInfo(dest.path);
        final pkg = ipaInfo?.packageName ?? '';
        installPkg = pkg;
        final expected = expectedPackageName ?? packageName;
        if (pkg.isEmpty) {
          installNotice = tr(
            '无法解析下载包的包名，已停止安装，安装包已保留',
            'Could not parse the package name of the downloaded IPA; installation stopped, package kept',
          );
          willInstall = false;
        } else if (expected != null && pkg != expected) {
          installNotice = tr(
            '下载包包名 $pkg 与预期 $expected 不同，已停止安装且未自动关联',
            'The download package name $pkg is different from the expected $expected; installation stopped and not automatically associated.',
          );
          willInstall = false;
        } else if (expectedPackageName != null && pkg == expectedPackageName) {
          installNotice = tr(
            '包名核实一致，安装后会写入安装记录',
            'Bundle ID verified; an install record will be saved after installation.',
          );
        }
        if (willInstall && repoFullName != null && pkg.isNotEmpty) {
          if (!installedLoaded) {
            installedApps = await PlatformBridge.instance.installedApps();
            installedLoaded = true;
          }
          InstalledApp? before;
          for (final a in installedApps) {
            if (a.packageName == pkg) before = a;
          }
          pendingInstalls[pkg] = PendingInstall(
            packageName: pkg,
            fullName: repoFullName,
            tag: tag ?? '',
            assetName: asset.name,
            ipaVersionName: ipaInfo?.versionName ?? '',
            ipaVersionCode: ipaInfo?.versionCode ?? 0,
            beforeVersionName: before?.versionName ?? '',
            beforeVersionCode: before?.versionCode ?? 0,
            beforeLastUpdateTime: before?.lastUpdateTime ?? 0,
            time: DateTime.now().millisecondsSinceEpoch,
          );
          _savePendingInstalls();
          notifyListeners();
        }
      }
      if (willInstall) {
        download.value = DownloadState(
          fileName: asset.name,
          downloaded: asset.size,
          total: asset.size,
          running: true,
          donePath: dest.path,
          status: tr('校验通过，正在拉起安装器…', 'Verified, opening installer…'),
        );
        final (usedMethod, expiryMs) = await _installByMethod(
          dest.path,
          method,
        );
        await recordIosInstall(
          repoFullName: repoFullName ?? '',
          version: tag ?? '',
          methodId: usedMethod,
          bundleId: installPkg,
          assetName: asset.name,
          expiryMs: expiryMs,
        );
      }
      download.value = DownloadState(
        fileName: asset.name,
        downloaded: asset.size,
        total: asset.size,
        donePath: dest.path,
        status: reused
            ? tr(
                '已下载，可直接安装',
                'Already downloaded and can be installed directly',
              )
            : tr('下载完成', 'Download completed'),
      );
      return dest.path;
    } on DownloadCancelledException {
      download.value = DownloadState(
        fileName: asset.name,
        error: tr(
          '已取消下载，已保留进度可续传',
          'Download has been cancelled, progress has been retained and can be resumed',
        ),
      );
      throw ApiException(tr('已取消下载', 'Download canceled'));
    } on ApiException catch (e) {
      download.value = DownloadState(fileName: asset.name, error: e.message);
      rethrow;
    } catch (e) {
      // 非 ApiException 也复位 running，不永久假死拒绝后续下载。
      final message = humanizeDownloadError(e);
      download.value = DownloadState(fileName: asset.name, error: message);
      throw ApiException(message);
    } finally {
      if (_liveActivityId.isNotEmpty) {
        unawaited(PlatformBridge.instance.endLiveActivity(_liveActivityId));
        _liveActivityId = '';
      }
      _downloadBusy = false;
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
      if (download.value.running) {
        download.value = DownloadState(
          fileName: download.value.fileName,
          downloaded: download.value.downloaded,
          total: download.value.total,
          donePath: download.value.donePath,
          status: download.value.status,
        );
      }
    }
  }

  bool _pendingInstallBusy = false;

  /// 按指定 iOS 安装方式安装本地 IPA（五种：应用内/证书/巨魔越狱/
  /// 容器/分享）。失败明确报错并保留包，可改其他方式重试，不假成功。
  /// 返回实际使用的方式与签名到期毫秒（0=永久/未知）。
  Future<(String, int)> _installByMethod(String path, String method) async {
    if (method == 'auto') return _installAuto(path);
    final bridge = PlatformBridge.instance;
    switch (method) {
      case 'inApp':
        final (ok, error, expiry) = await bridge.inAppInstall(
          path,
          anisetteSource: settings.anisetteSource,
          loopbackBranch: settings.loopbackBranch,
        );
        if (!ok) {
          throw ApiException(
            tr(
              '$error；包已保留，可改其他安装方式重试',
              '$error; package kept, try another install method',
            ),
          );
        }
        return ('inApp', expiry);
      case 'certificate':
        final (ok, error, expiry) = await bridge.certificateInstall(
          path,
          ppqRandomPrefix: settings.ppqRandomPrefix,
        );
        if (!ok) {
          throw ApiException(
            tr(
              '$error；包已保留，可改其他安装方式重试',
              '$error; package kept, try another install method',
            ),
          );
        }
        return ('certificate', expiry);
      case 'trollStore':
        // 巨魔检测不了是否已装：分享文件给它，用户自选；
        // 没装时分享菜单里没有巨魔，如实说明。
        if (!await bridge.shareFile(path)) {
          throw ApiException(
            tr(
              '分享失败；若未安装巨魔（仅 iOS 14.0–17.0 特定版本），请改其他方式；包已保留',
              'Share failed; if TrollStore is not installed (iOS 14.0-17.0 only), use another method; package kept',
            ),
          );
        }
        return ('trollStore', 0);
      case 'container':
        if (!await bridge.shareFile(path)) {
          throw ApiException(
            tr(
              '未检测到容器应用，分享也失败；包已保留，可先安装 LiveContainer',
              'Container app not detected and share failed; package kept',
            ),
          );
        }
        return ('container', 0);
      default: // share 分享/下载
        if (!await bridge.shareFile(path)) {
          throw ApiException(tr('分享失败；包已保留', 'Share failed; package kept'));
        }
        return ('share', 0);
    }
  }

  /// 应用库未安装包列表旁置「安装」：用已下载的本地包按设置安装方式
  /// 重新拉起/静默安装，不重新下载。定位必须同时命中已下载记录
  /// （仓库/版本绑定）与包内包名/版本核实，文件被清理或同名包被
  /// 别的仓库覆盖时如实报错并保留记录，绝不装错包。
  Future<void> installPendingInstall(PendingInstall pending) async {
    if (_downloadBusy || _pendingInstallBusy) {
      throw ApiException(
        tr(
          '已有下载或安装在进行，请等它完成',
          'There is already a download or installation in progress, please wait for it to complete.',
        ),
      );
    }
    _pendingInstallBusy = true;
    try {
      if (!pending.assetName.toLowerCase().endsWith('.ipa')) {
        throw ApiException(
          tr(
            '这条记录没有可安装的 IPA，请进仓库详情重新下载',
            'There is no installable IPA for this record. Please go to the repository details to download again.',
          ),
        );
      }
      final safeName = safeDownloadFileName(pending.assetName);
      final record = downloadedPackages[safeName];
      final file = File('$downloadDir/$safeName');
      if (record == null || !file.existsSync() || file.lengthSync() <= 0) {
        throw ApiException(
          tr(
            '安装包文件已不存在（可能已被清理），请进仓库详情重新下载',
            'The IPA package file no longer exists (it may have been cleaned), please go to the repository for details and download it again.',
          ),
        );
      }
      final recordedSize = record['size'];
      if ('${record['repo'] ?? ''}' != pending.fullName ||
          (pending.tag.isNotEmpty && '${record['tag'] ?? ''}' != pending.tag) ||
          (recordedSize is num &&
              recordedSize.toInt() > 0 &&
              file.lengthSync() != recordedSize.toInt())) {
        throw ApiException(
          tr(
            '本地安装包与这条记录不一致，已停止安装，请进仓库详情重新下载',
            'The local IPA package is inconsistent with this record. The installation has been stopped. Please go to the repository for details and download again.',
          ),
        );
      }
      // 保存的 digest 必须真校验：文件被同大小替换（包名/版本
      // 都伪造一致）时靠哈希拦截，校验不过停止安装。
      final savedDigest = '${record['digest'] ?? ''}';
      if (savedDigest.isNotEmpty && !await _verifyDigest(file, savedDigest)) {
        throw ApiException(
          tr(
            '本地安装包哈希校验失败（与保存的 digest 不一致），已停止安装，请进仓库详情重新下载',
            'Local IPA hash verification failed (saved digest mismatch); installation stopped, please re-download from the repository page',
          ),
        );
      }
      final ipaInfo = await PlatformBridge.instance.ipaPackageInfo(file.path);
      if (ipaInfo == null || ipaInfo.packageName != pending.packageName) {
        throw ApiException(
          tr(
            '本地安装包包名核实不通过，已停止安装，请进仓库详情重新下载',
            'The local IPA package name verification failed and the installation has been stopped. Please go to the repository for details and download again.',
          ),
        );
      }
      if (pending.ipaVersionCode > 0 &&
          ipaInfo.versionCode != pending.ipaVersionCode) {
        throw ApiException(
          tr(
            '本地安装包版本与记录不一致，已停止安装，请进仓库详情重新下载',
            'The version of the local IPA package is inconsistent with the record. The installation has been stopped. Please go to the repository for details and download again.',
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
      pendingInstalls[pending.packageName] = PendingInstall(
        packageName: pending.packageName,
        fullName: pending.fullName,
        tag: pending.tag,
        assetName: pending.assetName,
        ipaVersionName: ipaInfo.versionName,
        ipaVersionCode: ipaInfo.versionCode,
        beforeVersionName: before?.versionName ?? '',
        beforeVersionCode: before?.versionCode ?? 0,
        beforeLastUpdateTime: before?.lastUpdateTime ?? 0,
        time: DateTime.now().millisecondsSinceEpoch,
      );
      _savePendingInstalls();
      notifyListeners();
      await _installByMethod(file.path, settings.installMethod);
    } finally {
      _pendingInstallBusy = false;
    }
  }

  /// 安装方式就绪状态说明（设置页与自动安装共用，真检测不假报）。
  Future<String> requestInstallPermissions() async {
    final status = await PlatformBridge.instance.installMethodStatus();
    final notes = <String>[
      tr(
        '应用内安装：${status.paired ? '已配对' : '未配对（需电脑配对一次）'}，${status.appleIdLoggedIn ? 'Apple ID 已登录' : 'Apple ID 未登录'}',
        'In-app: ${status.paired ? 'paired' : 'not paired (computer needed once)'}, ${status.appleIdLoggedIn ? 'Apple ID signed in' : 'Apple ID not signed in'}',
      ),
      tr(
        '证书安装：${status.hasCertificate ? '已导入证书' : '未导入证书'}',
        'Certificate: ${status.hasCertificate ? 'certificate imported' : 'no certificate'}',
      ),
      tr(
        '已检测到的侧载工具：${[if (status.sideStoreDetected) 'SideStore', if (status.altStoreDetected) 'AltStore', if (status.liveContainerDetected) 'LiveContainer', if (status.featherDetected) 'Feather'].join('、').isEmpty ? '无' : [if (status.sideStoreDetected) 'SideStore', if (status.altStoreDetected) 'AltStore', if (status.liveContainerDetected) 'LiveContainer', if (status.featherDetected) 'Feather'].join('、')}（巨魔无法检测）',
        'Detected sideload tools listed above (TrollStore cannot be detected)',
      ),
    ];
    return notes.join('；');
  }

  /// 自动安装：按优先级真检测可用性，逐个尝试，失败汇总后
  /// 降级到分享/下载，不无声失败、不假成功。
  Future<(String, int)> _installAuto(String path) async {
    final status = await PlatformBridge.instance.installMethodStatus();
    bool plausible(String m) => switch (m) {
      'inApp' => status.paired && status.appleIdLoggedIn,
      'certificate' => status.hasCertificate && status.iosVersion >= 16,
      'trollStore' => settings.hasTrollStore || settings.isJailbroken,
      'container' => status.liveContainerDetected,
      _ => true,
    };
    final errors = <String>[];
    for (final m in settings.installPriority) {
      if (!plausible(m)) continue;
      try {
        final result = await _installByMethod(path, m);
        if (errors.isNotEmpty) {
          installNotice = tr(
            '前面的方式未成功（${errors.join('；')}），已改用${installMethodLabels[m]}',
            'Earlier methods failed; switched to ${installMethodLabels[m]}',
          );
          notifyListeners();
        }
        return result;
      } on ApiException catch (e) {
        errors.add(e.message);
      }
    }
    // 全部不可用/失败：降级分享，保留包。
    installNotice = tr(
      '自动安装未就绪（${errors.isEmpty ? '没有可用的安装方式' : errors.join('；')}），已打开分享，可选侧载工具或存到文件',
      'Auto install not ready; share sheet opened',
    );
    notifyListeners();
    return _installByMethod(path, 'share');
  }

  /// 安装本地 IPA 文件（文件 App/分享打开 .ipa 深链入口）：
  /// 先流式解析包信息，再按设置安装方式走真安装链并落记录。
  Future<void> installLocalIpa(String path) async {
    if (_downloadBusy || _pendingInstallBusy) {
      throw ApiException(
        tr(
          '已有下载或安装在进行，请等它完成',
          'Another download or installation is in progress',
        ),
      );
    }
    final file = File(path);
    if (!await file.exists() || await file.length() <= 0) {
      throw ApiException(tr('安装包文件不存在', 'Package file not found'));
    }
    final info = await PlatformBridge.instance.ipaPackageInfo(path);
    if (info == null || info.packageName.isEmpty) {
      throw ApiException(
        tr(
          '无法解析该安装包（可能已损坏或不是 iOS 安装包）',
          'Cannot parse this package; it may be damaged or not an iOS package',
        ),
      );
    }
    _pendingInstallBusy = true;
    try {
      final (usedMethod, expiryMs) = await _installByMethod(
        path,
        settings.installMethod,
      );
      await recordIosInstall(
        repoFullName: '',
        version: info.versionName,
        methodId: usedMethod,
        bundleId: info.packageName,
        assetName: path.split('/').last,
        expiryMs: expiryMs,
      );
    } finally {
      _pendingInstallBusy = false;
    }
  }

  void saveIosRecordsPublic() => _saveIosRecords();
  void _saveIosRecords() => _writeJson(
    'ios_install_records.json',
    iosRecords.map((k, v) => MapEntry(k, v.toJson())),
  );

  /// 安装成功后落安装/续签记录并排到期提醒（开关关则不排）。
  Future<void> recordIosInstall({
    required String repoFullName,
    required String version,
    required String methodId,
    required String bundleId,
    required String assetName,
    required int expiryMs,
  }) async {
    if (bundleId.isEmpty) return;
    final now = DateTime.now();
    final method = ios.InstallMethod.fromId(methodId);
    final record = expiryMs > 0
        ? iosr.IosInstallRecord(
            repoFullName: repoFullName,
            version: version,
            method: method,
            bundleId: bundleId,
            installedAt: now,
            expiresAt: DateTime.fromMillisecondsSinceEpoch(expiryMs),
            assetName: assetName,
          )
        : iosr.IosInstallRecord.withDefaultExpiry(
            repoFullName: repoFullName,
            version: version,
            method: method,
            bundleId: bundleId,
            installedAt: now,
            assetName: assetName,
          );
    iosRecords[bundleId] = record;
    _saveIosRecords();
    unawaited(syncIosSystemSurfaces());
    _bumpInstalledRevision();
    notifyListeners();
    final reminder = record.reminderAt();
    if (settings.expiryReminder && reminder != null) {
      await PlatformBridge.instance.requestNotificationPermission();
      await PlatformBridge.instance.scheduleExpiryNotification(
        'expiry-$bundleId',
        tr('签名快到期', 'Signing expiring soon'),
        tr(
          '$repoFullName 的签名快到期，打开 GitApps 一键续签',
          '$repoFullName signing expires soon; open GitApps to renew',
        ),
        reminder.millisecondsSinceEpoch,
      );
    }
  }

  /// 一键续签记录中的应用（原生按方式分发，失败明确报错）。
  Future<void> refreshIosRecord(iosr.IosInstallRecord record) async {
    var liveId = '';
    if (settings.liveActivities) {
      final started = await PlatformBridge.instance.startLiveActivity(
        enabled: true,
        kind: 'renew',
        title: record.repoFullName,
        progress: -1,
        statusText: tr('续签中', 'Renewing'),
        bundleId: record.bundleId,
        expiryAtMs: record.expiresAt?.millisecondsSinceEpoch,
      );
      liveId = started.ok ? started.id : '';
    }
    try {
      await _refreshIosRecordInner(record);
    } finally {
      if (liveId.isNotEmpty) {
        await PlatformBridge.instance.endLiveActivity(liveId);
      }
    }
  }

  Future<void> _refreshIosRecordInner(iosr.IosInstallRecord record) async {
    final (ok, error, expiryMs) = await PlatformBridge.instance.refreshInstall(
      record.bundleId,
      record.method.id,
      anisetteSource: settings.anisetteSource,
      loopbackBranch: settings.loopbackBranch,
    );
    if (!ok) throw ApiException(error);
    await recordIosInstall(
      repoFullName: record.repoFullName,
      version: record.version,
      methodId: record.method.id,
      bundleId: record.bundleId,
      assetName: record.assetName,
      expiryMs: expiryMs,
    );
  }

  /// GitApps 自身更新：查 lhjyxy/GitApps 最新 Release（匿名只读），
  /// 有新版走现有下载安装链路；仓库未创建/无 Release 如实提示暂无更新源。
  static const selfVersion = '1.5.1.4'; // iOS 开发者预览版5（非正式版）

  /// 当前构建通道：true=开发者预览版（自更新走正式版通道，
  /// 正式版 1.5.0 起为继任者）；升正式版构建时改 false。
  static const selfIsPreview = true;

  /// 与 android/app/build.gradle.kts 的 versionCode、pubspec 的
  /// build number 保持一致；升版时三处同改，启动配置页靠它与
  /// selfVersion 判定更新后是否重弹。
  static const selfVersionCode = 81;
  static const selfRepo = 'lhjyxy/GitApps';

  void _saveSelfUpdate() => _writeJson('self_update.json', {
    'tag': selfUpdateTag ?? '',
    'checkedAt': selfUpdateCheckedAt,
  });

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
      return (
        null,
        tr(
          '暂无更新源（lhjyxy/GitApps 暂无 Release）',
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
      // 只有旧预览版：本通道暂无更新，清红点如实报已最新。
      selfUpdateTag = null;
      _saveSelfUpdate();
      notifyListeners();
      return (releases.first, null);
    }
    Release? newerRelease;
    for (final r in candidates) {
      if (isNewerSelfUpdate(
        tag: r.tag,
        prerelease: r.prerelease,
        installedVersion: _installedSelfVersion,
      )) {
        newerRelease = r;
        break;
      }
    }
    final latest = newerRelease ?? candidates.first;
    // 同步应用库更新缓存：自身已关联进应用库，有新版时库内
    // 同样显示可更新并可一键更新（走中央守卫的系统安装器），
    // 不再只有关于页红点、库里看不到更新。
    if (newerRelease != null) {
      final pick = pickAsset(
        newerRelease.assets,
        settings.targetArch,
        order: settings.pickOrder,
      );
      updateCache[selfPackage] = UpdateInfo(
        packageName: selfPackage,
        fullName: selfRepo,
        latestTag: newerRelease.tag,
        verdict: VersionVerdict.newer,
        assetName: pick.asset?.name ?? '',
        assetUrl: pick.asset?.url ?? '',
        assetSize: pick.asset?.size ?? 0,
        pickReason: pick.reason,
        checkedAt: selfUpdateCheckedAt,
      );
    } else {
      updateCache[selfPackage] = UpdateInfo(
        packageName: selfPackage,
        fullName: selfRepo,
        latestTag: latest.tag,
        verdict: VersionVerdict.upToDate,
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
    // 下载入口再守卫一次：预发布/旧预览 tag 或不比当前新的
    // 正式版绝不下载安装（防旧红点/旧横幅残留误触发降级）。
    if (!isNewerSelfUpdate(
      tag: latest.tag,
      prerelease: latest.prerelease,
      installedVersion: _installedSelfVersion,
    )) {
      throw ApiException(
        tr(
          '${latest.tag} 不是当前通道的新版，已停止更新',
          '${latest.tag} is not a newer release for the current channel; update stopped',
        ),
      );
    }
    final pick = pickAsset(
      latest.assets,
      settings.targetArch,
      order: settings.pickOrder,
    );
    if (pick.asset == null) {
      throw ApiException(
        tr(
          '发现新版 ${latest.tag}，但没有适合 ${settings.targetArch.id} 的安装包，可到仓库页手动选择',
          'A new version ${latest.tag} was found, but there is no IPA package suitable for ${settings.targetArch.id}. You can go to the repository page to select it manually.',
        ),
      );
    }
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
      installMethod: 'auto',
      // 自更新限 4 连接：16 线程+全局玻璃进度重绘易假死。
      connectionsOverride: 4,
    );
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
  String exportBackup() => const JsonEncoder.withIndent('  ').convert({
    'format': 'gitapps-backup',
    'version': 1,
    'exportedAt': DateTime.now().toIso8601String(),
    'settings': settings.toJson(),
    'favorites': favorites.map((k, v) => MapEntry(k, v.toJson())),
    'matches': matches.map((k, v) => MapEntry(k, v.toJson())),
    'installRecords': installRecords.map((k, v) => MapEntry(k, v.toJson())),
  });

  /// 备份恢复：先全量结构校验解析，成功才替换现有数据；失败抛错不破坏。
  /// 大小上限 10MB（原生选择器侧另有限制，引擎侧再兜底）。
  void importBackup(String text) {
    if (text.length > 10 * 1024 * 1024) {
      throw FormatException(
        tr('备份文件过大（超过 10MB）', 'Backup file too large (more than 10MB)'),
      );
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw FormatException(
        tr('备份文件不是有效的 JSON', 'Backup file is not valid JSON'),
      );
    }
    if (decoded is! Map)
      throw FormatException(tr('备份文件格式不对', 'Backup file format is wrong'));
    final o = decoded.cast<String, dynamic>();
    if (o['format'] != 'gitapps-backup') {
      throw FormatException(tr('不是 GitApps 备份文件', 'Not a GitApps backup file'));
    }
    if (o['version'] != 1) {
      throw FormatException(
        tr(
          '备份版本 ${o['version']} 不支持',
          'Backup version ${o['version']} Not supported',
        ),
      );
    }
    Map<String, dynamic> section(String key) {
      final v = o[key];
      if (v is! Map)
        throw FormatException(
          tr('备份缺少 $key 部分', 'Backup is missing $key parts'),
        );
      if (v.length > 5000)
        throw FormatException(
          tr('备份 $key 条目过多', 'Backup $key Too many entries'),
        );
      return v.cast<String, dynamic>();
    }

    final settingsSection = section('settings');
    final newSettings = AppSettings.fromJson(settingsSection);
    // 导入配置不带入全部加速：换设备/换来源须在本机重新风险
    // 确认，导入后先回安全档（加速开关与线路选择保留）。
    if (newSettings.accelMode == accelModeFull) {
      newSettings.accelMode = accelModeSafe;
      newSettings.accelFullAck = false;
    }
    // 导入的加速选择即用户选择，不再被默认开+全局迁移顶回。
    newSettings.accelDefaultApplied = true;
    // 导入的线路启停即用户选择：扩池迁移不再重开导入时
    // 关着的线路（找茬 P1-5，含下载/搜索镜像池）；备份无
    // 手动关闭记录时保守把「默认开却关着」记为手动关闭。
    newSettings.accelPoolV2Applied = true;
    newSettings.accelPoolV3Applied = true;
    seedUserClosedFromDisabled(newSettings);
    // 导入的镜像/线程选择即用户选择，不被默认迁移顶回。
    newSettings.mirrorDefaultApplied = true;
    newSettings.threadsDefaultApplied = true;
    final newFavorites = <String, Repo>{};
    for (final e in section('favorites').entries) {
      final map = safeMap(e.value);
      if (map == null)
        throw FormatException(
          tr(
            '备份收藏条目格式不对',
            'The format of the backup favorites entries is incorrect',
          ),
        );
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
      if (map == null)
        throw FormatException(
          tr(
            '备份识别条目格式不对',
            'The format of the backup identification entry is incorrect.',
          ),
        );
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
      if (map == null)
        throw FormatException(
          tr(
            '备份安装记录格式不对',
            'The backup installation record format is incorrect',
          ),
        );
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
    settings = newSettings;
    _applyTranslateConfig();
    _applyMirrorConfig();
    _applyAccelConfig();
    favorites
      ..clear()
      ..addAll(newFavorites);
    matches
      ..clear()
      ..addAll(newMatches);
    installRecords
      ..clear()
      ..addAll(newRecords);
    updateCache.clear();
    ensureSelfAssociation();
    _writeJson('settings.json', settings.toJson());
    _saveFavorites();
    _saveMatches();
    _saveInstallRecords();
    _saveUpdateCache();
    notifyListeners();
  }

  Future<int> cacheSizeBytes() async {
    var total = 0;
    try {
      final dir = Directory(downloadDir);
      if (await dir.exists()) {
        await for (final entity in dir.list(recursive: true)) {
          if (entity is File) {
            try {
              total += await entity.length();
            } catch (_) {
              // 单文件被删/无权限跳过，不整单失败。
            }
          }
        }
      }
    } catch (_) {
      // 目录不可读返回已统计部分，不抛给设置页。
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
        if (!lower.endsWith('.ipa') &&
            !lower.contains('.ipa.part') &&
            !lower.endsWith('.ipa.meta.json') &&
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
