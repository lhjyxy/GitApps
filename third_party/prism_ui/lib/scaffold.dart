import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/context.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/metrics.dart';
import 'package:prism_ui/models.dart';
import 'package:prism_ui/surface.dart';
import 'package:prism_ui/theme_data.dart';
import 'package:prism_ui/typography.dart';
import 'package:prism_ui/view_scope.dart';

import 'button.dart';
import 'common_button.dart';
import 'inherited.dart';
import 'loading.dart';
import 'popup.dart';
import 'sheet.dart';
import 'sheet_header.dart';
import 'liquid_glass.dart';
import 'bar_item_presence.dart';

class ScaffoldSurface {
  const ScaffoldSurface._({
    required this.provider,
    required this.isModal,
    required this.isCompact,
    required this.hasDragHandle,
  });

  factory ScaffoldSurface.of(BuildContext context) {
    final provider = SheetProvider.of(context);
    return ScaffoldSurface._(
      provider: provider,
      isModal: provider != null && provider.type != SheetType.page,
      isCompact: provider?.type.isCompact ?? false,
      hasDragHandle: provider?.type == SheetType.bottomSheet,
    );
  }

  final SheetProvider? provider;
  final bool isModal;
  final bool isCompact;
  final bool hasDragHandle;
}

/// A page's or a sheet's layout, which knows nothing of what fills its slots.
class PrismScaffold extends StatelessWidget {
  const PrismScaffold({
    super.key,
    required this.bar,
    required this.body,
    this.headerListenable,
    this.headerBuilder,
    this.foot,
    this.footHidden = false,
    this.footInset = 0,
    this.footActions,
    this.backgroundColor,
    this.resizeToAvoidBottomInset,
    this.barResetKey,
    this.showTopButton = true,
  });

  final PreferredSizeWidget bar;
  final Widget body;

  final Listenable? headerListenable;

  /// Under the bar, which the body then no longer runs under; null for none.
  final Widget? Function(BuildContext context)? headerBuilder;
  final Widget? foot;

  /// Takes [foot] out of sight without moving the body in the tree.
  final bool footHidden;

  final double footInset;

  final Widget? footActions;
  final Color? backgroundColor;
  final bool? resizeToAvoidBottomInset;

  /// Changes when the page under the bar is swapped (e.g. tab switch):
  /// a scroll-away bar returns to sight for the new page.
  final Object? barResetKey;

  /// False hides the floating back-to-top button (swipe feed:
  /// paging, not a long list, the button is useless there).
  final bool showTopButton;

  static final _noChange = Listenable.merge(const []);

