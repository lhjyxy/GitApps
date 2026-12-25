// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 公共组件（3.2 完全重新设计：卡片流）：无左滑返回路由、仓库卡片、
/// 头像（下采样+固定占位，流畅优先）、元信息小标签、分区标题。
library;

import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:cupertino_native_better/cupertino_native_better.dart';

import '../engine/api.dart';
import '../engine/avatar_cache.dart';
import '../engine/models.dart';
import '../engine/update_logic.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import 'bar.dart';
import 'glyphs.dart';
import 'l10n.dart';

/// 无左滑返回的卡片路由：只混 CardRouteMixin，不混 DragBackRouteMixin。
/// 系统返回键与顶栏返回保留（UI2 参考预览版2 真关法）。
class NoDragCardRoute<T> extends PageRoute<T> with CardRouteMixin<T> {
  NoDragCardRoute({required this.builder, super.settings});

  final WidgetBuilder builder;

  @override
  set offstage(bool value) {}

  @override
  Widget buildCardPage(BuildContext context) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: KeyboardInsetHold(child: scopePageRoute(this, builder(context))),
    );
  }
}

/// 防连点记录：只拦「同类页面 450ms 内重复推」（双击同一卡片），
/// 不同页面/正常连续跳转不被全局锁吞掉。
final _recentPushes = <String, int>{};

/// 全局页面跳转（无左滑返回 + 防连点重复推页）。
Future<T?> pushPage<T>(BuildContext context, Widget Function() builder) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  _recentPushes.removeWhere((_, at) => now - at > 450);
  // 探一次类型做防连点签名（页面构造无副作用）；真正建页在路由
  // builder 与语言 revision 重建时现建新实例——返回同一 widget
  // 实例会被 Flutter 短路，已推入页面切语言不换字（实测 bug）。
  final probe = builder();
  final signature = '${probe.runtimeType}|${probe.key}';
  if (_recentPushes.containsKey(signature)) return null;
  _recentPushes[signature] = now;
  return Navigator.of(context).push<T>(
    NoDragCardRoute<T>(
      builder: (_) => ValueListenableBuilder<int>(
        valueListenable: L10n.revision,
        builder: (_, _, _) => builder(),
      ),
    ),
  );
}

/// 统一确认弹窗（prism_ui AlertDialog 真接法，与设置页确认同款）：
/// 返回 true=确认，false/null=取消或划掉。
Future<bool?> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  String? confirmLabel,
  String? cancelLabel,
  bool destructive = false,
}) async {
  // 原生确认弹窗（UIAlertController，iOS 15 起真原生；经典观感）。
  final result = await CNAlert.show<bool>(
    context: context,
    title: title,
    message: body,
    actions: [
      CNAlertAction<bool>(
        label: cancelLabel ?? tr('取消', 'Cancel'),
        value: false,
        isCancel: true,
      ),
      CNAlertAction<bool>(
        label: confirmLabel ?? tr('确定', 'OK'),
        value: true,
        isDestructive: destructive,
        isDefault: !destructive,
      ),
    ],
  );
  return result?.value;
}

/// 触感（设置开关真控制；关时不发任何触感）。
bool hapticsEnabled = true;

/// 图标框设置（全局同步，设置页/main 写入）：0关闭 1默认 2极其明显；
/// 颜色 0 跟随主题，其余 ARGB。真实生效于头像虚线框与应用图标实线框。
int iconFrameMode = 1;
int iconFrameColor = 0;

/// 默认档克制（截图反馈橙色虚线过重）：1.8 不抢头像内容；
/// 极其明显档仍保留强标识。颜色仍由用户设置决定。
double get iconFrameWidth => iconFrameMode == 2 ? 3.6 : 1.8;

void tapHaptic() {
  if (hapticsEnabled) HapticFeedback.selectionClick();
}

/// 全局液态玻璃档位（设置 glass=3）标记：根部注入，按钮包装件据此
/// 把库内实色按钮换成玻璃 pane；非全局档不注入、行为与原来一致。
class GlobalGlassScope extends InheritedWidget {
  const GlobalGlassScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlobalGlassScope>() != null;

  @override
  bool updateShouldNotify(GlobalGlassScope oldWidget) => false;
}

