// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 应用缓存自动清理：只清可重建缓存白名单目录/文件，
/// 超过上限按 LRU（最久未修改≈最久未调用）清最老的，
/// 保留最近常用。绝不碰已下载 APK、收藏、设置、
/// 登录凭据、隐藏名单、备份等用户数据（路径白名单）。
library;

import 'dart:io';

/// 可清理缓存白名单（supportDir 相对路径）。
const cacheWhitelistDirs = [
  'avatar_cache',
  'image_cache',
  'markdown_cache',
  'detail_cache',
];
const cacheWhitelistFiles = ['ui_l10n_cache.json'];

bool isCacheWhitelisted(String supportDir, String path) {
  final rel = path.startsWith('$supportDir/')
      ? path.substring(supportDir.length + 1)
      : path;
  if (cacheWhitelistFiles.contains(rel)) return true;
  return cacheWhitelistDirs.any((d) => rel == d || rel.startsWith('$d/'));
}

Future<List<File>> _cacheFiles(String supportDir) async {
  final out = <File>[];
  for (final d in cacheWhitelistDirs) {
    final dir = Directory('$supportDir/$d');
    if (!await dir.exists()) continue;
    await for (final e in dir.list(recursive: true)) {
      if (e is File) out.add(e);
    }
  }
  for (final f in cacheWhitelistFiles) {
    final file = File('$supportDir/$f');
    if (await file.exists()) out.add(file);
  }
  return out;
}

Future<int> appCacheSizeBytes(String supportDir) async {
  var total = 0;
  for (final f in await _cacheFiles(supportDir)) {
    try {
      total += await f.length();
    } catch (_) {}
  }
  return total;
}

/// 超过 [limitBytes] 时按修改时间从旧到新删到上限的
/// 80%（留余量防频繁触发），返回释放字节。limit<=0 关闭。
Future<int> cleanCacheOverLimit(
  String supportDir, {
  required int limitBytes,
}) async {
  if (limitBytes <= 0) return 0;
  final files = await _cacheFiles(supportDir);
  final sized = <({File file, int size, DateTime modified})>[];
  var total = 0;
  for (final f in files) {
    try {
      final st = await f.stat();
      sized.add((file: f, size: st.size, modified: st.modified));
      total += st.size;
    } catch (_) {}
  }
  if (total <= limitBytes) return 0;
  sized.sort((a, b) => a.modified.compareTo(b.modified)); // LRU 最旧先
  final target = (limitBytes * 0.8).round();
  var freed = 0;
  for (final e in sized) {
    if (total - freed <= target) break;
    if (!isCacheWhitelisted(supportDir, e.file.path)) continue;
    try {
      await e.file.delete();
      freed += e.size;
    } catch (_) {}
  }
  return freed;
}
