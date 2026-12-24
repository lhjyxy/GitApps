// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 自研多线程分片下载引擎。
///
/// 基于 dart:io HttpClient：Range 分片并行 + 断点续传（身份校验）+
/// 失败退避重试 + 多地址（镜像→直连/换镜像）回退 + 取消令牌，零新依赖。
/// 安全口径：文件名 basename 白名单净化防路径穿越；续传元数据
/// （URL/总大小/ETag/Last-Modified/分片规划）落盘，不一致作废重下；
/// Content-Range 严格校验，Range 被忽略返回 200 时不拼接；
/// 镜像 HTML 错误页不当成功（APK 校验 zip 头 PK）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

class DownloadException implements Exception {
  DownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 用户取消下载（与失败区分，UI 不当错误弹窗）。
class DownloadCancelledException extends DownloadException {
  DownloadCancelledException() : super('已取消下载');
}

/// 下载取消令牌：state.cancelDownload() 调 [cancel]，引擎立即断开
/// 所有在途连接并中止重试/切线路，已下分片保留可续传。
class DownloadCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List.of(_listeners)) {
      try {
        listener();
      } catch (_) {}
    }
    _listeners.clear();
  }

  void _addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void _removeListener(void Function() listener) => _listeners.remove(listener);

  void throwIfCancelled() {
    if (_cancelled) throw DownloadCancelledException();
  }
}

/// segments 为各分片完成比例 0~1（单连接时单元素），供分片小条显示。
typedef DownloadProgress = void Function(
  int downloaded,
  int total,
  int speedBps,
  String status, [
  List<double> segments,
]);

/// 文件名净化：只取 basename，白名单字符（字母/数字/CJK 与 ._-+()[]），
/// 其余替换为 _；拒绝 . / .. / 空名与 .part/.meta 等引擎保留后缀，
/// 长度封顶保留扩展名。防 ../ 穿越与绝对路径落盘。
String safeDownloadFileName(String raw) {
  var name = raw.trim().replaceAll('\\', '/');
  name = name.split('/').last;
  // 去掉 URL 查询/锚点残留与控制字符。
  name = name.split('?').first.split('#').first;
  try {
    name = Uri.decodeComponent(name);
  } catch (_) {}
  name = name.replaceAll(RegExp(r'[^A-Za-z0-9\u4e00-\u9fff._\-+()\[\] ]'), '_');
  name = name.replaceAll(RegExp(r'\.{2,}'), '.');
  name = name
      .trim()
      .replaceAll(RegExp(r'^[. ]+'), '')
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') return 'download.bin';
  final lower = name.toLowerCase();
  if (lower.endsWith('.part') ||
      lower.endsWith('.meta.json') ||
      RegExp(r'\.part\d+$').hasMatch(lower)) {
    name = '${name}_file';
  }
  if (name.length > 180) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 12 ? name.substring(dot) : '';
    name = '${name.substring(0, 180 - ext.length)}$ext';
  }
  return name;
}

/// 分片规划：把 [total] 字节切成至多 [connections] 段 [start, end]（含端点）。
List<({int start, int end})> planSegments(int total, int connections) {
  if (total <= 0) return const [];
  final count = math.min(connections.clamp(1, 32), total);
  final size = (total + count - 1) ~/ count;
  return [
    for (var start = 0; start < total; start += size)
      (start: start, end: math.min(start + size, total) - 1),
  ];
}

/// 退避间隔：第 attempt 次重试（1 起）等 1s/2s/4s/8s（封顶）。
Duration backoffDelay(int attempt) =>
    Duration(seconds: math.min(1 << (attempt - 1), 8));