/// 全局液态玻璃：所有可点击元素与卡片/行/词条/输入框全换成 prism_ui 现有玻璃效果，不自设计。
/// - Filled/Icon：库内 TonalButtonTheme(glass: true) 真接法，
///   每个按钮自带 LiquidGlass pane（Filled 带 primary 色调）；
/// - Text/Outlined：库内 LiquidGlass.buttonBackground 清玻璃 pane；
/// - Tonal/Chip/卡片下载等实色件由 AppTonalButton/AppGlassChip
///   等包装件在全局档改走同一 pane（见下）。
/// 玻璃质量由 PrismApp liquidGlass 传 ultra（main.dart）。
class GlobalGlassButtons extends StatelessWidget {
  const GlobalGlassButtons({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final clearPane = LiquidGlass.buttonBackground(scheme, (_) => null);
    final clearStyle = ButtonStyle(
      backgroundColor: const WidgetStatePropertyAll(Color(0x00000000)),
      side: const WidgetStatePropertyAll(BorderSide(color: Color(0x00000000))),
      backgroundLayer: clearPane,
      pressLook: PressLook.none,
      ringStandsOff: true,
    );
    return GlobalGlassScope(
      // 库层全局开关：Card/分组行/Chip/输入框等实色面全部玻璃，
      // 不只按钮（lhj：每个可点击的东西、所有东西都液态玻璃）。
      child: GlobalLiquidGlassScope(
        child: TonalButtonTheme(
          glass: true,
          child: ButtonTheme.merge(
            data: ButtonThemeData(text: clearStyle, outlined: clearStyle),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 自绘容器面（详情卡/统计格/地址胶囊/搜索词条等）：全局液态玻璃档
/// 整面换库内 LiquidGlass pane，其余档保持原实色/渐变/描边。
/// tint 给主色/错误色等强调面用（低透明 tint 只作标记、走清玻璃，
/// 防图标文字被同色底吞掉）。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    this.child,
    this.radius = 18,
    this.padding,
    this.color,
    this.gradient,
    this.border,
    this.tint,
    this.width,
    this.height,
    this.constraints,
    this.alignment,
    this.clip = false,
  });

  final Widget? child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Gradient? gradient;
  final BoxBorder? border;
  final Color? tint;
  final double? width;
  final double? height;
  final BoxConstraints? constraints;
  final AlignmentGeometry? alignment;
  final bool clip;

  @override
  Widget build(BuildContext context) {
    if (!GlobalGlassScope.of(context)) {
      return Container(
        width: width,
        height: height,
        constraints: constraints,
        alignment: alignment,
        padding: padding,
        decoration: BoxDecoration(
          color: gradient == null ? color : null,
          gradient: gradient,
          borderRadius: BorderRadius.circular(radius),
          border: border,
        ),
        clipBehavior: clip ? Clip.antiAlias : Clip.none,
        child: child,
      );
    }
    Widget content = child ?? const SizedBox.shrink();
    if (padding != null) content = Padding(padding: padding!, child: content);
    if (alignment != null) {
      content = Align(alignment: alignment!, child: content);
    }
    if (clip) {
      content = ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: content,
      );
    }
    final t = tint;
    return SizedBox(
      width: width,
      height: height,
      child: ConstrainedBox(
        constraints: constraints ?? const BoxConstraints(),
        child: LiquidGlass(
          style: t != null && t.a >= 0.5
              ? LiquidGlassStyle.tinted(context.colorScheme, t)
              : LiquidGlassStyle.regular(context.colorScheme),
          borderRadius: BorderRadius.circular(radius),
          child: content,
        ),
      ),
    );
  }
}

/// Tonal 按钮包装：非全局档原样用库内 TonalButton；全局档库内
/// TonalButton 的实色底不走玻璃，改用 TextButton + 库内清玻璃
/// pane（GlobalGlassButtons 已给 text 样式套 pane），前景 onSurface。
class AppTonalButton extends StatelessWidget {
  const AppTonalButton({
    super.key,
    this.size = TonalButtonSize.section,
    this.glyph,
    required this.label,
    required this.onPressed,
  });

  final TonalButtonSize size;
  final Glyph? glyph;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (!GlobalGlassScope.of(context)) {
      return TonalButton(
        size: size,
        glyph: this.glyph,
        label: label,
        onPressed: onPressed,
      );
    }
    final g = this.glyph;
    final style = ButtonStyle(
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? context.colorScheme.onSurface.withValues(alpha: 0.38)
            : context.colorScheme.onSurface,
      ),
      minimumSize: Size.square(size.button),
      padding: const EdgeInsets.symmetric(horizontal: 14),
    );
    return ElasticPress(
      enabled: onPressed != null,
      child: g == null
          ? TextButton(onPressed: onPressed, style: style, child: Text(label))
          : TextButton.icon(
              onPressed: onPressed,
              style: style,
              icon: GlyphIcon(g, fill: 1),
              label: Text(label),
            ),
    );
  }
}

/// Chip 包装：非全局档原样用库内 Chip；全局档改库内 LiquidGlass
/// 胶囊 + PressRegion，点按行为不变。
class AppGlassChip extends StatelessWidget {
  const AppGlassChip({super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    if (!GlobalGlassScope.of(context)) {
      return Chip(label: label, onPressed: onPressed);
    }
    return SizedBox(
      height: TonalButtonSize.section.button,
      child: PressRegion(
        onTap: onPressed,
        child: LiquidGlass(
          style: LiquidGlassStyle.regular(context.colorScheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.subheadline.of(context, emphasized: true),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 小列表液态玻璃胶囊按钮（全软件统一）：按钮本体就是一块
/// LiquidGlass 胶囊（玻璃档关时库内自动降级填充），只包当前值
/// + 下拉箭头，前面的说明文字（如「排序方式：」）不在按钮内。
/// 小列表走 PopupAnchor 真接法：菜单从这块玻璃胶囊形变长出、
/// 按住滑动到选项松手即选中、关闭缩回胶囊，与演示一致；
/// 不要 bare 裸文字（按钮本身没玻璃）也不要把整行做成按钮。
class GlassMenuButton extends StatelessWidget {
  const GlassMenuButton({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.items,
  });

  /// 胶囊内显示的当前值（如「推荐」）。
  final String label;
  final String semanticLabel;
  final List<PopupMenuItem> Function() items;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: PopupAnchor(
        placement: PopupPlacement.overAnchorStart,
        popupBuilder: (_) => PopupMenu(items: items()),
        targetBuilder: (open) => PressRegion(
          onTap: () {
            tapHaptic();
            open();
          },
          child: _GlassPill(label: label),
        ),
      ),
    );
  }
}

/// 同款液态玻璃胶囊（非小列表的点按入口，如搜索页「筛选」）：
/// 视觉与小列表按钮一致，点按打开半屏等。
class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.onTap,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: _GlassPill(label: label),
      ),
    );
  }
}

class _GlassPill extends StatelessWidget {
  const _GlassPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return LiquidGlass(
      style: LiquidGlassStyle.regular(context.colorScheme),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: AppTextStyle.subheadline.of(context)),
            const SizedBox(width: 2),
            const GlyphIcon(Glyphs.chevronDown, size: 16),
          ],
        ),
      ),
    );
  }
}

/// 图标加载占位：库内 SkeletonPill 脉冲微光（减动画时自动静止），
/// 固定尺寸，图标到达不重排列表。
Widget _iconSkeleton(double size) => SkeletonPill(width: size, height: size);

/// 图标淡入：加载完成 220ms 淡入，只换图标位不整行刷新；
/// 缓存命中时首帧即图片，AnimatedSwitcher 不播动画不闪烁。
Widget _iconFade(Widget child) => AnimatedSwitcher(
  duration: const Duration(milliseconds: 220),
  switchInCurve: Curves.easeOut,
  switchOutCurve: Curves.easeIn,
  transitionBuilder: (child, animation) =>
      FadeTransition(opacity: animation, child: child),
  child: child,
);

/// 头像：固定尺寸占位 + 下采样解码，滚动不抖。
/// 主要界面（cacheable）头像落盘缓存：先显示旧头像，联网后台刷新；
/// 次要界面不写入缓存，只读已有旧图。加载中骨架微光，完成后淡入。
class Avatar extends StatefulWidget {
  const Avatar({
    super.key,
    required this.url,
    this.size = 44,
    this.radius = 12,
    this.fallbackGlyph = AppGlyphs.compass,
    this.cacheable = false,
  });

  final String url;
  final double size;
  final double radius;

  /// 空头像/加载失败占位图标（个人头像传 person，仓库头像默认 compass）。
  final Glyph fallbackGlyph;

  /// 主要界面传 true：头像进磁盘缓存，慢网/断网先显示旧的。
  final bool cacheable;

  @override
  State<Avatar> createState() => _AvatarState();
}

