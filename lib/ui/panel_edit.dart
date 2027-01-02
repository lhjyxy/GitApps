// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 板块仪表盘编辑（通用组件）：真实内容预览卡本身长按拖动
/// 排序（拖起放大浮起）、卡右上角圆形减号移除、下方「可
/// 添加」区行右侧加号加回、右上对勾完成、编辑态抖动。
/// 形态照用户视频（FlClash 仪表盘编辑）clean-room 只学
/// 形态不搬代码；底座全用 prism 现成件
/// （SliverPrismReorderableList + SortModeScope/SortableItem
/// + GlassSurface + IconButton/AppBarActionButton），不引
/// 新包、不自绘。选型对比见
/// workspace/research/gitapps/panel-edit-research-2027-01-01.md。
/// 减动画开启时不抖、增删无过渡、拖起不放大。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'bar.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';

/// 一个可编辑板块：[preview] 必须是真实形态预览（同实际
/// 渲染的排版/数据形态），不是纯文字行。
class PanelEditItem {
  const PanelEditItem({
    required this.id,
    required this.name,
    required this.preview,
    this.glyph,
  });

  final String id;
  final String name;
  final WidgetBuilder preview;
  final Glyph? glyph;
}

/// 通用板块编辑页。顺序与显隐即时经 [onChanged] 回报
/// （调用方落盘），对勾/返回只是离开页面，不存在未保存
/// 状态。添加的板块回到已启用区末尾（仪表盘编辑惯例）。
class PanelEditPage extends StatefulWidget {
  const PanelEditPage({
    super.key,
    required this.title,
    required this.items,
    required this.order,
    required this.shown,
    required this.onChanged,
    this.reduceMotion = false,
  });

  final String title;

  /// 全部板块（规范顺序，「可添加」区按此序）。
  final List<PanelEditItem> items;

  /// 初始全序（含已移除板块的位置记录）。
  final List<String> order;

  /// 初始已启用集合。
  final Set<String> shown;

  final void Function(List<String> order, Set<String> shown) onChanged;
  final bool reduceMotion;

  @override
  State<PanelEditPage> createState() => _PanelEditPageState();
}

