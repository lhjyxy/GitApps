// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// PrismScaffold.bar 必须是 PreferredSizeWidget，AppBar 本身不是，
/// 统一用 ScaffoldBar 包一层（页面/ sheet 自动判 compact）。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'l10n.dart';

final _noLoading = ValueNotifier<bool>(false);

ScaffoldBar prismBar(BuildContext context, Widget appBar) {
  return ScaffoldBar(
    isCompact: ScaffoldSurface.of(context).isCompact,
    listenable: Listenable.merge(const []),
    loading: _noLoading,
    builder: (_) => appBar,
  );
}

/// 液态玻璃返回按钮（prism_ui 真接法）：TonalButtonTheme(glass: true)
/// 给图标按钮套圆形 LiquidGlass 底。用库内 section 档（36 方/图标 20）
/// 而非 bar 档（44/24），视觉克制不抢标题；外层 44 居中保留点按区。
/// 箭头用库内 Glyphs.arrowBack。全软件返回按钮统一用此组件；
/// 玻璃档位关时 LiquidGlassScope 自动降级为普通填充。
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
          glass: true,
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