  @override
  Widget build(BuildContext context) {
    final surface = ScaffoldSurface.of(context);
    final isCompact = surface.isCompact;
    final bottomInset = BottomInsetScope.of(context);
    // A detent sheet fills the height its detent gives it and clips its own
    // corners; any other bottom sheet sizes to its content and brings both.
    final hugsContent = isCompact && !SheetOverhangScope.fillsDetentOf(context);
    // The page's bar floats over its body, which finds the bar's height in
    // its MediaQuery top padding.
    final barFloats = !isCompact;
    final bodyLayer = SafeArea(
      top: !barFloats,
      bottom: false,
      child: ListenableBuilder(
        listenable: headerListenable ?? _noChange,
        builder: (context, _) {
          final header = headerBuilder?.call(context);
          final hasHeader = header != null;
          final barInset = MediaQuery.paddingOf(context).top;
          final overlap = barFloats
              ? barInset
              : isCompact
              ? sheetAppBarHeight
              : 0.0;
          // A wrapper toggled with the header would remount the body.
          final content = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: hugsContent ? MainAxisSize.min : MainAxisSize.max,
            children: [
              if (hasHeader)
                RepaintBoundary(
                  child: Padding(
                    padding: EdgeInsets.only(top: overlap),
                    child: header,
                  ),
                ),
              Flexible(
                fit: hugsContent ? FlexFit.loose : FlexFit.tight,
                // No RepaintBoundary around the body: with the
                // glass capture layers inside, a cached body
                // picture can go stale on tab switches (title
                // and dock update, body keeps the old page until
                // the surface is recreated). Cards keep their
                // own boundaries, so scroll repaint stays local.
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: hasHeader,
                  child: FloatingBarScope(
                    inset: hasHeader ? 0 : overlap,
                    child: body,
                  ),
                ),
              ),
            ],
          );
          return TopInsetScope(
            inset: hasHeader ? 0 : TopInsetScope.of(context),
            child: FloatingBarScope(
              inset: overlap,
              child: overlap > 0
                  ? _FocusClearOfBar(inset: overlap, child: content)
                  : content,
            ),
          );
        },
      ),
    );
    final foot = this.foot;
    final content = foot != null
        ? BottomInsetScope(inset: bottomInset + footInset, child: bodyLayer)
        : bodyLayer;
    if (!isCompact) {
      return _ScaffoldFrame(
        bar: bar,
        barResetKey: barResetKey,
        showTopButton: showTopButton,
        resizeToAvoidBottomInset: resizeToAvoidBottomInset,
        backgroundColor: backgroundColor,
        // No body-wide repaint boundary (see bodyLayer):
        // a stale cached picture here froze tab content.
        body: foot == null
            ? content
            : Stack(
                fit: StackFit.expand,
                children: [
                  content,
                  if (!footHidden)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: RepaintBoundary(
                        child: BarItemPresence.foot(child: foot),
                      ),
                    ),
                ],
              ),
      );
    }
    final sheetBody = FloatingHeaderBody(
      backgroundColor:
          backgroundColor ?? SurfaceLevel.page.colorOf(context.colorScheme),
      header: SheetToolBar(appBar: bar, dragHandle: surface.hasDragHandle),
      footer: foot == null || footHidden
          ? null
          : BarItemPresence.foot(child: foot),
      body: content,
    );
    final footActions = this.footActions;
    final footed = footActions != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                fit: hugsContent ? FlexFit.loose : FlexFit.tight,
                child: sheetBody,
              ),
              footActions,
            ],
          )
        : sheetBody;
    if (!hugsContent) {
      return _ScaffoldFrame(
        resizeToAvoidBottomInset: resizeToAvoidBottomInset,
        backgroundColor: backgroundColor,
        body: footed,
      );
    }
    final hugging = Column(
      mainAxisSize: MainAxisSize.min,
      children: [Flexible(child: footed)],
    );
    return surface.hasDragHandle
        ? ClipRSuperellipse(
            borderRadius: bottomSheetRadiusOf(context),
            child: hugging,
          )
        : hugging;
  }
}

/// The bar a [PrismScaffold] lays out: what [builder] draws, floating over a
/// page and clear of the window's controls, above a loading line.
class ScaffoldBar extends StatelessWidget implements PreferredSizeWidget {
  const ScaffoldBar({
    super.key,
    required this.isCompact,
    required this.listenable,
    required this.builder,
    required this.loading,
    this.backgroundColor,
  });

  final bool isCompact;

  final Listenable listenable;
  final WidgetBuilder builder;
  final ValueListenable<bool> loading;
  final Color? backgroundColor;

  @override
  Size get preferredSize =>
      Size.fromHeight(isCompact ? sheetToolbarHeight : pageToolbarHeight);

