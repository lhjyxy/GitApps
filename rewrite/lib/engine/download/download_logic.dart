// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 下载停滞判定/分片规划/失败分类纯逻辑（逐函数审阅见
/// REUSE-AUDIT-download.md）。
///
/// 只迁纯判定：HttpClient 执行、文件 IO、isolate 合并、
/// SHA-256 计算（现成 crypto 包）属执行层，未迁；
/// 错误文案归 l10n/UI 层，这里只给分类枚举。
/// 本文件不 import dart:io，异常分类改吃原始信号
/// （状态码/errno/信号枚举），执行层负责映射。
library;

import 'dart:convert';
import 'dart:math' as math;

/// 下载参数（旧 DownloadEngine 静态常量保留定版值：
/// 默认 16 线程、上限 128、最小分片 256KB）。
abstract final class DownloadTuning {
  static const maxConnections = 128;
  static const defaultConnections = 16;
  static const segmentThreshold = 4 * 1024 * 1024;
  static const minSegmentBytes = 256 * 1024;
  static const maxAttempts = 4;
  static const idleTimeout = Duration(seconds: 35);
  static const tailIdleTimeout = Duration(seconds: 5);
  static const stallSwitchTimeout = Duration(seconds: 60);
  static const lowSpeedWindow = Duration(seconds: 60);
  static const lowestSpeedBps = 8 * 1024;
  static const slowLineWindow = Duration(seconds: 45);
  static const slowLineFloorBps = 24 * 1024;
  static const slowLineCeilBps = 192 * 1024;
  static const slowLineMaxSwitches = 3;
  static const slowLineCooldown = Duration(seconds: 90);
  static const zeroByteSwitchTimeout = Duration(seconds: 10);
  static const zeroByteAfterProbeTimeout = Duration(seconds: 45);
}

/// 总大小未知时的硬上限 2 GiB（GitHub Release 单资产
/// 上限）：坏镜像无限灌数据不得写满存储。
const maxUnknownTotalDownloadBytes = 2 * 1024 * 1024 * 1024;

bool exceedsUnknownTotalCap({required int knownTotal, required int bytes}) =>
    knownTotal <= 0 && bytes > maxUnknownTotalDownloadBytes;

/// 单连接/探针只接受 200 与（校验 Content-Range 的）
/// 206；其它 2xx 不是文件正文，判本线失败换线。
bool isAcceptedDownloadStatus(int status) => status == 200 || status == 206;

/// 用户取消（与失败区分，UI 不当错误弹窗）。旧
/// DownloadCancelledException 带 l10n 文案，本批去文案。
class DownloadCancelledException implements Exception {
  const DownloadCancelledException();
  @override
  String toString() => 'DownloadCancelledException';
}

/// 下载取消令牌（旧 DownloadCancelToken 保留，监听器
/// 改公开 API 供执行层注册断连回调）。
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

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void throwIfCancelled() {
    if (_cancelled) throw const DownloadCancelledException();
  }
}

/// 线程状态（真实 worker 状态，非动画猜测）。
enum DownloadThreadStatus { downloading, retrying, waiting, done }

/// 单线程真实进度快照（旧 DownloadThreadProgress 保留）。
class DownloadThreadProgress {
  const DownloadThreadProgress({
    required this.index,
    required this.status,
    required this.chunkStart,
    required this.chunkEnd,
    required this.chunkReceived,
    required this.threadBytes,
  });

  final int index;
  final DownloadThreadStatus status;
  final int chunkStart;
  final int chunkEnd;
  final int chunkReceived;
  final int threadBytes;

  int get chunkSize => chunkEnd >= chunkStart ? chunkEnd - chunkStart + 1 : 0;
  double get chunkFraction =>
      chunkSize <= 0 ? 0 : (chunkReceived / chunkSize).clamp(0.0, 1.0);
}

/// 尾块再切分门槛 64KB（旧定版：与块大小相等的旧门槛
/// 使尾块永远切不动、空闲线程看慢尾拖满看门狗）。
const minTailSplitBytes = 64 * 1024;

