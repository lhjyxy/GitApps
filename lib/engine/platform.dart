// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// iOS 平台通道：沙盒目录、钥匙串、分享、协议跳转、侧载安装。
/// Swift 侧在 ios/Runner/。iOS 读不到已装应用列表，应用库改
/// 安装/续签记录（见 ios_records.dart），这里不假装能检测。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'l10n.dart';
import 'models.dart';

class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const _channel = MethodChannel('com.lhjyxy99.gitapps/platform');
  static const _sideload = MethodChannel('com.lhjyxy99.gitapps/sideload');

  void Function(String url)? onIncomingUrl;

  /// 系统状态变化（发热/低电量/减透明/减动画）：原生
  /// systemStateChanged 回调，参数为合并后的 Map。
  void Function(Map<dynamic, dynamic> state)? onSystemStateChanged;

  /// 键盘快捷键（search/refresh/back/forward）与摇一摇。
  void Function(String command)? onKeyCommand;
  void Function()? onShake;

  static String _s(Object? v) => v is String ? v : '';
  static int _i(Object? v) => v is num ? v.toInt() : 0;

  void init() {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'incomingUrl':
          final url = call.arguments;
          if (url is String && url.isNotEmpty) onIncomingUrl?.call(url);
        case 'systemStateChanged':
          final args = call.arguments;
          if (args is Map) onSystemStateChanged?.call(args);
        case 'keyCommand':
          final command = call.arguments;
          if (command is String && command.isNotEmpty) {
            onKeyCommand?.call(command);
          }
        case 'shake':
          onShake?.call();
      }
      return null;
    });
  }

  /// 启动时查一次电源/无障碍状态（玻璃降级与减动画联动），
  /// 之后靠 systemStateChanged 推送。通道不可用返回空 Map。
  Future<Map<dynamic, dynamic>> powerState() async {
    try {
      return await _channel.invokeMapMethod<dynamic, dynamic>('powerState') ??
          const {};
    } catch (_) {
      return const {};
    }
  }

  Future<Map<dynamic, dynamic>> accessibilitySettings() async {
    try {
      return await _channel.invokeMapMethod<dynamic, dynamic>(
            'accessibilitySettings',
          ) ??
          const {};
    } catch (_) {
      return const {};
    }
  }

  Future<String?> supportDir() => _invokeString('supportDir');
  Future<String?> initialUrl() => _invokeString('initialUrl');

  /// iOS 没有「默认打开 GitHub 链接」机制：返回 false，
  /// 界面改引导分享扩展 / gitapps:// scheme。
  Future<bool> openDefaultLinkSettings() async => false;

  /// 下载目录：沙盒 Documents/Downloads（文件 App 可见）。
  Future<String?> downloadDir() => _invokeString('downloadDir');

  /// iOS 沙盒读不到已装应用列表，恒为空；已装状态以
  /// 安装/续签记录为准，不冒充系统检测。
  Future<List<InstalledApp>> installedApps() async => const [];

  (bool, Uint8List?) cachedAppIcon(String packageName) => (false, null);
  Future<Uint8List?> appIcon(String packageName) async => null;

  /// 解析 IPA 自身 bundle id/版本/最低系统（原生读 Info.plist）。
  Future<
    ({
      String packageName,
      String versionName,
      int versionCode,
      String minOsVersion,
      bool hasExtensions,
    })?
  >
  ipaPackageInfo(String path) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'ipaPackageInfo',
        {'path': path},
      );
      if (raw == null) return await _parseIpaInfoDart(path);
      final pkg = _s(raw['packageName']);
      if (pkg.isEmpty) return null;
      return (
        packageName: pkg,
        versionName: _s(raw['versionName']),
        versionCode: _i(raw['versionCode']),
        minOsVersion: _s(raw['minOsVersion']),
        hasExtensions: raw['hasExtensions'] == true,
      );
    } on PlatformException {
      return _parseIpaInfoDart(path);
    } on MissingPluginException {
      return _parseIpaInfoDart(path);
    } on TypeError {
      return _parseIpaInfoDart(path);
    } on StateError {
      return _parseIpaInfoDart(path);
    }
  }

  /// Dart 侧 IPA 解析兜底（流式，内存恒定）：只读文件尾部找
  /// EOCD（含 ZIP64）、只读中央目录、只抽 Info.plist 本身，
  /// 绝不整包入内存——大 IPA 整包读入是预览版1 闪退头号嫌疑。
  /// 中央目录/Info.plist 都有大小上限，超限/畸形返回 null 不冒充。
  static Future<
    ({
      String packageName,
      String versionName,
      int versionCode,
      String minOsVersion,
      bool hasExtensions,
    })?
  >
  _parseIpaInfoDart(String path) async {
    RandomAccessFile? raf;
    try {
      raf = await File(path).open();
      final length = await raf.length();
      if (length < 22) return null;
      // 尾部窗口：EOCD 22 字节 + 最大注释 65535。
      final tailSize = length < 65557 ? length : 65557;
      await raf.setPosition(length - tailSize);
      final tail = await raf.read(tailSize);
      final tailBd = ByteData.sublistView(tail);
      var eocd = -1;
      for (var i = tail.length - 22; i >= 0; i--) {
        if (tailBd.getUint32(i, Endian.little) == 0x06054b50) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) return null;
      var count = tailBd.getUint16(eocd + 10, Endian.little);
      var cdSize = tailBd.getUint32(eocd + 12, Endian.little);
      var cdOffset = tailBd.getUint32(eocd + 16, Endian.little);
      if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF) {
        // ZIP64：EOCD 前 20 字节定位器指向 ZIP64 EOCD。
        final locator = eocd - 20;
        if (locator < 0 ||
            tailBd.getUint32(locator, Endian.little) != 0x07064b50) {
          return null;
        }
        final zip64Offset = tailBd.getUint64(locator + 8, Endian.little);
        if (zip64Offset + 56 > length) return null;
        await raf.setPosition(zip64Offset);
        final rec = await raf.read(56);
        final recBd = ByteData.sublistView(rec);
        if (rec.length < 56 ||
            recBd.getUint32(0, Endian.little) != 0x06064b50) {
          return null;
        }
        count = recBd.getUint64(32, Endian.little);
        cdSize = recBd.getUint64(40, Endian.little);
        cdOffset = recBd.getUint64(48, Endian.little);
      }
      // 中央目录上限 32MB、条目上限 20 万：畸形包不撑爆内存。
      if (cdSize <= 0 || cdSize > 32 * 1024 * 1024 || count > 200000) {
        return null;
      }
      if (cdOffset + cdSize > length) return null;
      await raf.setPosition(cdOffset);
      final cd = await raf.read(cdSize);
      if (cd.length < cdSize) return null;
      final bd = ByteData.sublistView(cd);
      String? plistName;
      ({int offset, int method, int compSize, int uncompSize})? plistEntry;
      var hasExtensions = false;
      var pos = 0;
      for (var n = 0; n < count && pos + 46 <= cd.length; n++) {
        if (bd.getUint32(pos, Endian.little) != 0x02014b50) break;
        final method = bd.getUint16(pos + 10, Endian.little);
        var compSize = bd.getUint32(pos + 20, Endian.little);
        var uncompSize = bd.getUint32(pos + 24, Endian.little);
        final nameLen = bd.getUint16(pos + 28, Endian.little);
        final extraLen = bd.getUint16(pos + 30, Endian.little);
        final commentLen = bd.getUint16(pos + 32, Endian.little);
        var localOffset = bd.getUint32(pos + 42, Endian.little);
        if (pos + 46 + nameLen + extraLen + commentLen > cd.length) break;
        final name = utf8.decode(
          cd.sublist(pos + 46, pos + 46 + nameLen),
          allowMalformed: true,
        );
        // ZIP64 扩展字段（0x0001）：按序补 uncomp/comp/offset。
        if (uncompSize == 0xFFFFFFFF ||
            compSize == 0xFFFFFFFF ||
            localOffset == 0xFFFFFFFF) {
          var epos = pos + 46 + nameLen;
          final eend = epos + extraLen;
          while (epos + 4 <= eend) {
            final tag = bd.getUint16(epos, Endian.little);
            final size = bd.getUint16(epos + 2, Endian.little);
            if (tag == 0x0001) {
              var vpos = epos + 4;
              if (uncompSize == 0xFFFFFFFF && vpos + 8 <= eend) {
                uncompSize = bd.getUint64(vpos, Endian.little);
                vpos += 8;
              }
              if (compSize == 0xFFFFFFFF && vpos + 8 <= eend) {
                compSize = bd.getUint64(vpos, Endian.little);
                vpos += 8;
              }
              if (localOffset == 0xFFFFFFFF && vpos + 8 <= eend) {
                localOffset = bd.getUint64(vpos, Endian.little);
              }
            }
            epos += 4 + size;
          }
        }
        if (name.contains('.appex/')) hasExtensions = true;
        if (RegExp(r'^Payload/[^/]+\.app/Info\.plist$').hasMatch(name)) {
          plistName = name;
          plistEntry = (
            offset: localOffset,
            method: method,
            compSize: compSize,
            uncompSize: uncompSize,
          );
        }
        pos += 46 + nameLen + extraLen + commentLen;
      }
      if (plistName == null || plistEntry == null) return null;
      final entry = plistEntry;
      // Info.plist 上限：压缩 4MB / 解压 8MB，防解压炸弹。
      if (entry.compSize <= 0 ||
          entry.compSize > 4 * 1024 * 1024 ||
          entry.uncompSize > 8 * 1024 * 1024) {
        return null;
      }
      if (entry.offset + 30 > length) return null;
      await raf.setPosition(entry.offset);
      final header = await raf.read(30);
      final headerBd = ByteData.sublistView(header);
      if (header.length < 30 ||
          headerBd.getUint32(0, Endian.little) != 0x04034b50) {
        return null;
      }
      final localNameLen = headerBd.getUint16(26, Endian.little);
      final localExtraLen = headerBd.getUint16(28, Endian.little);
      final dataStart = entry.offset + 30 + localNameLen + localExtraLen;
      if (dataStart + entry.compSize > length) return null;
      await raf.setPosition(dataStart);
      final comp = await raf.read(entry.compSize);
      if (comp.length < entry.compSize) return null;
      final Uint8List data;
      if (entry.method == 0) {
        data = comp;
      } else if (entry.method == 8) {
        data = Uint8List.fromList(ZLibDecoder(raw: true).convert(comp));
        if (data.length > 8 * 1024 * 1024) return null;
      } else {
        return null;
      }
      final dict = _parsePlist(data);
      if (dict == null) return null;
      final bundleId = '${dict['CFBundleIdentifier'] ?? ''}';
      if (bundleId.isEmpty) return null;
      return (
        packageName: bundleId,
        versionName: '${dict['CFBundleShortVersionString'] ?? ''}',
        versionCode:
            int.tryParse('${dict['CFBundleVersion'] ?? ''}'.split('.').first) ??
            0,
        minOsVersion: '${dict['MinimumOSVersion'] ?? ''}',
        hasExtensions: hasExtensions,
      );
    } catch (_) {
      return null;
    } finally {
      await raf?.close().catchError((_) {});
    }
  }

  static Map<String, Object?>? _parsePlist(Uint8List data) {
    final text = utf8.decode(data, allowMalformed: true);
    if (text.contains('<plist')) {
      final out = <String, Object?>{};
      final re = RegExp(r'<key>([^<]+)</key>\s*<string>([^<]*)</string>');
      for (final m in re.allMatches(text)) {
        out[m.group(1)!] = m.group(2);
      }
      return out.isEmpty ? null : out;
    }
    return _parseBplist(data);
  }

  /// 最小二进制 plist 解析（只取顶层 dict 的字符串值）。
  static Map<String, Object?>? _parseBplist(Uint8List b) {
    if (b.length < 40 || utf8.decode(b.sublist(0, 6)) != 'bplist') return null;
    final bd = ByteData.sublistView(b);
    final trailer = b.length - 32;
    final offsetIntSize = b[trailer + 6];
    final refSize = b[trailer + 7];
    int readInt(int pos, int size) {
      var v = 0;
      for (var i = 0; i < size; i++) {
        v = (v << 8) | b[pos + i];
      }
      return v;
    }

    final numObjects = readInt(trailer + 8, 8);
    final topObject = readInt(trailer + 16, 8);
    final offsetTablePos = readInt(trailer + 24, 8);
    int objOffset(int index) =>
        readInt(offsetTablePos + index * offsetIntSize, offsetIntSize);
    (int, int) readLength(int pos, int info) {
      if (info != 0xF) return (info, pos + 1);
      final marker = b[pos + 1];
      final intSize = 1 << (marker & 0x0F);
      return (readInt(pos + 2, intSize), pos + 2 + intSize);
    }

    Object? readObject(int index, int depth) {
      if (depth > 8 || index >= numObjects) return null;
      final pos = objOffset(index);
      final marker = b[pos];
      final type = marker >> 4;
      final info = marker & 0x0F;
      switch (type) {
        case 0x5: // ASCII string
          final (len, start) = readLength(pos, info);
          return utf8.decode(b.sublist(start, start + len));
        case 0x6: // UTF-16BE string
          final (len, start) = readLength(pos, info);
          final units = <int>[];
          for (var i = 0; i < len; i++) {
            units.add(bd.getUint16(start + i * 2, Endian.big));
          }
          return String.fromCharCodes(units);
        case 0x1: // int
          final size = 1 << info;
          return readInt(pos + 1, size);
        case 0xD: // dict
          final (len, start) = readLength(pos, info);
          final out = <String, Object?>{};
          for (var i = 0; i < len; i++) {
            final keyRef = readInt(start + i * refSize, refSize);
            final valRef = readInt(start + (len + i) * refSize, refSize);
            final key = readObject(keyRef, depth + 1);
            if (key is String) out[key] = readObject(valRef, depth + 1);
          }
          return out;
        default:
          return null;
      }
    }

    final top = readObject(topObject, 0);
    return top is Map<String, Object?> ? top : null;
  }

  /// 打开已装应用：iOS 只能按 URL scheme 拉起，bundle id 拉不起，
  /// 原生按记录里的 scheme 尝试；无 scheme 返回 false。
  Future<bool> openApp(String packageName) =>
      _invokeBool('openApp', {'packageName': packageName});

  /// iOS 不允许应用卸载其他应用。
  Future<bool> uninstallApp(String packageName) async => false;

  /// 兜底：分享 IPA 文件给侧载工具（不是系统安装，iOS 无此机制）。
  Future<bool> installIpa(String path) => shareFile(path);
  Future<bool> openIpaWith(String path) => shareFile(path);

  static bool isSafeWebUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  /// 酷安深链：iOS 版保留校验（关于页开发者链接跳转用）。
  static bool isCoolapkDeepLink(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.userInfo.isNotEmpty || uri.hasPort) return false;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final hostOk =
        host.isEmpty || host == 'coolapk.com' || host == 'www.coolapk.com';
    final pathOk = uri.path.isNotEmpty && uri.path != '/';
    return hostOk && pathOk && scheme == 'coolmarket';
  }

  static bool isSafeExternalUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    final scheme = uri?.scheme.toLowerCase() ?? '';
    return isSafeWebUrl(url) ||
        ((scheme == 'tel' || scheme == 'mailto' || scheme == 'sms') &&
            uri!.path.isNotEmpty) ||
        isCoolapkDeepLink(url);
  }

  Future<bool> openUrl(String url) async =>
      isSafeExternalUrl(url) && await _invokeBool('openUrl', {'url': url});

  Future<bool> openQqGroup(String groupUin) =>
      _invokeBool('openQqGroup', {'groupUin': groupUin});

  /// iOS 无浏览器选择器：直接系统打开（默认浏览器）。
  Future<bool> openUrlChooser(String url) async =>
      isSafeWebUrl(url) && await _invokeBool('openUrl', {'url': url});

  Future<bool> openFile(String path) => _invokeBool('openFile', {'path': path});
  Future<bool> shareText(String text, {String title = ''}) =>
      _invokeBool('shareText', {'text': text, 'title': title});
  Future<bool> shareFile(String path) =>
      _invokeBool('shareFile', {'path': path});

  /// 保存到文件 App（Document Picker 导出）。
  Future<bool> saveToFiles(String path) =>
      _invokeBool('saveToFiles', {'path': path});

  Future<bool> preloadGithubWeb(List<String> urls) =>
      _invokeBool('preloadGithubWeb', {'urls': urls});

  /// 检测某 URL scheme 是否有处理器（弱检测，只证明有应用注册）。
  Future<bool> canOpenScheme(String scheme) =>
      _invokeBool('canOpenScheme', {'scheme': scheme});

  Future<bool> openScheme(String url) =>
      _invokeBool('openScheme', {'url': url});

  /// 设备信息：iOS 版本、机型、可用存储（字节）。
  Future<({double iosVersion, String model, int freeBytes})>
  deviceInfo() async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'deviceInfo',
      );
      final versionText = _s(raw?['systemVersion']);
      final versionParts = versionText.split('.');
      final parsedVersion = versionParts.length >= 2
          ? double.tryParse('${versionParts[0]}.${versionParts[1]}')
          : double.tryParse(versionText);
      return (
        iosVersion:
            (raw?['iosVersion'] as num?)?.toDouble() ?? parsedVersion ?? 0,
        model: _s(raw?['model']),
        freeBytes: _i(raw?['freeBytes'] ?? raw?['freeStorageBytes']),
      );
    } on PlatformException {
      return (iosVersion: 0.0, model: '', freeBytes: 0);
    } on MissingPluginException {
      return (iosVersion: 0.0, model: '', freeBytes: 0);
    } on TypeError {
      return (iosVersion: 0.0, model: '', freeBytes: 0);
    }
  }

  /// 五种安装方式可用性真检测（原生状态+协议弱检测）。
  Future<
    ({
      bool paired,
      bool appleIdLoggedIn,
      bool hasCertificate,
      bool sideStoreDetected,
      bool altStoreDetected,
      bool liveContainerDetected,
      bool featherDetected,
      double iosVersion,
    })
  >
  installMethodStatus() async {
    const empty = (
      paired: false,
      appleIdLoggedIn: false,
      hasCertificate: false,
      sideStoreDetected: false,
      altStoreDetected: false,
      liveContainerDetected: false,
      featherDetected: false,
      iosVersion: 0.0,
    );
    try {
      final raw = await _sideload.invokeMapMethod<dynamic, dynamic>('status');
      if (raw == null) return empty;
      final info = await deviceInfo();
      return (
        paired: raw['hasPairingFile'] == true,
        appleIdLoggedIn: raw['hasAppleIdSession'] == true,
        hasCertificate: raw['hasCertificate'] == true,
        sideStoreDetected: await canOpenScheme('sidestore'),
        altStoreDetected:
            await canOpenScheme('altstore') ||
            await canOpenScheme('altstore-classic'),
        liveContainerDetected: await canOpenScheme('livecontainer'),
        featherDetected: await canOpenScheme('feather'),
        iosVersion: info.iosVersion,
      );
    } on PlatformException {
      return empty;
    } on MissingPluginException {
      return empty;
    } on TypeError {
      return empty;
    }
  }

  /// 应用内安装（SideSign 重签 + minimuxer 安装）。
  /// 返回 (成功, 错误说明, 到期时间戳毫秒)。
  Future<(bool, String, int)> inAppInstall(
    String path, {
    String anisetteSource = 'auto',
    String loopbackBranch = 'auto',
  }) => _invokeSideload('installInApp', {
    'ipaPath': path,
    'anisetteSource': anisetteSource,
    'loopbackBranch': loopbackBranch,
  });

  /// 证书安装（导入证书重签 + 本地 OTA/配对直装）。
  Future<(bool, String, int)> certificateInstall(
    String path, {
    required bool ppqRandomPrefix,
  }) => _invokeSideload('installWithCertificate', {
    'ipaPath': path,
    'ppqPrefix': ppqRandomPrefix,
  });

  /// 续签已记录应用（按方式分发原生）。
  Future<(bool, String, int)> refreshInstall(
    String bundleId,
    String method, {
    String anisetteSource = 'auto',
    String loopbackBranch = 'auto',
  }) => _invokeSideload('renew', {
    'bundleId': bundleId,
    'method': method,
    'anisetteSource': anisetteSource,
    'loopbackBranch': loopbackBranch,
  });

  /// 导入证书文件（.p12+.mobileprovision，Document Picker，原生存钥匙串）。
  Future<(bool, String, int)> importCertificate() =>
      _invokeSideload('importCertificate', const {});

  /// 导入配对文件（.mobiledevicepairing）。
  Future<(bool, String, int)> importPairingFile() =>
      _invokeSideload('importPairingFile', const {});

  /// Apple ID 登录（密码只经通道传给原生层，Dart 不落盘、不进日志）。
  /// 返回 code 供界面处理双重认证等状态，不把未接通冒充登录成功。
  Future<({bool ok, String error, String code, int expiryMs})>
  appleIdLoginDetailed(
    String email,
    String password, {
    String anisetteSource = 'auto',
    String loopbackBranch = 'auto',
  }) => _invokeSideloadDetailed('signInAppleId', {
    'email': email,
    'password': password,
    'anisetteSource': anisetteSource,
    'loopbackBranch': loopbackBranch,
  });

  Future<(bool, String, int)> appleIdLogin(
    String email,
    String password, {
    String anisetteSource = 'auto',
    String loopbackBranch = 'auto',
  }) async {
    final r = await appleIdLoginDetailed(
      email,
      password,
      anisetteSource: anisetteSource,
      loopbackBranch: loopbackBranch,
    );
    return (r.ok, r.error, r.expiryMs);
  }

  Future<({bool ok, String error, String code, int expiryMs})>
  submitAppleIdTwoFactor(String code) =>
      _invokeSideloadDetailed('submitTwoFactor', {'code': code});

  Future<bool> signOutAppleId() async {
    final r = await _invokeSideloadDetailed('signOutAppleId', const {});
    return r.ok;
  }

  Future<(bool, String, int)> _invokeSideload(
    String method,
    Map<String, Object?> args,
  ) async {
    final r = await _invokeSideloadDetailed(method, args);
    return (r.ok, r.error, r.expiryMs);
  }

  /// 签名链各方法时限：登录/验证码 3 分钟，安装/续签 15 分钟
  /// （大包重签+传输 legit 慢）；导入含用户选文件，不设时限。
  /// 超时明确报错不假死，原生任务可能仍在跑，文案如实说明。
  static Duration? _sideloadDeadline(String method) => switch (method) {
    'signInAppleId' || 'submitTwoFactor' => const Duration(minutes: 3),
    'installInApp' ||
    'installWithCertificate' ||
    'renew' => const Duration(minutes: 15),
    _ => null,
  };

  Future<({bool ok, String error, String code, int expiryMs})>
  _invokeSideloadDetailed(String method, Map<String, Object?> args) async {
    try {
      final future = _sideload.invokeMapMethod<dynamic, dynamic>(method, args);
      final deadline = _sideloadDeadline(method);
      final raw = deadline == null
          ? await future
          : await future.timeout(deadline);
      return (
        ok: raw?['ok'] == true,
        error: _s(raw?['error']),
        code: _s(raw?['code']),
        expiryMs: _i(raw?['expiryMs'] ?? raw?['expiresAtMs']),
      );
    } on TimeoutException {
      return (
        ok: false,
        error: tr(
          '操作超时未返回（原生任务可能仍在进行），请稍后查看记录或重试',
          'Timed out waiting for the native task, which may still be '
              'running; check records later or retry',
        ),
        code: 'timeout',
        expiryMs: 0,
      );
    } on PlatformException catch (e) {
      return (
        ok: false,
        error: e.message ?? tr('安装失败', 'Installation failed'),
        code: e.code,
        expiryMs: 0,
      );
    } on MissingPluginException {
      return (
        ok: false,
        error: tr(
          '当前平台不支持此安装方式',
          'The current platform does not support this installation method',
        ),
        code: 'missing_plugin',
        expiryMs: 0,
      );
    } on TypeError {
      return (
        ok: false,
        error: tr('安装通道返回异常', 'Installation channel error'),
        code: 'bad_response',
        expiryMs: 0,
      );
    }
  }

  Future<bool> haptic([String style = 'selection']) =>
      _invokeBool('haptic', {'style': style});

  Future<({bool ok, String error, String code})> authenticateBiometrics(
    String reason,
  ) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'authenticateBiometrics',
        {'reason': reason},
      );
      return (
        ok: raw?['ok'] == true,
        error: _s(raw?['error']),
        code: _s(raw?['code']),
      );
    } on PlatformException catch (e) {
      return (ok: false, error: e.message ?? '', code: e.code);
    } on MissingPluginException {
      return (ok: false, error: '当前平台不支持生物识别', code: 'missing_plugin');
    } on TypeError {
      return (ok: false, error: '生物识别通道返回异常', code: 'bad_response');
    }
  }

  Future<({bool available, String type})> biometricsAvailable() async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'biometricsAvailable',
      );
      return (available: raw?['available'] == true, type: _s(raw?['type']));
    } on PlatformException {
      return (available: false, type: '');
    } on MissingPluginException {
      return (available: false, type: '');
    } on TypeError {
      return (available: false, type: '');
    }
  }

  Future<bool> setAlternateIcon(String? name) =>
      _invokeBool('setAlternateIcon', {'name': name});
  Future<String?> alternateIconName() => _invokeString('alternateIconName');

  Future<bool> indexSpotlight(List<Map<String, Object?>> items) =>
      _invokeBool('indexSpotlight', {'items': items});
  Future<bool> deleteSpotlight(List<String> ids) =>
      _invokeBool('deleteSpotlight', {'ids': ids});
  Future<bool> setCurrentActivity({
    required String type,
    required String title,
    required String url,
  }) => _invokeBool('setCurrentActivity', {
    'type': type,
    'title': title,
    'url': url,
  });

  Future<bool> updateWidgetSnapshot({
    String? expiryAppName,
    int? expiryAtMs,
    List<String> hotRepos = const [],
  }) => _invokeBool('updateWidgetSnapshot', {
    'expiryAppName': expiryAppName,
    'expiryDateEpoch': expiryAtMs == null ? null : expiryAtMs / 1000,
    'hotRepos': hotRepos,
    'updatedAtEpoch': DateTime.now().millisecondsSinceEpoch / 1000,
  });

  Future<({bool ok, String id, String error, String code})> startLiveActivity({
    required bool enabled,
    required String kind,
    required String title,
    required double progress,
    required String statusText,
    String bundleId = '',
    int? expiryAtMs,
  }) async {
    if (!enabled) {
      return (ok: false, id: '', error: '灵动岛已关闭', code: 'disabled');
    }
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'startLiveActivity',
        {
          'enabled': true,
          'kind': kind,
          'title': title,
          'progress': progress,
          'statusText': statusText,
          'bundleId': bundleId,
          'expiryDateEpoch': expiryAtMs == null ? null : expiryAtMs / 1000,
        },
      );
      return (
        ok: raw?['ok'] == true,
        id: _s(raw?['id']),
        error: _s(raw?['error']),
        code: _s(raw?['code']),
      );
    } on PlatformException catch (e) {
      return (ok: false, id: '', error: e.message ?? '', code: e.code);
    } on MissingPluginException {
      return (ok: false, id: '', error: '当前平台不支持灵动岛', code: 'missing_plugin');
    } on TypeError {
      return (ok: false, id: '', error: '灵动岛通道返回异常', code: 'bad_response');
    }
  }

  Future<bool> updateLiveActivity({
    required String id,
    required String title,
    required double progress,
    required String statusText,
  }) async {
    if (id.isEmpty) return false;
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'updateLiveActivity',
        {
          'id': id,
          'title': title,
          'progress': progress,
          'statusText': statusText,
        },
      );
      return raw?['ok'] == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }

  Future<bool> endLiveActivity([String? id]) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'endLiveActivity',
        {'id': id},
      );
      return raw?['ok'] == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }

  Future<({bool ok, String value, String error, String code})> scanCode() =>
      _invokeValueMethod('scanCode', const {}, 'value');
  Future<({bool ok, String value, String error, String code})> speechRecognize({
    String locale = 'zh-CN',
  }) => _invokeValueMethod('speechRecognize', {'locale': locale}, 'text');
  Future<({bool ok, String value, String error, String code})> startWebAuth({
    required String url,
    required String callbackScheme,
    bool ephemeral = false,
  }) => _invokeValueMethod('startWebAuth', {
    'url': url,
    'callbackScheme': callbackScheme,
    'ephemeral': ephemeral,
  }, 'url');

  Future<({bool ok, String value, String error, String code})>
  _invokeValueMethod(
    String method,
    Map<String, Object?> args,
    String valueKey,
  ) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        method,
        args,
      );
      return (
        ok: raw?['ok'] == true,
        value: _s(raw?[valueKey]),
        error: _s(raw?['error']),
        code: _s(raw?['code']),
      );
    } on PlatformException catch (e) {
      return (ok: false, value: '', error: e.message ?? '', code: e.code);
    } on MissingPluginException {
      return (
        ok: false,
        value: '',
        error: '当前平台不支持此功能',
        code: 'missing_plugin',
      );
    } on TypeError {
      return (ok: false, value: '', error: '系统通道返回异常', code: 'bad_response');
    }
  }

  /// 后台续签到期检查开关（BGAppRefreshTask + 本地通知）。
  Future<bool> setBackgroundAutoUpdate(bool enabled) =>
      _invokeBool('scheduleBackgroundRefresh', {'enabled': enabled});

  /// 灵动岛开关同步原生：默认关，关时立即结束已启动的 Live Activity。
  Future<bool> setLiveActivitiesEnabled(bool enabled) =>
      _invokeBool('setLiveActivitiesEnabled', {'enabled': enabled});

  Future<bool> requestNotificationPermission() =>
      _invokeBool('requestNotificationPermission', const {});

  Future<bool> scheduleExpiryNotification(
    String id,
    String title,
    String body,
    int atMs, {
    String url = 'gitapps://renew',
  }) => _invokeBool('scheduleExpiryNotification', {
    'id': id,
    'title': title,
    'body': body,
    'atMs': atMs,
    'url': url,
  });

  /// iOS 无电池优化豁免概念。
  Future<bool> isBatteryExempt() async => true;
  Future<bool> openBatterySettings() async => false;

  Future<bool> exportBackupFile(String fileName, String content) =>
      _invokeBool('exportBackup', {'fileName': fileName, 'content': content});
  Future<String?> importBackupFile() => _invokeString('importBackup');

  /// 安全存储：iOS Keychain。Token 只走这里。
  Future<bool> secureStore(String key, String value) =>
      _invokeBool('secureStore', {'key': key, 'value': value});
  Future<String?> secureRead(String key) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('secureRead', {
        'key': key,
      });
      return raw is String ? raw : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> secureDelete(String key) =>
      _invokeBool('secureDelete', {'key': key});

  Future<String?> _invokeString(String method) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(method);
      return raw is String ? raw : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> _invokeBool(String method, Map<String, Object?> args) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(method, args);
      return raw == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }
}