/// 错误人话化：不把 SocketException 原文甩给用户。
String humanizeDownloadError(Object e) {
  if (e is DownloadException) return e.message;
  final text = '$e';
  if (e is SocketException || text.contains('SocketException')) {
    if (text.contains('Connection refused')) {
      return '连接被拒绝，下载服务器暂时连不上，已自动重试仍失败，可换镜像或稍后再试';
    }
    if (text.contains('Failed host lookup')) {
      return '域名解析失败，请检查网络或换镜像后重试';
    }
    return '网络连接中断，已保留进度，再次下载会断点续传';
  }
  if (e is TimeoutException || text.contains('TimeoutException')) {
    return '连接超时，已保留进度，再次下载会断点续传';
  }
  if (e is HandshakeException || text.contains('HandshakeException')) {
    return '安全连接建立失败，可换镜像或稍后再试';
  }
  if (e is HttpException) return '下载连接异常，已保留进度，可重试续传';
  if (e is FileSystemException) return '写入文件失败，请检查存储空间后重试';
  return '下载失败，已保留进度，可重试续传';
}

/// 纯 Dart SHA-256（零依赖），供 Release asset digest 校验。
/// 输入任意字节流分块喂入，[hexDigest] 取结果。
class Sha256 {
  static const _k = <int>[
    0x428a2f98,
    0x71374491,
    0xb5c0fbcf,
    0xe9b5dba5,
    0x3956c25b,
    0x59f111f1,
    0x923f82a4,
    0xab1c5ed5,
    0xd807aa98,
    0x12835b01,
    0x243185be,
    0x550c7dc3,
    0x72be5d74,
    0x80deb1fe,
    0x9bdc06a7,
    0xc19bf174,
    0xe49b69c1,
    0xefbe4786,
    0x0fc19dc6,
    0x240ca1cc,
    0x2de92c6f,
    0x4a7484aa,
    0x5cb0a9dc,
    0x76f988da,
    0x983e5152,
    0xa831c66d,
    0xb00327c8,
    0xbf597fc7,
    0xc6e00bf3,
    0xd5a79147,
    0x06ca6351,
    0x14292967,
    0x27b70a85,
    0x2e1b2138,
    0x4d2c6dfc,
    0x53380d13,
    0x650a7354,
    0x766a0abb,
    0x81c2c92e,
    0x92722c85,
    0xa2bfe8a1,
    0xa81a664b,
    0xc24b8b70,
    0xc76c51a3,
    0xd192e819,
    0xd6990624,
    0xf40e3585,
    0x106aa070,
    0x19a4c116,
    0x1e376c08,
    0x2748774c,
    0x34b0bcb5,
    0x391c0cb3,
    0x4ed8aa4a,
    0x5b9cca4f,
    0x682e6ff3,
    0x748f82ee,
    0x78a5636f,
    0x84c87814,
    0x8cc70208,
    0x90befffa,
    0xa4506ceb,
    0xbef9a3f7,
    0xc67178f2,
  ];
  final _h = <int>[
    0x6a09e667,
    0xbb67ae85,
    0x3c6ef372,
    0xa54ff53a,
    0x510e527f,
    0x9b05688c,
    0x1f83d9ab,
    0x5be0cd19,
  ];
  final _buffer = <int>[];
  int _length = 0;

  static int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

  void add(List<int> data) {
    _length += data.length;
    _buffer.addAll(data);
    while (_buffer.length >= 64) {
      _block(_buffer.sublist(0, 64));
      _buffer.removeRange(0, 64);
    }
  }