class _AvatarState extends State<Avatar> {
  Uint8List? _bytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(Avatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _bytes = null;
      _failed = false;
      _load();
    }
  }

  Future<void> _load() async {
    final url = widget.url;
    if (url.isEmpty) return;
    final cache = AvatarDiskCache.instance;
    // 内存/磁盘旧头像先上屏，不等网络。
    final memory = cache.memoryHit(url);
    if (memory != null) {
      _bytes = memory;
    } else {
      final disk = await cache.readDisk(url);
      if (!mounted || widget.url != url) return;
      if (disk != null) setState(() => _bytes = disk);
    }
    // TTL 24 小时内旧图直接用，不重复联网；过期才后台刷新。
    if (_bytes != null && await cache.isFreshOnDisk(url)) return;
    if (!mounted || widget.url != url) return;
    // 后台联网刷新：主要界面或已有旧图才回写缓存，
    // 次要界面新头像只显示不落盘。刷新失败保留旧图不闪占位。
    final fresh = await cache.fetch(
      url,
      store: widget.cacheable || _bytes != null,
    );
    if (!mounted || widget.url != url) return;
    if (fresh != null) {
      if (!identical(fresh, _bytes)) setState(() => _bytes = fresh);
    } else if (_bytes == null) {
      setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final size = widget.size;
    final fallback = GlassSurface(
      key: const ValueKey('fallback'),
      width: size,
      height: size,
      radius: widget.radius,
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          widget.fallbackGlyph,
          size: size * 0.5,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    final frameColor = iconFrameColor == 0
        ? scheme.primary
        : Color(iconFrameColor);
    final bytes = _bytes;
    final inner = ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: SizedBox(
        width: size,
        height: size,
        child: widget.url.isEmpty || _failed
            ? fallback
            : bytes == null
            ? _iconFade(
                KeyedSubtree(
                  key: const ValueKey('loading'),
                  child: _iconSkeleton(size),
                ),
              )
            : _iconFade(
                Image.memory(
                  key: const ValueKey('image'),
                  bytes,
                  width: size,
                  height: size,
                  fit: BoxFit.cover,
                  cacheWidth: (size * 2).round(),
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => fallback,
                ),
              ),
      ),
    );
    if (iconFrameMode == 0) return inner;
    return CustomPaint(
      foregroundPainter: _DashedBorderPainter(
        color: frameColor,
        radius: widget.radius,
        width: iconFrameWidth,
      ),
      child: inner,
    );
  }
}

/// 虚线边框（开发者头像标识，与应用图标实线框区分）。
class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter({
    required this.color,
    required this.radius,
    this.width = 1.8,
  });

  final Color color;
  final double radius;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    // 内缩半个线宽：虚线完整落在头像 bounds 内，不被裁切也不外扩显粗。
    final inset = width / 2;
    final rrect = RRect.fromRectAndRadius(
      Rect.fromLTWH(inset, inset, size.width - width, size.height - width),
      Radius.circular((radius - inset).clamp(0, radius)),
    );
    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        // 虚线段拉长、间隔收紧，观感更细更整齐（原 7/3 显碎显重）。
        final end = distance + 9;
        canvas.drawPath(
          metric.extractPath(distance, end.clamp(0, metric.length)),
          paint,
        );
        distance = end + 4;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.radius != radius ||
      oldDelegate.width != width;
}

/// 已装应用图标（原生 PNG，固定占位）。缓存命中同步显示不闪；
/// 未命中骨架微光，拿到后淡入。Future 只在 initState/包名变化时建，
/// 不在 build 里反复建 Future 重复 IPC。
class AppIcon extends StatefulWidget {
  const AppIcon({super.key, required this.packageName, this.size = 44});

  final String packageName;
  final double size;

  @override
  State<AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<AppIcon> {
  Future<Uint8List?>? _future;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(AppIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.packageName != widget.packageName) _load();
  }

  void _load() {
    final (cached, _) = PlatformBridge.instance.cachedAppIcon(
      widget.packageName,
    );
    _future = cached
        ? null
        : PlatformBridge.instance.appIcon(widget.packageName);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final size = widget.size;
    Widget fallback() => GlassSurface(
      key: const ValueKey('fallback'),
      width: size,
      height: size,
      radius: 10,
      color: scheme.surfaceContainerHighest,
      child: Center(
        child: GlyphIcon(
          AppGlyphs.phone,
          size: size * 0.5,
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    Widget image(Uint8List bytes) => Image.memory(
      key: const ValueKey('image'),
      bytes,
      width: size,
      height: size,
      fit: BoxFit.cover,
      gaplessPlayback: true,
    );
    final (cached, cachedBytes) = PlatformBridge.instance.cachedAppIcon(
      widget.packageName,
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: iconFrameMode == 0
            ? null
            : Border.all(
                color: iconFrameColor == 0
                    ? scheme.onSurface.withValues(alpha: 0.85)
                    : Color(iconFrameColor),
                width: iconFrameWidth,
              ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: size,
          height: size,
          child: cached
              ? (cachedBytes == null ? fallback() : image(cachedBytes))
              : FutureBuilder<Uint8List?>(
                  future: _future,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState != ConnectionState.done) {
                      return _iconFade(
                        KeyedSubtree(
                          key: const ValueKey('loading'),
                          child: _iconSkeleton(size),
                        ),
                      );
                    }
                    final bytes = snapshot.data;
                    return _iconFade(bytes == null ? fallback() : image(bytes));
                  },
                ),
        ),
      ),
    );
  }
}

/// 元信息小标签：库内 TonalChip 真接法（星数/语言/版本/状态）。
class MetaChip extends StatelessWidget {
  const MetaChip({
    super.key,
    required this.label,
    this.emphasized = false,
    this.maxWidth,
  });

  final String label;
  final bool emphasized;

  /// 长标签（版本号/语言）限宽省略，防挤压星标/下载量等优先元数据。
  final double? maxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final chip = TonalChip(
      label: label,
      color: emphasized
          ? scheme.primary.withValues(alpha: 0.16)
          : scheme.surfaceContainerHighest,
      foregroundColor: emphasized ? scheme.primary : scheme.onSurfaceVariant,
    );
    final maxWidth = this.maxWidth;
    if (maxWidth == null) return chip;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: chip,
    );
  }
}

