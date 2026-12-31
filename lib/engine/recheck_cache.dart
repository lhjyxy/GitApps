// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 资产复核结果持久缓存（纯逻辑可单测）：复核过的资产
/// 不二次复核（用户定版）。键为资产 URL+digest+大小，
/// 值含包名/versionCode/签名结论；资产变更（digest 变）
/// 键随之变、自然未命中重验。装后删包只删文件与已下载
/// 记录，不删复核结论，同资产再下载/更新直接用缓存、
/// 零复核请求。
library;

/// 复核缓存键：URL 为主身份，digest/大小任一变化即新键。
String recheckCacheKey({
  required String url,
  required String digest,
  required int size,
}) => '${url.trim()}|${digest.trim().toLowerCase()}|$size';

/// 一条复核结论。
class VerifiedAsset {
  const VerifiedAsset({
    required this.url,
    required this.digest,
    required this.size,
    required this.packageName,
    required this.versionCode,
    this.versionName = '',
    this.repo = '',
    this.tag = '',
    this.assetName = '',
    this.signatureAllowed = true,
    this.time = 0,
  });

  final String url;
  final String digest;
  final int size;
  final String packageName;
  final int versionCode;
  final String versionName;
  final String repo;
  final String tag;
  final String assetName;

  /// 签名校验结论（放行/拦截），同资产不重复判定。
  final bool signatureAllowed;
  final int time;

  String get key => recheckCacheKey(url: url, digest: digest, size: size);

  Map<String, Object?> toJson() => {
    'url': url,
    'digest': digest,
    'size': size,
    'packageName': packageName,
    'versionCode': versionCode,
    'versionName': versionName,
    'repo': repo,
    'tag': tag,
    'assetName': assetName,
    'signatureAllowed': signatureAllowed,
    'time': time,
  };

  static VerifiedAsset? fromJson(Map<String, Object?> j) {
    final url = '${j['url'] ?? ''}';
    final pkg = '${j['packageName'] ?? ''}';
    final vc = j['versionCode'] is num ? (j['versionCode'] as num).toInt() : 0;
    if (url.isEmpty || pkg.isEmpty || vc <= 0) return null;
    return VerifiedAsset(
      url: url,
      digest: '${j['digest'] ?? ''}',
      size: j['size'] is num ? (j['size'] as num).toInt() : 0,
      packageName: pkg,
      versionCode: vc,
      versionName: '${j['versionName'] ?? ''}',
      repo: '${j['repo'] ?? ''}',
      tag: '${j['tag'] ?? ''}',
      assetName: '${j['assetName'] ?? ''}',
      signatureAllowed: j['signatureAllowed'] != false,
      time: j['time'] is num ? (j['time'] as num).toInt() : 0,
    );
  }
}

/// 查复核缓存：URL 相同且 digest/大小与缓存一致才命中；
/// digest 变（资产被换）未命中，必须重验。资产无 digest
/// 时靠 URL+大小对证，大小变同样未命中。
VerifiedAsset? lookupVerifiedAsset(
  Map<String, VerifiedAsset> cache, {
  required String url,
  required String digest,
  required int size,
}) {
  if (url.trim().isEmpty) return null;
  final hit = cache[recheckCacheKey(url: url, digest: digest, size: size)];
  if (hit != null) return hit;
  // 资产元数据后来补了 digest、缓存里没有（或反之）：
  // URL+大小一致且一方 digest 为空时认同一资产。
  for (final v in cache.values) {
    if (v.url != url.trim() || v.size != size) continue;
    final a = v.digest.trim().toLowerCase();
    final b = digest.trim().toLowerCase();
    if (a.isEmpty || b.isEmpty || a == b) return v;
  }
  return null;
}
