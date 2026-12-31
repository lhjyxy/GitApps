// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 主要界面头像磁盘缓存：发现/收藏列表、设置账号、我的页的头像
/// 落盘保存，网速慢/断网时先显示旧头像，联网后后台刷新替换。
/// 次要界面（详情等）不主动写入，只读已有缓存，避免占内存/磁盘。
/// 有界：内存 LRU 80 张、磁盘最多 160 张、单张上限 1MB。
/// 入缓存白名单：仅 https 且 host 为 avatars.githubusercontent.com /
/// github.com / *.githubusercontent.com；非白名单一律不发请求
/// （后端/索引给的头像地址不可信，不拿它打任意主机），
/// 重定向每一跳同样校验。加速改写只作用于已过白名单的原址
/// （用户自开的加速线路代理该原址，不算新来源）。
///
/// 按显示尺寸请求（大陆慢网零风险小项）：GitHub 头像原图
/// 默认约 460px，界面只显示 40~72dp。已知尺寸参数的两种
/// 官方形态才改写——avatars.githubusercontent.com 用
/// `s=`、github.com/USER.png 用 `size=`，按显示 dp×2
/// （与 Avatar cacheWidth 同口径，不降清晰度）向上取档；
/// 其他白名单主机形态不明不改写、原址照旧。 sized 失败
/// 回退原址请求（旧路径），不因尺寸参数让头像变没。
library;

import 'network_qos.dart';

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'accelerator.dart';
import 'perf.dart' show waitScrollSettled;
import 'image_accel.dart';

/// 头像共享连接池空闲回收时长（beta34：15 秒→60 秒）：
/// 列表滚动/翻页间隔常超过 15 秒，慢网下 TLS 握手贵，
/// 连接多保留一会儿，下一批头像直接复用。只改空闲回收，
/// 不改建连/请求超时与并发上限。
const avatarSharedIdleTimeout = Duration(seconds: 60);

class AvatarDiskCache {
  AvatarDiskCache._();
  static final AvatarDiskCache instance = AvatarDiskCache._();

  String? _dir;

  /// 共享连接池（beta26）：全部头像共用一个 HttpClient，
  /// TLS 握手与连接复用，不再每张头像新建/关闭连接——慢网
  /// 下握手是主要耗时，warm 24 张旧实现等于 24 次握手。
  /// 每主机并发封顶防单主机占满；空闲回收见
  /// [avatarSharedIdleTimeout]（60 秒）。
  HttpClient? _sharedClient;
  HttpClient get _client => _sharedClient ??= HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..maxConnectionsPerHost = 6
    ..idleTimeout = avatarSharedIdleTimeout;

  /// 测试隔离：关共享连接池并清引用，下次 fetch 按
  /// 当前 HttpOverrides 重建（widget 测试 fake 网络用，
  /// 免真异步 mock 请求留下 pending timer）。
  @visibleForTesting
  void resetClientForTest() {
    try {
      _sharedClient?.close(force: true);
    } catch (_) {}
    _sharedClient = null;
  }

  final Map<String, Uint8List> _memory = {};

  /// 统一键索引（canonical -> 实际键）：旧实现每次未命中
  /// 遍历 80 张逐个 Uri 解析算 canonical，滚动新头像
  /// 逐张付 O(80) 解析；现 O(1) 查索引。
  final Map<String, String> _canonicalIndex = {};
  final Map<String, _AvatarEntry> _inFlight = {};

  /// 清缓存代次：clear() 递增。在途 fetch/readDisk 捕获
  /// 发起时代次，迟到完成时发现已清缓存就不再回填
  /// 内存/落盘（清完又被旧请求复活等于没清）。
  int _epoch = 0;

  @visibleForTesting
  int get debugEpoch => _epoch;

  static const _maxMemory = 80;
  static const _maxDiskFiles = 160;
  static const _maxBytes = 1024 * 1024;

  void configure(String supportDir) {
    _dir = '$supportDir/avatar_cache';
  }

