// Windows 动效常量单一来源（动画 UI 报告 §1/§12-1）
// 时长四档 83/167/250/333 + 三曲线，全仓禁止散落魔法数。
import 'package:flutter/animation.dart';

abstract final class WinMotion {
  static const fast = Duration(milliseconds: 83); // 悬停/按压/淡入
  static const normal = Duration(milliseconds: 167); // 展开/退出
  static const page = Duration(milliseconds: 250); // 切页/弹窗
  static const connected = Duration(milliseconds: 333); // 指示器远跳/Connected
  static const entrance = Cubic(0, 0, 0, 1); // Direct Entrance
  static const move = Cubic(0.55, 0.55, 0, 1); // Point-to-Point 指示器/重排
  static const exit = Cubic(1, 0, 1, 1); // Gentle Exit
  static const railOpen = Duration(milliseconds: 200);
  static const railClose = Duration(milliseconds: 100);

  /// 减动效双路：系统动画关或应用内开关开 → 转场 83ms 淡入/直接落位。
  static Duration resolve(Duration d, {required bool reduceMotion}) =>
      reduceMotion ? fast : d;
  static Curve resolveCurve(Curve c, {required bool reduceMotion}) =>
      reduceMotion ? Curves.linear : c;
}
