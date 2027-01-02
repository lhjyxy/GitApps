// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 刷项目/相关推荐卡高度分档（排版调研 A+B 安全区）：
/// 按卡可用高度分矮/中/高，介绍行数、间距、曲线高度、
/// 板块显隐随档缩放，矮屏关键数据不截断。宽度始终
/// 铺满可用宽，只按高度压缩板块（禁止等比缩小留白）。
library;

enum SwipeHeightTier { compact, medium, tall }

class SwipeLayoutSpec {
  const SwipeLayoutSpec({
    required this.tier,
    required this.introLines,
    required this.spacing,
    required this.chartHeight,
    required this.sideActionHeight,
    required this.showDownloadBars,
    required this.showContributors,
  });
  final SwipeHeightTier tier;
  final int introLines;
  final double spacing;
  final double chartHeight;
  final double sideActionHeight;
  final bool showDownloadBars;
  final bool showContributors;
}

/// H 为卡可用高度（扣顶栏/标签栏后）：矮 <560、
/// 中 560–760、高 >760（dp）。
SwipeLayoutSpec swipeLayoutForHeight(double height) {
  if (height < 560) {
    return const SwipeLayoutSpec(
      tier: SwipeHeightTier.compact,
      introLines: 3,
      spacing: 8,
      chartHeight: 72,
      sideActionHeight: 64,
      showDownloadBars: false,
      showContributors: false,
    );
  }
  if (height <= 760) {
    return const SwipeLayoutSpec(
      tier: SwipeHeightTier.medium,
      introLines: 4,
      spacing: 12,
      chartHeight: 96,
      sideActionHeight: 72,
      showDownloadBars: false,
      showContributors: false,
    );
  }
  return const SwipeLayoutSpec(
    tier: SwipeHeightTier.tall,
    introLines: 6,
    spacing: 16,
    chartHeight: 120,
    sideActionHeight: 80,
    showDownloadBars: true,
    showContributors: true,
  );
}

/// 宽度分档（Material 窗口尺寸类思路）：手机 <600、
/// 平板竖屏 600–839、平板横屏 ≥840。按卡可用宽分，
/// 不按机型；平板限宽多列、横屏双 pane。
enum SwipeWidthTier { compact, medium, expanded }

SwipeWidthTier swipeWidthTierFor(double width) {
  if (width < 600) return SwipeWidthTier.compact;
  if (width < 840) return SwipeWidthTier.medium;
  return SwipeWidthTier.expanded;
}

/// Hero 指标列数：窄屏 2×2 不截断，平板一行 4 格。
int heroStatColumns(double width) =>
    swipeWidthTierFor(width) == SwipeWidthTier.compact ? 2 : 4;

/// 明细格列数：手机 2 列、平板竖屏 3 列、横屏双
/// pane 内 2 列（pane 本身约半宽）。
int detailStatColumns(double width) =>
    swipeWidthTierFor(width) == SwipeWidthTier.medium ? 3 : 2;

/// 横屏两页板块占宽比：左页选择 4、右页内容 6
/// （与设置双栏 flex 4/6、半屏整块另一板块 0.6 一致）。
const landscapeLeftPaneFactor = 0.4;
const landscapeRightPaneFactor = 0.6;

/// 横屏底部标签栏外框宽：整个标签栏只在左边板块或
/// 右边板块内显示、尽量贴边，另一边完整显示不被跨界
/// 压住（用户定版）。外框宽不超过所在板块宽（左 0.4 /
/// 右 0.6），同时不超过组件库栏体上限外框 440
/// （栏体 398+两侧边距 21×2）；独立搜索圆钮并排时
/// 上限 530，同样不出所在板块。
/// 横屏顶栏按键所在页占宽比：个性化/翻译等顶栏按键
/// 在第 1 页上面、紧贴两页分界（用户定版：本来就是
/// 两块这么搞，按键贴分界）。分界位置须计入侧边栏
/// 64 槽位：栏在左时分界 = 槽位 + 左页宽，栏在右时
/// 分界 = 左页宽（内容区扣槽位后分 4/6）。顶栏右缘
/// 正好落在分界上，按键随之贴分界。窄横屏/竖屏不分
/// 两页，顶栏全宽。
double landscapeTopBarWidthFactor(
  double width,
  double height, {
  double sideSlot = 0,
  bool dockOnLeft = true,
}) {
  if (!(width > height && width >= 700)) return 1;
  final divider =
      (dockOnLeft ? sideSlot : 0) +
      landscapeLeftPaneFactor * (width - sideSlot);
  return divider / width;
}

double landscapeDockWidth(
  double screenWidth, {
  required bool separate,
  bool onLeft = false,
  int tabCount = 5,
}) {
  // 栏宽随项数：开启全部标签时不把 5 项挤进 4 项宽。
  final cap = tabCount * 88.0 + (separate ? 90.0 : 0.0);
  final pane =
      screenWidth *
          (onLeft ? landscapeLeftPaneFactor : landscapeRightPaneFactor) -
      4;
  return pane < cap ? pane : cap;
}

