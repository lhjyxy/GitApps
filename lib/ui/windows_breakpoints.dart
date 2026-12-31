/// Windows 统一断点：侧栏折叠、双栏、内容上限全软件共用。
abstract final class WindowsBreakpoints {
  static const compact = 720.0;
  static const twoPane = 900.0;
  static const expanded = 1100.0;
  static bool sidebarExpanded(double width) => width >= compact;
  static bool twoPaneFor(double width, double height) =>
      width >= twoPane && width > height;
}
