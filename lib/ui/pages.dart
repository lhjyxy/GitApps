// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 发现 / 搜索 / 收藏页（3.2 卡片流重新设计）。长列表分页懒加载，
/// 列表项无玻璃采样，滚动不叠动画（流畅硬指标）。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/link_parse.dart';
import '../engine/models.dart';
import '../engine/search_logic.dart';
import '../engine/state.dart';
import 'common.dart';
import 'detail.dart';
import 'link_open.dart';
import 'glyphs.dart';

const _categories = ['推荐', '热门趋势', '最新发布', '最受欢迎', '开发者旗下产品'];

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
  final _searchController = TextEditingController();
  ({String owner, String repo})? _linkParsed;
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
    _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() => _fetch(refresh: false);

  /// 下拉刷新：保留现有列表真重拉，防重复触发。
  Future<void> _refresh() async {
    if (_refreshing || _loading) return;
    _refreshing = true;
    try {
      await _fetch(refresh: true);
    } finally {
      _refreshing = false;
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
      _revalidateCategory(category, gen);
      _prefetch();
      return;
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
        final result = await Api.instance.feed(1);
        if (!mounted || gen != _gen) return;
        setState(() {
          _items = mergePreserving(_items, result.items);
          _page = 1;
          _hasMore = result.hasMore;
          _loading = false;
        });
      } else if (category == 4) {
        // 开发者旗下产品：lhjyxy 全部仓库直达（特殊优化）。
        final items = await Api.instance.ownerRepos('lhjyxy');
        if (!mounted || gen != _gen) return;
        _categoryCache[category] = items;
        setState(() {
          _items = mergePreserving(_items, items);
          _hasMore = false;
          _supplementOffset = 0;
          _loading = false;
        });
      } else {
        final items = await Api.instance.category(_categoryIds[category]);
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
      if (refresh && _items.isNotEmpty) {
        // 下拉刷新失败保留现有内容，只提示，不闪空。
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
      if (!mounted || gen != _gen || _category != category) return;
      setState(() => _items = mergePreserving(_items, items));
      precacheRepoAvatars(context, items);
    } on ApiException {
      // 缓存已在显示，后台更新失败静默，下次刷新再试。
    }
  }

  /// 预加载：feed 后续页 + 其他分类 + 头像预取。设置开关/页数真控制，
  /// 顺序拉取不并发轰炸后端；失败静默不影响当前列表。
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
    for (var c = 1; c < _categories.length && loaded < pages; c++) {
      if (c == _category || c == 4 || _categoryCache.containsKey(c)) continue;
      final key = 'cat$c';
      if (!_prefetching.add(key)) continue;
      loaded++;
      try {
        final items = await Api.instance.category(_categoryIds[c]);
        _categoryCache[c] = items;
        if (mounted) precacheRepoAvatars(context, items.take(12));
      } on ApiException {
        // 静默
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
        final result = await Api.instance.sortedSearch(
          _categorySorts[category],
          _supplementOffset,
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
      _prefetch();
      return;
    }
    _loadingMore = true;
    try {
      final result = await Api.instance.feed(_page + 1);
      if (!mounted || category != _category || gen != _gen) return;
      setState(() {
        _items = _appendUnique(result.items);
        _page += 1;
        _hasMore = result.hasMore;
      });
      precacheRepoAvatars(context, result.items);
      _prefetch();
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } finally {
      _loadingMore = false;
    }
  }

  /// 排序方式下拉小列表（PopupMenu，选中打勾），功能与原分类一致。
  void _openSortMenu(BuildContext buttonContext) {
    tapHaptic();
    final box = buttonContext.findRenderObject() as RenderBox?;
    final navigator = Navigator.of(context);
    final navBox = navigator.context.findRenderObject() as RenderBox?;
    if (box == null || navBox == null || !box.hasSize) return;
    final point = navBox.globalToLocal(
      box.localToGlobal(box.size.bottomLeft(Offset.zero)),
    );
    navigator.push(
      AnchoredPopupRoute<void>(
        barrierLabel: '关闭',
        placement: PopupPlacement.belowPoint,
        anchorOf: () => point & Size.zero,
        builder: (_) => PopupMenu(
          items: [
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
          ],
        ),
      ),
    );
  }

  void _submitSearch() {
    final query = _searchController.text.trim();
    if (query.isEmpty) return;
    tapHaptic();
    if (parseRepoLink(query) != null) {
      openRepoLink(context, widget.state, query);
    } else {
      pushPage(context, SearchPage(state: widget.state, initialQuery: query));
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
              Text('发现开源应用', style: AppTextStyle.title1.of(context)),
              Text(
                '来自 GitHub 的最新发布与热门项目',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: context.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: SearchField(
            controller: _searchController,
            hintText: '搜索 GitHub 应用，或粘贴仓库链接',
            onChanged: (value) =>
                setState(() => _linkParsed = parseRepoLink(value)),
            onSubmitted: _submitSearch,
          ),
        ),
        if (_linkParsed != null)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.link),
            title: Text(
              '打开仓库 ${_linkParsed?.owner ?? ''}/${_linkParsed?.repo ?? ''}',
            ),
            subtitle: const Text('识别为 GitHub 仓库链接，直达详情页'),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: () =>
                openRepoLink(context, widget.state, _searchController.text),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Builder(
                    builder: (buttonContext) => Semantics(
                      button: true,
                      label: '排序方式：${_categories[_category]}，点按切换',
                      onTap: () => _openSortMenu(buttonContext),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _openSortMenu(buttonContext),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '排序方式：',
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(
                                      color:
                                          context.colorScheme.onSurfaceVariant,
                                    ),
                              ),
                              Text(
                                _categories[_category],
                                style: AppTextStyle.subheadline.of(context),
                              ),
                              const SizedBox(width: 2),
                              const GlyphIcon(Glyphs.chevronDown, size: 16),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _body(context)),
      ],
    );
  }

  Widget _body(BuildContext context) {
    if (_loading && _items.isEmpty) return const SkeletonList();
    final discoverError = _error;
    if (discoverError != null && _items.isEmpty) {
      return ErrorState(message: discoverError, onRetry: _load);
    }
    if (_items.isEmpty) {
      return EmptyState(
        glyph: AppGlyphs.compass,
        title: '暂无内容',
        subtitle: '换个分类看看，或稍后刷新',
        actionLabel: '刷新',
        onAction: _load,
      );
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
        semanticChildCount: _items.length,
        label: '下拉刷新',
        refreshingLabel: '刷新中',
        refreshing: _refreshing,
        onRefresh: _refresh,
        sliver: SliverList.builder(
          itemCount: _items.length + (_hasMore ? 3 : 1),
          itemBuilder: (context, index) {
            if (index >= _items.length) {
              if (!_hasMore) {
                return Padding(
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
                  child: Text(
                    _category == 0
                        ? '已加载全部 ${_items.length} 个，到底了'
                        : '「${_categories[_category]}」已加载 ${_items.length} 个，到底了',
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
            final repo = _items[index];
            return RepoRow(
              key: ValueKey(repo.fullName),
              repo: repo,
              state: widget.state,
              onPressed: () => pushPage(
                context,
                DetailPage(state: widget.state, repo: repo),
              ),
            );
          },
        ),
      ),
    );
  }
}

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.state,
    this.initialQuery,
    this.onClose,
  });

  final AppState state;
  final String? initialQuery;

  /// 关闭搜索回原页（独立搜索/Dock 内搜索）；为空时 pop 路由。
  final VoidCallback? onClose;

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

  /// 搜索代次：新搜索/刷新使旧翻页结果作废，防竞态串页。
  int _searchGen = 0;

  /// _view 缓存：输入（_items 实例/查询/筛选）不变时不反复全量
  /// 过滤排序；build 里多处读 _view 只算一次。
  List<Repo>? _cachedView;
  List<Repo>? _cachedViewItems;
  String _cachedViewKey = '';

  List<Repo> get _view {
    final key =
        '$_query|$_sort|$_language|$_onlyInstaller|$_strict|$_onlyDeveloper';
    final cached = _cachedView;
    if (cached != null &&
        identical(_cachedViewItems, _items) &&
        _cachedViewKey == key) {
      return cached;
    }
    final view = applySearchView(
      _query,
      _onlyDeveloper
          ? _items.where((r) => r.ownerLogin.toLowerCase() == 'lhjyxy').toList()
          : _items,
      sort: _sort,
      language: _language,
      onlyAndroidInstaller: _onlyInstaller,
      strict: _strict,
    );
    _cachedView = view;
    _cachedViewItems = _items;
    _cachedViewKey = key;
    return view;
  }

  void _openMenu(BuildContext buttonContext, List<PopupMenuItem> items) {
    tapHaptic();
    final box = buttonContext.findRenderObject() as RenderBox?;
    final navigator = Navigator.of(context);
    final navBox = navigator.context.findRenderObject() as RenderBox?;
    if (box == null || navBox == null || !box.hasSize) return;
    final point = navBox.globalToLocal(
      box.localToGlobal(box.size.bottomLeft(Offset.zero)),
    );
    navigator.push(
      AnchoredPopupRoute<void>(
        barrierLabel: '关闭',
        placement: PopupPlacement.belowPoint,
        anchorOf: () => point & Size.zero,
        builder: (_) => PopupMenu(items: items),
      ),
    );
  }

  Widget _menuButton(String label, List<PopupMenuItem> Function() items) {
    return Builder(
      builder: (buttonContext) => Semantics(
        button: true,
        label: label,
        onTap: () => _openMenu(buttonContext, items()),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openMenu(buttonContext, items()),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: AppTextStyle.subheadline.of(context)),
                const SizedBox(width: 2),
                const GlyphIcon(Glyphs.chevronDown, size: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchControls(BuildContext context) {
    final languages = <String>{
      for (final r in _items)
        if (r.language.isNotEmpty) r.language,
    }.toList()..sort();
    final filterLabel = [
      if (_strict) '严格',
      if (_onlyDeveloper) '开发者旗下',
      if (_onlyInstaller) '有安装包',
      if (_language.isNotEmpty) _language,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Row(
        children: [
          _menuButton(
            '排序：${_sort.label}',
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
          _menuButton(
            filterLabel.isEmpty ? '筛选' : '筛选：$filterLabel',
            () => [
              PopupMenuItem(
                label: '严格模式',
                checked: _strict,
                onPressed: () => setState(() => _strict = !_strict),
              ),
              PopupMenuItem(
                label: '仅开发者旗下（lhjyxy）',
                checked: _onlyDeveloper,
                onPressed: () =>
                    setState(() => _onlyDeveloper = !_onlyDeveloper),
              ),
              PopupMenuItem(
                label: '有安卓安装包',
                checked: _onlyInstaller,
                onPressed: () =>
                    setState(() => _onlyInstaller = !_onlyInstaller),
              ),
              PopupMenuItem(
                label: '全部语言',
                checked: _language.isEmpty,
                onPressed: () => setState(() => _language = ''),
              ),
              for (final lang in languages)
                PopupMenuItem(
                  label: lang,
                  checked: _language == lang,
                  onPressed: () => setState(() => _language = lang),
                ),
            ],
          ),
          const Spacer(),
          Text(
            '${_view.length} 个结果',
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// 预加载缓存：下一页搜索结果（offset → 结果），翻页先填缓存。
  final _pageCache = <int, ({List<Repo> items, int total})>{};
  final _prefetching = <int>{};

  @override
  void initState() {
    super.initState();
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      _controller.text = initial;
      _linkParsed = parseRepoLink(initial);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _search(initial, offset: 0),
      );
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing || _loading || _query.isEmpty) return;
    _refreshing = true;
    try {
      await _search(_query, offset: 0, refresh: true);
    } finally {
      _refreshing = false;
    }
  }

  void _onChanged(String value) {
    setState(() => _linkParsed = parseRepoLink(value));
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final query = value.trim();
      if (query.isEmpty) {
        _searchGen++;
        setState(() {
          _items = const [];
          _searched = false;
          _error = null;
        });
        return;
      }
      _search(query, offset: 0);
    });
  }

  Future<void> _search(
    String query, {
    required int offset,
    bool refresh = false,
  }) async {
    final gen = offset == 0 ? ++_searchGen : _searchGen;
    bool stale() => !mounted || query != _query || gen != _searchGen;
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
          _items = [..._items, ...cached.items];
          _total = cached.total;
        });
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
        final items = await Api.instance.ownerRepos(ownerQuery);
        if (stale()) return;
        setState(() {
          _items = items;
          _total = items.length;
          _loading = false;
          _searched = true;
          _error = null;
        });
        precacheRepoAvatars(context, items);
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
      final result = await Api.instance.search(query, offset);
      if (stale()) return;
      var items = result.items;
      // 白名单注入：搜旗下产品（TROOT 等）后端/GitHub 兜底仍捞不到时，
      // 拉 lhjyxy 全部仓库合并，置顶分保证搜 TROOT 第一。
      if (offset == 0 &&
          isWhitelistQuery(query) &&
          !items.any((r) => whitelistPinScore(query, r) >= 90000)) {
        try {
          final owned = await Api.instance.ownerRepos('lhjyxy');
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
      setState(() {
        _items = offset == 0
            ? mergePreserving(_items, fuzzyRank(query, items))
            : [..._items, ...items];
        _total = result.total;
        _loading = false;
        _searched = true;
        _error = null;
      });
      precacheRepoAvatars(context, items);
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
    if (const {'lhjyxy', 'lhjyxy99', '雪鉴憬潜', '开发者', '开发者旗下'}.contains(q)) {
      return 'lhjyxy';
    }
    final m = RegExp(r'^(?:user|owner):([a-z0-9-]+)$').firstMatch(q);
    return m?.group(1);
  }

  /// 预加载后续搜索页 + 头像预取（设置开关/页数真控制，顺序拉取）。
  Future<void> _prefetchSearch(String query) async {
    final settings = widget.state.settings;
    if (!settings.preloadEnabled) return;
    var offset = _items.length;
    final gen = _searchGen;
    for (var i = 0; i < settings.preloadPages.clamp(1, 3); i++) {
      if (offset >= _total) return;
      final key = offset;
      if (!_pageCache.containsKey(key) && _prefetching.add(key)) {
        try {
          final result = await Api.instance.search(query, key);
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
        offset += 30;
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
                    child: Text('搜索', style: AppTextStyle.title1.of(context)),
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
                    tooltip: '关闭搜索',
                  ),
                ],
              ),
              Text(
                '仓库名、关键词，或直接粘贴 GitHub 链接',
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
                  hintText: '搜索 GitHub 应用，如 termux',
                  onChanged: _onChanged,
                  onSubmitted: () {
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
              openLinkButton(context, widget.state),
            ],
          ),
        ),
        if (_linkParsed != null)
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.link),
            title: Text(
              '打开仓库 ${_linkParsed?.owner ?? ''}/${_linkParsed?.repo ?? ''}',
            ),
            subtitle: const Text('识别为 GitHub 仓库链接，直达详情页'),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: () =>
                openRepoLink(context, widget.state, _controller.text),
          ),
        if (_searched && _items.isNotEmpty) _searchControls(context),
        Expanded(child: _body(context)),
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
    if (!_searched) {
      return const EmptyState(
        glyph: Glyphs.search,
        title: '搜索开源应用',
        subtitle: '输入仓库名或关键词，结果来自 GitHub',
      );
    }
    final hasMore = _items.length < _total;
    if (_view.isEmpty) {
      return EmptyState(
        glyph: Glyphs.search,
        title: _items.isEmpty ? '没有找到「$_query」' : '筛选后没有结果',
        subtitle: hasMore
            ? '已加载 ${_items.length}/$_total 个，继续加载可能有符合筛选的'
            : '换个关键词试试',
        actionLabel: hasMore ? '继续加载更多' : null,
        onAction: hasMore ? () => _search(_query, offset: _items.length) : null,
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (hasMore &&
            !_loadingMore &&
            notification.metrics.pixels >
                notification.metrics.maxScrollExtent - 600) {
          _search(_query, offset: _items.length);
        }
        return false;
      },
      child: RefreshScrollView(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
        semanticChildCount: _view.length,
        label: '下拉刷新',
        refreshingLabel: '刷新中',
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
                DetailPage(state: widget.state, repo: repo),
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
    _refreshing = true;
    try {
      await state.reloadFavorites();
    } finally {
      _refreshing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final items = state.favorites.values.toList()
          ..sort((a, b) => a.fullName.compareTo(b.fullName));
        if (items.isEmpty) {
          return EmptyState(
            glyph: AppGlyphs.star,
            title: '还没有收藏',
            subtitle: '在详情页点星标收藏，方便下次找',
            actionLabel: '去发现',
            onAction: widget.onGoDiscover,
          );
        }
        return RefreshScrollView(
          controller: _scroll,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          semanticChildCount: items.length,
          label: '下拉刷新',
          refreshingLabel: '刷新中',
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: context.contentTopPadding),
                  child: SectionTitle(
                    title: '我的收藏',
                    subtitle: '共 ${items.length} 个仓库，下拉刷新',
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
                    onPressed: () =>
                        pushPage(context, DetailPage(state: state, repo: repo)),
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
