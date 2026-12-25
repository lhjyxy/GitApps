// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// iOS 安装/续签记录模型（应用库在 iOS 侧的对应形态）：每个应用
/// 记来源仓库、版本、安装方式、bundle ID、安装时间与签名到期
/// 时间；到期前提醒+一键续签。记录只是记录——核对不了真实已装
/// 状态时只显示记录，不冒充已安装检测。
///
/// 注意：models.dart 已有安卓版 InstallRecord（包名→仓库映射），
/// 本类名为 [IosInstallRecord] 避免冲突；[InstallRecord] 别名仅供
/// 单独导入本文件时使用，同时导入两文件请用全名。
library;

import 'ios_install.dart';

/// 记录到期状态。
enum RecordExpiryStatus {
  /// 永久有效（巨魔/越狱安装，免续签）。
  permanent,

  /// 正常（距到期超过 7 天）。
  ok,

  /// 临期（7 天内到期，含今天）。
  expiringSoon,

  /// 已过期（图标可能还在但打不开，需续签/重装）。
  expired,

  /// 到期时间未知（如分享给外部工具安装，未回填到期日）：
  /// 如实标未知，不冒充永久。
  unknown,
}

/// iOS 安装/续签记录。
class IosInstallRecord {
  const IosInstallRecord({
    required this.repoFullName,
    required this.version,
    required this.method,
    required this.bundleId,
    required this.installedAt,
    this.expiresAt,
    this.assetName = '',
  });

  /// 来源仓库，如 'lhjyxy/GitApps'。
  final String repoFullName;

  /// 安装的版本号/tag。
  final String version;

  final InstallMethod method;

  final String bundleId;
  final DateTime installedAt;

  /// 签名到期时间；巨魔安装为 null（永久），分享安装未知时为
  /// null（状态标 unknown，不冒充永久）。
  final DateTime? expiresAt;

  /// 安装用的资产文件名（可选，便于回溯）。
  final String assetName;

  /// 是否永久有效：只有巨魔/越狱方式算永久，即使误填了到期
  /// 时间也忽略。
  bool get isPermanent => method == InstallMethod.trollStore;

  /// 按方式估算默认到期时间：应用内安装免费账号 7 天、付费约
  /// 1 年；证书约 1 年；容器随宿主签名（免费 7 天/付费约 1 年）；
  /// 巨魔永久（null）；分享给外部工具未知（null，状态 unknown）。
  static DateTime? defaultExpiry({
    required InstallMethod method,
    required DateTime installedAt,
    bool isPaidDeveloperAccount = false,
  }) {
    return switch (method) {
      InstallMethod.inApp || InstallMethod.container => installedAt.add(
        Duration(days: isPaidDeveloperAccount ? 365 : 7),
      ),
      InstallMethod.certificate => installedAt.add(const Duration(days: 365)),
      InstallMethod.trollStore || InstallMethod.share => null,
    };
  }

  /// 以默认到期时间构造记录的便捷入口。
  factory IosInstallRecord.withDefaultExpiry({
    required String repoFullName,
    required String version,
    required InstallMethod method,
    required String bundleId,
    required DateTime installedAt,
    bool isPaidDeveloperAccount = false,
    String assetName = '',
  }) => IosInstallRecord(
    repoFullName: repoFullName,
    version: version,
    method: method,
    bundleId: bundleId,
    installedAt: installedAt,
    expiresAt: defaultExpiry(
      method: method,
      installedAt: installedAt,
      isPaidDeveloperAccount: isPaidDeveloperAccount,
    ),
    assetName: assetName,
  );

  RecordExpiryStatus statusAt(DateTime now) {
    if (isPermanent) return RecordExpiryStatus.permanent;
    final expiry = expiresAt;
    if (expiry == null) return RecordExpiryStatus.unknown;
    if (!now.isBefore(expiry)) return RecordExpiryStatus.expired;
    if (expiry.difference(now) <= const Duration(days: 7)) {
      return RecordExpiryStatus.expiringSoon;
    }
    return RecordExpiryStatus.ok;
  }

  /// 距到期剩余时长；永久/未知为 null，已过期为负值。
  Duration? remainingAt(DateTime now) {
    if (isPermanent || expiresAt == null) return null;
    return expiresAt!.difference(now);
  }

  /// 距到期剩余天数（向上取整：不足一天按 1 天显示，不显示 0 天
  /// 还没过期）；永久/未知为 null，已过期为 0 或负数。
  int? daysRemainingAt(DateTime now) {
    final remaining = remainingAt(now);
    if (remaining == null) return null;
    if (remaining.isNegative) {
      return remaining.inDays; // 向零截断：过期不足一天为 0。
    }
    final microsPerDay = const Duration(days: 1).inMicroseconds;
    return (remaining.inMicroseconds + microsPerDay - 1) ~/ microsPerDay;
  }

