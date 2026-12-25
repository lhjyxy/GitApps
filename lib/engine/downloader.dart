// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 自研多线程分片下载引擎。
///
/// 基于 dart:io HttpClient：Range 分片并行 + 断点续传（身份校验）+
/// 失败退避重试 + 多地址（镜像→直连/换镜像）回退 + 取消令牌，零新依赖。
/// 安全口径：文件名 basename 白名单净化防路径穿越；续传元数据
/// （URL/总大小/ETag/Last-Modified/分片规划）落盘，不一致作废重下；
/// Content-Range 严格校验，Range 被忽略返回 200 时不拼接；
/// 镜像 HTML 错误页不当成功（IPA 校验 zip 头 PK）。
library;

import 'l10n.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

class DownloadException implements Exception {
  DownloadException(
    this.message, {
    this.connectionFailure = false,
    this.transient = false,
  });
  final String message;

  /// 瞬时失败（HTTP 429/5xx）：本线路退避重试可能恢复，
  /// 不当确定性失败立即放弃（与探针 502/503/504 口径一致）。
  final bool transient;

  /// 是否为连接类失败（被拒绝/解析/握手/超时/中断）：UI 据此在
  /// 未启用镜像时提供「镜像重试」一键恢复，不靠文案匹配猜。
  final bool connectionFailure;
  @override
  String toString() => message;
}

/// 用户取消下载（与失败区分，UI 不当错误弹窗）。
class DownloadCancelledException extends DownloadException {
  DownloadCancelledException() : super(tr('已取消下载', 'Download canceled'));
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
/// 按 UTF-8 字节截断到 ≤200 并保留扩展名（旧实现按字符数
/// 180 封顶，180 个 CJK 字符是 540 字节，超文件系统 255
/// 字节上限落盘直接失败；200 字节给 .partN/.meta.json
/// 等引擎后缀留足余量）。防 ../ 穿越与绝对路径落盘。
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
  if (utf8.encode(name).length > 200) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 12 ? name.substring(dot) : '';
    final stem = ext.isEmpty ? name : name.substring(0, dot);
    // 主干按 rune 逐个装进字节预算，绝不切碎多字节字符。
    final budget = 200 - utf8.encode(ext).length;
    final buf = StringBuffer();
    var used = 0;
    for (final rune in stem.runes) {
      final ch = String.fromCharCode(rune);
      final bytes = utf8.encode(ch).length;
      if (used + bytes > budget) break;
      buf.write(ch);
      used += bytes;
    }
    final trimmedStem = buf.toString().replaceAll(RegExp(r'[. ]+$'), '');
    name = '${trimmedStem.isEmpty ? 'download' : trimmedStem}$ext';
  }
  return name;
}

/// 分片规划：把 [total] 字节切成至多 [connections] 段 [start, end]（含端点）。
List<({int start, int end})> planSegments(int total, int connections) {
  if (total <= 0) return const [];
  final count = math.min(
    connections.clamp(1, DownloadEngine.maxConnections),
    total,
  );
  final size = (total + count - 1) ~/ count;
  return [
    for (var start = 0; start < total; start += size)
      (start: start, end: math.min(start + size, total) - 1),
  ];
}

/// 动态小块规划（尾部优化，lhj 2026-12-25「下到最后一点
/// 还是会等半天」）：不再把文件静态等分成连接数段——旧规划
/// 下 32MB/32 连接每段 1MB，最后一条慢连接拖着整段 1MB，
/// 其余 31 条连接全部空等，进度卡在 9x% 半天不动。改为
/// 切成至多连接数×8 个小块（每块至少 minSegmentBytes，
/// 总块数封顶 512 防分片文件过多），连接组成工作队列谁
/// 先下完谁领下一块：快慢连接自动均衡，尾部最多只剩一
/// 小块（32MB 包尾块 256KB）在下。块规划只由总大小与
/// 连接数决定，断点续传/跨源续传身份口径不变。
List<({int start, int end})> planChunks(int total, int connections) {
  if (total <= 0) return const [];
  final conn = connections.clamp(1, DownloadEngine.maxConnections);
  var chunkBytes = (total + conn * 8 - 1) ~/ (conn * 8);
  if (chunkBytes < DownloadEngine.minSegmentBytes) {
    chunkBytes = DownloadEngine.minSegmentBytes;
  }
  var count = (total + chunkBytes - 1) ~/ chunkBytes;
  if (count > 512) {
    count = 512;
    chunkBytes = (total + count - 1) ~/ count;
  }
  return [
    for (var start = 0; start < total; start += chunkBytes)
      (start: start, end: math.min(start + chunkBytes, total) - 1),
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
      return tr(
        '连接被拒绝，下载服务器暂时连不上，可换镜像或稍后再试',
        'The connection was refused. The download server is temporarily unavailable. You can retry via a mirror or try again later.',
      );
    }
    if (text.contains('Failed host lookup')) {
      return tr(
        '域名解析失败，请检查网络或换镜像后重试',
        'Domain name resolution failed, please check the network or change the mirror and try again',
      );
    }
    return tr(
      '网络连接中断，已保留进度，再次下载会断点续传',
      'The network connection was interrupted and the progress has been retained. Downloading again will resume at the breakpoint.',
    );
  }
  if (e is TimeoutException || text.contains('TimeoutException')) {
    return tr(
      '连接超时，已保留进度，再次下载会断点续传',
      'The connection has timed out and the progress has been retained. Downloading again will resume at the breakpoint.',
    );
  }
  if (e is HandshakeException || text.contains('HandshakeException')) {
    return tr(
      '安全连接建立失败，可换镜像或稍后再试',
      'The secure connection failed to be established. You can change the image or try again later.',
    );
  }
  if (e is HttpException)
    return tr(
      '下载连接异常，已保留进度，可重试续传',
      'The download connection is abnormal and the progress has been retained. You can retry to resume the download.',
    );
  if (e is FileSystemException)
    return tr(
      '写入文件失败，请检查存储空间后重试',
      'Failed to write the file, please check the storage space and try again',
    );
  return tr(
    '下载失败，已保留进度，可重试续传',
    'Download failed, progress has been retained, you can try again to resume the download',
  );
}

