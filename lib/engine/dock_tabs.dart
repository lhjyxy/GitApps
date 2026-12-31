// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 标签栏（Dock）项数上限与溢出收纳规则。
///
/// 定版默认：发现 / 应用库 / 收藏 / 设置开，搜索 / 关于关，
/// 共 4 项。登录后不新增项：收藏位（3 号位）同一位置替换
/// 为「我的」，登录前后项数不变；收藏页本身保留，登录后
/// 仍可从设置主页快捷入口打开（见 ui/settings_about.dart），
/// 设置里的收藏/我的开关控制的也是这同一个位置。
/// 旧「星标」标签页已报废：登录后不再有独立的星标页入口，
/// 星标列表在「我的」页内，账号星标同步逻辑不受影响。
///
/// 标签栏超过 5 项时每格过窄、标签省略到不可用，应用层
/// 必须锁死不超过 5 项（beta29 起prism NavigationDock）。老用户已存设置不强制
/// 改，溢出时按以下顺序收纳，不丢入口：
/// 1. 「关于」先收起（仍可从设置主页进入）；
/// 2. 仍超限时「搜索」移出 Dock，改用旁边的独立圆形按钮
///    （强制独立样式，不改用户已存设置）；
/// 3. 窄屏（<400dp）且独立搜索按钮占宽时再收起「关于」，
///    避免 5 项 Dock + 独立按钮在约 360dp 宽下每项只剩
///    约 47dp；收藏/我的位是定版核心项，窄屏也不收起。
/// 发现、应用库、收藏/我的、设置始终优先保留。
library;

/// Dock 最多显示的项数。
const maxDockTabs = 5;

/// 上滑隐藏标签栏的方向滞回判定（纯逻辑可单测）。
///
/// 旧判定看单次滚动通知的 delta>8：慢滑时每帧 delta 只有
/// 几像素永远触发不了，快滑又在阈值附近反复横跳、动画被
/// 频繁打断，看起来就是「没有动画/动画不好」。改为累计
/// 同向位移：累计上滑满 [hideAfter] 才隐藏、累计下滑满
/// [showAfter] 才展开，换向清零重计；回到顶部附近恒展开。
class DockHideTracker {
  DockHideTracker({this.hideAfter = 56, this.showAfter = 36});

  final double hideAfter;
  final double showAfter;

  bool hidden = false;
  double _accumulated = 0;
  double? _lastPixels;

  /// 喂一次滚动位置，返回当前应否隐藏。
  bool update(double pixels) {
    final last = _lastPixels;
    _lastPixels = pixels;
    if (pixels <= 24) {
      hidden = false;
      _accumulated = 0;
      return hidden;
    }
    if (last == null) return hidden;
    final delta = pixels - last;
    if (delta == 0) return hidden;
    // 换向清零：只累计当前方向的连续位移。
    if ((_accumulated > 0) != (delta > 0)) _accumulated = 0;
    _accumulated += delta;
    if (!hidden && pixels > 120 && _accumulated >= hideAfter) {
      hidden = true;
      _accumulated = 0;
    } else if (hidden && _accumulated <= -showAfter) {
      hidden = false;
      _accumulated = 0;
    }
    return hidden;
  }

  void reset() {
    hidden = false;
    _accumulated = 0;
    _lastPixels = null;
  }
}

/// 按设置解析 Dock 实际显示的标签与搜索样式。
///
/// 标签编号：0 发现、1 搜索、2 应用库、3 收藏/我的（同一
/// 位置，登录后由外壳换成「我的」页与文案，项数不变，故
/// 本函数不看登录态）、4 设置、5 关于。已无 6 号「我的」
/// 独立标签，也无登录态「星标」标签。
/// 返回的 tabs 顺序即 Dock 显示顺序，长度恒不超过
/// [maxDockTabs]；separateSearchButton 为真时搜索不占 Dock
/// 项，改走独立圆形按钮（含溢出强制独立，此时用户已存
/// 设置不变）。
({List<int> tabs, bool separateSearchButton}) resolveDockTabs({
  required bool showSearchTab,
  required bool separateSearchButton,
  required bool showLibraryTab,
  required bool showFavoritesTab,
  required bool showAboutTab,
  bool showSwipeTab = false,
  bool narrow = false,
}) {
  var separate = showSearchTab && separateSearchButton;
  final tabs = <int>[
    0,
    if (showSwipeTab) 6,
    if (showSearchTab && !separate) 1,
    if (showLibraryTab) 2,
    // 收藏/我的同一位置：开关开才占位，登录只换身份不增项。
    if (showFavoritesTab) 3,
    4,
    if (showAboutTab) 5,
  ];
  if (tabs.length > maxDockTabs) {
    // 关于可从设置主页进入，优先收起。
    tabs.remove(5);
  }
  if (tabs.length > maxDockTabs && tabs.remove(1)) {
    // 搜索改走独立圆形按钮，入口不丢，Dock 回到 5 项。
    separate = true;
  }
  if (narrow && separate && tabs.length >= maxDockTabs) {
    // 窄屏独立按钮再吃掉约 83dp：收起关于回到 4 项 + 按钮，
    // 收藏/我的位保留（入口与定版位置都不丢）。
    tabs.remove(5);
  }
  return (tabs: tabs, separateSearchButton: separate);
}