  /// 续签提醒提前量：有效期越短提醒越贴近到期——7 天签名提前
  /// 2 天，30 天内提前 3 天，更长提前 7 天。
  Duration get reminderLead {
    final expiry = expiresAt;
    if (expiry == null || isPermanent) return Duration.zero;
    final validity = expiry.difference(installedAt);
    if (validity <= const Duration(days: 7)) {
      return const Duration(days: 2);
    }
    if (validity <= const Duration(days: 30)) {
      return const Duration(days: 3);
    }
    return const Duration(days: 7);
  }

  /// 续签提醒时间：到期前 [lead]（默认按 [reminderLead]）；
  /// 永久/未知为 null；提前量超过有效期时不早于安装时间
  /// （装完即提醒，不排到过去）。
  DateTime? reminderAt({Duration? lead}) {
    if (isPermanent || expiresAt == null) return null;
    final at = expiresAt!.subtract(lead ?? reminderLead);
    return at.isBefore(installedAt) ? installedAt : at;
  }

  /// 现在是否该提醒续签（已到提醒时间，含已过期）。
  bool shouldRemindAt(DateTime now, {Duration? lead}) {
    final at = reminderAt(lead: lead);
    return at != null && !now.isBefore(at);
  }

  IosInstallRecord copyWith({
    String? version,
    InstallMethod? method,
    DateTime? installedAt,
    DateTime? expiresAt,
    bool clearExpiresAt = false,
    String? assetName,
  }) => IosInstallRecord(
    repoFullName: repoFullName,
    version: version ?? this.version,
    method: method ?? this.method,
    bundleId: bundleId,
    installedAt: installedAt ?? this.installedAt,
    expiresAt: clearExpiresAt ? null : (expiresAt ?? this.expiresAt),
    assetName: assetName ?? this.assetName,
  );

  Map<String, Object?> toJson() => {
    'repoFullName': repoFullName,
    'version': version,
    'method': method.id,
    'bundleId': bundleId,
    'installedAt': installedAt.toIso8601String(),
    'expiresAt': expiresAt?.toIso8601String(),
    'assetName': assetName,
  };

  /// 宽容解析：类型不对一律默认值，绝不强转崩溃（缓存/备份
  /// 畸形数据）。method 无法识别回退 share，时间无法解析回退
  /// epoch，expiresAt 无法解析按未知（null）处理。
  static IosInstallRecord fromJson(Map<String, dynamic> j) {
    String str(Object? v) => v is String ? v : '';
    DateTime? time(Object? v) => v is String ? DateTime.tryParse(v) : null;
    return IosInstallRecord(
      repoFullName: str(j['repoFullName']),
      version: str(j['version']),
      method: InstallMethod.fromId(str(j['method'])),
      bundleId: str(j['bundleId']),
      installedAt:
          time(j['installedAt']) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      expiresAt: time(j['expiresAt']),
      assetName: str(j['assetName']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is IosInstallRecord &&
      other.repoFullName == repoFullName &&
      other.version == version &&
      other.method == method &&
      other.bundleId == bundleId &&
      other.installedAt == installedAt &&
      other.expiresAt == expiresAt &&
      other.assetName == assetName;

  @override
  int get hashCode => Object.hash(
    repoFullName,
    version,
    method,
    bundleId,
    installedAt,
    expiresAt,
    assetName,
  );

  @override
  String toString() =>
      'IosInstallRecord($repoFullName $version ${method.id} $bundleId)';
}

/// 别名：单独导入本文件时可用；与 models.dart 同导入时请用
/// [IosInstallRecord] 全名，避免与安卓版 InstallRecord 冲突。
typedef InstallRecord = IosInstallRecord;

/// 按紧急程度排序（记录页用）：已过期最前，其次按到期时间升序，
/// 未知到期排在有到期之后，永久最后；同档按安装时间升序。
List<IosInstallRecord> sortedByUrgency(
  List<IosInstallRecord> records, {
  DateTime? now,
}) {
  final at = now ?? DateTime.now();
  int rank(IosInstallRecord r) => switch (r.statusAt(at)) {
    RecordExpiryStatus.expired => 0,
    RecordExpiryStatus.expiringSoon => 1,
    RecordExpiryStatus.ok => 2,
    RecordExpiryStatus.unknown => 3,
    RecordExpiryStatus.permanent => 4,
  };
  final out = [...records];
  out.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final ea = a.expiresAt;
    final eb = b.expiresAt;
    if (ea != null && eb != null) {
      final byExpiry = ea.compareTo(eb);
      if (byExpiry != 0) return byExpiry;
    }
    return a.installedAt.compareTo(b.installedAt);
  });
  return out;
}
