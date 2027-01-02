// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 刷项目模式（标签栏可选入口，默认关）：上下滑一页一个
/// 软件，介绍为主、侧边玻璃操作栏含个性化数据。内容区
/// 底部避让标签栏高度，不与下方标签栏互相遮挡。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/models.dart';
import '../engine/progressive_loading.dart';
import '../engine/recommendation_v2.dart';
import '../engine/state.dart';
import '../engine/swipe_feed_logic.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'repo_swipe_card.dart';
import 'settings_about.dart' show SettingsPage;

class SwipeFeedPage extends StatefulWidget {
  const SwipeFeedPage({super.key, required this.state});
  final AppState state;

  @override
  State<SwipeFeedPage> createState() => _SwipeFeedPageState();
}

class _SwipeFeedPageState extends State<SwipeFeedPage> {
  List<Repo>? _items;
  String? _error;
  int _index = 0;
  final _pageController = PageController();
  DateTime _shownAt = DateTime.now();
  bool _loadingMore = false;
  bool _exhausted = false;
  int _searchOffset = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    // 离开时当前卡也记已看/有效曝光，下次打开不重复。
    final items = _items;
    if (items != null && _index < items.length) {
      _recordSeen(items[_index]);
    }
    _pageController.dispose();
    super.dispose();
  }

  /// 翻过即记已看；停留≥800ms 再记有效曝光（与相关
  /// 推荐同一口径）。此前刷项目不记曝光、已看名单从不
  /// 写入，是每次打开推荐重复的根因。
  void _recordSeen(Repo item) {
    final dwell = DateTime.now().difference(_shownAt).inMilliseconds;
    // 误开门槛（93）：停留不足 800ms 不记已看。
    if (!shouldMarkSeen(dwell)) return;
    widget.state.recoMarkSeen(item);
    if (dwell >= seenDwellThresholdMs) {
      widget.state.recoEvent(
        item,
        RecoEventType.impression,
        dwellMs: dwell,
        visibleRatio: 1,
        position: _index,
      );
    }
  }

  List<Repo> _rankFresh(List<Repo> raw) => orderSwipeFreshFirst(
    widget.state.rankReco(
      filterSwipeItems(
        raw,
        onlyAndroidApk: widget.state.settings.onlyAndroidApk,
      ),
      surface: RecoSurface.home,
    ),
    widget.state.recoSeenKeys,
  );

  Future<void> _load() async {
    setState(() => _error = null);
    // 缓存种子先显：有发现缓存立即上屏可刷，不等网络两路；
    // 网络回来冻结合并追加，当前卡不跳。
    final seed = [for (final v in widget.state.discoverCache.values) ...v];
    if (seed.isNotEmpty && _items == null) {
      final seeded = _rankFresh(seed);
      if (seeded.isNotEmpty) {
        setState(() => _items = seeded);
        _shownAt = DateTime.now();
      }
    }
    try {
      // 数据源与发现页一致：热门分类与排序补量两路并行
      // （旧实现串行两路且缓存不先显），任一路先到先
      // 追加上屏，另一路后台补。
      final seenCount = widget.state.settings.recommendSeen.length;
      _searchOffset = swipeSearchOffset(seenCount);
      var anySuccess = false;
      Object? firstError;
      void applyRaw(List<Repo> raw) {
        if (!mounted || raw.isEmpty) return;
        final ranked = _rankFresh(raw);
        if (ranked.isNotEmpty) {
          setState(() {
            _items = _items == null
                ? ranked
                : mergeFrozenFirst(_items!, ranked);
          });
          _shownAt = DateTime.now();
          widget.state.recoPrefetchCards(ranked);
        }
        // 核实中先隐藏不误放行，确认有包后追加可刷。
        if (widget.state.settings.onlyAndroidApk) {
          Api.instance.verifyInstallersProgressive(
            raw,
            shouldContinue: () => mounted,
            onResolved: (resolved) {
              if (!mounted || !resolved.hasAndroidInstaller) return;
              final add = _rankFresh([resolved]);
              if (add.isEmpty) return;
              setState(() {
                _items = _items == null ? add : mergeFrozenFirst(_items!, add);
              });
            },
          );
        }
      }

      Future<void> route(Future<List<Repo>> Function() fetch) async {
        try {
          final raw = await fetch();
          anySuccess = true;
          applyRaw(raw);
        } catch (e) {
          firstError ??= e;
        }
      }

      await Future.wait([
        route(() => Api.instance.category('trending')),
        route(
          () async => (await Api.instance.sortedSearch(
            swipeSearchSort(seenCount),
            _searchOffset,
          )).items,
        ),
      ]);
      if (!mounted) return;
      if (!anySuccess && _items == null) {
        throw firstError ?? StateError('swipe feed load failed');
      }
      // 两路都空/过滤后空：空态不是失败，不误报加载失败。
      if (_items == null) setState(() => _items = const []);
    } catch (e) {
      if (!mounted) return;
      if (_items != null) return; // 种子已上屏，网络失败保留可刷
      final c = classifySwipeError(e);
      setState(() => _error = tr(c.zh, c.en));
    }
  }

  /// 近尾续载：下一页补量池追加未出现过的，未看优先，
  /// 刷很久不回头重复同一批。
  Future<void> _loadMore() async {
    if (_loadingMore || _exhausted || _items == null) return;
    _loadingMore = true;
    // 偏移先不落账：空页/失败保留原偏移重试，不跳页
    // （审查 BUG-007）；真末尾才置 _exhausted 停续载。
    final nextOffset = _searchOffset + 30;
    try {
      final seenCount = widget.state.settings.recommendSeen.length;
      final extra = await Api.instance.sortedSearch(
        swipeSearchSort(seenCount + nextOffset),
        nextOffset,
      );
      if (!mounted) return;
      final existing = {for (final e in _items!) e.fullName.toLowerCase()};
      final fresh = _rankFresh([
        for (final e in extra.items)
          if (!existing.contains(e.fullName.toLowerCase())) e,
      ]);
      switch (swipePageOutcome(
        offset: nextOffset,
        total: extra.total,
        rawCount: extra.items.length,
        freshCount: fresh.length,
      )) {
        case SwipePageOutcome.retry:
          return; // 异常空页：偏移不推进，滑到尾再触发重试。
        case SwipePageOutcome.exhausted:
          _exhausted = true;
          _searchOffset = nextOffset;
          return;
        case SwipePageOutcome.advance:
          _searchOffset = nextOffset;
      }
      if (fresh.isEmpty) return;
      setState(() => _items = [..._items!, ...fresh]);
      widget.state.recoPrefetchCards(fresh);
    } catch (_) {
      // 续载失败静默保留现有卡与偏移，滑到尾再触发重试。
    } finally {
      _loadingMore = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    if (_error != null) {
      return ErrorState(message: _error!, onRetry: _load);
    }
    if (items == null) {
      // 骨架加载后续填入（用户定版）：先占整卡版式，
      // 数据到达原地换真卡，不留加载文字空白。
      return Padding(
        padding: EdgeInsets.only(
          top: context.contentTopPadding,
          bottom: context.bottomInset + 12,
        ),
        child: const RepoSwipeSkeletonCard(),
      );
    }
    if (items.isEmpty) {
      return EmptyState(
        glyph: AppGlyphs.compass,
        title: tr('暂无可刷的项目', 'No projects to swipe yet'),
      );
    }
    // 底部避让标签栏：footInset 已含 Dock 高度，再留间距，
    // 卡片与侧边栏都不被下方标签栏遮挡。顶栏与板块一块：
    // 上滑顶栏随信息消失，顶部预留同步回收给卡片。
    // 顶部预留固定：此前随滑动回收预留会改变 PageView 视口
    // 高度，翻页中两卡被挤压重叠、文字叠加。顶栏本身仍随
    // 上滑消失（scaffold 联动），卡片尺寸全程不变。
    // 操作按钮缩小排到上面悬浮固定：不随卡片上滑，
    // 始终停在顶部，作用于当前卡。
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(
            // 个性化已进顶栏 actions 同一行，卡片直接上移
            // 贴顶栏下方填满；卡顶再适度探入顶部淡入区
            // 18dp（淡入 overhang 40 内），静态时也能看见
            // 景深渐隐，标题行仍在淡入层上不被遮。
            top: context.contentTopPadding - 28,
            // 横屏标签栏更贴边后避让同步收紧，卡片下沿
            // 贴近栏上方，不再留大片空白（用户截图）。
            bottom:
                context.bottomInset +
                (MediaQuery.sizeOf(context).width >
                        MediaQuery.sizeOf(context).height
                    ? 2
                    : 4),
          ),
          child: PageView.builder(
            // 叠卡阈值：拖过 10% 页高即换位、不足归位，
            // 连滑只保留当前方向不排队（PageView 天然口径）。
            physics: ThresholdPagePhysics(threshold: swipeCommitThreshold()),
            controller: _pageController,
            scrollDirection: Axis.vertical,
            clipBehavior: Clip.hardEdge,
            itemCount: items.length,
            onPageChanged: (i) {
              // 翻页记上一张已看/曝光，近尾续载扩池。
              if (_index < items.length && i != _index) {
                _recordSeen(items[_index]);
              }
              _shownAt = DateTime.now();
              setState(() => _index = i);
              if (i >= items.length - 5) _loadMore();
            },
            itemBuilder: (context, i) {
              if (i + 1 < items.length) {
                SwipeDataBlock.prefetch(
                  items[i + 1],
                  widget.state.settings.swipeShownBlocks,
                );
              }
              return AnimatedBuilder(
                animation: _pageController,
                builder: (context, child) {
                  // 景深层次：离当前页越远越小越淡，顶/底
                  // 卡片沉下去，当前卡浮在最上层。
                  final page = _pageController.hasClients
                      ? (_pageController.page ?? _index.toDouble())
                      : _index.toDouble();
                  final delta = (page - i).abs().clamp(0.0, 1.0);
                  return Opacity(
                    opacity: 1 - delta * 0.45,
                    child: Transform.scale(
                      scale: 1 - delta * 0.06,
                      child: child,
                    ),
                  );
                },
                child: RepaintBoundary(
                  child: ClipRect(
                    child: RepoSwipeCard(
                      state: widget.state,
                      item: items[i],
                      onTap: () => pushPage(
                        context,
                        () => DetailPage(state: widget.state, repo: items[i]),
                      ),
                      onDownload: () => downloadLatestRepoAsset(
                        context,
                        widget.state,
                        items[i],
                      ),
                      onPersonalization: () => pushPage(
                        context,
                        () => SettingsPage(
                          state: widget.state,
                          category: 'personalization',
                        ),
                      ),
                      onNotInterested: () {
                        // 统一入口（78）：原因+移除+可撤销，
                        // 与相关推荐同一套。
                        final item = items[i];
                        final before = _items;
                        final beforeIndex = _index;
                        showNotInterestedSheet(
                          context,
                          widget.state,
                          item,
                          onApplied: (outcome) {
                            if (!mounted) return;
                            setState(() {
                              _items = [
                                for (final e in _items ?? const <Repo>[])
                                  if (outcome == NotInterestedOutcome.hideAuthor
                                      ? e.owner.toLowerCase() !=
                                            item.owner.toLowerCase()
                                      : outcome ==
                                            NotInterestedOutcome.hideTopic
                                      ? e.topics
                                            .toSet()
                                            .intersection(item.topics.toSet())
                                            .isEmpty
                                      : e.fullName != item.fullName)
                                    e,
                              ];
                              if (_index >= (_items?.length ?? 0)) {
                                _index = (_items?.isEmpty ?? true)
                                    ? 0
                                    : _items!.length - 1;
                              }
                            });
                            _shownAt = DateTime.now();
                            if (_pageController.hasClients &&
                                (_items?.isNotEmpty ?? false)) {
                              _pageController.jumpToPage(_index);
                            }
                          },
                          onUndo: () {
                            if (!mounted) return;
                            setState(() {
                              _items = before;
                              _index = beforeIndex;
                            });
                            _shownAt = DateTime.now();
                            if (_pageController.hasClients &&
                                (_items?.isNotEmpty ?? false)) {
                              _pageController.jumpToPage(_index);
                            }
                          },
                        );
                      },
                      onChanged: () {
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        // 个性化已进顶栏 actions 与标题同一行（main.dart），
        // 此处不再单独占一行。
        // 下载/点赞等按钮直接做进卡片板块里面（见
        // _cardSized 数据区侧边），随卡一起滑，不再
        // 悬浮层每上滑一次刷新一次。
      ],
    );
  }
}
