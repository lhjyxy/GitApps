// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 动效层 Windows 低风险子集（与安卓 motion.dart 同源摘取）：
/// 翻牌计数/果冻颤动/按压回弹/点赞弹跳/骨架淡化/空态入场/
/// 长按确认/叠卡阈值。控件本体 prism 现成件，动效只加状态
/// 过渡层；减动画总开关优先（开启时全部直达终态）。
/// 未搬：液态玻璃波浪边/雷达扫描/墨滴指示器/果冻下拉/
/// 重力/加载样式（自绘 painter 与触摸下拉，Windows 低优先，
/// 设置字段已迁移保留，渲染待单独一批评估）。
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../engine/settings.dart';

class MotionConfig {
  const MotionConfig({
    this.reduceMotion = false,
    this.flipCounter = true,
    this.jellyDone = true,
    this.pressBounce = true,
    this.likeBounce = true,
    this.dockTiming = true,
    this.skeletonFade = true,
    this.swipeThreshold = true,
    this.longPressConfirm = false,
    this.glassWave = false,
    this.radarLoading = false,
    this.inkIndicator = false,
    this.gravityLevel = 0,
    this.jellyRefresh = false,
    this.loadingStyle = 0,
    this.emptyGuide = false,
  });

  final bool reduceMotion;
  final bool flipCounter;
  final bool jellyDone;
  final bool pressBounce;
  final bool likeBounce;
  final bool dockTiming;
  final bool skeletonFade;
  final bool swipeThreshold;
  final bool longPressConfirm;
  final bool glassWave;
  final bool radarLoading;
  final bool inkIndicator;
  final int gravityLevel;
  final bool jellyRefresh;
  final int loadingStyle;
  final bool emptyGuide;

  bool get enabled => !reduceMotion;
}

MotionConfig motionConfig = const MotionConfig();

void syncMotionConfig(AppSettings s) {
  motionConfig = MotionConfig(
    reduceMotion: s.reduceMotion,
    flipCounter: s.motionFlipCounter,
    jellyDone: s.motionJellyDone,
    pressBounce: s.motionPressBounce,
    likeBounce: s.motionLikeBounce,
    dockTiming: s.motionDockTiming,
    skeletonFade: s.motionSkeletonFade,
    swipeThreshold: s.motionSwipeThreshold,
    longPressConfirm: s.motionLongPressConfirm,
    glassWave: s.motionGlassWave,
    radarLoading: s.motionRadarLoading,
    inkIndicator: s.motionInkIndicator,
    gravityLevel: s.motionGravityLevel,
    jellyRefresh: s.motionJellyRefresh,
    loadingStyle: s.motionLoadingStyle,
    emptyGuide: s.motionEmptyGuide,
  );
}

/// 刷项目叠卡阈值（1.8.0.33 灵敏度调高）：开=拖过
/// 10% 页高即换位，关/减动画=18%（旧 18%/25% 太钝）。
double swipeCommitThreshold() =>
    motionConfig.enabled && motionConfig.swipeThreshold ? 0.10 : 0.18;

/// 百分比翻牌计数：数字变化时旧数上翻、新数下翻入位；
/// 减动画/关开关直达。安卓9 由减动画口径覆盖（淡入）。
class FlipCounterText extends StatelessWidget {
  const FlipCounterText(this.text, {super.key, this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    if (!motionConfig.enabled || !motionConfig.flipCounter) {
      return Text(text, style: style);
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      transitionBuilder: (child, animation) {
        final flip = Tween<double>(begin: 0.6, end: 0).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        );
        return AnimatedBuilder(
          animation: flip,
          builder: (_, _) => Transform(
            alignment: Alignment.center,
            transform: Matrix4.identity()
              ..setEntry(3, 2, 0.004)
              ..rotateX(flip.value),
            child: FadeTransition(opacity: animation, child: child),
          ),
        );
      },
      child: Text(text, key: ValueKey(text), style: style),
    );
  }
}

/// 果冻颤动一次：trigger 变 true 时欠阻尼弹性缩放一次即停。
class JellyOnce extends StatefulWidget {
  const JellyOnce({super.key, required this.trigger, required this.child});
  final bool trigger;
  final Widget child;

  @override
  State<JellyOnce> createState() => _JellyOnceState();
}

class _JellyOnceState extends State<JellyOnce>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  @override
  void didUpdateWidget(JellyOnce old) {
    super.didUpdateWidget(old);
    if (widget.trigger &&
        !old.trigger &&
        motionConfig.enabled &&
        motionConfig.jellyDone) {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final t = _c.value;
        final s = t == 0 || t == 1
            ? 1.0
            : 1 + math.sin(t * math.pi * 3) * 0.045 * (1 - t);
        return Transform.scale(scale: s, child: child);
      },
      child: widget.child,
    );
  }
}

/// 按钮按压回弹：按下压平（缩放+下沉），松手弹簧回弹；
/// 重力档位放大回弹幅度。只做视觉层，不拦截点按。
class PressBounce extends StatefulWidget {
  const PressBounce({super.key, required this.child});
  final Widget child;

  @override
  State<PressBounce> createState() => _PressBounceState();
}

