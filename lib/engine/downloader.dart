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

import 'l10n.dart';
import 'network_qos.dart';
import 'update_logic.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' as crypto;

/// 下载失败分类（同类错误早停判定用）：本地写入错误与
/// 网络慢必须分开——本地问题换多少条线路都不会好，立即
/// 停并明示真实原因；网络慢/超时/滴漏是大陆慢网常态，
/// 不计入早停，保留分片继续换线/等待。
enum DownloadFailureKind {
  other,
  localWrite,
  htmlErrorPage,
  connectionRefused,
  dnsFailure,
  httpNotFound,
  slowNetwork,
}

class DownloadException implements Exception {
  DownloadException(
    this.message, {
    this.connectionFailure = false,
    this.transient = false,
    this.kind = DownloadFailureKind.other,
  });
  final String message;
  final DownloadFailureKind kind;

  /// 瞬时失败（HTTP 429/5xx）：本线路退避重试可能恢复，
  /// 不当确定性失败立即放弃（与探针 502/503/504 口径一致）。
  final bool transient;

  /// 是否为连接类失败（被拒绝/解析/握手/超时/中断）：UI 据此在
  /// 未启用镜像时提供「镜像重试」一键恢复，不靠文案匹配猜。
  final bool connectionFailure;
  @override
  String toString() => message;
}

/// 总大小未知时的硬上限：2 GiB。GitHub Release 单资产
/// 上限即 2 GiB，正常资产不会超过；总长未知（chunked
/// 200 / Content-Range 总长 '*'）时无此上限，坏镜像可
/// 无限灌数据把存储写满。已知总长不走此上限（由
/// expectedSize/探针总长逐字节校验封顶）。
const maxUnknownTotalDownloadBytes = 2 * 1024 * 1024 * 1024;

/// [bytes] 是否已越过未知总长硬上限（纯逻辑可单测）：
/// 仅总长未知（[knownTotal] ≤ 0）时适用。
bool exceedsUnknownTotalCap({required int knownTotal, required int bytes}) =>
    knownTotal <= 0 && bytes > maxUnknownTotalDownloadBytes;

/// 单连接/探针只接受 200 与（校验 Content-Range 的）206
/// （纯逻辑可单测）：204/其它 2xx 不是文件正文，判本线
/// 失败换线，且不得动已有 .part。
bool isAcceptedDownloadStatus(int status) => status == 200 || status == 206;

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

/// 响应体 capped reader（官方 StreamController 背压转发）：
/// 下游 pause（await-for 体内 await sink.flush 写盘）时
/// onPause 真暂停上游订阅，socket 停读、队列不无界堆
/// 运存；resume 时恢复并重新武装 idle 计时（慢盘 flush
/// 期间不误判无数据超时）。total 总时限照常计时封顶。
/// idle/total 任一超时取消上游订阅真断开，错误上抛。
Stream<List<int>> downloadBodyStream(
  Stream<List<int>> source, {
  required Duration idle,
  required Duration total,
}) {
  late StreamController<List<int>> controller;
  StreamSubscription<List<int>>? sub;
  Timer? idleTimer;
  Timer? totalTimer;
  var finished = false;

  void cleanup() {
    idleTimer?.cancel();
    totalTimer?.cancel();
  }

  void fail(Object error) {
    if (finished) return;
    finished = true;
    cleanup();
    final s = sub;
    sub = null;
    s?.cancel();
    if (!controller.isClosed) {
      controller.addError(error);
      controller.close();
    }
  }

  void armIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(
      idle,
      () => fail(TimeoutException('download body idle timeout', idle)),
    );
  }

  controller = StreamController<List<int>>(
    onListen: () {
      totalTimer = Timer(
        total,
        () => fail(TimeoutException('download body total timeout', total)),
      );
      armIdle();
      sub = source.listen(
        (chunk) {
          armIdle();
          if (!finished && !controller.isClosed) controller.add(chunk);
        },
        onError: fail,
        onDone: () {
          if (finished) return;
          finished = true;
          cleanup();
          if (!controller.isClosed) controller.close();
        },
      );
    },
    onPause: () {
      // 背压透传：下游写盘跟不上时停读上游；idle 计时
      // 同步暂停，resume 后重新武装，不误杀慢盘。
      idleTimer?.cancel();
      sub?.pause();
    },
    onResume: () {
      if (finished) return;
      armIdle();
      sub?.resume();
    },
    onCancel: () async {
      finished = true;
      cleanup();
      final s = sub;
      sub = null;
      await s?.cancel();
    },
  );
  return controller.stream;
}

/// 线程状态（真实 worker 状态，非动画猜测）：下载中 /
/// 重试退避或限流冷却 / 等待领块（尾部帮工待命）/ 完成。
enum DownloadThreadStatus { downloading, retrying, waiting, done }

/// 单线程真实进度快照（aria2 分段图 + IDM 线程明细口径，
/// clean-room 自写）：当前块区间、块内已下、该线程累计
/// 已下字节。单连接时只有一条，UI 明示单连接不假装多线程。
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

  /// 本线程实际收到的累计字节（续传基线不计入）。
  final int threadBytes;

  int get chunkSize => chunkEnd >= chunkStart ? chunkEnd - chunkStart + 1 : 0;
  double get chunkFraction =>
      chunkSize <= 0 ? 0 : (chunkReceived / chunkSize).clamp(0.0, 1.0);
}

/// 尾块再切分点（work stealing）：在飞块剩余超过
/// [minTailSplitBytes] 时，空闲线程切走后一半并行补齐；
/// 返回原线程应停下的绝对字节偏移（不含），不可切返回 null。
// 门槛须远小于典型块大小（256KB）：旧值与块大小相等，
// 块收到任意字节后剩余 <256KB 永远切不动，空闲线程
// 只能待命看慢尾拖满看门狗 60 秒（2027-01-01 反馈
// 「快完成卡一分钟」根因）。64KB 起切、帮工至少领
// 32KB，尾部可反复切分并行补齐。
const minTailSplitBytes = 64 * 1024;
int? tailSplitPoint({
  required int chunkStart,
  required int chunkEnd,
  required int chunkReceived,
}) {
  final remaining = chunkEnd - chunkStart + 1 - chunkReceived;
  if (remaining < minTailSplitBytes) return null;
  return chunkStart + chunkReceived + remaining ~/ 2;
}

/// 多线程小条完成图（纯逻辑可单测，防以后再出错）：
/// 固定 [cells] 格、每格是文件等分字节区间的完成比例
/// （aria2 bitfield 式，字节加权）。旧实现每块一条等宽
/// 条，尾块切分后半块与整块同宽、条数跳变，显示与真实
/// 进度对不上——小条一直出错的根因。切分前后同一已下
/// 字节集合算出的格值必须一致（回归断言锁住）。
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

/// segments 为各小块完成比例 0~1（单连接时单元素），供
/// 分段色块条显示；threads 为活跃 worker 真实快照；
/// phase 为 downloading/merging/verifying/done，合并与
/// 校验阶段 UI 显示阶段状态而非假卡 100%。

/// 有效进度（BUG-008）：换线后已作废分片字节不再计入，
/// 显示进度以当前有效字节为准，不用历史峰值钳制虚高；
/// 峰值只作状态文案/诊断，不冒充已下载量。
int effectiveDownloadedProgress(int actualBytes) =>
    actualBytes < 0 ? 0 : actualBytes;

/// 动态总量（BUG-009）：资产声明大小优先；未知时用引擎
/// 学到的总长，但学到的总长小于已下字节说明该总长已
/// 失效（换线/动态总量变化），判未知返回 0 显示不确定
/// 进度，绝不钳制成 100% 虚高。
int effectiveDownloadTotal({
  required int downloaded,
  required int reportedTotal,
  int assetSize = 0,
}) {
  if (assetSize > 0) return assetSize;
  if (reportedTotal > 0 && reportedTotal >= downloaded) {
    return reportedTotal;
  }
  return 0;
}

