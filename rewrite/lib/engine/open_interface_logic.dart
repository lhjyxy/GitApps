// 打开新界面逻辑（douyin-windows-open-interface-2027-01-02.md）
// 底层共用、上层 Windows 重做：本文件为上层纯逻辑。
library;

enum RouteKind { section, detail, settingsSub, browser, downloads }

class DesktopRoute {
  const DesktopRoute(this.kind, this.title, {this.id = ''});
  final RouteKind kind;
  final String title;
  final String id;
  @override
  bool operator ==(Object other) =>
      other is DesktopRoute && kind == other.kind && id == other.id && title == other.title;
  @override
  int get hashCode => Object.hash(kind, id, title);
}

/// 每标签独立历史栈：新导航截断前进，面包屑点任意层截断到该层。
class TabHistory {
  TabHistory(DesktopRoute initial) : _stack = [initial];
  final List<DesktopRoute> _stack;
  int _index = 0;
  DesktopRoute get current => _stack[_index];
  List<DesktopRoute> get breadcrumb => List.unmodifiable(_stack.sublist(0, _index + 1));
  bool get canBack => _index > 0;
  bool get canForward => _index < _stack.length - 1;
  void visit(DesktopRoute r) {
    if (r == current) return;
    _stack.removeRange(_index + 1, _stack.length);
    _stack.add(r);
    _index++;
  }
  bool back() => canBack ? (_index--, true).$2 : false;
  bool forward() => canForward ? (_index++, true).$2 : false;
  void jumpToBreadcrumb(int i) {
    if (i < 0 || i > _index) return;
    _index = i;
  }
  /// 一次性页（登录）完成后清栈，返回不回登录页。
  void clearTo(DesktopRoute r) {
    _stack
      ..clear()
      ..add(r);
    _index = 0;
  }
}

class DesktopTab {
  DesktopTab(this.id, DesktopRoute initial) : history = TabHistory(initial);
  final int id;
  final TabHistory history;
  String get title => history.current.title;
}

/// 标签管理：中键/Ctrl+单击新开不切走，Ctrl+T/W/Tab。
class DesktopTabs {
  DesktopTabs(DesktopRoute initial) : tabs = [DesktopTab(0, initial)];
  final List<DesktopTab> tabs;
  int active = 0;
  int _nextId = 1;
  DesktopTab get current => tabs[active];
  DesktopTab open(DesktopRoute r, {bool background = false}) {
    final t = DesktopTab(_nextId++, r);
    tabs.add(t);
    if (!background) active = tabs.length - 1;
    return t;
  }
  bool close([int? index]) {
    if (tabs.length <= 1) return false;
    final i = index ?? active;
    tabs.removeAt(i);
    if (active >= tabs.length) active = tabs.length - 1;
    return true;
  }
  void cycle(int dir) => active = (active + dir) % tabs.length;
}

/// Esc 逐层退：Flyout > ContentDialog > 详情回退 > 不退应用。
enum EscLayer { flyout, dialog, navigateBack, none }

EscLayer escAction({required bool flyoutOpen, required bool dialogOpen, required bool canBack}) {
  if (flyoutOpen) return EscLayer.flyout;
  if (dialogOpen) return EscLayer.dialog;
  if (canBack) return EscLayer.navigateBack;
  return EscLayer.none;
}

/// 断点：宽>=1008 分栏主从，640-1007 同窗导航，<640 侧栏折叠。
enum WindowTier { wideSplit, mediumNav, narrowRail }

WindowTier windowTier(double width) =>
    width >= 1008 ? WindowTier.wideSplit : width >= 640 ? WindowTier.mediumNav : WindowTier.narrowRail;
