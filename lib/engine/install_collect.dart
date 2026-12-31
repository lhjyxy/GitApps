// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安装收录判定：仓库页/应用库下载并拉起系统安装后，先记「待确认安装」，
/// 回前台重读已装列表，确认真实装上（或更新到目标版本）才收录进应用库。
/// 安装取消/失败不收录，待确认状态保留如实区分，过期清理。
library;

import 'l10n.dart';
import 'models.dart';

/// 一次待确认的安装：拉起安装器前落盘，确认成功后转安装记录+关联。
class PendingInstall {
  const PendingInstall({
    required this.packageName,
    required this.fullName,
    this.tag = '',
    this.assetName = '',
    this.apkVersionName = '',
    this.apkVersionCode = 0,
    this.beforeVersionName = '',
    this.beforeVersionCode = 0,
    this.beforeLastUpdateTime = 0,
    this.time = 0,
    this.apkPath = '',
  });

  final String packageName;
  final String fullName;
  final String tag;
  final String assetName;

  /// 下载包自身声明的版本（解析 APK 得到，解析不到为 ''/0）。
  final String apkVersionName;
  final int apkVersionCode;

  /// 拉起安装前已装版本快照（未装为 ''/0），区分新装/更新/取消。
  final String beforeVersionName;
  final int beforeVersionCode;

  /// 拉起安装前已装应用的 lastUpdateTime 快照：同版本重装时
  /// 版本号不变，靠它与安装后 lastUpdateTime 区分真装/取消。
  final int beforeLastUpdateTime;
  final int time;

  /// 安装包真实落盘路径（后台更新在私有目录、文件名带
  /// 唯一前缀，与 assetName 重构路径不同）：确认装好后
  /// 按此删真实文件，旧记录无此字段回退重构路径。
  final String apkPath;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'tag': tag,
    'assetName': assetName,
    'apkVersionName': apkVersionName,
    'apkVersionCode': apkVersionCode,
    'beforeVersionName': beforeVersionName,
    'beforeVersionCode': beforeVersionCode,
    'beforeLastUpdateTime': beforeLastUpdateTime,
    'time': time,
    'apkPath': apkPath,
  };

  static PendingInstall fromJson(Map<String, dynamic> j) => PendingInstall(
    packageName: safeStr(j['packageName']),
    fullName: safeStr(j['fullName']),
    tag: safeStr(j['tag']),
    assetName: safeStr(j['assetName']),
    apkVersionName: safeStr(j['apkVersionName']),
    apkVersionCode: safeInt(j['apkVersionCode']),
    beforeVersionName: safeStr(j['beforeVersionName']),
    beforeVersionCode: safeInt(j['beforeVersionCode']),
    beforeLastUpdateTime: safeInt(j['beforeLastUpdateTime']),
    time: safeInt(j['time']),
    apkPath: safeStr(j['apkPath']),
  );
}

/// 待确认保留期：超过仍未装上视为已取消，清理不假收录。
const pendingInstallTtlMs = 7 * 24 * 3600 * 1000;

/// 回前台重读已装后判定这次安装是否真实成功。
/// [installed] 为重读到的同包名应用，未装到为 null。
bool installConfirmed(PendingInstall pending, InstalledApp? installed) {
  if (installed == null) return false;
  final vc = installed.versionCode;
  // 安装动作发生在拉起安装器之后：lastUpdateTime 晚于待确认
  // 创建时间且已装版本达到下载包版本，即真装完成。同版本
  // 重装/已装最新版再点直接安装也靠这条确认，不再永久卡在
  // 待确认（旧判定同版本一律不确认，界面一直停在直接安装）。
  // 取消安装不会刷新 lastUpdateTime，不误确认。
  final installedAfterLaunch =
      pending.time > 0 && installed.lastUpdateTime > pending.time;
  if (installedAfterLaunch &&
      (pending.apkVersionCode > 0
          ? vc >= pending.apkVersionCode
          : pending.apkVersionName.isEmpty ||
                installed.versionName == pending.apkVersionName)) {
    return true;
  }
  if (pending.apkVersionCode > 0) {
    // 装到的正是下载包版本；但安装前已是同版本时取消与重装不可区分，
    // 不假确认（同版本假阳性），等版本变化或用户手动关联。
    if (vc == pending.apkVersionCode &&
        pending.beforeVersionCode != pending.apkVersionCode) {
      return true;
    }
    if (vc == pending.apkVersionCode && pending.beforeVersionCode == 0) {
      return true;
    }
    // 更新成功且版本已越过安装前、达到或超过下载包版本
    // （包内内部版本号 与 tag 不一致时以真实已装为准）。
    return vc > pending.beforeVersionCode && vc >= pending.apkVersionCode;
  }
  // 解析不到包版本：新装出现即确认；更新须版本名变化或与包版本名一致，
  // 取消安装时版本名不变，不误确认。
  if (pending.beforeVersionCode == 0 && pending.beforeVersionName.isEmpty) {
    return true;
  }
  return installed.versionName != pending.beforeVersionName ||
      (pending.apkVersionName.isNotEmpty &&
          installed.versionName == pending.apkVersionName);
}