/// 分区标题：大标题 + 可选副标题/尾部动作，全软件统一层级。
class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppTextStyle.title3.of(context)),
                if (subtitle != null)
                  Text(
                    subtitle ?? '',
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// 自动翻译文本：enabled 且原文非目标语种时后台翻译、译文到达原地
/// 替换；失败保留原文不弹错（列表场景不刷屏）。手动翻译入口在
/// 详情页仍保留，可切回原文。
class AutoTranslatedText extends StatefulWidget {
  const AutoTranslatedText({
    super.key,
    required this.text,
    required this.enabled,
    this.style,
    this.maxLines,
  });
  final String text;
  final bool enabled;
  final TextStyle? style;
  final int? maxLines;
  @override
  State<AutoTranslatedText> createState() => _AutoTranslatedTextState();
}

class _AutoTranslatedTextState extends State<AutoTranslatedText> {
  String? _translated;
  String _forTarget = '';

  /// 翻译代次：文本/目标/开关任一变化都递增，在途旧译文回来时
  /// 代次不符直接丢弃。此前只比对 _forText/_forTarget 字段，而
  /// 新一轮会先改写这两个字段，旧语种译文反而能通过比对覆盖新译文；
  /// 关掉自动翻译后在途译文也会照样上屏。
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _maybeTranslate();
  }

  @override
  void didUpdateWidget(AutoTranslatedText old) {
    super.didUpdateWidget(old);
    // 界面语言/翻译目标变了（如切英文）：旧译文作废，按新目标重译，
    // 不能把中文译文留在英文界面里。
    if (old.text != widget.text ||
        old.enabled != widget.enabled ||
        _forTarget != Translator.instance.target) {
      _translated = null;
      _maybeTranslate();
    }
  }

  void _maybeTranslate() {
    final gen = ++_gen;
    final text = widget.text.trim();
    final target = Translator.instance.target;
    _forTarget = target;
    if (!widget.enabled || text.isEmpty || isMostlyTarget(text, target)) {
      return;
    }
    Translator.instance
        .translate(text)
        .then((r) {
          if (mounted && gen == _gen && widget.enabled) {
            setState(() => _translated = r.text);
          }
        })
        .catchError((_) {}); // 失败保留原文
  }

  @override
  Widget build(BuildContext context) => Text(
    // 开关关时即使旧译文还在也只显示原文（双保险，防竞态残留）。
    widget.enabled ? (_translated ?? widget.text) : widget.text,
    maxLines: widget.maxLines,
    overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
    style: widget.style,
  );
}

/// 自动翻译标签（主题 Chip 等 label 为字符串的组件用）：builder
/// 收到当前显示文案（原文或译文），点击行为仍用原文。
class AutoTranslatedLabel extends StatefulWidget {
  const AutoTranslatedLabel({
    super.key,
    required this.text,
    required this.enabled,
    required this.builder,
  });
  final String text;
  final bool enabled;
  final Widget Function(String label) builder;
  @override
  State<AutoTranslatedLabel> createState() => _AutoTranslatedLabelState();
}

class _AutoTranslatedLabelState extends State<AutoTranslatedLabel> {
  String? _translated;
  String _forTarget = '';

  /// 翻译代次，同 AutoTranslatedText：变化即作废在途旧译文。
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _maybeTranslate();
  }

  @override
  void didUpdateWidget(AutoTranslatedLabel old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text ||
        old.enabled != widget.enabled ||
        _forTarget != Translator.instance.target) {
      _translated = null;
      _maybeTranslate();
    }
  }

  void _maybeTranslate() {
    final gen = ++_gen;
    final text = widget.text.trim();
    final target = Translator.instance.target;
    _forTarget = target;
    if (widget.enabled && text.isNotEmpty && !isMostlyTarget(text, target)) {
      Translator.instance
          .translate(text)
          .then((r) {
            if (mounted && gen == _gen && widget.enabled) {
              setState(() => _translated = r.text);
            }
          })
          .catchError((_) {});
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    widget.enabled ? (_translated ?? widget.text) : widget.text,
  );
}

/// 仓库卡片（3.2 卡片流）：大头像 + 名称/作者 + 简介两行 + 元信息标签行。
/// 用库内 Card 按压面，列表项不做玻璃采样（流畅硬指标）。
class RepoRow extends StatelessWidget {
  const RepoRow({
    super.key,
    required this.repo,
    required this.onPressed,
    this.state,
    this.showMetaAlways = false,
  });

  final Repo repo;
  final VoidCallback onPressed;

  /// 传入时卡片右下显示下载按钮（自动挑包下载安装，不进仓库页）。
  final AppState? state;

  /// 分支/主仓等列表：星标/Fork/下载量即使为 0 也显示，
  /// 与主页卡片同一套元信息，不因数据为零整行消失。
  final bool showMetaAlways;

  @override
  Widget build(BuildContext context) {
    final st = state;
    if (st == null) return _buildRow(context, null);
    // 监听已装关联修订号：冷启动识别/回前台刷新/手动关联后
    // 卡片原地切已安装，不必进详情页才显示（lhj 2026-12-25）。
    return ValueListenableBuilder<int>(
      valueListenable: st.installedRevision,
      builder: (context, _, _) => _buildRow(context, st),
    );
  }

