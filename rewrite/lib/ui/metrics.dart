/// 应用层秩序档表（高级感 4 调整校准，2026-12-26）：
/// 尺寸/间距只准从档表取数，不随手写数值；圆角只准
/// prism AppCorner/AppShape（superellipse），嵌套内圆角
/// = max(0, 外圆角 − 内边距) 后落回最近档位。
/// prism iOS 实测例外值（35/21/15.5/26/34）与玻璃不动。
library;

/// 间距：4/8 倍数档，同级等距。
abstract final class AppSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
}

/// 图标尺寸少数档位。无 size 的 GlyphIcon 跟随宿主
/// IconTheme（prism 默认档），不逐处写死。
abstract final class AppIconSize {
  static const double sm = 18;
  static const double md = 22;
  static const double lg = 28;

  /// 空态/页眉 hero 图标例外档（76 圆底内），不作常规行内图标。
  static const double hero = 36;
}

/// 头像两档：列表 44、详情头 64，圆角统一 AppCorner.md。
abstract final class AppAvatarSize {
  static const double list = 48;
  static const double detail = 72;
}

/// 列表行 leading 槽宽与 gap：全页标题共用一条左线，
/// 图标对齐首行文字中心（start + 首行行高居中）。
abstract final class AppListMetrics {
  static const double leadingSlot = 48;
  static const double leadingGap = 12;
}

/// 页面左右边距：与 prism ListInsets.margin 同值同线，
/// 卡片/列表/标题/按钮组共用，禁止左12右16漂移。
abstract final class AppPageMetrics {
  static const double horizontal = 12;
}

/// 图标光学重心微调（24网格单位，随尺寸等比缩放）：
/// 播放三角左胖右尖右移；星标/下载底部重上移；
/// 爱心上部重下移与星标下载同列对齐。
abstract final class AppOpticalOffset {
  static const double playDx = 0.7;
  static const double starDy = -0.5;
  static const double downloadDy = -0.35;
  static const double heartDy = 0.35;
}