bool pendingExpired(PendingInstall pending, int nowMs) =>
    pending.time > 0 && nowMs - pending.time > pendingInstallTtlMs;

/// 从 GitHub Release 资产地址解析仓库与 tag：浏览器里点开
/// Release 下载链接手动安装时，调用方没传仓库，也能按地址
/// 本身确定性关联，不靠应用库识别猜。只认 github.com 的
/// owner/repo/releases/download/tag/asset 形态，其余
/// （镜像、加速、任意网页文件）一律不猜、返回 null。
({String fullName, String tag})? githubReleaseFromUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  if (uri.scheme != 'https' && uri.scheme != 'http') return null;
  if (uri.host.toLowerCase() != 'github.com') return null;
  final seg = uri.pathSegments;
  if (seg.length < 6) return null;
  if (seg[2] != 'releases' || seg[3] != 'download') return null;
  final owner = seg[0];
  final repo = seg[1];
  final tag = seg[4];
  final nameOk = RegExp(r'^[A-Za-z0-9_.-]+$');
  if (!nameOk.hasMatch(owner) || !nameOk.hasMatch(repo) || tag.isEmpty) {
    return null;
  }
  return (fullName: '$owner/$repo', tag: tag);
}

/// 已下载包记录与已装应用是否构成「从这个仓库装的」确定性
/// 证据：已装版本与下载包版本一致，或已装应用的
/// lastUpdateTime 晚于下载记录时间（下载后手动装的）。
/// 只是下载过、已装的还是下载前的旧版本时不算——不能因为
/// 点过下载就把别处装的应用改关联到这个仓库。
bool downloadedPackageMatchesInstalled({
  required InstalledApp? installed,
  required int apkVersionCode,
  required String apkVersionName,
  required int downloadedAtMs,
}) {
  if (installed == null) return false;
  // 包版本已知时只认版本一致：下载后从别处装了同包的
  // 其他版本（lastUpdateTime 晚于下载）不构成「从这个
  // 仓库装的」证据，旧逻辑靠时间戳误关联（审计：本地
  // APK 文件名/记录误关联）。
  if (apkVersionCode > 0) {
    return installed.versionCode == apkVersionCode;
  }
  if (apkVersionName.isNotEmpty) {
    return installed.versionName == apkVersionName;
  }
  // 包版本完全解析不到时才退到安装时间证据。
  return downloadedAtMs > 0 && installed.lastUpdateTime > downloadedAtMs;
}

/// 本地 APK 与已下载记录是否同一文件（审计：文件名误
/// 关联）：只按 basename 命中记录绝不构成关联证据——
/// 同名文件可来自浏览器/文件管理器/被同名覆盖。记录
/// 必须与包内真实包名一致，且记录里已知的版本码/大小
/// 与实际一致；记录缺包名（旧记录）时不认关联，调用方
/// 只按普通本地包安装、不写仓库关联。digest 已知时
/// 调用方还须先验哈希（见 verifyApkForInstall）。
/// state 接线点：installLocalApk 用本判定替代
/// 「record != null 即关联」。
bool localApkMatchesDownloadRecord({
  required Map<String, Object?>? record,
  required String parsedPackageName,
  required int parsedVersionCode,
  required int fileSize,
}) {
  if (record == null || parsedPackageName.isEmpty) return false;
  final recordedPkg = safeStr(record['packageName']);
  if (recordedPkg.isEmpty || recordedPkg != parsedPackageName) {
    return false;
  }
  final recordedVc = safeInt(record['apkVersionCode']);
  if (recordedVc > 0 && parsedVersionCode != recordedVc) return false;
  final recordedSize = safeInt(record['size']);
  if (recordedSize > 0 && fileSize != recordedSize) return false;
  return true;
}

