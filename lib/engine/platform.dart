// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安卓平台通道：目录、已装应用、图标、安装/打开。
/// Kotlin 侧在 android/app/src/main/kotlin/com/lhjyxy99/gitapps/。
library;

import 'apk_extract.dart';
import 'l10n.dart';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';

import 'models.dart';

class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const _channel = MethodChannel('com.lhjyxy99.gitapps/platform');

  void Function(String url)? onIncomingUrl;

  /// 分享/打开配置文件到 GitApps 时的导入文本回调。
  void Function(String text)? onIncomingImportText;

  /// Windows 拖拽到窗口的文件路径列表。
  void Function(List<String> paths)? onIncomingFiles;

  /// 提取 APK 进度：包名 → (已复制, 总字节)，原生节流回调。
  final ValueNotifier<Map<String, (int, int)>> extractProgress = ValueNotifier(
    const {},
  );

  static String _s(Object? v) => v is String ? v : '';
  static int _i(Object? v) => v is num ? v.toInt() : 0;

  void init() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'incomingUrl') {
        final url = call.arguments;
        if (url is String && url.isNotEmpty) onIncomingUrl?.call(url);
      } else if (call.method == 'incomingImportText') {
        final text = call.arguments;
        if (text is String && text.trim().isNotEmpty) {
          onIncomingImportText?.call(text);
        }
      } else if (call.method == 'incomingFiles') {
        final raw = call.arguments;
        if (raw is List) {
          final paths = raw.whereType<String>().toList();
          if (paths.isNotEmpty) onIncomingFiles?.call(paths);
        }
      } else if (call.method == 'extractProgress') {
        final args = call.arguments;
        if (args is Map) {
          final pkg = args['packageName'];
          final copied = args['copied'];
          final total = args['total'];
          if (pkg is String && copied is num && total is num) {
            extractProgress.value = {
              ...extractProgress.value,
              pkg: (copied.toInt(), total.toInt()),
            };
          }
        }
      }
      return null;
    });
  }

  Future<String?> supportDir() => _invokeString('supportDir');

  /// 马达检测：(hasVibrator, hasAmplitudeControl)，读不到 (null,null)。
  Future<(bool?, bool?)> vibratorInfo() async {
    try {
      final r = await _channel.invokeMethod<Map>('vibratorInfo');
      if (r == null) return (null, null);
      return (r['hasVibrator'] as bool?, r['hasAmplitudeControl'] as bool?);
    } catch (_) {
      return (null, null);
    }
  }

  /// 分级振动：kind=tap/switchToggle/downloadDone/
  /// installSuccess/failure，intensity 1轻/2中/3强。
  Future<bool> vibrate(String kind, int intensity) async {
    try {
      return await _channel.invokeMethod<bool>('vibrate', {
            'kind': kind,
            'intensity': intensity,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 冷启动分享文件打开的待导入配置文本（取走即清）。
  Future<String?> takePendingImportText() =>
      _invokeString('takePendingImportText');

  /// 设备系统语言列表（BCP-47 标签，原生读 Resources.getSystem，
  /// 不受单应用语言覆盖影响）；失败返回空，调用方用引擎列表兜底。
  Future<List<String>> systemLocales() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('systemLocales');
      return raw?.whereType<String>().toList() ?? const [];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  Future<String?> initialUrl() => _invokeString('initialUrl');

  /// 打开系统「默认打开」设置，把 GitHub 链接设为 GitApps 打开。
  Future<bool> openDefaultLinkSettings() =>
      _invokeBool('openDefaultLinkSettings', const {});
  Future<String?> downloadDir() => _invokeString('downloadDir');

  List<InstalledApp> _lastInstalledApps = const [];

  Future<List<InstalledApp>> installedApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('installedApps');
      // 读取失败不等于空列表：保留上次成功结果，不清空
      // 应用库/角标（真空列表 raw=[] 仍正常返回空）。
      if (raw == null) return _lastInstalledApps;
      final apps = raw.whereType<Map>().map((m) {
        final j = m.cast<dynamic, dynamic>();
        return InstalledApp(
          label: _s(j['label']),
          packageName: _s(j['packageName']),
          versionName: _s(j['versionName']),
          versionCode: _i(j['versionCode']),
          signingFingerprint: _s(j['signingFingerprint']),
          signingFingerprints: [
            for (final e in (j['signingFingerprints'] as List? ?? const []))
              if (e is String && e.isNotEmpty) e,
          ],
          installerKind: _s(j['installerKind']).isEmpty
              ? 'unknown'
              : _s(j['installerKind']),
          manifestHint: _s(j['manifestHint']),
          manifestHints: [
            for (final e in (j['manifestHints'] as List? ?? const []))
              if (e is String && e.isNotEmpty) e,
          ],
          lastUpdateTime: _i(j['lastUpdateTime']),
          isSystemApp: j['isSystemApp'] == true,
        );
      }).toList();
      _lastInstalledApps = apps;
      return apps;
    } on PlatformException {
      return _lastInstalledApps;
    } on MissingPluginException {
      return _lastInstalledApps;
    } on TypeError {
      return _lastInstalledApps;
    }
  }

  /// 图标缓存有界 LRU（128），null 不缓存（下次可重试，不永久占位）。
  final _iconCache = <String, Uint8List>{};
  final _iconInFlight = <String, Future<Uint8List?>>{};

  /// 同步读图标缓存：(是否命中, 字节)。命中时 UI 直接显示不闪占位。
  (bool, Uint8List?) cachedAppIcon(String packageName) =>
      (_iconCache.containsKey(packageName), _iconCache[packageName]);

  Future<Uint8List?> appIcon(String packageName) {
    final cached = _iconCache.remove(packageName);
    if (cached != null) {
      _iconCache[packageName] = cached; // LRU 触碰
      return Future.value(cached);
    }
    return _iconInFlight.putIfAbsent(packageName, () async {
      Uint8List? bytes;
      try {
        final raw = await _channel.invokeMethod<dynamic>('appIcon', {
          'packageName': packageName,
        });
        bytes = raw is Uint8List ? raw : null;
      } on PlatformException {
        bytes = null;
      } on MissingPluginException {
        bytes = null;
      } on TypeError {
        bytes = null;
      }
      _iconInFlight.remove(packageName);
      if (bytes != null) {
        _iconCache[packageName] = bytes;
        while (_iconCache.length > 128) {
          _iconCache.remove(_iconCache.keys.first);
        }
      }
      return bytes;
    });
  }

  /// 解析下载的 APK 自身包名/版本/签名指纹（安装收录与
  /// 安装前签名校验用），解析不到返回 null。
  /// signingFingerprints 为 APK 签名证书 SHA-256 全集
  /// （冒号分隔大写，含证书轮换历史/多签名者）；读不到
  /// 为空列表，调用方 fail-closed 不得放行需比对的安装。
  Future<
    ({
      String packageName,
      String versionName,
      int versionCode,
      List<String> signingFingerprints,
    })?
  >
  apkPackageInfo(String path) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'apkPackageInfo',
        {'path': path},
      );
      if (raw == null) return null;
      final pkg = _s(raw['packageName']);
      if (pkg.isEmpty) return null;
      return (
        packageName: pkg,
        versionName: _s(raw['versionName']),
        versionCode: _i(raw['versionCode']),
        signingFingerprints: _fingerprints(raw['signingFingerprints']),
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static List<String> _fingerprints(Object? raw) => raw is List
      ? raw.whereType<String>().where((f) => f.trim().isNotEmpty).toList()
      : const [];

  /// 已装应用签名证书 SHA-256 指纹全集（审计 P0 安装前
  /// 比对用）；[packageName] 为空取 GitApps 自身证书
  /// （自更新固定比对）。读不到返回空列表，调用方
  /// fail-closed 阻断需比对的安装，不假装已校验。
  Future<List<String>> installedSigningFingerprints([
    String packageName = '',
  ]) async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>(
        'installedSigningFingerprints',
        {'packageName': packageName},
      );
      return _fingerprints(raw);
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  Future<bool> openApp(String packageName) =>
      _invokeBool('openApp', {'packageName': packageName});

  /// 拉起系统卸载确认（ACTION_DELETE），不直接静默卸载。
  Future<bool> uninstallApp(String packageName) =>
      _invokeBool('uninstallApp', {'packageName': packageName});

  /// 提取已装应用 APK 到 Downloads/GitApps（单包 .apk，
  /// 有 splits 打包 .apks）。失败抛 PlatformException 带错误码。
  /// [temp] 为真时提取到应用缓存临时目录供分享（到期自动
  /// 清，见 package_cleanup 宽限策略）；为假保存到
  /// Downloads/GitApps，是用户文件不自动删。
  Future<ExtractApkResult?> extractApk(
    String packageName,
    String baseName, {
    bool temp = false,
  }) async {
    final raw = await _channel.invokeMethod<dynamic>('extractApk', {
      'packageName': packageName,
      'baseName': baseName,
      'temp': temp,
    });
    return ExtractApkResult.fromMap(raw);
  }

  /// 清理到期的分享临时包（只清缓存临时目录内超过
  /// [minAgeMs] 的文件），返回清理个数。系统分享无可靠
  /// 读完回调，调用方传宽限期，不立即删防分享失败。
  Future<int> cleanupShareTemp(int minAgeMs) async {
    try {
      return await _channel.invokeMethod<int>('cleanupShareTemp', {
            'minAgeMs': minAgeMs,
          }) ??
          0;
    } on PlatformException {
      return 0;
    } on MissingPluginException {
      return 0;
    }
  }

  /// 删除单个分享临时包（分享面板没拉起/明确失败时用，
  /// 原生只认临时目录内文件名，保存到下载的文件删不掉）。
  Future<bool> deleteShareTemp(String name) =>
      _invokeBool('deleteShareTemp', {'name': name});

  Future<bool> shareExtracted(String uri, String name) =>
      _invokeBool('shareExtracted', {'uri': uri, 'name': name});

  Future<bool> openExtracted(String uri, String name) =>
      _invokeBool('openExtracted', {'uri': uri, 'name': name});

  Future<bool> installApk(String path) =>
      _invokeBool('installApk', {'path': path});

  // ---- Windows 安装链（原生 platform_bridge.cpp）----

  /// Authenticode 状态：(status, signer)，status 为
  /// signed/unsigned/invalid/unknown，明示不冒充。
  Future<(String, String)> authenticodeInfo(String path) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'authenticodeInfo',
        {'path': path},
      );
      if (raw == null) return ('unknown', '');
      return (
        _s(raw['status']).isEmpty ? 'unknown' : _s(raw['status']),
        _s(raw['signer']),
      );
    } on PlatformException {
      return ('unknown', '');
    } on MissingPluginException {
      return ('unknown', '');
    }
  }

  /// 按 WindowsInstallPlan 分流执行：action/silentArgs 由
  /// windows_install.dart 纯逻辑决定，原生只执行。
  Future<(bool, String)> installWindowsPackage(
    String path, {
    required String action,
    String? silentArgs,
  }) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'installWindowsPackage',
        {'path': path, 'action': action, 'silentArgs': silentArgs ?? ''},
      );
      if (raw == null) return (false, 'launch_failed');
      return (raw['ok'] == true, _s(raw['error']));
    } on PlatformException catch (e) {
      return (false, e.code);
    } on MissingPluginException {
      return (false, 'not_supported');
    }
  }

  /// 卸载入口：注册表 UninstallString 提权拉起系统卸载向导。
  Future<(bool, String)> uninstallWindowsApp(String uninstallString) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'uninstallWindowsApp',
        {'uninstallString': uninstallString},
      );
      if (raw == null) return (false, 'uninstall_launch_failed');
      return (raw['ok'] == true, _s(raw['error']));
    } on PlatformException catch (e) {
      return (false, e.code);
    } on MissingPluginException {
      return (false, 'not_supported');
    }
  }

  Future<bool> registerProtocol() => _invokeBool('registerProtocol', const {});

  /// 任务栏下载进度：value 0..1，负数清除。
  Future<bool> taskbarProgress(double value) =>
      _invokeBool('taskbarProgress', {'value': value});

  /// 用其他应用打开 APK（系统选择器），自定义安装方式之一。
  Future<bool> openApkWith(String path) =>
      _invokeBool('openApkWith', {'path': path});

  /// 只放行 http/https，拒绝 file/content/intent/javascript/data/blob 等。
  static bool isSafeWebUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  /// 酷安深链校验：只认 coolmarket 的酷安站内路径，以及
  /// intent 包装的同类链接（scheme/package 必须精确匹配官方值）。
  /// 任意网站塞来的 intent 组件、动作或仿冒主机一律拒绝，
  /// 原生侧还会重组为锁定官方包名的 ACTION_VIEW，不透传 extras。
  static bool isCoolapkDeepLink(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.userInfo.isNotEmpty || uri.hasPort) return false;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final hostOk =
        host.isEmpty || host == 'coolapk.com' || host == 'www.coolapk.com';
    final pathOk = uri.path.isNotEmpty && uri.path != '/';
    if (!hostOk || !pathOk) return false;
    if (scheme == 'coolmarket') return true;
    if (scheme != 'intent') return false;
    // intent://www.coolapk.com/u/123#Intent;scheme=coolmarket;
    // package=com.coolapk.market;...;end
    final parts = uri.fragment.split(';');
    if (parts.isEmpty || parts.first != 'Intent' || parts.last != 'end') {
      return false;
    }
    String? intentScheme;
    String? intentPackage;
    for (final part in parts.skip(1).take(parts.length - 2)) {
      final eq = part.indexOf('=');
      if (eq <= 0) return false;
      final key = part.substring(0, eq);
      final value = part.substring(eq + 1);
      switch (key) {
        case 'scheme':
          intentScheme = value.toLowerCase();
        case 'package':
          intentPackage = value;
        case 'action':
          if (value != 'android.intent.action.VIEW') return false;
        case 'category':
          if (value != 'android.intent.category.BROWSABLE' &&
              value != 'android.intent.category.DEFAULT') {
            return false;
          }
        default:
          // component/type/extras/browser_fallback_url 等不透传；
          // fallback 只是未装 App 时的网页，当前页本就是网页。
          if (key == 'launchFlags') {
            if (int.tryParse(value) == null &&
                int.tryParse(value.replaceFirst('0x', ''), radix: 16) == null) {
              return false;
            }
          } else if (key != 'S.browser_fallback_url') {
            return false;
          }
      }
    }
    return intentScheme == 'coolmarket' &&
        intentPackage == 'com.coolapk.market';
  }

  /// 外链打开白名单（与原生对齐）：网页、tel/mailto/sms，
  /// 以及校验过的酷安深链；其余 scheme 拒绝。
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

  /// 直接拉起 QQ 加群（不进浏览器）；未装 QQ/TIM 返回 false。
  Future<bool> openQqGroup(String groupUin) =>
      _invokeBool('openQqGroup', {'groupUin': groupUin});

  /// 系统浏览器选择器打开（默认弹出选择，可选手机上任意浏览器，
  /// 排除 GitApps 自身，避免 github.com 链接选回自己）。
  Future<bool> openUrlChooser(String url) async =>
      isSafeWebUrl(url) && await _invokeBool('openUrlChooser', {'url': url});

  /// 用其他应用打开任意已下载文件（非 APK 资产）。
  Future<bool> openFile(String path) => _invokeBool('openFile', {'path': path});

  /// 分享文本（链接等），系统分享选择器。
  Future<bool> shareText(String text, {String title = ''}) =>
      _invokeBool('shareText', {'text': text, 'title': title});

  /// 打开下载目录（系统文件管理器）；失败返回 false，
  /// 调用方给路径复制兜底。
  Future<bool> openDownloadDir() => _invokeBool('openDownloadDir', {});

  /// 分享已下载文件。
  Future<bool> shareFile(String path) =>
      _invokeBool('shareFile', {'path': path});

  /// 选自定义下载文件夹（SAF 持久授权）；用户取消/没授予
  /// 权限返回 null，调用方保持原位置（默认本地）。
  Future<({String uri, String label})?> pickDownloadFolder() async {
    try {
      final r = await _channel.invokeMethod<Map>('pickDownloadFolder');
      if (r == null) return null;
      final uri = _s(r['uri']);
      if (uri.isEmpty) return null;
      return (uri: uri, label: _s(r['label']));
    } catch (_) {
      return null;
    }
  }

  /// 下载完成后导出副本到设置选的位置（public 公共下载
  /// 目录 / custom 自定义文件夹）。失败返回 ok=false，
  /// 本地原文件保留，安装/分享不受影响。
  Future<({bool ok, String location, String error})> exportDownloadedFile(
    String path, {
    required String mode,
    String treeUri = '',
  }) async {
    try {
      final r = await _channel.invokeMethod<Map>('exportDownloadedFile', {
        'path': path,
        'mode': mode,
        'treeUri': treeUri,
      });
      if (r == null) return (ok: false, location: '', error: 'no_result');
      return (
        ok: r['ok'] == true,
        location: _s(r['location']),
        error: _s(r['error']),
      );
    } catch (_) {
      return (ok: false, location: '', error: 'platform_error');
    }
  }

  /// 删除导出副本（安装确认后自动删包同步删公共/自定义副本）。
  Future<bool> deleteExportedFile(
    String name, {
    required String mode,
    String treeUri = '',
  }) async {
    try {
      return await _channel.invokeMethod<bool>('deleteExportedFile', {
            'name': name,
            'mode': mode,
            'treeUri': treeUri,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// 内置浏览器 GitHub 常用位置预下载：后台隐藏 WebView 串行
  /// 预热外壳资源进共享缓存（原生白名单只认 github.com，
  /// 6 小时节流、成功才写节流时刻）。[loginIntent] 为进入
  /// 登录入口时触发：不被登录暂停门挡住（暖的正是登录
  /// 外壳），授权浏览器真加载时原生停掉它让带宽。
  /// 返回是否真正启动，节流时 false 不假报。
  Future<bool> preloadGithubWeb(
    List<String> urls, {
    bool loginIntent = false,
  }) => _invokeBool('preloadGithubWeb', {
    'urls': urls,
    'loginIntent': loginIntent,
  });

  /// 当前网络是否计费/弱网（原生 ConnectivityManager）：
  /// 计费网络或下行带宽估计 <2Mbps 判真，预加载自动降一档。
  /// 通道不可用/无权限时返回 false（不误降级，预取仍有界）。
  Future<bool> networkMeteredOrWeak() async {
    try {
      return await _channel.invokeMethod<bool>('networkMeteredOrWeak') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }

  /// 当前网络选线分桶键（原生 ConnectivityManager +
  /// TelephonyManager）：`wifi`/`ethernet`/
  /// `cellular:<小写运营商名>`/`other`，供 mirrors 分桶
  /// 记忆选线（赋值给 currentRouteBucket，内部规范化）。
  /// 通道不可用/返回空时返回 `unknown`（只用全局延迟表，
  /// 不建桶，不误记到错误网络名下）。
  /// 内置浏览器内核版本（v1.6.2.0 诊断）：系统 WebView
  /// 提供包名+版本号；读不到返回空串，调用方如实显示
  /// 未知，不猜版本。低版本判据见 image_accel
  /// isLowWebViewVersion（主版本小于 100 引导扫码/
  /// Custom Tabs，凭据页仍官方直连）。
  Future<({String packageName, String versionName})> webViewInfo() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('webViewVersion');
      if (raw is Map) {
        return (
          packageName: _s(raw['packageName']),
          versionName: _s(raw['versionName']),
        );
      }
    } on PlatformException {
      // 落空串兜底
    } on MissingPluginException {
      // 落空串兜底
    } on TypeError {
      // 落空串兜底
    }
    return (packageName: '', versionName: '');
  }

  Future<String> networkBucket() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('networkBucket');
      return raw is String && raw.trim().isNotEmpty ? raw : 'unknown';
    } on PlatformException {
      return 'unknown';
    } on MissingPluginException {
      return 'unknown';
    } on TypeError {
      return 'unknown';
    }
  }

  /// 安装方式可用性真检测：Root/Shizuku 是否就绪。
  Future<
    ({
      bool root,
      bool rootPermission,
      bool shizukuInstalled,
      bool shizukuRunning,
      bool shizukuPermission,
      bool dhizukuInstalled,
      bool dhizukuActive,
      bool dhizukuPermission,
      bool statusError,
    })
  >
  installMethodStatus() async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'installMethodStatus',
      );
      return (
        root: raw?['root'] == true,
        rootPermission: raw?['rootPermission'] == true,
        shizukuInstalled: raw?['shizukuInstalled'] == true,
        shizukuRunning: raw?['shizukuRunning'] == true,
        shizukuPermission: raw?['shizukuPermission'] == true,
        dhizukuInstalled: raw?['dhizukuInstalled'] == true,
        dhizukuActive: raw?['dhizukuActive'] == true,
        dhizukuPermission: raw?['dhizukuPermission'] == true,
        statusError: raw == null,
      );
    } on PlatformException {
      return (
        root: false,
        rootPermission: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
        statusError: true,
      );
    } on MissingPluginException {
      return (
        root: false,
        rootPermission: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
        statusError: true,
      );
    } on TypeError {
      return (
        root: false,
        rootPermission: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
        statusError: true,
      );
    }
  }

  /// 自动申请安装权限并等待用户决定：root/shizuku/dhizuku/system。
  /// 返回 (是否已授权, 说明)。已授权立即返回，不重复弹窗。
  Future<(bool, String)> requestInstallPermission(String method) =>
      _invokeInstall('requestInstallPermission', {'method': method});

  /// 超级权限静默安装：返回 (成功, 错误说明)。未就绪明确报错不假装。
  /// [signatureRiskConfirmed] 仅当用户已在风险弹窗点
  /// 「无视风险继续安装」时为真，原生静默校验凭此放行
  /// 签名类问题（包名/降级仍拦）；未确认绝不静默绕过。
  Future<(bool, String)> rootInstall(
    String path, {
    bool signatureRiskConfirmed = false,
  }) => _invokeInstall('rootInstall', {
    'path': path,
    'signatureRiskConfirmed': signatureRiskConfirmed,
  });

  /// Shizuku 静默安装：返回 (成功, 错误说明)。
  Future<(bool, String)> shizukuInstall(
    String path, {
    bool signatureRiskConfirmed = false,
  }) => _invokeInstall('shizukuInstall', {
    'path': path,
    'signatureRiskConfirmed': signatureRiskConfirmed,
  });

  /// Dhizuku 静默安装：返回 (成功, 错误说明)。
  Future<(bool, String)> dhizukuInstall(
    String path, {
    bool signatureRiskConfirmed = false,
  }) => _invokeInstall('dhizukuInstall', {
    'path': path,
    'signatureRiskConfirmed': signatureRiskConfirmed,
  });

  Future<(bool, String)> _invokeInstall(
    String method,
    Map<String, Object?> args,
  ) async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        method,
        args,
      );
      return (raw?['ok'] == true, _s(raw?['error']));
    } on PlatformException catch (e) {
      return (false, e.message ?? tr('安装失败', 'Installation failed'));
    } on MissingPluginException {
      return (
        false,
        tr(
          '当前平台不支持此安装方式',
          'The current platform does not support this installation method',
        ),
      );
    } on TypeError {
      return (false, tr('安装通道返回异常', 'Installation channel returns exception'));
    }
  }

  /// 已装的第三方安装器应用（能处理 APK 安装的应用）。
  /// 返回 null 表示通道异常（与真没有第三方安装器区分）。
  Future<List<({String label, String packageName, String activityName})>?>
  installerApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('installerApps');
      if (raw == null) return null;
      return raw
          .whereType<Map>()
          .map((m) {
            final j = m.cast<dynamic, dynamic>();
            return (
              label: _s(j['label']),
              packageName: _s(j['packageName']),
              activityName: _s(j['activityName']),
            );
          })
          .where((a) => a.packageName.isNotEmpty)
          .toList();
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 用指定第三方安装器打开 APK（activityName 非空时锁定组件）。
  Future<bool> installWithPackage(
    String path,
    String packageName, {
    String activityName = '',
  }) => _invokeBool('installWithPackage', {
    'path': path,
    'packageName': packageName,
    'activityName': activityName,
  });

  /// 后台自动下载安装开关同步（开=登记定时闹钟，关=完全取消）。
  /// [immediateCheck] 只许用户手动开开关时传 true：立即启动
  /// 前台服务检查一次。启动/引导页/导入恢复等同步一律 false，
  /// 打开软件不启动前台服务、不建通知渠道，避免华为等 ROM
  /// 在引导页弹「是否允许发送通知」（通知权限已删除）。
  Future<bool> setBackgroundAutoUpdate(
    bool enabled, {
    bool immediateCheck = false,
  }) => _invokeBool('setBackgroundAutoUpdate', {
    'enabled': enabled,
    'immediateCheck': immediateCheck,
  });

  /// 后台自动更新健康快照：原生被系统限制时不再静默，
  /// 设置页据此如实提示（enabled/scheduleError/
  /// startBlockedAt/startBlockedWhy/timedOutAt/
  /// nextTriggerAt）。取不到返回空 Map，按「未知」处理。
  Future<Map<String, Object?>> backgroundHealth() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('backgroundHealth');
      return raw is Map
          ? raw.map((k, v) => MapEntry('$k', v as Object?))
          : const {};
    } catch (_) {
      return const {};
    }
  }

  /// 电池优化豁免状态与系统设置真入口（后台保活引导）。
  Future<bool> isBatteryExempt() => _invokeBool('isBatteryExempt', {});
  Future<bool> openBatterySettings() => _invokeBool('openBatterySettings', {});

  /// 系统文件选择器保存备份文件；用户取消返回 false。
  Future<bool> exportBackupFile(String fileName, String content) =>
      _invokeBool('exportBackup', {'fileName': fileName, 'content': content});

  /// 系统文件选择器读取备份文件；取消返回 null。
  Future<String?> importBackupFile() => _invokeString('importBackup');

  /// 安全存储：Android Keystore AES-GCM 加密后存 SharedPreferences，
  /// Token 等敏感值只走这里，绝不进 JSON/备份/日志。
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
