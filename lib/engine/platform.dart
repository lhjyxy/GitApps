// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 安卓平台通道：目录、已装应用、图标、安装/打开。
/// Kotlin 侧在 android/app/src/main/kotlin/com/lhjyxy99/gitapps/。
library;

import 'package:flutter/services.dart';

import 'models.dart';

class PlatformBridge {
  PlatformBridge._();
  static final PlatformBridge instance = PlatformBridge._();

  static const _channel = MethodChannel('com.lhjyxy99.gitapps/platform');

  void Function(String url)? onIncomingUrl;

  static String _s(Object? v) => v is String ? v : '';
  static int _i(Object? v) => v is num ? v.toInt() : 0;

  void init() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'incomingUrl') {
        final url = call.arguments;
        if (url is String && url.isNotEmpty) onIncomingUrl?.call(url);
      }
      return null;
    });
  }

  Future<String?> supportDir() => _invokeString('supportDir');
  Future<String?> initialUrl() => _invokeString('initialUrl');
  Future<String?> downloadDir() => _invokeString('downloadDir');

  Future<List<InstalledApp>> installedApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('installedApps');
      if (raw == null) return const [];
      return raw.whereType<Map>().map((m) {
        final j = m.cast<dynamic, dynamic>();
        return InstalledApp(
          label: _s(j['label']),
          packageName: _s(j['packageName']),
          versionName: _s(j['versionName']),
          versionCode: _i(j['versionCode']),
          signingFingerprint: _s(j['signingFingerprint']),
          installerKind: _s(j['installerKind']).isEmpty
              ? 'unknown'
              : _s(j['installerKind']),
          manifestHint: _s(j['manifestHint']),
          lastUpdateTime: _i(j['lastUpdateTime']),
        );
      }).toList();
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    } on TypeError {
      return const [];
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

  /// 解析下载的 APK 自身包名/版本（安装收录用），解析不到返回 null。
  Future<({String packageName, String versionName, int versionCode})?>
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
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> openApp(String packageName) =>
      _invokeBool('openApp', {'packageName': packageName});

  /// 拉起系统卸载确认（ACTION_DELETE），不直接静默卸载。
  Future<bool> uninstallApp(String packageName) =>
      _invokeBool('uninstallApp', {'packageName': packageName});

  Future<bool> installApk(String path) =>
      _invokeBool('installApk', {'path': path});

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

  Future<bool> openUrl(String url) async =>
      isSafeWebUrl(url) && await _invokeBool('openUrl', {'url': url});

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

  /// 分享已下载文件。
  Future<bool> shareFile(String path) =>
      _invokeBool('shareFile', {'path': path});

  /// 安装方式可用性真检测：Root/Shizuku 是否就绪。
  Future<
    ({
      bool root,
      bool shizukuInstalled,
      bool shizukuRunning,
      bool shizukuPermission,
      bool dhizukuInstalled,
      bool dhizukuActive,
      bool dhizukuPermission,
    })
  >
  installMethodStatus() async {
    try {
      final raw = await _channel.invokeMapMethod<dynamic, dynamic>(
        'installMethodStatus',
      );
      return (
        root: raw?['root'] == true,
        shizukuInstalled: raw?['shizukuInstalled'] == true,
        shizukuRunning: raw?['shizukuRunning'] == true,
        shizukuPermission: raw?['shizukuPermission'] == true,
        dhizukuInstalled: raw?['dhizukuInstalled'] == true,
        dhizukuActive: raw?['dhizukuActive'] == true,
        dhizukuPermission: raw?['dhizukuPermission'] == true,
      );
    } on PlatformException {
      return (
        root: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
      );
    } on MissingPluginException {
      return (
        root: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
      );
    } on TypeError {
      return (
        root: false,
        shizukuInstalled: false,
        shizukuRunning: false,
        shizukuPermission: false,
        dhizukuInstalled: false,
        dhizukuActive: false,
        dhizukuPermission: false,
      );
    }
  }

  /// 自动申请安装权限并等待用户决定：root/shizuku/dhizuku/system。
  /// 返回 (是否已授权, 说明)。已授权立即返回，不重复弹窗。
  Future<(bool, String)> requestInstallPermission(String method) =>
      _invokeInstall('requestInstallPermission', {'method': method});

  /// Root 静默安装：返回 (成功, 错误说明)。未就绪明确报错不假装。
  Future<(bool, String)> rootInstall(String path) =>
      _invokeInstall('rootInstall', {'path': path});

  /// Shizuku 静默安装：返回 (成功, 错误说明)。
  Future<(bool, String)> shizukuInstall(String path) =>
      _invokeInstall('shizukuInstall', {'path': path});

  /// Dhizuku 静默安装：返回 (成功, 错误说明)。
  Future<(bool, String)> dhizukuInstall(String path) =>
      _invokeInstall('dhizukuInstall', {'path': path});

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
      return (false, e.message ?? '安装失败');
    } on MissingPluginException {
      return (false, '当前平台不支持此安装方式');
    } on TypeError {
      return (false, '安装通道返回异常');
    }
  }

  /// 已装的第三方安装器应用（能处理 APK 安装的应用）。
  Future<List<({String label, String packageName})>> installerApps() async {
    try {
      final raw = await _channel.invokeListMethod<dynamic>('installerApps');
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) {
            final j = m.cast<dynamic, dynamic>();
            return (label: _s(j['label']), packageName: _s(j['packageName']));
          })
          .where((a) => a.packageName.isNotEmpty)
          .toList();
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  /// 用指定第三方安装器打开 APK。
  Future<bool> installWithPackage(String path, String packageName) =>
      _invokeBool('installWithPackage', {
        'path': path,
        'packageName': packageName,
      });

  /// 后台自动下载安装开关同步（开=定时闹钟+前台服务，关=完全取消）。
  Future<bool> setBackgroundAutoUpdate(bool enabled) =>
      _invokeBool('setBackgroundAutoUpdate', {'enabled': enabled});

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
