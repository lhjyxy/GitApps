// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 桌面操作逻辑纯函数：导航历史、多选、应用库
/// Windows 身份归一与便携记录合并。UI 只填数据不自绘逻辑。
library;

import 'installed_app.dart';

/// 桌面导航历史（Alt+←/→、鼠标侧键同口径）：新导航截断
/// 前进栈，同页重复导航不入栈。
class DesktopNavHistory {
  DesktopNavHistory(int initial) : _stack = [initial];

  final List<int> _stack;
  int _index = 0;

  int get current => _stack[_index];
  bool get canBack => _index > 0;
  bool get canForward => _index < _stack.length - 1;

  void visit(int tab) {
    if (tab == current) return;
    _stack.removeRange(_index + 1, _stack.length);
    _stack.add(tab);
    _index++;
  }

  int? back() => canBack ? _stack[--_index] : null;
  int? forward() => canForward ? _stack[++_index] : null;
}

/// 桌面多选（Ctrl 点选切换、Shift 连选、Ctrl+A 全选）纯逻辑。
class DesktopSelection {
  final Set<String> _selected = {};
  String? _anchor;

  Set<String> get selected => Set.unmodifiable(_selected);
  bool get isEmpty => _selected.isEmpty;

  void click(String id, {bool ctrl = false, bool shift = false, List<String> ordered = const []}) {
    if (shift && _anchor != null && ordered.contains(_anchor) && ordered.contains(id)) {
      final a = ordered.indexOf(_anchor!), b = ordered.indexOf(id);
      final range = ordered.sublist(a < b ? a : b, (a < b ? b : a) + 1);
      if (!ctrl) _selected.clear();
      _selected.addAll(range);
      return;
    }
    if (ctrl) {
      _selected.contains(id) ? _selected.remove(id) : _selected.add(id);
    } else {
      _selected
        ..clear()
        ..add(id);
    }
    _anchor = id;
  }

  void selectAll(List<String> ordered) => _selected.addAll(ordered);
  void clear() {
    _selected.clear();
    _anchor = null;
  }
}

/// Windows 已装身份归一键：注册表/快捷方式/便携记录同一
/// 软件去重（名称去版本/架构/位数尾巴，小写去符号）。
String windowsAppIdentityKey(String label) {
  var s = label.toLowerCase();
  s = s.replaceAll(
    RegExp(r'\b(x64|x86|64-bit|32-bit|64 bit|32 bit|amd64|arm64|setup|installer)\b'),
    ' ',
  );
  s = s.replaceAll(RegExp(r'v?\d+(\.\d+){1,3}'), ' ');
  return s.replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');
}

/// 是否 Windows 本机已装来源（注册表/快捷方式/便携记录/
/// MSIX）。安卓包名识别库命中不算 Windows 已装证据。
bool isWindowsInstalledSource(InstalledApp app) =>
    app.installerKind.startsWith('windows-') ||
    app.packageName.startsWith('hklm') ||
    app.packageName.startsWith('hkcu|') ||
    app.packageName.startsWith('shortcut|') ||
    app.packageName.startsWith('portable|');

/// 合并原生已装 + GitApps 便携/已装记录（zip 便携、exe/msi/
/// msix 下载安装记录）：同身份键原生优先，记录只补漏，
/// 绝不把安卓包名记录冒充 Windows 已装（packageName 含
/// 点分包名且无 windows 来源标记的记录跳过）。
List<InstalledApp> mergeWindowsInstalled(
  List<InstalledApp> native,
  List<InstalledApp> portableRecords,
) {
  final seen = <String>{};
  final out = <InstalledApp>[];
  for (final app in native) {
    final key = windowsAppIdentityKey(app.label);
    if (key.isNotEmpty && !seen.add(key)) continue;
    out.add(app);
  }
  for (final app in portableRecords) {
    if (!isWindowsInstalledSource(app)) continue;
    final key = windowsAppIdentityKey(app.label);
    if (key.isEmpty || seen.contains(key)) continue;
    seen.add(key);
    out.add(app);
  }
  return out;
}