/// 该错误在本线路内重试也不会好（连接被拒绝/域名解析失败/握手失败/
/// HTTP 确定性状态/文件身份不符）：立即放弃本线路切下一条，
/// 不再每条线路白等 1+2+4 秒退避（8 镜像+直连时可拖近一分钟）。
/// 连接重置/停滞超时/5xx 等瞬时错误仍走退避重试。
bool isFatalLineError(Object e) {
  if (e is DownloadCancelledException) return false;
  if (e is DownloadException) return !e.transient;
  if (e is HandshakeException) return true;
  final text = '$e';
  if (e is SocketException || text.contains('SocketException')) {
    return text.contains('Connection refused') ||
        text.contains('Failed host lookup');
  }
  if (e is HttpException) {
    final m = RegExp(r'(?:range not honored:|HTTP )\s*(\d{3})')
        .firstMatch(text);
    if (m != null) {
      final status = int.parse(m.group(1)!);
      // 403/408/416/429 多为并发限流、签名过期或 Range
      // 兼容问题：探针已证明文件存在时，一块被拒不等于
      // 整线死亡。降并发回队尾重试，见 _segmented。
      if (status == 403 || status == 408 || status == 416 || status == 429) {
        return false;
      }
      return status < 500; // 其余 4xx 确定性失败；5xx 瞬时可重试
    }
  }
  return false;
}

/// 是否并发限流/Range 兼容类拒绝（403/408/416/429）：
/// 这类错误立刻重试同一块只会继续撞限流，应降并发、
/// 回队尾、稍等再试，而不是判整线死亡或四连重试。
bool isRateLimitLineError(Object e) {
  if (e is! HttpException) return false;
  final m = RegExp(r'(?:range not honored:|HTTP )\s*(\d{3})').firstMatch('$e');
  if (m == null) return false;
  final status = int.parse(m.group(1)!);
  return status == 403 || status == 408 || status == 416 || status == 429;
}

/// 是否连接类失败（供 UI 一键镜像重试判定）。
bool isConnectionFailure(Object e) =>
    (e is DownloadException && e.connectionFailure) ||
    e is SocketException ||
    e is TimeoutException ||
    e is HandshakeException ||
    e is HttpException;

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
  String? _finalDigest;

  static int _rotr(int x, int n) => ((x >> n) | (x << (32 - n))) & 0xffffffff;

  void add(List<int> data) {
    if (_finalDigest != null) {
      throw StateError('Sha256 已取摘要，不能再 add');
    }
    _length += data.length;
    var offset = 0;
    // 先补满上一块的残留（<64 字节），之后整块直接在 data 上
    // 按偏移处理，绝不整表移位：旧实现每 64 字节 removeRange(0,64)
    // 搬移整个 64KB 读缓冲，20MB 包校验 O(n²) 卡死主 isolate
    // （自更新下载完校验时界面假死，lhj 2026-12-24 报告）。
    if (_buffer.isNotEmpty) {
      final take = math.min(64 - _buffer.length, data.length);
      _buffer.addAll(data.sublist(0, take));
      offset = take;
      if (_buffer.length == 64) {
        _block(_buffer, 0);
        _buffer.clear();
      }
    }
    while (data.length - offset >= 64) {
      _block(data, offset);
      offset += 64;
    }
    if (offset < data.length) _buffer.addAll(data.sublist(offset));
  }

  void _block(List<int> block, int offset) {
    final w = List<int>.filled(64, 0);
    for (var i = 0; i < 16; i++) {
      final j = offset + i * 4;
      w[i] =
          (block[j] << 24) |
          (block[j + 1] << 16) |
          (block[j + 2] << 8) |
          block[j + 3];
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
    // 幂等：填充会改动内部状态，重复取摘要必须返回同一结果，
    // 不能二次填充算出错误哈希（digest 校验假失败/假通过）。
    final cached = _finalDigest;
    if (cached != null) return cached;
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
      _block(tail, i);
    }
    return _finalDigest = _h
        .map((v) => v.toRadixString(16).padLeft(8, '0'))
        .join();
  }
}

Future<String> _sha256HexOfPath(String path) async {
  final sha = Sha256();
  await for (final chunk in File(path).openRead()) {
    sha.add(chunk);
  }
  return sha.hexDigest();
}

/// 文件哈希放后台 isolate 算：20MB 包纯 Dart SHA 即使线性也要
/// 数百毫秒，跑主 isolate 会掉帧/假死；校验期间界面保持可动。
Future<String> sha256HexOfFile(File file) =>
    Isolate.run(() => _sha256HexOfPath(file.path));

/// 严格校验文件与 GitHub asset digest（形如 sha256:<64 位 hex>）：
/// digest 为空=无从校验，返回 true（调用方按无 digest 口径处理）；
/// digest 非空但算法未知/格式畸形一律 false（fail-closed，
/// 不把畸形 digest 当校验通过放行安装）。
bool _isSha256Digest(String digest) =>
    RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest.trim().toLowerCase());

Future<bool> matchesSha256Digest(File file, String digest) async {
  final normalized = digest.trim().toLowerCase();
  if (normalized.isEmpty) return true;
  final match = RegExp(r'^sha256:([0-9a-f]{64})$').firstMatch(normalized);
  if (match == null) return false;
  return await sha256HexOfFile(file) == match.group(1);
}

/// IPA 是 zip：头两字节必须 PK。HTML 错误页/截断文件在此拦截。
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

/// 后台 isolate 同步合并分片并同遍算 SHA-256（512KB 大
/// 缓冲）：合并与校验一遍全文件 IO 完成，不再合并复制
/// 一遍、校验再读一遍。返回哈希 hex（wantHash=false 时
/// 返回空串，只合并）。分片缺失/读失败抛错由上层处理，
/// 分片文件本身不动，合并失败可重试。
/// 独立作用域启动合并 isolate：闭包只捕获三个参数，
/// 避免把下载现场（连接/回调）整包塞进 isolate 消息。
Future<String> _mergeInIsolate(
  List<String> partPaths,
  String mergedPath,
  bool wantHash,
) => Isolate.run(() => _mergePartsSync(partPaths, mergedPath, wantHash));

