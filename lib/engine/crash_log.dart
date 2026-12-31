// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 崩溃落盘与异常退出检测（一加 Ace2 运行几分钟自动退出反馈）：
/// Dart 异常写 supportDir/crash.log（封顶轮转），会话标记
/// 文件在前台存在、正常退后台删除；启动时标记还在 =
/// 上次异常退出（崩溃/被杀），只落盘记录不自动降玻璃
/// （用户定版：不用自动降玻璃）。
library;

import 'dart:io';

class CrashLog {
  CrashLog._();
  static final CrashLog instance = CrashLog._();
  String? _dir;
  bool abnormalExit = false;

  void configure(String supportDir) => _dir = supportDir;

  File? get _logFile => _dir == null ? null : File('$_dir/crash.log');
  File? get _marker => _dir == null ? null : File('$_dir/session_running');

  /// 启动调用：返回上次是否异常退出，并写本次会话标记。
  bool beginSession() {
    try {
      final m = _marker;
      if (m == null) return false;
      abnormalExit = m.existsSync();
      m.writeAsStringSync(DateTime.now().toIso8601String());
      if (abnormalExit) log('abnormal-exit', 'previous session did not exit cleanly', null);
      return abnormalExit;
    } catch (_) {
      return false;
    }
  }

  /// 正常退后台/隐藏时删标记；回前台再写（不判异常）。
  void endSession() {
    try {
      _marker?.deleteSync();
    } catch (_) {}
  }

  void resumeSession() {
    try {
      _marker?.writeAsStringSync(DateTime.now().toIso8601String());
    } catch (_) {}
  }

  void log(String kind, Object error, StackTrace? stack) {
    try {
      final f = _logFile;
      if (f == null) return;
      if (f.existsSync() && f.lengthSync() > 256 * 1024) {
        final old = File('${f.path}.old');
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      f.writeAsStringSync(
        '${DateTime.now().toIso8601String()} [$kind] $error\n${stack ?? ''}\n',
        mode: FileMode.append,
      );
    } catch (_) {}
  }
}
