// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 发现 / 搜索 / 收藏页（3.2 卡片流重新设计）。长列表分页懒加载，
/// 列表项无玻璃采样，滚动不叠动画（流畅硬指标）。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:cupertino_native_better/cupertino_native_better.dart';

import '../engine/api.dart';
import '../engine/link_parse.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/search_logic.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'link_open.dart';
import 'profile.dart';
import 'glyphs.dart';
import 'l10n.dart';

List<String> get _categories => [
  tr('推荐', 'Recommended'),
  tr('热门趋势', 'Trending'),
  tr('最新发布', 'Latest releases'),
  tr('最受欢迎', 'Most popular'),
  tr('开发者旗下产品', 'Developer\'s apps'),
];

/// stale-while-revalidate 的 diff 合并：新数据回来只替换变化的行，
/// 未变行复用旧 Repo 对象（配合 ValueKey 原地更新，不整表重建、
/// 不丢滚动位置）。先框架后填：骨架只用于首次无数据。
List<Repo> mergePreserving(List<Repo> oldItems, List<Repo> fresh) {
  final old = {for (final r in oldItems) r.fullName: r};
  return [
    for (final r in fresh)
      if (old[r.fullName]?.sameContent(r) ?? false) old[r.fullName]! else r,
  ];
}

/// 发现页主体形态（纯判定可单测，与安卓同名同口径）：
/// 隐藏已安装后已加载条目全被过滤（visible 空但 items
/// 非空）是独立空态 allHidden——旧实现落进列表只剩翻页
/// 骨架行永久转圈，或「已加载全部 0 个」，用户无路可走；
/// 现在显示空态并给「继续加载」翻下一页。
enum DiscoverBodyKind { skeleton, error, empty, allHidden, list }

DiscoverBodyKind discoverBodyKind({
  required bool loading,
  required bool hasError,
  required int itemCount,
  required int visibleCount,
}) {
  if (loading && itemCount == 0) return DiscoverBodyKind.skeleton;
  if (hasError && itemCount == 0) return DiscoverBodyKind.error;
  if (itemCount == 0) return DiscoverBodyKind.empty;
  if (visibleCount == 0) return DiscoverBodyKind.allHidden;
  return DiscoverBodyKind.list;
}

const _categoryIds = [
  '',
  'trending',
  'new-releases',
  'most-popular',
  'developer',
];

