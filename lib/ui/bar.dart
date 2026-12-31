// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// PrismScaffold.bar 必须是 PreferredSizeWidget，AppBar 本身不是，
/// 统一用 ScaffoldBar 包一层（页面/ sheet 自动判 compact）。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/swipe_layout.dart' show landscapeTopBarWidthFactor;
import 'common.dart' show GlassContext, GlassLayer;
import 'l10n.dart';

final _noLoading = ValueNotifier<bool>(false);

/// [paneBar] 横屏两页界面：顶栏整块收进左页，个性化/
/// 翻译等按键随标题在左页，右页纯净一整大块显示、
/// 不再被顶栏按键压住（用户定版）。组装厂模式：只用
/// 现成 Align+FractionallySizedBox 收宽，不改组件库
/// ScaffoldBar/FloatingHeader 代码，淡入层口径不变。
/// 竖屏/窄横屏不分两页，顶栏全宽原样。
PreferredSizeWidget prismBar(
  BuildContext context,
  Widget appBar, {
  bool paneBar = false,
  double paneSideSlot = 0,
  bool paneDockOnLeft = true,
  bool hidden = false,
}) {
  // 横屏直接没有最上面顶栏（用户定版）：零高隐藏，
  // 内容贴系统状态栏不错位，个性化/翻译改悬浮按钮。
  if (hidden) return const _HiddenBar();
  final size = MediaQuery.sizeOf(context);
  final factor = paneBar
      ? landscapeTopBarWidthFactor(
          size.width,
          size.height,
          sideSlot: paneSideSlot,
          dockOnLeft: paneDockOnLeft,
        )
      : 1.0;
  return ScaffoldBar(
    isCompact: ScaffoldSurface.of(context).isCompact,
    listenable: Listenable.merge(const []),
    loading: _noLoading,
    builder: (_) => factor >= 1
        ? appBar
        : Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(widthFactor: factor, child: appBar),
          ),
  );
}

class _HiddenBar extends StatelessWidget implements PreferredSizeWidget {
  const _HiddenBar();
  @override
  Size get preferredSize => Size.zero;
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// 返回按钮（悬浮层）：G1 起 TonalButtonTheme(glass: true)
/// 圆形 LiquidGlass 底，G0 真关退实色圆钮（修旧 0 档霜面
/// 漏网）。section 档（36 方/图标 20），外层 44 保留点按区。
class GlassBackButton extends StatelessWidget {
  const GlassBackButton({super.key, this.onPressed, this.tooltip});

  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 44,
      child: Center(
        child: TonalButtonTheme(
          glass: context.glassEnabled(GlassLayer.floating),
          size: TonalButtonSize.section,
          child: AppBarActionButton(
            data: IconButtonData(
              glyph: Glyphs.arrowBack,
              tooltip: tooltip ?? tr('返回', 'Back'),
              onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
            ),
          ),
        ),
      ),
    );
  }
}