/// 备份导入静默安装配置净化（审计：导入后需确认）：
/// 备份可来自他人/旧设备，导入的 root/shizuku/dhizuku
/// 静默安装方式与优先级不得静默生效——下一次下载就
/// 可能无确认静默安装。导入时降为 system 并从优先级
/// 剔除静默项，用户在本机设置里重新选择才恢复。
/// 返回 (净化后方式, 净化后优先级, 是否发生降级)，
/// 调用方降级时须明示用户。state 接线点：importBackup
/// 在 newSettings 落盘前调用（与 accelFull 降级同处）。
({String method, List<String> priority, bool downgraded})
sanitizeImportedInstallSettings({
  required String method,
  required List<String> priority,
}) {
  const silent = {'root', 'shizuku', 'dhizuku'};
  final cleanPriority = [
    for (final m in priority)
      if (!silent.contains(m)) m,
  ];
  // auto 同样降级：自动计划会把已授权的静默通道排进
  // 计划（且 autoInstallPlan 会补回优先级里缺失的静默
  // 项，只剔优先级无效），导入的 auto+自动安装在本机
  // 已授权 root/shizuku 时即静默安装。降为 system 后
  // 用户在本机重新选 auto/静默方式才恢复，等于确认。
  final downgraded =
      silent.contains(method) ||
      method == 'auto' ||
      cleanPriority.length != priority.length;
  return (
    method: (silent.contains(method) || method == 'auto') ? 'system' : method,
    priority: cleanPriority.isEmpty ? const ['system'] : cleanPriority,
    downgraded: downgraded,
  );
}

/// 包名当前关联仓库的统一判定（卡片/详情/应用库/角标共用）：
/// 手动确认 > 安装记录 > 待确认安装（从仓库页发起安装的
/// 确定性意图，确认收录还没跑完也先认）> 自动识别。
/// 用户明确解除关联（unlinked 墓碑）时一律不认，待确认
/// 残留也不能复活；GitApps 自身确定性关联自家仓库，
/// 同样尊重解除墓碑。
String? directLinkedFullName({
  required bool isSelf,
  required String selfRepo,
  required String? matchStatus,
  required String? matchFullName,
  required String? matchLinkedFullName,
  required String? installRecordFullName,
  required String? pendingFullName,
}) {
  if (matchStatus == 'unlinked') return null;
  if (isSelf) return selfRepo;
  if (matchStatus == 'confirmed' &&
      matchFullName != null &&
      matchFullName.isNotEmpty) {
    return matchFullName;
  }
  if (installRecordFullName != null && installRecordFullName.isNotEmpty) {
    return installRecordFullName;
  }
  // 待确认安装不算关联：安装成功确认后才写 confirmed/
  // installRecord，同包名签名不对安装失败不误关联旧应用。
  return matchLinkedFullName;
}

/// 安装失败人话（小改进 3，纯逻辑可单测）：原生/Ackpine
/// 回的英文码与片段（INSTALL_FAILED_* 等）映射为可懂原因
/// +下一步；已是中文/英文人话原样保留；未知英文不裸拼
/// 糊脸，给通用下一步。中文前缀+英文码尾巴（如「Root
/// 安装失败…：INSTALL_FAILED_…」）保留前缀、尾巴换人话。
String humanizeInstallError(String raw) {
  final s = raw.trim();
  if (s.isEmpty) {
    return tr(
      '安装未成功；可换系统安装器重试',
      'Installation did not succeed. Retry with the system installer',
    );
  }
  final mapped = _installErrorHint(s);
  final hasCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(s);
  if (mapped == null) {
    // 无已知码/片段：人话（含中文或完整英文句）原样；
    // 裸英文短语/类名形态收敛为通用下一步。
    if (hasCjk || (s.contains(' ') && !s.contains('Exception'))) return s;
    return tr(
      '安装未成功；可换系统安装器重试，或卸载旧版后重装',
      'Installation did not succeed. Retry with the system installer, or uninstall the old version first',
    );
  }
  if (hasCjk) {
    // 保留中文前缀（如方式名），英文码尾巴换人话原因。
    final cut = s.indexOf(RegExp(r'[A-Z][A-Z0-9_]{3,}'));
    final prefix = cut > 0 ? s.substring(0, cut).trim() : '';
    final cleanPrefix = prefix.replaceAll(RegExp(r'[：:，,；;\s]+$'), '');
    return cleanPrefix.isEmpty ? mapped : '$cleanPrefix：$mapped';
  }
  return mapped;
}