typedef DownloadProgress = void Function(
  int downloaded,
  int total,
  int speedBps,
  String status, [
  List<double> segments,
  List<DownloadThreadProgress> threads,
  String phase,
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
/// 真实连接数（纯逻辑）：设置值即目标，不按文件大小
/// 自适应降档；仅文件小到每片不足最小分片时按可切
/// 片数开（4MB 恰好 16 片开满 16，2MB 开 8 并如实
/// 显示）。服务器不支持 Range 时走单连接，不在此列。
int effectiveConnections(int total, int connections) {
  final want = connections.clamp(1, DownloadEngine.maxConnections);
  if (total <= 0) return want;
  final bySize = total ~/ DownloadEngine.minSegmentBytes;
  if (bySize < 1) return 1;
  return bySize < want ? bySize : want;
}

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
Duration backoffDelay(int attempt) {
  // 退避加随机抖动：多连接同秒重试不撞墙（aria2/OkHttp 同口径）。
  final base = math.min(1 << (attempt - 1), 8);
  final jitterMs = math.Random().nextInt(500);
  return Duration(seconds: base, milliseconds: jitterMs);
}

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
  if (e is HttpException) {
    return tr(
      '下载连接异常，已保留进度，可重试续传',
      'The download connection is abnormal and the progress has been retained. You can retry to resume the download.',
    );
  }
  if (e is FileSystemException) {
    // 给真实原因：旧文案一律「查存储空间」，权限/路径/
    // 同名目录占用等本地问题被误报成空间不足，用户无从
    // 处理、排查也看不到 errno。附系统错误与文件名。
    final code = e.osError?.errorCode;
    final osMessage = e.osError?.message ?? e.message;
    final name = (e.path ?? '').split('/').last;
    final where = name.isEmpty ? '' : '（$name）';
    if (code == 28) {
      return tr(
        '存储空间不足，写入失败$where：$osMessage（errno $code），请清理空间后重试',
        'Storage full, write failed$where: $osMessage (errno $code); free up space and retry',
      );
    }
    if (code == 13 || code == 1 || code == 30) {
      return tr(
        '没有写入权限，写入失败$where：$osMessage（errno $code），下载已改存本地无需权限，请检查存储状态后重试',
        'No write permission$where: $osMessage (errno $code); downloads now save locally without permission, check storage and retry',
      );
    }
    return tr(
      '本地写入文件失败$where：$osMessage${code == null ? '' : '（errno $code）'}，换线路也解决不了，请处理后重试',
      'Local file write failed$where: $osMessage${code == null ? '' : ' (errno $code)'}; switching lines will not help, fix it and retry',
    );
  }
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
      // 整线死亡（Godot 100MB 截图 0 字节就换线即此类
      // 误判风险）。降并发回队尾重试，见 _segmented。
      if (status == 403 ||
          status == 408 ||
          status == 416 ||
          status == 429 ||
          status == 618) {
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
  if (e is _RateLimited) return true;
  if (e is! HttpException) return false;
  final m = RegExp(r'(?:range not honored:|HTTP )\s*(\d{3})').firstMatch('$e');
  if (m == null) return false;
  final status = int.parse(m.group(1)!);
  return status == 403 ||
      status == 408 ||
      status == 416 ||
      status == 429 ||
      status == 618;
}

/// 是否连接类失败（供 UI 一键镜像重试判定）。
bool isConnectionFailure(Object e) =>
    (e is DownloadException && e.connectionFailure) ||
    e is SocketException ||
    e is TimeoutException ||
    e is HandshakeException ||
    e is HttpException;

/// 本地写入类 errno：空间满/无权限/只读/同名目录/路径
/// 不存在/文件名过长等，换线路不会好。其余文件系统错误
/// （如分片被并发清理的 ENOENT 竞态）不一概早停——但
/// ENOENT 在下载目录内同样多为本地路径问题，计入本地。
const localWriteErrnos = {1, 2, 13, 20, 21, 28, 30, 36, 39, 40};

/// 失败分类（纯逻辑可单测）：早停只认本地写入与确定性
/// 线路失败（拒绝/DNS/网页错误页/404）；超时/停滞/低速/
/// 连接重置归慢网络，绝不计入早停（大陆镜像普遍慢，
/// 慢但能下的线路不误杀）。
DownloadFailureKind downloadFailureKind(Object e) {
  if (e is DownloadException && e.kind != DownloadFailureKind.other) {
    return e.kind;
  }
  if (e is FileSystemException) {
    final code = e.osError?.errorCode;
    return (code == null || localWriteErrnos.contains(code))
        ? DownloadFailureKind.localWrite
        : DownloadFailureKind.other;
  }
  final text = '$e';
  if (e is SocketException || text.contains('SocketException')) {
    if (text.contains('Connection refused')) {
      return DownloadFailureKind.connectionRefused;
    }
    if (text.contains('Failed host lookup')) {
      return DownloadFailureKind.dnsFailure;
    }
    return DownloadFailureKind.slowNetwork;
  }
  if (e is TimeoutException || e is HandshakeException) {
    return DownloadFailureKind.slowNetwork;
  }
  if (text.contains('HTTP 404')) return DownloadFailureKind.httpNotFound;
  return DownloadFailureKind.other;
}

/// 连接被重置（RST）：直连多线程并发过高/中间设备重置
/// 的典型信号，降并发而不是判整线死亡（见 _segmented）。
bool isConnectionResetError(Object e) {
  final text = '$e';
  return text.contains('Connection reset') ||
      text.contains('Connection aborted') ||
      text.contains('Broken pipe');
}

/// 同类错误早停判定（纯逻辑可单测），防 126 条线路无
/// 意义轮换：本地写入错误 1 次即停；零进度下网页错误
/// 页连续 10 条停（镜像对该资产普遍回错误页，后面同类
/// 模板大概率同样失败）；零进度下确定性失败（拒绝/
/// DNS/网页/404）累计 30 条停并汇总。已有进度（分片
/// 保留续传）或慢网络失败不早停。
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

/// SHA-256：用现成 crypto 包（Dart 官方团队维护，BSD-3-Clause），
/// 不再自写哈希算法（lhj 定版：不要用自己写的代码，要用现成的）。
/// 保留 add/hexDigest 接口供合并 isolate 与测试使用。
class Sha256 {
  Sha256() {
    _sink = crypto.sha256.startChunkedConversion(
      _DigestSink((d) {
        _digest = d.toString();
      }),
    );
  }
  late final Sink<List<int>> _sink;
  String? _digest;
  bool _closed = false;

  void add(List<int> data) {
    if (_closed) throw StateError('Sha256 已取摘要，不能再 add');
    _sink.add(data);
  }

  String hexDigest() {
    if (!_closed) {
      _closed = true;
      _sink.close();
    }
    return _digest!;
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  _DigestSink(this._onDigest);
  final void Function(crypto.Digest) _onDigest;
  @override
  void add(crypto.Digest data) => _onDigest(data);
  @override
  void close() {}
}

Future<String> _sha256HexOfPath(String path) async {
  final sha = Sha256();
  await for (final chunk in File(path).openRead()) {
    sha.add(chunk);
  }
  return sha.hexDigest();
}

/// 文件哈希放后台 isolate 算：20MB 包 SHA 即使线性也要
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

/// 安装前校验编排（审计 P0）：算 digest 哈希 + 交
/// [installVerificationVerdict] 判定。已装更新无法获取
/// 签名直接通过；首次安装无锚点/不可读默认阻断待弹窗
/// 确认；不一致强警告；digest 硬阻断（见判定口径）。
/// 指纹由调用方经 PlatformBridge 读取后传入（引擎不
/// 依赖平台通道）：APK 指纹取 apkPackageInfo 的
/// signingFingerprints，已装/自身取
/// installedSigningFingerprints。state 接线点：下载完成
/// 拉起安装前、installLocalApk、installPendingInstall
/// 三处统一调本函数，allowed=false 时明示 reason 并
/// 保留安装包，不得拉起任何安装方式（含静默）。
Future<InstallVerification> verifyApkForInstall({
  required File file,
  required String expectedDigest,
  required Iterable<String> apkFingerprints,
  Iterable<String> installedFingerprints = const [],
  bool isSelfUpdate = false,
  Iterable<String> selfFingerprints = const [],
  bool userConfirmedUnverified = false,
  bool userConfirmedSignatureRisk = false,
  bool installedPackageKnown = false,
  bool allowUnverifiedFirstInstall = false,
  String apkPackageName = '',
  String installedPackageName = '',
}) async {
  final hasDigest = expectedDigest.trim().isNotEmpty;
  final digestMatches =
      hasDigest && await matchesSha256Digest(file, expectedDigest);
  return installVerificationVerdict(
    expectedDigest: expectedDigest,
    digestMatches: digestMatches,
    apkFingerprints: apkFingerprints,
    installedFingerprints: installedFingerprints,
    isSelfUpdate: isSelfUpdate,
    selfFingerprints: selfFingerprints,
    userConfirmedUnverified: userConfirmedUnverified,
    userConfirmedSignatureRisk: userConfirmedSignatureRisk,
    installedPackageKnown: installedPackageKnown,
    allowUnverifiedFirstInstall: allowUnverifiedFirstInstall,
    apkPackageName: apkPackageName,
    installedPackageName: installedPackageName,
  );
}

/// 下载地址明文 HTTP 判定（审计：下载器拒绝明文 HTTP）：
/// https 放行；http 仅当地址在用户自加线路明示标记集
/// [userApprovedPlainHttpUrls] 内（state 只把用户手动
/// 添加的自定义镜像线路放进来，内置镜像/资产直连永不
/// 标记），或回环地址（本机测试/本地服务，不出设备）。
/// 其余 scheme/host 缺失一律拒绝。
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

/// Range 被忽略回 200：[atStart] 为请求起点 0（可整段
/// 转单流重下）；起点 >0 只淘汰该段/该线路并保留已下
/// 分片换线续传，不把全部进度作废（公开同类案例：
/// 镜像忽略 Range 回整包）。
class _RangeIgnored implements Exception {
  const _RangeIgnored({this.atStart = false});
  final bool atStart;
}

/// 限流/签名过期类拒绝（403/618/429/503）：带
/// Retry-After 秒数，host 级退避后从原始 URL 重新拿
/// 302（签名链接约 5 分钟过期，零缓存重定向目标，
/// 缓存的签名 URL 逐条 403/618 回 HTML 页）。
class _RateLimited implements Exception {
  const _RateLimited(this.status, this.retryAfterSeconds);
  final int status;
  final int retryAfterSeconds;
  @override
  String toString() => 'range not honored: $status';
}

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
/// 可换镜像，但好线路偶发未响应不应频繁换节点（lhj
/// 2026-12-25 定版再放宽）：探针阶段 20s 无响应换线，
/// 探针已通但正文 45s 仍零数据才换线（冷镜像回源大文件
/// 首字节慢，不能与探针同限），中途整线
/// 45s 无任何新字节换线，60s 窗口平均低于 8KB/s 视为
/// 假活（滴漏保活）同样换线；545KB/s 这类好线路速度
/// 绝不因低速判定被误杀。单分片停滞而
/// 其他分片仍在进数据时不换线，只重开该分片（见 idleTimeout）。
enum DownloadStall { none, zeroByte, noProgress, lowSpeed, slowLine }

/// 低速相对阈值换线（2026-12-26 慢问题 P0）：旧判定只有
/// 60s 平均 <8KB/s，10-200KB/s 滴漏永不换线、几十 MB
/// 拖几十分钟。现持续 [DownloadEngine.slowLineWindow] 窗口
/// 平均低于阈值且有其他候选时换线：阈值取预期吞吐
/// （探针小样本评分）的 1/4 并钳制在 48-192KB/s，无预期
/// 用绝对下限 48KB/s。保守防震荡：剩余量按当前速度
/// 90 秒内能下完不换（快下完不折腾）、单次下载最多慢速
/// 换线 [DownloadEngine.slowLineMaxSwitches] 次、两次慢速
/// 换线间隔至少 [DownloadEngine.slowLineCooldown]；已下
/// 分片保留续传（digest 口径不变），换线不重下。无其他
/// 候选时不判 slowLine（换无可换），只保留 8KB/s 假活判定。
int slowLineThresholdBps(int expectedBps) {
  if (expectedBps <= 0) return DownloadEngine.slowLineFloorBps;
  final quarter = expectedBps ~/ 4;
  if (quarter < DownloadEngine.slowLineFloorBps) {
    return DownloadEngine.slowLineFloorBps;
  }
  if (quarter > DownloadEngine.slowLineCeilBps) {
    return DownloadEngine.slowLineCeilBps;
  }
  return quarter;
}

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
  bool hasAlternative = false,
  int remainingBytes = 0,
  int expectedBps = 0,
  int slowSwitchesUsed = 0,
  Duration sinceLastSlowSwitch = const Duration(days: 365),
  Duration slowLineWindow = DownloadEngine.slowLineWindow,

  /// 慢线窗口与低速假活窗口解耦计量：旧实现共用一个
  /// 窗口、到期按慢线窗口（更短）重置，低速 60 秒窗口
  /// 永远攒不满、lowSpeed 判定不可达。缺省与
  /// speedWindow 同值（旧调用/单测口径不变），看门狗
  /// 传各自独立的窗口。
  Duration? slowWindowElapsed,
  int? slowWindowBytes,
}) {
  if (!hasNewData) {
    return lineElapsed >= zeroByteTimeout
        ? DownloadStall.zeroByte
        : DownloadStall.none;
  }
  // 尾部（剩余 <=1MB）无新字节 5 秒即判停滞换线续传
  // （用户定版：10 秒都偏长），不等满 60 秒看门狗。
  final effectiveStall =
      (remainingBytes > 0 && remainingBytes <= 1024 * 1024)
      ? (stallTimeout < const Duration(seconds: 5)
            ? stallTimeout
            : const Duration(seconds: 5))
      : stallTimeout;
  if (sinceProgress >= effectiveStall) return DownloadStall.noProgress;
  final windowMs = speedWindowElapsed.inMilliseconds;
  final slowElapsed = slowWindowElapsed ?? speedWindowElapsed;
  final slowMs = slowElapsed.inMilliseconds;
  if (hasAlternative &&
      slowSwitchesUsed < DownloadEngine.slowLineMaxSwitches &&
      sinceLastSlowSwitch >= DownloadEngine.slowLineCooldown &&
      slowElapsed >= slowLineWindow &&
      slowMs > 0) {
    final avgBps = (slowWindowBytes ?? speedWindowBytes) * 1000 ~/ slowMs;
    // 剩余未知（0）按值得换处理；已知剩余且当前速度
    // 90 秒内能下完则不换，避免尾段换线冷启动更慢。
    // 大陆慢网：剩余按当前速度 3 分钟内能下完不换，
    // 换线冷启动+重新探针在慢镜像上往往更慢。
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

/// 零字节换线时限（纯逻辑可单测）：有其他候选线路时
/// 短超时 hedge——探针 8 秒无响应就换下一条，不在死线
/// 上干等 20 秒（更新卡 0% 主因）；无候选保留 20 秒。
/// 探针已通、正文零数据（镜像冷回源）有候选 20 秒、
/// 无候选 45 秒。
Duration zeroByteTimeoutFor({
  required bool hasAlternative,
  required bool probeDone,
  bool isDirect = false,
  int? latencyMs,
  double successRate = 0.5,
  int expectedBps = 0,
}) {
  // 自适应等待（用户定版按实际情况）：基准直连探针30s/
  // 正文60s、镜像15s/30s；快线短等、慢网长等、成功率高
  // 多等、测死/成功率低少等。钳制直连15-45s、镜像8-25s
  // （正文为探针2倍），滴漏换线另有看门狗不受影响。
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
  // 用户定版：有候选线路时 10 秒无数据直接换下一条，
  // 不在死线上干等（探针/正文同口径）；无候选保留
  // 自适应长等，换无可换不误杀慢线。
  if (hasAlternative && adaptive > 10) {
    return const Duration(seconds: 10);
  }
  return Duration(seconds: adaptive);
}

/// 是否官方直连地址（github.com / githubusercontent）。
bool isDirectDownloadUrl(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  return host == 'github.com' ||
      host.endsWith('.github.com') ||
      host.endsWith('.githubusercontent.com');
}

/// 竞速选线（参考 aria2 多源/迅雷多资源/Happy Eyeballs
/// 并行建连只学思路）：直连+镜像共 10 条同时下 64KB
/// 真实分片测速，限时 2 秒快速出结果，最快做多线程
/// 主力、其余按速度作备选，胜出分片复用进首分片不浪费。
const raceLineCount = 10;
const raceChunkBytes = 64 * 1024;

/// 竞速硬上限（用户定版缩短）：2 秒选最快主力尽快进
/// 多线程，竞速小片同步减到 64KB；够数/够快提前出
/// 结果，慢线不拖死已完成结果，未完成线仍作备选轮换。
const raceTimeout = Duration(milliseconds: 2000);

/// 竞速单节点实时进度：10 个节点固定 10 小条，每条是
/// 该节点独立进度条（已收字节/竞速分片 128KB），与
/// 多线程小条同式、只是条数固定（多线程条数不定）。
class RaceLineProgress {
  const RaceLineProgress({
    required this.url,
    this.received = 0,
    this.failed = false,
    this.done = false,
  });
  final String url;
  final int received;
  final bool failed;
  final bool done;
  double get fraction => (received / raceChunkBytes).clamp(0.0, 1.0);
  RaceLineProgress copyWith({int? received, bool? failed, bool? done}) =>
      RaceLineProgress(
        url: url,
        received: received ?? this.received,
        failed: failed ?? this.failed,
        done: done ?? this.done,
      );
}

/// 强 ETag 归一（纯函数）：去引号；弱 ETag（W/ 前缀）与
/// 空值返回空——弱 ETag 只保证语义等价、字节可不同，
/// 不能锚定续传/种子身份，也不能作 If-Range 校验器。
String strongEtagValue(String raw) {
  var etag = raw.trim();
  if (etag.startsWith('W/') || etag.startsWith('w/')) return '';
  if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
    etag = etag.substring(1, etag.length - 1);
  }
  return etag;
}

class RaceResult {
  const RaceResult(
    this.url,
    this.bps,
    this.bytes, {
    this.rangeEnd = -1,
    this.rangeTotal = 0,
    this.statusCode = 0,
    this.etag = '',
  });
  final String url;
  final int bps;
  final List<int> bytes;

  /// 竞速响应校验信息：206 的 Content-Range end/total
  /// 与状态码。seed 复用前据此复验，不拿未验字节覆盖
  /// 续传前缀。
  final int rangeEnd;
  final int rangeTotal;
  final int statusCode;

  /// 竞速响应 ETag（原样，强弱判定在 seedUsable 内做）。
  final String etag;

  /// seed 可否覆盖续传前缀（纯逻辑可单测）：必须 206、
  /// Content-Range 从 0 起且 end 覆盖全部 seed 字节、
  /// total 与期望一致（已知时）、APK 时 zip 头 PK。
  /// 200 整文件响应/范围对不上/网页字节一律不覆盖。
  bool seedUsable({
    required int expectedSize,
    required bool isApk,
    String expectedDigest = '',
    String probeEtag = '',
  }) {
    if (statusCode != 206 || bytes.isEmpty) return false;
    // 身份锚定：无 digest 且种子 ETag 与当前线路探针强
    // ETag 对不上（或任一缺失/弱 ETag）不复用——同大小
    // 不同内容的前缀拼进去无从校验。有 digest 时最终哈希
    // 强校验兜底，拼错必被拦截换线。
    if (expectedDigest.trim().isEmpty) {
      final seedEtag = strongEtagValue(etag);
      final lineEtag = strongEtagValue(probeEtag);
      if (seedEtag.isEmpty || lineEtag.isEmpty || seedEtag != lineEtag) {
        return false;
      }
    }
    if (rangeEnd < bytes.length - 1) return false;
    if (expectedSize > 0 && rangeTotal > 0 && rangeTotal != expectedSize) {
      return false;
    }
    if (isApk && (bytes.length < 2 || bytes[0] != 0x50 || bytes[1] != 0x4b)) {
      return false;
    }
    return true;
  }
}

/// 竞速结果排序：速度降序，同速保持原序（直连优先）。
List<RaceResult> rankRaceResults(List<RaceResult> results) {
  final indexed = [for (var i = 0; i < results.length; i++) (i, results[i])];
  indexed.sort((a, b) {
    final c = b.$2.bps.compareTo(a.$2.bps);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 竞速后线路顺序：胜出与测速通过的按速度在前，
/// 未测/失败的保持原序在后作备选（150 池不丢弃）。
List<String> reorderByRace(List<String> urls, List<RaceResult> results) {
  final ranked = rankRaceResults(results);
  final raced = {for (final r in ranked) r.url};
  return [
    for (final r in ranked) r.url,
    for (final u in urls)
      if (!raced.contains(u)) u,
  ];
}

/// 线路重排时平行表（expectedBps/延迟）同步重排：
/// 旧实现竞速/后台重排只动 urls，平行表按旧下标取，
/// 预期吞吐与延迟全错位到别的线路。按 url 对位搬运，
/// 缺失补 fallback。
List<T> reorderParallelByUrls<T>(
  List<String> oldUrls,
  List<String> newUrls,
  List<T> values,
  T fallback,
) {
  final byUrl = <String, T>{};
  for (var i = 0; i < oldUrls.length && i < values.length; i++) {
    byUrl.putIfAbsent(oldUrls[i], () => values[i]);
  }
  return [for (final u in newUrls) byUrl[u] ?? fallback];
}

class DownloadEngine {
  DownloadEngine({
    HttpClient Function()? clientFactory,
    this.userAgent = '',
    this.zeroByteSwitchTimeoutOverride,
    this.zeroByteAfterProbeTimeoutOverride,
    this.stallSwitchTimeoutOverride,
    this.lowSpeedWindowOverride,
    this.lowestSpeedBpsOverride,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;
  RaceResult? _raceSeed;

  /// 本轮完成标记：仅在大小/zip 头/digest 全部校验通过
  /// 后置位。线路失败时凭此+复验才可认成功，绝不凭
  /// 「dest 恰好同大小」假成功（同名旧文件/残缺拼接
  /// 同大小时旧逻辑直接放行坏包）。
  bool _completedThisRound = false;

  /// host 级限流退避截止时间：任一分片撞 403/618/429
  /// 带 Retry-After 时同 host 全部 worker 一起等，不
  /// 各自继续撞墙触发更严限流（竞速/多线程同类案例）。
  final Map<String, DateTime> _hostBackoffUntil = {};
  List<RaceResult> _raceResults = const [];
  List<RaceResult> get raceResults => _raceResults;
  List<RaceLineProgress> _raceProgress = const [];
  List<RaceLineProgress> get raceLines => _raceProgress;
  final String userAgent;

  /// 测试可注入更短的停滞窗口；生产一律用下方定版常量。
  final Duration? zeroByteSwitchTimeoutOverride;
  final Duration? zeroByteAfterProbeTimeoutOverride;
  final Duration? stallSwitchTimeoutOverride;
  final Duration? lowSpeedWindowOverride;
  final int? lowestSpeedBpsOverride;

  static const maxConnections = 128; // lhj 定版：多线程上限 128
  static const defaultConnections = 16; // lhj 定版：默认 16
  static const segmentThreshold = 4 * 1024 * 1024;

  /// 最小分片（aria2 --min-split-size 口径）：每片至少约
  /// 256KB，32MB 包开满 128 连接、4MB 包自动降到 16，
  /// 小文件不为凑线程数把分片切碎。
  static const minSegmentBytes = 256 * 1024;
  static const maxAttempts = 4; // 首试 + 3 次退避重试

  /// 单分片正文停滞超时：该分片 35s 无数据才断开重开。
  /// 多线程时单块偶发未响应不代表整线死亡，不能因一块
  /// 超时就关掉其他仍在进数据的连接频繁换节点。
  static const idleTimeout = Duration(seconds: 35);

  /// 响应体总时限（审计：capped reader + 总时限）：idle
  /// 超时只防「无数据」，滴漏保活可无限拖住一条响应；
  /// 分片响应（单块至多数 MB）总时限 30 分钟、单连接
  /// 整文件响应 2 小时，超时真取消订阅并断开连接，
  /// 已下分片保留续传。整线低速另有看门狗换线。
  static const segmentBodyTotalTimeout = Duration(minutes: 30);
  static const singleBodyTotalTimeout = Duration(hours: 2);

  /// 下载客户端连接池空闲回收时长（beta34 新增 90 秒）：
  /// 分片领块、退避重试、换线路的间隔内保留 keep-alive
  /// 连接，慢网下不必反复付 DNS+TCP+TLS 握手。与上方
  /// 单分片停滞 [idleTimeout] 是两回事，勿混用；只改
  /// 空闲回收，不改建连超时与并发上限。
  static const clientIdleTimeout = Duration(seconds: 90);

  /// 尾块停滞重开时限：尾部 5s 无新字节判停滞换线（用户定版连 10s 都偏长），
  /// 避免尾部好线路只是短暂未响应就被误杀换节点。
  static const tailIdleTimeout = Duration(seconds: 5);

  /// 整线停滞换线：已有数据后 60s 无任何新字节，才放弃
  /// 本线路切下一条；短暂未响应先等好线路恢复，真卡死
  /// 仍会在 60s 后换线，不会无限等。
  static const stallSwitchTimeout = Duration(seconds: 60);

  /// 低速假活窗口（curl --speed-time/aria2
  /// --lowest-speed-limit 口径）：60s 平均低于 8KB/s
  /// 视为线路假活（滴漏字节保活也骗不过），换新线路。
  static const lowSpeedWindow = Duration(seconds: 60);
  static const lowestSpeedBps = 8 * 1024;

  /// 低速相对阈值换线（见 [downloadStallVerdict]）：持续
  /// 30 秒窗口平均低于阈值（预期吞吐 1/4，钳制
  /// 48-192KB/s）且有其他候选才换；最多换 3 次、间隔
  /// 至少 45 秒冷却，防线路间震荡反复冷启动。
  static const slowLineWindow = Duration(seconds: 45);
  static const slowLineFloorBps = 24 * 1024;
  static const slowLineCeilBps = 192 * 1024;
  static const slowLineMaxSwitches = 3;
  static const slowLineCooldown = Duration(seconds: 90);

  /// 探针零响应切源时限：一条线路开始后 20 秒探针仍无
  /// 响应，才放弃该线路切下一个镜像源（直连不通时不
  /// 白等太久才走镜像）。
  static const zeroByteSwitchTimeout = Duration(seconds: 10);

  /// 探针已通、正文零数据切源时限：镜像冷回源大文件
  /// （如 Godot 100MB）首字节可能要等上游拉取，探针
  /// 成功已证明线路活着，给正文 45 秒再判死；旧实现
  /// 与探针同用 20 秒，探针/建连的更长等待全被看门狗
  /// 截断，0 字节就换线、九条线路轮流冷启动。
  static const zeroByteAfterProbeTimeout = Duration(seconds: 45);

  /// 首批即开满设置线程数（用户定版：默认 16 就是真跑
  /// 16，不慢启动、不自适应降到 8）。撞 403/429/RST
  /// 时限流降并发回队尾、退避后逐步恢复，客观限流
  /// 期间显示真实活跃线程数。
  static const initialWorkers = maxConnections;

  final Set<HttpClient> _activeClients = {};
  DownloadCancelToken? _token;

  /// 本次下载用户自加明文 HTTP 线路的明示标记集（见
  /// [isAllowedDownloadUrl]）：download() 入口注入，
  /// 重定向每一跳同样按此判定，https 降级 http 的
  /// 重定向不在标记集内一律拦截。
  Set<String> _approvedPlainHttpUrls = const {};

  /// 本线路已被停滞看门狗判定死亡（零数据/中途停滞/低速
  /// 假活）：重试循环据此立即放弃本线路切下一条，不再
  /// 重建连接把切镜像拖到几十秒后。
  bool _lineDead = false;
  DownloadStall _lineDeadStall = DownloadStall.none;
  int _lineDeadZeroByteSeconds = 10;

  String get _lineDeadMessage => switch (_lineDeadStall) {
    DownloadStall.noProgress => tr(
      '该线路下载停滞（60 秒无新数据），已换新线路',
      'This line stalled (no new data for 60 seconds); switched to a new line',
    ),
    DownloadStall.lowSpeed => tr(
      '该线路速度过低（持续低于 8KB/s），已换新线路',
      'This line is too slow (under 8KB/s); switched to a new line',
    ),
    DownloadStall.slowLine => tr(
      '该线路持续低速，已换新线路继续下载（已下部分保留）',
      'This line stayed slow; switched to a new line, keeping downloaded parts',
    ),
    _ => tr(
      '该线路 $_lineDeadZeroByteSeconds 秒内未下载到任何数据',
      'No data downloaded on this line within $_lineDeadZeroByteSeconds seconds',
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
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = clientIdleTimeout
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
    Set<String> userApprovedPlainHttpUrls = const {},

    /// 与 [urls] 平行的各线路预期吞吐（探针小样本评分，
    /// 0=未知）：低速相对阈值换线据此定阈值，缺省全未知
    /// 走 48KB/s 绝对下限。
    List<int> expectedBps = const [],
    List<int?> routeLatencies = const [],

    /// 后台测速完成后重排尚未尝试线路的回调：入参为
    /// 剩余线路，返回新序（须为同一集合）。引擎校验
    /// 集合一致并同步重排平行表后才采用；旧实现状态层
    /// 直接改 urls 列表，竞速后引擎已换新列表改了无效，
    /// 未竞速时又把已试线路排回队列重复尝试/跳过未试。
    List<String> Function(List<String> remaining)? reorderRemaining,
    required DownloadProgress onProgress,
  }) async {
    // digest 非空但畸形（算法未知/长度不对）：入口立即
    // fail-closed 抛错明示，不先把文件下完、逐线删包重试
    // 才失败，更不把无法校验的文件放行到安装链。空 digest
    // 是「无从校验」的既有口径，不在此拦截。
    if (expectedDigest.trim().isNotEmpty && !_isSha256Digest(expectedDigest)) {
      throw DownloadException(
        tr(
          '下载包校验信息格式不正确，已拒绝下载以免安装未校验文件',
          'The package digest is malformed (not sha256:<64 hex chars>); download refused so an unverified file is never installed',
        ),
      );
    }
    _token = cancelToken;
    _approvedPlainHttpUrls = userApprovedPlainHttpUrls;
    void onCancel() => _closeAllClients();
    cancelToken?._addListener(onCancel);
    // 下载优先：登记在跑，界面后台加载让路；下载本身不限速。
    NetworkQoS.downloadBegin();
    _completedThisRound = false;
    // 下次下载清空上次竞速缓存：竞速结果/小条/种子字节
    // 不带入新下载（旧竞速条残留显示、旧种子误复用）。
    _raceSeed = null;
    _raceResults = const [];
    _raceProgress = const [];
    // 重复线路去重（保序）：同一 URL 在直连/加速/镜像
    // 多处出现时只试一次，不无意义轮换；平行表同步。
    {
      final seen = <String>{};
      final deduped = <String>[];
      for (final u in urls) {
        if (seen.add(u)) deduped.add(u);
      }
      if (deduped.length != urls.length) {
        expectedBps = reorderParallelByUrls(urls, deduped, expectedBps, 0);
        routeLatencies = reorderParallelByUrls(
          urls,
          deduped,
          routeLatencies,
          null,
        );
        urls = deduped;
      }
    }
    try {
      try {
        await dest.parent.create(recursive: true);
        if (await FileSystemEntity.type(dest.path) ==
            FileSystemEntityType.directory) {
          throw FileSystemException(
            'destination is a directory',
            dest.path,
            const OSError('Is a directory', 21),
          );
        }
        // 本地可写预检：竞速/逐线试之前先确认下载目录
        // 能写，本地问题（空间/权限/路径）立即停明示，
        // 不让 126 条线路逐条撞同一本地错误（AdGuard
        // 录屏：写入失败与网页/拒绝混杂轮换到第 10 条）。
        final probeFile = File(
          '${dest.path}.writeprobe.${DateTime.now().microsecondsSinceEpoch}',
        );
        await probeFile.writeAsBytes(const [0], flush: true);
        await probeFile.delete();
      } on FileSystemException catch (e) {
        throw DownloadException(
          humanizeDownloadError(e),
          kind: DownloadFailureKind.localWrite,
        );
      }
      Object? lastError;
      var consecutiveHtml = 0;
      var deterministicFailures = 0;
      var lastDownloaded = 0;
      void progress(
        int downloaded,
        int total,
        int speedBps,
        String status, [
        List<double> segments = const [],
        List<DownloadThreadProgress> threads = const [],
        String phase = 'downloading',
      ]) {
        // 有效进度（BUG-008）：换线后作废分片字节不计入，
        // 显示以当前有效字节为准如实回落，不用历史峰值
        // 钳制虚高；lastDownloaded 只记峰值供早停判定。
        if (downloaded > lastDownloaded) lastDownloaded = downloaded;
        onProgress(
          effectiveDownloadedProgress(downloaded),
          total,
          speedBps,
          status,
          segments,
          threads,
          phase,
        );
      }

      // 低速换线记账（跨线路）：次数封顶+冷却防震荡，
      // 见 downloadStallVerdict 的 slowLine 口径。
      var slowSwitchesUsed = 0;
      // 竞速选线：大文件多线路时先竞速 10 条，胜出主力、
      // 其余备选；竞速失败/超时不阻塞，按原序直连优先。
      if (urls.length > 1 && expectedSize >= 1024 * 1024) {
        try {
          final raced = await _raceLines(urls, expectedSize, progress);
          if (raced.isNotEmpty) {
            final reordered = reorderByRace(urls, raced);
            expectedBps = reorderParallelByUrls(
              urls,
              reordered,
              expectedBps,
              0,
            );
            routeLatencies = reorderParallelByUrls(
              urls,
              reordered,
              routeLatencies,
              null,
            );
            urls = reordered;
            _raceResults = rankRaceResults(raced);
            // 竞速与多线程结合复用：种子取已完成线路中
            // 字节最长的一份前缀（胜出线可能只下部分、
            // 慢线反而下满 128KB），写入首分片续传起点，
            // 竞速字节不浪费；同长取速度快者。
            final bySeed = [...raced]
              ..sort((a, b) {
                final byBytes = b.bytes.length.compareTo(a.bytes.length);
                return byBytes != 0 ? byBytes : b.bps.compareTo(a.bps);
              });
            _raceSeed = bySeed.first;
          }
        } catch (_) {}
      }
      DateTime? lastSlowSwitchAt;
      for (var i = 0; i < urls.length; i++) {
        cancelToken?.throwIfCancelled();
        if (i > 0 && reorderRemaining != null) {
          try {
            final remaining = urls.sublist(i);
            final proposed = reorderRemaining(List.of(remaining));
            final remainingSet = remaining.toSet();
            if (proposed.length == remaining.length &&
                proposed.toSet().length == proposed.length &&
                proposed.every(remainingSet.contains)) {
              final head = urls.sublist(0, i);
              final next = [...head, ...proposed];
              expectedBps = reorderParallelByUrls(urls, next, expectedBps, 0);
              routeLatencies = reorderParallelByUrls(
                urls,
                next,
                routeLatencies,
                null,
              );
              urls = next;
            }
          } catch (_) {}
        }
        final uri = Uri.tryParse(urls[i]);
        if (!isAllowedDownloadUrl(
          urls[i],
          userApprovedPlainHttpUrls: userApprovedPlainHttpUrls,
        )) {
          // 明文 HTTP 默认拒绝（用户自加线路须经
          // userApprovedPlainHttpUrls 明示标记）：不发
          // 请求、不静默降级，原因明示给用户。
          lastError = DownloadException(
            uri?.scheme == 'http'
                ? tr(
                    '该线路是明文 HTTP，已拒绝（仅用户自加并确认的 HTTP 线路可用），已跳过',
                    'This line uses plain HTTP and was refused (only user-added, explicitly approved HTTP lines are allowed); skipped',
                  )
                : tr(
                    '下载地址不合法，已跳过该线路',
                    'The download address is illegal and the line has been skipped',
                  ),
          );
          continue;
        }
        try {
          final file = await _downloadFrom(
            urls[i],
            dest,
            expectedSize: expectedSize,
            expectedDigest: expectedDigest,
            onProgress: progress,
            connections: connections.clamp(1, maxConnections),
            status: tr(
              '第 ${i + 1}/${urls.length} 条线路（${uri?.host ?? ''}）下载中，零数据等待上限 ${zeroByteTimeoutFor(hasAlternative: i + 1 < urls.length, probeDone: false, isDirect: isDirectDownloadUrl(urls[i])).inSeconds} 秒',
              'Downloading on line ${i + 1}/${urls.length} (${uri?.host ?? ''}), zero-data wait up to ${zeroByteTimeoutFor(hasAlternative: i + 1 < urls.length, probeDone: false, isDirect: isDirectDownloadUrl(urls[i])).inSeconds}s',
            ),
            hasAlternative: i + 1 < urls.length,
            expectedBps: i < expectedBps.length ? expectedBps[i] : 0,
            routeLatencyMs: i < routeLatencies.length
                ? routeLatencies[i]
                : null,
            slowSwitchesUsed: slowSwitchesUsed,
            sinceLastSlowSwitch: lastSlowSwitchAt == null
                ? const Duration(days: 365)
                : DateTime.now().difference(lastSlowSwitchAt),
          );
          // 校验完成瞬间用户取消：不假报成功，抛取消
          // （文件已完整落盘保留，调用方按取消处理）。
          cancelToken?.throwIfCancelled();
          return file;
        } on DownloadCancelledException {
          rethrow;
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) {
            throw DownloadCancelledException();
          }
          // 100% 后偶发失败不得换线重下，但认成功必须
          // 本轮完成标记（大小/zip/digest 已全验）+ 现场
          // 复验 digest/zip 头：旧逻辑任一线路失败时只要
          // dest 恰好同大小就假成功，同名旧包/同大小坏包
          // 被直接放行到安装链。
          if (_completedThisRound &&
              expectedSize > 0 &&
              await dest.exists() &&
              await dest.length() == expectedSize &&
              await matchesSha256Digest(dest, expectedDigest) &&
              (!dest.path.toLowerCase().endsWith('.apk') ||
                  await hasZipHeader(dest))) {
            return dest;
          }
          lastError = e;
          // 同类错误早停：本地写入立即停；零进度网页
          // 错误页连续/确定性失败累计到阈值停并汇总，
          // 不轮换完 126 条。慢网络失败不计数。
          final kind = downloadFailureKind(e);
          consecutiveHtml = kind == DownloadFailureKind.htmlErrorPage
              ? consecutiveHtml + 1
              : 0;
          if (isDeterministicFailureKind(kind)) deterministicFailures++;
          final earlyStop = downloadEarlyStopVerdict(
            kind: kind,
            consecutiveHtml: consecutiveHtml,
            deterministicFailures: deterministicFailures,
            downloadedBytes: lastDownloaded,
          );
          if (earlyStop == DownloadEarlyStop.localWrite) {
            throw DownloadException(
              tr(
                '本地写入失败，已停止下载（换线路解决不了）：${humanizeDownloadError(e)}',
                'Local write failed; download stopped (switching lines will not help): ${humanizeDownloadError(e)}',
              ),
              kind: DownloadFailureKind.localWrite,
            );
          }
          if (earlyStop == DownloadEarlyStop.htmlErrorPages) {
            throw DownloadException(
              tr(
                '连续 $consecutiveHtml 条镜像返回的都是网页而非安装包（镜像对该文件普遍失效），已停止逐条尝试；可稍后重试或换网络，进度已保留',
                '$consecutiveHtml mirrors in a row returned a web page instead of the package; stopped trying line by line. Retry later or change network; progress kept',
              ),
              connectionFailure: true,
              kind: DownloadFailureKind.htmlErrorPage,
            );
          }
          if (earlyStop == DownloadEarlyStop.deterministic) {
            throw DownloadException(
              tr(
                '已尝试 $deterministicFailures 条线路均确定性失败（连接被拒绝/域名解析/网页错误页/地址不存在），零数据，已停止逐条尝试剩余线路；请检查网络后重试，进度已保留',
                '$deterministicFailures lines failed deterministically (refused/DNS/web page/not found) with no data; stopped trying the remaining lines. Check the network and retry; progress kept',
              ),
              connectionFailure: true,
            );
          }
          if (_lineDeadStall == DownloadStall.slowLine) {
            slowSwitchesUsed++;
            lastSlowSwitchAt = DateTime.now();
          }
          if (i + 1 < urls.length) {
            onProgress(
              lastDownloaded,
              expectedSize,
              0,
              // 失败原因必须明示：旧文案只说「该线路失败」，
              // 0 字节换线时用户与排查都看不到是限流、
              // 超时还是大小对不上，只能猜代码坏了。
              tr(
                '该线路失败（${humanizeDownloadError(e)}），正在切换到下一条线路（${i + 2}/${urls.length}）…',
                'This line failed (${humanizeDownloadError(e)}); switching to the next line (${i + 2}/${urls.length})…',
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
      NetworkQoS.downloadEnd();
      cancelToken?._removeListener(onCancel);
      _closeAllClients();
      _token = null;
      _approvedPlainHttpUrls = const {};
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
    bool hasAlternative = false,
    int expectedBps = 0,
    int? routeLatencyMs,
    int slowSwitchesUsed = 0,
    Duration sinceLastSlowSwitch = const Duration(days: 365),
  }) async {
    // 停滞看门狗（探针+正文全程）：探针 20 秒无响应、
    // 探针已通正文 45 秒零数据、中途整线 45 秒无新
    // 字节、60 秒平均低于 8KB/s，
    // 任一命中立即断开本线路全部连接并抛连接类失败，
    // 外层切下一条新线路继续下（有 digest 时保留分片）。
    // 旧实现只有开头 5 秒零数据，中途卡住要等单分片
    // 30 秒超时×4 次重试，进度条长时间不动也不换线。
    _ProgressTracker? trackerRef;
    var tripped = false;
    _lineDead = false;
    _lineDeadStall = DownloadStall.none;
    _lineDeadZeroByteSeconds = 10;
    final startedAt = DateTime.now();
    var zeroByteStartedAt = startedAt;
    // 本轮新字节计数（tracker.roundBytes）：续传时
    // Range 被忽略整段重下，绝对进度会回落到续传基线
    // 以下，旧口径 hasNewData 恒假、零数据看门狗误杀
    // 正在进数据的线路。窗口/停滞一律按本轮新字节计。
    int? lastBytes;
    var lastProgressAt = startedAt;
    int? windowBytes;
    var windowStartedAt = startedAt;
    int? slowWindowBytes;
    var slowWindowStartedAt = startedAt;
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
          lastBytes = trk.roundBytes;
          lastProgressAt = now;
          windowBytes = trk.roundBytes;
          windowStartedAt = now;
          slowWindowBytes = trk.roundBytes;
          slowWindowStartedAt = now;
        } else if (trk.roundBytes > lastBytes!) {
          lastBytes = trk.roundBytes;
          lastProgressAt = now;
        }
      }
      final verdict = downloadStallVerdict(
        lineElapsed: now.difference(
          trackerRef == null ? startedAt : zeroByteStartedAt,
        ),
        hasNewData: hasNewData,
        sinceProgress: now.difference(lastProgressAt),
        speedWindowElapsed: now.difference(windowStartedAt),
        speedWindowBytes: hasNewData && windowBytes != null
            ? trk.roundBytes - windowBytes!
            : 0,
        slowWindowElapsed: now.difference(slowWindowStartedAt),
        slowWindowBytes: hasNewData && slowWindowBytes != null
            ? trk.roundBytes - slowWindowBytes!
            : 0,
        slowLineWindow: lowSpeedWindowOverride ?? slowLineWindow,
        zeroByteTimeout: trk == null
            ? (zeroByteSwitchTimeoutOverride ??
                  zeroByteTimeoutFor(
                    hasAlternative: hasAlternative,
                    probeDone: false,
                    isDirect: isDirectDownloadUrl(url),
                    latencyMs: routeLatencyMs,
                    successRate: routeLatencyMs == null
                        ? 0.5
                        : (routeLatencyMs >= 0 ? 0.9 : 0.2),
                    expectedBps: expectedBps,
                  ))
            : (zeroByteAfterProbeTimeoutOverride ??
                  zeroByteTimeoutFor(
                    hasAlternative: hasAlternative,
                    probeDone: true,
                    isDirect: isDirectDownloadUrl(url),
                    latencyMs: routeLatencyMs,
                    successRate: routeLatencyMs == null
                        ? 0.5
                        : (routeLatencyMs >= 0 ? 0.9 : 0.2),
                    expectedBps: expectedBps,
                  )),
        stallTimeout: stallSwitchTimeoutOverride ?? stallSwitchTimeout,
        lowSpeedWindow: lowSpeedWindowOverride ?? lowSpeedWindow,
        lowestSpeedBps: lowestSpeedBpsOverride ?? lowestSpeedBps,
        hasAlternative: hasAlternative,
        remainingBytes: hasNewData && trk.total > trk.downloaded
            ? trk.total - trk.downloaded
            : 0,
        expectedBps: expectedBps,
        slowSwitchesUsed: slowSwitchesUsed,
        sinceLastSlowSwitch: sinceLastSlowSwitch + now.difference(startedAt),
      );
      if (verdict != DownloadStall.none) {
        tripped = true;
        _lineDead = true;
        _lineDeadStall = verdict;
        _lineDeadZeroByteSeconds =
            (trk == null
                    ? (zeroByteSwitchTimeoutOverride ??
                          zeroByteTimeoutFor(
                            hasAlternative: hasAlternative,
                            probeDone: false,
                          ))
                    : (zeroByteAfterProbeTimeoutOverride ??
                          zeroByteTimeoutFor(
                            hasAlternative: hasAlternative,
                            probeDone: true,
                          )))
                .inSeconds;
        _closeAllClients();
        return;
      }
      // 两窗口独立滚动（解耦）：慢线窗口到期只重置慢线
      // 窗口，低速假活 60 秒窗口照常攒满判定，不再被
      // 更短的慢线窗口重置到不可达。测试注入窗口时两
      // 口径同用注入值。
      if (hasNewData &&
          now.difference(slowWindowStartedAt) >=
              (lowSpeedWindowOverride ?? slowLineWindow)) {
        slowWindowBytes = trk.roundBytes;
        slowWindowStartedAt = now;
      }
      if (hasNewData &&
          now.difference(windowStartedAt) >=
              (lowSpeedWindowOverride ?? lowSpeedWindow)) {
        windowBytes = trk.roundBytes;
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
        onTracker: (trk) {
          trackerRef = trk;
          // 正文零数据 45 秒从探针通过起算，不吃探针耗时。
          zeroByteStartedAt = DateTime.now();
        },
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

  /// 10 条线路同时下 128KB 真实分片竞速，整体限时
  /// [raceTimeout] 快速出结果；失败线路淘汰不阻塞。
  Future<List<RaceResult>> _raceLines(
    List<String> urls,
    int expectedSize,
    DownloadProgress onProgress,
  ) async {
    final candidates = urls
        .where((u) => _urlAllowed(u))
        .take(raceLineCount)
        .toList();
    if (candidates.length < 2) return const [];
    // 固定 10 节点 10 小条实时进度（候选不足 10 时按
    // 实际节点数）：每条独立进度=已收/128KB。
    _raceProgress = [for (final u in candidates) RaceLineProgress(url: u)];
    var lastEmitMs = 0;
    final emitWatch = Stopwatch()..start();
    void emitRace({bool force = false}) {
      final now = emitWatch.elapsedMilliseconds;
      if (!force && now - lastEmitMs < 100) return;
      lastEmitMs = now;
      onProgress(
        0,
        expectedSize,
        0,
        tr(
          '${candidates.length} 条线路竞速选线中…',
          'Racing ${candidates.length} lines to pick the fastest…',
        ),
        const [],
        const [],
        'downloading',
      );
    }

    void updateLine(String url, {int? received, bool? failed, bool? done}) {
      final i = _raceProgress.indexWhere((e) => e.url == url);
      if (i < 0) return;
      final next = List.of(_raceProgress);
      next[i] = next[i].copyWith(
        received: received,
        failed: failed,
        done: done,
      );
      _raceProgress = next;
      emitRace(force: failed == true || done == true);
    }

    emitRace(force: true);
    final failures = <String>[];
    final completed = <RaceResult>[];
    final raceClients = <HttpClient>{};
    var finished = false;
    var settled = 0;
    final done = Completer<void>();
    void maybeFinish() {
      if (finished) return;
      // 够数（3 条）或已有明显快线（≥512KB/s 且至少 2 条
      // 对照）提前出结果，不等慢线拖满上限；全部 settle
      // 或硬上限到期用已完成结果，慢线不拖死全部。
      final best = completed.fold(0, (m, r) => r.bps > m ? r.bps : m);
      if (settled >= candidates.length ||
          completed.length >= 3 ||
          (completed.length >= 2 && best >= 512 * 1024)) {
        finished = true;
        if (!done.isCompleted) done.complete();
      }
    }

    Future<void> one(String url) async {
      final client = _newClient();
      raceClients.add(client);
      final sw = Stopwatch()..start();
      try {
        final response = await _openGet(
          client,
          url,
          range: 'bytes=0-${raceChunkBytes - 1}',
          timeout: raceTimeout,
        );
        if (response.statusCode != 206 && response.statusCode != 200) {
          updateLine(url, failed: true);
          return;
        }
        final ct = response.headers.contentType?.mimeType ?? '';
        if (ct.contains('text/html')) {
          updateLine(url, failed: true);
          return;
        }
        var rangeEnd = -1;
        var rangeTotal = 0;
        if (response.statusCode == 206) {
          final range = _parseContentRange(
            response.headers.value('content-range'),
          );
          if (range == null || range.start != 0) {
            updateLine(url, failed: true);
            return;
          }
          if (expectedSize > 0 &&
              range.total > 0 &&
              range.total != expectedSize) {
            updateLine(url, failed: true);
            return;
          }
          rangeEnd = range.end;
          rangeTotal = range.total;
        } else if (expectedSize > 0 &&
            response.contentLength > 0 &&
            response.contentLength != expectedSize) {
          updateLine(url, failed: true);
          return;
        }
        final bytes = <int>[];
        // 尾段速度：首包爆发后限速的线路全程平均会虚高，
        // 过半后单独计量尾段吞吐作排名速度。
        int? halfAtMs;
        var halfBytes = 0;
        await for (final chunk in response.timeout(raceTimeout)) {
          bytes.addAll(chunk);
          updateLine(url, received: bytes.length);
          if (halfAtMs == null && bytes.length >= raceChunkBytes ~/ 2) {
            halfAtMs = sw.elapsedMilliseconds;
            halfBytes = bytes.length;
          }
          if (bytes.length >= raceChunkBytes) break;
        }
        sw.stop();
        // 慢网宽容：8KB 起步即可排名（旧 16KB 把慢镜像
        // 全淘汰），seed 复用另有严格校验。
        if (bytes.length < 8 * 1024) {
          updateLine(url, failed: true);
          return;
        }
        final kept = bytes.take(raceChunkBytes).toList();
        updateLine(url, received: kept.length, done: true);
        var bps =
            (kept.length * 1000 / sw.elapsedMilliseconds.clamp(1, 1 << 30))
                .round();
        if (halfAtMs != null &&
            kept.length > halfBytes &&
            sw.elapsedMilliseconds > halfAtMs) {
          bps =
              ((kept.length - halfBytes) *
                      1000 /
                      (sw.elapsedMilliseconds - halfAtMs).clamp(1, 1 << 30))
                  .round();
        }
        if (!finished) {
          completed.add(
            RaceResult(
              url,
              bps,
              kept,
              rangeEnd: rangeEnd,
              rangeTotal: rangeTotal,
              statusCode: response.statusCode,
              etag: response.headers.value(HttpHeaders.etagHeader) ?? '',
            ),
          );
        }
      } catch (e) {
        updateLine(url, failed: true);
        if (!finished) {
          // 竞速淘汰也要明示失败原因与主机，不静默丢线。
          final msg = tr(
            '该线路失败（${Uri.tryParse(url)?.host ?? url}：${humanizeDownloadError(e)}），竞速已淘汰',
            'Line failed (${Uri.tryParse(url)?.host ?? url}: ${humanizeDownloadError(e)}); eliminated in race',
          );
          failures.add(msg);
          onProgress(
            0,
            expectedSize,
            0,
            msg,
            const [],
            const [],
            'downloading',
          );
        }
      } finally {
        raceClients.remove(client);
        _closeClient(client);
        settled++;
        maybeFinish();
      }
    }

    // 对冲式竞速：先行 5 条（直连+Top 镜像），未出
    // 结果每 250ms 加码一条，避免慢网下 10 线同时抢
    // 带宽互相拖慢、还触发镜像限流。
    unawaited(() async {
      for (var i = 0; i < candidates.length; i++) {
        if (finished) return;
        unawaited(one(candidates[i]));
        if (i >= 4 && i + 1 < candidates.length) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      }
    }());
    await done.future.timeout(raceTimeout, onTimeout: () {});
    finished = true;
    // 竞速结束未完成的线路（慢线/未启动对冲线）一律标
    // 淘汰：旧实现留 received=0 未失败，UI 轨道融卡底
    // 整条不可见，10 条只见 7 条。
    _raceProgress = [
      for (final line in _raceProgress)
        line.done || line.failed ? line : line.copyWith(failed: true),
    ];
    // 未完成竞速连接立即断开，不占带宽与正式下载抢。
    for (final client in List.of(raceClients)) {
      _closeClient(client);
    }
    if (failures.isNotEmpty && completed.isEmpty) {
      onProgress(
        0,
        expectedSize,
        0,
        failures.first,
        const [],
        const [],
        'downloading',
      );
    }
    return completed;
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
    final isApk = dest.path.toLowerCase().endsWith('.apk');
    if (isApk &&
        !probe.probeRejected &&
        probe.contentType.contains('text/html')) {
      throw DownloadException(
        tr(
          '该线路返回的是网页而非安装包（镜像错误页），已换线路',
          'This line returns a web page instead of an APK package (mirror error page). The line has been changed.',
        ),
        kind: DownloadFailureKind.htmlErrorPage,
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
    // 期望大小未知而探针报出超硬上限的总长：坏线路，
    // 在续传准备（可能删 .part）之前判失败换线。
    if (exceedsUnknownTotalCap(knownTotal: expectedSize, bytes: probe.total)) {
      throw DownloadException(
        tr(
          '该线路文件大小异常（${probe.total} 字节，超过未知总长上限），已换线路',
          'This line reported an abnormal file size (${probe.total} bytes, over the unknown-total cap); switching line',
        ),
      );
    }
    final total = probe.total > 0 ? probe.total : expectedSize;
    // 用户定版：设置 16 就真跑 16，不按文件大小自适应
    // 降到 8/4（旧大小封顶是 20 多 MB 包只跑 8 的根因）。
    // 仅客观无法开满时少开：文件小到每片不足最小分片
    // （256KB）时按片数开，界面显示真实连接数。
    final effective = connections.clamp(1, maxConnections);
    final actual = effectiveConnections(total, effective);
    final segmented =
        probe.rangeSupported && total >= segmentThreshold && actual > 1;
    // 小块队列规划（见 planChunks）：块数多于连接数，
    // actual 条连接领块下载，尾部不被一条慢连接拖住。
    final segments = segmented
        ? planChunks(total, effective)
        : [(start: 0, end: total - 1)];
    await _prepareResume(dest, url, total, probe, segments, expectedDigest);
    // 竞速胜出分片复用：写入首分片作续传起点，不浪费。
    // 覆盖前严格复验（206/Content-Range end/total/zip
    // 头）：未验字节绝不覆盖已有续传前缀，200 整包/
    // 网页/范围对不上的竞速字节直接弃用走正常分片。
    final seed = _raceSeed;
    // 种子是同一文件前缀：胜出线失败换备选线时仍可复用
    // （严格复验 206/总长/zip 头不变，最终 digest 兜底），
    // 不因换线把竞速字节整份丢弃重下。
    if (seed != null &&
        seed.seedUsable(
          expectedSize: total,
          isApk: isApk,
          expectedDigest: expectedDigest,
          probeEtag: probe.etag,
        )) {
      try {
        final firstPart = File(
          segmented ? '${dest.path}.part0' : '${dest.path}.part',
        );
        final existing = await firstPart.exists()
            ? await firstPart.length()
            : 0;
        if (existing < seed.bytes.length &&
            seed.bytes.length <= segments.first.end + 1) {
          await firstPart.writeAsBytes(seed.bytes, flush: true);
        }
      } catch (_) {}
      _raceSeed = null;
    } else if (seed != null) {
      _raceSeed = null;
    }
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
      Future<String?> runSegmented(int workers) => _segmented(
        url,
        dest,
        total,
        segments,
        tracker,
        workers: workers,
        wantHash: _isSha256Digest(expectedDigest),
        etag: probe.etag,
      );
      try {
        try {
          mergedHash = await runSegmented(actual);
        } catch (e) {
          // 直连/镜像多线程被 RST/限流打断：同线路降并发
          // 重试一次，保留已下分片续传，不直接整线放弃
          // 换镜像从头冷启动。取消/看门狗判死不重试。
          if (e is _RangeIgnored ||
              _lineDead ||
              e is DownloadCancelledException ||
              !(isConnectionResetError(e) || isRateLimitLineError(e))) {
            rethrow;
          }
          mergedHash = await runSegmented(2);
        }
      } on _RangeIgnored catch (e) {
        if (!e.atStart) {
          // 中途（起点 >0）忽略 Range：只淘汰该线路，
          // 已下分片与 meta 保留，换线凭 digest 续传；
          // 不把全部进度作废整段重下。
          throw DownloadException(
            tr(
              '该线路中途忽略分片请求（返回整包），已保留已下分片并换线路续传',
              'This line ignored a range request mid-download (returned the whole file); downloaded parts kept, switching line to resume',
            ),
            connectionFailure: true,
          );
        }
        // 起点 0 忽略 Range：不拼接，整段单连接重下。
        await _discardParts(dest);
        await _writeMeta(dest, url, total, probe, [
          (start: 0, end: total - 1),
        ], expectedDigest);
        await _single(url, dest, total, tracker, etag: probe.etag);
      }
    } else {
      await _single(url, dest, total, tracker, etag: probe.etag);
    }
    final length = await dest.length();
    // 校验前先发 progress 状态：大小/zip 头/digest 校验
    // （单连接还要整文件算哈希）期间界面明示「正在校验」，
    // 不停在下载中/合并中让人以为卡死。
    tracker.emit(
      length,
      force: true,
      phase: 'verifying',
      status: tr('下载完成，正在校验…', 'Download complete, verifying…'),
    );
    if (total > 0 && length != total) {
      throw DownloadException(
        tr(
          '下载文件大小对不上（$length/$total），已保留进度可重试',
          'The download file size does not match ($length/$total). The progress has been retained and you can try again.',
        ),
      );
    }
    if (isApk && !await hasZipHeader(dest)) {
      // 删 dest 后复核：删不净不得声称已删除（残留坏包
      // 会被当成下载完成的文件），如实告知保留并换线，
      // 下一条线路落盘时会覆盖它。
      final deleted = await _deleteDestVerified(dest);
      await _deleteMeta(dest);
      throw DownloadException(
        deleted
            ? tr(
                '下载到的不是有效的安装包（可能是镜像错误页），已删除，请换线路重试',
                'The downloaded APK package is not a valid one (it may be a mirror error page) and has been deleted. Please change the line and try again.',
              )
            : tr(
                '下载到的不是有效的安装包（可能是镜像错误页），且删除失败文件仍保留，请换线路重试覆盖',
                'The downloaded APK package is not a valid one (it may be a mirror error page) and could not be deleted; the file is kept. Please change the line and try again to overwrite it.',
              ),
        kind: DownloadFailureKind.htmlErrorPage,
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
      // 删 dest 后复核：哈希不符的坏包删不净时不得声称
      // 已删除，残留文件靠下一条线路覆盖、全线失败时
      // 如实告知仍保留，避免被误当可用安装包。
      final deleted = await _deleteDestVerified(dest);
      await _discardParts(dest);
      await _deleteMeta(dest);
      throw DownloadException(
        deleted
            ? tr(
                '该线路下载包哈希校验失败（与 GitHub 公布的校验值不一致），已删除并换线路',
                'Hash verification failed for this line (digest mismatch); deleted and switching line',
              )
            : tr(
                '该线路下载包哈希校验失败（与 GitHub 公布的校验值不一致），且删除失败文件仍保留，换线路重试覆盖',
                'Hash verification failed for this line (digest mismatch) and the file could not be deleted; it is kept, switching line to overwrite it',
              ),
      );
    }
    await _deleteMeta(dest);
    // 大小/zip 头/digest 全验通过才置本轮完成标记。
    _completedThisRound = true;
    _token?.throwIfCancelled();
    tracker.emit(
      length,
      force: true,
      phase: 'done',
      status: tr('下载完成', 'Download complete'),
    );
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

  /// 删除续传 meta：尽力而为，失败不判下载失败——成功
  /// 路径上文件已校验落盘，meta 删不掉只是残留一份下次
  /// 会被 _writeMeta 覆盖的身份记录；失败路径上更不得
  /// 用 meta 删除异常盖掉真正的下载失败原因。
  Future<void> _deleteMeta(File dest) async {
    try {
      final meta = _metaFile(dest);
      if (await meta.exists()) await meta.delete();
    } catch (e) {
      // ignore: avoid_print
      print('delete meta failed ${dest.path}: $e');
    }
  }

  /// 尽力删除清理类文件（合并后的分片/.part 副本）：
  /// 失败只记录不抛，清理失败不得把已落盘的下载判失败。
  Future<void> _deleteFileBestEffort(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (e) {
      // ignore: avoid_print
      print('cleanup delete failed ${file.path}: $e');
    }
  }

  /// 删除 dest 并复核是否真删净（删后仍 exists 视为未删，
  /// 不凭 delete 未抛异常就声称已删除）。返回 true=已确认
  /// 不存在；false=仍残留，调用方须如实措辞/改走覆盖写，
  /// 不得把坏包当已删除、也不得 rename 撞残留文件。
  Future<bool> _deleteDestVerified(File dest) async {
    try {
      if (await dest.exists()) await dest.delete();
    } catch (e) {
      // ignore: avoid_print
      print('delete dest failed ${dest.path}: $e');
    }
    try {
      return !await dest.exists();
    } catch (_) {
      return false;
    }
  }

  /// 删除 dest 的全部续传分片（.part 与 .partN），不动 dest 本身。
  /// 返回是否全部删净；删不掉的残留分片绝不复用拼接。
  Future<bool> _discardParts(File dest) async {
    final parent = dest.parent;
    if (!await parent.exists()) return true;
    final prefix = '${dest.path}.part';
    var allDeleted = true;
    await for (final entity in parent.list()) {
      if (entity is File &&
          (entity.path == prefix ||
              RegExp('^${RegExp.escape(prefix)}\\d+\$')
                  .hasMatch(entity.path))) {
        try {
          await entity.delete();
        } catch (e) {
          allDeleted = false;
          // ignore: avoid_print
          print('discard part failed ${entity.path}: $e');
        }
      }
    }
    return allDeleted;
  }

  /// 强 ETag 归一：去引号；弱 ETag（W/ 前缀）与空值
  /// 返回空串，不作续传身份锚点。
  static String _strongEtag(String raw) {
    var etag = raw.trim();
    if (etag.startsWith('W/') || etag.startsWith('w/')) return '';
    if (etag.length >= 2 && etag.startsWith('"') && etag.endsWith('"')) {
      etag = etag.substring(1, etag.length - 1);
    }
    return etag;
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
            // 续传身份强度（审计：身份弱）：无 digest 时
            // 必须有强校验器锚定内容——强 ETag（非 W/ 弱
            // ETag，弱 ETag 只保证语义等价、字节可不同）
            // 相等，或 Last-Modified 非空相等。旧逻辑
            // ETag/Last-Modified 双双缺失时 ''=='' 也算
            // 身份一致，同 URL 同大小换内容会拼旧分片。
            // 有 digest 时哈希是最终锚点，校验器可缺失。
            final savedEtag = _strongEtag('${decoded['etag'] ?? ''}');
            final probeEtag = _strongEtag(probe.etag);
            final savedModified = '${decoded['lastModified'] ?? ''}'.trim();
            final probeModified = probe.lastModified.trim();
            final hasDigest = expectedDigest.trim().isNotEmpty;
            final validatorOk =
                hasDigest ||
                (savedEtag.isNotEmpty && savedEtag == probeEtag) ||
                (savedModified.isNotEmpty &&
                    savedModified == probeModified &&
                    // 强 ETag 存在却不一致时 Last-Modified
                    // 相同也不复用（内容已换的强信号）。
                    (savedEtag.isEmpty || probeEtag.isEmpty));
            reusable =
                (sameUrl || crossSourceWithDigest) &&
                decoded['total'] == total &&
                // 续传身份绑定 digest：同 URL/同大小但目标包已换
                // （新版资产复用旧分片）时旧分片作废；旧元数据
                // 无 digest 字段而本次有 digest 也不复用。
                (decoded['digest'] ?? '') ==
                    expectedDigest.trim().toLowerCase() &&
                validatorOk &&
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
    if (!reusable && !await _discardParts(dest)) {
      // 残留分片清理失败：强制重下也无法保证不拼旧片，
      // 明示失败停下，绝不带残留分片继续下载拼错包。
      throw DownloadException(
        tr(
          '旧下载分片清理失败，已停止下载以免拼错文件，请清理下载目录后重试',
          'Old download parts could not be cleaned; stopped to avoid assembling a corrupt file. Clear the download folder and retry',
        ),
      );
    }
    await _writeMeta(dest, url, total, probe, segments, expectedDigest);
  }

  bool _urlAllowed(String url) => isAllowedDownloadUrl(
    url,
    userApprovedPlainHttpUrls: _approvedPlainHttpUrls,
  );

  /// 发 GET 并手动跟随重定向（至多 5 跳）：每次都从
  /// 原始 URL 重新拿 302，零缓存重定向目标——GitHub
  /// 签名链接约 5 分钟过期，缓存的签名 URL 过期后逐
  /// 条 403/618 回 HTML 页（公开同类案例）。每一跳目标
  /// 都过 [isAllowedDownloadUrl]，https 重定向降级到
  /// 未标记的明文 http 在发请求前拦截（HttpClient 自动
  /// 跟随会静默降级）。Range 头逐跳保留。响应头等待
  /// 超时用 request.abort 真取消，不留悬空连接
  /// （Future.timeout 只放弃等待、请求仍在跑）。
  Future<HttpClientResponse> _openGet(
    HttpClient client,
    String url, {
    String? range,
    String ifRangeEtag = '',
    Duration timeout = idleTimeout,
  }) async {
    var current = url;
    for (var hop = 0; hop <= 5; hop++) {
      _token?.throwIfCancelled();
      if (!_urlAllowed(current)) {
        throw DownloadException(
          tr(
            '下载重定向到明文 HTTP 或不合法地址，已拦截该线路',
            'The download redirected to plain HTTP or an invalid address; this line was blocked',
          ),
        );
      }
      final request = await client.getUrl(Uri.parse(current)).timeout(timeout);
      request.followRedirects = false;
      // 拒压缩分段：Range 偏移必须是原始字节域，identity
      // 明确不要 gzip/br 压缩正文（autoUncompress=false
      // 只关解压不关请求协商）。
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (range != null) {
        request.headers.set(HttpHeaders.rangeHeader, range);
        // If-Range：探针强 ETag 锚定内容身份，文件在续传
        // 期间被换掉时服务器回 200 整包而非 206 拼接段，
        // 上层按 Range 被忽略处置（分片淘汰/单连接截断
        // 重下），绝不把新旧字节拼成坏包。弱 ETag 不作
        // 校验器（RFC 要求强校验器）。
        final strong = strongEtagValue(ifRangeEtag);
        if (strong.isNotEmpty) {
          request.headers.set(HttpHeaders.ifRangeHeader, '"$strong"');
        }
      }
      final response = await _closeRequestWithAbort(request, timeout);
      final status = response.statusCode;
      if (status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _drainCapped(response);
        if (location == null || location.isEmpty) return response;
        if (hop == 5) {
          throw const HttpException('too many redirects');
        }
        current = Uri.parse(current).resolve(location).toString();
        continue;
      }
      return response;
    }
    throw const HttpException('too many redirects');
  }

  Future<HttpClientResponse> _closeRequestWithAbort(
    HttpClientRequest request,
    Duration timeout,
  ) {
    final completer = Completer<HttpClientResponse>();
    final timer = Timer(timeout, () {
      // 真取消：abort 断开底层连接，不只是放弃等待。
      try {
        request.abort(TimeoutException('download response timeout', timeout));
      } catch (_) {}
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('download response timeout', timeout),
        );
      }
    });
    request.close().then(
      (response) {
        timer.cancel();
        if (!completer.isCompleted) completer.complete(response);
      },
      onError: (Object e) {
        timer.cancel();
        if (!completer.isCompleted) completer.completeError(e);
      },
    );
    return completer.future;
  }

  /// 有界排空响应体（重定向/错误页）：超过上限或超时
  /// 立即取消订阅断开，不让坏服务器用无限正文拖住连接。
  Future<void> _drainCapped(
    HttpClientResponse response, {
    int capBytes = 64 * 1024,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    var seen = 0;
    try {
      await for (final chunk in _bodyStream(
        response,
        idle: timeout,
        total: timeout,
      )) {
        seen += chunk.length;
        if (seen > capBytes) break;
      }
    } catch (_) {
      // 排空失败不影响重定向/错误判定，连接由上层回收。
    }
  }

  /// 响应体 capped reader：见 [downloadBodyStream]
  /// （背压 onPause/onResume 透传上游 + idle/total 双上限）。
  Stream<List<int>> _bodyStream(
    HttpClientResponse response, {
    required Duration idle,
    required Duration total,
  }) => downloadBodyStream(response, idle: idle, total: total);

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
      final response = await _openGet(
        client,
        url,
        range: 'bytes=0-0',
        timeout: const Duration(seconds: 30),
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
      if (status == 502 || status == 503 || status == 504 || status == 618) {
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
      if (status < 400 && !isAcceptedDownloadStatus(status)) {
        // 204/其它 2xx（及未跟随的 3xx）不是文件正文：
        // 判本线失败立即换线。必须在 _prepareResume 之前
        // 抛出——旧逻辑把 204 当「总长未知单连接」放行，
        // 续传准备会先删掉已有 .part 再失败，进度白丢。
        throw DownloadException(
          tr(
            '下载服务器返回 HTTP $status（不是文件内容），已换线路',
            'The download server returned HTTP $status (not file content); switching line',
          ),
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
          // 不当确定性失败立即换线（旧实现探针 429 直接
          // 判死整线）。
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

  /// 416 的 Content-Range: bytes */total（总长 '*' 的 206
  /// 续请到尾时服务器以此告知真总长），不可解析返回 null。
  int? _parseUnsatisfiableTotal(String? header) {
    if (header == null) return null;
    final m = RegExp(r'^bytes\s+\*/(\d+)$').firstMatch(header.trim());
    return m == null ? null : int.tryParse(m.group(1)!);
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
    String etag = '',
  }) async {
    // 尾块再切分会新增块：三表可增长，块 id 即下标，
    // 合并时按 start 排序（切分块插在原块之后）。
    segments = List.of(segments);
    final parts = [
      for (var i = 0; i < segments.length; i++) File('${dest.path}.part$i'),
    ];
    final received = List<int>.filled(segments.length, 0, growable: true);
    // 切分上限：原线程只下到 caps[i]（不含），后半归帮工块。
    final caps = <int, int>{};
    int effectiveEnd(int i) => (caps[i] ?? segments[i].end + 1) - 1;
    // 续传残留的计划外分片（上轮尾块帮工新增的
    // partN，meta 只记原规划）：先删干净，否则本轮
    // 帮工新块同号时旧文件被误认领为新块前缀拼接
    // （_fetchRange 以已存在文件长度为续写起点 append，
    // 无 digest 时只校验总长，可能产出长度对内容错的
    // 坏包）。删不掉/目录列不出来时不硬拼、也不整轮
    // 放弃：本轮禁用尾块再切分（不新建同号 partN），
    // 计划内分片照常续传，合并只认计划内文件。
    var tailSplitDisabled = false;
    try {
      final prefix = '${dest.path}.part';
      await for (final entity in dest.parent.list()) {
        if (entity is! File) continue;
        final m = RegExp('^${RegExp.escape(prefix)}(\\d+)\$')
            .firstMatch(entity.path);
        if (m != null && int.parse(m.group(1)!) >= segments.length) {
          try {
            await entity.delete();
            if (await entity.exists()) tailSplitDisabled = true;
          } catch (_) {
            tailSplitDisabled = true;
          }
        }
      }
    } catch (_) {
      // 目录列不出来等于无法确认残留：同样禁用切分。
      tailSplitDisabled = true;
    }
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
    List<double> fractions() => segmentCellFractions(total, [
      for (var i = 0; i < segments.length; i++)
        (start: segments[i].start, received: received[i]),
    ]);

    // 每线程真实状态表：worker 增减/状态切换同步进快照。
    final workerStates = <int, _MutableThread>{};
    tracker.threads = () {
      final list = workerStates.values.toList()
        ..sort((a, b) => a.index.compareTo(b.index));
      return [
        for (final w in list)
          DownloadThreadProgress(
            index: w.index,
            status: w.status,
            chunkStart: w.chunkId >= 0 ? segments[w.chunkId].start : 0,
            chunkEnd: w.chunkId >= 0 ? effectiveEnd(w.chunkId) : -1,
            chunkReceived: w.chunkId >= 0 ? received[w.chunkId] : 0,
            threadBytes: w.threadBytes,
          ),
      ];
    };
    tracker.segments = fractions;
    tracker.emit(downloaded, force: true);
    // 待领块队列：已下满的块（续传）不入队。
    final queue = <int>[
      for (var i = 0; i < segments.length; i++)
        if (received[i] < segments[i].end - segments[i].start + 1) i,
    ];
    var queueHead = 0;
    var inFlight = 0;
    final inFlightChunks = <int>{};
    int remainingChunks() => (queue.length - queueHead) + inFlight;
    // 任一块最终失败 → 取消其余块（关连接），等全部收尾再抛错，
    // 避免其余块继续写文件与合并/清理竞态。
    var failed = false;
    _RangeIgnored? rangeIgnored;
    // 单块失败回队尾轮次：瞬时失败（重置/5xx/单块超时
    // 重试耗尽）先把该块放回队尾让其他连接继续下，
    // 不因一块拖垮整条好线路频繁换节点；同一块回队
    // 3 轮仍失败、或确定性失败/整线看门狗判死，
    // 才放弃本线路换下一条。
    final chunkFailureRounds = <int, int>{};
    // 首批开满 + 限流降并发（见 initialWorkers）：首批
    // 即设置线程数；撞 403/429
    // 限流时把并发上限减半（1 秒内只减一次，防同批失败
    // 一口气砍到 1），超限连接领完当前块后退出。
    final initialDownloaded = downloaded;
    // 上限起步即设置线程数；限流减半减当前上限，成功
    // 后逐步恢复到设置线程数。
    var maxWorkers = workers.clamp(1, maxConnections);
    var spawnedWorkers = 0;
    // 帮工分片文件名号同步预留：多个待命 worker 同切
    // 不同块时若都按 segments.length 取号再 await 删
    // 残留，会共用同一 partN 文件互相覆盖拼错包。
    var nextPartFileId = segments.length;
    var activeWorkers = 0;
    // 已同步认领退出的 worker 数（退出竞态修复）：限流
    // 降并发后多个 worker 在循环头同时看到
    // activeWorkers > maxWorkers，旧逻辑会全部退出、
    // 队列剩块却报完成去合并。认领须同步完成——只有
    // 超额的那几个认领退出，其余继续领块。
    var exitingWorkers = 0;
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
      final thread = _MutableThread(workerIndex);
      workerStates[workerIndex] = thread;
      try {
        while (!failed) {
          if (activeWorkers - exitingWorkers > maxWorkers) {
            exitingWorkers++;
            return;
          }
          if (queueHead >= queue.length) {
            if (inFlight == 0) return;
            // 尾部帮工（work stealing）：队列空但还有块在飞，
            // 切走剩余最大块的后一半并行补齐，不空等慢尾；
            // 切不动（剩余太小）就待命，等在飞块完成/失败回队。
            int? stealFrom;
            var stealRemaining = 0;
            for (final id in inFlightChunks) {
              final remaining =
                  effectiveEnd(id) - segments[id].start + 1 - received[id];
              // 已封顶块可再切：新切点在旧 cap 之内、帮工
              // 接管 [split, 旧cap)，原线程 cap 同步下移，
              // 区间不重叠；切分认领同步完成（先改 cap 再
              // await），多待命 worker 不会同切重叠区间。
              if (!tailSplitDisabled &&
                  remaining > stealRemaining &&
                  tailSplitPoint(
                        chunkStart: segments[id].start,
                        chunkEnd: effectiveEnd(id),
                        chunkReceived: received[id],
                      ) !=
                      null) {
                stealFrom = id;
                stealRemaining = remaining;
              }
            }
            if (stealFrom != null) {
              final split = tailSplitPoint(
                chunkStart: segments[stealFrom].start,
                chunkEnd: effectiveEnd(stealFrom),
                chunkReceived: received[stealFrom],
              )!;
              final newPart = File('${dest.path}.part${nextPartFileId++}');
              final stealEnd = effectiveEnd(stealFrom);
              final previousCap = caps[stealFrom];
              // 先封顶原块再 await 删残留：删文件让出事件
              // 循环期间原块 worker 若越过 split 继续下，
              // 新块再从 split 下会与原块重叠、合并大小
              // 对不上。封顶后原块最多下到 split。
              caps[stealFrom] = split;
              // 新块先删同号旧文件再入队：跨续传残留的
              // partN 内容属于上轮别的区间，误认领会把
              // 错位字节拼进文件（meta 无此块记录）。
              // 删不掉就放弃本次切分并解封原块，本轮禁用
              // 再切分，原块照常下完，绝不拼残留。
              var residualCleared = true;
              try {
                if (await newPart.exists()) await newPart.delete();
                if (await newPart.exists()) residualCleared = false;
              } catch (_) {
                residualCleared = false;
              }
              if (!residualCleared) {
                // 恢复切分前 cap（再切分时旧 cap 不能丢，
                // 否则原块越界与已存在帮工块重叠）。
                if (previousCap == null) {
                  caps.remove(stealFrom);
                } else {
                  caps[stealFrom] = previousCap;
                }
                tailSplitDisabled = true;
                thread.status = DownloadThreadStatus.waiting;
                await Future<void>.delayed(const Duration(milliseconds: 250));
                continue;
              }
              segments.add((start: split, end: stealEnd));
              parts.add(newPart);
              received.add(0);
              if (failed) return;
              queue.add(segments.length - 1);
              tracker.emit(downloaded, force: true);
              continue;
            }
            thread.status = DownloadThreadStatus.waiting;
            await Future<void>.delayed(const Duration(milliseconds: 250));
            continue;
          }
          final i = queue[queueHead++];
          inFlight++;
          inFlightChunks.add(i);
          thread
            ..status = DownloadThreadStatus.downloading
            ..chunkId = i;
          try {
            client = await _segmentWithRetry(
              url,
              segments[i],
              total,
              parts[i],
              (n) {
                if (n > received[i]) thread.threadBytes += n - received[i];
                downloaded += n - received[i];
                received[i] = n;
                tracker.emit(downloaded);
              },
              () => failed,
              client: client,
              etag: etag,
              // 尾部判定：只剩最后几块时本块就是尾巴，
              // 停滞快速重开、不退避（见 _segmentWithRetry）。
              isTail: () =>
                  remainingChunks() <= 2 ||
                  (total > 0 &&
                      total - downloaded <=
                          (total ~/ 20 > 1024 * 1024
                              ? total ~/ 20
                              : 1024 * 1024)),
              capEndExclusive: () => caps[i],
              onRetry: () {
                thread.status = DownloadThreadStatus.retrying;
                tracker.emit(downloaded, force: true);
              },
            );
            thread.status = DownloadThreadStatus.done;
            chunkSuccesses++;
            consecutiveChunkFailures = 0;
            // 限流降下来的上限恢复：每成功 2 块抬高一条
            // 并补员，直到设置线程数。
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
            // 256 块轮流回队尾把镜像打爆、把换线拖到
            // 看门狗超时。已有数据进账时不设预算，靠
            // 单块轮次与整线看门狗收尾。
            if (downloaded <= initialDownloaded &&
                consecutiveChunkFailures > math.max(8, workers * 2)) {
              rethrow;
            }
            // 回队尾：本连接已在重试内关闭，下一块重建；
            // 其他连接不受影响继续进数据。
            client = null;
            thread.status = DownloadThreadStatus.retrying;
            queue.add(i);
            tracker.emit(downloaded, force: true);
            if (isRateLimitLineError(e) || isConnectionResetError(e)) {
              // 限流（403/618/429）与连接重置（直连多线程
              // 并发过高被 RST）都降并发：旧逻辑只认限流
              // 状态码，RST 反复回队尾以原并发继续撞。
              final now = DateTime.now();
              if (now.difference(lastReduceAt) >= const Duration(seconds: 1)) {
                lastReduceAt = now;
                maxWorkers = math.max(
                  1,
                  math.min(maxWorkers, activeWorkers) ~/ 2,
                );
              }
              // 冷却读 Retry-After（封顶 30 秒），无则 1 秒；
              // host 级退避由 _segmentWithRetry 统一等。
              final retryAfter = e is _RateLimited
                  ? e.retryAfterSeconds.clamp(1, 30)
                  : 1;
              await _delay(Duration(seconds: retryAfter));
            }
          } finally {
            inFlight--;
            inFlightChunks.remove(i);
          }
        }
      } catch (e) {
        if (e is _RangeIgnored) rangeIgnored = e;
        if (!failed) {
          failed = true;
          _closeAllClients();
        }
        rethrow;
      } finally {
        workerStates.remove(workerIndex);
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
        // 首批不按队列长度封顶：块少但大时多余 worker
        // 待命切尾帮工（见 runWorker 尾部帮工）。
        final firstBatch = math.min(initialWorkers, maxWorkers);
        for (var w = 0; w < firstBatch; w++) {
          spawnWorker();
        }
        await workersDone.future;
      }
    } catch (_) {
      // 取消优先于兄弟块的 aborted 假错误，不假报失败/
      // 成功（外层据 DownloadCancelledException 区分）。
      _token?.throwIfCancelled();
      if (rangeIgnored != null) throw rangeIgnored!;
      rethrow;
    }
    _token?.throwIfCancelled();
    if (queueHead < queue.length) {
      // 防御：worker 全部退出却剩块未下，绝不合并残缺
      // 分片冒充完成。
      throw const HttpException('segment workers exited with chunks left');
    }
    // 合并前先发 progress 状态：合并+同遍哈希要跑一遍全
    // 文件 IO，界面须明示「正在合并」而不是停在下载中 100%。
    tracker.emit(
      downloaded,
      force: true,
      phase: 'merging',
      status: tr('下载完成，正在合并分片…', 'Download complete, merging parts…'),
    );
    // 合并分片 → .part → dest，合并成功才删分片。合并放
    // 后台 isolate 同步大缓冲拷贝并同遍算哈希：旧实现主
    // isolate 逐片 addStream 复制一遍、之后再读全文件算
    // 哈希，下载到 100% 后还要等两遍全文件 IO。
    final merged = File('${dest.path}.part');
    final mergeOrder = [for (var i = 0; i < segments.length; i++) i]
      ..sort((a, b) => segments[a].start.compareTo(segments[b].start));
    final partPaths = [for (final i in mergeOrder) parts[i].path];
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
    // 删旧 dest 后复核：真删净才 rename；删不净（占用/
    // 权限）改 copy 覆盖写，不让残留旧文件撞 rename 把
    // 已合并好的下载判失败。
    if (await _deleteDestVerified(dest)) {
      try {
        await merged.rename(dest.path);
      } on FileSystemException {
        await merged.copy(dest.path);
        await _deleteFileBestEffort(merged);
      }
    } else {
      await merged.copy(dest.path);
      await _deleteFileBestEffort(merged);
    }
    // 合并已成功落盘后删分片只是清理：单个分片删失败
    // （占用/权限）不判整线失败、不触发换线重下，残留
    // 分片下轮续传准备会按 meta 身份处置，绝不复用拼接
    // 成已完成文件的一部分。
    for (final part in parts) {
      await _deleteFileBestEffort(part);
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
    String etag = '',
    bool Function()? isTail,
    int? Function()? capEndExclusive,
    void Function()? onRetry,
  }) async {
    int want() => (capEndExclusive?.call() ?? segment.end + 1) - segment.start;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
      if (siblingFailed()) throw const HttpException('segment aborted');
      final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
      final backoffUntil = _hostBackoffUntil[host];
      if (backoffUntil != null && backoffUntil.isAfter(DateTime.now())) {
        final wait = backoffUntil.difference(DateTime.now());
        await _delay(
          wait > const Duration(seconds: 30)
              ? const Duration(seconds: 30)
              : wait,
        );
      }
      final tail = isTail?.call() ?? false;
      try {
        client ??= _newClient();
        final splitStopped = await _fetchRange(
          url,
          segment,
          total,
          part,
          onReceived,
          client: client,
          // 尾块停滞 5 秒重开连接（用户定版：10 秒都偏长），普通块 35 秒。尾块单次
          // 尝试总时限 8 秒：滴漏保活的慢尾不无限拖，重开后
          // 从已下偏移续请（帮工切分同时并行补齐）。
          idle: tail ? tailIdleTimeout : idleTimeout,
          bodyTotal: tail
              ? const Duration(seconds: 8)
              : segmentBodyTotalTimeout,
          capEndExclusive: capEndExclusive,
          etag: etag,
        );
        if (splitStopped) {
          // 正文只读到切分点，连接不可复用，关掉重建。
          _closeClient(client);
          client = null;
        }
        if (await part.length() == want()) return client;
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
        // 冷却后再试（见 _segmented）；Retry-After 记
        // host 级退避，同 host 其余 worker 一起等。
        if (isRateLimitLineError(e)) {
          if (e is _RateLimited && e.retryAfterSeconds > 0) {
            final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
            _hostBackoffUntil[host] = DateTime.now().add(
              Duration(seconds: e.retryAfterSeconds.clamp(1, 30)),
            );
          }
          break;
        }
        // 单分片超时只重开本块，不据此判定整线死亡：其他
        // 连接可能仍在高速进数据。整线真停滞由 45 秒看门狗
        // 统一换节点，避免一块未响应拖垮整条好线路。
        if (attempt < maxAttempts) {
          onRetry?.call();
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

  /// 返回 true 表示读到尾块切分点主动停下（连接不可复用）。
  Future<bool> _fetchRange(
    String url,
    ({int start, int end}) segment,
    int total,
    File part,
    void Function(int received) onReceived, {
    required HttpClient client,
    String etag = '',
    Duration idle = idleTimeout,
    Duration bodyTotal = segmentBodyTotalTimeout,
    int? Function()? capEndExclusive,
  }) async {
    int want() => (capEndExclusive?.call() ?? segment.end + 1) - segment.start;
    var have = await part.exists() ? await part.length() : 0;
    if (have > want()) {
      await part.delete();
      have = 0;
    }
    if (have == want()) {
      onReceived(have);
      return false;
    }
    // 连接由工作队列持有复用，本函数不关连接；出错时
    // 上层关闭重建。异常响应正文不读，连接随上层关闭回收。
    final requestEnd = math.min(
      segment.end,
      (capEndExclusive?.call() ?? segment.end + 1) - 1,
    );
    final response = await _openGet(
      client,
      url,
      range: 'bytes=${segment.start + have}-$requestEnd',
      ifRangeEtag: etag,
    );
    if (response.statusCode == 200) {
      // Range 被忽略：整文件正文绝不拼进分片。起点 0
      // 交上层转单流，起点 >0 只淘汰该段/该线路。
      throw _RangeIgnored(atStart: segment.start + have == 0);
    }
    if (response.statusCode != 206) {
      if (const {403, 408, 416, 429, 503, 618}.contains(response.statusCode)) {
        final retryAfter =
            int.tryParse(response.headers.value('retry-after') ?? '') ?? 0;
        throw _RateLimited(response.statusCode, retryAfter);
      }
      throw HttpException('range not honored: ${response.statusCode}');
    }
    final range = _parseContentRange(response.headers.value('content-range'));
    // 接受子区间 206（CDN 截短 Range 协议允许）：按实际
    // end 推进，剩余部分由重试续请求，不判整线失败。
    if (range == null ||
        range.start != segment.start + have ||
        range.end > segment.end ||
        range.end < range.start ||
        (range.total > 0 && range.total != total)) {
      throw const HttpException('content-range mismatch');
    }
    final effectiveWant = range.end - segment.start + 1;
    final sink = part.openWrite(mode: FileMode.append);
    var sinceFlush = 0;
    try {
      await for (final chunk in _bodyStream(
        response,
        idle: idle,
        total: bodyTotal,
      )) {
        _token?.throwIfCancelled();
        final capWant = want();
        if (capWant < effectiveWant && have + chunk.length >= capWant) {
          // 读到切分点：只写到上限，剩余归帮工块，绝不重叠写。
          final take = capWant - have;
          if (take > 0) sink.add(chunk.sublist(0, take));
          have = capWant;
          onReceived(have);
          await sink.close();
          return true;
        }
        if (have + chunk.length > effectiveWant) {
          // 超长正文：分片已污染，删掉重试，绝不永久卡死/拼接。
          await sink.close();
          if (await part.exists()) await part.delete();
          onReceived(0);
          throw const HttpException('segment overlong');
        }
        sink.add(chunk);
        have += chunk.length;
        sinceFlush += chunk.length;
        // 写盘背压（dio download 同法）：累计 512KB 落盘
        // 一次再报进度，网络快闪存慢时不无界堆内存。
        if (sinceFlush >= 512 * 1024) {
          await sink.flush();
          sinceFlush = 0;
        }
        onReceived(have);
      }
    } finally {
      await sink.close().catchError((_) {});
    }
    return false;
  }

  /// 单连接下载（不支持 Range 或小文件）：.part 续传，退避重试。
  Future<void> _single(
    String url,
    File dest,
    int total,
    _ProgressTracker tracker, {
    String etag = '',
  }) async {
    final part = File('${dest.path}.part');
    // 单连接真实快照：只有一条线程，UI 明示单连接。
    var singleStatus = DownloadThreadStatus.downloading;
    tracker.threads = () => [
      DownloadThreadProgress(
        index: 0,
        status: singleStatus,
        chunkStart: 0,
        chunkEnd: tracker.total > 0 ? tracker.total - 1 : -1,
        chunkReceived: tracker.downloaded,
        threadBytes: tracker.roundBytes,
      ),
    ];
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
      try {
        // 总长未知时以 206 Content-Range 学到的总长为准
        // 判完成，不再「下到任意字节就算成功」放行截断文件。
        final learned = await _fetchSingle(
          url,
          part,
          total,
          tracker,
          etag: etag,
        );
        final effective = total > 0 ? total : learned;
        final len = await part.exists() ? await part.length() : 0;
        if (effective <= 0 ? len > 0 : len == effective) {
          // 删旧 dest 后复核：真删净才 rename，删不净改
          // copy 覆盖；覆盖后删 .part 失败只是清理残留，
          // 不把已下完的单连接下载判失败重试。
          if (await _deleteDestVerified(dest)) {
            try {
              await part.rename(dest.path);
            } on FileSystemException {
              await part.copy(dest.path);
              await _deleteFileBestEffort(part);
            }
          } else {
            await part.copy(dest.path);
            await _deleteFileBestEffort(part);
          }
          _token?.throwIfCancelled();
          return;
        }
        if (effective > 0 && len > effective) await part.delete();
        throw const HttpException('incomplete');
      } on DownloadCancelledException {
        rethrow;
      } catch (e) {
        _throwIfLineDead();
        lastError = e;
        if (isFatalLineError(e)) break;
        // 单连接超时同样先重开等待恢复，整线停滞看门狗负责换线。
        if (attempt < maxAttempts) {
          singleStatus = DownloadThreadStatus.retrying;
          tracker.emit(tracker.downloaded, force: true);
          await _delay(backoffDelay(attempt));
          singleStatus = DownloadThreadStatus.downloading;
        }
      }
    }
    throw lastError ?? const HttpException('download failed');
  }

  /// 单连接真下载，返回学到的总长（0=仍未知，如 chunked 200
  /// 或总长 '*' 的 206 靠 416 判尾）。
  ///
  /// 206 必须带可解析的 Content-Range 且 start 与请求起点
  /// 一致、end/total 自洽，否则判本线路失败立即换线
  /// （DownloadException 非瞬时，_single 不在本线重试）——
  /// 旧实现总长未知时不验 206、子区间正文写完就当整文件
  /// 成功，CDN 截短 Range 时截断包被放行。206 未到尾
  /// （end < total-1，或总长 '*'、正文又被截短）续请
  /// bytes=have- 剩余部分，直到下满/416 判尾。
  Future<int> _fetchSingle(
    String url,
    File part,
    int total,
    _ProgressTracker tracker, {
    String etag = '',
  }) async {
    var have = await part.exists() ? await part.length() : 0;
    if (exceedsUnknownTotalCap(knownTotal: total, bytes: have)) {
      // 已有 .part 已越未知总长硬上限：不动它，判本线
      // 失败换线（已知总长的线路仍可按总长校验处置）。
      throw DownloadException(
        tr(
          '已有下载进度超过未知总长上限，已换线路',
          'Existing download progress exceeds the unknown-total cap; switching line',
        ),
      );
    }
    if (total > 0 && have > total) {
      // 超长 .part（旧拼接损坏）作废重下，不永久卡死。
      await part.delete();
      have = 0;
    }
    if (total > 0 && have == total) {
      tracker.emit(have, force: true);
      return total;
    }
    // 基线汇报（续传已有字节）：零数据看门狗只认此后新增字节。
    tracker.emit(have, force: true);
    var learnedTotal = total;
    // 本轮已按校验过的 206 收过数据：其后 416 是「已到尾」
    // 而非旧分片身份不可信（总长 '*' 时靠它判完成）。
    var received206 = false;
    while (true) {
      _token?.throwIfCancelled();
      _throwIfLineDead();
      final requestStart = have;
      final client = _newClient();
      try {
        final response = await _openGet(
          client,
          url,
          range: (have > 0 || received206) ? 'bytes=$have-' : null,
          ifRangeEtag: etag,
        );
        if (response.statusCode == 416) {
          final starTotal = _parseUnsatisfiableTotal(
            response.headers.value('content-range'),
          );
          if (starTotal != null &&
              exceedsUnknownTotalCap(knownTotal: total, bytes: starTotal)) {
            throw DownloadException(
              tr(
                '该线路文件大小异常（$starTotal 字节，超过未知总长上限），已换线路',
                'This line reported an abnormal file size ($starTotal bytes, over the unknown-total cap); switching line',
              ),
            );
          }
          if (starTotal != null && starTotal > 0 && have == starTotal) {
            tracker.total = starTotal;
            return starTotal;
          }
          if (learnedTotal > 0 && have == learnedTotal) {
            return learnedTotal; // 已下完
          }
          if (received206 && learnedTotal <= 0 && starTotal == null) {
            return 0; // 206 子区间后 416：已到尾，总长仍未知
          }
          // 范围不满足且未下完：首请时旧分片身份不可信，
          // 作废后重试整段；已收过 206 的保留有效前缀。
          if (!received206 && await part.exists()) await part.delete();
          throw const HttpException('range not satisfiable, restart');
        }
        // 只接受 200 与校验 Content-Range 的 206：204/其它
        // 2xx 在打开 sink 前判失败换线，已有 .part 不动。
        if (!isAcceptedDownloadStatus(response.statusCode)) {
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
        final is206 = response.statusCode == 206;
        int? chunkCap; // 本响应正文允许到的绝对字节上限
        if (is206) {
          final range = _parseContentRange(
            response.headers.value('content-range'),
          );
          if (range == null ||
              range.start != requestStart ||
              (range.total > 0 && range.end >= range.total) ||
              (learnedTotal > 0 &&
                  range.total > 0 &&
                  range.total != learnedTotal) ||
              (learnedTotal > 0 && range.end >= learnedTotal)) {
            // 不可解析/对不上：判本线路失败换下一条，
            // 不在本线反复重试同一个坏响应。
            throw DownloadException(
              tr(
                '该线路返回的下载范围不正确（Content-Range 不可解析或对不上），已换线路',
                'This line returned an invalid download range (unparsable or mismatched Content-Range); switching line',
              ),
            );
          }
          if (exceedsUnknownTotalCap(knownTotal: total, bytes: range.total)) {
            // 打开 sink 前判失败：已有 .part 不动，换线。
            throw DownloadException(
              tr(
                '该线路文件大小异常（${range.total} 字节，超过未知总长上限），已换线路',
                'This line reported an abnormal file size (${range.total} bytes, over the unknown-total cap); switching line',
              ),
            );
          }
          if (range.total > 0) {
            learnedTotal = range.total;
            tracker.total = range.total;
          }
          chunkCap = range.end + 1;
          received206 = true;
        } else {
          if (exceedsUnknownTotalCap(
            knownTotal: total,
            bytes: response.contentLength,
          )) {
            // 打开 sink 前判失败：已有 .part 不动，换线。
            throw DownloadException(
              tr(
                '该线路文件大小异常（${response.contentLength} 字节，超过未知总长上限），已换线路',
                'This line reported an abnormal file size (${response.contentLength} bytes, over the unknown-total cap); switching line',
              ),
            );
          }
          // 200（首请或 Range 被忽略）：截断从头写整段，绝不拼接。
          have = 0;
          if (learnedTotal <= 0 && response.contentLength > 0) {
            learnedTotal = response.contentLength;
            tracker.total = learnedTotal;
          }
          chunkCap = learnedTotal > 0 ? learnedTotal : null;
        }
        final before = have;
        final sink = part.openWrite(
          mode: is206 ? FileMode.append : FileMode.write,
        );
        var sinceFlush = 0;
        try {
          await for (final chunk in _bodyStream(
            response,
            idle: idleTimeout,
            total: singleBodyTotalTimeout,
          )) {
            _token?.throwIfCancelled();
            if (exceedsUnknownTotalCap(
              knownTotal: total,
              bytes: have + chunk.length,
            )) {
              // 总长未知（chunked 200 / 总长 '*' 续请）硬
              // 上限：越界 chunk 不落盘，.part 保留上限内
              // 前缀，判本线失败换线，防坏镜像灌满存储。
              throw DownloadException(
                tr(
                  '下载数据超过未知总长上限，已停止本线路并换线',
                  'Download data exceeded the unknown-total cap; this line was stopped, switching line',
                ),
              );
            }
            if (chunkCap != null && have + chunk.length > chunkCap) {
              // 超出声明范围的正文：分片已污染，删掉重试，
              // 绝不拼接/永久卡死。
              await sink.close();
              if (await part.exists()) await part.delete();
              throw const HttpException('download overlong');
            }
            sink.add(chunk);
            have += chunk.length;
            sinceFlush += chunk.length;
            if (sinceFlush >= 512 * 1024) {
              await sink.flush();
              sinceFlush = 0;
            }
            tracker.emit(have);
          }
        } finally {
          await sink.close().catchError((_) {});
        }
        if (!is206) {
          // 200 正文短于声明总长：截断，交 _single 续传重试。
          if (learnedTotal > 0 && have < learnedTotal) {
            throw const HttpException('incomplete');
          }
          return learnedTotal;
        }
        if (have == before) {
          // 206 空正文：无进展不死循环续请，交 _single
          // 退避重试（整线停滞另有看门狗换线）。
          throw const HttpException('empty 206 response');
        }
        if (learnedTotal > 0 && have >= learnedTotal) {
          return learnedTotal;
        }
        // 未到尾（子区间 end < total-1 / 总长 '*' / 正文
        // 被截短）：续请剩余 bytes=have-，下一轮 206 续收、
        // 416 判尾、200 整段重下。
      } finally {
        _closeClient(client);
      }
    }
  }
}

/// worker 可变状态（快照时转 [DownloadThreadProgress]）。
class _MutableThread {
  _MutableThread(this.index);
  final int index;
  DownloadThreadStatus status = DownloadThreadStatus.waiting;
  int chunkId = -1;
  int threadBytes = 0;
}

class _ProgressTracker {
  _ProgressTracker(this._onProgress, this.total, this.status);

  /// 最近汇报字节与首次基线（续传已有分片），供零新
  /// 数据看门狗判定本线路是否真下到东西。
  int downloaded = 0;
  int? baseline;

  /// 本轮真正新下的字节（绝对进度每次上涨的增量累计）：
  /// 续传 Range 被忽略整段重下/分片作废时绝对进度回落，
  /// 之后重新上涨的字节照常计入，不被续传基线吞掉。
  int roundBytes = 0;
  int? _prevAbsolute;
  bool get hasNewData => roundBytes > 0;

  final DownloadProgress _onProgress;

  /// 总长可后知：单连接未知总长时从 206 的 Content-Range
  /// 学到真总长后回填，进度比例与停滞判定随之准确。
  int total;
  String status;
  final _watch = Stopwatch()..start();
  int _lastBytes = 0;
  int _lastMs = 0;
  int _speed = 0;

  /// 分片比例提供者（分片下载时注入，单连接为 null）。
  List<double> Function()? segments;

  /// 活跃线程快照提供者（分片/单连接均注入真实 worker）。
  List<DownloadThreadProgress> Function()? threads;

  /// 当前阶段：downloading/merging/verifying/done。
  String phase = 'downloading';

  /// 上报节流（成熟方案 250-500ms 合并刷新口径）。
  static const emitThrottle = Duration(milliseconds: 300);

  /// [status] 非空时切换状态文案（合并/校验阶段用），
  /// 与本次进度一并发给 UI，不让界面停在「下载中」假死。
  void emit(
    int downloaded, {
    bool force = false,
    String? status,
    String? phase,
  }) {
    if (status != null) this.status = status;
    if (phase != null) this.phase = phase;
    if (baseline == null) {
      // 首报即基线（续传已有字节）：速度从基线起算，
      // 不把已有进度算成瞬时速度尖峰。
      baseline = downloaded;
      _lastBytes = downloaded;
      _lastMs = _watch.elapsedMilliseconds;
    }
    final prev = _prevAbsolute;
    if (prev != null && downloaded > prev) {
      roundBytes += downloaded - prev;
    }
    _prevAbsolute = downloaded;
    this.downloaded = downloaded;
    final ms = _watch.elapsedMilliseconds;
    if (!force && ms - _lastMs < emitThrottle.inMilliseconds) return;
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
      this.status,
      segments?.call() ??
          [total > 0 ? (downloaded / total).clamp(0.0, 1.0) : 0.0],
      threads?.call() ?? const [],
      this.phase,
    );
  }
}
