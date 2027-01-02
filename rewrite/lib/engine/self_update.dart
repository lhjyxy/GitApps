// 自更新纯逻辑：只认 Windows Setup 包、版本比较、
// 无包/同版不报新版（不亮红点）。版本号单一来源：
// pubspec.yaml version 与此处 [appVersion]、installer
// gitapps.iss 默认 AppVersion 三处由守卫测试锁一致，
// CI 出包以 /DAppVersion 传入同一值。
import 'download/windows_asset.dart';

/// 当前版本（与 pubspec.yaml version 的 + 前部分一致）。
const appVersion = '0.2.5';

enum SelfUpdateStatus { updateAvailable, upToDate, noWindowsPackage }

class SelfUpdateResult {
  const SelfUpdateResult(this.status, {this.asset, this.version = ''});
  final SelfUpdateStatus status;
  final WindowsAsset? asset;
  final String version;

  /// 红点/「有新版」只由此决定：无包、同版、旧版都不亮。
  bool get hasUpdate => status == SelfUpdateStatus.updateAvailable;
}

/// 从 Setup 文件名解析版本（GitApps-Setup-0.6.1.exe）。
/// 无版本名的包不认作自更新包：安卓 Release 的 tag
/// （v1.8.0.17）不能当 Windows 版本号用。
String? setupAssetVersion(String name) {
  final m = RegExp(r'setup[-_ ]?v?(\d+(?:\.\d+){1,3})', caseSensitive: false)
      .firstMatch(name);
  return m?.group(1);
}

/// 数字段版本比较：a>b 正、a<b 负、相等 0；段数不同补 0。
int compareVersions(String a, String b) {
  List<int> parts(String v) =>
      v.split('.').map((s) => int.tryParse(s) ?? 0).toList();
  final pa = parts(a), pb = parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 在 Release 资产里判定自更新：只认带版本号的 Setup
/// exe（绝不 apk/msi/zip/便携），取最高版本与当前版比；
/// 无 Setup 包 → noWindowsPackage；≤当前版 → upToDate。
SelfUpdateResult evaluateSelfUpdate(
  List<WindowsAsset> assets, {
  String currentVersion = appVersion,
}) {
  WindowsAsset? best;
  var bestVersion = '';
  for (final a in assets) {
    if (classifyWindowsPackage(a.name) != WindowsPackageKind.setupExe) {
      continue;
    }
    final v = setupAssetVersion(a.name);
    if (v == null) continue;
    if (best == null || compareVersions(v, bestVersion) > 0) {
      best = a;
      bestVersion = v;
    }
  }
  if (best == null) {
    return const SelfUpdateResult(SelfUpdateStatus.noWindowsPackage);
  }
  if (compareVersions(bestVersion, currentVersion) <= 0) {
    return SelfUpdateResult(SelfUpdateStatus.upToDate,
        asset: best, version: bestVersion);
  }
  return SelfUpdateResult(SelfUpdateStatus.updateAvailable,
      asset: best, version: bestVersion);
}
