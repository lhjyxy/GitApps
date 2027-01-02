// 仓库作者头像真加载：内存+磁盘缓存，统一缓存键跨列表/详情复用。
// 不假头像：加载中骨架、失败 glyph（UI 层），此处只给真字节或 null。
import 'dart:io';
import 'dart:typed_data';

/// 头像地址：优先 API owner.avatar_url；缺失用官方
/// github.com/owner.png（重定向官方头像，非 identicon）。
String avatarUrlFor(String owner, String? apiAvatarUrl) {
  final api = (apiAvatarUrl ?? '').trim();
  if (api.startsWith('https://')) return api;
  final o = owner.trim();
  if (o.isEmpty) return '';
  return 'https://github.com/${Uri.encodeComponent(o)}.png?size=160';
}

/// 缓存键：owner 归一（同作者跨界面同键）。
String avatarCacheKey(String owner) =>
    owner.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9-]'), '-');

class AvatarCache {
  AvatarCache._();
  static final instance = AvatarCache._();
  final _memory = <String, Uint8List>{};
  final _inflight = <String, Future<Uint8List?>>{};

  Uint8List? memoryHit(String owner) => _memory[avatarCacheKey(owner)];

  Directory get _dir {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    return Directory('$base\\GitApps\\avatar-cache');
  }

  Future<Uint8List?> load(String owner, String? apiAvatarUrl) {
    final key = avatarCacheKey(owner);
    if (key.isEmpty) return Future.value(null);
    final hit = _memory[key];
    if (hit != null) return Future.value(hit);
    return _inflight.putIfAbsent(key, () async {
      try {
        final file = File('${_dir.path}\\$key.img');
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (bytes.length > 64) {
            _memory[key] = bytes;
            return bytes;
          }
        }
        final url = avatarUrlFor(owner, apiAvatarUrl);
        if (url.isEmpty) return null;
        final client = HttpClient()
          ..connectionTimeout = const Duration(seconds: 8);
        try {
          final req = await client.getUrl(Uri.parse(url));
          req.headers.set('User-Agent', 'GitApps-Windows');
          final resp = await req.close();
          if (resp.statusCode != 200) {
            await resp.drain<void>();
            return null;
          }
          final chunks = <int>[];
          await for (final c in resp) {
            chunks.addAll(c);
            if (chunks.length > 2 * 1024 * 1024) return null;
          }
          final bytes = Uint8List.fromList(chunks);
          // 只认真图片魔数，HTML 错误页不缓存不冒充头像。
          if (!isImageBytes(bytes)) return null;
          _memory[key] = bytes;
          try {
            await _dir.create(recursive: true);
            await file.writeAsBytes(bytes, flush: true);
          } catch (_) {}
          return bytes;
        } finally {
          client.close(force: true);
        }
      } catch (_) {
        return null;
      } finally {
        _inflight.remove(key);
      }
    });
  }
}

/// PNG/JPEG/GIF/WebP 魔数判定。
bool isImageBytes(List<int> b) {
  if (b.length < 12) return false;
  final png = b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47;
  final jpg = b[0] == 0xFF && b[1] == 0xD8;
  final gif = b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46;
  final webp =
      b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
      b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50;
  return png || jpg || gif || webp;
}
