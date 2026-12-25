// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安装收录判定：仓库页/应用库下载并拉起系统安装后，先记「待确认安装」，
/// 回前台重读已装列表，确认真实装上（或更新到目标版本）才收录进应用库。
/// 安装取消/失败不收录，待确认状态保留如实区分，过期清理。
library;

import 'models.dart';

/// 一次待确认的安装：拉起安装器前落盘，确认成功后转安装记录+关联。
class PendingInstall {
  const PendingInstall({
    required this.packageName,
    required this.fullName,
    this.tag = '',
    this.assetName = '',
    this.ipaVersionName = '',
    this.ipaVersionCode = 0,
    this.beforeVersionName = '',
    this.beforeVersionCode = 0,
    this.beforeLastUpdateTime = 0,
    this.time = 0,
  });

  final String packageName;
  final String fullName;
  final String tag;
  final String assetName;

  /// 下载包自身声明的版本（解析 IPA 得到，解析不到为 ''/0）。
  final String ipaVersionName;
  final int ipaVersionCode;

  /// 拉起安装前已装版本快照（未装为 ''/0），区分新装/更新/取消。
  final String beforeVersionName;
  final int beforeVersionCode;

  /// 拉起安装前已装应用的 lastUpdateTime 快照：同版本重装时
  /// 版本号不变，靠它与安装后 lastUpdateTime 区分真装/取消。
  final int beforeLastUpdateTime;
  final int time;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'tag': tag,
    'assetName': assetName,
    'ipaVersionName': ipaVersionName,
    'ipaVersionCode': ipaVersionCode,
    'beforeVersionName': beforeVersionName,
    'beforeVersionCode': beforeVersionCode,
    'beforeLastUpdateTime': beforeLastUpdateTime,
    'time': time,
  };

  static PendingInstall fromJson(Map<String, dynamic> j) => PendingInstall(
    packageName: safeStr(j['packageName']),
    fullName: safeStr(j['fullName']),
    tag: safeStr(j['tag']),
    assetName: safeStr(j['assetName']),
    ipaVersionName: safeStr(j['ipaVersionName']),
    ipaVersionCode: safeInt(j['ipaVersionCode']),
    beforeVersionName: safeStr(j['beforeVersionName']),
    beforeVersionCode: safeInt(j['beforeVersionCode']),
    beforeLastUpdateTime: safeInt(j['beforeLastUpdateTime']),
    time: safeInt(j['time']),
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
      (pending.ipaVersionCode > 0
          ? vc >= pending.ipaVersionCode
          : pending.ipaVersionName.isEmpty ||
                installed.versionName == pending.ipaVersionName)) {
    return true;
  }
  if (pending.ipaVersionCode > 0) {
    // 装到的正是下载包版本；但安装前已是同版本时取消与重装不可区分，
    // 不假确认（同版本假阳性），等版本变化或用户手动关联。
    if (vc == pending.ipaVersionCode &&
        pending.beforeVersionCode != pending.ipaVersionCode) {
      return true;
    }
    if (vc == pending.ipaVersionCode && pending.beforeVersionCode == 0) {
      return true;
    }
    // 更新成功且版本已越过安装前、达到或超过下载包版本
    // （包内 versionCode 与 tag 不一致时以真实已装为准）。
    return vc > pending.beforeVersionCode && vc >= pending.ipaVersionCode;
  }
  // 解析不到包版本：新装出现即确认；更新须版本名变化或与包版本名一致，
  // 取消安装时版本名不变，不误确认。
  if (pending.beforeVersionCode == 0 && pending.beforeVersionName.isEmpty) {
    return true;
  }
  return installed.versionName != pending.beforeVersionName ||
      (pending.ipaVersionName.isNotEmpty &&
          installed.versionName == pending.ipaVersionName);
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
/// 证据：已装 build（versionCode 字段存 CFBundleVersion 的
/// 整数口径）与下载包 build 一致，或已装应用的
/// lastUpdateTime 晚于下载记录时间（下载后手动装的）。
/// 只是下载过、已装的还是下载前的旧版本时不算——不能因为
/// 点过下载就把别处装的应用改关联到这个仓库。
bool downloadedPackageMatchesInstalled({
  required InstalledApp? installed,
  required int ipaVersionCode,
  required String ipaVersionName,
  required int downloadedAtMs,
}) {
  if (installed == null) return false;
  if (ipaVersionCode > 0 && installed.versionCode == ipaVersionCode) {
    return true;
  }
  if (ipaVersionName.isNotEmpty &&
      installed.versionName == ipaVersionName &&
      ipaVersionCode <= 0) {
    return true;
  }
  return downloadedAtMs > 0 && installed.lastUpdateTime > downloadedAtMs;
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
  if (pendingFullName != null && pendingFullName.isNotEmpty) {
    return pendingFullName;
  }
  return matchLinkedFullName;
}