class _PanelEditPageState extends State<PanelEditPage>
    with SingleTickerProviderStateMixin {
  late List<String> _order;
  late Set<String> _shown;

  /// 最近增删的板块：入场淡入缩放，减动画时不用。
  String? _lastChanged;

  late final AnimationController _jitter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 140),
  );

  @override
  void initState() {
    super.initState();
    final ids = [for (final i in widget.items) i.id];
    _order = [
      ...widget.order.where(ids.contains),
      ...ids.where((id) => !widget.order.contains(id)),
    ];
    _shown = {...widget.shown.where(ids.contains)};
    if (!widget.reduceMotion) _jitter.repeat(reverse: true);
  }

  @override
  void dispose() {
    _jitter.dispose();
    super.dispose();
  }

  PanelEditItem _item(String id) => widget.items.firstWhere((i) => i.id == id);

  List<String> get _visible => [
    for (final id in _order)
      if (_shown.contains(id)) id,
  ];

  List<String> get _addable => [
    for (final i in widget.items)
      if (!_shown.contains(i.id)) i.id,
  ];

  void _emit() => widget.onChanged(List.of(_order), {..._shown});

  void _remove(String id) {
    tapHaptic();
    setState(() {
      _shown.remove(id);
      _lastChanged = id;
    });
    _emit();
  }

  void _add(String id) {
    tapHaptic();
    setState(() {
      _shown.add(id);
      // 加回已启用区末尾：全序里移到最后。
      _order
        ..remove(id)
        ..add(id);
      _lastChanged = id;
    });
    _emit();
  }

  void _reorder(int oldIndex, int newIndex) {
    final visible = _visible;
    if (oldIndex < 0 || oldIndex >= visible.length) return;
    final moved = visible.removeAt(oldIndex);
    visible.insert(newIndex.clamp(0, visible.length), moved);
    setState(() {
      _order = [
        ...visible,
        for (final id in _order)
          if (!_shown.contains(id)) id,
      ];
      _lastChanged = null;
    });
    _emit();
  }

  Widget _entrance(String id, Widget child) {
    if (widget.reduceMotion || id != _lastChanged) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey('entrance-$id-${_shown.contains(id)}'),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      builder: (_, t, child) => Opacity(
        opacity: 0.35 + 0.65 * t,
        child: Transform.scale(scale: 0.94 + 0.06 * t, child: child),
      ),
      child: child,
    );
  }

  Widget _card(BuildContext context, String id, int index) {
    final item = _item(id);
    final scheme = context.colorScheme;
    final card = Stack(
      clipBehavior: Clip.none,
      children: [
        GlassSurface(
          radius: AppCorner.lg,
          color: scheme.surfaceContainer,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (item.glyph != null) ...[
                    GlyphIcon(item.glyph!, size: AppIconSize.sm),
                    const SizedBox(width: AppSpace.sm),
                  ],
                  Expanded(
                    child: Text(
                      item.name,
                      style: AppTextStyle.headline.of(context),
                      maxLines: 2,
                    ),
                  ),
                  const SizedBox(width: 36),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              // 预览只看不点：编辑态点按不触发卡内动作。
              IgnorePointer(child: item.preview(context)),
            ],
          ),
        ),
        Positioned(
          top: -8,
          right: -8,
          child: Semantics(
            button: true,
            label: tr('移除${item.name}', 'Remove ${item.name}'),
            child: IconButton.filled(
              onPressed: () => _remove(id),
              icon: const GlyphIcon(AppGlyphs.minus, size: AppIconSize.md),
              tooltip: tr('移除${item.name}', 'Remove ${item.name}'),
              style: const ButtonStyle(minimumSize: Size.square(36)),
            ),
          ),
        ),
      ],
    );
    final jittered = widget.reduceMotion
        ? card
        : AnimatedBuilder(
            animation: _jitter,
            builder: (_, child) => Transform.rotate(
              angle: (_jitter.value - 0.5) * 0.012 * (index.isEven ? 1 : -1),
              child: child,
            ),
            child: card,
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.md),
      // 透明命中层：预览 IgnorePointer、卡面空白不命中时
      // SortableItem 的 Listener 收不到长按，整卡拖不动。
      child: ColoredBox(
        color: const Color(0x00000000),
        child: _entrance(id, jittered),
      ),
    );
  }

  Widget _addableRow(BuildContext context, String id) {
    final item = _item(id);
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.sm),
      child: _entrance(
        id,
        GlassSurface(
          radius: AppCorner.lg,
          color: scheme.surfaceContainer,
          padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
          child: Row(
            children: [
              if (item.glyph != null) ...[
                GlyphIcon(item.glyph!, size: AppIconSize.sm),
                const SizedBox(width: AppSpace.sm),
              ],
              Expanded(
                child: Text(
                  item.name,
                  style: AppTextStyle.body.of(context),
                  maxLines: 2,
                ),
              ),
              Semantics(
                button: true,
                label: tr('添加${item.name}', 'Add ${item.name}'),
                child: IconButton(
                  onPressed: () => _add(id),
                  icon: const GlyphIcon(AppGlyphs.plus, size: AppIconSize.md),
                  tooltip: tr('添加${item.name}', 'Add ${item.name}'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final addable = _addable;
    return PrismScaffold(
      showTopButton: false,
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: Text(widget.title),
          actions: [
            SizedBox.square(
              dimension: 44,
              child: Center(
                child: TonalButtonTheme(
                  glass: context.glassEnabled(GlassLayer.floating),
                  size: TonalButtonSize.section,
                  child: AppBarActionButton(
                    data: IconButtonData(
                      glyph: Glyphs.check,
                      tooltip: tr('完成', 'Done'),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      body: SortModeScope(
        sorting: true,
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                context.contentTopPadding,
                16,
                0,
              ),
              sliver: SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.md),
                  child: Text(
                    tr(
                      '长按拖动卡片排序，点减号移除',
                      'Long-press and drag cards to reorder, tap minus to remove',
                    ),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverPrismReorderableList(
                itemCount: visible.length,
                onReorderItem: _reorder,
                // 拖起放大浮起；减动画原样。
                proxyDecorator: (child, index, animation) {
                  if (widget.reduceMotion) return child;
                  return AnimatedBuilder(
                    animation: animation,
                    builder: (_, child) => Transform.scale(
                      scale: 1 + 0.04 * animation.value,
                      child: child,
                    ),
                    child: child,
                  );
                },
                itemBuilder: (context, index) {
                  final id = visible[index];
                  return SortableItem(
                    key: ValueKey(id),
                    index: index,
                    child: _card(context, id, index),
                  );
                },
              ),
            ),
            if (addable.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  AppSpace.sm,
                  16,
                  32 + context.bottomInset,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpace.sm),
                        child: Text(
                          tr('可添加', 'Addable'),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(
                                color: context.colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ),
                      for (final id in addable) _addableRow(context, id),
                    ],
                  ),
                ),
              )
            else
              SliverToBoxAdapter(
                child: SizedBox(height: 32 + context.bottomInset),
              ),
          ],
        ),
      ),
    );
  }
}
