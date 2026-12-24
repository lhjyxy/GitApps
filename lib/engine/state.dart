// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 全局状态：设置/收藏/识别缓存/安装记录/更新缓存/下载任务。
/// 持久化为 supportDir 下 JSON，原子写（先写 .tmp 再 rename）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'downloader.dart';
import 'github_auth.dart';
import 'install_collect.dart';
import 'models.dart';
import 'platform.dart';
import 'recognition_logic.dart';
import 'settings.dart';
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
  final String pickReason;
  final int checkedAt;

  bool get hasUpdate => verdict == VersionVerdict.newer;
  bool get canOneTapUpdate => hasUpdate && assetUrl.isNotEmpty;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'latestTag': latestTag,
    'verdict': verdict.name,
    'assetName': assetName,
    'assetUrl': assetUrl,
    'assetSize': assetSize,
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

  /// GitHub 登录态：Token 只在内存 + Keystore 安全存储，绝不转发后端、
  /// 不进备份。未登录收藏=本地；登录后收藏=GitHub 星标（本地镜像合并）。
  GithubUser? githubUser;
  String? _githubToken;
  bool get isLoggedIn =>
      githubUser != null &&
      githubUser!.login.isNotEmpty &&
      _githubToken != null &&
      _githubToken!.isNotEmpty;
  String? authError;

  /// 登录代次：退出/新登录递增，迟到的恢复结果不覆盖当前状态。
  int _authGeneration = 0;
  bool _restoringLogin = false;

  /// 已同步星标的 fullName 小写集（持久化）：sync 时据此移除已取消星标，
  /// 本地独有收藏不在此集内、不会被误删。
  final Set<String> _starredKeys = {};

  /// 持久化最近一次失败说明（写盘失败不静默吞）。
  String? persistError;
  final Map<String, MatchRecord> matches = {};
  final Map<String, InstallRecord> installRecords = {};

  /// 待确认安装：拉起安装器前落盘，回前台确认真实装上才收录。
  final Map<String, PendingInstall> pendingInstalls = {};
  final Map<String, UpdateInfo> updateCache = {};

  List<InstalledApp> installedApps = const [];
  bool installedLoaded = false;
  bool recognizing = false;
  String? recognizeError;
  bool checkingUpdates = false;

  /// 最近一次安装包名核实提示（待确认入口包名不一致时明确提示不关联）。
  String? installNotice;
  String? updateError;

  final ValueNotifier<DownloadState> download = ValueNotifier(
    const DownloadState(),
  );

  File _file(String name) => File('$supportDir/$name');

  Future<void> load() async {
    settings = AppSettings.fromJson(await _readJson('settings.json'));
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
    for (final e in (await _readJson('matches.json')).entries) {
      if (e.value is Map) {
        matches[e.key] = MatchRecord.fromJson(
          (e.value as Map).cast<String, dynamic>(),
        );
      }
    }
    for (final e in (await _readJson('install_records.json')).entries) {
      if (e.value is Map) {
        installRecords[e.key] = InstallRecord.fromJson(
          (e.value as Map).cast<String, dynamic>(),
        );
      }
    }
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
    notifyListeners();
    // 恢复登录态（不阻塞启动）：Token 从 Keystore 读，回读用户与星标合并。
    restoreGithubLogin();
  }

  Future<void> restoreGithubLogin() async {
    if (_restoringLogin) return;
    _restoringLogin = true;
    final generation = _authGeneration;
    try {
      final token = await PlatformBridge.instance.secureRead('github_token');
      if (generation != _authGeneration) return;
      if (token == null || token.isEmpty) return;
      try {
        final user = await GithubAuth.instance.fetchUser(token);
        if (generation != _authGeneration) return;
        _githubToken = token;
        githubUser = user;
        authError = null;
        notifyListeners();
        await syncStarred();
      } on GithubAuthException catch (e) {
        if (generation != _authGeneration) return;
        if (e.statusCode == 401) {
          // Token 真失效：清安全存储与登录态。
          _githubToken = null;
          githubUser = null;
          await PlatformBridge.instance.secureDelete('github_token');
        } else {
          // 断网/限流：保留 Token 与登录态待重试，绝不误清。
          _githubToken = token;
          authError = '登录状态恢复失败（${e.message}），已保留登录，联网后自动重试';
        }
        notifyListeners();
      } catch (_) {
        if (generation != _authGeneration) return;
        _githubToken = token;
        authError = '登录状态恢复失败，已保留登录，联网后自动重试';
        notifyListeners();
      }
    } finally {
      _restoringLogin = false;
    }
  }

  /// 登录成功后落 Token（安全存储）+ 回读用户 + 星标与本地收藏合并。
  /// 空 token 不算登录；安全存储写失败明确报错、不假装已登录。
  Future<void> completeGithubLogin(String token) async {
    if (token.isEmpty) {
      throw GithubAuthException('登录失败：未拿到有效 Token');
    }
    final generation = ++_authGeneration;
    final user = await GithubAuth.instance.fetchUser(token);
    final stored = await PlatformBridge.instance.secureStore(
      'github_token',
      token,
    );
    if (!stored) {
      throw GithubAuthException('安全存储写入失败，未能保存登录状态，请重试');
    }
    if (generation != _authGeneration) return;
    _githubToken = token;
    githubUser = user;
    authError = null;
    notifyListeners();
    await syncStarred();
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
    try {
      final starred = await GithubAuth.instance.fetchStarred(token);
      if (generation != _authGeneration || _githubToken != token) return;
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
            hasAndroidInstaller: local.hasAndroidInstaller,
            installerUnknown:
                local.installerUnknown && !local.hasAndroidInstaller,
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
      _saveStarredKeys();
      _saveFavorites();
      notifyListeners();
    } catch (e) {
      if (generation != _authGeneration) return;
      authError = '$e';
      notifyListeners();
    }
  }

  /// 退出登录：立即清内存登录态并递增代次（迟到恢复不覆盖退出），
  /// 删安全存储 Token 并检查返回值；本地收藏保留不删。
  /// 返回安全存储是否删除成功。
  Future<bool> logoutGithub() async {
    _authGeneration++;
    GithubAuth.instance.cancelPolling();
    _githubToken = null;
    githubUser = null;
    _starredKeys.clear();
    _saveStarredKeys();
    notifyListeners();
    final deleted = await PlatformBridge.instance.secureDelete('github_token');
    if (!deleted) {
      authError = '已退出登录，但安全存储中的 Token 删除失败，请重试退出';
      notifyListeners();
    }
    return deleted;
  }

  void _saveFavorites() => _writeJson(
    'favorites.json',
    favorites.map((k, v) => MapEntry(k, v.toJson())),
  );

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
      persistError = '$name 数据损坏，已备份为 $name.bak 并以空数据启动';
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
        persistError = '$name 保存失败：$e';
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

  void updateSettings(void Function(AppSettings s) change) {
    change(settings);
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
    final existingKey = _favoriteKey(repo.fullName);
    final wasFavorite = existingKey != null;
    final previousRepo = wasFavorite ? favorites[existingKey] : null;
    if (wasFavorite) {
      favorites.remove(existingKey);
      _starredKeys.remove(repo.fullName.toLowerCase());
    } else {
      favorites[repo.fullName] = repo;
    }
    notifyListeners();
    _saveFavorites();
    final token = _githubToken;
    if (token == null || token.isEmpty) return;
    try {
      if (wasFavorite) {
        await GithubAuth.instance.unstar(token, repo.fullName);
      } else {
        await GithubAuth.instance.star(token, repo.fullName);
        _starredKeys.add(repo.fullName.toLowerCase());
      }
      _saveStarredKeys();
    } catch (e) {
      // 回滚本地镜像与真实星标一致。
      if (wasFavorite) {
        favorites[repo.fullName] = previousRepo ?? repo;
        _starredKeys.add(repo.fullName.toLowerCase());
      } else {
        final key = _favoriteKey(repo.fullName);
        if (key != null) favorites.remove(key);
      }
      authError = '星标同步失败：$e';
      _saveFavorites();
      _saveStarredKeys();
      notifyListeners();
    }
  }

  void _saveMatches() => _writeJson(
    'matches.json',
    matches.map((k, v) => MapEntry(k, v.toJson())),
  );

  void _saveInstallRecords() => _writeJson(
    'install_records.json',
    installRecords.map((k, v) => MapEntry(k, v.toJson())),
  );

  void _savePendingInstalls() => _writeJson(
    'pending_installs.json',
    pendingInstalls.map((k, v) => MapEntry(k, v.toJson())),
  );

  void _saveUpdateCache() => _writeJson(
    'update_cache.json',
    updateCache.map((k, v) => MapEntry(k, v.toJson())),
  );

  /// 应用关联到的仓库：GitApps 安装记录优先，其次自动识别/用户确认。
  String? linkedFullName(InstalledApp app) =>
      installRecords[app.packageName]?.fullName ??
      matches[app.packageName]?.linkedFullName;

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
          pickReason: old.pickReason,
          checkedAt: old.checkedAt,
        );
        changed = true;
      }
    }
    if (changed) _saveUpdateCache();
    notifyListeners();
    if (settings.autoRecognize) await recognizeInstalled(force: false);
    if (settings.autoCheckUpdates) await checkAllUpdates(force: false);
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
      if (installConfirmed(pending, installed)) {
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
    return collected;
  }

  Future<void> refreshInstalled() async {
    installedApps = await PlatformBridge.instance.installedApps();
    installedLoaded = true;
    _confirmPendingInstalls();
    notifyListeners();
    if (settings.autoRecognize) {
      await recognizeInstalled(force: false);
    }
  }

  /// 自动识别：分批 ≤25 发 external-match。
  /// force=false 只认没有记录的；force=true 手动重新识别
  /// （用户确认过的不动，解除过关联的重新试）。隐私开关关时不发送。
  Future<void> recognizeInstalled({required bool force}) async {
    if (!settings.autoRecognize || recognizing) return;
    final targets =
        installedApps.where((app) {
            if (installRecords.containsKey(app.packageName)) return false;
            final record = matches[app.packageName];
            if (record?.status == 'skipped') return false; // 不确认：不再反复识别/弹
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
      for (var i = 0; i < targets.length; i += 25) {
        final batch = targets.skip(i).take(25).toList();
        Map<String, List<MatchCandidate>> result;
        try {
          result = await Api.instance.externalMatch(batch);
        } on ApiException {
          // 失败自动重试一次（退避 2s），仍失败才报错；已完成批次已落盘。
          await Future<void>.delayed(const Duration(seconds: 2));
          result = await Api.instance.externalMatch(batch);
        }
        for (final app in batch) {
          final candidates = rankCandidates(
            app,
            result[app.packageName] ?? const [],
          );
          final top = candidates.isEmpty ? null : candidates.first;
          final verdict = verdictFor(app, candidates);
          matches[app.packageName] = MatchRecord(
            packageName: app.packageName,
            status: verdict,
            fullName: verdict == 'none' ? '' : (top?.fullName ?? ''),
            confidence: top == null ? 0 : adjustedConfidence(app, top),
            candidates: candidates,
            time: now,
          );
        }
        _saveMatches();
        notifyListeners();
      }
    } on ApiException catch (e) {
      recognizeError = '识别失败（已自动重试）：${e.message}，可下拉刷新或点重新识别';
    } finally {
      recognizing = false;
      notifyListeners();
    }
  }

  /// 不确认：跳过自动确认，状态持久化，之后可手动关联。
  void skipMatch(String packageName) {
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
    notifyListeners();
  }

  String? linkedFullNameForPackage(String packageName) =>
      installRecords[packageName]?.fullName ??
      matches[packageName]?.linkedFullName;

  /// 仓库当前关联的已装应用（无则 null）。
  InstalledApp? linkedAppForRepo(String fullName) {
    for (final app in installedApps) {
      if (linkedFullName(app) == fullName) return app;
    }
    return null;
  }

  void clearRecognition() {
    matches.clear();
    updateCache.clear();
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
      for (final app in linked) {
        try {
          await checkUpdate(app);
        } catch (_) {
          failures++;
        }
      }
    } finally {
      checkingUpdates = false;
      _lastUpdateCheckAt = DateTime.now();
    }
    if (failures > 0) updateError = '$failures 个应用检查失败，稍后重试';
    _saveUpdateCache();
    notifyListeners();
  }

  Future<UpdateInfo> checkUpdate(InstalledApp app) async {
    final fullName = linkedFullName(app);
    if (fullName == null) {
      throw ApiException('尚未关联仓库');
    }
    final parts = fullName.split('/');
    if (parts.length != 2 || parts.any((part) => part.trim().isEmpty)) {
      throw ApiException('关联仓库格式不对：$fullName');
    }
    final releases = await Api.instance.releases(parts[0], parts[1]);
    if (releases.isEmpty) {
      throw ApiException('该仓库没有 Release');
    }
    final stable = releases.where((r) => !r.prerelease).toList();
    if (stable.isEmpty) {
      // 只有预发布版：不误推更新，如实标待确认且不可一键更新。
      final info = UpdateInfo(
        packageName: app.packageName,
        fullName: fullName,
        latestTag: releases.first.tag,
        verdict: VersionVerdict.unknown,
        pickReason: '只有预发布版 ${releases.first.tag}，未自动推送',
        checkedAt: DateTime.now().millisecondsSinceEpoch,
      );
      updateCache[app.packageName] = info;
      _saveUpdateCache();
      notifyListeners();
      return info;
    }
    final latest = stable.first;
    final compare = compareVersions(
      latestTag: latest.tag,
      installedVersion: app.versionName,
    );
    final pick = pickAsset(
      latest.assets,
      settings.targetArch,
      order: settings.pickOrder,
    );
    final info = UpdateInfo(
      packageName: app.packageName,
      fullName: fullName,
      latestTag: latest.tag,
      verdict: compare.verdict,
      assetName: pick.asset?.name ?? '',
      assetUrl: pick.asset?.url ?? '',
      assetSize: pick.asset?.size ?? 0,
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
          name: settings.mirrorName.isEmpty ? '镜像' : settings.mirrorName,
          urlTemplate: settings.mirrorTemplate,
        )
      : null;

  /// 已下载包记录：safeName → {repo,tag,size,digest,assetName,time}。
  /// 复用必须绑定 repo/tag/大小（有 digest 再验哈希），同名同大小
  /// 的别仓包绝不复用装错；无记录的旧文件不信任、不复用。
  final Map<String, Map<String, Object?>> downloadedPackages = {};

  bool _downloadBusy = false;
  DownloadCancelToken? _activeCancelToken;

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
      status: '正在取消…',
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
  /// （传了才比对；downloadAsset 内部必传）、APK 头为 PK。
  /// digest 哈希在 downloadAsset 复用前异步强校验。
  bool isDownloaded(ReleaseAsset asset, {String? repo, String? tag}) {
    final safeName = downloadedFileName(asset);
    final record = downloadedPackages[safeName];
    if (record == null) return false;
    if (repo != null && '${record['repo'] ?? ''}' != repo) return false;
    if (tag != null && '${record['tag'] ?? ''}' != tag) return false;
    final recordedSize = record['size'];
    if (asset.size > 0 &&
        recordedSize is num &&
        recordedSize.toInt() != asset.size) {
      return false;
    }
    if (asset.digest.isNotEmpty &&
        '${record['digest'] ?? ''}'.isNotEmpty &&
        '${record['digest']}' != asset.digest) {
      return false;
    }
    final f = File('$downloadDir/$safeName');
    if (!f.existsSync()) return false;
    final len = f.lengthSync();
    if (asset.size > 0 ? len != asset.size : len <= 0) return false;
    if (asset.isApk && !hasZipHeaderSync(f)) return false;
    return true;
  }

  void _recordDownloaded(ReleaseAsset asset, String? repo, String? tag) {
    downloadedPackages[downloadedFileName(asset)] = {
      'repo': repo ?? '',
      'tag': tag ?? '',
      'size': asset.size,
      'digest': asset.digest,
      'assetName': asset.name,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    _writeJson('downloaded_packages.json', downloadedPackages);
  }

  Future<bool> _verifyDigest(File file, ReleaseAsset asset) async {
    final digest = asset.digest.trim().toLowerCase();
    if (digest.isEmpty) return true;
    if (!digest.startsWith('sha256:')) return true; // 未知算法不假校验
    final expected = digest.substring('sha256:'.length);
    if (expected.length != 64) return true;
    return await sha256HexOfFile(file) == expected;
  }

  /// 清理已下载包（设置入口）：删下载目录 APK 及其分片/元数据与记录，
  /// 返回删除的 APK 数。下载进行中拒绝（返回 -1），防删正在写的文件。
  int clearDownloadedPackages() {
    if (_downloadBusy) return -1;
    var count = 0;
    final dir = Directory(downloadDir);
    if (dir.existsSync()) {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (lower.endsWith('.apk')) {
          e.deleteSync();
          count++;
        } else if (lower.contains('.apk.part') ||
            lower.endsWith('.apk.meta.json')) {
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
  }) async {
    if (_downloadBusy) {
      throw ApiException('已有下载在进行，请等它完成');
    }
    _downloadBusy = true;
    final cancelToken = DownloadCancelToken();
    _activeCancelToken = cancelToken;
    final dest = _downloadedFile(asset);
    download.value = DownloadState(
      fileName: asset.name,
      total: asset.size,
      running: true,
      status: '连接中…',
    );
    try {
      // 已下载复用：绑定 repo/tag/大小一致才复用（防同名同大小装错包），
      // 有 digest 再验 SHA-256，哈希对不上删文件重下。
      var reused = isDownloaded(
        asset,
        repo: repoFullName ?? '',
        tag: tag ?? '',
      );
      if (reused && !await _verifyDigest(dest, asset)) {
        reused = false;
        try {
          await dest.delete();
        } catch (_) {}
        downloadedPackages.remove(downloadedFileName(asset));
        _writeJson('downloaded_packages.json', downloadedPackages);
      }
      if (!reused) {
        // 线路顺序：当前镜像 → 其他可用镜像（最多2）→ 直连；失败自动回退。
        final urls = <String>[];
        final active = line == 'direct' ? null : activeMirror;
        if (line == 'mirror' && active == null) {
          throw ApiException('还没选择镜像，先在设置里选镜像或改直连');
        }
        if (active != null) {
          urls.add(active.apply(asset.url));
          if (settings.mirrorAutoSwitch) {
            try {
              final mirrors = await Api.instance.mirrors();
              for (final m
                  in mirrors
                      .where((m) => m.status != 'down' && m.id != active.id)
                      .take(2)) {
                urls.add(m.apply(asset.url));
              }
            } catch (_) {}
            urls.add(asset.url); // 自动切换最终回退直连
          }
        } else {
          urls.add(asset.url);
          // 镜像自动切换默认开：直连失败也自动换镜像（自定义选直连时不换）。
          if (settings.mirrorAutoSwitch && line == 'auto') {
            try {
              final mirrors = await Api.instance.mirrors();
              for (final m
                  in mirrors.where((m) => m.status != 'down').take(2)) {
                urls.add(m.apply(asset.url));
              }
            } catch (_) {}
          }
        }
        await Api.instance.download(
          urls,
          dest,
          expectedSize: asset.size,
          connections: settings.downloadThreads,
          cancelToken: cancelToken,
          onProgress:
              (downloaded, total, speedBps, status, [segments = const []]) {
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
      if (!reused && !await _verifyDigest(dest, asset)) {
        try {
          await dest.delete();
        } catch (_) {}
        throw ApiException('下载包哈希校验失败（与 GitHub digest 不一致），已删除，请重试');
      }
      // 忙碌守卫在安装完成前不释放：running 保持 true 到安装结束。
      download.value = DownloadState(
        fileName: asset.name,
        downloaded: asset.size,
        total: asset.size,
        running: true,
        donePath: dest.path,
        status: reused ? '已下载，准备安装…' : '下载完成，准备安装…',
      );
      _recordDownloaded(asset, repoFullName, tag);
      // 非 APK 资产永不触发安装链，只下载保存。
      final shouldInstall =
          asset.isApk && (autoInstall ?? settings.autoInstall);
      // 安装方式：installer 跟随设置（系统默认/Root/Shizuku/第三方）。
      final method = installMethod == 'installer'
          ? settings.installMethod
          : installMethod;
      final willInstall = shouldInstall && method != 'downloadOnly';
      if (willInstall && repoFullName != null) {
        // 安装收录：先解析包名并快照安装前版本，记待确认；
        // 回前台重读已装确认真实装上才收录进应用库，取消不假收录。
        final apkInfo = await PlatformBridge.instance.apkPackageInfo(dest.path);
        final pkg = apkInfo?.packageName ?? packageName;
        // 包名核实：待确认入口打开仓库下载，包名相同才自动确认关联
        // （确认收录时移出待确认）；不同明确提示，不关联待确认应用。
        if (expectedPackageName != null &&
            pkg != null &&
            pkg != expectedPackageName) {
          installNotice = '下载包包名 $pkg 与待确认应用 $expectedPackageName 不同，未自动关联';
        } else if (expectedPackageName != null && pkg == expectedPackageName) {
          installNotice = '包名核实一致，装好后自动关联并收录到应用库';
        }
        if (pkg != null && pkg.isNotEmpty) {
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
            apkVersionName: apkInfo?.versionName ?? '',
            apkVersionCode: apkInfo?.versionCode ?? 0,
            beforeVersionName: before?.versionName ?? '',
            beforeVersionCode: before?.versionCode ?? 0,
            time: DateTime.now().millisecondsSinceEpoch,
          );
          _savePendingInstalls();
          notifyListeners();
        }
      }
      if (willInstall && method == 'auto') {
        await _installAuto(dest.path);
      } else if (willInstall) {
        switch (method) {
          case 'root':
            final (ok, error) = await PlatformBridge.instance.rootInstall(
              dest.path,
            );
            if (!ok) throw ApiException('$error；包已保留，可改系统安装器重试');
            await _collectAfterSilentInstall();
          case 'shizuku':
            final (ok, error) = await PlatformBridge.instance.shizukuInstall(
              dest.path,
            );
            if (!ok) throw ApiException('$error；包已保留，可改系统安装器重试');
            await _collectAfterSilentInstall();
          case 'dhizuku':
            final (ok, error) = await PlatformBridge.instance.dhizukuInstall(
              dest.path,
            );
            if (!ok) throw ApiException('$error；包已保留，可改系统安装器重试');
            await _collectAfterSilentInstall();
          case 'thirdParty':
            final pkg = settings.thirdPartyInstallerPackage;
            if (pkg.isEmpty) {
              throw ApiException('还没选择第三方安装器，先在设置里选；包已保留');
            }
            final ok = await PlatformBridge.instance.installWithPackage(
              dest.path,
              pkg,
            );
            if (!ok) {
              throw ApiException(
                '第三方安装器 ${settings.thirdPartyInstallerLabel} 打开失败，包已保留',
              );
            }
          case 'openWith':
            if (!await PlatformBridge.instance.openApkWith(dest.path)) {
              throw ApiException('打开方式启动失败；包已保留');
            }
          default: // system 系统安装器
            if (!await PlatformBridge.instance.installApk(dest.path)) {
              throw ApiException('请先允许未知来源安装，授权后点已下载包重试；包已保留');
            }
        }
      }
      download.value = DownloadState(
        fileName: asset.name,
        downloaded: asset.size,
        total: asset.size,
        donePath: dest.path,
        status: reused ? '已下载，可直接安装' : '下载完成',
      );
      return dest.path;
    } on DownloadCancelledException {
      download.value = DownloadState(
        fileName: asset.name,
        error: '已取消下载，已保留进度可续传',
      );
      throw ApiException('已取消下载');
    } on ApiException catch (e) {
      download.value = DownloadState(fileName: asset.name, error: e.message);
      rethrow;
    } catch (e) {
      // 非 ApiException 也复位 running，不永久假死拒绝后续下载。
      final message = humanizeDownloadError(e);
      download.value = DownloadState(fileName: asset.name, error: message);
      throw ApiException(message);
    } finally {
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

  /// 自动申请安装权限：按优先级依次申请 Root/Shizuku/Dhizuku，
  /// 已授权跳过、未安装/未运行跳过并说明。设置页与自动安装共用。
  Future<String> requestInstallPermissions() async {
    final status = await PlatformBridge.instance.installMethodStatus();
    final notes = <String>[];
    for (final m in settings.installPriority) {
      final plausible = switch (m) {
        'root' => status.root,
        'shizuku' => status.shizukuInstalled && status.shizukuRunning,
        'dhizuku' => status.dhizukuInstalled && status.dhizukuActive,
        _ => false,
      };
      if (!plausible) continue;
      final (ok, msg) = await PlatformBridge.instance.requestInstallPermission(
        m,
      );
      notes.add('${installMethodLabels[m] ?? m}：${ok ? '已授权' : msg}');
      if (ok) break;
    }
    return notes.isEmpty
        ? '未检测到可申请的 Root/Shizuku/Dhizuku，将使用系统安装器'
        : notes.join('；');
  }

  /// 自动安装（3.2.4 修复）：按优先级真检测 + 自动申请权限并等待决定，
  /// 授权后立即用该通道静默安装；失败原因汇总提示，不再无声落系统。
  Future<void> _installAuto(String path) async {
    final status = await PlatformBridge.instance.installMethodStatus();
    bool plausible(String m) => switch (m) {
      'root' => status.root,
      'shizuku' => status.shizukuInstalled && status.shizukuRunning,
      'dhizuku' => status.dhizukuInstalled && status.dhizukuActive,
      'thirdParty' => settings.thirdPartyInstallerPackage.isNotEmpty,
      _ => true,
    };
    final errors = <String>[];
    for (final m in settings.installPriority) {
      if (!plausible(m)) continue;
      if (m == 'root' || m == 'shizuku' || m == 'dhizuku') {
        final (granted, msg) = await PlatformBridge.instance
            .requestInstallPermission(m);
        if (!granted) {
          errors.add('${installMethodLabels[m]} $msg');
          continue;
        }
      }
      switch (m) {
        case 'root':
          final (ok, error) = await PlatformBridge.instance.rootInstall(path);
          if (ok) return _collectAfterSilentInstall();
          errors.add(error);
        case 'shizuku':
          final (ok, error) = await PlatformBridge.instance.shizukuInstall(
            path,
          );
          if (ok) return _collectAfterSilentInstall();
          errors.add(error);
        case 'dhizuku':
          final (ok, error) = await PlatformBridge.instance.dhizukuInstall(
            path,
          );
          if (ok) return _collectAfterSilentInstall();
          errors.add(error);
        case 'thirdParty':
          final ok = await PlatformBridge.instance.installWithPackage(
            path,
            settings.thirdPartyInstallerPackage,
          );
          if (ok) return;
          errors.add('第三方安装器打开失败');
        default: // system
          if (errors.isNotEmpty) {
            installNotice = '静默通道未成功（${errors.join('；')}），已改系统安装器';
            notifyListeners();
          }
          if (!await PlatformBridge.instance.installApk(path)) {
            throw ApiException('请先允许未知来源安装，授权后点已下载包重试；包已保留');
          }
          return;
      }
    }
    if (errors.isNotEmpty) {
      installNotice = '自动安装未成功（${errors.join('；')}），已改系统安装器';
      notifyListeners();
    }
    if (!await PlatformBridge.instance.installApk(path)) {
      throw ApiException('请先允许未知来源安装，授权后点已下载包重试；包已保留');
    }
  }

  /// Root/Shizuku 静默安装成功后立即重读已装确认收录进应用库。
  Future<void> _collectAfterSilentInstall() async {
    installedApps = await PlatformBridge.instance.installedApps();
    installedLoaded = true;
    _confirmPendingInstalls();
    notifyListeners();
    if (settings.autoCheckUpdates) await checkAllUpdates(force: false);
  }

  /// GitApps 自身更新：查 lhjyxy/GitApps 最新 Release（匿名只读），
  /// 有新版走现有下载安装链路；仓库未创建/无 Release 如实提示暂无更新源。
  static const selfVersion = '3.2.7';
  static const selfRepo = 'lhjyxy/GitApps';

  Future<String> checkSelfUpdate() async {
    List<Release> releases;
    try {
      releases = await Api.instance.releases('lhjyxy', 'GitApps');
    } catch (_) {
      return '暂无更新源（lhjyxy/GitApps 仓库未创建或暂无 Release）';
    }
    final stable = releases.where((r) => !r.prerelease).toList();
    if (stable.isEmpty) {
      return releases.isEmpty
          ? '暂无更新源（lhjyxy/GitApps 暂无 Release）'
          : '暂无正式版更新（最新为预发布版 ${releases.first.tag}，未自动推送）';
    }
    final latest = stable.first;
    final verdict = compareVersions(
      latestTag: latest.tag,
      installedVersion: selfVersion,
    ).verdict;
    if (verdict != VersionVerdict.newer) {
      return '已是最新版（当前 $selfVersion，最新 ${latest.tag}）';
    }
    final pick = pickAsset(
      latest.assets,
      settings.targetArch,
      order: settings.pickOrder,
    );
    if (pick.asset == null) {
      return '发现新版 ${latest.tag}，但没有适合 ${settings.targetArch.id} 的安装包';
    }
    await downloadAsset(
      pick.asset!,
      repoFullName: selfRepo,
      tag: latest.tag,
      packageName: 'com.lhjyxy99.gitapps',
    );
    return '发现新版 ${latest.tag}，已下载并拉起安装';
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
      throw const FormatException('备份文件过大（超过 10MB）');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw const FormatException('备份文件不是有效的 JSON');
    }
    if (decoded is! Map) throw const FormatException('备份文件格式不对');
    final o = decoded.cast<String, dynamic>();
    if (o['format'] != 'gitapps-backup') {
      throw const FormatException('不是 GitApps 备份文件');
    }
    if (o['version'] != 1) {
      throw FormatException('备份版本 ${o['version']} 不支持');
    }
    Map<String, dynamic> section(String key) {
      final v = o[key];
      if (v is! Map) throw FormatException('备份缺少 $key 部分');
      if (v.length > 5000) throw FormatException('备份 $key 条目过多');
      return v.cast<String, dynamic>();
    }

    final settingsSection = section('settings');
    final newSettings = AppSettings.fromJson(settingsSection);
    final newFavorites = <String, Repo>{};
    for (final e in section('favorites').entries) {
      final map = safeMap(e.value);
      if (map == null) throw const FormatException('备份收藏条目格式不对');
      final repo = Repo.fromCacheJson(map);
      if (!repo.fullName.contains('/')) {
        throw const FormatException('备份收藏条目缺少仓库名');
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
      if (map == null) throw const FormatException('备份识别条目格式不对');
      final record = MatchRecord.fromJson(map);
      if (record.packageName.isEmpty ||
          !matchStatuses.contains(record.status)) {
        throw const FormatException('备份识别条目内容不合法');
      }
      newMatches[record.packageName] = record;
    }
    final newRecords = <String, InstallRecord>{};
    for (final e in section('installRecords').entries) {
      final map = safeMap(e.value);
      if (map == null) throw const FormatException('备份安装记录格式不对');
      final record = InstallRecord.fromJson(map);
      if (record.packageName.isEmpty || !record.fullName.contains('/')) {
        throw const FormatException('备份安装记录内容不合法');
      }
      newRecords[record.packageName] = record;
    }
    // 校验全部通过后才替换并落盘；关联变了，旧更新缓存一并失效。
    settings = newSettings;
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
    _writeJson('settings.json', settings.toJson());
    _saveFavorites();
    _saveMatches();
    _saveInstallRecords();
    _saveUpdateCache();
    notifyListeners();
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
      await for (final entity in dir.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
    downloadedPackages.clear();
    _writeJson('downloaded_packages.json', downloadedPackages);
    download.value = const DownloadState();
    notifyListeners();
    return true;
  }
}
