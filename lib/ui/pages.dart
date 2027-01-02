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
import '../engine/perf.dart';
import '../engine/progressive_loading.dart';
import '../engine/recommendation_adapter.dart';
import '../engine/search_logic.dart';
import '../search/concept_dictionary.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'link_open.dart';
import 'profile.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'windows_breakpoints.dart';

/// 非 ApiException 的兜底失败文案：解析/类型/落盘等异常同样
/// 必须结束 loading 并给用户可重试的错误态，不能只 catch
/// ApiException 让骨架屏永久转圈（审计 P2）。
String get _loadFailedMessage =>
    tr('加载失败，请稍后重试', 'Failed to load, please try again later');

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
  final old = {for (final r in oldItems) r.fullName.toLowerCase(): r};
  final seen = <String>{};
  return [
    for (final r in fresh)
      if (seen.add(r.fullName.toLowerCase()))
        if (old[r.fullName.toLowerCase()]?.sameContent(r) ?? false)
          old[r.fullName.toLowerCase()]!
        else
          r,
  ];
}

/// 发现页主体形态（纯判定可单测）：隐藏已安装后已加载条目
/// 全被过滤（visible 空但 items 非空）是独立空态——旧实现
/// 落进列表只剩翻页骨架行永久转圈，或「已加载全部 0 个」，
/// 用户无路可走；现在显示空态并给「继续加载」翻下一页。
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

