// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps 自绘 Glyph 图标（prism_ui 只带组件内部图标，应用图标按
/// Glyph 形状 API 在 24 网格上自绘，线性风格与 UI2 一致）。
library;

import 'package:prism_ui/icons/icons.dart';

import 'metrics.dart';

abstract final class AppGlyphs {
  /// 下载：下箭头 + 托盘。
  static const download = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 4 + AppOpticalOffset.downloadDy),
      GlyphVertex(12, 15 + AppOpticalOffset.downloadDy),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(6.5, 10 + AppOpticalOffset.downloadDy),
      GlyphVertex(12, 15.5 + AppOpticalOffset.downloadDy, 0.4),
      GlyphVertex(17.5, 10 + AppOpticalOffset.downloadDy),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(4, 17 + AppOpticalOffset.downloadDy),
      GlyphVertex(4, 19.5 + AppOpticalOffset.downloadDy, 1.5),
      GlyphVertex(20, 19.5 + AppOpticalOffset.downloadDy, 1.5),
      GlyphVertex(20, 17 + AppOpticalOffset.downloadDy),
    ], role: GlyphRole.line),
  ]);

  /// 导入：下箭头进入托盘（方向向下入内）。
  static const importIcon = download;

  /// 导出：上箭头离开托盘（方向向上向外）。
  static const exportIcon = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 15),
      GlyphVertex(12, 4),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(6.5, 9),
      GlyphVertex(12, 3.5, 0.4),
      GlyphVertex(17.5, 9),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(4, 17),
      GlyphVertex(4, 19.5, 1.5),
      GlyphVertex(20, 19.5, 1.5),
      GlyphVertex(20, 17),
    ], role: GlyphRole.line),
  ]);

  /// 设置：多边形齿轮（8 齿轮廓 + 中心圆，简洁线条）。
  static const settings = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(18.88, 9.87),
        GlyphVertex(21.38, 10.49),
        GlyphVertex(21.38, 13.51),
        GlyphVertex(18.88, 14.13),
        GlyphVertex(18.37, 15.36),
        GlyphVertex(19.70, 17.56),
        GlyphVertex(17.56, 19.70),
        GlyphVertex(15.36, 18.37),
        GlyphVertex(14.13, 18.88),
        GlyphVertex(13.51, 21.38),
        GlyphVertex(10.49, 21.38),
        GlyphVertex(9.87, 18.88),
        GlyphVertex(8.64, 18.37),
        GlyphVertex(6.44, 19.70),
        GlyphVertex(4.30, 17.56),
        GlyphVertex(5.63, 15.36),
        GlyphVertex(5.12, 14.13),
        GlyphVertex(2.62, 13.51),
        GlyphVertex(2.62, 10.49),
        GlyphVertex(5.12, 9.87),
        GlyphVertex(5.63, 8.64),
        GlyphVertex(4.30, 6.44),
        GlyphVertex(6.44, 4.30),
        GlyphVertex(8.64, 5.63),
        GlyphVertex(9.87, 5.12),
        GlyphVertex(10.49, 2.62),
        GlyphVertex(13.51, 2.62),
        GlyphVertex(14.13, 5.12),
        GlyphVertex(15.36, 5.63),
        GlyphVertex(17.56, 4.30),
        GlyphVertex(19.70, 6.44),
        GlyphVertex(18.37, 8.64),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
    GlyphCircle(12, 12, 3.0, role: GlyphRole.line),
  ]);

  /// 关于：圆 + i。
  static const info = Glyph([
    GlyphCircle(12, 12, 8.5, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 11),
      GlyphVertex(12, 16.5),
    ], role: GlyphRole.line),
    GlyphCircle(12, 7.8, 0.4, solid: true),
  ]);

  /// 翻译：地球经纬线（顶栏/浏览器工具栏翻译按钮）。
  static const translate = Glyph([
    GlyphCircle(12, 12, 8.5, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(3.5, 12),
      GlyphVertex(20.5, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 3.5),
      GlyphVertex(9, 8),
      GlyphVertex(9, 16),
      GlyphVertex(12, 20.5),
      GlyphVertex(15, 16),
      GlyphVertex(15, 8),
      GlyphVertex(12, 3.5),
    ], role: GlyphRole.line),
  ]);

  static const plus = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 5),
      GlyphVertex(12, 19),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5, 12),
      GlyphVertex(19, 12),
    ], role: GlyphRole.line),
  ]);

  static const minus = Glyph([
    GlyphPolyline([
      GlyphVertex(5, 12),
      GlyphVertex(19, 12),
    ], role: GlyphRole.line),
  ]);

  static const pause = Glyph([
    GlyphPolyline([
      GlyphVertex(9, 5.5),
      GlyphVertex(9, 18.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(15, 5.5),
      GlyphVertex(15, 18.5),
    ], role: GlyphRole.line),
  ]);

  static const play = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(8 + AppOpticalOffset.playDx, 5.5, 1),
        GlyphVertex(18 + AppOpticalOffset.playDx, 12, 1),
        GlyphVertex(8 + AppOpticalOffset.playDx, 18.5, 1),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
  ]);

  static const trash = Glyph([
    GlyphPolyline([
      GlyphVertex(4.5, 6.5),
      GlyphVertex(19.5, 6.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(9.5, 6.5),
      GlyphVertex(9.5, 4.5, 1),
      GlyphVertex(14.5, 4.5, 1),
      GlyphVertex(14.5, 6.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(6.5, 6.5),
      GlyphVertex(7.3, 19, 1.5),
      GlyphVertex(16.7, 19, 1.5),
      GlyphVertex(17.5, 6.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(10, 10.5),
      GlyphVertex(10.4, 15.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(14, 10.5),
      GlyphVertex(13.6, 15.5),
    ], role: GlyphRole.line),
  ]);

  static const share = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 15),
      GlyphVertex(12, 4),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(7, 8),
      GlyphVertex(12, 3.5, 0.4),
      GlyphVertex(17, 8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(6, 11),
      GlyphVertex(5, 11, 1.5),
      GlyphVertex(5, 19.5, 1.5),
      GlyphVertex(19, 19.5, 1.5),
      GlyphVertex(19, 11, 1.5),
      GlyphVertex(18, 11),
    ], role: GlyphRole.line),
  ]);

  static const folder = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(3.5, 7, 1.5),
        GlyphVertex(3.5, 18, 1.5),
        GlyphVertex(20.5, 18, 1.5),
        GlyphVertex(20.5, 9, 1.5),
        GlyphVertex(11, 9, 1),
        GlyphVertex(9, 6.5, 1),
        GlyphVertex(5, 6.5, 1.5),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
  ]);

  static const refresh = Glyph([
    GlyphArc(12, 12, 7.5, -1.2, 4.6, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(19.8, 4.8),
      GlyphVertex(19.6, 9.2, 0.4),
      GlyphVertex(15.4, 8.2),
    ], role: GlyphRole.line),
  ]);

  static const file = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(6, 3.5, 1.5),
        GlyphVertex(6, 20.5, 1.5),
        GlyphVertex(18, 20.5, 1.5),
        GlyphVertex(18, 8.5, 1),
        GlyphVertex(13.5, 3.5, 1),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
    GlyphPolyline([
      GlyphVertex(13.5, 3.5),
      GlyphVertex(13.5, 8.5, 0.5),
      GlyphVertex(18, 8.5),
    ], role: GlyphRole.line),
  ]);

  static const link = Glyph([
    GlyphPath(
      'M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 1 0-6.4-6.4l-1.5 1.5',
      role: GlyphRole.line,
    ),
    GlyphPath(
      'M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 1 0 6.4 6.4l1.5-1.5',
      role: GlyphRole.line,
    ),
  ]);

  static const log = Glyph([
    GlyphPolyline([
      GlyphVertex(8, 6.5),
      GlyphVertex(20, 6.5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 12),
      GlyphVertex(20, 12),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8, 17.5),
      GlyphVertex(15, 17.5),
    ], role: GlyphRole.line),
    GlyphCircle(4.5, 6.5, 0.4, solid: true),
    GlyphCircle(4.5, 12, 0.4, solid: true),
    GlyphCircle(4.5, 17.5, 0.4, solid: true),
  ]);

  static const alert = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(12, 4, 1.5),
        GlyphVertex(21, 19.5, 1.5),
        GlyphVertex(3, 19.5, 1.5),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
    GlyphPolyline([
      GlyphVertex(12, 10),
      GlyphVertex(12, 14.5),
    ], role: GlyphRole.line),
    GlyphCircle(12, 17, 0.4, solid: true),
  ]);

  static const external = Glyph([
    GlyphPolyline([
      GlyphVertex(14, 4.5),
      GlyphVertex(19.5, 4.5, 0.5),
      GlyphVertex(19.5, 10),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(19, 5),
      GlyphVertex(11, 13),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(18, 14),
      GlyphVertex(18, 19, 1.5),
      GlyphVertex(5, 19, 1.5),
      GlyphVertex(5, 6, 1.5),
      GlyphVertex(10, 6),
    ], role: GlyphRole.line),
  ]);

  /// 发现：指南针。
  static const compass = Glyph([
    GlyphCircle(12, 12, 8.5, role: GlyphRole.line),
    GlyphPolyline(
      [
        GlyphVertex(15.5, 8.5, 0.8),
        GlyphVertex(13.2, 13.2, 0.8),
        GlyphVertex(8.5, 15.5, 0.8),
        GlyphVertex(10.8, 10.8, 0.8),
      ],
      closed: true,
      role: GlyphRole.line,
    ),
  ]);

  /// 收藏：星。
  static const star = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(12, 3.8 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(14.4, 9.2 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(20.2, 9.8 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(15.9, 13.7 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(17.3, 19.4 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(12, 16.3 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(6.7, 19.4 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(8.1, 13.7 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(3.8, 9.8 + AppOpticalOffset.starDy, 0.8),
        GlyphVertex(9.6, 9.2 + AppOpticalOffset.starDy, 0.8),
      ],
      closed: true,
      role: GlyphRole.body,
    ),
  ]);

  /// 点赞：爱心（表示不错，弱于星标/下载强信号）。
  static const heart = Glyph([
    GlyphPolyline(
      [
        GlyphVertex(12, 20 + AppOpticalOffset.heartDy, 1.5),
        GlyphVertex(4.5, 13.5 + AppOpticalOffset.heartDy, 2.5),
        GlyphVertex(4, 8.5 + AppOpticalOffset.heartDy, 2.5),
        GlyphVertex(7, 5.5 + AppOpticalOffset.heartDy, 2),
        GlyphVertex(10, 6 + AppOpticalOffset.heartDy, 1.5),
        GlyphVertex(12, 8.5 + AppOpticalOffset.heartDy, 1),
        GlyphVertex(14, 6 + AppOpticalOffset.heartDy, 1.5),
        GlyphVertex(17, 5.5 + AppOpticalOffset.heartDy, 2),
        GlyphVertex(20, 8.5 + AppOpticalOffset.heartDy, 2.5),
        GlyphVertex(19.5, 13.5 + AppOpticalOffset.heartDy, 2.5),
      ],
      closed: true,
      role: GlyphRole.body,
    ),
  ]);

  /// 我的：人物（头圆 + 肩弧，简单线条）。
  static const person = Glyph([
    GlyphCircle(12, 8, 3.6, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5, 20, 3),
      GlyphVertex(6.5, 15.5, 3),
      GlyphVertex(17.5, 15.5, 3),
      GlyphVertex(19, 20, 3),
    ], role: GlyphRole.line),
  ]);

  /// 已装：手机。
  static const phone = Glyph([
    GlyphBox(7, 3, 17, 21, 2.2, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(10.8, 18.2),
      GlyphVertex(13.2, 18.2),
    ], role: GlyphRole.line),
  ]);

  /// 更新：上箭头圆。
  static const update = Glyph([
    GlyphCircle(12, 12, 8.5, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(12, 16.5),
      GlyphVertex(12, 8),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(8.2, 11.2),
      GlyphVertex(12, 7.5, 0.4),
      GlyphVertex(15.8, 11.2),
    ], role: GlyphRole.line),
  ]);

  /// 向上箭头（点按上移语义）。
  static const arrowUp = Glyph([
    GlyphPolyline([
      GlyphVertex(12, 19),
      GlyphVertex(12, 5),
    ], role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(5.5, 11),
      GlyphVertex(12, 4.5, 0.4),
      GlyphVertex(18.5, 11),
    ], role: GlyphRole.line),
  ]);

  /// 分支：左主干 + 右分叉（Git 分支语义）。
  static const branch = Glyph([
    GlyphCircle(6.5, 5.5, 2.4, role: GlyphRole.line),
    GlyphCircle(6.5, 18.5, 2.4, role: GlyphRole.line),
    GlyphCircle(17.5, 7.5, 2.4, role: GlyphRole.line),
    GlyphPolyline([
      GlyphVertex(6.5, 7.9),
      GlyphVertex(6.5, 16.1),
    ], role: GlyphRole.line),
    GlyphPath(
      'M17.5 9.9c0 3.4-3.2 4.1-6.4 4.6-2 .3-3.4 1-4.6 2.2',
      role: GlyphRole.line,
    ),
  ]);

  /// 受保护：锁（锁体 + 锁梁 + 锁孔）。
  static const lock = Glyph([
    GlyphBox(5.5, 10.5, 18.5, 20, 2),
    GlyphPath('M8.5 10.5V8a3.5 3.5 0 0 1 7 0v2.5', role: GlyphRole.line),
    GlyphCircle(12, 15.2, 0.5, solid: true),
  ]);
}