/// 已知安装失败码/片段 → 人话原因+下一步；未知返回 null。
String? _installErrorHint(String s) {
  final lower = s.toLowerCase();
  bool has(List<String> keys) => keys.any(lower.contains);
  if (has([
    'install_failed_insufficient_storage',
    'insufficient storage',
    'no space left',
  ])) {
    return tr(
      '存储空间不足，清理一些空间后重试',
      'Not enough storage space; free up space and retry',
    );
  }
  if (has([
    'install_failed_version_downgrade',
    'version downgrade',
    'downgrade',
  ])) {
    return tr(
      '这个版本比已安装的旧，系统不允许降级；要装旧版先卸载当前版本',
      'This version is older than the installed one; uninstall the current version first to downgrade',
    );
  }
  if (has([
    'install_failed_update_incompatible',
    'incompatible',
    'signature',
    'signatures do not match',
  ])) {
    return tr(
      '签名与已安装版本不一致（可能换了发布者或渠道）；确认来源可信后，卸载旧版再安装',
      'Signature differs from the installed version (publisher or channel may have changed); if you trust the source, uninstall the old version first',
    );
  }
  if (has(['install_failed_already_exists', 'already exists'])) {
    return tr(
      '这个应用已经安装了；要重装可先卸载再安装',
      'This app is already installed; uninstall it first to reinstall',
    );
  }
  if (has([
    'install_parse_failed',
    'parse failed',
    'not a valid apk',
    'invalid apk',
  ])) {
    return tr(
      '安装包损坏或不是有效 APK；重新下载后再安装',
      'The package is corrupted or not a valid APK; download it again',
    );
  }
  if (has([
    'install_failed_no_matching_abis',
    'no matching abis',
    'no matching abi',
  ])) {
    return tr(
      '安装包架构与这台设备不匹配；换选对应架构的包（一般选 arm64-v8a 或通用包）',
      'Package architecture does not match this device; pick the matching build (usually arm64-v8a or universal)',
    );
  }
  if (has([
    'install_failed_user_restricted',
    'user restricted',
    'install_blocked',
    'blocked',
  ])) {
    return tr(
      '系统或管控策略禁止了这次安装；检查未知来源安装权限与设备管控设置后重试',
      'The system or a device policy blocked this install; check unknown-source permission and device policy, then retry',
    );
  }
  if (has(['aborted', 'cancelled', 'canceled', 'user canceled'])) {
    return tr(
      '安装被取消；需要时点安装重试',
      'Installation was cancelled. Tap install to retry',
    );
  }
  if (has(['verification', 'verify failed'])) {
    return tr(
      '安装校验未通过；确认来源可信后换系统安装器重试',
      'Install verification failed. If you trust the source, retry with the system installer',
    );
  }
  if (has(['timeout', 'timed out'])) {
    return tr(
      '安装超时；稍后重试或换系统安装器',
      'Installation timed out. Retry later or use the system installer',
    );
  }
  if (has(['permission', 'not authorized', 'unauthorized'])) {
    return tr(
      '安装权限未授予；按提示授权后重试，或换系统安装器',
      'Install permission not granted; grant it when prompted, or use the system installer',
    );
  }
  if (lower.contains('install_failed')) {
    return tr(
      '系统拒绝了这次安装；可换系统安装器重试，或卸载旧版后重装',
      'The system refused this install. Retry with the system installer, or uninstall the old version first',
    );
  }
  return null;
}