/// 瀑布流卡边与页面边距同线：masonry 内衬 8 + 此处 4 =
/// AppPageMetrics.horizontal(12)，与头部标题/搜索/筛选
/// 同列左共线、右缘齐平；单列时卡自带 12 不再叠加。
Widget alignedRepoMasonrySliver({
  required int itemCount,
  required int columns,
  required Widget Function(int index) itemBuilder,
}) => SliverPadding(
  padding: EdgeInsets.symmetric(horizontal: columns > 1 ? 4 : 0),
  sliver: repoMasonrySliver(
    itemCount: itemCount,
    columns: columns,
    itemBuilder: itemBuilder,
  ),
);

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key, required this.state, this.headerTrailing});

  final AppState state;

  /// 横屏悬浮翻译按钮（设置开启时）：进头部行尾随流排版，
  /// 不再悬浮覆盖排序/链接造成错位（用户截图定版）。
  final Widget? headerTrailing;

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  // 首页完全一个板块（用户最新定版，覆盖此前两页同时
  // 滑动）：横竖屏都单页，搜索拉长在上面显示。
  final _scrollGroup = LinkedScrollGroup();
  late final _scroll = _scrollGroup.addAndGet();
  bool _refreshing = false;
  int _category = 0;
  int _supplementOffset = 0;
  int _supplementRound = 0;
  bool _feedDone = false;
  List<Repo> _items = const [];
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _fetching = false;
  String? _error;

  /// 预加载缓存：feed 下一页 / 其他分类，切换与翻页先填缓存再后台更新，
  /// 不整表闪空。_gen 防慢请求回来覆盖已切换的分类（刷新抽动根因之一）。
  final _feedCache = <int, ({List<Repo> items, bool hasMore})>{};
  final _categoryCache = <int, List<Repo>>{};
  final _prefetching = <String>{};
  int _gen = 0;

  /// 生效预加载计划（档位+自动降级）：关闭/下载中/登录中
  /// 全停，计费/弱网降一档。预取每步重读，改档立即生效。
  bool get _preload => widget.state.preloadPlan.enabled;

  /// 在途预取取消令牌：切分类/刷新/关档时真取消底层请求，
  /// 不只靠代次丢弃结果白花带宽（beta26 预取可取消）。
  HttpCancelToken? _prefetchToken;
  void _cancelPrefetch() {
    _prefetchToken?.cancel();
    _prefetchToken = null;
  }

  void _onStateForPrefetch() {
    if (!_preload) _cancelPrefetch();
  }

  /// 头像预热按计划预算（张数/并发/可取消）；档位关闭时
  /// 不预热，首屏头像仍由 Avatar 显示路径正常加载。
  void _warmAvatars(Iterable<Repo> repos, {HttpCancelToken? token}) {
    final plan = widget.state.preloadPlan;
    if (!plan.enabled || !mounted) return;
    // 预翻译与预加载同范围：预加载到的卡片简介低优先提前翻，
    // 滚动到时已是中文；翻译开关关/预翻译关则不翻。
    final st = widget.state.settings;
    if (st.pretranslateEnabled &&
        st.autoTranslate &&
        st.autoTranslateCards &&
        st.tabBarTranslate) {
      // 预翻译量给足：随档位（慢网已在 plan 降档）翻全部
      // 预加载卡片简介+推荐理由，缓存复用滚动不抽动。
      Translator.instance.pretranslate([
        for (final r in repos) ...[
          r.description,
          ...?widget.state.recoReasons[r.fullName.toLowerCase()],
        ],
      ], limit: pretranslateLimitForTier(plan.tier));
    }
    precacheRepoAvatars(
      context,
      repos,
      limit: plan.avatarLimit,
      concurrency: plan.avatarConcurrency,
      isCancelled: () =>
          (token?.isCancelled ?? false) || !widget.state.preloadPlan.enabled,
    );
  }

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateForPrefetch);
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
        if (mounted) _warmAvatars(_items);
      });
    }
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateForPrefetch);
    _cancelPrefetch();
    _scrollGroup.dispose();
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
    // 用户主动加载/切分类最高优先级：先取消低优先级预取，
    // 带宽与连接让给当前页。
    _cancelPrefetch();
    if (refresh) {
      _feedCache.clear();
      _categoryCache.clear();
    }
    final gen = ++_gen;
    final category = _category;
    _fetching = true;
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
      _fetching = false;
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
        if (!mounted || gen != _gen) return;
        widget.state.saveDiscoverCache(category, result.items);
        setState(() {
          _items = mergePreserving(_items, result.items);
          _page = 1;
          _feedDone = !result.hasMore;
          _supplementOffset = 0;
          _supplementRound = 0;
          _hasMore = true;
          _loading = false;
        });
      } else if (category == 4) {
        // 开发者旗下产品：lhjyxy 全部仓库直达（特殊优化）。
        final items = await withLoadFailureGrace(
          () => Api.instance.ownerRepos(
            'lhjyxy',
            searchMirror:
                widget.state.settings.mirrorEnabled &&
                widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
          ),
          wait: Duration(
            seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
          ),
          shouldContinue: () => mounted && gen == _gen,
        );
        if (!mounted || gen != _gen) return;
        widget.state.saveDiscoverCache(category, items);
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
        if (!mounted || gen != _gen) return;
        widget.state.saveDiscoverCache(category, items);
        _categoryCache[category] = items;
        setState(() {
          _items = mergePreserving(_items, items);
          _hasMore = true;
          _supplementOffset = 0;
          _loading = false;
        });
      }
      if (gen == _gen) _fetching = false;
      if (mounted) _warmAvatars(_items);
      _verifyDiscoverInstallers(gen);
      _prefetch();
    } on ApiException catch (e) {
      if (gen == _gen) _fetching = false;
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
    } catch (_) {
      if (gen == _gen) _fetching = false;
      // 非 Api 异常（解析/落盘等）同样结束 loading，不永久骨架。
      if (!mounted || gen != _gen) return;
      if (_items.isNotEmpty) {
        setState(() => _loading = false);
        showBanner(context, _loadFailedMessage, error: true);
      } else {
        setState(() {
          _error = _loadFailedMessage;
          _loading = false;
        });
      }
    }
  }

  /// 发现页（含开发者旗下产品分类）核实中条目渐进核实：
  /// 严格筛选下未知先隐藏，确认有包后原地更新上屏。
  void _verifyDiscoverInstallers(int gen) {
    if (!widget.state.settings.onlyAndroidApk) return;
    Api.instance.verifyInstallersProgressive(
      _items,
      shouldContinue: () => mounted && gen == _gen,
      onResolved: (resolved) {
        if (!mounted || gen != _gen) return;
        setState(() {
          _items = [
            for (final r in _items)
              if (r.fullName == resolved.fullName) resolved else r,
          ];
        });
      },
    );
  }

  /// 后台更新已显示的缓存分类；回来时若已切走则丢弃，只更新变化项。
  Future<void> _revalidateCategory(int category, int gen) async {
    try {
      final items = category == 4
          ? await Api.instance.ownerRepos(
              'lhjyxy',
              searchMirror:
                  widget.state.settings.mirrorEnabled &&
                  widget.state.settings.searchMirrorAuto,
              preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
            )
          : await Api.instance.category(_categoryIds[category]);
      if (!mounted || gen != _gen || _category != category) return;
      _categoryCache[category] = items;
      widget.state.saveDiscoverCache(category, items);
      setState(() => _items = mergePreserving(_items, items));
      _warmAvatars(items);
      _verifyDiscoverInstallers(gen);
    } catch (_) {
      // 缓存已在显示，后台更新失败（含非 Api 异常）静默，
      // 下次刷新再试；不让异常冒泡成未处理错误。
    }
  }

  /// 预加载与缓存结合：feed 后续页 + 相邻分类 + 头像预热，
  /// 全部按生效计划预算（省流只下一页+首屏头像，均衡下一页
  /// +相邻 1 分类，极速 3 页+全部分类）。顺序拉取不并发
  /// 轰炸；可取消（切分类/刷新/关档/下载降级真停底层）；
  /// 拉到的数据回写落盘缓存，断网/重启先显示旧的。失败静默。
  Future<void> _prefetch() async {
    final plan = widget.state.preloadPlan;
    if (!plan.enabled || !mounted) return;
    _cancelPrefetch();
    final token = _prefetchToken = HttpCancelToken();
    final gen = _gen;
    bool stale() =>
        !mounted ||
        token.isCancelled ||
        gen != _gen ||
        !widget.state.preloadPlan.enabled;
    if (_category == 0 && _hasMore) {
      for (var i = 1; i <= plan.pages; i++) {
        if (stale()) return;
        final page = _page + i;
        final key = 'feed$page';
        if (_feedCache.containsKey(page) || !_prefetching.add(key)) continue;
        try {
          final result = await Api.instance.feed(page, cancelToken: token);
          if (stale()) return;
          _feedCache[page] = result;
          // 预加载到的后续页并入落盘缓存（封顶 30）：重启/断网
          // 首页不止第一屏，滚下去也有旧内容先显示。
          if (_category == 0) {
            widget.state.saveDiscoverCache(0, [..._items, ...result.items]);
          }
          _warmAvatars(result.items, token: token);
          if (!result.hasMore) break;
        } catch (_) {
          break;
        } finally {
          _prefetching.remove(key);
        }
      }
    }
    var loaded = 0;
    for (final c in widget.state.preloadCategoryOrder(
      _category,
      categoryCount: _categories.length,
    )) {
      if (stale() || loaded >= plan.categories) break;
      if (widget.state.isDiscoverCacheFresh(c)) {
        // 新鲜缓存不重复拉，只预热头像（读盘回填内存）。
        final items = _categoryCache[c] ?? widget.state.discoverCache[c];
        if (items != null) _warmAvatars(items.take(12), token: token);
        continue;
      }
      final key = 'cat$c';
      if (!_prefetching.add(key)) continue;
      loaded++;
      try {
        final items = c == 0
            ? (await Api.instance.feed(1, cancelToken: token)).items
            : c == 4
            ? await Api.instance.ownerRepos(
                'lhjyxy',
                searchMirror:
                    widget.state.settings.mirrorEnabled &&
                    widget.state.settings.searchMirrorAuto,
                preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
                cancelToken: token,
              )
            : await Api.instance.category(_categoryIds[c], cancelToken: token);
        if (stale()) return;
        if (c != 0) _categoryCache[c] = items;
        widget.state.saveDiscoverCache(c, items);
        _warmAvatars(items.take(12), token: token);
      } catch (_) {
        // 静默：旧缓存继续显示，下次预加载再补。
      } finally {
        _prefetching.remove(key);
      }
    }
  }

  /// 追加一页并按 fullName 去重（后端 rotation 可能跨页重叠，
  /// 重复 ValueKey 会让列表构建异常、看起来像滑几下就没了）。
  List<Repo> _appendUnique(List<Repo> next) {
    final seen = _items.map((r) => r.fullName.toLowerCase()).toSet();
    return [
      ..._items,
      ...next.where((r) => seen.add(r.fullName.toLowerCase())),
    ];
  }

  String _supplementSort(String base) {
    if (_supplementRound == 0) return base;
    const sorts = ['stars', 'updated', 'recent', 'releases'];
    return sorts[(_supplementRound - 1) % sorts.length];
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _loading || _fetching) return;
    final category = _category;
    final gen = _gen;
    if (category != 0) {
      _loadingMore = true;
      try {
        final result = await withLoadFailureGrace(
          () => Api.instance.sortedSearch(
            _supplementSort(_categorySorts[category]),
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
          final before = _items.length;
          _items = _appendUnique(result.items);
          _supplementOffset += result.items.length;
          if (result.items.isEmpty ||
              _items.length == before ||
              (result.total > 0 && _supplementOffset >= result.total)) {
            _supplementRound++;
            _supplementOffset = 0;
          }
          _hasMore = true;
        });
        // 翻页新内容回写缓存（封顶 30），与预加载同一口径。
        _categoryCache[category] = _items;
        widget.state.saveDiscoverCache(category, _items);
        _warmAvatars(result.items);
      } on ApiException catch (e) {
        if (mounted) showBanner(context, e.message, error: true);
      } catch (_) {
        if (mounted) showBanner(context, _loadFailedMessage, error: true);
      } finally {
        _loadingMore = false;
        if (mounted) setState(() {});
      }
      return;
    }
    if (_feedDone) {
      _loadingMore = true;
      try {
        for (var attempt = 0; attempt < 3; attempt++) {
          final result = await withLoadFailureGrace(
            () => Api.instance.sortedSearch(
              _supplementSort('stars'),
              _supplementOffset,
            ),
            wait: Duration(
              seconds: widget.state.settings.loadFailureWaitSeconds.clamp(
                0,
                30,
              ),
            ),
            shouldContinue: () =>
                mounted && category == _category && gen == _gen,
          );
          if (!mounted || category != _category || gen != _gen) return;
          final before = _items.length;
          setState(() {
            _items = _appendUnique(result.items);
            _supplementOffset += result.items.length;
            _hasMore = true;
          });
          if (_items.length > before) break;
          _supplementRound++;
          _supplementOffset = 0;
        }
        widget.state.saveDiscoverCache(0, _items);
      } on ApiException catch (e) {
        if (mounted) showBanner(context, e.message, error: true);
      } catch (_) {
        if (mounted) showBanner(context, _loadFailedMessage, error: true);
      } finally {
        _loadingMore = false;
        if (mounted) setState(() {});
      }
      return;
    }
    // 预加载缓存命中：同步填入，不等网络、不闪加载圈。
    final cached = _feedCache.remove(_page + 1);
    if (cached != null) {
      setState(() {
        _items = _appendUnique(cached.items);
        _page += 1;
        _feedDone = !cached.hasMore;
        _hasMore = true;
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
        _feedDone = !result.hasMore;
        _hasMore = true;
      });
      widget.state.saveDiscoverCache(0, _items);
      _warmAvatars(result.items);
      _prefetch();
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } catch (_) {
      if (mounted) showBanner(context, _loadFailedMessage, error: true);
    } finally {
      _loadingMore = false;
      if (mounted) setState(() {});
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
          setState(() {
            _category = i;
            _supplementOffset = 0;
            _supplementRound = 0;
            _page = 1;
            _feedDone = false;
            // 目标分类无缓存：清旧列表出骨架，不让旧分类
            // 内容顶着新分类名显示（同类状态不一致）。
            final hasCache =
                _categoryCache.containsKey(i) ||
                (widget.state.discoverCache[i]?.isNotEmpty ?? false);
            if (!hasCache && i != 0) {
              _items = const [];
              _loading = true;
              _hasMore = false;
            }
          });
          _load();
        },
      ),
  ];

  /// 种类品类菜单：只放种类（文件/浏览器/音乐/视频/笔记等），
  /// 不重复排序菜单的推荐/趋势/最新/最受欢迎，也不混入
  /// 仅安卓/隐藏已安装等筛选开关——排序归左边排序按钮，
  /// 开关归设置/搜索筛选。点种类进统一搜索页主题召回。
  List<PopupMenuItem> _kindMenuItems() {
    const groups = <(String, String, List<(String, String, String)>)>[
      (
        '常用',
        'Common',
        [
          ('文件', 'Files', 'file-manager'),
          ('浏览器', 'Browser', 'browser'),
          ('笔记', 'Notes', 'notes'),
          ('阅读', 'Reading', 'ebook-reader'),
        ],
      ),
      (
        '媒体',
        'Media',
        [
          ('音乐', 'Music', 'music-player'),
          ('视频', 'Video', 'video-player'),
          ('图片', 'Photos', 'photo-gallery'),
          ('下载', 'Downloader', 'downloader'),
        ],
      ),
      (
        '效率与隐私',
        'Productivity & Privacy',
        [
          ('效率', 'Productivity', 'productivity'),
          ('隐私', 'Privacy', 'privacy'),
          ('密码', 'Passwords', 'password-manager'),
          ('网络', 'Networking', 'networking'),
        ],
      ),
      (
        '更多',
        'More',
        [
          ('人工智能', 'AI', 'artificial-intelligence'),
          ('开发工具', 'Dev Tools', 'developer-tools'),
          ('游戏', 'Games', 'game'),
          ('工具', 'Tools', 'android-app'),
        ],
      ),
    ];
    return [
      for (final (group, groupEn, items) in groups)
        for (var i = 0; i < items.length; i++)
          PopupMenuItem(
            label: tr(items[i].$1, items[i].$2),
            section: i == 0
                ? PopupMenuSection(title: tr(group, groupEn))
                : null,
            onPressed: () => openSearchPage(
              context,
              widget.state,
              initialTopic: items[i].$3,
            ),
          ),
    ];
  }

  /// 筛选小菜单：只放开关（仅安卓/隐藏已安装），与排序、
  /// 种类各拉各的小菜单，不混排重复。
  List<PopupMenuItem> _filterMenuItems() {
    final settings = widget.state.settings;
    return [
      PopupMenuItem(
        label: tr('仅显示有安装包', 'Has installer only'),
        checked: settings.onlyAndroidApk,
        keepsOpen: true,
        onPressed: () => widget.state.updateSettings(
          (st) => st.onlyAndroidApk = !st.onlyAndroidApk,
        ),
      ),
      PopupMenuItem(
        label: tr('词库近义词扩展', 'Thesaurus expansion'),
        checked: settings.searchThesaurus,
        keepsOpen: true,
        onPressed: () => widget.state.updateSettings(
          (st) => st.searchThesaurus = !st.searchThesaurus,
        ),
      ),
      PopupMenuItem(
        label: tr('多语种扩展搜索', 'Multilingual expansion'),
        checked: settings.searchMultilingual,
        keepsOpen: true,
        onPressed: () => widget.state.updateSettings(
          (st) => st.searchMultilingual = !st.searchMultilingual,
        ),
      ),
      PopupMenuItem(
        label: tr('模糊/纠错召回', 'Fuzzy/typo recall'),
        checked: settings.searchFuzzy,
        keepsOpen: true,
        onPressed: () => widget.state.updateSettings(
          (st) => st.searchFuzzy = !st.searchFuzzy,
        ),
      ),
      PopupMenuItem(
        label: tr('隐藏已安装', 'Hide installed'),
        checked: settings.hideInstalledHome,
        keepsOpen: true,
        onPressed: () => widget.state.updateSettings(
          (st) => st.hideInstalledHome = !st.hideInstalledHome,
        ),
      ),
    ];
  }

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
    final size = MediaQuery.sizeOf(context);
    // Windows 桌面按窗口宽分档（不按横竖屏）：宽窗标题/
    // 搜索/筛选一行命令头，窄窗才堆叠，避免高窄窗三行占高、
    // 宽矮窗反而挤一行。
    final wideHeader = size.width >= WindowsBreakpoints.twoPane;
    final searchEntry = Semantics(
      button: true,
      label: tr('打开搜索', 'Open search'),
      onTap: _openSearch,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openSearch,
        child: AbsorbPointer(
          child: GlassSurface(
            layer: GlassLayer.control,
            radius: AppCorner.full,
            clip: true,
            color: context.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.45,
            ),
            child: SearchField(
              fill: const Color(0x00000000),
              hintText: tr('搜索或跳转链接', 'Search or open link'),
            ),
          ),
        ),
      ),
    );
    final sortButton = GlassMenuButton(
      label: _categories[_category],
      semanticLabel: tr(
        '排序方式：${_categories[_category]}，点按切换',
        'Sort by: ${_categories[_category]}, tap to switch',
      ),
      items: _sortMenuItems,
    );
    // 水滴水面液态玻璃：排序+种类+筛选三胶囊同 GooSurface，
    // 按压膨胀相邻融合（组件库 GooSurface/GooPane）。
    final sortFilterGoo = GooSurface(
      glass: LiquidGlassStyle.regular(context.colorScheme),
      color: context.colorScheme.surfaceContainerHighest,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          sortButton,
          const SizedBox(width: AppSpace.sm),
          GlassMenuButton(
            label: tr('种类', 'Categories'),
            semanticLabel: tr('种类品类，点按打开菜单', 'Categories, tap to open menu'),
            items: _kindMenuItems,
          ),
          const SizedBox(width: AppSpace.sm),
          GlassMenuButton(
            // 筛选只显示「筛选」，不带圆点数字（用户定版）。
            label: tr('筛选', 'Filter'),
            semanticLabel: tr('筛选开关，点按打开菜单', 'Filters, tap to open menu'),
            items: _filterMenuItems,
          ),
        ],
      ),
    );
    final filterButton = sortFilterGoo;
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 横屏头部合并一行：标题+搜索+排序同行，右侧不留
        // 大片空白，列表上移铺满（横屏高度少不堆三行）。
        if (wideHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              context.contentTopPadding,
              AppPageMetrics.horizontal,
              6,
            ),
            child: Row(
              children: [
                Flexible(
                  child: ShrinkingTitle(
                    tr('发现', 'Discover'),
                    style: AppTextStyle.title2.of(context),
                    maxWrapLines: 2,
                  ),
                ),
                const SizedBox(width: AppSpace.md),
                if (widget.state.settings.showHomeSearchBox) ...[
                  // 桌面搜索框限宽左对齐，不随窗口拉满整行；
                  // 筛选组靠右，中间留白是命令栏常态。
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: searchEntry,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  openLinkButton(context, widget.state),
                  const SizedBox(width: AppSpace.sm),
                ] else
                  const Spacer(),
                filterButton,
                const SizedBox(width: AppSpace.sm),
                // 桌面显式刷新入口（不靠下拉手势）。
                IconButton(
                  onPressed: _refresh,
                  icon: const GlyphIcon(AppGlyphs.refresh),
                  tooltip: tr('刷新', 'Refresh'),
                ),
                if (widget.headerTrailing != null) ...[
                  const SizedBox(width: AppSpace.sm),
                  widget.headerTrailing!,
                ],
              ],
            ),
          )
        else ...[
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              context.contentTopPadding,
              AppPageMetrics.horizontal,
              0,
            ),
            child: Text(
              tr('发现开源应用', 'Discover open source applications'),
              style: AppTextStyle.title2.of(context),
              maxLines: 3,
            ),
          ),
          if (widget.state.settings.showHomeSearchBox)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppPageMetrics.horizontal,
                6,
                AppPageMetrics.horizontal,
                4,
              ),
              // 与搜索页同一行版式：同一提示词 + 同一链接按钮；
              // 搜索框本身只作入口（AbsorbPointer 不在主页打字），
              // 点按进统一搜索页，逻辑与标签栏搜索完全一致。
              child: Row(
                children: [
                  Expanded(child: searchEntry),
                  const SizedBox(width: AppSpace.sm),
                  openLinkButton(context, widget.state),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              0,
              AppPageMetrics.horizontal,
              6,
            ),
            child: Row(
              children: [
                // 不再加「排序方式：」说明占宽，三胶囊整行不溢出。
                Flexible(child: filterButton),
                const Spacer(),
                IconButton(
                  onPressed: _refresh,
                  icon: const GlyphIcon(AppGlyphs.refresh),
                  tooltip: tr('刷新', 'Refresh'),
                ),
              ],
            ),
          ),
        ],
      ],
    );
    // 首页完全一个板块（用户最新定版）：横屏也不分两页，
    // 标题/搜索/排序直接拉长在上面一行显示（搜索 Expanded
    // 占满剩余宽），下面整块软件列表；竖屏头部进 sliver。
    Widget body(Widget h) => widget.state.settings.hideInstalledHome
        ? ValueListenableBuilder<int>(
            valueListenable: widget.state.installedRevision,
            builder: (context, _, _) => _body(context, h),
          )
        : _body(context, h);
    return body(header);
  }

  /// 可见列表过滤只写一处（隐藏已安装/仅安卓 APK）。
  List<Repo> _visibleItems() {
    // 首页隐藏已安装（设置单独开关，默认关）：只过滤显示，
    // 不动已加载数据，关开关立即恢复。
    final installedKeys = widget.state.settings.hideInstalledHome
        ? widget.state.installedRepoKeys
        : const <String>{};
    var visible = widget.state.settings.hideInstalledHome
        ? _items
              .where((r) => !installedKeys.contains(r.fullName.toLowerCase()))
              .toList()
        : _items;
    // 仅显示有安卓 APK（默认开，用户定版）：只留已确认
    // 有包，核实中不误放行，核实确认后渐进上屏。
    if (widget.state.settings.onlyAndroidApk) {
      visible = visible.where((r) => r.hasAndroidInstaller).toList();
    }
    return visible;
  }

  Widget _body(BuildContext context, Widget header) {
    final visible = _visibleItems();
    // 列数统一口径（批D gridColumnsForPage）：整页占宽、
    // 横屏侧栏预留 220；骨架与真实列表共用此列数。
    final columns = gridColumnsForPage(
      context,
      setting: widget.state.settings.gridColumns,
      sidebarReserve: widget.state.settings.landscapeDockMode != 'bottom',
    );
    // 帧率优先（用户定版）：主页/搜索不做重推荐评分，
    // 保持原序；只在点开软件后的相关推荐视频页下滑时
    // 才评分参考（detail rankReco）。
    switch (discoverBodyKind(
      loading: _loading,
      hasError: _error != null,
      itemCount: _items.length,
      visibleCount: visible.length,
    )) {
      case DiscoverBodyKind.skeleton:
        return Column(
          children: [
            header,
            Expanded(child: SkeletonList(columns: columns)),
          ],
        );
      case DiscoverBodyKind.error:
        return Column(
          children: [
            header,
            Expanded(
              child: ErrorState(message: _error!, onRetry: _load),
            ),
          ],
        );
      case DiscoverBodyKind.empty:
        return Column(
          children: [
            header,
            Expanded(
              child: EmptyState(
                glyph: AppGlyphs.compass,
                title: tr('暂无内容', 'No content yet'),
                subtitle: tr(
                  '换个分类看看，或稍后刷新',
                  'Change the category to see it, or refresh it later',
                ),
                actionLabel: tr('刷新', 'Refresh'),
                onAction: _load,
              ),
            ),
          ],
        );
      case DiscoverBodyKind.allHidden:
        // 已加载的全是已安装且被隐藏：空态说明 + 继续加载下一页
        // （没有下一页就给刷新），不留骨架行死转。
        return Column(
          children: [
            header,
            Expanded(
              child: EmptyState(
                glyph: AppGlyphs.compass,
                title: tr('已加载的都已安装', 'Everything loaded is already installed'),
                subtitle: tr(
                  '已按设置隐藏已安装应用；继续加载可看更多未安装的',
                  'Installed apps are hidden per your settings; '
                      'load more to see others',
                ),
                actionLabel: _hasMore
                    ? tr('继续加载', 'Load more')
                    : tr('刷新', 'Refresh'),
                onAction: _hasMore ? _loadMore : _load,
              ),
            ),
          ],
        );
      case DiscoverBodyKind.list:
        break;
    }
    // 列数已在上方统一算一次（骨架/列表共用）。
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
        // 预构建缓存区统一参数，帧率优先少预建卡。
        scrollCacheExtent: ScrollCacheExtent.pixels(unifiedListCacheExtent),
        padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
        semanticChildCount: visible.length,
        label: tr('刷新', 'Refresh'),
        refreshingLabel: tr('刷新中', 'Refreshing'),
        refreshing: _refreshing,
        onRefresh: _refresh,
        sliver: SliverMainAxisGroup(
          slivers: [
            SliverToBoxAdapter(child: header),
            // 瀑布流：每列独立高度，矮卡下无行对齐留白。
            alignedRepoMasonrySliver(
              itemCount: visible.length,
              columns: columns,
              itemBuilder: (i) {
                final repo = visible[i];
                return RepoRow(
                  key: ValueKey(repo.fullName),
                  repo: repo,
                  state: widget.state,
                  compact: columns > 1,
                  onPressed: () => pushPage(
                    context,
                    () => DetailPage(state: widget.state, repo: repo),
                  ),
                );
              },
            ),
            if (!_hasMore)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppPageMetrics.horizontal,
                    16,
                    AppPageMetrics.horizontal,
                    8,
                  ),
                  child: Text(
                    _category == 0
                        ? tr(
                            '已加载 ${visible.length} 个，继续下滑加载更多',
                            'All ${visible.length} have been loaded, that’s it',
                          )
                        : tr(
                            '「${_categories[_category]}」已加载 ${visible.length} 个，继续下滑加载更多',
                            '"${_categories[_category]}"has been loaded ${visible.length}, it’s over',
                          ),
                    textAlign: TextAlign.center,
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: context.colorScheme.onSurfaceVariant),
                  ),
                ),
              )
            else
              // 续载骨架与列表同列（批D），一行占满各列。
              alignedRepoMasonrySliver(
                itemCount: columns,
                columns: columns,
                itemBuilder: (index) =>
                    RepoSkeletonRow(index: index, compact: columns > 1),
              ),
          ],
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
  // 横屏两页不联动（只有首页同时拖动）：左页固定不滑动，
  // 右页结果列表独立滑动。
  final _scrollGroup = LinkedScrollGroup();
  late final _scroll = _scrollGroup.addAndGet();
  late final _homeScroll = _scrollGroup.addAndGet();
  bool _refreshing = false;
  double _headerCollapse = 0;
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
  late SearchSort _sort;

  String _language = '';
  bool _onlyInstaller = false;
  bool _strict = false;
  bool _onlyDeveloper = false;

  /// 核实进行中（ValueNotifier：筛选 sheet 是独立路由，页面 setState
  /// 刷不到它，sheet 内副标题靠监听它实时从「核实中」切回常态）。
  final _verifyingInstaller = ValueNotifier<bool>(false);

  /// dispose 后异步核实循环的 finally 不得再写已 dispose 的
  /// notifier（写已释放 ChangeNotifier 直接抛错，审计 P2）；
  /// 所有写入经 [_setVerifying] 守卫。
  bool _disposed = false;

  void _setVerifying(bool value) {
    if (!_disposed) _verifyingInstaller.value = value;
  }

  /// 服务端已消费条数（下一页 offset）。与 _items.length 分开记：
  /// 白名单注入多出条目、跨页去重少掉条目时，用显示条数当 offset
  /// 会跳页或反复拉同一页。
  int _loadedOffset = 0;

  /// 服务端已返回空页：total 仍大于已加载时也不再无限拉同一页
  /// （骨架行永久转圈）。新搜索时复位。
  bool _exhausted = false;

  /// 续载防无限空转：连续批次零新增（全是跨页重复）计数，
  /// 满 3 批判枯竭。融合池 total 哨兵恒保 hasMore 时，
  /// 旧实现下滑无限拉重复页烧配额永不停。
  int _emptyContinuationStreak = 0;

  /// 预取已武装键（query|offset|代次）：接近底部才触发且
  /// 同一位置只触发一次，滚动通知连发不反复取消重启预取。
  String _prefetchArmedKey = '';
  String _autoFillKey = '';

  /// 安装包核实结果缓存（fullName 小写 → 有无 APK）与本轮失败集：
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

  void _clearFilters() {
    // 清除口径统一（83）：「清除全部」与逐个移除 chip
    // 同一语义——本次筛选全清（含主题/相关场景），清了
    // 场景且已搜索就按普通词重搜（旧实现只清标记不重搜，
    // 结果仍是主题召回、chip 却没了，口径不一致）。
    // 全局项（onlyAndroidApk 默认、翻译搜索、排序）不
    // 属于本次筛选：不静默改落盘（复核定版），只在筛选
    // 开关/设置里显式改；计数也不含全局项。
    final hadScene = _topic.isNotEmpty || _related != null;
    _searchGen++;
    _cancelSearch();
    _pageCache.clear();
    _cancelPrefetch();
    setState(() {
      _strict = false;
      _onlyDeveloper = false;
      _onlyInstaller = false;
      _language = '';
      _minStars = 0;
      _updatedDays = 0;
      _topic = '';
      _related = null;
    });
    if (hadScene && _searched && _query.isNotEmpty) {
      _search(_query, offset: 0);
    }
  }

  /// 搜索代次：新搜索/刷新使旧翻页结果作废，防竞态串页。
  int _searchGen = 0;

  /// 在途搜索预取取消令牌：新查询/关档真取消底层请求。
  HttpCancelToken? _prefetchToken;
  void _cancelPrefetch() {
    _prefetchToken?.cancel();
    _prefetchToken = null;
  }

  /// 主搜索取消令牌（批B追加）：按搜索代次建，新搜索/
  /// 清词/清筛选/dispose 时 cancel，旧搜索真断底层
  /// 请求不烧配额抢带宽（旧实现只靠代次丢弃结果）。
  /// 翻页与本代主搜索共用同一令牌，新代一并取消。
  HttpCancelToken? _searchToken;
  void _cancelSearch() {
    _searchToken?.cancel();
    _searchToken = null;
  }

  void _onStateForPrefetch() {
    if (!widget.state.preloadPlan.enabled) _cancelPrefetch();
  }

  void _warmAvatars(Iterable<Repo> repos, {HttpCancelToken? token}) {
    final plan = widget.state.preloadPlan;
    if (!plan.enabled || !mounted) return;
    // 搜索预加载同批预翻译（此前搜索页没接）：量随档位，
    // 慢网 plan 已降档；搜索排序不压制，只提前翻简介。
    final st = widget.state.settings;
    if (st.pretranslateEnabled &&
        st.autoTranslate &&
        st.autoTranslateCards &&
        st.tabBarTranslate) {
      Translator.instance.pretranslate(
        repos.map((r) => r.description),
        limit: pretranslateLimitForTier(plan.tier),
      );
    }
    precacheRepoAvatars(
      context,
      repos,
      limit: plan.avatarLimit,
      concurrency: plan.avatarConcurrency,
      isCancelled: () =>
          (token?.isCancelled ?? false) || !widget.state.preloadPlan.enabled,
    );
  }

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
      onlyAndroidInstaller: _onlyInstaller,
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

  /// 「有安卓安装包」真核实：未知条目逐个查 Release 有无 APK，
  /// 核实到的回填 hasAndroidInstaller 后才进筛选结果；
  /// 没核实/没有的一律不显示，不再假筛选。
  Future<void> _verifyInstallers() async {
    if (_verifyingInstaller.value) return;
    bool pending(Repo r) =>
        r.installerUnknown &&
        !r.hasAndroidInstaller &&
        !_installerVerifyFailed.contains(r.fullName.toLowerCase());
    // 核实并发限可见（结构性提速）：按上屏序（可见区在前）
    // 分批核实、6 路并发，批间让一帧给滚动；不再串行逐个
    // 等满，也不再整表齐发抢带宽/限流。
    if (!_items.any(pending)) return;
    _setVerifying(true);
    if (mounted) setState(() {});
    final gen = _searchGen;
    try {
      while (mounted && _onlyInstaller && gen == _searchGen) {
        // 核实按安卓信号优先（有包先确认上屏），同分保原序。
        final pendingSorted = _items.where(pending).toList();
        final order = {
          for (var i = 0; i < pendingSorted.length; i++)
            pendingSorted[i].fullName: i,
        };
        pendingSorted.sort((a, b) {
          final c = installerVerifyPriority(b)
              .compareTo(installerVerifyPriority(a));
          return c != 0 ? c : order[a.fullName]!.compareTo(order[b.fullName]!);
        });
        final batch = pendingSorted.take(24).toList();
        if (batch.isEmpty) break;
        var next = 0;
        Future<void> worker() async {
          while (next < batch.length) {
            if (!mounted || !_onlyInstaller || gen != _searchGen) return;
            final repo = batch[next++];
            final key = repo.fullName.toLowerCase();
            bool has;
            final cached = _installerVerifiedCache[key];
            if (cached != null) {
              has = cached;
            } else {
              // 直查 Release 而非 verifyAndroidInstaller：后者把核实失败
              // 也返回 false，失败会被误标「没有安装包」永久隐藏；
              // 这里失败保留未知（记失败集防续跑死循环），重开筛选重试。
              try {
                has = await Api.instance.verifyAndroidInstallerOrThrow(
                  repo.owner,
                  repo.repoName,
                );
              } catch (_) {
                _installerVerifyFailed.add(key);
                continue;
              }
              if (_installerVerifiedCache.length >= 200) {
                _installerVerifiedCache.remove(
                  _installerVerifiedCache.keys.first,
                );
              }
              _installerVerifiedCache[key] = has;
            }
            if (!mounted || gen != _searchGen) return;
            setState(() {
              _items = [
                for (final r in _items)
                  if (r.fullName == repo.fullName)
                    r.copyWith(
                      hasAndroidInstaller: has,
                      installerUnknown: false,
                    )
                  else
                    r,
              ];
            });
          }
        }

        await Future.wait([
          for (var i = 0; i < installerVerifyConcurrency; i++) worker(),
        ]);
        // 批间让帧：滚动/动画优先，后续批次不抢帧。
        await WidgetsBinding.instance.endOfFrame;
      }
    } finally {
      _setVerifying(false);
      if (mounted) setState(() {});
      // 核实中关掉又打开/翻页新条目到达时旧循环退出后无人重启：
      // 仍有待核实（失败集除外）就续跑。
      if (mounted && _onlyInstaller && _items.any(pending)) {
        _verifyInstallers();
      } else if (mounted &&
          _onlyInstaller &&
          _searched &&
          !_loadingMore &&
          !_exhausted &&
          _loadedOffset < _total &&
          _view.length < 12) {
        // 核实完可见仍太少（全未知/全无包）：自动续载扩池，
        // 不等用户点「继续加载更多」、不空屏假死。
        _autoFillKey = '';
        _search(_query, offset: _loadedOffset);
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
        const SizedBox(width: AppSpace.sm),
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
              title: Text(title, maxLines: 3, softWrap: true),
              subtitle: Text(subtitle),
              trailing: Switch(value: value, onChanged: onChanged),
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
                  title: ShrinkingTitle(
                    _activeFilterCount == 0
                        ? tr('筛选', 'Filter')
                        : tr(
                            '筛选（已选 $_activeFilterCount 项）',
                            'Filter ($_activeFilterCount items selected)',
                          ),
                    maxWrapLines: 2,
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
                          tr('有安卓安装包', 'There is an Android APK package'),
                          verifying
                              ? tr(
                                  '正在逐个核实发布版…',
                                  'Verifying Release one by one...',
                                )
                              : tr(
                                  '只显示已确认带 APK 的仓库',
                                  'Only show repositories with confirmed APKs',
                                ),
                          _onlyInstaller,
                          (v) {
                            apply(() => _onlyInstaller = v);
                            widget.state.updateSettings(
                              (st) => st.onlyAndroidApk = v,
                            );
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
                        tr('词库近义词扩展', 'Thesaurus expansion'),
                        tr('近义词一起搜，默认开', 'Search synonyms too, on by default'),
                        widget.state.settings.searchThesaurus,
                        (v) {
                          widget.state.updateSettings(
                            (st) => st.searchThesaurus = v,
                          );
                          apply(() {});
                          if (_query.isNotEmpty) _search(_query, offset: 0);
                        },
                      ),
                      switchRow(
                        tr('多语种扩展搜索', 'Multilingual expansion'),
                        tr(
                          '译成常见外语逐种搜，默认开',
                          'Search in common languages, on by default',
                        ),
                        widget.state.settings.searchMultilingual,
                        (v) {
                          widget.state.updateSettings(
                            (st) => st.searchMultilingual = v,
                          );
                          apply(() {});
                          if (_query.isNotEmpty) _search(_query, offset: 0);
                        },
                      ),
                      switchRow(
                        tr('模糊/纠错召回', 'Fuzzy/typo recall'),
                        tr('错一字母也能搜到，默认开', 'Tolerates typos, on by default'),
                        widget.state.settings.searchFuzzy,
                        (v) {
                          widget.state.updateSettings(
                            (st) => st.searchFuzzy = v,
                          );
                          apply(() {});
                          if (_query.isNotEmpty) _search(_query, offset: 0);
                        },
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
    // prism Chip 现成件（自带删除叉），不手拼胶囊。
    return Semantics(
      button: true,
      label: tr('移除筛选 $label', 'Remove filter $label'),
      onTap: onRemove,
      // prism Chip 视觉高 44，热区补 48（批D）。
      child: MinTouchTarget(
        child: Chip(
          label: label,
          onDeleted: () {
            tapHaptic();
            onRemove();
          },
        ),
      ),
    );
  }

  Widget _searchControls(BuildContext context) {
    final chips = <Widget>[
      if (_topic.isNotEmpty)
        _filterChip(tr('主题 $_topic', 'Topic $_topic'), () {
          setState(() => _topic = '');
          _searchGen++;
          _pageCache.clear();
          _cancelPrefetch();
          if (_searched) _search(_query, offset: 0);
        }),
      if (_related != null)
        _filterChip(
          tr('与 ${_related!.repoName} 相关', 'Related to ${_related!.repoName}'),
          () {
            setState(() => _related = null);
            _searchGen++;
            _pageCache.clear();
            _cancelPrefetch();
            if (_searched) _search(_query, offset: 0);
          },
        ),
      if (_onlyInstaller)
        _filterChip(
          _verifyingInstaller.value
              ? tr('正在核实安装包', 'Verifying APK package')
              : tr('有安装包', 'There is an APK package'),
          () {
            // 清除筛选只清本地，不落盘改全局设置。
            setState(() => _onlyInstaller = false);
          },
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
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        0,
        AppPageMetrics.horizontal,
        8,
      ),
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
                      onPressed: () {
                        setState(() => _sort = sort);
                        widget.state.updateSettings(
                          (st) => st.searchSort = sort.name,
                        );
                      },
                    ),
                ],
              ),
              const SizedBox(width: AppSpace.lg),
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
              const SizedBox(width: AppSpace.sm),
              // 计数占剩余宽缩字/换行完整显示（截图根治）：旧
              // Spacer+Text 无 Flexible，计数撑爆 Row 右侧裁切。
              Expanded(
                child: ShrinkingTitle(
                  !_searched
                      ? tr('筛选与排序将应用于结果', 'Filters and sort apply to results')
                      : '${tr('已搜索到 ${_items.length} 个 · 显示 ${_view.length} 个', 'Found ${_items.length} · showing ${_view.length}')}'
                            '${_searchSource.startsWith('mirror:') ? tr(' · 镜像 ${_searchSource.substring(7)}', '· Mirror ${_searchSource.substring(7)}') : ''}',
                  maxWrapLines: 3,
                  textAlign: TextAlign.right,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: context.colorScheme.onSurfaceVariant),
                ),
              ),
            ],
          ),
          if (chips.isNotEmpty)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Row(
                children: [
                  for (var i = 0; i < chips.length; i++) ...[
                    if (i > 0) const SizedBox(width: AppSpace.sm),
                    chips[i],
                  ],
                  const SizedBox(width: AppSpace.sm),
                  _filterChip(tr('清除全部', 'Clear all'), _clearFilters),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 预加载缓存：下一页搜索结果，键含查询/主题/相关/线路
  /// 上下文（只按 offset 会串旧主题页），翻页先填缓存。
  final _pageCache = <String, ({List<Repo> items, int total, String source})>{};
  final _prefetching = <String>{};

  String _pageKey(String query, int offset) {
    final st = widget.state.settings;
    return '$query|$_topic|${_related?.fullName ?? ''}|'
        '${st.autoTranslate && st.translationSearch}|'
        '${st.mirrorEnabled && st.searchMirrorAuto}|'
        '${st.mirrorTemplate}|$offset';
  }

  void _onInstalledRevision() {
    // 识别/关联变化后重算隐藏已安装过滤（卡片自身也监听）。
    if (mounted && widget.state.settings.hideInstalledSearch) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onStateForPrefetch);
    widget.state.installedRevision.addListener(_onInstalledRevision);
    _scroll.addListener(_onSearchScroll);
    _homeScroll.addListener(_onSearchScroll);
    _onlyInstaller = widget.state.settings.onlyAndroidApk;
    // Issue #5：记住上次搜索排序，不每次回相关度。
    _sort = SearchSort.values.firstWhere(
      (e) => e.name == widget.state.settings.searchSort,
      orElse: () => SearchSort.relevance,
    );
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
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _search(_linkSearchQuery(initial)!, offset: 0),
        );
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
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _hotTerms = const [];
        _hotSource = '';
        _hotLoaded = false;
        _hotLoading = false;
        _hotError = _loadFailedMessage;
      });
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateForPrefetch);
    _cancelPrefetch();
    _cancelSearch();
    widget.state.installedRevision.removeListener(_onInstalledRevision);
    _scroll.removeListener(_onSearchScroll);
    _homeScroll.removeListener(_onSearchScroll);
    _debounce?.cancel();
    _controller.dispose();
    _scrollGroup.dispose();
    _disposed = true;
    _verifyingInstaller.dispose();
    super.dispose();
  }

  void _onSearchScroll() {
    // 空态/短内容不可滚时不收起头部：此前没搜索就能
    // overscroll 触发收起、内容与搜索框重叠残影且
    // 滑不回去。内容真超过一屏（maxScrollExtent>48）
    // 才按偏移收起。
    double usable(ScrollController c) =>
        c.hasClients && c.position.maxScrollExtent > 48 ? c.offset : 0;
    final offset = [
      usable(_scroll),
      usable(_homeScroll),
    ].fold(0.0, (a, b) => a > b ? a : b);
    final collapse = (offset / 140).clamp(0.0, 1.0);
    if ((collapse - _headerCollapse).abs() > 0.01 && mounted) {
      setState(() => _headerCollapse = collapse);
    }
  }

  void _backToTop() {
    tapHaptic();
    for (final c in [_scroll, _homeScroll]) {
      if (c.hasClients) {
        c.animateTo(
          0,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOut,
        );
      }
    }
  }

  /// 链接直接搜（含开发者 owner/repo），不点跳转。
  String? _linkSearchQuery(String value) {
    final link = parseRepoLink(value);
    if (link != null) return '${link.owner}/${link.repo}';
    final owner = parseOwnerLink(value);
    if (owner != null) return 'user:$owner';
    return null;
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
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final query = value.trim();
      if (query.isEmpty) {
        // 清词即搜索会话结束：清会话搜索类别。
        widget.state.recoClearSessionSearch();
        _searchGen++;
        _cancelSearch();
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
      _search(_linkSearchQuery(query) ?? query, offset: 0);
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
    // 新查询最高优先级：取消旧查询的低优先级预取。
    if (offset == 0) _cancelPrefetch();
    // 推荐埋点：搜类别词记 searchIntent（填会话搜索类别，
    // 解除同类满足压制）；相关场景/刷新/翻页不记，普通
    // 软件名在状态层不命中类别自动跳过。
    if (offset == 0 && !refresh && _related == null) {
      widget.state.recoSearchIntent(query, topic: _topic);
    }
    final gen = offset == 0 ? ++_searchGen : _searchGen;
    // 新代取消旧代在途主搜索/模糊补召回/ownerRepos；
    // 翻页沿用本代令牌（无则补建，如缓存页后翻页）。
    if (offset == 0) _cancelSearch();
    final searchToken = _searchToken ??= HttpCancelToken();
    bool stale() => !mounted || query != _query || gen != _searchGen;
    if (offset == 0) {
      _loadedOffset = 0;
      _exhausted = false;
      _emptyContinuationStreak = 0;
      _prefetchArmedKey = '';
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
      final cached = _pageCache.remove(_pageKey(query, offset));
      if (cached != null && query == _query) {
        setState(() {
          final beforeCount = _items.length;
          _items = _appendUnique(cached.items);
          _total = cached.total;
          _loadedOffset = offset + cached.items.length;
          if (cached.items.isEmpty) _exhausted = true;
          _emptyContinuationStreak = _items.length > beforeCount
              ? 0
              : _emptyContinuationStreak + 1;
          if (_emptyContinuationStreak >= 3) _exhausted = true;
        });
        // 缓存页新条目同样要核实安装包（此前漏触发，筛选下新页
        // 未知条目永远不显示）。
        if (_onlyInstaller) _verifyInstallers();
        // 预取改接近底部触发（见列表滚动通知），不在每页
        // 到达后立刻预取烧搜索预算（匿名连搜误报根因之一）。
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
            searchMirror:
                widget.state.settings.mirrorEnabled &&
                widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
            cancelToken: searchToken,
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
        // 历史只在提交时记（79）：防抖自动搜的中间词不入账。
        _warmAvatars(items);
        if (_onlyInstaller) _verifyInstallers();
      } on ApiException catch (e) {
        if (stale()) return;
        setState(() {
          _error = e.message;
          _loading = false;
          _searched = true;
        });
      } catch (_) {
        if (stale()) return;
        setState(() {
          _error = _loadFailedMessage;
          _loading = false;
          _searched = true;
        });
      } finally {
        if (gen == _searchGen) _loadingMore = false;
      }
      return;
    }
    // 渐进上屏状态：首帧增量替换旧查询结果，其后已上屏
    // 顺序冻结、只追加新条目（首屏不跳动不重排）；终局
    // 同样冻结合并，续载融合不坏。
    var partialApplied = false;
    List<Repo> rankForDisplay(List<Repo> raw) =>
        (_topic.isNotEmpty || _related != null) ? raw : fuzzyRank(query, raw);
    void applyPartial(({List<Repo> items, int total, String source}) partial) {
      if (stale() || partial.items.isEmpty) return;
      setState(() {
        if (offset == 0 && !partialApplied) {
          _items = mergePreserving(const [], rankForDisplay(partial.items));
        } else {
          _items = mergeFrozenFirst(_items, rankForDisplay(partial.items));
        }
        partialApplied = true;
        _searchSource = partial.source;
        _loading = false;
        _searched = true;
        _error = null;
      });
      if (_onlyInstaller) _verifyInstallers();
    }

    try {
      final result = await withLoadFailureGrace(
        () => Api.instance.search(
          query,
          offset,
          translationSearch:
              widget.state.settings.autoTranslate &&
              widget.state.settings.translationSearch,
          searchMirror:
              widget.state.settings.mirrorEnabled &&
              widget.state.settings.searchMirrorAuto,
          preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
          topic: _topic,
          relatedRepo: _related,
          cancelToken: searchToken,
          onPartial: applyPartial,
        ),
        wait: Duration(
          seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
        ),
        shouldContinue: () => !stale(),
      );
      if (stale()) return;
      final items = result.items;
      // 服务端原始条数（白名单注入前）：下一页 offset 按它推进，
      // 注入的旗下仓库不占后端分页名额。
      final rawCount = items.length;
      setState(() {
        final beforeCount = _items.length;
        _items = offset == 0
            ? (partialApplied
                  // 已增量上屏：终局冻结合并，已看首屏不重排。
                  ? mergeFrozenFirst(_items, rankForDisplay(items))
                  : mergePreserving(_items, rankForDisplay(items)))
            : _appendUnique(items);
        _total = result.total;
        _loadedOffset = offset + rawCount;
        if (rawCount == 0) _exhausted = true;
        if (offset > 0) {
          _emptyContinuationStreak = _items.length > beforeCount
              ? 0
              : _emptyContinuationStreak + 1;
          if (_emptyContinuationStreak >= 3) _exhausted = true;
        }
        _searchSource = result.source;
        _loading = false;
        _searched = true;
        _error = null;
      });
      // 历史只在提交时记（79）：防抖自动搜每停顿一次就
      // 把中间词（ter/term/termu…）写进最近搜索是污染；
      // 回车提交/点历史热门词才入账（见 onSubmitted/runChip）。
      _warmAvatars(items);
      if (_onlyInstaller) _verifyInstallers();
      // 白名单/模糊二轮后台补：主结果已上屏，不再串行等
      // 二轮才显示；补到的条目冻结追加（白名单旗下仓库
      // 例外置顶——搜旗下产品本就该第一，且只在主结果
      // 没捞到时触发）。
      if (offset == 0 && _topic.isEmpty && _related == null) {
        unawaited(() async {
          if (isWhitelistQuery(query) &&
              !_items.any((r) => whitelistPinScore(query, r) >= 90000)) {
            try {
              final owned = await Api.instance.ownerRepos(
                'lhjyxy',
                searchMirror:
                    widget.state.settings.mirrorEnabled &&
                    widget.state.settings.searchMirrorAuto,
                preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
                cancelToken: searchToken,
              );
              if (stale()) return;
              setState(() {
                final seen = _items
                    .map((r) => r.fullName.toLowerCase())
                    .toSet();
                _items = [
                  ...owned.where((r) => seen.add(r.fullName.toLowerCase())),
                  ..._items,
                ];
              });
              if (_onlyInstaller) _verifyInstallers();
            } catch (_) {
              // 注入失败保留原结果，不报错打断搜索。
            }
          }
          // 结果少于 50 自动启用模糊搜索：纠错词再召回一轮
          // 后台合并追加；严格/主题/相关场景不打扰。
          if (result.total < 50 && !_strict) {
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
                  searchMirror:
                      widget.state.settings.mirrorEnabled &&
                      widget.state.settings.searchMirrorAuto,
                  preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
                  cancelToken: searchToken,
                );
                if (stale()) return;
                setState(() {
                  _items = mergeFrozenFirst(
                    _items,
                    fuzzyRank(suggestion, fuzzy.items),
                  );
                });
                if (_onlyInstaller) _verifyInstallers();
              } catch (_) {
                // 模糊补召回失败保留原结果，不报错打断。
              }
            }
          }
        }());
      }
      // 预取接近底部才触发，不在首屏到达后立刻烧预算。
    } on ApiException catch (e) {
      if (stale()) return;
      if ((refresh || offset > 0) && _items.isNotEmpty) {
        // 刷新/翻页失败保留现有内容，只提示不闪空。
        if (!mounted) return;
        showBanner(context, e.message, error: true);
        setState(() => _loading = false);
      } else {
        setState(() {
          _error = e.message;
          _loading = false;
          _searched = true;
        });
      }
    } catch (_) {
      if (stale()) return;
      if ((refresh || offset > 0) && _items.isNotEmpty) {
        if (!mounted) return;
        showBanner(context, _loadFailedMessage, error: true);
        setState(() => _loading = false);
      } else {
        setState(() {
          _error = _loadFailedMessage;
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

  /// 预加载后续搜索页 + 头像预取：按生效计划页数（省流/
  /// 均衡 1 页、极速 3 页），只预取当前查询下一页不预取
  /// 未输入词；可取消，顺序拉取不轰炸。
  Future<void> _prefetchSearch(String query) async {
    final plan = widget.state.preloadPlan;
    if (!plan.enabled || _exhausted) return;
    final armedKey = '$query|$_loadedOffset|$_searchGen';
    if (_prefetchArmedKey == armedKey) return;
    _prefetchArmedKey = armedKey;
    _cancelPrefetch();
    final token = _prefetchToken = HttpCancelToken();
    var offset = _loadedOffset;
    final gen = _searchGen;
    for (var i = 0; i < plan.pages; i++) {
      if (token.isCancelled || !widget.state.preloadPlan.enabled) return;
      if (offset >= _total) return;
      final key = _pageKey(query, offset);
      if (!_pageCache.containsKey(key) && _prefetching.add(key)) {
        try {
          final result = await Api.instance.search(
            query,
            offset,
            translationSearch:
                widget.state.settings.autoTranslate &&
                widget.state.settings.translationSearch,
            searchMirror:
                widget.state.settings.mirrorEnabled &&
                widget.state.settings.searchMirrorAuto,
            preferredMirrorTemplate: widget.state.settings.mirrorTemplate,
            topic: _topic,
            relatedRepo: _related,
            cancelToken: token,
          );
          if (!mounted || query != _query || gen != _searchGen) return;
          _pageCache[key] = result;
          _warmAvatars(result.items, token: token);
          if (result.items.isEmpty) return;
          offset += result.items.length;
        } catch (_) {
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
    final header = <Widget>[
      Padding(
        padding: EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          context.contentTopPadding,
          AppPageMetrics.horizontal,
          4,
        ),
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
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          12,
          AppPageMetrics.horizontal,
          8,
        ),
        child: Row(
          children: [
            Expanded(
              child: GlassSurface(
                layer: GlassLayer.control,
                radius: AppCorner.full,
                clip: true,
                color: context.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.45,
                ),
                child: SearchField(
                  fill: const Color(0x00000000),
                  controller: _controller,
                  autofocus: widget.autofocus,
                  hintText: tr('搜索或跳转链接', 'Search or open link'),
                  onChanged: _onChanged,
                  onSubmitted: () {
                    // 回车提交即收键盘：结果列表不被键盘遮挡。
                    FocusScope.of(context).unfocus();
                    _debounce?.cancel();
                    final query = _controller.text.trim();
                    if (query.isEmpty) return;
                    if (parseRepoLink(query) != null ||
                        parseOwnerLink(query) != null) {
                      // 回车直跳：仓库进详情、作者进用户主页。
                      widget.state.addSearchHistory(query);
                      openRepoLink(context, widget.state, query);
                    } else {
                      // 只提交记历史（79），中间词不污染。
                      widget.state.addSearchHistory(query);
                      _search(query, offset: 0);
                    }
                  },
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            openLinkButton(context, widget.state),
          ],
        ),
      ),
      // 筛选/排序常驻：所有入口（首页框/独立按钮/标签栏/标签/相关）
      // 进同一页后，未搜、空结果、报错时也能预设/调整，不再只在
      // 有结果时才出现。
      _searchControls(context),
    ];
    // Windows 桌面搜索页：宽窗顶部命令区固定（标题/搜索/
    // 筛选排序常驻可见）+ 结果整宽网格，不再左栏固定把
    // 结果挤成六成宽；窄窗保留上滑收起头部单列。
    if (MediaQuery.sizeOf(context).width < WindowsBreakpoints.twoPane) {
      // 上方整块与信息一板块：上滑收起盖掉；组件库 SearchField
      // 上移停留顶部淡入层；右下置顶按钮。
      // 下滑回顶淡入、上滑收起淡出：同一连续进度缓动，
      // 搜索框液态玻璃停留顶部淡入层。
      final collapse = Curves.easeOutCubic.transform(_headerCollapse);
      return Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: 1 - collapse,
                  // 收起过半即不可点：淡出中的头部控件不误触、
                  // 不挡下方列表点按。
                  child: IgnorePointer(
                    ignoring: collapse > 0.5,
                    child: Opacity(opacity: 1 - collapse, child: header[0]),
                  ),
                ),
              ),
              // 搜索页最上方淡入层：与其它界面同一套三段渐变，
              // 搜索框直接显示在淡入效果上面，上滑收起后仍停
              // 在淡入层中，不硬切实色块。
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, 0.55, 1],
                    colors: [
                      context.colorScheme.surface.withValues(alpha: 0.92),
                      context.colorScheme.surface.withValues(alpha: 0.72),
                      context.colorScheme.surface.withValues(alpha: 0.25),
                    ],
                  ),
                ),
                child: header[1],
              ),
              ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: 1 - collapse,
                  child: IgnorePointer(
                    ignoring: collapse > 0.5,
                    child: Opacity(
                      opacity: 1 - collapse,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: header.sublist(2),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(child: _body(context)),
                    // 结果滚到搜索框下方时景深淡出，不在淡入层
                    // 下沿硬切（与 PrismScaffold 顶栏 overhang 同口径）。
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: 48,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: const [0, 0.55, 1],
                              colors: [
                                context.colorScheme.surface.withValues(
                                  alpha: 0.88,
                                ),
                                context.colorScheme.surface.withValues(
                                  alpha: 0.45,
                                ),
                                context.colorScheme.surface.withValues(
                                  alpha: 0,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (collapse > 0.9)
            Positioned(
              right: 16,
              bottom: 24 + context.bottomInset,
              child: Semantics(
                button: true,
                label: tr('置顶', 'Back to top'),
                // 与其它界面 PrismScaffold 置顶钮统一：prism
                // LiquidGlass regular、圆角 28、内边距 14、
                // chevronDown 旋转，不再实色 GlassSurface。
                child: GestureDetector(
                  onTap: _backToTop,
                  child: LiquidGlass(
                    style: LiquidGlassStyle.regular(context.colorScheme),
                    borderRadius: BorderRadius.circular(28),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Transform.rotate(
                        angle: 3.14159,
                        child: GlyphIcon(Glyphs.chevronDown),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 命令区限宽左对齐（与发现页搜索限宽同口径），
        // 标题/搜索/筛选同列左线 12，不随窗口无限拉长。
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: header,
            ),
          ),
        ),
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
      if (link == null) {
        // 点词即提交（79）：普通词记历史置顶，主题词不记
        // （与旧口径一致，主题不是用户搜的词）。
        if (!asTopic) widget.state.addSearchHistory(label);
        _search(label, offset: 0);
      }
    }

    // 历史胶囊长按删单条（热门词不可删）；删除走
    // state.removeSearchHistory 落盘，界面同步刷新。
    void removeChip(String label) {
      tapHaptic();
      if (widget.state.removeSearchHistory(label) && mounted) {
        setState(() {});
      }
    }

    Widget chip(String label, {bool asTopic = false, bool removable = false}) =>
        Semantics(
          button: true,
          label: asTopic
              ? tr('搜索主题 $label', 'Search topic $label')
              : removable
              ? tr(
                  '搜索 $label，右键或长按删除',
                  'Search $label, right-click or long press to remove',
                )
              : tr('搜索 $label', 'Search $label'),
          onTap: () => runChip(label, asTopic: asTopic),
          onLongPress: removable ? () => removeChip(label) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => runChip(label, asTopic: asTopic),
            onLongPress: removable ? () => removeChip(label) : null,
            // 桌面右键删历史（长按保留触控路径）。
            onSecondaryTapDown: removable ? (_) => removeChip(label) : null,
            // 历史/热门胶囊视觉高 40，热区补 48（批D）。
            child: MinTouchTarget(
              child: GlassSurface(
                layer: GlassLayer.control,
                radius: AppCorner.full,
                constraints: const BoxConstraints(minHeight: 40),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                color: context.colorScheme.surfaceContainerHighest,
                child: Text(label, style: AppTextStyle.subheadline.of(context)),
              ),
            ),
          ),
        );
    final history = widget.state.searchHistory;
    final hotError = _hotError;
    return ListView(
      controller: _homeScroll,
      physics: const ClampingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        12,
        AppPageMetrics.horizontal,
        24 + context.bottomInset,
      ),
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
          const SizedBox(height: AppSpace.sm),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final h in history) chip(h, removable: true)],
          ),
          const SizedBox(height: AppSpace.xxl),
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
        const SizedBox(height: AppSpace.xs),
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
        const SizedBox(height: AppSpace.sm),
        if (_hotLoading && _hotTerms.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Row(
              children: [
                const ActivityIndicator(),
                const SizedBox(width: AppSpace.md),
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
              const SizedBox(height: AppSpace.xs),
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
        const SizedBox(height: AppSpace.xxl),
        Text(
          tr(
            '小技巧：搜 lhjyxy 直达开发者旗下产品；粘贴 GitHub 仓库链接直达详情；筛选里可只看有安卓安装包。',
            'Tips: Search lhjyxy to go directly to the developer\'s products; paste the GitHub repository link to go directly to the details; filter to only see Android APK packages.',
          ),
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    // 列数统一口径（批D）：横屏两页右页占 0.6、扣侧栏
    // 预留，与首页/收藏同一函数；骨架与结果同列。
    final columns = gridColumnsForPage(
      context,
      setting: widget.state.settings.gridColumns,
      sidebarReserve: widget.state.settings.landscapeDockMode != 'bottom',
    );
    if (_loading && _items.isEmpty) {
      return SkeletonFade(
        switchKey: 'skeleton',
        child: SkeletonList(columns: columns),
      );
    }
    final error = _error;
    if (error != null) {
      return ErrorState(
        message: error,
        onRetry: () => _search(_query, offset: 0),
      );
    }
    if (!_searched) return _searchHome(context);
    final hasMore = !_exhausted && _loadedOffset < _total;
    // 筛选后可见太少自动续载扩池（见 searchShouldAutoFill）：
    // 同一位置只触发一次，加载完 offset 推进自然换键。
    if (searchShouldAutoFill(
      visibleCount: _view.length,
      hasMore: hasMore,
      loadingMore: _loadingMore,
    )) {
      final key = '$_query|$_loadedOffset|${_view.length}';
      if (_autoFillKey != key) {
        _autoFillKey = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_loadingMore && !_exhausted) {
            _search(_query, offset: _loadedOffset);
          } else {
            // 本帧没跑成（加载中竞态）不消费键，下帧可重试，
            // 旧实现键被吃掉后 offset/view 不变永不续载。
            _autoFillKey = '';
          }
        });
      }
    }
    if (_view.isEmpty &&
        _items.isNotEmpty &&
        (_verifyingInstaller.value || _loadingMore)) {
      // 已搜到但筛选核实/续载中：骨架渐进，不报「筛选后
      // 没有结果」空屏（maggie 已搜100显示0误导）。
      return SkeletonFade(
        switchKey: 'verifying',
        child: SkeletonList(columns: columns),
      );
    }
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
                  : conceptExpansion(_query).keywords.isNotEmpty
                  ? tr(
                      '试试英文词「${conceptExpansion(_query).keywords.first}」',
                      'Try "${conceptExpansion(_query).keywords.first}"',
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
                  : conceptExpansion(_query).keywords.isNotEmpty
                  ? tr(
                      '搜「${conceptExpansion(_query).keywords.first}」',
                      'Search "${conceptExpansion(_query).keywords.first}"',
                    )
                  : tr('清除筛选重试', 'Clear filters and retry')),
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
                  : conceptExpansion(_query).keywords.isNotEmpty
                  ? () {
                      final suggestion = conceptExpansion(_query)
                          .keywords
                          .first;
                      _controller.text = suggestion;
                      _search(suggestion, offset: 0);
                    }
                  : _clearFilters),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        final extentAfter =
            notification.metrics.maxScrollExtent - notification.metrics.pixels;
        // 提前预加载续载（用户反馈滑到底才加载）：剩约
        // 3 屏就预取、剩约 1.5 屏就真续载，滑到前已上屏。
        final viewport = notification.metrics.viewportDimension;
        if (hasMore && extentAfter < viewport * 3) {
          _prefetchSearch(_query);
        }
        if (hasMore && !_loadingMore && extentAfter < viewport * 1.5) {
          _search(_query, offset: _loadedOffset);
        }
        return false;
      },
      child: RefreshScrollView(
        controller: _scroll,
        padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
        semanticChildCount: _view.length,
        label: tr('刷新', 'Refresh'),
        refreshingLabel: tr('刷新中', 'Refreshing'),
        refreshing: _refreshing,
        onRefresh: _refresh,
        sliver: SliverMainAxisGroup(
          slivers: [
            alignedRepoMasonrySliver(
              itemCount: _view.length,
              columns: columns,
              itemBuilder: (i) {
                final repo = _view[i];
                return RepoRow(
                  key: ValueKey(repo.fullName),
                  repo: repo,
                  state: widget.state,
                  compact: columns > 1,
                  onPressed: () => pushPage(
                    context,
                    () => DetailPage(state: widget.state, repo: repo),
                  ),
                );
              },
            ),
            if (hasMore)
              alignedRepoMasonrySliver(
                itemCount: columns,
                columns: columns,
                itemBuilder: (index) =>
                    RepoSkeletonRow(index: index, compact: columns > 1),
              ),
            if (hasMore)
              SliverToBoxAdapter(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: ActivityIndicator(
                      color: context.colorScheme.primary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 收藏页（保留）：未登录占标签栏 3 号位，登录后该位换成
/// 「我的」，本页改从设置主页快捷入口打开。旧登录态「星标」
/// 标签页已报废，本页不再按登录态改名星标页；登录后下拉
/// 仍同步账号星标，本地独有收藏一键加入星标入口保留。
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
  // 收藏界面也完全一个板块（用户最新定版，与首页一样）；
  // 我的页保持两板块、搜索左页固定、其余独立。
  final _scrollGroup = LinkedScrollGroup();
  late final _scroll = _scrollGroup.addAndGet();
  bool _refreshing = false;
  // 点赞切换：点上面「点赞」下面列表换成点赞显示，
  // 点「收藏」换回收藏（不是入口跳转）。我的页同理。
  bool _showLikes = false;

  AppState get state => widget.state;

  @override
  void dispose() {
    _scrollGroup.dispose();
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
    } catch (_) {
      if (mounted) showBanner(context, _loadFailedMessage, error: true);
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
        final favItems = state.visibleFavorites.toList()
          ..sort((a, b) => a.fullName.compareTo(b.fullName));
        final items = _showLikes ? state.likedRepos : favItems;
        if (favItems.isEmpty && state.likedRepos.isEmpty) {
          return EmptyState(
            glyph: AppGlyphs.star,
            title: tr('还没有收藏', 'No favorites yet'),
            subtitle: state.isLoggedIn
                ? tr(
                    '在详情页点星标收藏，就会同步到 GitHub 星标',
                    'Star on the details page to save it and sync to GitHub stars',
                  )
                : tr(
                    '在详情页点星标收藏，方便下次找',
                    'Click the star on the details page to add it to your favorites so you can find it next time',
                  ),
            actionLabel: tr('去发现', 'To discover'),
            onAction: widget.onGoDiscover,
          );
        }
        // 收藏页桌面排版：宽窗标题与收藏/点赞分段同行
        // （分段限宽不拉满整行），显式刷新按钮；窄窗堆叠。
        // 标题/提示/分段/卡片同列左线 12。
        final segmented = SegmentedControl<bool>(
          segments: [
            (
              false,
              tr('★ 收藏 ${favItems.length}', '★ Favorites ${favItems.length}'),
            ),
            (
              true,
              tr(
                '♥ 点赞 ${state.likedRepos.length}',
                '♥ Liked ${state.likedRepos.length}',
              ),
            ),
          ],
          value: _showLikes,
          onChanged: (value) {
            tapHaptic();
            setState(() => _showLikes = value);
          },
        );
        final refreshButton = IconButton(
          onPressed: _refresh,
          icon: const GlyphIcon(AppGlyphs.refresh),
          tooltip: tr('刷新', 'Refresh'),
        );
        final titleBlock = SectionTitle(
          title: _showLikes
              ? tr('我点赞的', 'Liked by me')
              : tr('我的收藏', 'My favorites'),
          subtitle: tr(
            '共 ${items.length} 个仓库',
            'Total ${items.length} repositories',
          ),
        );
        final wideHeader =
            MediaQuery.sizeOf(context).width >= WindowsBreakpoints.twoPane;
        final header = Padding(
          padding: EdgeInsets.only(top: context.contentTopPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (wideHeader)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: titleBlock),
                    SizedBox(width: 420, child: segmented),
                    const SizedBox(width: AppSpace.sm),
                    refreshButton,
                    const SizedBox(width: AppPageMetrics.horizontal),
                  ],
                )
              else ...[
                titleBlock,
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppPageMetrics.horizontal,
                    0,
                    AppPageMetrics.horizontal,
                    8,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: segmented),
                      const SizedBox(width: AppSpace.sm),
                      refreshButton,
                    ],
                  ),
                ),
              ],
              const SwipeHintText(),
            ],
          ),
        );
        // 登录后还有本地独有收藏没进星标：收藏页顶部一键入口，
        // 打开登录弹窗第 2 页勾选加入；未登录/已全星标不显示，
        // 不占位、不假入口。
        final localCard =
            (state.isLoggedIn && state.localOnlyFavorites.isNotEmpty)
            ? Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppPageMetrics.horizontal,
                  4,
                  AppPageMetrics.horizontal,
                  12,
                ),
                child: Card(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      GlyphIcon(
                        AppGlyphs.star,
                        size: AppIconSize.md,
                        color: context.colorScheme.primary,
                      ),
                      const SizedBox(width: AppSpace.md),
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
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              tr(
                                '勾选后一键全部加入 GitHub 星标',
                                'Select and star them all on GitHub at once',
                              ),
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(
                                    color: context.colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpace.md),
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
              )
            : null;
        // 列数统一口径（批D）：整页占宽、横屏扣侧栏预留，
        // 与首页/搜索同一函数（旧版全宽不扣栏挤窄卡）。
        final columns = gridColumnsForPage(
          context,
          setting: state.settings.gridColumns,
          sidebarReserve: state.settings.landscapeDockMode != 'bottom',
        );
        final list = RefreshScrollView(
          controller: _scroll,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          semanticChildCount: items.length,
          label: tr('刷新', 'Refresh'),
          refreshingLabel: tr('刷新中', 'Refreshing'),
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: header),
              if (localCard != null) SliverToBoxAdapter(child: localCard),
              if (items.isEmpty)
                SliverToBoxAdapter(
                  child: EmptyState(
                    glyph: _showLikes ? AppGlyphs.heart : AppGlyphs.star,
                    title: _showLikes
                        ? tr('还没有点赞', 'No likes yet')
                        : tr('还没有收藏', 'No favorites yet'),
                    subtitle: tr(
                      '在详情页点按即可加入这里',
                      'Tap on the details page to add here',
                    ),
                  ),
                ),
              alignedRepoMasonrySliver(
                itemCount: items.length,
                columns: columns,
                itemBuilder: (i) {
                  final repo = items[i];
                  return SwipeRevealActions(
                    // 左滑展开状态按仓库+收藏/点赞模式绑定，
                    // 列表增删或切换模式不串到别的行。
                    key: ValueKey(
                      'fav-swipe-${_showLikes ? 'like' : 'fav'}-'
                      '${repo.fullName.toLowerCase()}',
                    ),
                    // 与 RepoRow 卡片同圆角（Card 默认 md）。
                    radius: AppCorner.md,
                    actions: [
                      SwipeRevealAction(
                        label: _showLikes
                            ? tr('取消点赞', 'Unlike')
                            : tr('取消收藏', 'Unfavorite'),
                        glyph: _showLikes ? AppGlyphs.heart : AppGlyphs.star,
                        danger: true,
                        onPressed: () => _showLikes
                            ? state.toggleLike(repo)
                            : state.toggleFavorite(repo),
                      ),
                    ],
                    child: RepoRow(
                      key: ValueKey(repo.fullName),
                      repo: repo,
                      state: state,
                      compact: columns > 1,
                      onPressed: () => pushPage(
                        context,
                        () => DetailPage(state: state, repo: repo),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
        return list;
      },
    );
  }
}