  Widget _floating(BuildContext context, Widget bar) {
    // 顶部景深淡入层（用户定版）：最上面也有淡入效果，
    // 标题/搜索/翻译等图标直接加载在这个效果上面
    // （FloatingHeader 的 child 在渐隐 scrim 之上绘制）。
    // scrim 从顶栏中段开始渐隐、向下 overhang 段完全
    // 透明，滚动内容在顶栏下景深滑过、不硬切；顶部
    // alpha 0.92 保标题可读，不与列表文字重叠成糊。
    return FloatingHeader(
      backgroundColor:
          backgroundColor ?? SurfaceLevel.page.colorOf(context.colorScheme),
      fadeStart: 0.45,
      alpha: 0.92,
      overhang: MediaQuery.sizeOf(context).height < 480 ? 20 : 40,
      child: _WindowControlsClearance(child: bar),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.bottomCenter,
      clipBehavior: Clip.none,
      children: [
        ListenableBuilder(
          listenable: listenable,
          builder: (context, _) {
            final bar = builder(context);
            return isCompact ? bar : _floating(context, bar);
          },
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: -LoadingBar.extent,
          height: LoadingBar.extent,
          child: ValueListenableBuilder(
            valueListenable: loading,
            builder: (_, value, _) => LoadingBar(active: value),
          ),
        ),
      ],
    );
  }
}

class AppBarClearance extends StatelessWidget {
  const AppBarClearance({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: context.appBarInset),
      child: MediaQuery.removePadding(
        context: context,
        removeTop: true,
        child: FloatingBarScope(inset: 0, child: child),
      ),
    );
  }
}

/// Flutter reveals a focused control against the viewport alone, which runs
/// under a floating bar, so keyboard and remote traversal would park it there.
class _FocusClearOfBar extends StatefulWidget {
  const _FocusClearOfBar({required this.inset, required this.child});

  final double inset;
  final Widget child;

  @override
  State<_FocusClearOfBar> createState() => _FocusClearOfBarState();
}

class _FocusClearOfBarState extends State<_FocusClearOfBar> {
  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_handleFocusChange);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_handleFocusChange);
    super.dispose();
  }

  void _handleFocusChange() {
    final manager = FocusManager.instance;
    final focused = manager.primaryFocus?.context;
    if (manager.highlightMode != FocusHighlightMode.traditional ||
        focused == null ||
        focused.findAncestorStateOfType<_FocusClearOfBarState>() != this) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(focused));
  }

  void _reveal(BuildContext focused) {
    if (!mounted || !focused.mounted) {
      return;
    }
    var scrollable = Scrollable.maybeOf(focused);
    while (scrollable != null && scrollable.position.axis != Axis.vertical) {
      scrollable = Scrollable.maybeOf(scrollable.context);
    }
    final body = context.findRenderObject();
    final target = focused.findRenderObject();
    final viewport = scrollable?.context.findRenderObject();
    if (scrollable == null ||
        body is! RenderBox ||
        target is! RenderBox ||
        viewport is! RenderBox) {
      return;
    }
    final barBottom = body.localToGlobal(Offset.zero).dy + widget.inset;
    final covered = barBottom - target.localToGlobal(Offset.zero).dy;
    if (covered <= 0 || viewport.localToGlobal(Offset.zero).dy >= barBottom) {
      return;
    }
    final position = scrollable.position;
    final delta = axisDirectionIsReversed(position.axisDirection)
        ? covered
        : -covered;
    position.jumpTo(
      (position.pixels + delta).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// An app bar action from [IconButtonData], standing in a spinner while the
/// action runs.
class AppBarActionButton extends StatelessWidget {
  const AppBarActionButton({super.key, required this.data, this.icon});

  final IconButtonData data;

  /// Stands in for the glyph of [data].
  final Widget? icon;

  Widget _button(BuildContext context, VoidCallback? onPressed) {
    final colorScheme = context.colorScheme;
    return IconButton(
      tooltip: data.tooltip,
      isSelected: data.isSelected,
      style: data.isSelected == true
          ? ButtonStyle.from(
              backgroundColor: TonalButtonTheme.glassOf(context)
                  ? null
                  : colorScheme.primary,
              foregroundColor: colorScheme.onPrimary,
            )
          : null,
      onPressed: data.isLoading ? null : onPressed,
      icon: data.isLoading
          ? ActivityIndicator(size: TonalButtonSize.bar.icon)
          : BarItemGlyph(child: icon ?? GlyphIcon(data.resolveGlyph())),
    );
  }

  @override
  Widget build(BuildContext context) {
    final menuItems = data.menuItems;
    if (menuItems == null) {
      return _button(context, data.onPressed);
    }
    return PopupAnchor(
      targetBuilder: (open) => _button(context, open),
      popupBuilder: (_) => PopupMenu(items: menuItems()),
    );
  }
}

const double appBarActionSpace = 4;

const double barButtonGap = 8;
const double _iconButtonTapPadding = 4;

/// Where a filled button sits from the app bar edge, leading included: the
/// bar's layout margin. On a phone iOS 27 sets it to the list's inner inset at
/// every width; a desktop sheet keeps the compact margin.
double appBarActionInset(BuildContext context, bool compact) {
  if (!compact) return ListInsets.wide.leading;
  return ViewScope.isMobileOf(context)
      ? ListInsets.of(context).leading
      : ListInsets.compact.leading;
}

double _iconActionInset(bool isMobileView) => isMobileView ? 4 : 8;

double appBarLeadingWidth(BuildContext context, bool compact) =>
    TonalButtonSize.bar.button + appBarActionInset(context, compact) * 2;

/// A phone view or a sheet: an iOS compact width.
bool isCompactBar(BuildContext context, bool isMobileView) {
  final sheet = SheetProvider.of(context)?.type;
  return isMobileView || (sheet != null && sheet != SheetType.page);
}

enum AppBarActionEdge {
  icon,
  container;

  double spaceOf(BuildContext context, bool isMobileView) => switch (this) {
    icon => _iconActionInset(isMobileView) - _tapPaddingOf(context),
    container => appBarActionInset(
      context,
      isCompactBar(context, isMobileView),
    ),
  };

  double get gap => switch (this) {
    icon => appBarActionSpace,
    container => barButtonGap,
  };
}

/// Only the touch platforms ask for the 48 dp target that pads the container out.
double _tapPaddingOf(BuildContext context) =>
    Theme.of(context).tapTargetSize == TapTargetSize.padded
    ? _iconButtonTapPadding
    : 0;

List<Widget> genActions(
  List<Widget> actions, {
  required AppBarActionEdge edge,
}) {
  return <Widget>[
    ...separatedBy(actions, SizedBox(width: edge.gap)),
    ActionEdgeGap(edge),
  ];
}

class ActionEdgeGap extends StatelessWidget {
  const ActionEdgeGap(this.edge, {super.key});

  final AppBarActionEdge edge;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: edge.spaceOf(context, ViewScope.isMobileOf(context)),
    );
  }
}

