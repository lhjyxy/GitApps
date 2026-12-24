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
    this.apkVersionName = '',
    this.apkVersionCode = 0,
    this.beforeVersionName = '',
    this.beforeVersionCode = 0,
    this.time = 0,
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
  final int time;

  Map<String, Object?> toJson() => {
    'packageName': packageName,
    'fullName': fullName,
    'tag': tag,
    'assetName': assetName,
    'apkVersionName': apkVersionName,
    'apkVersionCode': apkVersionCode,
    'beforeVersionName': beforeVersionName,
    'beforeVersionCode': beforeVersionCode,
    'time': time,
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
    // （包内 versionCode 与 tag 不一致时以真实已装为准）。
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
