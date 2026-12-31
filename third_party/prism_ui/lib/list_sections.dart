part of 'list.dart';

class _LeadSection extends InheritedWidget {
  _LeadSection({required this.lead, required super.child})
    : super(key: child.key == null ? null : ValueKey(child.key));

  final bool lead;

  static bool? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LeadSection>()?.lead;

  @override
  bool updateShouldNotify(_LeadSection oldWidget) => oldWidget.lead != lead;
}

List<Widget> _leading(List<Widget> children, {bool lead = true}) => [
  for (final (index, child) in children.indexed)
    _LeadSection(lead: lead && index == 0, child: child),
];

class SectionsView extends StatelessWidget {
  const SectionsView({
    super.key,
    this.banner,
    required List<Widget> this.children,
    this.bottom = 16,
    this.shrinkWrap = false,
    this.controller,
  }) : itemCount = null,
       itemBuilder = null;

  const SectionsView.builder({
    super.key,
    required int this.itemCount,
    required IndexedWidgetBuilder this.itemBuilder,
    this.bottom = 16,
    this.controller,
  }) : banner = null,
       children = null,
       shrinkWrap = false;

  final Widget? banner;
  final List<Widget>? children;
  final int? itemCount;
  final IndexedWidgetBuilder? itemBuilder;

  final double bottom;
  final bool shrinkWrap;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    // 横屏/平板限宽居中：设置等分组列表不横贯全宽拉长行，
    // 分组层级与行内间距保持竖屏密度。
    final width = MediaQuery.sizeOf(context).width;
    final side = width > 840 ? (width - 720) / 2 : context.listInsets.margin;
    final padding = EdgeInsets.fromLTRB(
      side,
      math.max(context.contentTopPadding, context.appBarInset + 8),
      side,
      bottom + context.bottomInset,
    );
    if (itemBuilder case final itemBuilder?) {
      return PrismListView(
        controller: controller,
        padding: padding,
        itemCount: itemCount!,
        itemBuilder: (context, index) =>
            _LeadSection(lead: index == 0, child: itemBuilder(context, index)),
      );
    }
    // 懒构建 + 小缓存区：旧 ListView(children) 把每个分组
    // 整段建好，设置页一整段几十行全量 build/layout，滚动
    // 时整段重绘。builder 只建可见分组，RepaintBoundary
    // 让每组独立成层、滚动只做合成平移。
    final sections = [?banner, ..._leading(children!)];
    return ListView.builder(
      controller: controller,
      shrinkWrap: shrinkWrap,
      padding: padding,
      scrollCacheExtent: const ScrollCacheExtent.pixels(160),
      itemCount: sections.length,
      itemBuilder: (context, index) => RepaintBoundary(child: sections[index]),
    );
  }
}

/// [SectionsView] as slivers, with [banner] pinned above them.
class SliverSections extends StatelessWidget {
  const SliverSections({
    super.key,
    this.banner,
    required this.slivers,
    this.header,
    this.padded = true,
    this.bottom,
  });

  final Widget? banner;
  final List<Widget> slivers;
  final Widget? header;
  final bool padded;
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final top = math.max(context.contentTopPadding, context.appBarInset + 8);
    final banner = this.banner;
    final side = padded ? context.listInsets.margin : 0.0;
    final insets = EdgeInsets.symmetric(horizontal: side).copyWith(
      top: banner == null ? top : 0,
      bottom: bottom == null ? 0 : bottom! + context.bottomInset,
    );
    final sections = SliverPadding(
      padding: insets,
      sliver: SliverMainAxisGroup(
        slivers: [
          if (header case final header?) SliverToBoxAdapter(child: header),
          ..._leading(slivers),
        ],
      ),
    );
    if (banner == null) {
      return sections;
    }
    return SliverMainAxisGroup(
      slivers: [
        PinnedHeaderSliver(
          child: Padding(
            padding: context.listInsets.page(top: top),
            child: banner,
          ),
        ),
        sections,
      ],
    );
  }
}

/// Sections one widget lays out together, the first of them maybe a page's.
class SectionColumn extends StatelessWidget {
  const SectionColumn({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: _leading(children, lead: _LeadSection.maybeOf(context) ?? true),
  );
}