/// The surface a page or a sheet lays out on, with [bar] over the top of
/// [body], which runs under it with the bar's height as its top padding.
class _ScaffoldFrame extends StatefulWidget {
  const _ScaffoldFrame({
    this.bar,
    this.barResetKey,
    this.showTopButton = true,
    required this.resizeToAvoidBottomInset,
    required this.backgroundColor,
    required this.body,
  });

  final PreferredSizeWidget? bar;
  final Object? barResetKey;

  /// False hides the floating back-to-top button (swipe feed:
  /// paging, not a long list, the button is useless there).
  final bool showTopButton;
  final bool? resizeToAvoidBottomInset;
  final Color? backgroundColor;
  final Widget body;

  @override
  State<_ScaffoldFrame> createState() => _ScaffoldFrameState();
}

class _ScaffoldFrameState extends State<_ScaffoldFrame> {
  /// Scroll depth past the top (0 = at top). The bar itself is
  /// compact and always stays visible (user correction: show the
  /// top as small as possible, do not cut it away entirely).
  final _barOffset = ValueNotifier<double>(0);

  /// True once scrolled well down with the bar fully away:
  /// a floating back-to-top button appears (user request).
  final _showTopButton = ValueNotifier<bool>(false);
  ScrollPosition? _position;

  @override
  void didUpdateWidget(_ScaffoldFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.barResetKey != widget.barResetKey) {
      _barOffset.value = 0;
      // 切下面界面重新识别置顶按钮需不需要显示：
      // 新页未滚动前先隐藏，等新页自身滚动事件判定，
      // 防上一页置顶按钮残留到刷项目/设置等页。
      _showTopButton.value = false;
      _position = null;
    }
    if (!widget.showTopButton) _showTopButton.value = false;
  }

  @override
  void dispose() {
    _barOffset.dispose();
    _showTopButton.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification n, double barHeight) {
    // Only the page's own scrollable drives the bar: nested lists
    // (waterfall columns, inner panes) sit at pixels 0 and would
    // reset/flip the bar every frame — the flicker seen on device.
    if (barHeight <= 0 || n.depth != 0 || n.metrics.axis != Axis.vertical) {
      return false;
    }
    if (n.metrics.pixels <= 0) {
      _barOffset.value = 0;
      _showTopButton.value = false;
      return false;
    }
    final ctx = n.context;
    if (ctx != null) _position = Scrollable.maybeOf(ctx)?.position;
    _barOffset.value = n.metrics.pixels.clamp(0.0, barHeight);
    // Header (search etc.) off screen => button stays visible
    // the whole time, not only after scrolling very deep.
    _showTopButton.value = widget.showTopButton && n.metrics.pixels > barHeight;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final resize = widget.resizeToAvoidBottomInset ?? true;
    final bar = widget.bar;
    final barHeight = bar == null
        ? 0.0
        : mediaQuery.padding.top +
              (bar.preferredSize.height == pageToolbarHeight
                  ? pageToolbarHeightFor(mediaQuery.size.height)
                  : bar.preferredSize.height);
    var bodyData = mediaQuery.removePadding(removeTop: bar != null);
    if (resize) {
      bodyData = bodyData.removeViewInsets(removeBottom: true);
    }
    if (bar != null) {
      bodyData = bodyData.copyWith(
        padding: bodyData.padding.copyWith(top: barHeight),
      );
    }
    return Surface(
      color:
          widget.backgroundColor ?? Theme.of(context).scaffoldBackgroundColor,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            right: 0,
            bottom: resize ? mediaQuery.viewInsets.bottom : 0,
            child: Align(
              alignment: Alignment.topLeft,
              child: MediaQuery(
                data: bodyData,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (n) => _onScroll(n, barHeight),
                  child: widget.body,
                ),
              ),
            ),
          ),
          // 顶部淡入层全界面同一套（主页/应用库统一）：
          // 仅真有顶栏时绘制，横屏零高隐藏栏不再留一层
          // 淡入遮挡内容；三段渐变消硬边。
          if (bar != null && bar.preferredSize.height > 0)
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              height: barHeight + 40,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0, 0.55, 0.8, 1],
                      colors: [
                        Theme.of(
                          context,
                        ).scaffoldBackgroundColor.withValues(alpha: 0.92),
                        Theme.of(
                          context,
                        ).scaffoldBackgroundColor.withValues(alpha: 0.72),
                        Theme.of(
                          context,
                        ).scaffoldBackgroundColor.withValues(alpha: 0.25),
                        Theme.of(
                          context,
                        ).scaffoldBackgroundColor.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (bar != null)
            Positioned(
              left: 0,
              top: 0,
              right: 0,
              // Top bar is compact at rest and stays that size:
              // no shrink-on-scroll animation (user correction).
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: barHeight),
                child: MediaQuery(
                  data: mediaQuery.removePadding(removeBottom: true),
                  child: bar,
                ),
              ),
            ),
          Positioned(
            // 横屏右页行尾有更新/分享/隐藏三钮，回顶钮右移
            // 避开隐藏图标（真机横屏圈出遮挡）；竖屏原位。
            right: mediaQuery.size.width > mediaQuery.size.height ? 76 : 16,
            bottom: mediaQuery.size.width > mediaQuery.size.height ? 24 : 96,
            child: ValueListenableBuilder<bool>(
              valueListenable: _showTopButton,
              builder: (context, show, _) => AnimatedOpacity(
                opacity: widget.showTopButton && show ? 1 : 0,
                duration: const Duration(milliseconds: 200),
                child: IgnorePointer(
                  ignoring: !widget.showTopButton || !show,
                  child: Semantics(
                    button: true,
                    label: '回到顶部',
                    child: GestureDetector(
                      onTap: () {
                        if (_position case final pos?
                            when pos.hasPixels &&
                                pos.context.storageContext.mounted)
                          pos.animateTo(
                            0,
                            duration: const Duration(milliseconds: 450),
                            curve: Curves.easeOutCubic,
                          );
                        _barOffset.value = 0;
                        _showTopButton.value = false;
                      },
                      child: LiquidGlass(
                        style: LiquidGlassStyle.regular(
                          Theme.of(context).colorScheme,
                        ),
                        borderRadius: BorderRadius.circular(28),
                        child: Padding(
                          padding: EdgeInsets.all(14),
                          child: Transform.rotate(
                            angle: 3.14159,
                            child: GlyphIcon(Glyphs.chevronDown),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A page's or a sheet's bar: the toolbar Material 3's app bar lays out, on
/// no surface of its own. Below the top padding it is [toolbarHeight] tall,
/// a page's bar by default.
class AppBar extends StatelessWidget {
  const AppBar({
    super.key,
    this.leading,
    this.title,
    this.actions = const [],
    this.centerTitle = false,
    this.titleSpacing,
    this.toolbarHeight,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.clipBehavior = Clip.hardEdge,
  });

  static const _maxTitleTextScale = 1.34;

  final Widget? leading;
  final Widget? title;
  final List<Widget> actions;
  final bool centerTitle;
  final double? titleSpacing;
  final double? toolbarHeight;
  final TextStyle? titleTextStyle;

  /// The status bar over the bar; by default the one that reads on the
  /// page's surface.
  final SystemUiOverlayStyle? systemOverlayStyle;
  final Clip clipBehavior;

  static SystemUiOverlayStyle _overlayStyleOn(Color color) {
    final luminance = color.computeLuminance();
    final style = (luminance + 0.05) * (luminance + 0.05) > 0.15
        ? SystemUiOverlayStyle.dark
        : SystemUiOverlayStyle.light;
    return SystemUiOverlayStyle(
      statusBarColor: const Color(0x00000000),
      statusBarBrightness: style.statusBarBrightness,
      statusBarIconBrightness: style.statusBarIconBrightness,
      systemStatusBarContrastEnforced: style.systemStatusBarContrastEnforced,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final compact = isCompactBar(context, ViewScope.isMobileOf(context));
    final leading = this.leading;
    Widget? title = this.title;
    if (title != null) {
      title = MediaQuery.withClampedTextScaling(
        maxScaleFactor: _maxTitleTextScale,
        child: DefaultTextStyle(
          style:
              titleTextStyle ??
              AppTextStyle.title3
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
          softWrap: true,
          child: Semantics(
            namesRoute: switch (defaultTargetPlatform) {
              TargetPlatform.iOS || TargetPlatform.macOS => null,
              _ => true,
            },
            header: true,
            child: _AppBarTitleBox(child: title),
          ),
        ),
      );
    }
    final toolbar = NavigationToolbar(
      leading: leading == null
          ? null
          : ConstrainedBox(
              constraints: BoxConstraints.tightFor(
                width: appBarLeadingWidth(context, compact),
              ),
              child: leading,
            ),
      middle: title,
      trailing: actions.isEmpty
          ? null
          : IconTheme.merge(
              data: IconThemeData(
                color: colorScheme.onSurfaceVariant,
                size: 24,
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: actions),
            ),
      centerMiddle: centerTitle,
      middleSpacing: titleSpacing ?? NavigationToolbar.kMiddleSpacing,
    );
    return Semantics(
      container: true,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemOverlayStyle ?? _overlayStyleOn(colorScheme.surface),
        // The ink of a control in the bar, which would fall under the
        // header's fade on the page's own surface.
        child: Surface.transparent(
          child: Semantics(
            explicitChildNodes: true,
            child: Align(
              alignment: Alignment.topCenter,
              child: SafeArea(
                bottom: false,
                child: ClipRect(
                  clipBehavior: clipBehavior,
                  child: CustomSingleChildLayout(
                    delegate: _ToolbarLayout(
                      toolbarHeight ??
                          pageToolbarHeightFor(
                            MediaQuery.sizeOf(context).height,
                          ),
                    ),
                    child: IconTheme.merge(
                      data: IconThemeData(
                        color: colorScheme.onSurface,
                        size: 24,
                      ),
                      child: DefaultTextStyle(
                        style: AppTextStyle.subheadline
                            .of(context)
                            .copyWith(color: colorScheme.onSurface),
                        child: toolbar,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lays the toolbar out at the foot of a bar that may be cut short.
class _ToolbarLayout extends SingleChildLayoutDelegate {
  const _ToolbarLayout(this.toolbarHeight);

  final double toolbarHeight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.tighten(height: toolbarHeight);

  @override
  Size getSize(BoxConstraints constraints) =>
      Size(constraints.maxWidth, toolbarHeight);

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(0, size.height - childSize.height);

  @override
  bool shouldRelayout(_ToolbarLayout oldDelegate) =>
      toolbarHeight != oldDelegate.toolbarHeight;
}

/// Centres the title in its slot without capping its height.
class _AppBarTitleBox extends SingleChildRenderObjectWidget {
  const _AppBarTitleBox({required Widget super.child});

  @override
  _RenderAppBarTitleBox createRenderObject(BuildContext context) =>
      _RenderAppBarTitleBox(textDirection: Directionality.of(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderAppBarTitleBox renderObject,
  ) {
    renderObject.textDirection = Directionality.of(context);
  }
}

class _RenderAppBarTitleBox extends RenderAligningShiftedBox {
  _RenderAppBarTitleBox({super.textDirection})
    : super(alignment: Alignment.center);

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = constraints.copyWith(maxHeight: double.infinity);
    return constraints.constrain(child!.getDryLayout(inner));
  }

  @override
  double? computeDryBaseline(
    covariant BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final inner = constraints.copyWith(maxHeight: double.infinity);
    final child = this.child;
    if (child == null) {
      return null;
    }
    final result = child.getDryBaseline(inner, baseline);
    if (result == null) {
      return null;
    }
    final childSize = child.getDryLayout(inner);
    return result +
        resolvedAlignment
            .alongOffset(getDryLayout(constraints) - childSize as Offset)
            .dy;
  }

  @override
  void performLayout() {
    child!.layout(
      constraints.copyWith(maxHeight: double.infinity),
      parentUsesSize: true,
    );
    size = constraints.constrain(child!.size);
    alignChild();
  }
}

class _WindowControlsClearance extends StatelessWidget {
  const _WindowControlsClearance({required this.child});

  final Widget child;

  static bool _fillsWindow(BuildContext context) {
    final route = ModalRoute.of(context);
    return route != null &&
        route.opaque &&
        !route.isFirst &&
        route.navigator == Navigator.maybeOf(context, rootNavigator: true);
  }

  @override
  Widget build(BuildContext context) {
    final controls = ViewScope.windowControlsOf(context);
    if (controls.isEmpty || !_fillsWindow(context)) {
      return child;
    }
    final mediaQuery = MediaQuery.of(context);
    final padding = mediaQuery.padding;
    return MediaQuery(
      data: mediaQuery.copyWith(
        padding: padding.copyWith(left: math.max(padding.left, controls.width)),
      ),
      child: child,
    );
  }
}

Iterable<Widget> separatedBy(Iterable<Widget> items, Widget separator) sync* {
  final iterator = items.iterator;
  if (!iterator.moveNext()) {
    return;
  }
  yield iterator.current;
  while (iterator.moveNext()) {
    yield separator;
    yield iterator.current;
  }
}
