// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 主要界面头像磁盘缓存：发现/收藏列表、设置账号、我的页的头像
/// 落盘保存，网速慢/断网时先显示旧头像，联网后后台刷新替换。
/// 次要界面（详情等）不主动写入，只读已有缓存，避免占内存/磁盘。
/// 有界：内存 LRU 80 张、磁盘最多 160 张、单张上限 1MB。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'accelerator.dart';

class AvatarDiskCache {
  AvatarDiskCache._();
  static final AvatarDiskCache instance = AvatarDiskCache._();

  String? _dir;
  final Map<String, Uint8List> _memory = {};
  final Map<String, Future<Uint8List?>> _inFlight = {};

  static const _maxMemory = 80;
  static const _maxDiskFiles = 160;
  static const _maxBytes = 1024 * 1024;

  /// 磁盘头像 TTL 24 小时：新鲜期内只读盘不联网，
  /// 过期才后台刷新（warm/fetch 口径一致）。
  static const ttl = Duration(hours: 24);

  /// 内存字节上限 8MB（与张数双限，先到先淘汰）。
  static const _maxMemoryBytes = 8 * 1024 * 1024;
  int _memoryBytes = 0;

  void configure(String supportDir) {
    _dir = '$supportDir/avatar_cache';
  }

  /// FNV-1a 64 位哈希作文件名（不引入新依赖，碰撞概率可忽略；
  /// 文件内容即图片字节，碰撞也只是显示错头像且会被刷新覆盖）。
  String _fileName(String url) {
    var hash = 0xcbf29ce484222325;
    for (final unit in url.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return '${hash.toRadixString(16).padLeft(16, '0')}.img';
  }

  Uint8List? memoryHit(String url) {
    final bytes = _memory.remove(url);
    if (bytes != null) _memory[url] = bytes; // LRU 触碰
    return bytes;
  }

  void _remember(String url, Uint8List bytes) {
    final old = _memory.remove(url);
    if (old != null) _memoryBytes -= old.length;
    _memory[url] = bytes;
    _memoryBytes += bytes.length;
    while (_memory.length > _maxMemory || _memoryBytes > _maxMemoryBytes) {
      final first = _memory.keys.first;
      _memoryBytes -= _memory.remove(first)?.length ?? 0;
    }
  }

  /// 内存压力时只清内存层，磁盘旧图保留可回填。
  void clearMemory() {
    _memory.clear();
    _memoryBytes = 0;
  }

  /// 磁盘头像是否仍在 TTL 内（新鲜不重复联网）。
  Future<bool> isFreshOnDisk(String url) async {
    final dir = _dir;
    if (dir == null || url.isEmpty) return false;
    try {
      final file = File('$dir/${_fileName(url)}');
      if (!await file.exists()) return false;
      final modified = (await file.stat()).modified;
      return DateTime.now().difference(modified) < ttl;
    } catch (_) {
      return false;
    }
  }

  /// 读磁盘旧头像（命中即回填内存）；无缓存/损坏返回 null。
  Future<Uint8List?> readDisk(String url) async {
    final hit = memoryHit(url);
    if (hit != null) return hit;
    final dir = _dir;
    if (dir == null || url.isEmpty) return null;
    try {
      final file = File('$dir/${_fileName(url)}');
      if (!await file.exists()) return null;
      // 先查大小再读，损坏/超大缓存文件不整读入内存。
      if (await file.length() > _maxBytes) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > _maxBytes) return null;
      _remember(url, bytes);
      // 不触碰修改时间：mtime 是 TTL 的拉取时刻，触碰会让
      // 过期头像永远新鲜、永不刷新。
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// 联网拉头像字节；[store] 为真才落盘+进内存（主要界面），
  /// 次要界面只取字节显示不缓存。同 URL 并发去重。
  Future<Uint8List?> fetch(String url, {required bool store}) {
    if (url.isEmpty) return Future.value(null);
    final key = '$store|$url';
    return _inFlight.putIfAbsent(key, () async {
      try {
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 8);
        try {
          // GitHub 加速开时头像/raw 先走所选线路，失败回退原址。
          final accelUrl = Accelerator.instance.rawUrl(url);
          var request = await client
              .getUrl(Uri.parse(accelUrl))
              .timeout(const Duration(seconds: 8));
          request.headers.set(HttpHeaders.userAgentHeader, 'GitApps');
          var response = await request.close().timeout(
            const Duration(seconds: 10),
          );
          if (response.statusCode != 200 && accelUrl != url) {
            await response.drain<void>().catchError((_) {});
            request = await client
                .getUrl(Uri.parse(url))
                .timeout(const Duration(seconds: 8));
            request.headers.set(HttpHeaders.userAgentHeader, 'GitApps');
            response = await request.close().timeout(
              const Duration(seconds: 10),
            );
          }
          if (response.statusCode != 200) {
            await response.drain<void>().catchError((_) {});
            return null;
          }
          final builder = BytesBuilder(copy: false);
          await for (final chunk in response.timeout(
            const Duration(seconds: 10),
          )) {
            builder.add(chunk);
            if (builder.length > _maxBytes) return null;
          }
          final bytes = builder.takeBytes();
          if (bytes.isEmpty) return null;
          if (store) {
            _remember(url, bytes);
            unawaited(_writeDisk(url, bytes));
          }
          return bytes;
        } finally {
          client.close();
        }
      } catch (_) {
        return null;
      } finally {
        _inFlight.remove(key);
      }
    });
  }

  Future<void> _writeDisk(String url, Uint8List bytes) async {
    final dir = _dir;
    if (dir == null) return;
    try {
      final directory = Directory(dir);
      await directory.create(recursive: true);
      await File('$dir/${_fileName(url)}').writeAsBytes(bytes, flush: true);
      await _prune(directory);
    } catch (_) {
      // 写缓存失败不影响显示，下次再试。
    }
  }

  Future<void> _prune(Directory directory) async {
    final files = <File>[];
    await for (final entity in directory.list()) {
      if (entity is File) files.add(entity);
    }
    if (files.length <= _maxDiskFiles) return;
    final stats = <(File, DateTime)>[];
    for (final file in files) {
      try {
        stats.add((file, (await file.stat()).modified));
      } catch (_) {}
    }
    stats.sort((a, b) => a.$2.compareTo(b.$2));
    for (final (file, _) in stats.take(stats.length - _maxDiskFiles)) {
      try {
        await file.delete();
      } catch (_) {}
    }
  }

  /// 预加载预热：与显示共用同一缓存链——已有旧图只读盘回填内存
  /// （不联网），没有的才联网拉取落盘。去重、封顶、限并发，
  /// 失败静默；列表滚到时 Avatar 直接命中内存/磁盘，不闪骨架。
  Future<void> warm(Iterable<String> urls, {int limit = 24}) async {
    final queue = <String>[];
    final seen = <String>{};
    for (final url in urls) {
      if (url.isEmpty || !seen.add(url)) continue;
      queue.add(url);
      if (queue.length >= limit) break;
    }
    var index = 0;
    Future<void> worker() async {
      while (index < queue.length) {
        final url = queue[index++];
        if (memoryHit(url) != null) continue;
        final disk = await readDisk(url);
        // TTL 内旧图直接用不联网；过期才后台刷新替换。
        if (disk != null && await isFreshOnDisk(url)) continue;
        await fetch(url, store: true);
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
  }

  /// 清空头像缓存（数据管理清缓存时一并清，内存+磁盘）。
  Future<void> clear() async {
    clearMemory();
    final dir = _dir;
    if (dir == null) return;
    try {
      final directory = Directory(dir);
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {}
  }
}