  void _block(List<int> block) {
    final w = List<int>.filled(64, 0);
    for (var i = 0; i < 16; i++) {
      w[i] =
          (block[i * 4] << 24) |
          (block[i * 4 + 1] << 16) |
          (block[i * 4 + 2] << 8) |
          block[i * 4 + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }
    var [a, b, c, d, e, f, g, h] = _h;
    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final t1 = (h + s1 + ch + _k[i] + w[i]) & 0xffffffff;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xffffffff;
      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    final out = [a, b, c, d, e, f, g, h];
    for (var i = 0; i < 8; i++) {
      _h[i] = (_h[i] + out[i]) & 0xffffffff;
    }
  }

  String hexDigest() {
    final bitLength = _length * 8;
    final padding = <int>[0x80];
    while ((_length + padding.length) % 64 != 56) {
      padding.add(0);
    }
    for (var i = 7; i >= 0; i--) {
      padding.add((bitLength >> (i * 8)) & 0xff);
    }
    // 完成填充（调用后不应再 add / 重复取摘要）。
    final tail = [..._buffer, ...padding];
    for (var i = 0; i < tail.length; i += 64) {
      _block(tail.sublist(i, i + 64));
    }
    return _h.map((v) => v.toRadixString(16).padLeft(8, '0')).join();
  }
}

Future<String> sha256HexOfFile(File file) async {
  final sha = Sha256();
  await for (final chunk in file.openRead()) {
    sha.add(chunk);
  }
  return sha.hexDigest();
}

/// APK 是 zip：头两字节必须 PK。HTML 错误页/截断文件在此拦截。
Future<bool> hasZipHeader(File file) async {
  try {
    final raf = await file.open();
    try {
      final head = await raf.read(4);
      return head.length >= 2 && head[0] == 0x50 && head[1] == 0x4b;
    } finally {
      await raf.close();
    }
  } catch (_) {
    return false;
  }
}

bool hasZipHeaderSync(File file) {
  try {
    final raf = file.openSync();
    try {
      final head = raf.readSync(4);
      return head.length >= 2 && head[0] == 0x50 && head[1] == 0x4b;
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

class _RangeIgnored implements Exception {}

class _Probe {
  const _Probe({
    required this.total,
    required this.rangeSupported,
    this.etag = '',
    this.lastModified = '',
    this.contentType = '',
  });
  final int total;
  final bool rangeSupported;
  final String etag;
  final String lastModified;
  final String contentType;
}

class DownloadEngine {
  DownloadEngine({HttpClient Function()? clientFactory, this.userAgent = ''})
    : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;
  final String userAgent;

  static const defaultConnections = 4;
  static const segmentThreshold = 4 * 1024 * 1024;
  static const maxAttempts = 4; // 首试 + 3 次退避重试

  /// 正文停滞超时：两次数据间隔超过此时长判定假死并重试。
  static const idleTimeout = Duration(seconds: 30);

  final Set<HttpClient> _activeClients = {};
  DownloadCancelToken? _token;

  HttpClient _newClient() {
    final client = _clientFactory()
      ..connectionTimeout = const Duration(seconds: 15)
      ..userAgent = userAgent.isEmpty ? null : userAgent
      ..maxConnectionsPerHost = 34;
    _activeClients.add(client);
    return client;
  }

  void _closeClient(HttpClient client) {
    _activeClients.remove(client);
    client.close(force: true);
  }

  void _closeAllClients() {
    for (final client in List.of(_activeClients)) {
      client.close(force: true);
    }
    _activeClients.clear();
  }

  /// 依次尝试 [urls]（如 镜像→其他镜像→直连）。
  /// 续传身份绑定具体 URL：换线路时旧分片作废重下，绝不跨源拼接。
  Future<File> download(
    List<String> urls,
    File dest, {
    int expectedSize = 0,
    int connections = defaultConnections,
    DownloadCancelToken? cancelToken,
    required DownloadProgress onProgress,
  }) async {
    _token = cancelToken;
    void onCancel() => _closeAllClients();
    cancelToken?._addListener(onCancel);
    try {
      await dest.parent.create(recursive: true);
      Object? lastError;
      for (var i = 0; i < urls.length; i++) {
        cancelToken?.throwIfCancelled();
        final uri = Uri.tryParse(urls[i]);
        if (uri == null ||
            (uri.scheme != 'https' && uri.scheme != 'http') ||
            uri.host.isEmpty) {
          lastError = DownloadException('下载地址不合法，已跳过该线路');
          continue;
        }
        try {
          return await _downloadFrom(
            urls[i],
            dest,
            expectedSize: expectedSize,
            onProgress: onProgress,
            connections: connections.clamp(1, 32),
            status: i == 0 ? '下载中' : '已切换线路重试',
          );
        } on DownloadCancelledException {
          rethrow;
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw DownloadCancelledException();
          }
          lastError = e;
          if (i + 1 < urls.length) {
            onProgress(0, expectedSize, 0, '线路失败，切换下一条…');
          }
        }
      }
      throw DownloadException(humanizeDownloadError(lastError ?? 'unknown'));
    } finally {
      cancelToken?._removeListener(onCancel);
      _closeAllClients();
      _token = null;
    }
  }

  Future<File> _downloadFrom(
    String url,
    File dest, {
    required int expectedSize,
    required DownloadProgress onProgress,
    required int connections,
    required String status,
  }) async {
    final probe = await _probe(url);
    final isApk = dest.path.toLowerCase().endsWith('.apk');
    if (isApk && probe.contentType.contains('text/html')) {
      throw DownloadException('该线路返回的是网页而非安装包（镜像错误页），已换线路');
    }
    if (expectedSize > 0 && probe.total > 0 && probe.total != expectedSize) {
      throw DownloadException('该线路文件大小对不上（${probe.total}/$expectedSize），已换线路');
    }
    final total = probe.total > 0 ? probe.total : expectedSize;
    final effective = connections.clamp(1, 32);
    final bySize = total ~/ (1024 * 1024);
    final actual = bySize < effective ? (bySize < 1 ? 1 : bySize) : effective;
    final segmented =
        probe.rangeSupported && total >= segmentThreshold && actual > 1;
    final segments = segmented
        ? planSegments(total, actual)
        : [(start: 0, end: total - 1)];
    await _prepareResume(dest, url, total, probe, segments);
    final tracker = _ProgressTracker(
      onProgress,
      total,
      segmented
          ? '$status · $actual 连接'
          : probe.rangeSupported
          ? '$status · 单连接'
          : '$status · 单连接（服务器不支持分片）',
    );
    if (segmented) {
      try {
        await _segmented(url, dest, total, segments, tracker);
      } on _RangeIgnored {
        // 分片中途 Range 被忽略（返回 200）：不拼接，整段单连接重下。
        await _discardParts(dest);
        await _writeMeta(dest, url, total, probe, [(start: 0, end: total - 1)]);
        await _single(url, dest, total, tracker);
      }
    } else {
      await _single(url, dest, total, tracker);
    }
    final length = await dest.length();
    if (total > 0 && length != total) {
      throw DownloadException('下载文件大小对不上（$length/$total），已保留进度可重试');
    }
    if (isApk && !await hasZipHeader(dest)) {
      await dest.delete().catchError((_) => dest);
      await _deleteMeta(dest);
      throw DownloadException('下载到的不是有效的安装包（可能是镜像错误页），已删除，请换线路重试');
    }
    await _deleteMeta(dest);
    tracker.emit(length, force: true);
    return dest;
  }

  // ---- 续传身份元数据 ----
  File _metaFile(File dest) => File('${dest.path}.meta.json');

  Future<void> _writeMeta(
    File dest,
    String url,
    int total,
    _Probe probe,
    List<({int start, int end})> segments,
  ) async {
    final meta = {
      'v': 1,
      'url': url,
      'total': total,
      'etag': probe.etag,
      'lastModified': probe.lastModified,
      'segments': [
        for (final s in segments) [s.start, s.end],
      ],
    };
    final tmp = File(
      '${dest.path}.meta.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await tmp.writeAsString(jsonEncode(meta), flush: true);
    await tmp.rename(_metaFile(dest).path);
  }

  Future<void> _deleteMeta(File dest) async {
    final meta = _metaFile(dest);
    if (await meta.exists()) await meta.delete();
  }

  /// 删除 dest 的全部续传分片（.part 与 .partN），不动 dest 本身。
  Future<void> _discardParts(File dest) async {
    final parent = dest.parent;
    if (!await parent.exists()) return;
    final prefix = '${dest.path}.part';
    await for (final entity in parent.list()) {
      if (entity is File &&
          (entity.path == prefix ||
              RegExp('^${RegExp.escape(prefix)}\\d+\$')
                  .hasMatch(entity.path))) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }

  /// 续传身份校验：元数据与本次 URL/总大小/ETag/Last-Modified/分片规划
  /// 任一不一致（或无元数据却有旧分片、总大小未知）→ 旧分片作废重下。
  Future<void> _prepareResume(
    File dest,
    String url,
    int total,
    _Probe probe,
    List<({int start, int end})> segments,
  ) async {
    var reusable = false;
    if (total > 0) {
      try {
        final metaFile = _metaFile(dest);
        if (await metaFile.exists()) {
          final decoded = jsonDecode(await metaFile.readAsString());
          if (decoded is Map) {
            final savedSegments = decoded['segments'];
            reusable =
                decoded['url'] == url &&
                decoded['total'] == total &&
                (decoded['etag'] ?? '') == probe.etag &&
                (decoded['lastModified'] ?? '') == probe.lastModified &&
                savedSegments is List &&
                savedSegments.length == segments.length &&
                [
                  for (var i = 0; i < segments.length; i++)
                    savedSegments[i] is List &&
                        (savedSegments[i] as List).length == 2 &&
                        savedSegments[i][0] == segments[i].start &&
                        savedSegments[i][1] == segments[i].end,
                ].every((ok) => ok);
          }
        }
      } catch (_) {
        reusable = false;
      }
    }
    if (!reusable) await _discardParts(dest);
    await _writeMeta(dest, url, total, probe, segments);
  }

  /// Range 探针：bytes=0-0，206 且 Content-Range 合法才算支持分片。
  /// 只读响应头即强制关闭连接，绝不 drain 全量文件。
  Future<_Probe> _probe(String url) async {
    _token?.throwIfCancelled();
    final client = _newClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      final status = response.statusCode;
      final contentType =
          response.headers.contentType?.mimeType.toLowerCase() ?? '';
      final etag = response.headers.value(HttpHeaders.etagHeader) ?? '';
      final lastModified =
          response.headers.value(HttpHeaders.lastModifiedHeader) ?? '';
      var total = 0;
      var supported = false;
      if (status == 206) {
        final range = _parseContentRange(
          response.headers.value('content-range'),
        );
        if (range != null && range.start == 0 && range.total > 0) {
          total = range.total;
          supported = true;
        }
      } else if (status == 200 && response.contentLength > 0) {
        total = response.contentLength;
      }
      // 拿到头立即关连接，不读正文（探针忽略 Range 时防全量下载）。
      _closeClient(client);
      if (status >= 400) {
        throw DownloadException(
          status == 404
              ? '下载地址不存在（HTTP 404），可能版本已更新'
              : '下载服务器返回 HTTP $status，可换镜像重试',
        );
      }
      return _Probe(
        total: total,
        rangeSupported: supported,
        etag: etag,
        lastModified: lastModified,
        contentType: contentType,
      );
    } finally {
      _closeClient(client);
    }
  }

  ({int start, int end, int total})? _parseContentRange(String? header) {
    if (header == null) return null;
    final m = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$')
        .firstMatch(header.trim());
    if (m == null) return null;
    final start = int.tryParse(m.group(1)!);
    final end = int.tryParse(m.group(2)!);
    final total = m.group(3) == '*' ? 0 : int.tryParse(m.group(3)!);
    if (start == null || end == null || total == null || end < start) {
      return null;
    }
    return (start: start, end: end, total: total);
  }

  Future<void> _segmented(
    String url,
    File dest,
    int total,
    List<({int start, int end})> segments,
    _ProgressTracker tracker,
  ) async {
    final parts = [
      for (var i = 0; i < segments.length; i++) File('${dest.path}.part$i'),
    ];
    final received = List<int>.filled(segments.length, 0);
    for (var i = 0; i < segments.length; i++) {
      final want = segments[i].end - segments[i].start + 1;
      if (await parts[i].exists()) {
        final len = await parts[i].length();
        if (len > want) {
          await parts[i].delete();
        } else {
          received[i] = len;
        }
      }
    }
    var downloaded = received.fold(0, (a, b) => a + b);
    List<double> fractions() => [
      for (var i = 0; i < segments.length; i++)
        (received[i] / (segments[i].end - segments[i].start + 1)).clamp(
          0.0,
          1.0,
        ),
    ];
    tracker.segments = fractions;
    tracker.emit(downloaded, force: true);
    // 任一分片最终失败 → 取消其余分片（关连接），等全部收尾再抛错，
    // 避免其余分片继续写文件与合并/清理竞态。
    var failed = false;
    var rangeIgnored = false;
    Future<void> runSegment(int i) async {
      try {
        await _segmentWithRetry(url, segments[i], total, parts[i], (n) {
          downloaded += n - received[i];
          received[i] = n;
          tracker.emit(downloaded);
        }, () => failed);
      } catch (e) {
        if (e is _RangeIgnored) rangeIgnored = true;
        if (!failed) {
          failed = true;
          _closeAllClients();
        }
        rethrow;
      }
    }

    try {
      await Future.wait([
        for (var i = 0; i < segments.length; i++) runSegment(i),
      ]);
    } catch (_) {
      if (rangeIgnored) throw _RangeIgnored();
      rethrow;
    }
    // 合并分片 → .part → dest，合并成功才删分片。
    final merged = File('${dest.path}.part');
    final sink = merged.openWrite();
    try {
      for (final part in parts) {
        await sink.addStream(part.openRead());
      }
    } finally {
      await sink.close();
    }
    if (await merged.length() != total) {
      throw DownloadException('分片合并后大小对不上，已保留分片可重试');
    }
    if (await dest.exists()) await dest.delete();
    await merged.rename(dest.path);
    for (final part in parts) {
      if (await part.exists()) await part.delete();
    }
  }

  Future<void> _segmentWithRetry(
    String url,
    ({int start, int end}) segment,
    int total,
    File part,
    void Function(int received) onReceived,
    bool Function() siblingFailed,
  ) async {
    final want = segment.end - segment.start + 1;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      _token?.throwIfCancelled();
      if (siblingFailed()) throw const HttpException('segment aborted');
      try {
        await _fetchRange(url, segment, total, part, onReceived);
        if (await part.length() == want) return;
        throw const HttpException('segment incomplete');
      } on _RangeIgnored {
        rethrow;
      } on DownloadCancelledException {
        rethrow;
      } catch (e) {
        if (siblingFailed()) rethrow;
        lastError = e;
        if (attempt < maxAttempts) await _delay(backoffDelay(attempt));
      }
    }
    throw lastError ?? const HttpException('segment failed');
  }

  Future<void> _delay(Duration duration) async {
    final end = DateTime.now().add(duration);
    while (DateTime.now().isBefore(end)) {
      _token?.throwIfCancelled();
      final remain = end.difference(DateTime.now());
      await Future<void>.delayed(
        remain < const Duration(milliseconds: 200)
            ? remain
            : const Duration(milliseconds: 200),
      );
    }
  }

  Future<void> _fetchRange(
    String url,
    ({int start, int end}) segment,
    int total,
    File part,
    void Function(int received) onReceived,
  ) async {
    final want = segment.end - segment.start + 1;
    var have = await part.exists() ? await part.length() : 0;
    if (have > want) {
      await part.delete();
      have = 0;
    }
    if (have == want) {
      onReceived(have);
      return;
    }
    final client = _newClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=${segment.start + have}-${segment.end}',
      );
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode == 200) {
        // Range 被忽略：整文件正文绝不拼进分片，交上层整段重下。
        _closeClient(client);
        throw _RangeIgnored();
      }
      if (response.statusCode != 206) {
        _closeClient(client);
        throw HttpException('range not honored: ${response.statusCode}');
      }
      final range = _parseContentRange(response.headers.value('content-range'));
      if (range == null ||
          range.start != segment.start + have ||
          range.end != segment.end ||
          (range.total > 0 && range.total != total)) {
        _closeClient(client);
        throw const HttpException('content-range mismatch');
      }
      final sink = part.openWrite(mode: FileMode.append);
      try {
        await for (final chunk in response.timeout(idleTimeout)) {
          _token?.throwIfCancelled();
          if (have + chunk.length > want) {
            // 超长正文：分片已污染，删掉重试，绝不永久卡死/拼接。
            await sink.close();
            if (await part.exists()) await part.delete();
            onReceived(0);
            throw const HttpException('segment overlong');
          }
          sink.add(chunk);
          have += chunk.length;
          onReceived(have);
        }
      } finally {
        await sink.close().catchError((_) {});
      }
    } finally {
      _closeClient(client);
    }
  }