/// 分类补量排序（后端分类固定约 48 条，search 排序分页持续加载）。
const _categorySorts = ['', 'stars', 'releases', 'stars', ''];

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key, required this.state});

  final AppState state;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  final _scroll = ScrollController();
  bool _refreshing = false;
  int _category = 0;
  int _supplementOffset = 0;
  List<Repo> _items = const [];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  /// 预加载缓存：feed 下一页 / 其他分类，切换与翻页先填缓存再后台更新，
  /// 不整表闪空。_gen 防慢请求回来覆盖已切换的分类（刷新抽动根因之一）。
  final _feedCache = <int, ({List<Repo> items, bool hasMore})>{};
  final _categoryCache = <int, List<Repo>>{};
  final _prefetching = <String>{};
  int _gen = 0;

  bool get _preload => widget.state.settings.preloadEnabled;
  int get _preloadPages => widget.state.settings.preloadPages.clamp(1, 3);

  @override
  void initState() {
    super.initState();
    _category = widget.state.settings.defaultCategory.clamp(0, 4);
    // 主要界面旧缓存先显示：上次的发现首屏立即上屏，
    // 联网拿到新的再原地替换；断网就一直显示旧的。
    final cached = widget.state.discoverCache[_category];
    if (cached != null && cached.isNotEmpty) {
      _items = cached;
      _loading = false;
      _hasMore = _category != 4;
    }
    // 缓存与预加载结合：落盘旧缓存先灌入内存预加载缓存，
    // 切分类立即命中显示；新鲜度决定要不要后台更新（见 _fetch）。
    for (final e in widget.state.discoverCache.entries) {
      if (e.key != 0 && e.value.isNotEmpty) _categoryCache[e.key] = e.value;
    }
    if (_preload && _items.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) precacheRepoAvatars(context, _items);
      });
    }
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() => _fetch(refresh: false);

  /// 下拉刷新：保留现有列表真重拉，防重复触发。
  /// _refreshing 必须 setState 进出：RefreshScrollView 以 refreshing
  /// 属性判忙，只改字段不重建时属性永远停在 true，刷一次后下拉
  /// 永久失效（库内 _busy 卡死）。
  Future<void> _refresh() async {
    if (_refreshing || _loading) return;
    setState(() => _refreshing = true);
    try {
      await _fetch(refresh: true);
    } finally {
      _refreshing = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _fetch({required bool refresh}) async {
    if (refresh) {
      _feedCache.clear();
      _categoryCache.clear();
    }
    final gen = ++_gen;
    final category = _category;
    // 缓存命中（预加载过）：原地填充立即显示，后台静默更新变化项。
    if (!refresh && category != 0 && _categoryCache.containsKey(category)) {
      setState(() {
        _items = _categoryCache[category]!;
        _hasMore = category != 4;
        _supplementOffset = 0;
        _loading = false;
        _error = null;
      });
      // 缓存仍新鲜（10 分钟内拉过）：直接用，不重复联网后台更新；
      // 过期才后台更新替换，失败保留旧的。
      if (!widget.state.isDiscoverCacheFresh(category)) {
        _revalidateCategory(category, gen);
      }
      _prefetch();
      return;
    }
    // 切分类时内存缓存未命中：先填落盘旧缓存再联网更新，不闪骨架。
    if (!refresh && category != 0 && !_categoryCache.containsKey(category)) {
      final persisted = widget.state.discoverCache[category];
      if (persisted != null && persisted.isNotEmpty) {
        setState(() {
          _items = persisted;
          _hasMore = category != 4;
          _supplementOffset = 0;
          _loading = false;
          _error = null;
        });
      }
    }
    if (!refresh && _items.isEmpty) {
      // 骨架屏只用于首次无数据；已有列表时保留框架与滚动位置，
      // 新数据回来 diff 原地更新（stale-while-revalidate）。
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      if (category == 0) {
        final result = await withLoadFailureGrace(
          () => Api.instance.feed(1),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => mounted && gen == _gen,
        );
        widget.state.saveDiscoverCache(category, result.items);
        if (!mounted || gen != _gen) return;
        setState(() {
          _items = mergePreserving(_items, result.items);
          _page = 1;
          _hasMore = result.hasMore;
          _loading = false;
        });
      } else if (category == 4) {
        // 开发者旗下产品：lhjyxy 全部仓库直达（特殊优化）。
        final items = await withLoadFailureGrace(
          () => Api.instance.ownerRepos('lhjyxy'),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => mounted && gen == _gen,
        );
        widget.state.saveDiscoverCache(category, items);
        if (!mounted || gen != _gen) return;
        _categoryCache[category] = items;
        setState(() {
          _items = mergePreserving(_items, items);
          _hasMore = false;
          _supplementOffset = 0;
          _loading = false;
        });
      } else {
        final items = await withLoadFailureGrace(
          () => Api.instance.category(_categoryIds[category]),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => mounted && gen == _gen,
        );
        widget.state.saveDiscoverCache(category, items);
        if (!mounted || gen != _gen) return;
        _categoryCache[category] = items;
        setState(() {
          _items = mergePreserving(_items, items);
          _hasMore = true;
          _supplementOffset = 0;
          _loading = false;
        });
      }
      if (mounted) precacheRepoAvatars(context, _items);
      _prefetch();
    } on ApiException catch (e) {
      if (!mounted || gen != _gen) return;
      if (_items.isNotEmpty) {
        // 已有旧缓存/现有内容：联网失败保留显示，只提示不闪空。
        setState(() => _loading = false);
        showBanner(context, e.message, error: true);
      } else {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  /// 后台更新已显示的缓存分类；回来时若已切走则丢弃，只更新变化项。
  Future<void> _revalidateCategory(int category, int gen) async {
    try {
      final items = category == 4
          ? await Api.instance.ownerRepos('lhjyxy')
          : await Api.instance.category(_categoryIds[category]);
      _categoryCache[category] = items;
      widget.state.saveDiscoverCache(category, items);
      if (!mounted || gen != _gen || _category != category) return;
      setState(() => _items = mergePreserving(_items, items));
      precacheRepoAvatars(context, items);
    } on ApiException {
      // 缓存已在显示，后台更新失败静默，下次刷新再试。
    }
  }

  /// 预加载与缓存结合：feed 后续页 + 其他分类 + 头像预热。
  /// 分类按「无缓存先补、最旧先刷新」排序，新鲜缓存跳过不占名额；
  /// 拉到的新数据回写落盘缓存，断网/重启先显示旧的、联网换新的。
  /// 设置开关/页数真控制，顺序拉取不并发轰炸后端；失败静默。
  Future<void> _prefetch() async {
    if (!_preload || !mounted) return;
    final gen = _gen;
    final pages = _preloadPages;
    if (_category == 0 && _hasMore) {
      for (var i = 1; i <= pages; i++) {
        final page = _page + i;
        final key = 'feed$page';
        if (_feedCache.containsKey(page) || !_prefetching.add(key)) continue;
        try {
          final result = await Api.instance.feed(page);
          _feedCache[page] = result;
          // 预加载到的后续页并入落盘缓存（封顶 30）：重启/断网
          // 首页不止第一屏，滚下去也有旧内容先显示。
          if (_category == 0) {
            widget.state.saveDiscoverCache(0, [..._items, ...result.items]);
          }
          if (mounted) precacheRepoAvatars(context, result.items);
          if (!result.hasMore) break;
        } on ApiException {
          break;
        } finally {
          _prefetching.remove(key);
        }
        if (!mounted || !_preload || gen != _gen) return;
      }
    }
    var loaded = 0;
    for (final c in widget.state.preloadCategoryOrder(
      _category,
      categoryCount: _categories.length,
    )) {
      if (loaded >= pages) break;
      if (widget.state.isDiscoverCacheFresh(c)) {
        // 新鲜缓存不重复拉，只预热头像（读盘回填内存）。
        final items = _categoryCache[c] ?? widget.state.discoverCache[c];
        if (items != null && mounted) {
          precacheRepoAvatars(context, items.take(12));
        }
        continue;
      }
      final key = 'cat$c';
      if (!_prefetching.add(key)) continue;
      loaded++;
      try {
        final items = c == 0
            ? (await Api.instance.feed(1)).items
            : c == 4
            ? await Api.instance.ownerRepos('lhjyxy')
            : await Api.instance.category(_categoryIds[c]);
        if (c != 0) _categoryCache[c] = items;
        widget.state.saveDiscoverCache(c, items);
        if (mounted) precacheRepoAvatars(context, items.take(12));
      } on ApiException {
        // 静默：旧缓存继续显示，下次预加载再补。
      } finally {
        _prefetching.remove(key);
      }
      if (!mounted || !_preload || gen != _gen) return;
    }
  }

  /// 追加一页并按 fullName 去重（后端 rotation 可能跨页重叠，
  /// 重复 ValueKey 会让列表构建异常、看起来像滑几下就没了）。
  List<Repo> _appendUnique(List<Repo> next) {
    final seen = _items.map((r) => r.fullName).toSet();
    return [..._items, ...next.where((r) => seen.add(r.fullName))];
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _loading) return;
    final category = _category;
    final gen = _gen;
    if (category != 0) {
      _loadingMore = true;
      try {
        final result = await withLoadFailureGrace(
          () => Api.instance.sortedSearch(
            _categorySorts[category],
            _supplementOffset,
          ),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => mounted && category == _category && gen == _gen,
        );
        // 翻页途中切了分类/刷新：旧结果丢弃不串页。
        if (!mounted || category != _category || gen != _gen) return;
        setState(() {
          _items = _appendUnique(result.items);
          _supplementOffset += result.items.length;
          _hasMore =
              result.items.isNotEmpty &&
              (result.total == 0 || _supplementOffset < result.total);
        });
        // 翻页新内容回写缓存（封顶 30），与预加载同一口径。
        _categoryCache[category] = _items;
        widget.state.saveDiscoverCache(category, _items);
        precacheRepoAvatars(context, result.items);
      } on ApiException catch (e) {
        if (mounted) showBanner(context, e.message, error: true);
      } finally {
        _loadingMore = false;
      }
      return;
    }
    // 预加载缓存命中：同步填入，不等网络、不闪加载圈。
    final cached = _feedCache.remove(_page + 1);
    if (cached != null) {
      setState(() {
        _items = _appendUnique(cached.items);
        _page += 1;
        _hasMore = cached.hasMore;
      });
      widget.state.saveDiscoverCache(0, _items);
      _prefetch();
      return;
    }
    _loadingMore = true;
    try {
      final result = await withLoadFailureGrace(
        () => Api.instance.feed(_page + 1),
        wait: Duration(
          seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
        ),
        shouldContinue: () => mounted && category == _category && gen == _gen,
      );
      if (!mounted || category != _category || gen != _gen) return;
      setState(() {
        _items = _appendUnique(result.items);
        _page += 1;
        _hasMore = result.hasMore;
      });
      widget.state.saveDiscoverCache(0, _items);
      precacheRepoAvatars(context, result.items);
      _prefetch();
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } finally {
      _loadingMore = false;
    }
  }

  /// 排序方式小列表菜单项（选中打勾），功能与原分类一致。
  /// 打开方式走组件真接法 PopupAnchor（见下方按钮处）：菜单从按钮
  /// 本身形变长出、按住滑动到选项松手即选中、关闭时缩回按钮，
  /// 与演示「选择列表」一致；不要再手动推 AnchoredPopupRoute +
  /// 零尺寸锚点，那样只有一团模糊玻璃浮在按钮下方、没有形变来源。
  List<PopupMenuItem> _sortMenuItems() => [
    for (var i = 0; i < _categories.length; i++)
      PopupMenuItem(
        label: _categories[i],
        checked: _category == i,
        onPressed: () {
          if (_category == i) return;
          setState(() => _category = i);
          _load();
        },
      ),
  ];

  /// 主页搜索与搜索页统一（按搜索页逻辑）：主页搜索框只是入口，
  /// 点按直达同一个 SearchPage 并自动聚焦——输入防抖自动搜、
  /// 热门/最近、筛选、排序、链接识别全走搜索页那一套，
  /// 主页不再单独打字、回车提交、另开一套逻辑。
  void _openSearch() {
    tapHaptic();
    openSearchPage(context, widget.state, autofocus: true);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, context.contentTopPadding, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('发现开源应用', 'Discover open source applications'),
                style: AppTextStyle.title1.of(context),
              ),
              Text(
                tr(
                  '来自 GitHub 的最新发布与热门项目',
                  'The latest releases and popular projects from GitHub',
                ),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (widget.state.settings.showHomeSearchBox)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            // 与搜索页同一行版式：同一提示词 + 同一链接按钮；
            // 搜索框本身只作入口（AbsorbPointer 不在主页打字），
            // 点按进统一搜索页，逻辑与标签栏搜索完全一致。
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    button: true,
                    label: tr('打开搜索', 'Open search'),
                    onTap: _openSearch,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _openSearch,
                      child: AbsorbPointer(
                        child: SearchField(
                          hintText: tr(
                            '搜索 GitHub 应用，如 termux',
                            'Search for GitHub apps like termux',
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                openLinkButton(context, widget.state),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
          child: Row(
            children: [
              // 说明文字在按钮外，只有当前值是液态玻璃胶囊按钮，
              // 小列表从胶囊形变长出、按住滑动松手选中。
              Text(
                tr('排序方式：', 'Sort by:'),
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(width: 6),
              GlassMenuButton(
                label: _categories[_category],
                semanticLabel: tr(
                  '排序方式：${_categories[_category]}，点按切换',
                  'Sort by: ${_categories[_category]}, tap to switch',
                ),
                items: _sortMenuItems,
              ),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<int>(
            valueListenable: widget.state.installedRevision,
            builder: (context, _, _) => _body(context),
          ),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    // 首页隐藏已安装（设置单独开关，默认关）：只过滤显示，
    // 不动已加载数据，关开关立即恢复。
    final visible = widget.state.settings.hideInstalledHome
        ? _items
              .where(
                (r) => !widget.state.installedRepoKeys.contains(
                  r.fullName.toLowerCase(),
                ),
              )
              .toList()
        : _items;
    switch (discoverBodyKind(
      loading: _loading,
      hasError: _error != null,
      itemCount: _items.length,
      visibleCount: visible.length,
    )) {
      case DiscoverBodyKind.skeleton:
        return const SkeletonList();
      case DiscoverBodyKind.error:
        return ErrorState(message: _error!, onRetry: _load);
      case DiscoverBodyKind.empty:
        return EmptyState(
          glyph: AppGlyphs.compass,
          title: tr('暂无内容', 'No content yet'),
          subtitle: tr(
            '换个分类看看，或稍后刷新',
            'Change the category to see it, or refresh it later',
          ),
          actionLabel: tr('刷新', 'Refresh'),
          onAction: _load,
        );
      case DiscoverBodyKind.allHidden:
        // 已加载的全是已安装且被隐藏：空态说明 + 继续加载
        // 下一页（没有下一页就给刷新），不留骨架行死转。
        return EmptyState(
          glyph: AppGlyphs.compass,
          title: tr('已加载的都已安装', 'Everything loaded is already installed'),
          subtitle: tr(
            '已按设置隐藏已安装应用；继续加载可看更多未安装的',
            'Installed apps are hidden per your settings; '
                'load more to see others',
          ),
          actionLabel: _hasMore ? tr('继续加载', 'Load more') : tr('刷新', 'Refresh'),
          onAction: _hasMore ? _loadMore : _load,
        );
      case DiscoverBodyKind.list:
        break;
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.pixels >
            notification.metrics.maxScrollExtent - 1600) {
          _loadMore();
        }
        return false;
      },
      child: RefreshScrollView(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
        semanticChildCount: visible.length,
        label: tr('下拉刷新', 'Pull to refresh'),
        refreshingLabel: tr('刷新中', 'Refreshing'),
        refreshing: _refreshing,
        onRefresh: _refresh,
        sliver: SliverList.builder(
          itemCount: visible.length + (_hasMore ? 3 : 1),
          itemBuilder: (context, index) {
            if (index >= visible.length) {
              if (!_hasMore) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                  child: Text(
                    _category == 0
                        ? tr(
                            '已加载全部 ${visible.length} 个，到底了',
                            'All ${visible.length} have been loaded, that’s it',
                          )
                        : tr(
                            '「${_categories[_category]}」已加载 ${visible.length} 个，到底了',
                            '"${_categories[_category]}"has been loaded ${visible.length}, it’s over',
                          ),
                    textAlign: TextAlign.center,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                );
              }
              // 翻页占位与真实行同高，填入不跳。
              return RepoSkeletonRow(index: index);
            }
            final repo = visible[index];
            return RepoRow(
              key: ValueKey(repo.fullName),
              repo: repo,
              state: widget.state,
              onPressed: () => pushPage(
                context,
                () => DetailPage(state: widget.state, repo: repo),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 统一搜索入口：首页搜索框、设置快捷入口、详情标签/相关应用/作者
/// 全部经此打开同一个 SearchPage（同一搜索框、热门/历史、筛选、排序）；
/// 标签栏/独立搜索按钮在 main 里直接挂同一 SearchPage 实例，不另做一套。
/// [initialQuery] 普通关键词、[initialTopic] 主题场景、
/// [relatedRepo] 相关应用场景，三者只决定初始召回，页面功能完全一致。
Future<void> openSearchPage(
  BuildContext context,
  AppState state, {
  String? initialQuery,
  String? initialTopic,
  Repo? relatedRepo,
  bool autofocus = false,
}) => pushPage(
  context,
  () => SearchPage(
    state: state,
    initialQuery: initialQuery,
    initialTopic: initialTopic,
    relatedRepo: relatedRepo,
    autofocus: autofocus,
  ),
);

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.state,
    this.initialQuery,
    this.initialTopic,
    this.relatedRepo,
    this.onClose,
    this.autofocus = false,
  });

  final AppState state;
  final String? initialQuery;

  /// 从详情页小标签进入时带入的主题：搜索框显示主题词，
  /// 结果里精确带该主题的仓库优先，并显示可清除的主题标识。
  final String? initialTopic;

  /// 从应用详情进入「相关应用」时带入的种子仓库：
  /// 按共同主题/语言召回并按相关度排，种子本身不出现。
  final Repo? relatedRepo;

  /// 关闭搜索回原页（独立搜索/Dock 内搜索）；为空时 pop 路由。
  final VoidCallback? onClose;

  /// 主页搜索框点按进入时自动聚焦弹键盘（主页框只作入口，
  /// 进页即打字，与在主页打字的手感衔接）；标签栏等入口不自动聚焦。
  final bool autofocus;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  bool _refreshing = false;
  Timer? _debounce;
  List<Repo> _items = const [];
  int _total = 0;
  String _searchSource = '';
  bool _loading = false;
  bool _loadingMore = false;
  bool _searched = false;
  String? _error;
  String _query = '';
  ({String owner, String repo})? _linkParsed;
  SearchSort _sort = SearchSort.relevance;
  String _language = '';
  bool _onlyInstaller = false;
  bool _strict = false;
  bool _onlyDeveloper = false;

  /// 核实进行中（ValueNotifier：筛选 sheet 是独立路由，页面 setState
  /// 刷不到它，sheet 内副标题靠监听它实时从「核实中」切回常态）。
  final _verifyingInstaller = ValueNotifier<bool>(false);

  /// 服务端已消费条数（下一页 offset）。与 _items.length 分开记：
  /// 白名单注入多出条目、跨页去重少掉条目时，用显示条数当 offset
  /// 会跳页或反复拉同一页。
  int _loadedOffset = 0;

  /// 服务端已返回空页：total 仍大于已加载时也不再无限拉同一页
  /// （骨架行永久转圈）。新搜索时复位。
  bool _exhausted = false;

  /// 安装包核实结果缓存（fullName 小写 → 有无 IPA）与本轮失败集：
  /// 失败（断网/限流）不等于没有，保留未知待重试，但失败集防止
  /// finally 续跑立刻无限重试同一批；重开筛选/新搜索时清失败集。
  final _installerVerifiedCache = <String, bool>{};
  final _installerVerifyFailed = <String>{};
  int _minStars = 0;
  int _updatedDays = 0;
  String _topic = '';
  Repo? _related;

  /// 热门搜索真数据状态（后端热门榜聚合，见 Api.hotSearchTerms）：
  /// 加载中/失败/为空都如实显示，不回退任何内置词表。
  List<HotSearchTerm> _hotTerms = const [];
  String _hotSource = '';
  bool _hotLoading = false;
  bool _hotLoaded = false;
  String? _hotError;

  /// 已激活筛选数（翻译搜索是全局设置，不计入本次筛选）。
  int get _activeFilterCount => [
    _strict,
    _onlyDeveloper,
    _onlyInstaller,
    _language.isNotEmpty,
    _minStars > 0,
    _updatedDays > 0,
    _topic.isNotEmpty,
    _related != null,
  ].where((e) => e).length;

  void _clearFilters() => setState(() {
    _strict = false;
    _onlyDeveloper = false;
    _onlyInstaller = false;
    _language = '';
    _minStars = 0;
    _updatedDays = 0;
    _topic = '';
    _related = null;
  });

  /// 搜索代次：新搜索/刷新使旧翻页结果作废，防竞态串页。
  int _searchGen = 0;

  /// _view 缓存：输入（_items 实例/查询/筛选）不变时不反复全量
  /// 过滤排序；build 里多处读 _view 只算一次。
  List<Repo>? _cachedView;
  List<Repo>? _cachedViewItems;
  String _cachedViewKey = '';

  List<Repo> get _view {
    final hideInstalled = widget.state.settings.hideInstalledSearch;
    final installedKeys = hideInstalled
        ? widget.state.installedRepoKeys
        : const <String>{};
    final key =
        '$_query|$_sort|$_language|$_onlyInstaller|$_strict|$_onlyDeveloper'
        '|$_minStars|$_updatedDays|$_topic|${_related?.fullName ?? ''}'
        '|hideInstalled=$hideInstalled|${widget.state.installedRevision.value}';
    final cached = _cachedView;
    if (cached != null &&
        identical(_cachedViewItems, _items) &&
        _cachedViewKey == key) {
      return cached;
    }
    var view = applySearchView(
      _query,
      _onlyDeveloper
          ? _items.where((r) => r.ownerLogin.toLowerCase() == 'lhjyxy').toList()
          : _items,
      sort: _sort,
      language: _language,
      onlyIosInstaller: _onlyInstaller,
      strict: _strict,
      minStars: _minStars,
      updatedWithinDays: _updatedDays,
    );
    if (hideInstalled) {
      // 搜索页隐藏已安装（设置单独开关，默认关，与首页互不影响）。
      view = view
          .where((r) => !installedKeys.contains(r.fullName.toLowerCase()))
          .toList();
    }
    if (_sort == SearchSort.relevance && _related != null) {
      // 相关应用场景：共同主题/语言/简介重合优先，种子本身排除。
      view = relatedRank(_related!, view);
    } else if (_sort == SearchSort.relevance && _topic.isNotEmpty) {
      // 点标签进搜索：精确带该主题的仓库排前面，其余结果保留在后，
      // 不因后端主题字段缺失把结果筛空。
      view = topicRank(_topic, view);
    }
    _cachedView = view;
    _cachedViewItems = _items;
    _cachedViewKey = key;
    return view;
  }

  /// 「有 iOS 安装包」真核实：未知条目逐个查 Release 有无 IPA，
  /// 核实到的回填 hasIosInstaller 后才进筛选结果；
  /// 没核实/没有的一律不显示，不再假筛选。
  Future<void> _verifyInstallers() async {
    if (_verifyingInstaller.value) return;
    bool pending(Repo r) =>
        r.installerUnknown &&
        !r.hasIosInstaller &&
        !_installerVerifyFailed.contains(r.fullName.toLowerCase());
    final unknown = _items.where(pending).toList();
    if (unknown.isEmpty) return;
    _verifyingInstaller.value = true;
    if (mounted) setState(() {});
    final gen = _searchGen;
    try {
      for (final repo in unknown) {
        if (!mounted || !_onlyInstaller || gen != _searchGen) return;
        final key = repo.fullName.toLowerCase();
        bool has;
        final cached = _installerVerifiedCache[key];
        if (cached != null) {
          has = cached;
        } else {
          // 直查 Release 而非 verifyIosInstaller：后者把核实失败
          // 也返回 false，失败会被误标「没有安装包」永久隐藏；
          // 这里失败保留未知（记失败集防续跑死循环），重开筛选重试。
          try {
            final rels = await Api.instance.releases(repo.owner, repo.repoName);
            has = rels.any((r) => r.ipaAssets.isNotEmpty);
          } on ApiException {
            _installerVerifyFailed.add(key);
            continue;
          }
          if (_installerVerifiedCache.length >= 200) {
            _installerVerifiedCache.remove(_installerVerifiedCache.keys.first);
          }
          _installerVerifiedCache[key] = has;
        }
        if (!mounted || gen != _searchGen) return;
        setState(() {
          _items = [
            for (final r in _items)
              if (r.fullName == repo.fullName)
                r.copyWith(hasIosInstaller: has, installerUnknown: false)
              else
                r,
          ];
        });
      }
    } finally {
      _verifyingInstaller.value = false;
      if (mounted) setState(() {});
      // 核实中关掉又打开/翻页新条目到达时旧循环退出后无人重启：
      // 仍有待核实（失败集除外）就续跑。
      if (mounted && _onlyInstaller && _items.any(pending)) {
        _verifyInstallers();
      }
    }
  }

  /// 小列表按钮：说明文字在外，当前值是液态玻璃胶囊
  /// （GlassMenuButton），菜单从胶囊形变长出、按住滑动松手选中。
  Widget _menuButton(
    String prefix,
    String value,
    List<PopupMenuItem> Function() items,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          prefix,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(width: 6),
        GlassMenuButton(
          label: value,
          semanticLabel: '$prefix$value',
          items: items,
        ),
      ],
    );
  }

  /// 筛选半屏：分组真开关/单选，不再把开关和语言列表挤进一个弹窗菜单。
  /// 筛选只作用于已加载结果（文案明示），继续加载后自动套用同一筛选。
  Future<void> _openFilterSheet() async {
    tapHaptic();
    await showSheet<void>(
      context: context,
      // sheet 是独立路由：不监听语言 revision 时，打开期间界面译文
      // 到达/系统语种变化，sheet 内文案停在旧语种（与单选 sheet、
      // 弹窗同一接法）。语言计数也在 builder 内现算，不定格在打开时。
      builder: (sheetContext) => ValueListenableBuilder<int>(
        valueListenable: L10n.revision,
        builder: (sheetContext, _, _) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            void apply(void Function() change) {
              setState(change);
              setSheetState(() {});
            }

            // 语言按已加载结果计数降序，带数量，用户知道选了还剩多少。
            // 当前选中语言不在已加载结果里（如翻页/新搜索后）也保留
            // 一项（计数 0）：否则选中态错落到「全部语言」而筛选仍生效。
            final counts = <String, int>{};
            for (final r in _items) {
              if (r.language.isNotEmpty) {
                counts[r.language] = (counts[r.language] ?? 0) + 1;
              }
            }
            if (_language.isNotEmpty) counts.putIfAbsent(_language, () => 0);
            final languages = counts.keys.toList()
              ..sort((a, b) {
                final c = counts[b]!.compareTo(counts[a]!);
                return c != 0 ? c : a.compareTo(b);
              });

            Widget switchRow(
              String title,
              String subtitle,
              bool value,
              ValueChanged<bool> onChanged,
            ) => DecorationListItem(
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(subtitle),
              trailing: CNSwitch(value: value, onChanged: onChanged),
              onPressed: () => onChanged(!value),
            );

            const starOptions = [0, 100, 1000, 10000];
            final starLabels = [
              tr('不限', 'Any'),
              '100+',
              '1000+',
              tr('1万+', '10K+'),
            ];
            const dayOptions = [0, 30, 180, 365];
            final dayLabels = [
              tr('不限', 'Any'),
              tr('近30天', 'Last 30 days'),
              tr('近半年', 'Last 6 months'),
              tr('近一年', 'Last year'),
            ];
            return PrismScaffold(
              bar: prismBar(
                sheetContext,
                AppBar(
                  leading: IconButton(
                    onPressed: () => Navigator.of(sheetContext).pop(),
                    icon: const GlyphIcon(Glyphs.close),
                    tooltip: tr('关闭', 'Close'),
                  ),
                  title: Text(
                    _activeFilterCount == 0
                        ? tr('筛选', 'Filter')
                        : tr(
                            '筛选（已选 $_activeFilterCount 项）',
                            'Filter ($_activeFilterCount items selected)',
                          ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  centerTitle: true,
                  actions: [
                    if (_activeFilterCount > 0)
                      TextButton(
                        onPressed: () => apply(_clearFilters),
                        child: Text(tr('清除全部', 'Clear all')),
                      ),
                  ],
                ),
              ),
              body: SectionsView(
                children: [
                  generateSection(
                    title: tr('常用', 'Commonly used'),
                    items: [
                      // 核实状态走 ValueNotifier 监听：sheet 不随页面
                      // setState 重建，否则副标题卡在「正在核实」。
                      ValueListenableBuilder<bool>(
                        valueListenable: _verifyingInstaller,
                        builder: (_, verifying, _) => switchRow(
                          tr('有 iOS 安装包', 'Has iOS package'),
                          verifying
                              ? tr(
                                  '正在逐个核实 Release…',
                                  'Verifying Release one by one...',
                                )
                              : tr(
                                  '只显示已确认带 IPA 的仓库',
                                  'Only show repositories with confirmed IPAs',
                                ),
                          _onlyInstaller,
                          (v) {
                            apply(() => _onlyInstaller = v);
                            if (v) {
                              // 重开筛选 = 重试信号：上轮核实失败的
                              // 不再被失败集挡住。
                              _installerVerifyFailed.clear();
                              _verifyInstallers();
                            }
                          },
                        ),
                      ),
                      switchRow(
                        tr('严格模式', 'Strict mode'),
                        tr(
                          '只保留名称强匹配，关模糊容错',
                          'Only keep name strong matching, turn off fuzzy fault tolerance',
                        ),
                        _strict,
                        (v) => apply(() => _strict = v),
                      ),
                      switchRow(
                        tr(
                          '仅开发者旗下（lhjyxy）',
                          'Only owned by developers (lhjyxy)',
                        ),
                        tr(
                          '只看开发者自己的仓库',
                          'Only look at the developer\'s own repository',
                        ),
                        _onlyDeveloper,
                        (v) => apply(() => _onlyDeveloper = v),
                      ),
                      switchRow(
                        tr(
                          '翻译搜索（母语扩展英文）',
                          'Translation search (native language extended English)',
                        ),
                        tr(
                          '全局设置，改完立即按新方式重搜',
                          'Global settings, search again according to the new method immediately after changing',
                        ),
                        widget.state.settings.translationSearch,
                        (v) {
                          widget.state.updateSettings(
                            (st) => st.translationSearch = v,
                          );
                          apply(() {});
                          if (_query.isNotEmpty) _search(_query, offset: 0);
                        },
                      ),
                    ],
                  ),
                  groupedChoiceSection(
                    title: tr('星标下限', 'Star minimum'),
                    labels: starLabels,
                    selected: starOptions.indexOf(_minStars),
                    onSelected: (i) => apply(() => _minStars = starOptions[i]),
                  ),
                  groupedChoiceSection(
                    title: tr('最近更新', 'Recently updated'),
                    labels: dayLabels,
                    selected: dayOptions.indexOf(_updatedDays),
                    onSelected: (i) =>
                        apply(() => _updatedDays = dayOptions[i]),
                  ),
                  groupedChoiceSection(
                    title: tr('语言（已加载结果）', 'Language (results loaded)'),
                    labels: [
                      tr('全部语言', 'All languages'),
                      for (final lang in languages) '$lang（${counts[lang]}）',
                    ],
                    selected: _language.isEmpty
                        ? 0
                        : languages.indexOf(_language) + 1,
                    onSelected: (i) =>
                        apply(() => _language = i == 0 ? '' : languages[i - 1]),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _filterChip(String label, VoidCallback onRemove) {
    return Semantics(
      button: true,
      label: tr('移除筛选 $label', 'Remove filter $label'),
      onTap: onRemove,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          tapHaptic();
          onRemove();
        },
        child: _filterChipSurface(
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: context.colorScheme.onPrimaryContainer),
              ),
              const SizedBox(width: 4),
              const GlyphIcon(Glyphs.close, size: 14),
            ],
          ),
        ),
      ),
    );
  }

  /// 全局液态玻璃档：库内 LiquidGlass 胶囊；其余档实色 primaryContainer。
  Widget _filterChipSurface(Widget child) {
    final content = Container(
      constraints: const BoxConstraints(minHeight: 36),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: child,
    );
    if (GlobalGlassScope.of(context)) {
      return LiquidGlass(
        style: LiquidGlassStyle.regular(context.colorScheme),
        child: content,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: content,
    );
  }

  Widget _searchControls(BuildContext context) {
    final chips = <Widget>[
      if (_topic.isNotEmpty)
        _filterChip(
          tr('主题 $_topic', 'Topic $_topic'),
          () => setState(() => _topic = ''),
        ),
      if (_related != null)
        _filterChip(
          tr('与 ${_related!.repoName} 相关', 'Related to ${_related!.repoName}'),
          () => setState(() => _related = null),
        ),
      if (_onlyInstaller)
        _filterChip(
          _verifyingInstaller.value
              ? tr('核实安装包中…', 'Verify the IPA package...')
              : tr('有安装包', 'There is an IPA package'),
          () => setState(() => _onlyInstaller = false),
        ),
      if (_strict)
        _filterChip(tr('严格', 'Strict'), () => setState(() => _strict = false)),
      if (_onlyDeveloper)
        _filterChip(
          tr('开发者旗下', 'Developer\'s'),
          () => setState(() => _onlyDeveloper = false),
        ),
      if (_minStars > 0)
        _filterChip(
          tr('星标 $_minStars+', 'Star $_minStars'),
          () => setState(() => _minStars = 0),
        ),
      if (_updatedDays > 0)
        _filterChip(
          _updatedDays == 30
              ? tr('近30天更新', 'Updated in the past 30 days')
              : _updatedDays == 180
              ? tr('近半年更新', 'Updated in the past six months')
              : tr('近一年更新', 'Updated in the past year'),
          () => setState(() => _updatedDays = 0),
        ),
      if (_language.isNotEmpty)
        _filterChip(_language, () => setState(() => _language = '')),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _menuButton(
                tr('排序：', 'Sort:'),
                _sort.label,
                () => [
                  for (final sort in SearchSort.values)
                    PopupMenuItem(
                      label: sort.label,
                      checked: _sort == sort,
                      onPressed: () => setState(() => _sort = sort),
                    ),
                ],
              ),
              const SizedBox(width: 16),
              GlassPillButton(
                label: _activeFilterCount == 0
                    ? tr('筛选', 'Filter')
                    : tr(
                        '筛选（$_activeFilterCount）',
                        'Filter($_activeFilterCount)',
                      ),
                semanticLabel: _activeFilterCount == 0
                    ? tr('筛选', 'Filter')
                    : tr(
                        '筛选，已选 $_activeFilterCount 项',
                        'Filter, $_activeFilterCount items selected',
                      ),
                onTap: _openFilterSheet,
              ),
              const Spacer(),
              Text(
                !_searched
                    ? tr('筛选与排序将应用于结果', 'Filters and sort apply to results')
                    : '${_activeFilterCount == 0 ? tr('${_view.length} 个结果', '${_view.length} results') : tr('显示 ${_view.length} / 已加载 ${_items.length}', 'Showing ${_view.length} / Loaded ${_items.length}')}'
                          '${_searchSource.startsWith('mirror:') ? tr(' · 镜像 ${_searchSource.substring(7)}', '· Mirror ${_searchSource.substring(7)}') : ''}',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          if (chips.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Row(
                children: [
                  for (var i = 0; i < chips.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    chips[i],
                  ],
                  const SizedBox(width: 8),
                  _filterChip(tr('清除全部', 'Clear all'), _clearFilters),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 预加载缓存：下一页搜索结果（offset → 结果），翻页先填缓存。
  final _pageCache = <int, ({List<Repo> items, int total, String source})>{};
  final _prefetching = <int>{};

  void _onInstalledRevision() {
    // 识别/关联变化后重算隐藏已安装过滤（卡片自身也监听）。
    if (mounted && widget.state.settings.hideInstalledSearch) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    widget.state.installedRevision.addListener(_onInstalledRevision);
    _topic = widget.initialTopic?.trim().toLowerCase() ?? '';
    _related = widget.relatedRepo;
    final initial = _related != null
        ? _related!.repoName
        : _topic.isNotEmpty
        ? _topic
        : (widget.initialQuery?.trim() ?? '');
    if (initial.isNotEmpty) {
      _controller.text = initial;
      _linkParsed = parseRepoLink(initial);
      if (_linkParsed != null && _topic.isEmpty && _related == null) {
        // 带入的是仓库链接/owner/repo：只显示直达条，不按关键词搜
        // （与主页旧逻辑、搜索页回车直达同一口径）。
        WidgetsBinding.instance.addPostFrameCallback((_) => _loadHot());
      } else {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _search(initial, offset: 0),
        );
      }
    } else {
      // 无初始词（标签栏/独立按钮/首页空提交/设置入口）先拉热门真数据；
      // 带词/主题/相关进入的不预拉，清词回搜索首页时再懒加载。
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadHot());
    }
  }

  /// 拉热门搜索真数据；失败保留错误信息供页面如实显示+重试，
  /// 不填充任何内置词。已加载过且非强制刷新时不重复请求
  /// （Api 层另有 30 分钟缓存）。
  Future<void> _loadHot({bool forceRefresh = false}) async {
    if (_hotLoading || (_hotLoaded && !forceRefresh)) return;
    setState(() {
      _hotLoading = true;
      _hotError = null;
    });
    try {
      final result = await Api.instance.hotSearchTerms(
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _hotTerms = result.terms;
        _hotSource = result.source;
        _hotLoaded = true;
        _hotLoading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _hotTerms = const [];
        _hotSource = '';
        _hotLoaded = false;
        _hotLoading = false;
        _hotError = e.message;
      });
    }
  }

  @override
  void dispose() {
    widget.state.installedRevision.removeListener(_onInstalledRevision);
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    _verifyingInstaller.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing || _loading || _query.isEmpty) return;
    _pageCache.clear();
    // 同发现页：refreshing 属性不 setState 复位会让下拉刷一次就死。
    setState(() => _refreshing = true);
    try {
      await _search(_query, offset: 0, refresh: true);
    } finally {
      _refreshing = false;
      if (mounted) setState(() {});
    }
  }

  void _onChanged(String value) {
    setState(() {
      _linkParsed = parseRepoLink(value);
      // 手动改词后退出主题场景，避免旧主题继续影响排序。
      if (_topic.isNotEmpty && value.trim().toLowerCase() != _topic) {
        _topic = '';
      }
      if (_related != null && value.trim() != _related!.repoName) {
        _related = null;
      }
    });
    _debounce?.cancel();
    if (_linkParsed != null) {
      // 识别为仓库链接/owner/repo：只显示直达条，不再防抖按
      // 关键词搜一遍链接文本（此前搜索页会搜、主页不会，两边不一致）；
      // 在途旧搜索作废，删改到不是链接时恢复防抖自动搜。
      _searchGen++;
      if (_loading) setState(() => _loading = false);
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final query = value.trim();
      if (query.isEmpty) {
        _searchGen++;
        setState(() {
          _items = const [];
          _total = 0;
          _loadedOffset = 0;
          _exhausted = false;
          _query = '';
          _searched = false;
          _error = null;
          _loading = false;
          _loadingMore = false;
          _pageCache.clear();
        });
        // 清词回搜索首页：热门真数据懒加载（带词进入时未预拉）。
        _loadHot();
        return;
      }
      _search(query, offset: 0);
    });
  }

  /// 追加一页并按 fullName 去重（后端 rotation/多路召回跨页重叠时
  /// 重复 ValueKey 会让列表构建异常）；offset 推进按服务端原始条数
  /// 记在 _loadedOffset，不受去重影响。
  List<Repo> _appendUnique(List<Repo> next) {
    final seen = _items.map((r) => r.fullName.toLowerCase()).toSet();
    return [
      ..._items,
      ...next.where((r) => seen.add(r.fullName.toLowerCase())),
    ];
  }

  Future<void> _search(
    String query, {
    required int offset,
    bool refresh = false,
  }) async {
    final gen = offset == 0 ? ++_searchGen : _searchGen;
    bool stale() => !mounted || query != _query || gen != _searchGen;
    if (offset == 0) {
      _loadedOffset = 0;
      _exhausted = false;
      // 新搜索/刷新是核实失败的重试信号。
      _installerVerifyFailed.clear();
    }
    if (offset == 0 && !refresh) {
      _pageCache.clear();
      _loadingMore = false;
      setState(() {
        // 已有结果时保留框架，新结果 diff 原地填；骨架只给首次。
        _loading = _items.isEmpty;
        _error = null;
        _query = query;
      });
    } else if (offset > 0) {
      // 预加载缓存命中：同步填入。
      final cached = _pageCache.remove(offset);
      if (cached != null && query == _query) {
        setState(() {
          _items = _appendUnique(cached.items);
          _total = cached.total;
          _loadedOffset = offset + cached.items.length;
          if (cached.items.isEmpty) _exhausted = true;
        });
        // 缓存页新条目同样要核实安装包（此前漏触发，筛选下新页
        // 未知条目永远不显示）。
        if (_onlyInstaller) _verifyInstallers();
        _prefetchSearch(query);
        return;
      }
      if (_loadingMore) return;
      _loadingMore = true;
    }
    // 开发者特殊优化：搜 lhjyxy/lhjyxy99/雪鉴憬潜/开发者 或 user:xxx
    // 直达该开发者全部仓库，不靠后端关键词索引。
    final ownerQuery = _ownerQueryOf(query);
    if (ownerQuery != null && offset == 0) {
      try {
        final items = await withLoadFailureGrace(
          () => Api.instance.ownerRepos(
            ownerQuery,
            searchMirror: widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
          ),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => !stale(),
        );
        if (stale()) return;
        setState(() {
          _items = items;
          _total = items.length;
          _loadedOffset = items.length;
          _loading = false;
          _searched = true;
          _error = null;
        });
        widget.state.addSearchHistory(query);
        precacheRepoAvatars(context, items);
        if (_onlyInstaller) _verifyInstallers();
      } on ApiException catch (e) {
        if (stale()) return;
        setState(() {
          _error = e.message;
          _loading = false;
          _searched = true;
        });
      } finally {
        if (gen == _searchGen) _loadingMore = false;
      }
      return;
    }
    try {
      final result = await withLoadFailureGrace(
        () => Api.instance.search(
          query,
          offset,
          translationSearch:
              widget.state.settings.autoTranslate &&
              widget.state.settings.translationSearch,
          searchMirror: widget.state.settings.searchMirrorAuto,
          preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
          topic: _topic,
          relatedRepo: _related,
        ),
        wait: Duration(
          seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
        ),
        shouldContinue: () => !stale(),
      );
      if (stale()) return;
      var items = result.items;
      // 服务端原始条数（白名单注入前）：下一页 offset 按它推进，
      // 注入的旗下仓库不占后端分页名额。
      final rawCount = items.length;
      // 白名单注入：搜旗下产品（TROOT 等）后端/GitHub 兜底仍捞不到时，
      // 拉 lhjyxy 全部仓库合并，置顶分保证搜 TROOT 第一。
      if (offset == 0 &&
          _topic.isEmpty &&
          _related == null &&
          isWhitelistQuery(query) &&
          !items.any((r) => whitelistPinScore(query, r) >= 90000)) {
        try {
          final owned = await Api.instance.ownerRepos(
            'lhjyxy',
            searchMirror: widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
          );
          final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
          items = [
            ...owned.where((r) => seen.add(r.fullName.toLowerCase())),
            ...items,
          ];
        } on ApiException {
          // 注入失败保留原结果，不报错打断搜索。
        }
        if (stale()) return;
      }
      // 结果少于 50 自动启用模糊搜索：纠错词再召回一轮合并，
      // 原结果在前、模糊补在后；严格/主题/相关场景不打扰。
      if (offset == 0 &&
          result.total < 50 &&
          !_strict &&
          _topic.isEmpty &&
          _related == null) {
        final suggestion = typoSuggestion(query);
        if (suggestion != null &&
            suggestion.toLowerCase() != query.trim().toLowerCase()) {
          try {
            final fuzzy = await Api.instance.search(
              suggestion,
              0,
              translationSearch:
                  widget.state.settings.autoTranslate &&
                  widget.state.settings.translationSearch,
              searchMirror: widget.state.settings.searchMirrorAuto,
              preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
            );
            final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
            items = [
              ...items,
              ...fuzzyRank(
                suggestion,
                fuzzy.items
                    .where((r) => seen.add(r.fullName.toLowerCase()))
                    .toList(),
              ),
            ];
          } on ApiException {
            // 模糊补召回失败保留原结果，不报错打断。
          }
          if (stale()) return;
        }
      }
      setState(() {
        _items = offset == 0
            ? mergePreserving(
                _items,
                // 场景结果已按主题/相关度排，不再被普通模糊分打乱。
                (_topic.isNotEmpty || _related != null)
                    ? items
                    : fuzzyRank(query, items),
              )
            : _appendUnique(items);
        _total = result.total;
        _loadedOffset = offset + rawCount;
        if (rawCount == 0) _exhausted = true;
        _searchSource = result.source;
        _loading = false;
        _searched = true;
        _error = null;
      });
      // 点标签进来的主题词不污染最近搜索；手动搜索才记历史。
      if (offset == 0 && _topic.isEmpty && _related == null) {
        widget.state.addSearchHistory(query);
      }
      precacheRepoAvatars(context, items);
      if (_onlyInstaller) _verifyInstallers();
      _prefetchSearch(query);
    } on ApiException catch (e) {
      if (stale()) return;
      if ((refresh || offset > 0) && _items.isNotEmpty) {
        // 刷新/翻页失败保留现有内容，只提示不闪空。
        showBanner(context, e.message, error: true);
        setState(() => _loading = false);
      } else {
        setState(() {
          _error = e.message;
          _loading = false;
          _searched = true;
        });
      }
    } finally {
      if (gen == _searchGen) _loadingMore = false;
    }
  }

  String? _ownerQueryOf(String query) {
    final q = query.trim().toLowerCase();
    if ({
      'lhjyxy',
      'lhjyxy99',
      tr('雪鉴憬潜', 'Xuejian Jingqian'),
      tr('开发者', 'Developer'),
      tr('开发者旗下', 'Developer\'s'),
    }.contains(q)) {
      return 'lhjyxy';
    }
    final m = RegExp(r'^(?:user|owner):([a-z0-9-]+)$').firstMatch(q);
    return m?.group(1);
  }

  /// 预加载后续搜索页 + 头像预取（设置开关/页数真控制，顺序拉取）。
  Future<void> _prefetchSearch(String query) async {
    final settings = widget.state.settings;
    if (!settings.preloadEnabled || _exhausted) return;
    var offset = _loadedOffset;
    final gen = _searchGen;
    for (var i = 0; i < settings.preloadPages.clamp(1, 3); i++) {
      if (offset >= _total) return;
      final key = offset;
      if (!_pageCache.containsKey(key) && _prefetching.add(key)) {
        try {
          final result = await Api.instance.search(
            query,
            key,
            translationSearch:
                widget.state.settings.autoTranslate &&
                widget.state.settings.translationSearch,
            searchMirror: widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
            topic: _topic,
            relatedRepo: _related,
          );
          if (!mounted || query != _query || gen != _searchGen) return;
          _pageCache[key] = result;
          precacheRepoAvatars(context, result.items);
          if (result.items.isEmpty) return;
          offset += result.items.length;
        } on ApiException {
          return;
        } finally {
          // 按捕获的 key 移除（offset 已推进，删错 key 会泄漏占用）。
          _prefetching.remove(key);
        }
      } else {
        // 已缓存页按其真实条数推进；仅在途预加载未知条数时按页长估。
        offset += _pageCache[key]?.items.length ?? 30;
      }
      if (!mounted || query != _query) return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, context.contentTopPadding, 20, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('搜索', 'Search'),
                      style: AppTextStyle.title1.of(context),
                    ),
                  ),
                  IconButton(
                    onPressed: () {
                      tapHaptic();
                      if (widget.onClose != null) {
                        widget.onClose!();
                      } else {
                        Navigator.of(context).maybePop();
                      }
                    },
                    icon: const GlyphIcon(Glyphs.close),
                    tooltip: tr('关闭搜索', 'Close search'),
                  ),
                ],
              ),
              Text(
                _related != null
                    ? tr(
                        '与 ${_related!.repoName} 相关的应用（共同主题/语言优先）',
                        'Apps related to ${_related!.repoName} (common themes/language preferred)',
                      )
                    : _topic.isNotEmpty
                    ? tr(
                        '主题「$_topic」下的应用，精确带该主题的排前面',
                        'Applications under the topic "$_topic" will be accurately ranked at the top of the topic',
                      )
                    : tr(
                        '仓库名、关键词，或直接粘贴 GitHub 链接',
                        'Repository name, keywords, or directly paste the GitHub link',
                      ),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: SearchField(
                  controller: _controller,
                  autofocus: widget.autofocus,
                  hintText: tr(
                    '搜索 GitHub 应用，如 termux',
                    'Search for GitHub apps like termux',
                  ),
                  onChanged: _onChanged,
                  onSubmitted: () {
                    _debounce?.cancel();
                    final query = _controller.text.trim();
                    if (query.isEmpty) return;
                    if (parseRepoLink(query) != null) {
                      openRepoLink(context, widget.state, query);
                    } else {
                      _search(query, offset: 0);
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: () async {
                  tapHaptic();
                  final result = await PlatformBridge.instance.scanCode();
                  if (!mounted) return;
                  if (result.ok && result.value.isNotEmpty) {
                    _controller.text = result.value;
                    if (parseRepoLink(result.value) != null) {
                      openRepoLink(context, widget.state, result.value);
                    } else {
                      _search(result.value, offset: 0);
                    }
                  } else if (result.code != 'cancelled') {
                    showBanner(
                      context,
                      result.error.isEmpty
                          ? tr('扫码失败', 'Scan failed')
                          : result.error,
                      error: true,
                    );
                  }
                },
                icon: const GlyphIcon(AppGlyphs.link),
                tooltip: tr('扫码打开 GitHub 链接', 'Scan a GitHub link'),
              ),
              IconButton(
                onPressed: () async {
                  tapHaptic();
                  showBanner(context, tr('请说话，正在识别…', 'Listening…'));
                  final result = await PlatformBridge.instance.speechRecognize(
                    locale: L10n.effective == 'en' ? 'en-US' : 'zh-CN',
                  );
                  if (!mounted) return;
                  if (result.ok && result.value.trim().isNotEmpty) {
                    _controller.text = result.value.trim();
                    _search(result.value.trim(), offset: 0);
                  } else {
                    showBanner(
                      context,
                      result.error.isEmpty
                          ? tr('语音识别失败', 'Speech recognition failed')
                          : result.error,
                      error: true,
                    );
                  }
                },
                icon: const GlyphIcon(Glyphs.search),
                tooltip: tr('语音搜索', 'Voice search'),
              ),
              openLinkButton(context, widget.state),
            ],
          ),
        ),
        if (_linkParsed != null)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.link),
            title: Text(
              tr(
                '打开仓库 ${_linkParsed?.owner ?? ''}/${_linkParsed?.repo ?? ''}',
                'Open repository ${_linkParsed?.owner ?? ''}/${_linkParsed?.repo ?? ''}',
              ),
            ),
            subtitle: Text(
              tr(
                '识别为 GitHub 仓库链接，直达详情页',
                'Identified as a GitHub repository link, direct to the details page',
              ),
            ),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: () =>
                openRepoLink(context, widget.state, _controller.text),
          ),
        // 筛选/排序常驻：所有入口（首页框/独立按钮/标签栏/标签/相关）
        // 进同一页后，未搜、空结果、报错时也能预设/调整，不再只在
        // 有结果时才出现。
        _searchControls(context),
        Expanded(child: _body(context)),
      ],
    );
  }

  Widget _searchHome(BuildContext context) {
    // 历史词走普通关键词；热门主题词走主题场景（与详情点标签同一
    // 召回/排序），热门仓库名走普通关键词。点按前清掉旧场景，
    // 避免上一次的主题/相关继续影响这次搜索。
    void runChip(String label, {bool asTopic = false}) {
      _debounce?.cancel();
      tapHaptic();
      _controller.text = label;
      final link = asTopic ? null : parseRepoLink(label);
      setState(() {
        _topic = asTopic ? label.trim().toLowerCase() : '';
        _related = null;
        _linkParsed = link;
      });
      // 历史里若存的是链接词：同样只显示直达条，不按关键词搜。
      if (link == null) _search(label, offset: 0);
    }

    Widget chip(String label, {bool asTopic = false}) => Semantics(
      button: true,
      label: asTopic
          ? tr('搜索主题 $label', 'Search topic $label')
          : tr('搜索 $label', 'Search $label'),
      onTap: () => runChip(label, asTopic: asTopic),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => runChip(label, asTopic: asTopic),
        child: GlassSurface(
          radius: 999,
          constraints: const BoxConstraints(minHeight: 40),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          color: context.colorScheme.surfaceContainerHighest,
          child: Text(label, style: AppTextStyle.subheadline.of(context)),
        ),
      ),
    );
    final history = widget.state.searchHistory;
    final hotError = _hotError;
    return ListView(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + context.bottomInset),
      children: [
        if (history.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  tr('最近搜索', 'Recent searches'),
                  style: AppTextStyle.headline.of(context),
                ),
              ),
              TextButton(
                onPressed: () {
                  widget.state.clearSearchHistory();
                  setState(() {});
                },
                child: Text(tr('清除', 'Clear')),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final h in history) chip(h)],
          ),
          const SizedBox(height: 24),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                tr('热门搜索', 'Popular searches'),
                style: AppTextStyle.headline.of(context),
              ),
            ),
            if (!_hotLoading)
              TextButton(
                onPressed: () => _loadHot(forceRefresh: true),
                child: Text(tr('刷新', 'Refresh')),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          switch (_hotSource) {
            'backend' => tr(
              '来自后端热门趋势与最受欢迎仓库的主题/名称聚合',
              'Aggregated from backend trending and most-popular '
                  'repository topics/names',
            ),
            'backend-partial' => tr(
              '来自后端热门榜（部分榜单暂不可用）的主题/名称聚合',
              'Aggregated from backend charts (some charts unavailable)',
            ),
            'github' => tr(
              '后端热门榜不可用，来自 GitHub 星标序仓库的主题/名称聚合',
              'Backend charts unavailable; aggregated from GitHub '
                  'star-sorted repositories',
            ),
            _ => tr(
              '按后端热门仓库的主题与名称聚合生成',
              'Aggregated from popular repository topics and names',
            ),
          },
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        if (_hotLoading && _hotTerms.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                const ActivityIndicator(),
                const SizedBox(width: 12),
                Text(
                  tr('正在加载热门搜索…', 'Loading popular searches...'),
                  style: AppTextStyle.subheadline.of(context),
                ),
              ],
            ),
          )
        else if (hotError != null && _hotTerms.isEmpty)
          // 加载失败如实显示并可重试，不拿内置词表冒充热门。
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                hotError,
                style: AppTextStyle.subheadline
                    .of(context)
                    .copyWith(color: context.colorScheme.error),
              ),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => _loadHot(forceRefresh: true),
                child: Text(tr('重试', 'Retry')),
              ),
            ],
          )
        else if (_hotTerms.isEmpty)
          Text(
            tr('暂无热门数据，点刷新重试', 'No popular data yet, tap Refresh to retry'),
            style: AppTextStyle.subheadline
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final term in _hotTerms)
                chip(term.label, asTopic: term.kind == HotSearchKind.topic),
            ],
          ),
        const SizedBox(height: 24),
        Text(
          tr(
            '小技巧：搜 lhjyxy 直达开发者旗下产品；粘贴 GitHub 仓库链接直达详情；筛选里可只看有 iOS 安装包。',
            'Tips: Search lhjyxy to go directly to the developer\'s products; paste the GitHub repository link to go directly to the details; filter to only see repos with iOS packages.',
          ),
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    if (_loading && _items.isEmpty) return const SkeletonList();
    final error = _error;
    if (error != null) {
      return ErrorState(
        message: error,
        onRetry: () => _search(_query, offset: 0),
      );
    }
    if (!_searched) return _searchHome(context);
    final hasMore = !_exhausted && _loadedOffset < _total;
    if (_view.isEmpty) {
      return EmptyState(
        glyph: Glyphs.search,
        title: _items.isEmpty
            ? tr('没有找到「$_query」', '"$_query" not found')
            : tr('筛选后没有结果', 'No results after filtering'),
        subtitle: hasMore
            ? tr(
                '已加载 ${_items.length}/$_total 个，继续加载可能有符合筛选的',
                '${_items.length}/$_total has been loaded. If you continue loading, there may be more that match the filter.',
              )
            : (typoSuggestion(_query) != null
                  ? tr(
                      '你是不是想搜「${typoSuggestion(_query)}」',
                      'Do you want to search for "${typoSuggestion(_query)}"',
                    )
                  : tr('换个关键词试试', 'Try changing the keywords')),
        actionLabel: hasMore && _items.isNotEmpty
            ? tr('继续加载更多', 'Keep loading more')
            : _activeFilterCount > 0
            ? tr('清除筛选', 'Clear filters')
            : hasMore
            ? tr('继续加载更多', 'Keep loading more')
            : (typoSuggestion(_query) != null
                  ? tr(
                      '搜「${typoSuggestion(_query)}」',
                      'Search "${typoSuggestion(_query)}"',
                    )
                  : null),
        onAction: hasMore && _items.isNotEmpty
            ? () => _search(_query, offset: _loadedOffset)
            : _activeFilterCount > 0
            ? _clearFilters
            : hasMore
            ? () => _search(_query, offset: _loadedOffset)
            : (typoSuggestion(_query) != null
                  ? () {
                      final suggestion = typoSuggestion(_query)!;
                      _controller.text = suggestion;
                      _search(suggestion, offset: 0);
                    }
                  : null),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (hasMore &&
            !_loadingMore &&
            notification.metrics.pixels >
                notification.metrics.maxScrollExtent - 600) {
          _search(_query, offset: _loadedOffset);
        }
        return false;
      },
      child: RefreshScrollView(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
        semanticChildCount: _view.length,
        label: tr('下拉刷新', 'Pull to refresh'),
        refreshingLabel: tr('刷新中', 'Refreshing'),
        refreshing: _refreshing,
        onRefresh: _refresh,
        sliver: SliverList.builder(
          itemCount: _view.length + (hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= _view.length) {
              return RepoSkeletonRow(index: index);
            }
            final repo = _view[index];
            return RepoRow(
              key: ValueKey(repo.fullName),
              repo: repo,
              state: widget.state,
              onPressed: () => pushPage(
                context,
                () => DetailPage(state: widget.state, repo: repo),
              ),
            );
          },
        ),
      ),
    );
  }
}