class _PressBounceState extends State<PressBounce> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    if (!motionConfig.enabled || !motionConfig.pressBounce) {
      return widget.child;
    }
    final gravity = motionConfig.gravityLevel;
    return Listener(
      onPointerDown: (_) => setState(() => _down = true),
      onPointerUp: (_) => setState(() => _down = false),
      onPointerCancel: (_) => setState(() => _down = false),
      child: AnimatedScale(
        scale: _down ? 0.96 - gravity * 0.01 : 1,
        duration: Duration(milliseconds: _down ? 90 : 260 + gravity * 80),
        curve: _down ? Curves.easeOut : Curves.elasticOut,
        child: widget.child,
      ),
    );
  }
}

/// 点赞/收藏/星标分层弹跳：filled 变 true 时按等级弹一次
/// （点赞轻 1.12、收藏中 1.2、星标重 1.28）。
class BounceOnFilled extends StatefulWidget {
  const BounceOnFilled({
    super.key,
    required this.filled,
    required this.level,
    required this.child,
  });
  final bool filled;
  final int level; // 1点赞 2收藏 3星标
  final Widget child;

  @override
  State<BounceOnFilled> createState() => _BounceOnFilledState();
}

class _BounceOnFilledState extends State<BounceOnFilled>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );

  @override
  void didUpdateWidget(BounceOnFilled old) {
    super.didUpdateWidget(old);
    if (widget.filled &&
        !old.filled &&
        motionConfig.enabled &&
        motionConfig.likeBounce) {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final peak = 1 + widget.level.clamp(1, 3) * 0.08;
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final t = Curves.elasticOut.transform(_c.value);
        final s = _c.value == 0 ? 1.0 : 1 + (peak - 1) * math.sin(t * math.pi);
        return Transform.scale(scale: s, child: child);
      },
      child: widget.child,
    );
  }
}

/// 骨架→内容交叉淡化：key 变化时淡入，减动画/关开关直达。
class SkeletonFade extends StatelessWidget {
  const SkeletonFade({super.key, required this.child, this.switchKey});
  final Widget child;
  final Object? switchKey;

  @override
  Widget build(BuildContext context) {
    if (!motionConfig.enabled || !motionConfig.skeletonFade) return child;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      child: KeyedSubtree(
        key: ValueKey(switchKey ?? child.runtimeType),
        child: child,
      ),
    );
  }
}

/// 空态引导卡入场（默认关）：轻上浮+淡入一次。
class EmptyGuideEntrance extends StatelessWidget {
  const EmptyGuideEntrance({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!motionConfig.enabled || !motionConfig.emptyGuide) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      builder: (_, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 16 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// 长按确认防误触：开启时危险操作须按住 0.7 秒（进度环反馈），
/// 提前松开取消；关/减动画走普通点按（调用方仍有确认弹窗）。
class LongPressConfirm extends StatefulWidget {
  const LongPressConfirm({
    super.key,
    required this.onConfirmed,
    required this.child,
  });
  final VoidCallback onConfirmed;
  final Widget child;

  @override
  State<LongPressConfirm> createState() => _LongPressConfirmState();
}

class _LongPressConfirmState extends State<LongPressConfirm>
    with SingleTickerProviderStateMixin {
  late final _c =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 700),
      )..addStatusListener((s) {
        if (s == AnimationStatus.completed) widget.onConfirmed();
      });

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!motionConfig.enabled || !motionConfig.longPressConfirm) {
      return GestureDetector(onTap: widget.onConfirmed, child: widget.child);
    }
    return GestureDetector(
      onLongPressStart: (_) => _c.forward(from: 0),
      onLongPressEnd: (_) {
        if (_c.value < 1) _c.reverse();
      },
      onLongPressCancel: () => _c.reverse(),
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, child) => Stack(
          alignment: Alignment.center,
          children: [
            child!,
            if (_c.value > 0 && _c.value < 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: _c.value,
                  child: const SizedBox(
                    height: 3,
                    child: ColoredBox(color: Color(0xFF0A84FF)),
                  ),
                ),
              ),
          ],
        ),
        child: widget.child,
      ),
    );
  }
}

/// 刷项目换位阈值物理：松手时页偏移超过阈值比例即翻页，
/// 否则弹回当前页；快速滑动按速度方向翻页。
class ThresholdPagePhysics extends ScrollPhysics {
  const ThresholdPagePhysics({required this.threshold, super.parent});
  final double threshold;

  /// 灵敏度调高：弹簧更硬，松手更快落位不拖泥带水。
  @override
  SpringDescription get spring => SpringDescription.withDampingRatio(
    mass: 0.5,
    stiffness: 220,
    ratio: 1.05,
  );

  @override
  ThresholdPagePhysics applyTo(ScrollPhysics? ancestor) =>
      ThresholdPagePhysics(threshold: threshold, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position.viewportDimension <= 0) return null;
    final page = position.pixels / position.viewportDimension;
    final base = page.floor();
    final fraction = page - base;
    final int target;
    if (velocity > 220) {
      target = base + 1;
    } else if (velocity < -220) {
      target = fraction > 0 ? base : base - 1;
    } else if (fraction > threshold) {
      target = base + 1;
    } else if (fraction < 1 - threshold && fraction > 0 && velocity < 0) {
      target = base;
    } else {
      target = page.round();
    }
    final targetPixels = (target * position.viewportDimension).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((targetPixels - position.pixels).abs() < 0.5) return null;
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      targetPixels,
      velocity,
      tolerance: toleranceFor(position),
    );
  }
}