String _mergePartsSync(
  List<String> partPaths,
  String mergedPath,
  bool wantHash,
) {
  final sha = wantHash ? Sha256() : null;
  final out = File(mergedPath).openSync(mode: FileMode.write);
  try {
    final buffer = List<int>.filled(512 * 1024, 0);
    for (final path in partPaths) {
      final input = File(path).openSync();
      try {
        while (true) {
          final read = input.readIntoSync(buffer);
          if (read == 0) break;
          final chunk = read == buffer.length
              ? buffer
              : buffer.sublist(0, read);
          out.writeFromSync(chunk);
          sha?.add(chunk);
        }
      } finally {
        input.closeSync();
      }
    }
    out.flushSync();
  } finally {
    out.closeSync();
  }
  return sha?.hexDigest() ?? '';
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

/// 探针遇镜像网关瞬时错误（502/503/504），值得退避重试本线路。
class _TransientGateway implements Exception {
  const _TransientGateway(this.status);
  final int status;
}

class _Probe {
  const _Probe({
    required this.total,
    required this.rangeSupported,
    this.etag = '',
    this.lastModified = '',
    this.contentType = '',
    this.probeRejected = false,
  });
  final int total;
  final bool rangeSupported;
  final String etag;
  final String lastModified;
  final String contentType;

  /// 探针被拒（403/405/416/501）退单连接真试：此时
  /// contentType 是拒绝页的 html，不能当镜像错误页截杀。
  final bool probeRejected;
}

/// 下载停滞判定（开源参数口径，移动端收紧）：
/// aria2 `--lowest-speed-limit`（低于最低速断开连接）+
/// `--connect-timeout/--timeout`（建连/无数据超时，调优例
/// 5s/10s）；curl `--speed-limit + --speed-time`（持续低于
/// 某速率一段时间才放弃，默认窗口 30s）。GitApps 线路多、
/// 可换镜像，故窗口收紧：开头 5s 零数据换线（lhj 定版），
/// 中途整线 10s 无任何新字节换线，15s 窗口平均低于
/// 16KB/s 视为假活（滴漏保活）同样换线。单分片停滞而
/// 其他分片仍在进数据时不换线，只重开该分片（见 idleTimeout）。
enum DownloadStall { none, zeroByte, noProgress, lowSpeed }

DownloadStall downloadStallVerdict({
  required Duration lineElapsed,
  required bool hasNewData,
  required Duration sinceProgress,
  required Duration speedWindowElapsed,
  required int speedWindowBytes,
  Duration zeroByteTimeout = DownloadEngine.zeroByteSwitchTimeout,
  Duration stallTimeout = DownloadEngine.stallSwitchTimeout,
  Duration lowSpeedWindow = DownloadEngine.lowSpeedWindow,
  int lowestSpeedBps = DownloadEngine.lowestSpeedBps,
}) {
  if (!hasNewData) {
    return lineElapsed >= zeroByteTimeout
        ? DownloadStall.zeroByte
        : DownloadStall.none;
  }
  if (sinceProgress >= stallTimeout) return DownloadStall.noProgress;
  if (speedWindowElapsed >= lowSpeedWindow &&
      speedWindowBytes <
          lowestSpeedBps * speedWindowElapsed.inMilliseconds ~/ 1000) {
    return DownloadStall.lowSpeed;
  }
  return DownloadStall.none;
}

class DownloadEngine {
  DownloadEngine({
    HttpClient Function()? clientFactory,
    this.userAgent = '',
    this.stallSwitchTimeoutOverride,
    this.lowSpeedWindowOverride,
    this.lowestSpeedBpsOverride,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;
  final String userAgent;

  /// 测试可注入更短的停滞窗口；生产一律用下方定版常量。
  final Duration? stallSwitchTimeoutOverride;
  final Duration? lowSpeedWindowOverride;
  final int? lowestSpeedBpsOverride;

  static const maxConnections = 128; // lhj 定版：多线程上限 128
  static const defaultConnections = 32; // lhj 定版：默认 32
  static const segmentThreshold = 4 * 1024 * 1024;

  /// 最小分片（aria2 --min-split-size 口径）：每片至少约
  /// 256KB，32MB 包开满 128 连接、4MB 包自动降到 16，
  /// 小文件不为凑线程数把分片切碎。
  static const minSegmentBytes = 256 * 1024;
  static const maxAttempts = 4; // 首试 + 3 次退避重试

  /// 单分片正文停滞超时（aria2 --timeout 调优口径 10s）：
  /// 该分片 10s 无数据就断开重开；旧值 30s×4 次重试，
  /// 一条线路卡住要拖两分钟才换线（lhj 2026-12-25 报告
  /// 进度条卡住、无法继续换线路）。
  static const idleTimeout = Duration(seconds: 10);

  /// 整线停滞换线：已有数据后 10s 无任何新字节，
  /// 放弃本线路切下一条新线路，不在本线路反复重试。
  static const stallSwitchTimeout = Duration(seconds: 10);

  /// 低速假活窗口（curl --speed-time/aria2
  /// --lowest-speed-limit 口径）：15s 平均低于 16KB/s
  /// 视为线路假活（滴漏字节保活也骗不过），换新线路。
  static const lowSpeedWindow = Duration(seconds: 15);
  static const lowestSpeedBps = 16 * 1024;

  /// 零数据切源时限（lhj 定版）：一条线路开始后 5 秒内没有
  /// 下载到任何新数据（一点都没有，不是 5 秒没下完），立即
  /// 放弃该线路切下一个镜像源；已在下载（有新字节）不受影响。
  static const zeroByteSwitchTimeout = Duration(seconds: 5);

  /// 多线程慢启动：首批至多 8 条连接，块成功后逐步
  /// 加到设置线程数。多条连接同秒涌向镜像/GitHub 签名
  /// 地址易触发并发限流（403/429），一块被拒旧实现就判
  /// 整线死亡 0 字节换线；慢启动 + 限流降并发回队尾，
  /// 好线路仍能爬满设置线程数。
  static const initialWorkers = 8;

  final Set<HttpClient> _activeClients = {};
  DownloadCancelToken? _token;

  /// 本线路已被停滞看门狗判定死亡（零数据/中途停滞/低速
  /// 假活）：重试循环据此立即放弃本线路切下一条，不再
  /// 重建连接把切镜像拖到几十秒后。
  bool _lineDead = false;
  DownloadStall _lineDeadStall = DownloadStall.none;

  String get _lineDeadMessage => switch (_lineDeadStall) {
    DownloadStall.noProgress => tr(
      '该线路下载停滞（10 秒无新数据），已换新线路',
      'This line stalled (no new data for 10 seconds); switched to a new line',
    ),
    DownloadStall.lowSpeed => tr(
      '该线路速度过低（持续低于 16KB/s），已换新线路',
      'This line is too slow (under 16KB/s); switched to a new line',
    ),
    _ => tr(
      '该线路 5 秒内未下载到任何数据',
      'No data downloaded on this line within 5 seconds',
    ),
  };

  void _throwIfLineDead() {
    if (_lineDead) {
      throw DownloadException(_lineDeadMessage, connectionFailure: true);
    }
  }

  HttpClient _newClient() {
    final client = _clientFactory()
      // 关 gzip 自动解压：Range 偏移是压缩域字节，自动解压会让
      // have 数解压后字节、分片错位（镜像兼容雷，aria2/curl 同口径）。
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = userAgent.isEmpty ? null : userAgent
      ..maxConnectionsPerHost = maxConnections + 2;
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
  /// 续传身份绑定总大小+digest+分片规划：有 digest 时换
  /// 线路保留已下分片继续下（最终哈希强校验兜底，拼错
  /// 必被拦截删包换线）；无 digest 时旧分片作废重下，
  /// 绝不无校验跨源拼接。
  Future<File> download(
    List<String> urls,
    File dest, {
    int expectedSize = 0,
    String expectedDigest = '',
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
      var lastDownloaded = 0;
      void progress(
        int downloaded,
        int total,
        int speedBps,
        String status, [
        List<double> segments = const [],
      ]) {
        if (downloaded > lastDownloaded) lastDownloaded = downloaded;
        onProgress(downloaded, total, speedBps, status, segments);
      }

      for (var i = 0; i < urls.length; i++) {
        cancelToken?.throwIfCancelled();
        final uri = Uri.tryParse(urls[i]);
        if (uri == null ||
            (uri.scheme != 'https' && uri.scheme != 'http') ||
            uri.host.isEmpty) {
          lastError = DownloadException(
            tr(
              '下载地址不合法，已跳过该线路',
              'The download address is illegal and the line has been skipped',
            ),
          );
          continue;
        }
        try {
          return await _downloadFrom(
            urls[i],
            dest,
            expectedSize: expectedSize,
            expectedDigest: expectedDigest,
            onProgress: progress,
            connections: connections.clamp(1, maxConnections),
            status: i == 0
                ? tr('下载中', 'Downloading')
                : tr(
                    '已切换到第 ${i + 1}/${urls.length} 条线路重试',
                    'Switched to line ${i + 1}/${urls.length}, retrying',
                  ),
          );
        } on DownloadCancelledException {
          rethrow;
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw DownloadCancelledException();
          }
          lastError = e;
          if (i + 1 < urls.length) {
            onProgress(
              lastDownloaded,
              expectedSize,
              0,
              tr(
                '该线路失败，正在切换到下一条线路（${i + 2}/${urls.length}）…',
                'This line failed; switching to the next line (${i + 2}/${urls.length})…',
              ),
            );
          }
        }
      }
      final lastMessage = humanizeDownloadError(lastError ?? 'unknown');
      throw DownloadException(
        urls.length > 1
            ? tr(
                '全部 ${urls.length} 条线路均失败：$lastMessage',
                'All ${urls.length} lines failed: $lastMessage',
              )
            : lastMessage,
        connectionFailure: lastError != null && isConnectionFailure(lastError),
      );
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
    required String expectedDigest,
    required DownloadProgress onProgress,
    required int connections,
    required String status,
  }) async {
    // 停滞看门狗（探针+正文全程）：开头 5 秒零新数据、
    // 中途整线 10 秒无新字节、15 秒平均低于 16KB/s，
    // 任一命中立即断开本线路全部连接并抛连接类失败，
    // 外层切下一条新线路继续下（有 digest 时保留分片）。
    // 旧实现只有开头 5 秒零数据，中途卡住要等单分片
    // 30 秒超时×4 次重试，进度条长时间不动也不换线。
    _ProgressTracker? trackerRef;
    var tripped = false;
    _lineDead = false;
    _lineDeadStall = DownloadStall.none;
    final startedAt = DateTime.now();
    int? lastBytes;
    var lastProgressAt = startedAt;
    int? windowBytes;
    var windowStartedAt = startedAt;
    final timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (tripped || (_token?.isCancelled ?? false)) return;
      final now = DateTime.now();
      final trk = trackerRef;
      final hasNewData = trk != null && trk.hasNewData;
      // 已下满进入合并/校验：不再判停滞。
      if (hasNewData && trk.total > 0 && trk.downloaded >= trk.total) {
        return;
      }
      if (hasNewData) {
        if (lastBytes == null) {
          lastBytes = trk.downloaded;
          lastProgressAt = now;
          windowBytes = trk.downloaded;
          windowStartedAt = now;
        } else if (trk.downloaded > lastBytes!) {
          lastBytes = trk.downloaded;
          lastProgressAt = now;
        }
      }
      final verdict = downloadStallVerdict(
        lineElapsed: now.difference(startedAt),
        hasNewData: hasNewData,
        sinceProgress: now.difference(lastProgressAt),
        speedWindowElapsed: now.difference(windowStartedAt),
        speedWindowBytes: hasNewData && windowBytes != null
            ? trk.downloaded - windowBytes!
            : 0,
        stallTimeout: stallSwitchTimeoutOverride ?? stallSwitchTimeout,
        lowSpeedWindow: lowSpeedWindowOverride ?? lowSpeedWindow,
        lowestSpeedBps: lowestSpeedBpsOverride ?? lowestSpeedBps,
      );
      if (verdict != DownloadStall.none) {
        tripped = true;
        _lineDead = true;
        _lineDeadStall = verdict;
        _closeAllClients();
        return;
      }
      // 低速窗口到期且速度合格：开新窗口重新计量，
      // 不拿全程平均掩盖后段假活。
      final window = lowSpeedWindowOverride ?? lowSpeedWindow;
      if (hasNewData && now.difference(windowStartedAt) >= window) {
        windowBytes = trk.downloaded;
        windowStartedAt = now;
      }
    });
    try {
      return await _downloadFromInner(
        url,
        dest,
        expectedSize: expectedSize,
        expectedDigest: expectedDigest,
        onProgress: onProgress,
        connections: connections,
        status: status,
        onTracker: (trk) => trackerRef = trk,
      );
    } catch (e) {
      if (tripped && e is! DownloadCancelledException) {
        throw DownloadException(_lineDeadMessage, connectionFailure: true);
      }
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  Future<File> _downloadFromInner(
    String url,
    File dest, {
    required int expectedSize,
    required String expectedDigest,
    required DownloadProgress onProgress,
    required int connections,
    required String status,
    required void Function(_ProgressTracker) onTracker,
  }) async {
    final probe = await _probe(url);
    final lowerDest = dest.path.toLowerCase();
    final isIpa = lowerDest.endsWith('.ipa') || lowerDest.endsWith('.tipa');
    if (isIpa &&
        !probe.probeRejected &&
        probe.contentType.contains('text/html')) {
      throw DownloadException(
        tr(
          '该线路返回的是网页而非安装包（镜像错误页），已换线路',
          'This line returns a web page instead of an IPA package (mirror error page). The line has been changed.',
        ),
      );
    }
    if (expectedSize > 0 && probe.total > 0 && probe.total != expectedSize) {
      throw DownloadException(
        tr(
          '该线路文件大小对不上（${probe.total}/$expectedSize），已换线路',
          'The file size of this line does not match (${probe.total}/$expectedSize). The line has been changed.',
        ),
      );
    }
    final total = probe.total > 0 ? probe.total : expectedSize;
    final effective = connections.clamp(1, maxConnections);
    final bySize = total ~/ minSegmentBytes;
    final actual = bySize < effective ? (bySize < 1 ? 1 : bySize) : effective;
    final segmented =
        probe.rangeSupported && total >= segmentThreshold && actual > 1;
    // 小块队列规划（见 planChunks）：块数多于连接数，
    // actual 条连接领块下载，尾部不被一条慢连接拖住。
    final segments = segmented
        ? planChunks(total, effective)
        : [(start: 0, end: total - 1)];
    await _prepareResume(dest, url, total, probe, segments, expectedDigest);
    final tracker = _ProgressTracker(
      onProgress,
      total,
      segmented
          ? tr('$status · $actual 连接', '$status · $actual Connect')
          : probe.rangeSupported
          ? tr('$status · 单连接', '$status · Single connection')
          : tr(
              '$status · 单连接（服务器不支持分片）',
              '$status · Single connection (the server does not support sharding)',
            ),
    );
    onTracker(tracker);
    String? mergedHash;
    if (segmented) {
      try {
        mergedHash = await _segmented(
          url,
          dest,
          total,
          segments,
          tracker,
          workers: actual,
          wantHash: _isSha256Digest(expectedDigest),
        );
      } on _RangeIgnored {
        // 分片中途 Range 被忽略（返回 200）：不拼接，整段单连接重下。
        await _discardParts(dest);
        await _writeMeta(dest, url, total, probe, [
          (start: 0, end: total - 1),
        ], expectedDigest);
        await _single(url, dest, total, tracker);
      }
    } else {
      await _single(url, dest, total, tracker);
    }
    final length = await dest.length();
    if (total > 0 && length != total) {
      throw DownloadException(
        tr(
          '下载文件大小对不上（$length/$total），已保留进度可重试',
          'The download file size does not match ($length/$total). The progress has been retained and you can try again.',
        ),
      );
    }
    if (isIpa && !await hasZipHeader(dest)) {
      await dest.delete().catchError((_) => dest);
      await _deleteMeta(dest);
      throw DownloadException(
        tr(
          '下载到的不是有效的安装包（可能是镜像错误页），已删除，请换线路重试',
          'The downloaded IPA package is not a valid one (it may be a mirror error page) and has been deleted. Please change the line and try again.',
        ),
      );
    }
    // digest 强校验在落盘完成、返回成功之前：镜像给了同大小的
    // 错误/被篡改文件在此拦截，删文件与分片后由外层换下一条
    // 线路重试，不把坏包留给安装链、也不留续传分片反复拼坏包。
    // 合并时已同遍算出哈希（见 _segmented）就不重读全文件
    // 再算一遍——旧链路合并复制一遍、引擎校验读一遍、状态层
    // 安装前再读一遍，尾部白等数秒（lhj 2026-12-25）。
    final digestOk = mergedHash != null
        ? mergedHash == expectedDigest.trim().toLowerCase().substring(7)
        : await matchesSha256Digest(dest, expectedDigest);
    if (!digestOk) {
      try {
        await dest.delete();
      } catch (_) {}
      await _discardParts(dest);
      await _deleteMeta(dest);
      throw DownloadException(
        tr(
          '该线路下载包哈希校验失败（与 GitHub digest 不一致），已删除并换线路',
          'Hash verification failed for this line (digest mismatch); deleted and switching line',
        ),
      );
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
    String expectedDigest,
  ) async {
    final meta = {
      'v': 1,
      'url': url,
      'total': total,
      'digest': expectedDigest.trim().toLowerCase(),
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

  /// 续传身份校验：同 URL 时元数据与总大小/ETag/Last-Modified/
  /// 分片规划任一不一致 → 旧分片作废重下。换线路（URL 不同）
  /// 时仅当有 digest 且总大小/digest/分片规划一致才保留分片
  /// 跨源续传——最终 SHA-256 强校验兜底，镜像给错包拼出的
  /// 文件必被拦截删除；无 digest 绝不跨源拼接。
  Future<void> _prepareResume(
    File dest,
    String url,
    int total,
    _Probe probe,
    List<({int start, int end})> segments,
    String expectedDigest,
  ) async {
    var reusable = false;
    if (total > 0) {
      try {
        final metaFile = _metaFile(dest);
        if (await metaFile.exists()) {
          final decoded = jsonDecode(await metaFile.readAsString());
          if (decoded is Map) {
            final savedSegments = decoded['segments'];
            final sameUrl = decoded['url'] == url;
            final crossSourceWithDigest =
                !sameUrl && expectedDigest.trim().isNotEmpty;
            reusable =
                (sameUrl || crossSourceWithDigest) &&
                decoded['total'] == total &&
                // 续传身份绑定 digest：同 URL/同大小但目标包已换
                // （新版资产复用旧分片）时旧分片作废；旧元数据
                // 无 digest 字段而本次有 digest 也不复用。
                (decoded['digest'] ?? '') ==
                    expectedDigest.trim().toLowerCase() &&
                // ETag/Last-Modified 各镜像可不同：跨源续传
                // 只认 digest，同源仍严格比对防文件被替换。
                (crossSourceWithDigest ||
                    ((decoded['etag'] ?? '') == probe.etag &&
                        (decoded['lastModified'] ?? '') ==
                            probe.lastModified)) &&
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
    await _writeMeta(dest, url, total, probe, segments, expectedDigest);
  }

  /// 探针重试：瞬时错误（连接重置/协议异常/镜像 502/503/504）
  /// 退避重试至多 3 次，不让一次抖动误杀整条线路；连接被拒绝/
  /// 域名解析/握手/超时/4xx 立即失败切下一条，不白等。
  /// （旧实现探针零重试，失败文案却称「已自动重试」。）
  Future<_Probe> _probe(String url) async {
    Object? lastError;
    for (var attempt = 1; attempt <= 3; attempt++) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
      try {
        return await _probeOnce(url);
      } on DownloadCancelledException {
        rethrow;
      } catch (e) {
        _throwIfLineDead();
        lastError = e;
        final transientGateway = e is _TransientGateway;
        if (!transientGateway && isFatalLineError(e)) rethrow;
        if (e is TimeoutException) rethrow; // 已等满超时，切线路更快
        if (attempt < 3) await _delay(backoffDelay(attempt));
      }
    }
    final err = lastError;
    if (err is _TransientGateway) {
      throw DownloadException(
        tr(
          '下载服务器返回 HTTP ${err.status}，可换镜像重试',
          'The download server returns HTTP ${err.status}, you can change the mirror and try again.',
        ),
      );
    }
    throw err ?? const HttpException('probe failed');
  }

  /// Range 探针：bytes=0-0，206 且 Content-Range 合法才算支持分片。
  /// 只读响应头即强制关闭连接，绝不 drain 全量文件。
  Future<_Probe> _probeOnce(String url) async {
    _token?.throwIfCancelled();
    final client = _newClient();
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final response = await request.close().timeout(
        const Duration(seconds: 15),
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
        if (range != null && range.start == 0) {
          // Content-Range: bytes 0-0/* 也算支持分片，总长
          // 由 expectedSize 兜底，不降单连接。
          total = range.total;
          supported = true;
        }
      } else if (status == 200 && response.contentLength > 0) {
        total = response.contentLength;
      }
      // 拿到头立即关连接，不读正文（探针忽略 Range 时防全量下载）。
      _closeClient(client);
      if (status == 502 || status == 503 || status == 504) {
        throw _TransientGateway(status);
      }
      // 探针被拒不等于文件下不了：部分镜像对 bytes=0-0
      // 探针回 403/405/416/501，正常 GET 却能下。此时
      // 按「不支持分片」退单连接真试一次，单连接再被拒
      // 才算本线路失败；旧实现探针一拒整线 0 字节换线。
      if (status == 403 || status == 405 || status == 416 || status == 501) {
        return _Probe(
          total: 0,
          rangeSupported: false,
          etag: etag,
          lastModified: lastModified,
          contentType: contentType,
          probeRejected: true,
        );
      }
      if (status >= 400) {
        throw DownloadException(
          status == 404
              ? tr(
                  '下载地址不存在（HTTP 404），可能版本已更新',
                  'The download address does not exist (HTTP 404), the version may have been updated',
                )
              : tr(
                  '下载服务器返回 HTTP $status，可换镜像重试',
                  'The download server returns HTTP $status, you can change the mirror and try again.',
                ),
          // 429/5xx 是瞬时限流/网关错误：本线路退避重试，
          // 不当确定性失败立即换线。
          transient: status == 429 || status >= 500,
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

  /// 小块队列下载：[workers] 条连接谁先下完谁领下一块
  /// （见 planChunks），快连接多干、慢连接少干，尾部最多
  /// 一小块。合并与 SHA-256 同遍在后台 isolate 完成，
  /// 返回合并时算出的哈希（无 digest 需求时返回 null），
  /// 上层不再重读全文件校验。
  Future<String?> _segmented(
    String url,
    File dest,
    int total,
    List<({int start, int end})> segments,
    _ProgressTracker tracker, {
    required int workers,
    required bool wantHash,
  }) async {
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
    // 待领块队列：已下满的块（续传）不入队。
    final queue = <int>[
      for (var i = 0; i < segments.length; i++)
        if (received[i] < segments[i].end - segments[i].start + 1) i,
    ];
    var queueHead = 0;
    var inFlight = 0;
    int remainingChunks() => (queue.length - queueHead) + inFlight;
    // 任一块最终失败 → 取消其余块（关连接），等全部收尾再抛错，
    // 避免其余块继续写文件与合并/清理竞态。
    var failed = false;
    var rangeIgnored = false;
    // 单块失败回队尾轮次：瞬时失败（重置/5xx/单块超时
    // 重试耗尽）先把该块放回队尾让其他连接继续下，
    // 不因一块拖垮整条好线路频繁换节点；同一块回队
    // 3 轮仍失败、或确定性失败/整线看门狗判死，
    // 才放弃本线路换下一条。
    final chunkFailureRounds = <int, int>{};
    // 慢启动 + 限流降并发（见 initialWorkers）：首批至多
    // 8 条连接，块成功后逐步加到设置线程数；撞 403/429
    // 限流时把并发上限减半（1 秒内只减一次，防同批失败
    // 一口气砍到 1），超限连接领完当前块后退出。
    final initialDownloaded = downloaded;
    // 慢启动上限从首批起步，成功爬坡才抬高；限流减半
    // 减的是当前上限（从设置线程数减时首批 8 下毫无作用，
    // 限流信号会被吞）。
    var maxWorkers = math.min(
      initialWorkers,
      workers.clamp(1, math.max(1, queue.length)),
    );
    var spawnedWorkers = 0;
    var activeWorkers = 0;
    var chunkSuccesses = 0;
    var consecutiveChunkFailures = 0;
    var lastReduceAt = DateTime.fromMillisecondsSinceEpoch(0);
    Object? firstWorkerError;
    final workersDone = Completer<void>();
    late void Function() spawnWorker;
    Future<void> runWorker(int workerIndex) async {
      // 每条连接复用同一个 HttpClient 领多块（keep-alive）：
      // 旧实现每段新建连接做 TLS 握手，块越多尾部越拖；
      // 出错才关掉重建。
      HttpClient? client;
      try {
        while (!failed) {
          if (activeWorkers > maxWorkers) return;
          if (queueHead >= queue.length) return;
          final i = queue[queueHead++];
          inFlight++;
          try {
            client = await _segmentWithRetry(
              url,
              segments[i],
              total,
              parts[i],
              (n) {
                downloaded += n - received[i];
                received[i] = n;
                tracker.emit(downloaded);
              },
              () => failed,
              client: client,
              // 尾部判定：只剩最后几块时本块就是尾巴，
              // 停滞快速重开、不退避（见 _segmentWithRetry）。
              isTail: () => remainingChunks() <= 2,
            );
            chunkSuccesses++;
            consecutiveChunkFailures = 0;
            // 慢启动爬坡：每成功 2 块抬高一条上限并补员，
            // 直到设置线程数；限流降下来的上限同法恢复。
            if (chunkSuccesses % 2 == 0 && maxWorkers < workers) {
              maxWorkers++;
              if (activeWorkers < maxWorkers &&
                  queue.length - queueHead > inFlight) {
                spawnWorker();
              }
            }
          } catch (e) {
            if (e is _RangeIgnored ||
                e is DownloadCancelledException ||
                failed ||
                _lineDead ||
                isFatalLineError(e)) {
              rethrow;
            }
            final rounds = (chunkFailureRounds[i] ?? 0) + 1;
            chunkFailureRounds[i] = rounds;
            if (rounds >= 3) rethrow;
            consecutiveChunkFailures++;
            // 零进展失败预算：整线一块都没下成却连续失败
            // 多次，说明本线路真下不了，放弃换线；不能让
            // 多块轮流回队尾把镜像打爆、把换线拖到
            // 看门狗超时。已有数据进账时不设预算，靠
            // 单块轮次与整线看门狗收尾。
            if (downloaded <= initialDownloaded &&
                consecutiveChunkFailures > math.max(8, workers * 2)) {
              rethrow;
            }
            // 回队尾：本连接已在重试内关闭，下一块重建；
            // 其他连接不受影响继续进数据。
            client = null;
            queue.add(i);
            if (isRateLimitLineError(e)) {
              final now = DateTime.now();
              if (now.difference(lastReduceAt) >= const Duration(seconds: 1)) {
                lastReduceAt = now;
                maxWorkers = math.max(
                  1,
                  math.min(maxWorkers, activeWorkers) ~/ 2,
                );
              }
              // 限流冷却：本连接等 1 秒再领下一块，
              // 不立刻再撞限流。
              await _delay(const Duration(seconds: 1));
            }
          } finally {
            inFlight--;
          }
        }
      } catch (e) {
        if (e is _RangeIgnored) rangeIgnored = true;
        if (!failed) {
          failed = true;
          _closeAllClients();
        }
        rethrow;
      } finally {
        if (client != null) _closeClient(client);
      }
    }

    spawnWorker = () {
      final index = spawnedWorkers++;
      activeWorkers++;
      runWorker(index)
          .then(
            (_) {},
            onError: (Object e) {
              firstWorkerError ??= e;
            },
          )
          .whenComplete(() {
            activeWorkers--;
            if (activeWorkers == 0 && !workersDone.isCompleted) {
              final err = firstWorkerError;
              if (err != null) {
                workersDone.completeError(err);
              } else {
                workersDone.complete();
              }
            }
          });
    };
    try {
      if (queue.isEmpty) {
        // 续传已下满：无块可领，直接合并。
      } else {
        final firstBatch = math.min(
          math.min(initialWorkers, maxWorkers),
          queue.length,
        );
        for (var w = 0; w < firstBatch; w++) {
          spawnWorker();
        }
        await workersDone.future;
      }
    } catch (_) {
      if (rangeIgnored) throw _RangeIgnored();
      rethrow;
    }
    _token?.throwIfCancelled();
    // 合并分片 → .part → dest，合并成功才删分片。合并放
    // 后台 isolate 同步大缓冲拷贝并同遍算哈希：旧实现主
    // isolate 逐片 addStream 复制一遍、之后再读全文件算
    // 哈希，下载到 100% 后还要等两遍全文件 IO。
    final merged = File('${dest.path}.part');
    final partPaths = [for (final part in parts) part.path];
    final mergedPath = merged.path;
    final hash = await _mergeInIsolate(partPaths, mergedPath, wantHash);
    if (await merged.length() != total) {
      throw DownloadException(
        tr(
          '分片合并后大小对不上，已保留分片可重试',
          'The sizes of the shards do not match after merging. The shards have been reserved and can be tried again.',
        ),
      );
    }
    _token?.throwIfCancelled();
    if (await dest.exists()) await dest.delete();
    await merged.rename(dest.path);
    for (final part in parts) {
      if (await part.exists()) await part.delete();
    }
    return wantHash ? hash : null;
  }

  /// 返回可继续复用的连接（出错时内部已关闭并返回 null，
  /// 下一块/下一次重试重建）。
  Future<HttpClient?> _segmentWithRetry(
    String url,
    ({int start, int end}) segment,
    int total,
    File part,
    void Function(int received) onReceived,
    bool Function() siblingFailed, {
    HttpClient? client,
    bool Function()? isTail,
  }) async {
    final want = segment.end - segment.start + 1;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
      if (siblingFailed()) throw const HttpException('segment aborted');
      final tail = isTail?.call() ?? false;
      try {
        client ??= _newClient();
        await _fetchRange(
          url,
          segment,
          total,
          part,
          onReceived,
          client: client,
          // 尾块停滞 3 秒就重开连接（新连接常比等慢连接
          // 恢复快），普通块仍 10 秒防误杀慢启动。
          idle: tail ? const Duration(seconds: 3) : idleTimeout,
        );
        if (await part.length() == want) return client;
        throw const HttpException('segment incomplete');
      } on _RangeIgnored {
        rethrow;
      } on DownloadCancelledException {
        rethrow;
      } catch (e) {
        if (client != null) {
          _closeClient(client);
          client = null;
        }
        _throwIfLineDead();
        if (siblingFailed()) rethrow;
        lastError = e;
        // 连接被拒绝等本线路确定性失败：不退避重试，立即切线路。
        if (isFatalLineError(e)) break;
        // 限流拒绝不在本块四连重试撞墙：交回队尾降并发
        // 冷却后再试（见 _segmented）。
        if (isRateLimitLineError(e)) break;
        // 分片停滞超时重开一次仍停滞：本线路已假死，
        // 不再重试拖时间，抛错由外层换新线路继续下。
        // 尾块多给一次快速重开机会（3 秒一轮成本低）。
        if (e is TimeoutException && attempt >= (tail ? 3 : 2)) break;
        if (attempt < maxAttempts) {
          // 尾块重试不退避等 1/2/4 秒——最后一点等半天
          // 有一半是退避等出来的；普通块保持退避防打爆镜像。
          await _delay(
            tail ? const Duration(milliseconds: 200) : backoffDelay(attempt),
          );
        }
      }
    }
    throw lastError ?? const HttpException('segment failed');
  }

  Future<void> _delay(Duration duration) async {
    final end = DateTime.now().add(duration);
    while (DateTime.now().isBefore(end)) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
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
    void Function(int received) onReceived, {
    required HttpClient client,
    Duration idle = idleTimeout,
  }) async {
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
    // 连接由工作队列持有复用，本函数不关连接；出错时
    // 上层关闭重建。异常响应正文不读，连接随上层关闭回收。
    final request = await client
        .getUrl(Uri.parse(url))
        .timeout(const Duration(seconds: 10));
    request.headers.set(
      HttpHeaders.rangeHeader,
      'bytes=${segment.start + have}-${segment.end}',
    );
    final response = await request.close().timeout(const Duration(seconds: 20));
    if (response.statusCode == 200) {
      // Range 被忽略：整文件正文绝不拼进分片，交上层整段重下。
      throw _RangeIgnored();
    }
    if (response.statusCode != 206) {
      throw HttpException('range not honored: ${response.statusCode}');
    }
    final range = _parseContentRange(response.headers.value('content-range'));
    if (range == null ||
        range.start != segment.start + have ||
        range.end != segment.end ||
        (range.total > 0 && range.total != total)) {
      throw const HttpException('content-range mismatch');
    }
    final sink = part.openWrite(mode: FileMode.append);
    var sinceFlush = 0;
    try {
      await for (final chunk in response.timeout(idle)) {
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
        // 写盘背压：累计约 1MB flush 一次，慢盘时不无限攒内存。
        sinceFlush += chunk.length;
        if (sinceFlush >= 1024 * 1024) {
          sinceFlush = 0;
          await sink.flush();
        }
        onReceived(have);
      }
    } finally {
      await sink.close().catchError((_) {});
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
      _throwIfLineDead();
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
        _throwIfLineDead();
        lastError = e;
        if (isFatalLineError(e)) break;
        if (e is TimeoutException && attempt >= 2) break;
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
    // 基线汇报（续传已有字节）：5 秒看门狗只认此后新增字节。
    tracker.emit(have, force: true);
    final client = _newClient();
    try {
      final request = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      if (have > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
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
        throw DownloadException(
          tr(
            '下载服务器返回 HTTP ${response.statusCode}，可换镜像重试',
            'The download server returns HTTP ${response.statusCode}, you can change the mirror and try again.',
          ),
          // 403 与分片口径一致按限流瞬时错误重试，
          // 不一击换线（小文件/单连接线路同理）。
          transient:
              response.statusCode == 403 ||
              response.statusCode == 429 ||
              response.statusCode >= 500,
        );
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
      var sinceFlush = 0;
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
          sinceFlush += chunk.length;
          if (sinceFlush >= 1024 * 1024) {
            sinceFlush = 0;
            await sink.flush();
          }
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

  /// 最近汇报字节与首次基线（续传已有分片），供 5 秒零新
  /// 数据看门狗判定本线路是否真下到东西。
  int downloaded = 0;
  int? baseline;
  bool get hasNewData => baseline != null && downloaded > baseline!;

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
    if (baseline == null) {
      // 首报即基线（续传已有字节）：速度从基线起算，
      // 不把已有进度算成瞬时速度尖峰。
      baseline = downloaded;
      _lastBytes = downloaded;
      _lastMs = _watch.elapsedMilliseconds;
    }
    this.downloaded = downloaded;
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