  Widget _buildRow(BuildContext context, AppState? state) {
    final scheme = context.colorScheme;
    // 已安装显示（lhj 2026-12-25）：首页/搜索/收藏/相关等所有
    // RepoRow 列表统一标记，口径与应用库关联一致。
    final installed = state?.linkedAppForRepo(repo.fullName);
    final hasUpdate =
        installed != null &&
        state?.updateCache[installed.packageName]?.verdict ==
            VersionVerdict.newer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: GestureDetector(
        // 长按菜单：收藏/分享/复制链接/系统浏览器打开。
        onLongPress: () => _showRepoMenu(context, state),
        child: Card(
          padding: const EdgeInsets.all(14),
          onPressed: () {
            tapHaptic();
            onPressed();
          },
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Avatar(
                url: repo.ownerAvatar,
                size: 52,
                radius: 15,
                cacheable: true,
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            repo.repoName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyle.headline.of(context),
                          ),
                        ),
                        const GlyphIcon(Glyphs.chevronForward, size: 15),
                      ],
                    ),
                    Text(
                      repo.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.primary),
                    ),
                    if (repo.description.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      AutoTranslatedText(
                        text: repo.description,
                        enabled:
                            (state?.settings.autoTranslate ?? true) &&
                            (state?.settings.autoTranslateCards ?? true) &&
                            // 顶栏翻译按钮默认关：关时卡片显示原文，
                            // 点按钮开启后才译（状态持久化）。
                            (state?.settings.tabBarTranslate ?? false),
                        maxLines: 2,
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 9),
                    // 元数据优先级：星标/下载量最前完整显示，版本号/语言
                    // 限宽省略排后，长标签不再把下载量顶到下一行/挤掉。
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        if (installed != null)
                          MetaChip(
                            label: hasUpdate
                                ? tr(
                                    '✓ 已安装 ${installed.versionName} · 有新版',
                                    '✓ Installed ${installed.versionName} · Update available',
                                  )
                                : tr(
                                    '✓ 已安装 ${installed.versionName}',
                                    '✓ Installed ${installed.versionName}',
                                  ),
                            emphasized: true,
                            maxWidth: 200,
                          ),
                        if (repo.stars > 0 || showMetaAlways)
                          MetaChip(label: '★ ${formatCount(repo.stars)}'),
                        if (showMetaAlways)
                          MetaChip(label: '⑂ ${formatCount(repo.forks)}'),
                        if (repo.downloadCount > 0 || showMetaAlways)
                          MetaChip(
                            label: '↓ ${formatCount(repo.downloadCount)}',
                          ),
                        if (repo.latestTag.isNotEmpty)
                          MetaChip(
                            label: repo.latestTag,
                            emphasized: true,
                            maxWidth: 120,
                          ),
                        if (repo.language.isNotEmpty)
                          MetaChip(label: repo.language, maxWidth: 96),
                      ],
                    ),
                    if (state != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: installed != null && !hasUpdate
                            ? _CardOpenButton(app: installed)
                            : _CardDownloadButton(
                                repo: repo,
                                state: state,
                                label: hasUpdate ? tr('更新', 'Update') : null,
                              ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showRepoMenu(BuildContext context, AppState? state) async {
    tapHaptic();
    final url = repo.htmlUrl.isNotEmpty
        ? repo.htmlUrl
        : 'https://github.com/${repo.fullName}';
    final favorite = state?.isFavorite(repo.fullName) ?? false;
    final chosen = await showChoiceSheet(
      context,
      title: repo.fullName,
      labels: [
        if (state != null)
          favorite ? tr('取消收藏', 'Remove favorite') : tr('收藏', 'Favorite'),
        tr('分享链接', 'Share link'),
        tr('复制链接', 'Copy link'),
        tr('在系统浏览器打开', 'Open in system browser'),
      ],
      current: -1,
    );
    if (chosen == null || !context.mounted) return;
    var index = chosen;
    if (state != null) {
      if (index == 0) {
        await state.toggleFavorite(repo);
        return;
      }
      index--;
    }
    switch (index) {
      case 0:
        await PlatformBridge.instance.shareText(url, title: repo.fullName);
      case 1:
        await Clipboard.setData(ClipboardData(text: url));
        if (context.mounted) {
          showBanner(context, tr('链接已复制', 'Link copied'));
        }
      case 2:
        final ok = await PlatformBridge.instance.openUrl(url);
        if (!ok && context.mounted) {
          showBanner(context, tr('打开失败', 'Failed to open'), error: true);
        }
    }
  }
}

/// 卡片已安装按钮：点按直接打开已装应用（与详情页已安装·打开同口径）。
class _CardOpenButton extends StatelessWidget {
  const _CardOpenButton({required this.app});
  final InstalledApp app;
  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Semantics(
      button: true,
      label: tr('已安装，打开 ${app.label}', 'Installed, open ${app.label}'),
      onTap: () => _open(context),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(context),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(Glyphs.check, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                tr('已安装 · 打开', 'Installed · Open'),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.primary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    tapHaptic();
    final ok = await PlatformBridge.instance.openApp(app.packageName);
    if (!ok && context.mounted) {
      showBanner(
        context,
        tr(
          '打开失败，应用可能没有启动入口',
          'Failed to open, the application may not have a startup entry',
        ),
        error: true,
      );
    }
  }
}

/// 卡片下载按钮：与卡片点击区域分离防误触，走自动挑包下载安装链路
/// （进度条全局显示、已下载复用、装好自动收录应用库）。
class _CardDownloadButton extends StatefulWidget {
  const _CardDownloadButton({
    required this.repo,
    required this.state,
    this.label,
  });

  final Repo repo;
  final AppState state;
  final String? label;

  @override
  State<_CardDownloadButton> createState() => _CardDownloadButtonState();
}

class _CardDownloadButtonState extends State<_CardDownloadButton> {
  bool _busy = false;

  Future<void> _download({String line = 'auto'}) async {
    if (_busy) return;
    tapHaptic();
    setState(() => _busy = true);
    try {
      final releases = await Api.instance.releases(
        widget.repo.owner,
        widget.repo.repoName,
      );
      final stable = releases.where((r) => !r.prerelease).toList();
      final latest = stable.isNotEmpty
          ? stable.first
          : (releases.isEmpty ? null : releases.first);
      if (latest == null)
        throw ApiException(
          tr(
            '该仓库暂无 Release',
            'There is currently no Release in this repository',
          ),
        );
      final pick = pickAsset(
        latest.assets,
        widget.state.settings.targetArch,
        order: widget.state.settings.pickOrder,
      );
      if (pick.asset == null) {
        throw ApiException(
          tr(
            '没有适合当前架构的安装包，进仓库页查看',
            'There is no IPA package suitable for the current architecture. Please check the repository page.',
          ),
        );
      }
      final asset = pick.asset;
      if (asset == null) {
        throw ApiException(
          tr(
            '没有适合当前架构的安装包，进仓库页查看',
            'There is no IPA package suitable for the current architecture. Please check the repository page.',
          ),
        );
      }
      final reused = widget.state.isDownloaded(asset);
      await widget.state.downloadAsset(
        asset,
        repoFullName: widget.repo.fullName,
        tag: latest.tag,
        line: line,
      );
      if (mounted) {
        showBanner(
          context,
          !widget.state.settings.autoInstall
              ? tr(
                  '下载完成，自动安装已关，手动安装即可',
                  'Download is complete, automatic installation is turned off, manual installation is enough',
                )
              : reused
              ? tr(
                  '已下载包直接复用，已拉起安装',
                  'The downloaded package can be reused directly and the installation has been started.',
                )
              : tr(
                  '下载完成，已拉起安装，安装后写入记录',
                  'The download is completed, the installation has been started, and it will be automatically included in the library after installation.',
                ),
        );
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      final canMirrorRetry =
          e.connectionFailure &&
          line == 'auto' &&
          !widget.state.settings.mirrorEnabled;
      showBanner(
        context,
        e.message,
        error: true,
        actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
        onAction: canMirrorRetry ? () => _download(line: 'mirror') : null,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Semantics(
      button: true,
      enabled: !_busy,
      label: _busy
          ? tr(
              '正在下载 ${widget.repo.fullName}',
              'Downloading ${widget.repo.fullName}',
            )
          : tr(
              '下载 ${widget.repo.fullName}',
              'Download ${widget.repo.fullName}',
            ),
      onTap: _busy ? null : () => _download(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _download,
        child: _downloadSurface(
          context,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(AppGlyphs.download, size: 16, color: scheme.onPrimary),
              const SizedBox(width: 6),
              Text(
                _busy
                    ? tr('下载中…', 'Downloading…')
                    : (widget.label ?? tr('下载', 'Download')),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onPrimary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 全局液态玻璃档：库内 primary 色调 LiquidGlass；其余档实色 primary。
  Widget _downloadSurface(BuildContext context, Widget child) {
    final scheme = context.colorScheme;
    final content = Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: child,
    );
    if (GlobalGlassScope.of(context)) {
      return LiquidGlass(
        style: LiquidGlassStyle.tinted(scheme, scheme.primary),
        borderRadius: BorderRadius.circular(20),
        child: content,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary,
        borderRadius: BorderRadius.circular(20),
      ),
      child: content,
    );
  }
}

/// 空态：图标 + 一句 + 下一步动作（不做死页面）。
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.glyph,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final Glyph glyph;
  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary.withValues(alpha: 0.12),
              ),
              child: Center(
                child: GlyphIcon(glyph, size: 34, color: scheme.primary),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: AppTextStyle.title3.of(context),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(
                subtitle ?? '',
                textAlign: TextAlign.center,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(actionLabel ?? '')),
            ],
          ],
        ),
      ),
    );
  }
}

/// 错误态：信息 + 重试。
class ErrorState extends StatelessWidget {
  const ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      glyph: AppGlyphs.alert,
      title: tr('加载失败', 'Failed to load'),
      subtitle: friendlyError(message),
      actionLabel: tr('重试', 'Retry'),
      onAction: onRetry,
    );
  }
}

