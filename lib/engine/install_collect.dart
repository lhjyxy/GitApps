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
