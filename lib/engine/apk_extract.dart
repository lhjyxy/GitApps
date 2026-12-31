// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 提取已装应用 APK：文件名命名与结果口径（纯逻辑可单测）。
/// 单包 .apk；有 splits 时原生打包 .apks（base+全部 split）。
library;

import 'models.dart';

/// 提取文件名（不含扩展名，原生按单包/多包补 .apk/.apks）：
/// 应用名_版本_包名，非法文件名字符替换为下划线，限长防超限。
String extractApkBaseName(InstalledApp app) {
  String clean(String s) => s
      .replaceAll(RegExp(r'[\\/:*?"<>|()\s]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final label = clean(app.label);
  final version = clean(app.versionName);
  final parts = [
    if (label.isNotEmpty) label,
    if (version.isNotEmpty) version,
    app.packageName,
  ];
  var name = parts.join('_');
  if (name.length > 120) name = name.substring(0, 120);
  return name;
}

/// 提取结果（原生回传）。
class ExtractApkResult {
  const ExtractApkResult({
    required this.uri,
    required this.name,
    required this.size,
    required this.splitCount,
    required this.location,
    this.path = '',
  });

  final String uri;
  final String name;
  final int size;
  final int splitCount;
  final String location;

  /// 临时提取（分享用）的本机路径；保存到下载目录为空。
  final String path;

  bool get isBundle => splitCount > 0;

  /// 是否分享临时包（到期自动清）；保存到下载的是用户文件不删。
  bool get isTemp => location == 'temp';

  static ExtractApkResult? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final uri = raw['uri'];
    final name = raw['name'];
    if (uri is! String || uri.isEmpty || name is! String) return null;
    return ExtractApkResult(
      uri: uri,
      name: name,
      size: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      splitCount: raw['splitCount'] is num
          ? (raw['splitCount'] as num).toInt()
          : 0,
      location: raw['location'] is String
          ? raw['location'] as String
          : 'Downloads/GitApps',
      path: raw['path'] is String ? raw['path'] as String : '',
    );
  }
}

/// 提取失败原因文案口径（原生错误码 → 用户可懂说明）。
String extractFailureReason(String? code) => switch (code) {
  'app_not_found' => '应用已卸载或不存在',
  'apk_not_readable' => '安装包文件不可读',
  'split_not_readable' => '分包文件缺失或不可读，提取已停止（不打包残缺安装包）',
  'media_store_failed' => '写入下载目录失败',
  _ => '提取失败，请重试',
};

/// 分享弹窗三项（不重复）：分享 APK 文件 / 分享仓库链接 /
/// 保存到下载目录。复制链接并入系统分享面板，不单列。
const shareSheetOptions = ['shareFile', 'shareLink', 'save'];