/// 帧率诊断：真实帧耗时统计（SchedulerBinding timings）。
/// 开关默认关：关时完全不注册帧回调、零采集零刷新；开时才诊断。
class FrameStats {
  FrameStats._();
  static final FrameStats instance = FrameStats._();

  int frames = 0;
  int jankFrames = 0; // build+raster 超一帧预算（按刷新率）

  /// 帧预算毫秒：120Hz 为 8.3ms、60Hz 为 16.7ms，
  /// 由 main 按 display refreshRate 注入。
  double frameBudgetMs = 16.7;

  void setRefreshRate(double hz) {
    if (hz > 0) frameBudgetMs = 1000 / hz;
  }

  double totalMs = 0;
  double maxMs = 0;
  bool _started = false;

  bool get running => _started;

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final ms =
          (t.buildDuration.inMicroseconds + t.rasterDuration.inMicroseconds) /
          1000.0;
      frames++;
      totalMs += ms;
      if (ms > maxMs) maxMs = ms;
      if (ms > frameBudgetMs) jankFrames++;
    }
  }

  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addTimingsCallback(_onTimings);
  }

  void stop() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeTimingsCallback(_onTimings);
  }

  void setEnabled(bool enabled) => enabled ? start() : stop();

  double get avgMs => frames == 0 ? 0 : totalMs / frames;
  double get jankPercent => frames == 0 ? 0 : jankFrames * 100 / frames;

  void reset() {
    frames = 0;
    jankFrames = 0;
    totalMs = 0;
    maxMs = 0;
  }

  String get summary => !_started
      ? tr('已关闭（不采集帧数据）', 'Closed (no frame data is collected)')
      : frames == 0
      ? tr(
          '暂无帧数据，滑动几下列表再看',
          'There is no frame data yet. Slide the list a few times to see again.',
        )
      : tr(
              '已测 $frames 帧 · 平均 ${avgMs.toStringAsFixed(1)}ms · ',
              'Measured $frames frames · Average ${avgMs.toStringAsFixed(1)}ms ·',
            ) +
            tr(
              '最差 ${maxMs.toStringAsFixed(1)}ms · ',
              'Worst ${maxMs.toStringAsFixed(1)}ms ·',
            ) +
            tr(
              '掉帧 ${jankPercent.toStringAsFixed(1)}%',
              'Frame drops ${jankPercent.toStringAsFixed(1)}%',
            );
}

void showBanner(
  BuildContext context,
  String message, {
  bool error = false,
  String? actionLabel,
  VoidCallback? onAction,
}) {
  BannerHost.maybeOf(context)?.show(
    message,
    level: error ? BannerLevel.error : BannerLevel.info,
    actionLabel: actionLabel,
    onTap: onAction,
  );
}

/// 下载进度条（叶子读取 ValueNotifier，不重建列表）：
/// 进度条 + 百分比/已下载/总大小/速度/状态，真实数据。
class DownloadProgressBar extends StatelessWidget {
  const DownloadProgressBar({
    super.key,
    required this.state,
    required this.fileName,
    this.padding = EdgeInsets.zero,
  });