/// 平板内容限宽：不把单列拉满宽。
double swipeCardMaxWidth(double width) =>
    swipeWidthTierFor(width) == SwipeWidthTier.compact ? width : 1100;

/// 按中间板块实际可用高度选规格：高度不足时减介绍
/// 行数、压曲线、藏柱状/贡献者，宽度不参与缩放，
/// 内容始终铺满可用宽（旧 FittedBox 等比缩小会把
/// 宽度一起缩掉，右侧留大片空白）。
SwipeLayoutSpec swipeLayoutForAvailable(double height, {double textScale = 1}) {
  // Issue #11: 大字号文字实际高随 scaler 涨，分档须按等效高降级，
  // 否则固定板块溢出叠印到下方详细格（努比亚大字号截图根因）。
  final scale = textScale.isFinite && textScale > 1 ? textScale : 1.0;
  height = height / scale;
  if (height >= 620) {
    return const SwipeLayoutSpec(
      tier: SwipeHeightTier.tall,
      introLines: 4,
      spacing: 12,
      chartHeight: 110,
      sideActionHeight: 80,
      showDownloadBars: true,
      showContributors: true,
    );
  }
  if (height >= 520) {
    return const SwipeLayoutSpec(
      tier: SwipeHeightTier.medium,
      introLines: 3,
      spacing: 10,
      chartHeight: 84,
      sideActionHeight: 72,
      showDownloadBars: true,
      showContributors: true,
    );
  }
  if (height >= 430) {
    return const SwipeLayoutSpec(
      tier: SwipeHeightTier.compact,
      introLines: 2,
      spacing: 8,
      chartHeight: 64,
      sideActionHeight: 64,
      showDownloadBars: false,
      showContributors: false,
    );
  }
  return const SwipeLayoutSpec(
    tier: SwipeHeightTier.compact,
    introLines: 2,
    spacing: 6,
    chartHeight: 48,
    sideActionHeight: 64,
    showDownloadBars: false,
    showContributors: false,
  );
}

/// 板块高度预算（1.8.0.21 多板块）：估高（dp，字号 1.0）
/// 与保留优先级（数字越小越优先保留）。弹性块唯一：
/// activity/notes/downloads 中排在最前的一个撑满剩余高，
/// 其余自然高；总估高超可用高时从低优先开始折叠
/// （health/watchers/author/reason 先折，极端矮档大
/// 字号再折 topics/detail），stats 与弹性块永不折叠，
/// 弹性块在 Expanded 内裁剪兜底，一屏完整不卡内滚。
const swipeBlockEstHeight = <String, double>{
  'topics': 34,
  'stats': 78,
  'activity': 140,
  'downloads': 76,
  'languages': 42,
  'contributors': 38,
  'health': 26,
  'detail': 78,
  'notes': 160,
  'reason': 52,
  'author': 64,
  'assets': 88,
  'watchers': 42,
  'webstats': 52,
  'community': 72,
};
const swipeBlockKeepRank = <String, int>{
  'stats': 0,
  'activity': 1,
  'notes': 1,
  'detail': 2,
  'topics': 3,
  'downloads': 4,
  'languages': 5,
  'contributors': 6,
  'assets': 7,
  'author': 8,
  'reason': 9,
  'watchers': 10,
  'health': 11,
  'webstats': 12,
  'community': 13,
};
const swipeElasticBlocks = ['activity', 'notes', 'downloads'];

/// 按可用高规划实际渲染的板块（保持用户顺序）与弹性块。
/// 1.8.0.33 板块编辑真生效：用户启用的板块一个都不
/// 折叠丢弃——旧逻辑按高度预算静默折低优先块，用户
/// 在编辑页加了 webstats/community/watchers 等块，
/// 回刷项目根本看不到，编辑等于假的。现改为全保留，
/// 超预算时给出整体缩放比 [scale]（渲染层 FittedBox
/// 等比压缩一屏完整），弹性块仍取用户序最前者撑满。
({List<String> visible, String? elastic, double scale}) planSwipeBlocks(
  List<String> orderedShown, {
  required double availableHeight,
  double textScale = 1,
}) {
  final scale0 = textScale.isFinite && textScale > 1 ? textScale : 1.0;
  final budget = availableHeight / scale0;
  final visible = [...orderedShown];
  final elastic = visible.where(swipeElasticBlocks.contains).firstOrNull;
  var total = visible.fold(
    0.0,
    (a, id) => a + (swipeBlockEstHeight[id] ?? 48) + 14,
  );
  if (elastic != null) {
    // 弹性块可收缩，估高只按最低保障计。
    total -= (swipeBlockEstHeight[elastic] ?? 48) - 96;
  }
  // 估高留 20% 余量（占位行/间距实测高于估值），
  // 缩放下限 0.30（板块上限调高）：全 15 块矮屏大字号也一屏完整。
  total *= 1.2;
  final scale = (budget <= 0 || total <= budget)
      ? 1.0
      : (budget / total).clamp(0.30, 1.0);
  return (visible: visible, elastic: elastic, scale: scale);
}