/// 尾块再切分点（work stealing）：在飞块剩余达到门槛
/// 时空闲线程切走后一半；返回原线程应停下的绝对偏移
/// （不含），不可切返回 null。
int? tailSplitPoint({
  required int chunkStart,
  required int chunkEnd,
  required int chunkReceived,
}) {
  final remaining = chunkEnd - chunkStart + 1 - chunkReceived;
  if (remaining < minTailSplitBytes) return null;
  return chunkStart + chunkReceived + remaining ~/ 2;
}

/// 多线程小条完成图（旧 segmentCellFractions 保留）：
/// 固定格数、字节加权，切分前后同一已下字节集合算出
/// 的格值必须一致。
List<double> segmentCellFractions(
  int total,
  List<({int start, int received})> parts, {
  int cells = 32,
}) {
  if (total <= 0 || cells <= 0) return const [];
  return [
    for (var c = 0; c < cells; c++)
      () {
        final cellStart = total * c ~/ cells;
        final cellEnd = total * (c + 1) ~/ cells;
        var done = 0;
        for (final part in parts) {
          final gotEnd = part.start + part.received;
          final overlapStart = math.max(cellStart, part.start);
          final overlapEnd = math.min(cellEnd, gotEnd);
          if (overlapEnd > overlapStart) done += overlapEnd - overlapStart;
        }
        final size = cellEnd - cellStart;
        return size <= 0 ? 0.0 : (done / size).clamp(0.0, 1.0);
      }(),
  ];
}

/// 有效进度：换线后已作废分片字节不再计入，不用历史
/// 峰值钳制虚高。
int effectiveDownloadedProgress(int actualBytes) =>
    actualBytes < 0 ? 0 : actualBytes;

/// 动态总量：资产声明大小优先；学到的总长小于已下
/// 字节说明已失效，判未知返回 0，绝不钳制成 100%。
int effectiveDownloadTotal({
  required int downloaded,
  required int reportedTotal,
  int assetSize = 0,
}) {
  if (assetSize > 0) return assetSize;
  if (reportedTotal > 0 && reportedTotal >= downloaded) return reportedTotal;
  return 0;
}

/// Windows 保留设备名（旧 safeDownloadFileName 缺此项，
/// CON.exe 之类在 Windows 落盘必失败，本批补上）。
const _windowsReservedNames = {
  'con',
  'prn',
  'aux',
  'nul',
  'com1',
  'com2',
  'com3',
  'com4',
  'com5',
  'com6',
  'com7',
  'com8',
  'com9',
  'lpt1',
  'lpt2',
  'lpt3',
  'lpt4',
  'lpt5',
  'lpt6',
  'lpt7',
  'lpt8',
  'lpt9',
};