  final AppState state;
  final String fileName;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return ValueListenableBuilder<DownloadState>(
      valueListenable: state.download,
      builder: (context, download, _) {
        if (!download.running || download.fileName != fileName) {
          return const SizedBox.shrink();
        }
        final percent = download.fraction == null
            ? null
            : (download.fraction! * 100).floor();
        final parts = [
          if (percent != null) '$percent%',
          download.total > 0
              ? '${formatBytes(download.downloaded)} / ${formatBytes(download.total)}'
              : formatBytes(download.downloaded),
          if (download.speedBps > 0) '${formatBytes(download.speedBps)}/s',
          if (download.status.isNotEmpty) download.status,
        ];
        return Padding(
          padding: padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: download.fraction),
              if (download.segments.length > 1) ...[
                const SizedBox(height: 5),
                _SegmentBars(segments: download.segments),
              ],
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      parts.join(' · '),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: tr('取消下载', 'Cancel download'),
                    child: TextButton(
                      // 只发取消信号，不在此弹提示：downloadAsset 取消后
                      // 抛「已取消下载」，各下载调用方都会弹一次；这里再
                      // 弹就是双提示（卡片/详情/应用库三处同病）。
                      onPressed: () => state.cancelDownload(),
                      child: Text(tr('取消', 'Cancel')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 分片小条：每连接一小段，超过 16 段两两聚合保持简洁。
class _SegmentBars extends StatelessWidget {
  const _SegmentBars({required this.segments});

  final List<double> segments;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    var bars = segments;
    while (bars.length > 16) {
      bars = [
        for (var i = 0; i < bars.length; i += 2)
          i + 1 < bars.length ? (bars[i] + bars[i + 1]) / 2 : bars[i],
      ];
    }
    return Row(
      children: [
        for (var i = 0; i < bars.length; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: bars[i].clamp(0.0, 1.0),
                minHeight: 5,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 二级菜单行（lhj 2026-12-24 定版）：砍掉分组卡片背景，
/// 只留行与行之间的分割线。复用 prism_ui ListRow 排版，
/// 本身透明、无圆角灰底；弹窗/半屏里的菜单统一用它，
/// 不再用 DecorationListItem 的 inset grouped 卡片底。
class FlatMenuItem extends StatelessWidget {
  const FlatMenuItem({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onPressed,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final row = ListRow(
      leading: leading,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      padding: const EdgeInsets.symmetric(horizontal: 4),
    );
    // 全局液态玻璃档：二级菜单行也整行玻璃（其余档砍背景只分割线）。
    final Widget content = GlobalGlassScope.of(context)
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: GlassSurface(radius: 16, child: row),
          )
        : row;
    if (onPressed == null) return content;
    return Semantics(
      button: true,
      onTap: onPressed,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: content,
      ),
    );
  }
}

/// 把二级菜单行拼成无背景列表：行间只加一条发丝分割线，
/// 首尾不加线、不加任何底色/圆角容器。
List<Widget> flatMenuRows(List<Widget> items) => [
  for (var i = 0; i < items.length; i++) ...[
    if (i > 0) const Divider(height: 1, thickness: 1),
    items[i],
  ],
];

/// 单选二级菜单列表：无背景、只分割线（FlatMenuItem）+
/// SelectionCheck 选中对勾。全软件单选统一用它，
/// 替代弹窗灰框/分组卡片底/自绘选项行。
Widget groupedChoiceSection({
  String? title,
  required List<String> labels,
  List<String?>? subtitles,
  List<Widget?>? leadings,
  required int selected,
  required ValueChanged<int> onSelected,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title != null) ListHeader(title: title),
      ...flatMenuRows([
        for (var i = 0; i < labels.length; i++)
          FlatMenuItem(
            leading: leadings != null && i < leadings.length
                ? leadings[i]
                : null,
            title: Text(labels[i], softWrap: true),
            subtitle:
                subtitles != null &&
                    i < subtitles.length &&
                    subtitles[i] != null
                ? Text(
                    subtitles[i] ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  )
                : null,
            trailing: SelectionCheck(visible: selected == i),
            onPressed: () {
              tapHaptic();
              onSelected(i);
            },
          ),
      ]),
    ],
  );
}

/// 精确数值步进（预览版5，与安卓 NumberStepperTrailing
/// 同口径）：原生 CNStepper（UIStepper）±step 精确调节 +
/// 点数值打开精确输入弹窗（onTapValue），不再靠滑杆猜值。
/// 数值标签在步进器左侧，如 iOS 设置的经典排布。
class NumberStepperTrailing extends StatelessWidget {
  const NumberStepperTrailing({
    super.key,
    required this.value,
    required this.valueLabel,
    required this.min,
    required this.max,
    required this.onChanged,
    required this.onTapValue,
    this.step = 1,
    this.semanticLabel,
  });

  final double value;
  final String valueLabel;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;
  final VoidCallback onTapValue;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          label: valueLabel,
          onTap: onTapValue,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              tapHaptic();
              onTapValue();
            },
            child: SizedBox(
              width: 52,
              child: Text(valueLabel, textAlign: TextAlign.center, maxLines: 1),
            ),
          ),
        ),
        const SizedBox(width: 6),
        CNStepper(
          value: value.clamp(min, max),
          min: min,
          max: max,
          step: step,
          semanticLabel: semanticLabel ?? valueLabel,
          onChanged: (v) {
            tapHaptic();
            onChanged(v.clamp(min, max));
          },
        ),
      ],
    );
  }
}

/// 全软件统一输入弹窗（lhj 2026-12-24）：prism_ui InputDialog 真接法——
/// 圆角玻璃 AlertDialog + 胶囊填充输入框（FilledInputTheme）+
/// 取消/提交双胶囊按钮（提交为填充主按钮）。自定义数字、改名、
/// 粘贴链接等一切输入都走这里，不自绘弹窗。
Future<String?> showAppInputDialog(
  BuildContext context, {
  required String title,
  String value = '',
  String? hintText,
  String? suffixText,
  TextInputType? keyboardType,
  List<TextInputFormatter>? inputFormatters,
  String? Function(String?)? validator,
  bool selectAll = true,
  bool obscureText = false,
}) {
  return showFloatingDialog<String>(
    context: context,
    child: ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (_, _, _) => InputDialog(
        title: title,
        value: value,
        hintText: hintText,
        suffixText: suffixText,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        validator: validator,
        selectAll: selectAll,
        obscureText: obscureText,
      ),
    ),
  );
}

/// 数字自定义弹窗：同款样式，范围校验不过不提交。
Future<double?> showAppNumberDialog(
  BuildContext context, {
  required String title,
  required double value,
  required double min,
  required double max,
  bool integer = false,
  String? suffixText,
}) async {
  final text = await showAppInputDialog(
    context,
    title: title,
    value: integer ? '${value.round()}' : value.toStringAsFixed(1),
    suffixText: suffixText,
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp(integer ? r'[0-9]' : r'[0-9.]')),
    ],
    validator: (v) {
      final n = double.tryParse((v ?? '').trim());
      if (n == null) return tr('请输入数字', 'Please enter a number');
      if (n < min || n > max) {
        return tr(
          '范围 ${integer ? min.round() : min}–${integer ? max.round() : max}',
          'Range ${integer ? min.round() : min}–${integer ? max.round() : max}',
        );
      }
      return null;
    },
  );
  if (text == null) return null;
  final n = double.tryParse(text.trim());
  if (n == null) return null;
  return integer ? n.round().toDouble() : n;
}