  /// 头像地址白名单（纯判定可单测）：仅 https、无 userInfo，
  /// host 恰为 avatars.githubusercontent.com / github.com，
  /// 或 *.githubusercontent.com 的真子域（裸域与仿冒后缀不算）。
  static bool isAllowedAvatarUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return false;
    }
    // 非默认端口拒绝：白名单主机+任意端口等于可打该主机
    // 的其它服务，头像只认 https 默认 443。
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    return host == 'avatars.githubusercontent.com' ||
        host == 'github.com' ||
        (host.endsWith('.githubusercontent.com') &&
            host.length > '.githubusercontent.com'.length);
  }

  /// 图片魔数校验（纯判定可单测）：只认 PNG/JPEG/GIF/
  /// WebP/BMP/ICO/AVIF 的文件头。镜像/加速线路回 200
  /// HTML 错误页时据此判失败、回退原址，绝不把 HTML
  /// 当头像缓存落盘（旧缓存里的 HTML 同样不上屏）。
  /// SVG 是文本且可带脚本，不在头像白名单形态内，拒绝。
  static bool isImageBytes(List<int> bytes) {
    bool startsWith(List<int> magic, [int offset = 0]) {
      if (bytes.length < offset + magic.length) return false;
      for (var i = 0; i < magic.length; i++) {
        if (bytes[offset + i] != magic[i]) return false;
      }
      return true;
    }

    if (startsWith(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return true; // PNG
    }
    if (startsWith(const [0xFF, 0xD8, 0xFF])) return true; // JPEG
    if (startsWith('GIF87a'.codeUnits) || startsWith('GIF89a'.codeUnits)) {
      return true; // GIF
    }
    if (startsWith('RIFF'.codeUnits) && startsWith('WEBP'.codeUnits, 8)) {
      return true; // WebP
    }
    if (startsWith(const [0x42, 0x4D]) && bytes.length > 14) return true; // BMP
    if (startsWith(const [0x00, 0x00, 0x01, 0x00])) return true; // ICO
    if (startsWith('ftyp'.codeUnits, 4) &&
        (startsWith('avif'.codeUnits, 8) || startsWith('avis'.codeUnits, 8))) {
      return true; // AVIF
    }
    return false;
  }

  /// 显示尺寸档位（像素）：dp×2 后向上取档，档位有限
  /// 防同一头像按每个 dp 各缓存一份碎片化。
  static const _sizeBuckets = [88, 104, 128, 144, 176, 192, 256];

  static int avatarPixelSize(double displaySize) {
    final need = (displaySize * 2).ceil();
    for (final bucket in _sizeBuckets) {
      if (need <= bucket) return bucket;
    }
    return _sizeBuckets.last;
  }

  /// 按显示尺寸改写头像 URL（纯函数可单测）：仅两种已知
  /// 官方形态；已带尺寸参数的替换为档位值（原参数更小
  /// 会糊、更大浪费慢网流量）；其余原样返回。
  /// [displaySize] 缺省 44（AppAvatarSize.list 列表口径，预热用；engine 不引 ui 档表）。
  static String sizedAvatarUrl(String url, [double displaySize = 44]) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !isAllowedAvatarUrl(url)) return url;
    final host = uri.host.toLowerCase();
    final px = avatarPixelSize(displaySize);
    final params = Map<String, String>.of(uri.queryParameters);
    if (host == 'avatars.githubusercontent.com') {
      params['s'] = '$px';
      params.remove('size');
    } else if (host == 'github.com' && uri.path.endsWith('.png')) {
      params['size'] = '$px';
      params.remove('s');
    } else {
      return url;
    }
    return uri.replace(queryParameters: params).toString();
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

  /// 统一缓存键：去掉尺寸参数，同头像跨页面同键。
  static String canonicalAvatarKey(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return url;
    // 同头像不同形态统一：github.com/USER.png 与
    // avatars.githubusercontent.com/USER?s= 跨列表/详情同键。
    final host = uri.host.toLowerCase();
    if (host == 'github.com' && uri.pathSegments.length == 1) {
      final seg = uri.pathSegments.first;
      if (seg.toLowerCase().endsWith('.png')) {
        return 'avatar:${seg.substring(0, seg.length - 4).toLowerCase()}';
      }
    }
    if (host == 'avatars.githubusercontent.com' &&
        uri.pathSegments.length == 1 &&
        !uri.pathSegments.first.startsWith('u')) {
      return 'avatar:${uri.pathSegments.first.toLowerCase()}';
    }
    final params = Map<String, String>.of(uri.queryParameters)
      ..remove('s')
      ..remove('size');
    return params.isEmpty
        ? uri.replace(query: '').toString()
        : uri.replace(queryParameters: params).toString();
  }

  Uint8List? memoryHit(String url, {double displaySize = 44}) {
    // 非白名单连旧缓存也不上屏（白名单上线前落盘的同理）。
    if (!isAllowedAvatarUrl(url)) return null;
    // sized 键优先；旧版未带尺寸的缓存键兜底上屏，
    // 升级后断网也不丢旧头像（联网刷新写 sized 键）。
    for (final key in {sizedAvatarUrl(url, displaySize), url}) {
      final bytes = _memory.remove(key);
      if (bytes != null) {
        if (!isImageBytes(bytes)) continue;
        _memory[key] = bytes;
        return bytes;
      }
    }
    // 统一缓存键：同 owner 不同尺寸档互命中，详情页复用
    // 列表已加载图不重请求（大图显示小图档可接受，解码
    // 按显示尺寸下采样）。
    final key = _canonicalIndex[canonicalAvatarKey(url)];
    if (key != null) {
      final bytes = _memory.remove(key);
      if (bytes != null && isImageBytes(bytes)) {
        _memory[key] = bytes;
        return bytes;
      }
      _canonicalIndex.remove(canonicalAvatarKey(url));
    }
    return null;
  }

  void _remember(String url, Uint8List bytes) {
    _memory.remove(url);
    _memory[url] = bytes;
    _canonicalIndex[canonicalAvatarKey(url)] = url;
    while (_memory.length > _maxMemory) {
      final evicted = _memory.keys.first;
      _memory.remove(evicted);
      final canon = canonicalAvatarKey(evicted);
      if (_canonicalIndex[canon] == evicted) _canonicalIndex.remove(canon);
    }
  }

  /// 读磁盘旧头像（命中即回填内存）；无缓存/损坏返回 null。
  Future<Uint8List?> readDisk(String url, {double displaySize = 44}) async {
    final hit = memoryHit(url, displaySize: displaySize);
    if (hit != null) return hit;
    final dir = _dir;
    if (dir == null || !isAllowedAvatarUrl(url)) return null;
    final epoch = _epoch;
    // sized 键优先，旧版原址键兜底（见 memoryHit）。
    for (final key in {sizedAvatarUrl(url, displaySize), url}) {
      try {
        final file = File('$dir/${_fileName(key)}');
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty || bytes.length > _maxBytes) continue;
        // 旧缓存里的 HTML 错误页不回填、不上屏，顺手删掉
        // 免得每次启动都读一遍坏文件。
        if (!isImageBytes(bytes)) {
          unawaited(file.delete().catchError((_) => file));
          continue;
        }
        // 读盘期间清了缓存：不回填内存（字节仍可给本次
        // 显示，清缓存不该让正在看的头像闪没）。
        if (epoch == _epoch) _remember(key, bytes);
        // 触碰修改时间，磁盘淘汰按最近使用保留。
        unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
        return bytes;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// 联网拉头像字节；[store] 为真才落盘+进内存（主要界面），
  /// 次要界面只取字节显示不缓存。同 sized URL 并发合并
  /// （store 与否不拆两份请求，任一订阅者要存就存）。
  /// 非白名单地址直接返回 null，不发任何请求（见文件头）。
  /// sized 请求失败回退原址（旧路径）再试一次。
  Future<Uint8List?> fetch(
    String url, {
    required bool store,
    double displaySize = 44,
  }) {
    if (!isAllowedAvatarUrl(url)) return Future.value(null);
    final sized = sizedAvatarUrl(url, displaySize);
    final existing = _inFlight[sized];
    if (existing != null) {
      if (store) existing.wantStore = true;
      return existing.future;
    }
    final epoch = _epoch;
    late final _AvatarEntry entry;
    final future = () async {
      // 头像/图标是界面加载：登记活跃；下载期间界面让路
      // （不并行对冲多路，见下方），下载本身不限速。
      NetworkQoS.uiBegin();
      try {
        final client = _client;
        try {
          // 图片竞速链：wsrv 缩图 WebP（门控限流/熔断，
          // private/SVG 不走）、GitHub 加速所选线路、原址
          // 直连。对冲竞速而非逐路串行：旧实现每路连接
          // 8s+响应 10s+正文 30s 串行等满，慢网一张头像
          // 可占位数分钟（真机图标虚线框久不加载）。现
          // 三路错峰启动、首成功胜出、单轮 10s 封顶，
          // 失败落 glyph 不永久占位；wsrv 429 熔断 1h、
          // 连败 3 次熔断 10min 口径不变。
          Future<Uint8List?> tryUrl(String target) async {
            final gate = WsrvGate.instance;
            final chain = imageRaceUrls(
              target,
              width: avatarPixelSize(displaySize),
              accelerated: Accelerator.instance.rawUrl(target),
              wsrvAllowed: gate.allow(),
            );
            if (chain.isEmpty) return null;
            final done = Completer<Uint8List?>();
            var remaining = chain.length;
            final launched = List<bool>.filled(chain.length, false);
            late final void Function(int) launch;
            void settle(Uint8List? bytes) {
              if (bytes != null && bytes.isNotEmpty) {
                if (!done.isCompleted) done.complete(bytes);
                return;
              }
              if (--remaining <= 0 && !done.isCompleted) {
                done.complete(null);
                return;
              }
              // 前路已失败：立即启动下一未启动路，不空等
              // 错峰延迟（全失败时快速落 glyph）。
              for (var i = 0; i < chain.length; i++) {
                if (!launched[i]) {
                  launch(i);
                  break;
                }
              }
            }

            launch = (i) {
              if (launched[i]) return;
              launched[i] = true;
              final candidate = chain[i];
              unawaited(() async {
                if (done.isCompleted) {
                  settle(null);
                  return;
                }
                final isWsrv = Uri.tryParse(candidate)?.host == 'wsrv.nl';
                if (isWsrv) gate.recordRequest();
                (Uint8List?, int) result;
                try {
                  result = await _getBytes(client, candidate);
                } catch (_) {
                  result = (null, 0);
                }
                final (bytes, status) = result;
                if (isWsrv) {
                  if (bytes != null) {
                    gate.recordSuccess();
                  } else {
                    gate.recordFailure(rateLimited: status == 429);
                  }
                }
                settle(bytes);
              }());
            };
            launch(0);
            // 错峰对冲：前路慢而不死时后路跟上竞速；
            // 已胜出则未启动路不再发请求抢带宽。下载在跑
            // 时界面让路：不对冲并行，只等前路失败再换路，
            // 不与下载抢带宽拖慢总速。
            for (
              var i = 1;
              i < chain.length && !NetworkQoS.uiShouldYield;
              i++
            ) {
              final delay = i == 1
                  ? const Duration(milliseconds: 1200)
                  : const Duration(milliseconds: 2500);
              unawaited(
                Future<void>.delayed(delay, () {
                  if (!done.isCompleted) launch(i);
                }),
              );
            }
            return done.future.timeout(
              const Duration(seconds: 10),
              onTimeout: () => null,
            );
          }

          var bytes = await tryUrl(sized);
          if ((bytes == null || bytes.isEmpty) && sized != url) {
            // 尺寸参数新路径失败：回退原址旧路径，不让头像变没。
            bytes = await tryUrl(url);
          }
          if (bytes == null || bytes.isEmpty) return null;
          // 清缓存后迟到完成：字节可给本次显示，但不再
          // 回填内存/落盘复活已清的缓存。
          if (entry.wantStore && epoch == _epoch) {
            _remember(sized, bytes);
            unawaited(_writeDisk(sized, bytes, epoch));
          }
          return bytes;
        } finally {
          // 共享连接池不逐请求关闭：连接留给下一张头像复用。
        }
      } catch (_) {
        return null;
      } finally {
        NetworkQoS.uiEnd();
        if (identical(_inFlight[sized], entry)) _inFlight.remove(sized);
      }
    }();
    entry = _AvatarEntry(future, wantStore: store);
    _inFlight[sized] = entry;
    return future;
  }

  /// 单址取字节：手动跟随重定向（至多 3 跳），每一跳目标都须
  /// 过白名单，否则放弃——白名单主机 302 到任意主机同样不请求。
  /// 首址是加速改写时 exempt 一次（由已过白名单的原址派生），
  /// 其重定向目标仍须白名单，不合规就返回 null 由调用方回退直连。
  /// 重定向目标是否可跟随（纯判定可单测）：白名单头像
  /// 地址，或 https 的 wsrv.nl（缩图服务自身重定向）。
  /// 审计：旧逻辑只看 host==wsrv.nl，https 头像 302
  /// 降级到 http://wsrv.nl 也放行明文；现 scheme 必须
  /// https、端口必须默认，降级一律拦截。
  static bool isAllowedAvatarRedirect(String url) {
    if (isAllowedAvatarUrl(url)) return true;
    final uri = Uri.tryParse(url.trim());
    return uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        (!uri.hasPort || uri.port == 443) &&
        uri.host.toLowerCase() == 'wsrv.nl';
  }

  Future<(Uint8List?, int)> _getBytes(HttpClient client, String url) async {
    var current = url;
    for (var hop = 0; hop <= 3; hop++) {
      // 首址为加速/wsrv 派生址时同样拒绝明文 http：
      // 派生不等于可降级（原址已过 https 白名单）。
      if (Uri.tryParse(current)?.scheme != 'https') return (null, 0);
      final request = await _getUrlWithTimeout(
        client,
        Uri.parse(current),
        const Duration(seconds: 8),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, 'GitApps');
      final response = await _closeWithAbort(
        request,
        const Duration(seconds: 10),
      );
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await _drainCapped(response);
        if (location == null || hop == 3) return (null, response.statusCode);
        final next = Uri.parse(current).resolve(location).toString();
        if (!isAllowedAvatarRedirect(next)) {
          return (null, response.statusCode);
        }
        current = next;
        continue;
      }
      if (response.statusCode != 200) {
        await _drainCapped(response);
        return (null, response.statusCode);
      }
      final builder = BytesBuilder(copy: false);
      // capped reader + 总时限：单张上限 _maxBytes 在
      // 入缓冲前判定（超限 chunk 不进内存），idle 10s
      // 与总时限 30s 任一超时取消订阅真断开。
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        if (DateTime.now().isAfter(deadline)) {
          throw TimeoutException('avatar body total timeout');
        }
        if (builder.length + chunk.length > _maxBytes) {
          return (null, response.statusCode);
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      // 200 也可能是镜像/拦截页的 HTML 错误页：魔数不对
      // 判失败，调用方回退原址直连，且不落盘缓存。
      if (!isImageBytes(bytes)) return (null, response.statusCode);
      return (bytes, response.statusCode);
    }
    return (null, 0);
  }

  /// 建连等待超时真取消：计时器完成即取消（不留
  /// pending timer），超时后迟到的 request 立即 abort，
  /// 不只放弃等待留悬空请求占共享连接池（旧
  /// Future.timeout 两样都不做）。
  Future<HttpClientRequest> _getUrlWithTimeout(
    HttpClient client,
    Uri uri,
    Duration timeout,
  ) {
    final completer = Completer<HttpClientRequest>();
    var abandoned = false;
    final timer = Timer(timeout, () {
      if (completer.isCompleted) return;
      abandoned = true;
      completer.completeError(
        TimeoutException('avatar connect timeout', timeout),
      );
    });
    client
        .getUrl(uri)
        .then(
          (request) {
            if (abandoned || completer.isCompleted) {
              try {
                request.abort(
                  TimeoutException('avatar connect timeout', timeout),
                );
              } catch (_) {}
              return;
            }
            timer.cancel();
            completer.complete(request);
          },
          onError: (Object e, StackTrace st) {
            if (completer.isCompleted) return;
            timer.cancel();
            completer.completeError(e, st);
          },
        );
    return completer.future;
  }

  /// 响应头等待超时真取消（request.abort 断连接），
  /// 不只放弃等待留悬空请求占连接池。
  Future<HttpClientResponse> _closeWithAbort(
    HttpClientRequest request,
    Duration timeout,
  ) {
    final completer = Completer<HttpClientResponse>();
    final timer = Timer(timeout, () {
      try {
        request.abort(TimeoutException('avatar response timeout', timeout));
      } catch (_) {}
      if (!completer.isCompleted) {
        completer.completeError(
          TimeoutException('avatar response timeout', timeout),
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

  /// 有界排空（重定向/错误响应）：超 64KB 或 5 秒即
  /// 取消订阅，不让无限正文拖住共享连接池。
  Future<void> _drainCapped(HttpClientResponse response) async {
    var seen = 0;
    try {
      await for (final chunk in response.timeout(const Duration(seconds: 5))) {
        seen += chunk.length;
        if (seen > 64 * 1024) break;
      }
    } catch (_) {}
  }

  Future<void> _writeDisk(String url, Uint8List bytes, int epoch) async {
    final dir = _dir;
    if (dir == null || epoch != _epoch) return;
    try {
      final directory = Directory(dir);
      await directory.create(recursive: true);
      // 建目录期间清了缓存：不再写回。
      if (epoch != _epoch) return;
      await File('$dir/${_fileName(url)}').writeAsBytes(bytes, flush: true);
      if (epoch != _epoch) {
        // 写盘期间被清：删掉刚写回的文件，不复活缓存。
        try {
          await File('$dir/${_fileName(url)}').delete();
        } catch (_) {}
        return;
      }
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
  Future<void> warm(
    Iterable<String> urls, {
    int limit = 24,
    double displaySize = 44,
    int concurrency = 4,
    bool Function()? isCancelled,
  }) async {
    final queue = <String>[];
    final seen = <String>{};
    for (final url in urls) {
      // 按 sized URL 去重：同头像不同原参数只预热一份。
      if (url.isEmpty || !seen.add(sizedAvatarUrl(url, displaySize))) {
        continue;
      }
      queue.add(url);
      if (queue.length >= limit) break;
    }
    var index = 0;
    Future<void> worker() async {
      while (index < queue.length) {
        // 预取可取消：切分类/进详情/档位关停后不再发新请求，
        // 在途一张跑完即停，带宽让给当前页。
        if (isCancelled?.call() ?? false) return;
        final url = queue[index++];
        if (memoryHit(url, displaySize: displaySize) != null) continue;
        if (await readDisk(url, displaySize: displaySize) != null) continue;
        // 帧率优先：滚动中暂停预热联网，停稳再喂料。
        await waitScrollSettled();
        await fetch(url, store: true, displaySize: displaySize);
      }
    }

    await Future.wait([
      for (var i = 0; i < concurrency.clamp(1, 8); i++) worker(),
    ]);
  }

  /// 清空头像缓存（数据管理清缓存时一并清，内存+磁盘）。
  Future<void> clear() async {
    // 先递增代次作废在途回填，再清内存/磁盘；新请求
    // 不再合并加入清缓存前的在途条目。
    _epoch++;
    // 清缓存同时断开共享池空闲连接，下次请求重建池。
    _sharedClient?.close();
    _sharedClient = null;
    _memory.clear();
    _canonicalIndex.clear();
    _inFlight.clear();
    final dir = _dir;
    if (dir == null) return;
    try {
      final directory = Directory(dir);
      if (await directory.exists()) await directory.delete(recursive: true);
    } catch (_) {}
  }
}

class _AvatarEntry {
  _AvatarEntry(this.future, {required this.wantStore});
  final Future<Uint8List?> future;
  bool wantStore;
}
