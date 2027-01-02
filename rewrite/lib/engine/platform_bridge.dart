// Windows 平台通道（runner/platform_bridge.cpp 对应）。
// 托盘/JumpList/协议/单实例/窗口记忆/Snap 由原生层
// 负责（逐文件审阅见 REUSE-AUDIT-platform.md）；此处只
// 做 Dart 侧调用与回调，失败一律降级不崩。
import 'package:flutter/services.dart';

import 'installed_app.dart';

class PlatformBridge {
  PlatformBridge._();
  static final instance = PlatformBridge._();
  static const _ch = MethodChannel('com.lhjyxy99.gitapps/platform');
  void Function(String url)? onIncomingUrl;
  void Function(List<String> paths)? onIncomingFiles;

  void init() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'incomingUrl' && call.arguments is String) {
        onIncomingUrl?.call(call.arguments as String);
      } else if (call.method == 'incomingFiles' && call.arguments is List) {
        onIncomingFiles
            ?.call((call.arguments as List).whereType<String>().toList());
      }
      return null;
    });
  }

  Future<T?> _call<T>(String m, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(m, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<String?> supportDir() => _call<String>('supportDir');
  Future<String?> downloadDir() => _call<String>('downloadDir');
  Future<String?> initialUrl() => _call<String>('initialUrl');
  Future<bool> openUrl(String url) async =>
      await _call<bool>('openUrl', {'url': url}) ?? false;
  Future<bool> registerProtocol() async =>
      await _call<bool>('registerProtocol') ?? false;
  Future<bool> updateJumpList(List<String> titles) async =>
      await _call<bool>('updateJumpList', {'titles': titles}) ?? false;
  Future<void> taskbarProgress(double? v) =>
      _call<void>('taskbarProgress', {'value': v});
  Future<void> setTitleBarDark(bool dark) =>
      _call<void>('setTitleBarDark', {'dark': dark});
  Future<bool> showNotification(String title, String body) async =>
      await _call<bool>('showNotification', {'title': title, 'body': body}) ??
      false;

  /// DPAPI 安全存储（原生 CryptProtectData per-user）。
  Future<bool> secureStore(String key, String value) async =>
      await _call<bool>('secureStore', {'key': key, 'value': value}) ?? false;
  Future<String?> secureRead(String key) =>
      _call<String>('secureRead', {'key': key});
  Future<bool> secureDelete(String key) async =>
      await _call<bool>('secureDelete', {'key': key}) ?? false;

  /// WebView2 运行时版本；空=未知/缺失，调用方走降级。
  Future<String> webViewVersion() async {
    final r = await _call<Map<dynamic, dynamic>>('webViewVersion');
    return (r?['versionName'] as String?) ?? '';
  }

  /// 应用库：注册表三处+开始菜单/桌面快捷方式（原生枚举）。
  Future<List<InstalledApp>> installedApps() async {
    final raw = await _call<List<dynamic>>('installedApps');
    if (raw == null) return const [];
    return [
      for (final e in raw.whereType<Map>())
        InstalledApp(
          label: '${e['label'] ?? ''}',
          packageName: '${e['packageName'] ?? ''}',
          versionName: '${e['versionName'] ?? ''}',
          installerKind: '${e['installerKind'] ?? 'windows-registry'}',
          manifestHint: '${e['manifestHint'] ?? ''}',
        ),
    ]..removeWhere((a) => a.label.isEmpty);
  }

  Future<bool> uninstallWindowsApp(String packageName) async =>
      await _call<bool>('uninstallWindowsApp', {'packageName': packageName}) ??
      false;
  Future<bool> installWindowsPackage(String path) async =>
      await _call<bool>('installWindowsPackage',
              {'path': path, 'action': 'runInstallerElevated'}) ??
          false;
}