/// 单选二级菜单：短列表（≤6 项、无副标题/图标）走原生
/// CNActionSheet（UIAlertController，经典观感，当前项打勾）；
/// 长列表或带副标题/图标的保持分组列表 sheet，避免原生
/// action sheet 塞不下说明文字。点选返回下标，取消返回 null。
Future<int?> showChoiceSheet(
  BuildContext context, {
  required String title,
  required List<String> labels,
  List<String?>? subtitles,
  List<Widget?>? leadings,
  required int current,
}) async {
  final plain =
      labels.length <= 6 &&
      (subtitles == null || subtitles.every((e) => e == null || e.isEmpty)) &&
      (leadings == null || leadings.every((e) => e == null));
  if (plain && labels.isNotEmpty) {
    final chosen = await CNActionSheet.show<int>(
      context: context,
      title: title,
      cancelLabel: tr('取消', 'Cancel'),
      actions: [
        for (var i = 0; i < labels.length; i++)
          CNActionSheetAction<int>(
            label: i == current ? '✓ ${labels[i]}' : labels[i],
            value: i,
          ),
      ],
    );
    return chosen;
  }
  return showSheet<int>(
    context: context,
    // 监听语言 revision：半屏打开期间切语言即时换字（标题/关闭提示）。
    builder: (context) => ValueListenableBuilder<int>(
      valueListenable: L10n.revision,
      builder: (context, _, _) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            groupedChoiceSection(
              labels: labels,
              subtitles: subtitles,
              leadings: leadings,
              selected: current,
              onSelected: (i) => Navigator.of(context).pop(i),
            ),
          ],
        ),
      ),
    ),
  );
}

/// 骨架屏卡片：与真实 RepoRow 卡片同尺寸同位置（头像 52 + 标题/作者/
/// 简介/标签骨架），内容到达原地填充不跳动。宽度按下标轮换。
class RepoSkeletonRow extends StatelessWidget {
  const RepoSkeletonRow({super.key, this.index = 0});

  final int index;

  @override
  Widget build(BuildContext context) {
    const titleWidths = [132.0, 96.0, 168.0, 112.0];
    const lineWidths = [210.0, 176.0, 232.0, 150.0];
    final i = index % titleWidths.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 5),
      child: Card(
        padding: const EdgeInsets.all(14),
        inert: true,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SkeletonPill(width: 52, height: 52),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SkeletonText(width: titleWidths[i]),
                  SkeletonText(width: lineWidths[i] * 0.55),
                  const SizedBox(height: 5),
                  SkeletonText(width: lineWidths[(i + 1) % lineWidths.length]),
                  SkeletonText(
                    width: lineWidths[(i + 2) % lineWidths.length] * 0.7,
                  ),
                  const SizedBox(height: 9),
                  const Row(
                    children: [
                      SkeletonPill(width: 54, height: 18),
                      SizedBox(width: 6),
                      SkeletonPill(width: 44, height: 18),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 骨架屏列表：发现/搜索/收藏/应用库首次加载先出框，内容后填。
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.count = 8, this.topPadding = 0});

  final int count;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.only(top: topPadding, bottom: 24),
      itemCount: count,
      itemBuilder: (context, index) => RepoSkeletonRow(index: index),
    );
  }
}

/// 头像预取（预加载与缓存结合）：走 Avatar 显示用的同一磁盘缓存链
/// 预热——旧图读盘回填内存、缺图联网落盘，列表滚到直接命中。
/// 此前走 NetworkImage 图片缓存，与 Avatar 的字节缓存互不相通，
/// 预取了也暖不到显示路径，还白费流量。失败静默。
void precacheRepoAvatars(BuildContext context, Iterable<Repo> repos) {
  unawaited(
    AvatarDiskCache.instance.warm([for (final repo in repos) repo.ownerAvatar]),
  );
}

/// 品牌标（3.2.3 定版，lhj 逐轮确认）：纯黑梯形实心 + 上边下面白色小弧朝下
/// + 白色纯剪影猫（端正、小耳朵、无眼睛嘴巴，猫头缩小上移）+ 笔直长方形猫身 + 小尾巴，
/// 梯形外透明。猫头形源自 Lucide「cat」（ISC），与启动图标同一几何。
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 92,
    this.foreground = const Color(0xFF000000),
    this.detail = const Color(0xFFFFFFFF),
  });

  final double size;
  final Color foreground;
  final Color detail;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _BrandMarkPainter(foreground, detail)),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  _BrandMarkPainter(this.foreground, this.detail);

  final Color foreground;
  final Color detail;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 108);
    canvas.translate(54, 54);
    canvas.scale(0.92);
    canvas.translate(-54, -54);
    final trapezoid = Path()
      ..moveTo(28, 29)
      ..quadraticBezierTo(28, 23, 34, 23)
      ..lineTo(74, 23)
      ..quadraticBezierTo(80, 23, 80.6, 28.6)
      ..lineTo(86, 79)
      ..quadraticBezierTo(87, 88, 78, 88)
      ..lineTo(30, 88)
      ..quadraticBezierTo(21, 88, 22, 79)
      ..close();
    canvas.drawPath(
      trapezoid,
      Paint()
        ..color = foreground
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      trapezoid,
      Paint()
        ..color = foreground
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeJoin = StrokeJoin.round,
    );
    final arc = Path()
      ..moveTo(44, 27)
      ..cubicTo(44, 36, 64, 36, 64, 27);
    canvas.drawPath(
      arc,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    );
    final tail = Path()
      ..moveTo(60.3, 78.3)
      ..cubicTo(65.7, 78.3, 68.4, 74.7, 67.5, 70.2);
    canvas.drawPath(
      tail,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawRect(
      const Rect.fromLTRB(47.7, 67.5, 60.3, 81),
      Paint()..color = detail,
    );
    canvas.save();
    canvas.translate(36.72, 39.15);
    canvas.scale(1.44);
    final head = Path()
      ..moveTo(8.4, 6.6)
      ..cubicTo(7.2, 5.3, 6, 4.2, 5.2, 3.4)
      ..cubicTo(4.9, 3.1, 4.5, 3.3, 4.4, 3.9)
      ..cubicTo(4.2, 5.8, 3.9, 7.9, 3.7, 9.8)
      ..cubicTo(3.5, 15.6, 7.3, 19.9, 12, 19.9)
      ..cubicTo(16.7, 19.9, 20.5, 15.6, 20.3, 9.8)
      ..cubicTo(20.1, 7.9, 19.8, 5.8, 19.6, 3.9)
      ..cubicTo(19.5, 3.3, 19.1, 3.1, 18.8, 3.4)
      ..cubicTo(18, 4.2, 16.8, 5.3, 15.6, 6.6)
      ..cubicTo(13.9, 5.7, 10.1, 5.7, 8.4, 6.6)
      ..close();
    canvas.drawPath(head, Paint()..color = detail);
    canvas.drawPath(
      head,
      Paint()
        ..color = detail
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandMarkPainter oldDelegate) =>
      oldDelegate.foreground != foreground || oldDelegate.detail != detail;
}