  /// 单连接下载（不支持 Range 或小文件）：.part 续传，退避重试。
  Future<void> _single(
    String url,
    File dest,
    int total,
    _ProgressTracker tracker,
  ) async {
    final part = File('${dest.path}.part');
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      _token?.throwIfCancelled();
      try {
        await _fetchSingle(url, part, total, tracker);
        final len = await part.exists() ? await part.length() : 0;
        if (total <= 0 ? len > 0 : len == total) {
          if (await dest.exists()) await dest.delete();
          await part.rename(dest.path);
          return;
        }
        if (total > 0 && len > total) await part.delete();
        throw const HttpException('incomplete');
      } on DownloadCancelledException {
        rethrow;
      } catch (e) {
        lastError = e;
        if (attempt < maxAttempts) await _delay(backoffDelay(attempt));
      }
    }
    throw lastError ?? const HttpException('download failed');
  }

  Future<void> _fetchSingle(
    String url,
    File part,
    int total,
    _ProgressTracker tracker,
  ) async {
    var have = await part.exists() ? await part.length() : 0;
    if (total > 0 && have > total) {
      // 超长 .part（旧拼接损坏）作废重下，不永久卡死。
      await part.delete();
      have = 0;
    }
    if (total > 0 && have == total) {
      tracker.emit(have, force: true);
      return;
    }
    final client = _newClient();
    try {
      final request = await client.getUrl(Uri.parse(url));
      if (have > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      if (response.statusCode == 416) {
        _closeClient(client);
        if (total > 0 && have == total) return; // 已下完
        // 范围不满足且未下完：旧分片身份不可信，作废后重试整段。
        if (await part.exists()) await part.delete();
        throw const HttpException('range not satisfiable, restart');
      }
      if (response.statusCode < 200 || response.statusCode > 299) {
        _closeClient(client);
        throw DownloadException('下载服务器返回 HTTP ${response.statusCode}，可换镜像重试');
      }
      var append = false;
      if (have > 0 && response.statusCode == 206) {
        final range = _parseContentRange(
          response.headers.value('content-range'),
        );
        if (range == null ||
            range.start != have ||
            (total > 0 && range.total > 0 && range.total != total) ||
            (total > 0 && range.end != total - 1)) {
          _closeClient(client);
          throw const HttpException('content-range mismatch');
        }
        append = true;
      }
      // 200（Range 被忽略）：截断从头写整段，绝不拼接。
      if (!append) have = 0;
      final sink = part.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      try {
        await for (final chunk in response.timeout(idleTimeout)) {
          _token?.throwIfCancelled();
          if (total > 0 && have + chunk.length > total) {
            await sink.close();
            if (await part.exists()) await part.delete();
            throw const HttpException('download overlong');
          }
          sink.add(chunk);
          have += chunk.length;
          tracker.emit(have);
        }
      } finally {
        await sink.close().catchError((_) {});
      }
    } finally {
      _closeClient(client);
    }
  }
}

class _ProgressTracker {
  _ProgressTracker(this._onProgress, this.total, this.status);

  final DownloadProgress _onProgress;
  final int total;
  final String status;
  final _watch = Stopwatch()..start();
  int _lastBytes = 0;
  int _lastMs = 0;
  int _speed = 0;

  /// 分片比例提供者（分片下载时注入，单连接为 null）。
  List<double> Function()? segments;

  void emit(int downloaded, {bool force = false}) {
    final ms = _watch.elapsedMilliseconds;
    if (!force && ms - _lastMs < 200) return;
    if (ms > _lastMs) {
      final instant = ((downloaded - _lastBytes) * 1000) ~/ (ms - _lastMs);
      _speed = _speed == 0 ? instant : (_speed * 2 + instant) ~/ 3;
    }
    _lastBytes = downloaded;
    _lastMs = ms;
    _onProgress(
      downloaded,
      total,
      _speed < 0 ? 0 : _speed,
      status,
      segments?.call() ??
          [total > 0 ? (downloaded / total).clamp(0.0, 1.0) : 0.0],
    );
  }
}