class FavoritesPage extends StatefulWidget {
  const FavoritesPage({
    super.key,
    required this.state,
    required this.onGoDiscover,
  });

  final AppState state;
  final VoidCallback onGoDiscover;

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  final _scroll = ScrollController();
  bool _refreshing = false;

  AppState get state => widget.state;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    // 同发现页：refreshing 属性不 setState 复位会让下拉刷一次就死
    // （reload 的 notify 只会把 true 那一帧定格进属性）。
    setState(() => _refreshing = true);
    try {
      if (state.isLoggedIn) await state.syncStarred();
      await state.reloadFavorites();
    } finally {
      _refreshing = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final items = state.favorites.values.toList()
          ..sort((a, b) => a.fullName.compareTo(b.fullName));
        // 次级数据未载完：骨架与真空收藏区分，不闪空状态。
        if (!state.favoritesLoaded && items.isEmpty) {
          return const SkeletonList();
        }
        if (items.isEmpty) {
          return EmptyState(
            glyph: AppGlyphs.star,
            title: state.isLoggedIn
                ? tr('还没有星标', 'No stars yet')
                : tr('还没有收藏', 'No favorites yet'),
            subtitle: state.isLoggedIn
                ? tr(
                    '在详情页点星标，就会同步到 GitHub',
                    'Click the star on the details page and it will be synced to GitHub',
                  )
                : tr(
                    '在详情页点星标收藏，方便下次找',
                    'Click the star on the details page to add it to your favorites so you can find it next time',
                  ),
            actionLabel: tr('去发现', 'To discover'),
            onAction: widget.onGoDiscover,
          );
        }
        return RefreshScrollView(
          controller: _scroll,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          semanticChildCount: items.length,
          label: tr('下拉刷新', 'Pull to refresh'),
          refreshingLabel: tr('刷新中', 'Refreshing'),
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: context.contentTopPadding),
                  child: SectionTitle(
                    title: state.isLoggedIn
                        ? tr('我的星标', 'My star')
                        : tr('我的收藏', 'My collection'),
                    subtitle: tr(
                      '共 ${items.length} 个仓库，下拉刷新',
                      'Total ${items.length} repositorys, pull down to refresh',
                    ),
                  ),
                ),
              ),
              // 登录后还有本地独有收藏没进星标：收藏页顶部一键入口，
              // 打开登录弹窗第 2 页勾选加入；未登录/已全星标不显示，
              // 不占位、不假入口。
              if (state.isLoggedIn && state.localOnlyFavorites.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                    child: Card(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          GlyphIcon(
                            AppGlyphs.star,
                            size: 22,
                            color: context.colorScheme.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  tr(
                                    '${state.localOnlyFavorites.length} 个收藏还没加入星标',
                                    '${state.localOnlyFavorites.length} favorites not starred yet',
                                  ),
                                  style: AppTextStyle.headline.of(context),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  tr(
                                    '勾选后一键全部加入 GitHub 星标',
                                    'Select and star them all on GitHub at once',
                                  ),
                                  style: AppTextStyle.footnote
                                      .of(context)
                                      .copyWith(
                                        color: context
                                            .colorScheme
                                            .onSurfaceVariant,
                                      ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          FilledButton(
                            onPressed: () => showStarGitAppsSheet(
                              context,
                              state,
                              initialPage: 1,
                            ),
                            child: Text(tr('一键加入', 'Star all')),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              SliverList.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final repo = items[index];
                  return RepoRow(
                    key: ValueKey(repo.fullName),
                    repo: repo,
                    state: state,
                    onPressed: () => pushPage(
                      context,
                      () => DetailPage(state: state, repo: repo),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}