/// 文件名净化（旧 safeDownloadFileName 保留并补 Windows
/// 保留名）：只取 basename、白名单字符、拒绝引擎保留
/// 后缀、UTF-8 字节截断 ≤200 并保留扩展名，防路径穿越。
String safeDownloadFileName(String raw) {
  var name = raw.trim().replaceAll('\\', '/');
  name = name.split('/').last;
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
  final stem = name.split('.').first.toLowerCase();
  if (_windowsReservedNames.contains(stem)) name = '${name}_file';
  if (utf8.encode(name).length > 200) {
    final dot = name.lastIndexOf('.');
    final ext = dot > 0 && name.length - dot <= 12 ? name.substring(dot) : '';
    final stemPart = ext.isEmpty ? name : name.substring(0, dot);
    final budget = 200 - utf8.encode(ext).length;
    final buf = StringBuffer();
    var used = 0;
    for (final rune in stemPart.runes) {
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

/// 分片规划：把 total 切成至多 connections 段
/// [start, end]（含端点）。
List<({int start, int end})> planSegments(int total, int connections) {
  if (total <= 0) return const [];
  final count = math.min(
    connections.clamp(1, DownloadTuning.maxConnections),
    total,
  );
  final size = (total + count - 1) ~/ count;
  return [
    for (var start = 0; start < total; start += size)
      (start: start, end: math.min(start + size, total) - 1),
  ];
}

/// 真实连接数：设置值即目标，仅文件小到每片不足最小
/// 分片时按可切片数开并如实显示。
int effectiveConnections(int total, int connections) {
  final want = connections.clamp(1, DownloadTuning.maxConnections);
  if (total <= 0) return want;
  final bySize = total ~/ DownloadTuning.minSegmentBytes;
  if (bySize < 1) return 1;
  return bySize < want ? bySize : want;
}

/// 动态小块规划：切成至多连接数×8 个小块（每块至少
/// 最小分片、总块数封顶 512），连接组成工作队列谁先
/// 下完谁领下一块，尾部最多只剩一小块。
List<({int start, int end})> planChunks(int total, int connections) {
  if (total <= 0) return const [];
  final conn = connections.clamp(1, DownloadTuning.maxConnections);
  var chunkBytes = (total + conn * 8 - 1) ~/ (conn * 8);
  if (chunkBytes < DownloadTuning.minSegmentBytes) {
    chunkBytes = DownloadTuning.minSegmentBytes;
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

/// 退避间隔：第 attempt 次重试（1 起）等 1s/2s/4s/8s
/// 封顶，加抖动防多连接同秒撞墙。旧实现内部取随机数
/// 不可测且 attempt≤0 时移位异常；本批抖动由调用方
/// 注入（0~499ms 钳制），attempt 下限钳到 1。
Duration backoffDelay(int attempt, {int jitterMs = 0}) {
  final a = attempt < 1 ? 1 : attempt;
  final base = 1 << math.min(a - 1, 3); // 封顶 8s，防大 attempt 移位溢出
  return Duration(seconds: base, milliseconds: jitterMs.clamp(0, 499));
}

/// 下载失败分类（早停判定用）：本地写入与网络慢必须
/// 分开——本地问题换线不会好，慢网是常态不计早停。
enum DownloadFailureKind {
  other,
  localWrite,
  htmlErrorPage,
  connectionRefused,
  dnsFailure,
  httpNotFound,
  slowNetwork,
}

/// 执行层上报的原始失败信号（替代旧实现对
/// SocketException 等异常文本的匹配）。
enum DownloadFailureSignal {
  localWrite,
  htmlErrorPage,
  connectionRefused,
  dnsFailure,
  httpNotFound,
  timeout,
  handshake,
  connectionReset,
  other,
}

DownloadFailureKind downloadFailureKindOf(DownloadFailureSignal signal) =>
    switch (signal) {
      DownloadFailureSignal.localWrite => DownloadFailureKind.localWrite,
      DownloadFailureSignal.htmlErrorPage => DownloadFailureKind.htmlErrorPage,
      DownloadFailureSignal.connectionRefused =>
        DownloadFailureKind.connectionRefused,
      DownloadFailureSignal.dnsFailure => DownloadFailureKind.dnsFailure,
      DownloadFailureSignal.httpNotFound => DownloadFailureKind.httpNotFound,
      DownloadFailureSignal.timeout ||
      DownloadFailureSignal.handshake ||
      DownloadFailureSignal.connectionReset => DownloadFailureKind.slowNetwork,
      DownloadFailureSignal.other => DownloadFailureKind.other,
    };

/// 本地写入类 errno（旧 localWriteErrnos 保留；Windows
/// errno 口径不同，执行层映射时以信号为准，本表只作
/// POSIX 侧参考判定）。
const localWriteErrnos = {1, 2, 13, 20, 21, 28, 30, 36, 39, 40};

bool isLocalWriteErrno(int? errno) =>
    errno == null || localWriteErrnos.contains(errno);

/// HTTP 状态是否限流/Range 兼容类拒绝（403/408/416/
/// 429/618）：降并发回队尾重试，不判整线死亡。
bool isRateLimitHttpStatus(int status) =>
    status == 403 ||
    status == 408 ||
    status == 416 ||
    status == 429 ||
    status == 618;

/// HTTP 状态在本线路内重试也不会好（确定性 4xx，限流
/// 类除外）；5xx 瞬时可重试。
bool isFatalHttpStatus(int status) =>
    status >= 400 && status < 500 && !isRateLimitHttpStatus(status);

/// 同类错误早停判定（旧 downloadEarlyStopVerdict 保留）：
/// 本地写入 1 次即停；零进度下网页错误页连续 10 条停；
/// 零进度下确定性失败累计 30 条停。已有进度或慢网络
/// 不早停。
enum DownloadEarlyStop { none, localWrite, htmlErrorPages, deterministic }

DownloadEarlyStop downloadEarlyStopVerdict({
  required DownloadFailureKind kind,
  required int consecutiveHtml,
  required int deterministicFailures,
  required int downloadedBytes,
}) {
  if (kind == DownloadFailureKind.localWrite) {
    return DownloadEarlyStop.localWrite;
  }
  if (downloadedBytes > 0) return DownloadEarlyStop.none;
  if (consecutiveHtml >= 10) return DownloadEarlyStop.htmlErrorPages;
  if (deterministicFailures >= 30) return DownloadEarlyStop.deterministic;
  return DownloadEarlyStop.none;
}

bool isDeterministicFailureKind(DownloadFailureKind kind) =>
    kind == DownloadFailureKind.connectionRefused ||
    kind == DownloadFailureKind.dnsFailure ||
    kind == DownloadFailureKind.htmlErrorPage ||
    kind == DownloadFailureKind.httpNotFound;

/// digest 格式判定（旧 _isSha256Digest 公开化）：只认
/// sha256:<64 位 hex>。
bool isSha256Digest(String digest) =>
    RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest.trim().toLowerCase());

/// 已算出的文件哈希与 asset digest 比对（纯判定；哈希
/// 计算本身在执行层用现成 crypto 包）：digest 为空=
/// 无从校验返回 true；非空但格式畸形一律 false
/// （fail-closed，不把畸形 digest 当校验通过）。
bool sha256HexMatchesDigest(String fileHex, String digest) {
  final normalized = digest.trim().toLowerCase();
  if (normalized.isEmpty) return true;
  final match = RegExp(r'^sha256:([0-9a-f]{64})$').firstMatch(normalized);
  if (match == null) return false;
  return fileHex.trim().toLowerCase() == match.group(1);
}

/// 下载地址明文 HTTP 判定（旧 isAllowedDownloadUrl
/// 保留）：https 放行；http 仅用户自加线路明示标记集
/// 或回环地址；其余一律拒绝。
bool isAllowedDownloadUrl(
  String url, {
  Set<String> userApprovedPlainHttpUrls = const {},
}) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme != 'http') return false;
  if (userApprovedPlainHttpUrls.contains(url)) return true;
  final host = uri.host.toLowerCase();
  return host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

/// zip 容器头判定（旧 hasZipHeader 的纯字节版）：
/// windows zip/msix 头两字节必须 PK，HTML 错误页在此拦截。
bool hasZipHeaderBytes(List<int> head) =>
    head.length >= 2 && head[0] == 0x50 && head[1] == 0x4b;

/// exe 头判定：MZ 魔数，HTML 错误页冒充 exe 在此拦截
/// （旧实现只有 APK 的 PK 判定，Windows exe 无对应项）。
bool hasExeHeaderBytes(List<int> head) =>
    head.length >= 2 && head[0] == 0x4d && head[1] == 0x5a;

/// 下载停滞判定结果。
enum DownloadStall { none, zeroByte, noProgress, lowSpeed, slowLine }

/// 慢线相对阈值（旧 slowLineThresholdBps 保留）：预期
/// 吞吐的 1/4 钳制在 24~192KB/s，无预期用下限。
int slowLineThresholdBps(int expectedBps) {
  if (expectedBps <= 0) return DownloadTuning.slowLineFloorBps;
  final quarter = expectedBps ~/ 4;
  if (quarter < DownloadTuning.slowLineFloorBps) {
    return DownloadTuning.slowLineFloorBps;
  }
  if (quarter > DownloadTuning.slowLineCeilBps) {
    return DownloadTuning.slowLineCeilBps;
  }
  return quarter;
}

/// 停滞判定（旧 downloadStallVerdict 保留全口径）：
/// 零数据超时换线；尾部（剩余 ≤1MB）无新字节 5 秒即
/// 判停滞（用户定版，10 秒都偏长）；整线无进展超时；
/// 慢线相对阈值（有备选、未超换线次数、过冷却、剩余
/// 按当前速度 3 分钟下不完才换）；60 秒窗口平均低于
/// 8KB/s 判假活。慢线窗口与低速窗口独立计量。
DownloadStall downloadStallVerdict({
  required Duration lineElapsed,
  required bool hasNewData,
  required Duration sinceProgress,
  required Duration speedWindowElapsed,
  required int speedWindowBytes,
  Duration zeroByteTimeout = DownloadTuning.zeroByteSwitchTimeout,
  Duration stallTimeout = DownloadTuning.stallSwitchTimeout,
  Duration lowSpeedWindow = DownloadTuning.lowSpeedWindow,
  int lowestSpeedBps = DownloadTuning.lowestSpeedBps,
  bool hasAlternative = false,
  int remainingBytes = 0,
  int expectedBps = 0,
  int slowSwitchesUsed = 0,
  Duration sinceLastSlowSwitch = const Duration(days: 365),
  Duration slowLineWindow = DownloadTuning.slowLineWindow,
  Duration? slowWindowElapsed,
  int? slowWindowBytes,
}) {
  if (!hasNewData) {
    return lineElapsed >= zeroByteTimeout
        ? DownloadStall.zeroByte
        : DownloadStall.none;
  }
  final effectiveStall = (remainingBytes > 0 && remainingBytes <= 1024 * 1024)
      ? (stallTimeout < const Duration(seconds: 5)
            ? stallTimeout
            : const Duration(seconds: 5))
      : stallTimeout;
  if (sinceProgress >= effectiveStall) return DownloadStall.noProgress;
  final windowMs = speedWindowElapsed.inMilliseconds;
  final slowElapsed = slowWindowElapsed ?? speedWindowElapsed;
  final slowMs = slowElapsed.inMilliseconds;
  if (hasAlternative &&
      slowSwitchesUsed < DownloadTuning.slowLineMaxSwitches &&
      sinceLastSlowSwitch >= DownloadTuning.slowLineCooldown &&
      slowElapsed >= slowLineWindow &&
      slowMs > 0) {
    final avgBps = (slowWindowBytes ?? speedWindowBytes) * 1000 ~/ slowMs;
    final worthSwitching = remainingBytes <= 0 || remainingBytes > avgBps * 180;
    if (avgBps < slowLineThresholdBps(expectedBps) && worthSwitching) {
      return DownloadStall.slowLine;
    }
  }
  if (speedWindowElapsed >= lowSpeedWindow &&
      speedWindowBytes < lowestSpeedBps * windowMs ~/ 1000) {
    return DownloadStall.lowSpeed;
  }
  return DownloadStall.none;
}

/// 零字节换线时限（旧 zeroByteTimeoutFor 保留）：有备选
/// 线路时 10 秒无数据直接换下一条；无备选按直连/镜像、
/// 延迟、成功率、预期吞吐自适应长等，不误杀慢线。
Duration zeroByteTimeoutFor({
  required bool hasAlternative,
  required bool probeDone,
  bool isDirect = false,
  int? latencyMs,
  double successRate = 0.5,
  int expectedBps = 0,
}) {
  var base = isDirect ? 30.0 : 15.0;
  if (!hasAlternative && !isDirect) base = 20;
  if (latencyMs != null) {
    if (latencyMs < 0) {
      base *= 0.6;
    } else if (latencyMs <= 300) {
      base *= 0.7;
    } else if (latencyMs > 3000) {
      base *= 1.5;
    } else if (latencyMs > 1000) {
      base *= 1.25;
    }
  }
  if (successRate >= 0.8) {
    base *= 1.3;
  } else if (successRate < 0.3) {
    base *= 0.7;
  }
  if (expectedBps > 0 && expectedBps < 128 * 1024) base *= 1.25;
  final lo = isDirect ? 15.0 : 8.0;
  final hi = isDirect ? 45.0 : 25.0;
  final probeSec = base.clamp(lo, hi).round();
  final adaptive = probeDone ? probeSec * 2 : probeSec;
  if (hasAlternative && adaptive > 10) {
    return const Duration(seconds: 10);
  }
  return Duration(seconds: adaptive);
}
