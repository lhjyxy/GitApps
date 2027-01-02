// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// P1 GitHub 只读子页面：星标者/关注者/贡献者、Issues 列表与
/// 详情、安全公告列表与详情、许可证、语言占比、下载明细、
/// README 全文、话题。数据只走 GithubRead 契约（加速链在数据
/// 层），正文只走 MarkdownView/translateMarkdown 契约，本文件
/// 不自写网络/镜像/翻译请求（兼容报告共享层纪律）。
///
/// 口径：长列表行不用玻璃面（普通 DecorationListItem 行）；
/// 每页右上角「在浏览器打开」走 openWeb 兜底；Issue/README/
/// 公告默认不自动翻译，用户点按钮才译（隐私+省带宽），翻译
/// 总开关关时不留翻译入口；文案全部 tr() 双语。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/github_models.dart';
import '../engine/github_read.dart';
import '../engine/models.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'markdown.dart';

/// 仓库网页地址：优先后端给的 htmlUrl，缺失按 fullName 拼
/// 官方地址；[suffix] 如 '/issues'。拼不出（fullName 无斜杠
/// 且无 htmlUrl）返回空串，调用方据此隐藏浏览器按钮。
String _repoWebUrl(Repo repo, [String suffix = '']) {
  final base = repo.htmlUrl.trim().isNotEmpty
      ? repo.htmlUrl.trim().replaceFirst(RegExp(r'/+$'), '')
      : repo.fullName.contains('/')
      ? 'https://github.com/${repo.fullName}'
      : '';
  if (base.isEmpty) return '';
  return '$base$suffix';
}

/// 日期显示（批C）：GitHub 时间戳是 UTC，裸截前 10 位
/// 在本地时区会差一天；解析后转本地时区再取日期。
/// 解析不了的原样截断兜底，不造假日期。详情页与
/// 仓库子页面共用，勿各写一份裸截日期。
String localDate10(String raw) {
  final parsed = DateTime.tryParse(raw.trim());
  if (parsed == null) return raw.length >= 10 ? raw.substring(0, 10) : raw;
  final local = parsed.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}

/// 资产信任信号（批C，零新请求，只用已加载数据）：
/// [updatedAfterRelease] 资产 updated_at 晚于版本发布
/// 超过 24 小时（发布后被替换/重传的迹象，只陈述
/// 时间不下结论；正常上传在发布前后数小时内不报）；
/// [sizeChangeRatio] 与已加载更旧版本同名资产的体积
/// 变化率，无同名旧资产/体积未知为 null 不冒充。
@visibleForTesting
({bool updatedAfterRelease, double? sizeChangeRatio, int? sizeDiffBytes})
assetTrustSignals({
  required Release release,
  required ReleaseAsset asset,
  required List<Release> releases,
}) {
  final updated = DateTime.tryParse(asset.updatedAt.trim());
  final published = DateTime.tryParse(release.publishedAt.trim());
  final replaced =
      updated != null &&
      published != null &&
      updated.isAfter(published.add(const Duration(hours: 24)));
  double? ratio;
  int? diff;
  final selfIndex = releases.indexOf(release);
  if (asset.size > 0 && selfIndex >= 0) {
    for (final older in releases.skip(selfIndex + 1)) {
      final prev = older.assets.where((a) => a.name == asset.name).firstOrNull;
      if (prev == null) continue;
      if (prev.size > 0) {
        ratio = (asset.size - prev.size) / prev.size;
        diff = asset.size - prev.size;
      }
      break;
    }
  }
  return (
    updatedAfterRelease: replaced,
    sizeChangeRatio: ratio,
    sizeDiffBytes: diff,
  );
}

/// 稳定排序：Dart [List.sort] 不保证稳定，同键条目顺序
/// 可能被打乱；带原始下标作次序键，同键保持原序
/// （下载明细同下载量、语言同字节数、版本置顶时用）。
List<T> _stableSorted<T>(List<T> items, int Function(T a, T b) compare) {
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    final byKey = compare(a.$2, b.$2);
    return byKey != 0 ? byKey : a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}

/// 子页面统一骨架：返回按钮 + 标题 + 右上角在浏览器打开。
class _SubPage extends StatelessWidget {
  const _SubPage({
    required this.state,
    required this.title,
    required this.webUrl,
    required this.body,
  });

  final AppState state;
  final String title;
  final String webUrl;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: ShrinkingTitle(title, maxWrapLines: 2),
          actions: [
            if (webUrl.isNotEmpty)
              IconButton(
                onPressed: () {
                  tapHaptic();
                  openWeb(context, state, webUrl, title: title);
                },
                icon: const GlyphIcon(AppGlyphs.external),
                tooltip: tr('在浏览器打开', 'Open in browser'),
              ),
          ],
        ),
      ),
      body: body,
    );
  }
}

/// 首屏骨架行（非玻璃）：与真实行同高，数据到达不跳版。
Widget _skeletonRows(BuildContext context) {
  return ListView(
    physics: const NeverScrollableScrollPhysics(),
    padding: EdgeInsets.fromLTRB(
      AppPageMetrics.horizontal,
      context.contentTopPadding,
      AppPageMetrics.horizontal,
      24,
    ),
    children: [
      for (var i = 0; i < 8; i++) ...[
        const SkeletonPill(width: double.infinity, height: 56),
        const SizedBox(height: AppSpace.md),
      ],
    ],
  );
}

/// 通用分页列表：首屏骨架/空/错重试，滚动到底自动续页，
/// 页脚另有「加载更多」按钮兜底（无障碍/短列表）。续页
/// 以数据层 [GhPage.hasMore] 为准（原始页满页才续，Issues
/// 整页全 PR 过滤后为空也续，不误判无 Issue）；过滤后整页
/// 为空时自动跳页续取（有上限，超限停下给手动按钮，
/// 不无限打网络），整页新增 0 条（全是重复）熔断停续。
/// 加载更多失败后滚动不再自动重试，只认页脚按钮且带
/// 退避，避免滚一下打一次失败请求。[searchTextOf] 非空时
/// 顶部出现页内搜索框，只过滤已加载条目并如实标注，
/// 不冒充全量搜索。[listHeader]（Issue 正文）不被评论
/// 加载/失败绑架：加载中与失败时头部照常渲染，错误只
/// 出现在头部下方。
class _PagedList<T> extends StatefulWidget {
  const _PagedList({
    super.key,
    required this.fetch,
    required this.itemBuilder,
    required this.emptyGlyph,
    required this.emptyTitle,
    this.emptySubtitle,
    this.fixedHeader,
    this.listHeader,
    this.emptyInline = false,
    this.keyOf,
    this.searchHint,
    this.searchTextOf,
    this.moreEmptyTitle,
  });

  final Future<GhPage<T>> Function(int page) fetch;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final Glyph emptyGlyph;
  final String emptyTitle;
  final String? emptySubtitle;

  /// 固定在列表上方（如分段切换），不随列表滚动。
  final Widget? fixedHeader;

  /// 随列表滚动的头部（如 Issue 正文），在条目之前。
  final Widget? listHeader;

  /// true 时空结果只在 listHeader 下方显示一行说明，
  /// 不整页空状态把头部顶掉（Issue 评论为空时用）。
  final bool emptyInline;

  /// 去重键（分页期间数据变动可能重复返回同一条）。
  final Object Function(T item)? keyOf;
  final String? searchHint;
  final String Function(T item)? searchTextOf;

  /// 已加载条目为空但还有下一页时（如前面几页全是 PR）
  /// 的说明文案，不显示「没有内容」的空状态误判。
  final String? moreEmptyTitle;

  @override
  State<_PagedList<T>> createState() => _PagedListState<T>();
}

class _PagedListState<T> extends State<_PagedList<T>> {
  final List<T> _items = [];
  final Set<Object> _seen = {};
  int _page = 0;
  bool _loadingFirst = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  String? _error;
  String? _moreError;
  String _query = '';
  int _gen = 0;

  /// 加载更多连续失败次数与退避截止时刻：失败后滚动不
  /// 自动重试，只认按钮，且退避窗口内按钮禁用。
  int _moreFailures = 0;
  DateTime? _retryNotBefore;
  Timer? _retryTimer;

  /// 过滤后整页为空（如全 PR）时单次自动跳页上限：
  /// 超过后停下显示手动「加载更多」，不为找一条 Issue
  /// 无限翻页打爆配额；手动续取仍可继续跳。
  static const _maxAutoSkipEmptyPages = 4;

  @override
  void initState() {
    super.initState();
    _loadFirst();
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    super.dispose();
  }

  bool get _inBackoff {
    final until = _retryNotBefore;
    return until != null && DateTime.now().isBefore(until);
  }

  int get _backoffSecondsLeft {
    final until = _retryNotBefore;
    if (until == null) return 0;
    final ms = until.difference(DateTime.now()).inMilliseconds;
    return ms <= 0 ? 0 : (ms + 999) ~/ 1000;
  }

  Future<void> _loadFirst() async {
    final gen = ++_gen;
    _retryTimer?.cancel();
    setState(() {
      _loadingFirst = true;
      _error = null;
      _moreError = null;
      _moreFailures = 0;
      _retryNotBefore = null;
      _items.clear();
      _seen.clear();
      _page = 0;
      _hasMore = true;
    });
    await _fetchPages(gen, first: true);
  }

  /// 去重键是否可用：空串/纯分隔符/零一律不用作去重键，
  /// 否则一整批缺 id 的条目会被同一个空键塌成一条。
  static bool _usableKey(Object key) {
    if (key is num) return key != 0;
    if (key is String) return key.replaceAll(RegExp(r'[\s|]'), '').isNotEmpty;
    return true;
  }

  /// 追加一页，返回实际新增条数（去重后）。
  int _append(List<T> batch) {
    var added = 0;
    for (final item in batch) {
      final keyOf = widget.keyOf;
      if (keyOf != null) {
        final key = keyOf(item);
        if (_usableKey(key) && !_seen.add(key)) continue;
      }
      _items.add(item);
      added++;
    }
    return added;
  }

  /// [manual] 为页脚按钮触发；滚动触发（manual=false）在
  /// 已有加载更多错误时绝不自动重试，退避窗口内手动也
  /// 不放行（按钮同时禁用，双保险）。
  Future<void> _loadMore({bool manual = false}) async {
    if (_loadingFirst || _loadingMore || !_hasMore) return;
    if (_moreError != null && !manual) return;
    if (_inBackoff) return;
    final gen = _gen;
    setState(() {
      _loadingMore = true;
      _moreError = null;
    });
    await _fetchPages(gen, first: false);
  }

  /// 从下一页起取数并入表：过滤后整页为空但原始页满页
  /// （hasMore）时自动跳页续取，上限 [_maxAutoSkipEmptyPages]
  /// 页；整页条目全是重复（新增 0 条）熔断停续，防止
  /// 服务端重复回页时无限滚动空转。
  Future<void> _fetchPages(int gen, {required bool first}) async {
    var page = first ? 1 : _page + 1;
    var skippedEmpty = 0;
    try {
      while (true) {
        final result = await widget.fetch(page);
        if (!mounted || gen != _gen) return;
        final added = _append(result.items);
        _page = page;
        _hasMore = result.hasMore;
        if (result.items.isNotEmpty && added == 0) {
          _hasMore = false; // 整页重复：熔断，不再续页
        }
        if (added > 0 || !_hasMore) break;
        // 新增 0 且还有下一页：只剩过滤后整页为空一种
        // 情况（重复整页已熔断），自动跳页续取。
        if (skippedEmpty >= _maxAutoSkipEmptyPages) break;
        skippedEmpty++;
        page++;
      }
      if (!mounted || gen != _gen) return;
      _retryTimer?.cancel();
      setState(() {
        _loadingFirst = false;
        _loadingMore = false;
        _error = null;
        _moreError = null;
        _moreFailures = 0;
        _retryNotBefore = null;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _loadingFirst = false;
        _loadingMore = false;
        if (first && _items.isEmpty) {
          _error = '$e';
        } else {
          _moreError = '$e';
          _moreFailures++;
          // 退避 2/4/8/16/30 秒封顶：按钮禁用到窗口结束，
          // 计时器到期刷新启用；滚动全程不自动重试。
          final seconds = _moreFailures >= 5 ? 30 : 1 << _moreFailures;
          _retryNotBefore = DateTime.now().add(Duration(seconds: seconds));
          _retryTimer?.cancel();
          _retryTimer = Timer(Duration(seconds: seconds), () {
            if (mounted) setState(() {});
          });
        }
      });
    }
  }

  List<T> get _visible {
    final searchTextOf = widget.searchTextOf;
    if (_query.isEmpty || searchTextOf == null) return _items;
    final q = _query.toLowerCase();
    return [
      for (final item in _items)
        if (searchTextOf(item).toLowerCase().contains(q)) item,
    ];
  }

  Widget _footer(BuildContext context) {
    final scheme = context.colorScheme;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          12,
          AppPageMetrics.horizontal,
          24,
        ),
        child: SkeletonPill(width: double.infinity, height: 48),
      );
    }
    if (_moreError != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          12,
          AppPageMetrics.horizontal,
          24,
        ),
        child: Column(
          children: [
            Text(
              tr(
                '加载更多失败，已加载内容保留',
                'Failed to load more; loaded content is kept',
              ),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton(
              // 只认按钮重试且退避窗口内禁用，滚动不自动重试。
              onPressed: _inBackoff
                  ? null
                  : () {
                      tapHaptic();
                      _loadMore(manual: true);
                    },
              child: Text(
                _inBackoff
                    ? tr(
                        '$_backoffSecondsLeft 秒后可重试',
                        'Retry in ${_backoffSecondsLeft}s',
                      )
                    : tr('重试加载更多', 'Retry loading more'),
              ),
            ),
          ],
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          12,
          AppPageMetrics.horizontal,
          24,
        ),
        child: OutlinedButton(
          onPressed: () {
            tapHaptic();
            _loadMore(manual: true);
          },
          child: Text(
            tr(
              '加载更多（已加载 ${_items.length} 条）',
              'Load more (${_items.length} loaded)',
            ),
          ),
        ),
      );
    }
    if (_items.isEmpty) return const SizedBox(height: AppSpace.xxl);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        12,
        AppPageMetrics.horizontal,
        24,
      ),
      child: Text(
        tr('已加载全部 ${_items.length} 条', 'All ${_items.length} loaded'),
        textAlign: TextAlign.center,
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    if (_loadingFirst) {
      // 有 listHeader（Issue 正文）时头部照常渲染可读，
      // 评论区在下方骨架，不整页绑架正文。
      if (widget.listHeader != null) {
        return Column(
          children: [
            ?widget.fixedHeader,
            Expanded(
              child: ListView(
                padding: EdgeInsets.only(
                  top: context.contentTopPadding,
                  bottom: 8 + context.bottomInset,
                ),
                children: [
                  widget.listHeader!,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppPageMetrics.horizontal,
                      12,
                      AppPageMetrics.horizontal,
                      24,
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < 3; i++) ...[
                          const SkeletonPill(
                            width: double.infinity,
                            height: 56,
                          ),
                          const SizedBox(height: AppSpace.md),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }
      return Column(
        children: [
          ?widget.fixedHeader,
          Expanded(child: _skeletonRows(context)),
        ],
      );
    }
    if (_error != null && _items.isEmpty) {
      // 评论加载失败只在正文下方报错+重试，正文不消失。
      if (widget.listHeader != null) {
        return Column(
          children: [
            ?widget.fixedHeader,
            Expanded(
              child: ListView(
                padding: EdgeInsets.only(
                  top: context.contentTopPadding,
                  bottom: 8 + context.bottomInset,
                ),
                children: [
                  widget.listHeader!,
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppPageMetrics.horizontal,
                      16,
                      AppPageMetrics.horizontal,
                      24,
                    ),
                    child: Column(
                      children: [
                        Text(
                          tr(
                            '评论加载失败，正文不受影响',
                            'Comments failed to load; the body above is unaffected',
                          ),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Text(
                          friendlyError(_error),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: AppSpace.md),
                        OutlinedButton(
                          onPressed: () {
                            tapHaptic();
                            _loadFirst();
                          },
                          child: Text(tr('重试加载评论', 'Retry loading comments')),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }
      return Column(
        children: [
          ?widget.fixedHeader,
          Expanded(
            child: ErrorState(message: _error!, onRetry: _loadFirst),
          ),
        ],
      );
    }
    final visible = _visible;
    final searching = _query.isNotEmpty && widget.searchTextOf != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?widget.fixedHeader,
        if (widget.searchHint != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              widget.fixedHeader == null ? context.contentTopPadding : 8,
              16,
              4,
            ),
            child: SearchField(
              hintText: widget.searchHint,
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
          ),
        if (searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              4,
              AppPageMetrics.horizontal,
              0,
            ),
            child: Text(
              tr(
                '仅过滤已加载的 ${_items.length} 条，匹配 ${visible.length} 条；加载更多后范围扩大',
                'Filtering the ${_items.length} loaded items only, ${visible.length} match; load more to widen the range',
              ),
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.metrics.pixels >
                  notification.metrics.maxScrollExtent - 800) {
                _loadMore();
              }
              return false;
            },
            child: ListView.builder(
              scrollCacheExtent: ScrollCacheExtent.pixels(600),
              addAutomaticKeepAlives: false,
              padding: EdgeInsets.only(
                top: widget.fixedHeader == null && widget.searchHint == null
                    ? context.contentTopPadding
                    : 4,
                bottom: 8 + context.bottomInset,
              ),
              itemCount:
                  (widget.listHeader == null ? 0 : 1) + visible.length + 1,
              itemBuilder: (context, index) {
                var i = index;
                if (widget.listHeader != null) {
                  if (i == 0) return widget.listHeader!;
                  i -= 1;
                }
                if (i < visible.length) {
                  return widget.itemBuilder(context, visible[i]);
                }
                if (visible.isEmpty) {
                  if (searching) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppPageMetrics.horizontal,
                        24,
                        AppPageMetrics.horizontal,
                        8,
                      ),
                      child: Column(
                        children: [
                          Text(
                            tr(
                              '已加载内容里没有匹配项',
                              'No matches in the loaded content',
                            ),
                            style: AppTextStyle.callout.of(context),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppSpace.md),
                          _footer(context),
                        ],
                      ),
                    );
                  }
                  if (_hasMore) {
                    // 已加载为空但还有下一页（前面几页全是
                    // PR 被过滤）：如实说明并给手动续页，
                    // 不显示「没有内容」的空状态误判。
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppPageMetrics.horizontal,
                        24,
                        AppPageMetrics.horizontal,
                        8,
                      ),
                      child: Column(
                        children: [
                          Text(
                            widget.moreEmptyTitle ??
                                tr(
                                  '已加载的几页没有可显示的内容，后面可能还有',
                                  'The loaded pages had nothing to show; there may be more',
                                ),
                            style: AppTextStyle.callout.of(context),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: AppSpace.md),
                          _footer(context),
                        ],
                      ),
                    );
                  }
                  if (widget.emptyInline) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppPageMetrics.horizontal,
                        16,
                        AppPageMetrics.horizontal,
                        24,
                      ),
                      child: Text(
                        widget.emptyTitle,
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  return SizedBox(
                    height: 320,
                    child: EmptyState(
                      glyph: widget.emptyGlyph,
                      title: widget.emptyTitle,
                      subtitle: widget.emptySubtitle,
                    ),
                  );
                }
                return _footer(context);
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// 单次加载（许可证/语言/README）：骨架/空/错重试统一口径。
class _AsyncBody<T> extends StatefulWidget {
  const _AsyncBody({
    super.key,
    required this.load,
    required this.builder,
    required this.isEmpty,
    required this.emptyGlyph,
    required this.emptyTitle,
    this.emptySubtitle,
  });

  final Future<T> Function() load;
  final Widget Function(BuildContext context, T data) builder;
  final bool Function(T data) isEmpty;
  final Glyph emptyGlyph;
  final String emptyTitle;
  final String? emptySubtitle;

  @override
  State<_AsyncBody<T>> createState() => _AsyncBodyState<T>();
}

class _AsyncBodyState<T> extends State<_AsyncBody<T>> {
  T? _data;
  bool _loading = true;
  String? _error;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await widget.load();
      if (!mounted || gen != _gen) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return _skeletonRows(context);
    if (_error != null) {
      return ErrorState(message: _error!, onRetry: _run);
    }
    final data = _data as T;
    if (widget.isEmpty(data)) {
      return EmptyState(
        glyph: widget.emptyGlyph,
        title: widget.emptyTitle,
        subtitle: widget.emptySubtitle,
      );
    }
    return widget.builder(context, data);
  }
}

/// Markdown 正文 + 手动翻译按钮：默认原文，用户点才译，
/// 译文保留可切回；翻译失败如实报错保留原文，不假成功。
/// 翻译总开关关时不显示按钮（兼容口径）。
class _TranslatableMarkdown extends StatefulWidget {
  const _TranslatableMarkdown({
    required this.state,
    required this.repo,
    required this.markdown,
  });

  final AppState state;
  final Repo repo;
  final String markdown;

  @override
  State<_TranslatableMarkdown> createState() => _TranslatableMarkdownState();
}

class _TranslatableMarkdownState extends State<_TranslatableMarkdown> {
  String? _translated;
  bool _showTranslated = false;
  bool _translating = false;
  bool _failed = false;

  Future<void> _toggle() async {
    if (_translating) return;
    if (_showTranslated) {
      setState(() => _showTranslated = false);
      return;
    }
    if (_translated != null) {
      setState(() => _showTranslated = true);
      return;
    }
    setState(() {
      _translating = true;
      _failed = false;
    });
    try {
      final result = await translateMarkdown(widget.markdown);
      if (!mounted) return;
      // 数据层口径：全部引擎失败返回原文。原样返回时如实
      // 提示保留原文，不把原文冒充译文切过去。
      if (result.trim().isEmpty || result == widget.markdown) {
        throw StateError(
          tr(
            '翻译未成功或原文已是目标语种',
            'Translation did not succeed, or the text is already in the target language',
          ),
        );
      }
      setState(() {
        _translated = result;
        _showTranslated = true;
        _translating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _translating = false;
        _failed = true;
      });
      showBanner(
        context,
        tr(
          '翻译失败，已保留原文：${friendlyError(e)}',
          'Translation failed, original kept: ${friendlyError(e)}',
        ),
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final showButton = widget.state.settings.autoTranslate;
    final label = _translating
        ? tr('翻译中…', 'Translating…')
        : _failed && !_showTranslated
        ? tr('翻译失败·重试', 'Failed · Retry')
        : _showTranslated
        ? tr('恢复原文', 'Show original')
        : tr(
            '翻译为${Translator.instance.targetLabel}',
            'Translate to ${Translator.instance.targetLabel}',
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showButton) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              button: true,
              label: label,
              onTap: _translating ? null : _toggle,
              child: AppGlassChip(
                label: label,
                onPressed: _translating
                    ? null
                    : () {
                        tapHaptic();
                        _toggle();
                      },
              ),
            ),
          ),
          const SizedBox(height: AppSpace.md),
        ],
        MarkdownView(
          markdown: _showTranslated && _translated != null
              ? _translated!
              : widget.markdown,
          state: widget.state,
          repoFullName: widget.repo.fullName,
          branch: widget.repo.defaultBranch,
        ),
      ],
    );
  }
}

/// 用户列表种类：星标者/关注者（subscribers）/贡献者。
enum RepoUsersKind { stargazers, subscribers, contributors }

/// 用户列表页：分页/骨架/空/错重试；点用户在浏览器打开
/// 其 GitHub 主页（原生用户页不在 P1 范围，openWeb 兜底）。
class RepoUsersPage extends StatelessWidget {
  const RepoUsersPage({
    super.key,
    required this.state,
    required this.repo,
    required this.kind,
    @visibleForTesting this.fetchPageForTest,
  });

  final AppState state;
  final Repo repo;
  final RepoUsersKind kind;

  /// 单测注入假分页（生产恒为 null，走 GithubRead）。
  final Future<GhPage<GhUser>> Function(int page)? fetchPageForTest;

  String get _title => switch (kind) {
    RepoUsersKind.stargazers => tr('星标者', 'Stargazers'),
    RepoUsersKind.subscribers => tr('关注者', 'Watchers'),
    RepoUsersKind.contributors => tr('贡献者', 'Contributors'),
  };

  String get _webSuffix => switch (kind) {
    RepoUsersKind.stargazers => '/stargazers',
    RepoUsersKind.subscribers => '/watchers',
    RepoUsersKind.contributors => '/graphs/contributors',
  };

  Future<GhPage<GhUser>> _fetch(int page) {
    final injected = fetchPageForTest;
    if (injected != null) return injected(page);
    final read = GithubRead.instance;
    return switch (kind) {
      RepoUsersKind.stargazers => read.stargazers(
        repo.owner,
        repo.repoName,
        page,
      ),
      RepoUsersKind.subscribers => read.subscribers(
        repo.owner,
        repo.repoName,
        page,
      ),
      RepoUsersKind.contributors => read.contributors(
        repo.owner,
        repo.repoName,
        page,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '$_title · ${repo.repoName}',
      webUrl: _repoWebUrl(repo, _webSuffix),
      body: _PagedList<GhUser>(
        fetch: _fetch,
        keyOf: (user) =>
            '${user.login.toLowerCase()}|${user.htmlUrl}|${user.avatarUrl}',
        emptyGlyph: AppGlyphs.person,
        emptyTitle: switch (kind) {
          RepoUsersKind.stargazers => tr('还没有星标者', 'No stargazers yet'),
          RepoUsersKind.subscribers => tr('还没有关注者', 'No watchers yet'),
          RepoUsersKind.contributors => tr('没有贡献者数据', 'No contributor data'),
        },
        emptySubtitle: tr(
          'GitHub 未返回这个仓库的$_title',
          'GitHub returned no $_title for this repository',
        ),
        itemBuilder: (context, user) {
          return Semantics(
            button: true,
            label: tr(
              '打开 ${user.login} 开发者详情',
              'Open ${user.login} developer page',
            ),
            child: DecorationListItem(
              leading: Avatar(
                url: user.avatarUrl,
                size: AppAvatarSize.list,
                radius: AppCorner.md,
                cacheable: true,
                fallbackGlyph: AppGlyphs.person,
              ),
              title: Text(user.login, maxLines: 3),
              subtitle:
                  kind == RepoUsersKind.contributors && user.contributions > 0
                  ? Text(
                      tr(
                        '${user.contributions} 次提交贡献',
                        '${user.contributions} contributions',
                      ),
                    )
                  : null,
              trailing: const GlyphIcon(
                Glyphs.chevronForward,
                size: AppIconSize.sm,
              ),
              onPressed: () {
                tapHaptic();
                pushPage(
                  context,
                  () => DeveloperPage(state: state, login: user.login),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Issue 标签名（数据层已归一为字符串列表），去空保序。
List<String> _issueLabelNames(GhIssue issue) => [
  for (final label in issue.labels)
    if (label.trim().isNotEmpty) label.trim(),
];

Widget _issueStateChip(BuildContext context, String state) {
  final open = state.toLowerCase() != 'closed';
  final color = open ? const Color(0xFF2E7D32) : const Color(0xFF8250DF);
  // prism TonalChip 现成件，状态圆点并入标签。
  return TonalChip(
    label: '● ${open ? tr('开放', 'Open') : tr('已关闭', 'Closed')}',
    color: color.withValues(alpha: 0.14),
    foregroundColor: color,
  );
}

/// Issues 列表：开放/已关闭切换 + 页内搜索过滤已加载 +
/// 分页。开放数口径说明：GitHub open_issues 含 PR，格子
/// 数字与本列表条数可能对不上，如实标注不编造。
class RepoIssuesPage extends StatefulWidget {
  const RepoIssuesPage({
    super.key,
    required this.state,
    required this.repo,
    @visibleForTesting this.fetchPageForTest,
  });

  final AppState state;
  final Repo repo;

  /// 单测注入假分页（生产恒为 null，走 GithubRead）。
  final Future<GhPage<GhIssue>> Function(String state, int page)?
  fetchPageForTest;

  @override
  State<RepoIssuesPage> createState() => _RepoIssuesPageState();
}

class _RepoIssuesPageState extends State<RepoIssuesPage> {
  String _issueState = 'open';

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final repo = widget.repo;
    return _SubPage(
      state: widget.state,
      title: '${tr('问题', 'Issues')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo, '/issues'),
      body: _PagedList<GhIssue>(
        // 切开放/已关闭整表重建重拉，不拿上一状态的条目串显。
        key: ValueKey(_issueState),
        fetch: (page) =>
            widget.fetchPageForTest?.call(_issueState, page) ??
            GithubRead.instance.issues(
              repo.owner,
              repo.repoName,
              state: _issueState,
              page: page,
            ),
        // 编号缺失为 0 时 _PagedList 不拿零键去重，
        // 不把整批缺编号的条目塌成一条。
        keyOf: (issue) => issue.number,
        moreEmptyTitle: tr(
          '已翻过的几页全是合并请求，还没翻到问题，后面可能还有',
          'The pages scanned so far were all pull requests; there may be issues further on',
        ),
        searchHint: tr('过滤已加载的问题', 'Filter loaded issues'),
        searchTextOf: (issue) =>
            '${issue.title} ${issue.body} ${issue.authorLogin} #${issue.number}',
        emptyGlyph: AppGlyphs.log,
        emptyTitle: _issueState == 'open'
            ? tr('没有开放的问题', 'No open issues')
            : tr('没有已关闭的问题', 'No closed issues'),
        emptySubtitle: tr(
          'GitHub 未返回该状态的问题',
          'GitHub returned no issues in this state',
        ),
        fixedHeader: Padding(
          padding: EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            context.contentTopPadding,
            AppPageMetrics.horizontal,
            4,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedControl<String>(
                segments: [
                  ('open', tr('开放', 'Open')),
                  ('closed', tr('已关闭', 'Closed')),
                ],
                value: _issueState,
                onChanged: (value) {
                  tapHaptic();
                  setState(() => _issueState = value);
                },
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                tr(
                  '详情页「开放问题」数字来自 GitHub open_issues，包含合并请求，与本列表条数可能不一致',
                  'The open-issue count on the detail page comes from GitHub open_issues, which includes pull requests, so it may differ from this list',
                ),
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        itemBuilder: (context, issue) {
          final labels = _issueLabelNames(issue);
          return Semantics(
            button: true,
            label: tr(
              '打开问题 #${issue.number} ${issue.title}',
              'Open issue #${issue.number} ${issue.title}',
            ),
            child: DecorationListItem(
              title: Text(
                issue.title.isEmpty ? tr('（无标题）', '(No title)') : issue.title,
                maxLines: 5,
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: AppSpace.sm,
                      runSpacing: AppSpace.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _issueStateChip(context, issue.state),
                        MetaChip(label: '#${issue.number}'),
                        if (issue.authorLogin.isNotEmpty)
                          MetaChip(label: issue.authorLogin),
                        if (issue.createdAt.isNotEmpty)
                          MetaChip(label: localDate10(issue.createdAt)),
                        if (issue.comments > 0)
                          MetaChip(
                            label: tr(
                              '${issue.comments} 条评论',
                              '${issue.comments} comments',
                            ),
                          ),
                        for (final label in labels.take(4))
                          MetaChip(label: label),
                      ],
                    ),
                  ],
                ),
              ),
              trailing: const GlyphIcon(
                Glyphs.chevronForward,
                size: AppIconSize.sm,
              ),
              onPressed: () {
                tapHaptic();
                pushPage(
                  context,
                  () => RepoIssueDetailPage(
                    state: widget.state,
                    repo: repo,
                    issue: issue,
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// Issue 详情：正文 Markdown + 手动翻译 + 评论分页。
/// 评论正文走 MarkdownView 原文显示（逐条翻译不在 P1，
/// 正文翻译入口已覆盖主要阅读需求）。
class RepoIssueDetailPage extends StatelessWidget {
  const RepoIssueDetailPage({
    super.key,
    required this.state,
    required this.repo,
    required this.issue,
    @visibleForTesting this.fetchCommentsForTest,
  });

  final AppState state;
  final Repo repo;
  final GhIssue issue;

  /// 单测注入假评论分页（生产恒为 null，走 GithubRead）。
  final Future<GhPage<GhComment>> Function(int page)? fetchCommentsForTest;

  Widget _header(BuildContext context) {
    final scheme = context.colorScheme;
    final labels = _issueLabelNames(issue);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        8,
        AppPageMetrics.horizontal,
        4,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            issue.title.isEmpty ? tr('（无标题）', '(No title)') : issue.title,
            style: AppTextStyle.title3.of(context),
          ),
          const SizedBox(height: AppSpace.md),
          Row(
            children: [
              Avatar(
                url: issue.authorAvatar,
                size: AppAvatarSize.list,
                radius: AppCorner.md,
                cacheable: true,
                fallbackGlyph: AppGlyphs.person,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      issue.authorLogin.isEmpty
                          ? tr('未知作者', 'Unknown author')
                          : issue.authorLogin,
                      style: AppTextStyle.subheadline.of(
                        context,
                        emphasized: true,
                      ),
                      maxLines: 3,
                    ),
                    Text(
                      [
                        '#${issue.number}',
                        if (issue.createdAt.isNotEmpty)
                          tr(
                            '创建于 ${localDate10(issue.createdAt)}',
                            'Opened ${localDate10(issue.createdAt)}',
                          ),
                        if (issue.updatedAt.isNotEmpty &&
                            localDate10(issue.updatedAt) !=
                                localDate10(issue.createdAt))
                          tr(
                            '更新于 ${localDate10(issue.updatedAt)}',
                            'Updated ${localDate10(issue.updatedAt)}',
                          ),
                      ].join(' · '),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              _issueStateChip(context, issue.state),
            ],
          ),
          if (labels.isNotEmpty) ...[
            const SizedBox(height: AppSpace.md),
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
              children: [for (final label in labels) MetaChip(label: label)],
            ),
          ],
          const SizedBox(height: AppSpace.md),
          if (issue.body.trim().isEmpty)
            Text(
              tr('这个问题没有正文', 'This issue has no body'),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            )
          else
            _TranslatableMarkdown(
              state: state,
              repo: repo,
              markdown: issue.body,
            ),
          const SizedBox(height: AppSpace.xl),
          Text(
            issue.comments > 0
                ? tr('评论（${issue.comments}）', 'Comments (${issue.comments})')
                : tr('评论', 'Comments'),
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: AppSpace.xs),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '${tr('问题', 'Issue')} #${issue.number}',
      webUrl: issue.htmlUrl.trim().isNotEmpty
          ? issue.htmlUrl.trim()
          : _repoWebUrl(repo, '/issues/${issue.number}'),
      body: _PagedList<GhComment>(
        fetch: (page) =>
            fetchCommentsForTest?.call(page) ??
            GithubRead.instance.issueComments(
              repo.owner,
              repo.repoName,
              issue.number,
              page,
            ),
        // id 缺失为 0 时不拿零键去重，不塌批。
        keyOf: (comment) => comment.id,
        emptyGlyph: AppGlyphs.log,
        emptyTitle: tr('暂无评论', 'No comments yet'),
        emptyInline: true,
        listHeader: Builder(builder: _header),
        itemBuilder: (context, comment) {
          final scheme = context.colorScheme;
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              12,
              AppPageMetrics.horizontal,
              12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Avatar(
                      url: comment.authorAvatar,
                      size: AppAvatarSize.list,
                      radius: AppCorner.md,
                      cacheable: true,
                      fallbackGlyph: AppGlyphs.person,
                    ),
                    const SizedBox(width: AppListMetrics.leadingGap),
                    Expanded(
                      child: Text(
                        comment.authorLogin.isEmpty
                            ? tr('未知作者', 'Unknown author')
                            : comment.authorLogin,
                        style: AppTextStyle.subheadline.of(
                          context,
                          emphasized: true,
                        ),
                        maxLines: 3,
                      ),
                    ),
                    if (comment.createdAt.isNotEmpty)
                      Text(
                        localDate10(comment.createdAt),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                  ],
                ),
                const SizedBox(height: AppSpace.sm),
                if (comment.body.trim().isEmpty)
                  Text(
                    tr('（空评论）', '(Empty comment)'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  )
                else
                  MarkdownView(
                    markdown: comment.body,
                    state: state,
                    repoFullName: repo.fullName,
                    branch: repo.defaultBranch,
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 安全公告严重程度：颜色+文字双编码，色盲/暗色下文字
/// 仍可辨；未知等级如实标未知，不猜。
({Color color, String label}) _severityStyle(
  BuildContext context,
  String severity,
) {
  return switch (severity.trim().toLowerCase()) {
    'critical' => (
      color: const Color(0xFFB3261E),
      label: tr('严重程度：危急', 'Severity: Critical'),
    ),
    'high' => (
      color: const Color(0xFFD84315),
      label: tr('严重程度：高', 'Severity: High'),
    ),
    'medium' || 'moderate' => (
      color: const Color(0xFFB26A00),
      label: tr('严重程度：中', 'Severity: Medium'),
    ),
    'low' => (
      color: const Color(0xFF2E7D32),
      label: tr('严重程度：低', 'Severity: Low'),
    ),
    _ => (
      color: context.colorScheme.onSurfaceVariant,
      label: severity.trim().isEmpty
          ? tr('严重程度：未知', 'Severity: Unknown')
          : tr('严重程度：$severity', 'Severity: $severity'),
    ),
  };
}

Widget _severityChip(BuildContext context, String severity) {
  final style = _severityStyle(context, severity);
  return TonalChip(
    label: '● ${style.label}',
    color: style.color.withValues(alpha: 0.14),
    foregroundColor: style.color,
  );
}

/// 安全公告列表（分页）。无公告是好事，如实空状态。
class RepoAdvisoriesPage extends StatelessWidget {
  const RepoAdvisoriesPage({
    super.key,
    required this.state,
    required this.repo,
  });

  final AppState state;
  final Repo repo;

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '${tr('安全公告', 'Security advisories')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo, '/security/advisories'),
      body: _PagedList<GhAdvisory>(
        fetch: (page) =>
            GithubRead.instance.advisories(repo.owner, repo.repoName, page),
        keyOf: (advisory) =>
            '${advisory.ghsaId}|${advisory.summary}|${advisory.publishedAt}|${advisory.htmlUrl}',
        emptyGlyph: AppGlyphs.lock,
        emptyTitle: tr('没有安全公告', 'No security advisories'),
        emptySubtitle: tr(
          'GitHub 未返回这个仓库的安全公告',
          'GitHub returned no security advisories for this repository',
        ),
        itemBuilder: (context, advisory) {
          return Semantics(
            button: true,
            label: tr(
              '打开安全公告 ${advisory.ghsaId} ${advisory.summary}',
              'Open advisory ${advisory.ghsaId} ${advisory.summary}',
            ),
            child: DecorationListItem(
              leading: GlyphIcon(
                AppGlyphs.alert,
                size: AppIconSize.md,
                color: _severityStyle(context, advisory.severity).color,
              ),
              title: Text(
                advisory.summary.isEmpty ? advisory.ghsaId : advisory.summary,
                maxLines: 5,
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _severityChip(context, advisory.severity),
                    if (advisory.ghsaId.isNotEmpty)
                      MetaChip(label: advisory.ghsaId),
                    if (advisory.cveId.isNotEmpty)
                      MetaChip(label: advisory.cveId),
                    if (advisory.publishedAt.isNotEmpty)
                      MetaChip(label: localDate10(advisory.publishedAt)),
                  ],
                ),
              ),
              trailing: const GlyphIcon(
                Glyphs.chevronForward,
                size: AppIconSize.sm,
              ),
              onPressed: () {
                tapHaptic();
                pushPage(
                  context,
                  () => RepoAdvisoryDetailPage(
                    state: state,
                    repo: repo,
                    advisory: advisory,
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// 安全公告详情：严重程度双编码 + 描述手动翻译 +
/// 受影响版本文本（数据层拼好的 vulnerabilitiesText）。
class RepoAdvisoryDetailPage extends StatelessWidget {
  const RepoAdvisoryDetailPage({
    super.key,
    required this.state,
    required this.repo,
    required this.advisory,
  });

  final AppState state;
  final Repo repo;
  final GhAdvisory advisory;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return _SubPage(
      state: state,
      title: advisory.ghsaId.isEmpty
          ? tr('安全公告', 'Security advisory')
          : advisory.ghsaId,
      webUrl: advisory.htmlUrl.trim().isNotEmpty
          ? advisory.htmlUrl.trim()
          : _repoWebUrl(repo, '/security/advisories/${advisory.ghsaId}'),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          context.contentTopPadding,
          16,
          24 + context.bottomInset,
        ),
        children: [
          if (advisory.summary.isNotEmpty)
            Text(advisory.summary, style: AppTextStyle.title3.of(context)),
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _severityChip(context, advisory.severity),
              if (advisory.ghsaId.isNotEmpty) MetaChip(label: advisory.ghsaId),
              if (advisory.cveId.isNotEmpty) MetaChip(label: advisory.cveId),
              if (advisory.publishedAt.isNotEmpty)
                MetaChip(
                  label: tr(
                    '发布于 ${localDate10(advisory.publishedAt)}',
                    'Published ${localDate10(advisory.publishedAt)}',
                  ),
                ),
            ],
          ),
          if (advisory.description.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpace.lg),
            Text(tr('详情', 'Details'), style: AppTextStyle.headline.of(context)),
            const SizedBox(height: AppSpace.sm),
            _TranslatableMarkdown(
              state: state,
              repo: repo,
              markdown: advisory.description,
            ),
          ],
          if (advisory.vulnerabilitiesText.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpace.xl),
            Text(
              tr('受影响的包与版本', 'Affected packages and versions'),
              style: AppTextStyle.headline.of(context),
            ),
            const SizedBox(height: AppSpace.sm),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: ShapeDecoration(
                color: scheme.surfaceContainer,
                shape: AppShape.md,
              ),
              child: SelectionArea(
                child: Text(
                  advisory.vulnerabilitiesText.trim(),
                  style: AppTextStyle.callout.of(context),
                ),
              ),
            ),
          ],
          if (advisory.description.trim().isEmpty &&
              advisory.vulnerabilitiesText.trim().isEmpty) ...[
            const SizedBox(height: AppSpace.lg),
            Text(
              tr(
                'GitHub 未返回这条公告的详情，可在浏览器打开查看',
                'GitHub returned no details for this advisory; open it in the browser',
              ),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

/// 许可证页：名称/SPDX + 全文（可选中复制）。
/// 数据层返回 null=未识别到，如实空状态不编造许可证。
class RepoLicensePage extends StatelessWidget {
  const RepoLicensePage({super.key, required this.state, required this.repo});

  final AppState state;
  final Repo repo;

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '${tr('许可证', 'License')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo),
      body: _AsyncBody<GhLicense?>(
        load: () => GithubRead.instance.license(repo.owner, repo.repoName),
        isEmpty: (license) => license == null,
        emptyGlyph: AppGlyphs.file,
        emptyTitle: tr('未识别到许可证', 'No license detected'),
        emptySubtitle: repo.licenseName.isNotEmpty
            ? tr(
                '详情页标注为 ${repo.licenseName}，但 GitHub 许可证接口未返回全文，可在浏览器打开仓库查看',
                'The detail page says ${repo.licenseName}, but the GitHub license API returned no text; open the repository in the browser',
              )
            : tr(
                'GitHub 未识别到这个仓库的许可证文件',
                'GitHub detected no license file in this repository',
              ),
        builder: (context, license) {
          final scheme = context.colorScheme;
          final data = license!;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding,
              16,
              24 + context.bottomInset,
            ),
            children: [
              Text(
                data.name.isEmpty ? tr('许可证', 'License') : data.name,
                style: AppTextStyle.title3.of(context),
              ),
              const SizedBox(height: AppSpace.md),
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.sm,
                children: [
                  if (data.spdxId.isNotEmpty)
                    MetaChip(label: 'SPDX: ${data.spdxId}', emphasized: true),
                  if (repo.licenseName.isNotEmpty &&
                      repo.licenseName != data.name &&
                      repo.licenseName != data.spdxId)
                    MetaChip(
                      label: tr(
                        '详情页标注 ${repo.licenseName}',
                        'Detail page: ${repo.licenseName}',
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.lg),
              if (data.body.trim().isEmpty)
                Text(
                  tr(
                    'GitHub 未返回许可证全文，可在浏览器打开查看',
                    'GitHub returned no license text; open it in the browser',
                  ),
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                )
              else
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: ShapeDecoration(
                    color: scheme.surfaceContainer,
                    shape: AppShape.md,
                  ),
                  child: SelectionArea(
                    child: Text(
                      data.body.trim(),
                      style: AppTextStyle.callout.of(context),
                    ),
                  ),
                ),
              if (data.htmlUrl.trim().isNotEmpty) ...[
                const SizedBox(height: AppSpace.lg),
                OutlinedButton(
                  onPressed: () {
                    tapHaptic();
                    openWeb(
                      context,
                      state,
                      data.htmlUrl.trim(),
                      title: data.name,
                    );
                  },
                  child: Text(
                    tr('在浏览器打开许可证文件', 'Open license file in browser'),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 语言占比页：条形+百分比+字节数，颜色取主题色轮换，
/// 百分比文字与条长双编码。percent 以数据层为准，
/// 明显缺失（全为 0）时按 bytes 自算，不显示假 0%。
class RepoLanguagesPage extends StatelessWidget {
  const RepoLanguagesPage({
    super.key,
    required this.state,
    required this.repo,
    @visibleForTesting this.loadForTest,
  });

  final AppState state;
  final Repo repo;

  /// 单测注入假数据（生产恒为 null，走 GithubRead）。
  final Future<List<LanguageStat>> Function()? loadForTest;

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '${tr('语言占比', 'Languages')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo),
      body: _AsyncBody<List<LanguageStat>>(
        load: () =>
            loadForTest?.call() ??
            GithubRead.instance.languages(repo.owner, repo.repoName),
        isEmpty: (stats) => stats.isEmpty,
        emptyGlyph: AppGlyphs.compass,
        emptyTitle: tr('没有语言数据', 'No language data'),
        emptySubtitle: repo.language.isNotEmpty
            ? tr(
                '详情页主语言为 ${repo.language}，但 GitHub 未返回语言占比',
                'The main language is ${repo.language}, but GitHub returned no breakdown',
              )
            : tr(
                'GitHub 未返回这个仓库的语言占比',
                'GitHub returned no language breakdown for this repository',
              ),
        builder: (context, stats) {
          final scheme = context.colorScheme;
          // 稳定排序：同字节保持数据层原序（名称序），
          // 不被不稳定的 List.sort 打乱。
          final sorted = _stableSorted(
            stats,
            (a, b) => b.bytes.compareTo(a.bytes),
          );
          final totalBytes = sorted.fold<int>(0, (sum, s) => sum + s.bytes);
          final palette = <Color>[
            scheme.primary,
            const Color(0xFF2E7D32),
            const Color(0xFFB26A00),
            const Color(0xFF8250DF),
            const Color(0xFFD84315),
            const Color(0xFF00838F),
            const Color(0xFFAD1457),
            scheme.onSurfaceVariant,
          ];
          double percentOf(LanguageStat stat) {
            final given = stat.percent.toDouble();
            if (given > 0) return given;
            if (totalBytes <= 0) return 0;
            return stat.bytes * 100 / totalBytes;
          }

          return ListView.builder(
            padding: EdgeInsets.fromLTRB(
              16,
              context.contentTopPadding,
              16,
              24 + context.bottomInset,
            ),
            itemCount: sorted.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    totalBytes > 0
                        ? tr(
                            '共 ${sorted.length} 种语言 · 代码总量 ${formatBytes(totalBytes)}',
                            '${sorted.length} languages · ${formatBytes(totalBytes)} of code',
                          )
                        : tr(
                            '共 ${sorted.length} 种语言 · 网站数据',
                            '${sorted.length} languages · website data',
                          ),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                );
              }
              final stat = sorted[index - 1];
              final percent = percentOf(stat);
              final color = palette[(index - 1) % palette.length];
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Semantics(
                  label: tr(
                    '${stat.name} 占 ${percent.toStringAsFixed(1)}%，${formatBytes(stat.bytes)}',
                    '${stat.name}: ${percent.toStringAsFixed(1)}%, ${formatBytes(stat.bytes)}',
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: AppSpace.sm),
                          Expanded(
                            child: Text(
                              stat.name,
                              style: AppTextStyle.callout.of(
                                context,
                                emphasized: true,
                              ),
                              maxLines: 3,
                            ),
                          ),
                          Text(
                            '${percent.toStringAsFixed(1)}% · ${formatBytes(stat.bytes)}',
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpace.sm),
                      Container(
                        height: 8,
                        decoration: ShapeDecoration(
                          color: scheme.surfaceContainerHighest,
                          shape: AppShape.full,
                        ),
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: (percent / 100).clamp(0.0, 1.0),
                          child: Container(
                            decoration: ShapeDecoration(
                              color: color,
                              shape: AppShape.full,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 下载明细页：用详情页已加载的 _releases 数据按版本/资产
/// 列 downloadCount，不新发请求。平台联动：安卓口径列全部
/// 资产（与详情下载量格子的后端汇总口径一致并标注），
/// 其他平台只列该平台资产、无该平台包的版本隐藏并计数
/// 说明，不重置用户平台选择。[focusTag] 为最新发布格子
/// 入口时把该版本提到最前并标注。
class RepoDownloadsPage extends StatelessWidget {
  const RepoDownloadsPage({
    super.key,
    required this.state,
    required this.repo,
    required this.releases,
    required this.platform,
    this.focusTag,
  });

  final AppState state;
  final Repo repo;
  final List<Release> releases;
  final DownloadPlatform platform;
  final String? focusTag;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final isAndroid = platform == DownloadPlatform.android;
    List<ReleaseAsset> visibleAssets(Release release) {
      final assets = isAndroid
          ? release.assets
          : platformAssets(release.assets, platform);
      // 稳定排序：同下载量保持资产原序，不被打乱。
      return _stableSorted(
        assets,
        (a, b) => b.downloadCount.compareTo(a.downloadCount),
      );
    }

    final focus = focusTag;
    // 焦点版本置顶，其余保持原序（稳定排序带原始下标，
    // 不让不稳定的 List.sort 把版本顺序打乱）。
    final ordered = (focus != null && focus.isNotEmpty)
        ? _stableSorted(releases, (a, b) {
            final aFocus = a.tag == focus ? 0 : 1;
            final bFocus = b.tag == focus ? 0 : 1;
            return aFocus.compareTo(bFocus);
          })
        : releases;
    final shown = <(Release, List<ReleaseAsset>)>[];
    var hiddenReleases = 0;
    var assetSum = 0;
    for (final release in ordered) {
      final assets = visibleAssets(release);
      if (!isAndroid && assets.isEmpty) {
        hiddenReleases += 1;
        continue;
      }
      assetSum += assets.fold<int>(0, (sum, a) => sum + a.downloadCount);
      shown.add((release, assets));
    }
    // 安卓总下载量以后端汇总为准（与详情格子同数），资产
    // 合计只作已加载范围说明；其他平台无后端汇总，用资产
    // 合计并如实标注口径。
    final headlineTotal = isAndroid && repo.downloadCount > 0
        ? repo.downloadCount
        : assetSum;

    // 扁平化行：0=汇总头，其后每版本 1 行版本头 + 资产行。
    final rows = <Widget Function(BuildContext)>[
      (context) => Padding(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          8,
          AppPageMetrics.horizontal,
          12,
        ),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: ShapeDecoration(
            color: scheme.surfaceContainer,
            shape: AppShape.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 归档仓提示（批C）：archived 已解析此前 UI
              // 零引用；下载决策处显眼标注，未知（null）
              // 不显示不冒充。用现成 MetaChip（prism
              // TonalChip），不自绘。
              if (repo.archived == true) ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    MetaChip(label: tr('已归档', 'Archived'), emphasized: true),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        tr(
                          '此仓库已被作者归档，不再维护更新，下载前请留意',
                          'This repository is archived and no longer maintained; keep that in mind before downloading',
                        ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.sm),
              ],
              Text(
                isAndroid
                    ? tr('下载量', 'Downloads')
                    : tr(
                        '下载量（${platform.shortLabel}）',
                        'Downloads (${platform.shortLabel})',
                      ),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                formatCount(headlineTotal),
                style: AppTextStyle.title1.of(context),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                [
                  if (isAndroid && repo.downloadCount > 0)
                    tr(
                      '仓库总下载量（后端汇总）；下方已加载 ${shown.length} 个版本的资产下载合计 ${formatCount(assetSum)}',
                      'Repository total (backend aggregate); assets of the ${shown.length} loaded releases sum to ${formatCount(assetSum)}',
                    )
                  else if (isAndroid)
                    tr(
                      '下方已加载 ${shown.length} 个版本的资产下载合计',
                      'Sum of asset downloads across the ${shown.length} loaded releases',
                    )
                  else
                    tr(
                      '只统计 ${platform.shortLabel} 包资产，已加载 ${shown.length} 个版本',
                      '${platform.shortLabel} package assets only, across ${shown.length} loaded releases',
                    ),
                  if (hiddenReleases > 0)
                    tr(
                      '$hiddenReleases 个版本没有 ${platform.shortLabel} 包，未列出',
                      '$hiddenReleases releases have no ${platform.shortLabel} package and are not listed',
                    ),
                ].join('；'),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    ];
    for (final (release, assets) in shown) {
      final releaseSum = assets.fold<int>(0, (sum, a) => sum + a.downloadCount);
      rows.add(
        (context) => Padding(
          padding: const EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            16,
            AppPageMetrics.horizontal,
            8,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  release.tag,
                  style: AppTextStyle.headline.of(context),
                  maxLines: 3,
                ),
              ),
              if (focus != null && release.tag == focus)
                MetaChip(label: tr('最新发布', 'Latest release'), emphasized: true),
              if (release.prerelease) ...[
                const SizedBox(width: AppSpace.sm),
                MetaChip(label: tr('预发布', 'Pre-release')),
              ],
              const SizedBox(width: AppSpace.sm),
              Text(
                [
                  if (release.publishedAt.isNotEmpty)
                    localDate10(release.publishedAt),
                  tr(
                    '共 ${formatCount(releaseSum)} 次',
                    '${formatCount(releaseSum)} downloads',
                  ),
                ].join(' · '),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
      if (assets.isEmpty) {
        rows.add(
          (context) => Padding(
            padding: const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              4,
              AppPageMetrics.horizontal,
              8,
            ),
            child: Text(
              tr('这个版本没有资产文件', 'This release has no asset files'),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        );
      }
      for (final asset in assets) {
        // 资产替换时间/体积突变外显（批C）：只用已加载
        // 的 updatedAt 与更旧版本同名资产体积，零新
        // 请求；无数据不显示。体积变化 ≥30% 且差
        // ≥100KB 才标注，防小文件噪声。
        final trust = assetTrustSignals(
          release: release,
          asset: asset,
          releases: releases,
        );
        final sizeRatio = trust.sizeChangeRatio;
        final sizeNote =
            (sizeRatio != null &&
                sizeRatio.abs() >= 0.3 &&
                (trust.sizeDiffBytes?.abs() ?? 0) >= 100 * 1024)
            ? tr(
                '体积较上一版同名资产 ${sizeRatio >= 0 ? '+' : ''}${(sizeRatio * 100).round()}%',
                'Size ${sizeRatio >= 0 ? '+' : ''}${(sizeRatio * 100).round()}% vs same-name asset in previous release',
              )
            : null;
        final updatedNote = trust.updatedAfterRelease
            ? tr(
                '资产更新于 ${localDate10(asset.updatedAt)}（晚于版本发布）',
                'Asset updated ${localDate10(asset.updatedAt)} (after this release was published)',
              )
            : null;
        rows.add(
          (context) => Semantics(
            label: tr(
              '${asset.name}，下载 ${asset.downloadCount} 次，${formatBytes(asset.size)}${updatedNote == null ? '' : '，$updatedNote'}${sizeNote == null ? '' : '，$sizeNote'}',
              '${asset.name}, ${asset.downloadCount} downloads, ${formatBytes(asset.size)}${updatedNote == null ? '' : ', $updatedNote'}${sizeNote == null ? '' : ', $sizeNote'}',
            ),
            child: DecorationListItem(
              leading: GlyphIcon(
                AppGlyphs.file,
                size: AppIconSize.md,
                color: scheme.onSurfaceVariant,
              ),
              title: Text(asset.name, softWrap: true),
              subtitle: Text(
                [
                  formatBytes(asset.size),
                  if (assetMatchesPlatform(asset, platform))
                    tr(
                      '${platform.shortLabel} 包',
                      '${platform.shortLabel} package',
                    ),
                  if (asset.isApk && !isAndroid) 'APK',
                  ?updatedNote,
                  ?sizeNote,
                ].join(' · '),
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              trailing: Text(
                formatCount(asset.downloadCount),
                style: AppTextStyle.callout.of(context, emphasized: true),
              ),
              onPressed: null,
            ),
          ),
        );
      }
    }

    return _SubPage(
      state: state,
      title: '${tr('下载明细', 'Download details')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo, '/releases'),
      body: shown.isEmpty
          ? EmptyState(
              glyph: AppGlyphs.download,
              title: tr('没有下载明细', 'No download details'),
              subtitle: releases.isEmpty
                  ? tr(
                      '这个仓库还没有发布版本',
                      'This repository has not released a version yet',
                    )
                  : tr(
                      '已加载版本里没有 ${platform.shortLabel} 包资产',
                      'No ${platform.shortLabel} package assets in the loaded releases',
                    ),
            )
          : ListView.builder(
              padding: EdgeInsets.only(
                top: context.contentTopPadding,
                bottom: 24 + context.bottomInset,
              ),
              itemCount: rows.length,
              itemBuilder: (context, index) => rows[index](context),
            ),
    );
  }
}

/// README 全文页：MarkdownView 渲染 + 手动翻译，
/// 默认不自动翻译。加载失败/无 README 如实空状态，
/// 不影响详情页下载主流程（本页独立打开）。
class RepoReadmePage extends StatelessWidget {
  const RepoReadmePage({
    super.key,
    required this.state,
    required this.repo,
    @visibleForTesting this.loadForTest,
  });

  final AppState state;
  final Repo repo;

  /// 单测注入假数据（生产恒为 null，走 GithubRead）。
  final Future<String> Function()? loadForTest;

  @override
  Widget build(BuildContext context) {
    return _SubPage(
      state: state,
      title: '${tr('说明文档', 'README')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo),
      body: _AsyncBody<String>(
        load: () =>
            loadForTest?.call() ??
            GithubRead.instance.readme(repo.owner, repo.repoName),
        isEmpty: (markdown) => markdown.trim().isEmpty,
        emptyGlyph: AppGlyphs.file,
        emptyTitle: tr('没有说明文档', 'No README'),
        emptySubtitle: tr(
          'GitHub 未返回这个仓库的说明文档，可在浏览器打开仓库查看',
          'GitHub returned no README for this repository; open it in the browser',
        ),
        builder: (context, markdown) => ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            context.contentTopPadding,
            16,
            24 + context.bottomInset,
          ),
          children: [
            _TranslatableMarkdown(state: state, repo: repo, markdown: markdown),
          ],
        ),
      ),
    );
  }
}

/// 话题页：点话题进现有搜索（回调由详情页注入
/// openSearchPage(initialTopic:)，复用统一搜索入口，
/// 不在本文件另做一套搜索）。
class RepoTopicsPage extends StatelessWidget {
  const RepoTopicsPage({
    super.key,
    required this.state,
    required this.repo,
    required this.onTopic,
  });

  final AppState state;
  final Repo repo;
  final ValueChanged<String> onTopic;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return _SubPage(
      state: state,
      title: '${tr('话题', 'Topics')} · ${repo.repoName}',
      webUrl: _repoWebUrl(repo),
      body: repo.topics.isEmpty
          ? EmptyState(
              glyph: AppGlyphs.compass,
              title: tr('没有话题', 'No topics'),
              subtitle: tr('这个仓库未设置话题标签', 'This repository has no topic tags'),
            )
          : ListView.builder(
              padding: EdgeInsets.only(
                top: context.contentTopPadding,
                bottom: 24 + context.bottomInset,
              ),
              itemCount: repo.topics.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppPageMetrics.horizontal,
                      8,
                      AppPageMetrics.horizontal,
                      12,
                    ),
                    child: Text(
                      tr(
                        '点话题搜索带该话题的仓库',
                        'Tap a topic to search repositories with it',
                      ),
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  );
                }
                final topic = repo.topics[index - 1];
                return Semantics(
                  button: true,
                  label: tr('搜索话题 $topic', 'Search topic $topic'),
                  child: DecorationListItem(
                    leading: GlyphIcon(
                      AppGlyphs.compass,
                      size: AppIconSize.md,
                      color: scheme.primary,
                    ),
                    title: Text(topic, maxLines: 3),
                    trailing: const GlyphIcon(
                      Glyphs.chevronForward,
                      size: AppIconSize.sm,
                    ),
                    onPressed: () {
                      tapHaptic();
                      onTopic(topic);
                    },
                  ),
                );
              },
            ),
    );
  }
}

/// 开发者详情页：能获取的信息全集成（资料/计数/旗下仓库），
/// API 不行网站兜底（GithubRead.developer）。
class DeveloperPage extends StatefulWidget {
  const DeveloperPage({
    super.key,
    required this.state,
    required this.login,
    this.onOpenRepo,
  });
  final AppState state;
  final String login;
  final void Function(Repo repo)? onOpenRepo;
  @override
  State<DeveloperPage> createState() => _DeveloperPageState();
}

class _DeveloperPageState extends State<DeveloperPage> {
  GhDeveloper? _dev;
  List<Repo> _repos = const [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    // 资料与仓库独立取：任一路成功就不死页。资料全线
    // 失败（含镜像 410 换线后仍失败）时用登录名+仓库
    // 头像降级展示旗下仓库，不把 HTTP410 糊脸。
    GhDeveloper? dev;
    try {
      dev = await GithubRead.instance.developer(widget.login);
    } catch (_) {
      // 原始状态码（如镜像 410）不展示，走下方降级/友好报错。
    }
    var repos = const <Repo>[];
    try {
      repos = await Api.instance.ownerRepos(widget.login);
    } catch (_) {}
    if (!mounted) return;
    if (dev == null && repos.isEmpty) {
      setState(() {
        _error = tr(
          '作者主页暂时无法获取（已自动换线与网页端重试仍失败），请稍后重试',
          'Author page is temporarily unavailable (route and web retries failed); try again later',
        );
        _loading = false;
      });
      return;
    }
    setState(() {
      _dev =
          dev ??
          GhDeveloper(
            login: widget.login,
            avatarUrl: repos.first.ownerAvatar,
            htmlUrl: 'https://github.com/${widget.login}',
            fromWeb: true,
          );
      _repos = repos;
      _loading = false;
    });
    // 仅显示有安卓包：核实中旗下仓库先隐藏，确认后上屏。
    if (widget.state.settings.onlyAndroidApk) {
      Api.instance.verifyInstallersProgressive(
        repos,
        shouldContinue: () => mounted,
        onResolved: (resolved) {
          if (!mounted) return;
          setState(() {
            _repos = [
              for (final r in _repos)
                if (r.fullName == resolved.fullName) resolved else r,
            ];
          });
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final dev = _dev;
    return _SubPage(
      state: widget.state,
      title: widget.login,
      webUrl: 'https://github.com/${widget.login}',
      body: _loading
          ? _skeletonRows(context)
          : _error != null
          ? ErrorState(message: _error!, onRetry: _load)
          : ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                context.contentTopPadding,
                16,
                24 + context.bottomInset,
              ),
              children: [
                Row(
                  children: [
                    Avatar(
                      url: dev!.avatarUrl,
                      size: AppAvatarSize.detail,
                      radius: AppCorner.md,
                      cacheable: true,
                      fallbackGlyph: AppGlyphs.person,
                    ),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            dev.name.isEmpty ? dev.login : dev.name,
                            style: AppTextStyle.title2.of(context),
                          ),
                          Text(
                            '@${dev.login}${dev.type.isEmpty ? '' : ' · ${dev.type}'}${dev.fromWeb ? tr(' · 网站数据', ' · web data') : ''}',
                            style: AppTextStyle.footnote.of(context),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (dev.bio.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.md),
                  Text(dev.bio, style: AppTextStyle.body.of(context)),
                ],
                const SizedBox(height: AppSpace.md),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (label, value) in [
                      (tr('仓库', 'Repos'), dev.publicRepos),
                      (tr('关注者', 'Followers'), dev.followers),
                      (tr('关注中', 'Following'), dev.following),
                      ('Gists', dev.publicGists),
                    ])
                      TonalChip(
                        label: '$label $value',
                        color: context.colorScheme.primaryContainer,
                        foregroundColor: context.colorScheme.onPrimaryContainer,
                      ),
                  ],
                ),
                // 信息行走 prism generateSection 分组（listGroup
                // 超椭圆圆角），不裸排成直角块与下方卡片不一致。
                generateSection(
                  items: [
                    for (final (label, value) in [
                      (tr('公司/组织', 'Company'), dev.company),
                      (tr('位置', 'Location'), dev.location),
                      (tr('网站', 'Blog'), dev.blog),
                      (tr('邮箱', 'Email'), dev.email),
                      ('Twitter', dev.twitter),
                      (tr('加入', 'Joined'), localDate10(dev.createdAt)),
                      (tr('更新', 'Updated'), localDate10(dev.updatedAt)),
                    ])
                      if (value.isNotEmpty)
                        DecorationListItem(
                          title: Text(label),
                          subtitle: Text(value),
                          onPressed: value.startsWith('http')
                              ? () => openWeb(
                                  context,
                                  widget.state,
                                  value,
                                  title: label,
                                )
                              : null,
                        ),
                  ],
                ),
                const SizedBox(height: AppSpace.lg),
                Text(
                  tr('旗下仓库 ${_repos.length}', 'Repositories ${_repos.length}'),
                  style: AppTextStyle.headline.of(context),
                ),
                const SizedBox(height: AppSpace.sm),
                for (final repo in _repos.where(
                  (r) =>
                      !widget.state.settings.onlyAndroidApk ||
                      r.hasAndroidInstaller,
                ))
                  RepoRow(
                    repo: repo,
                    state: widget.state,
                    onPressed: () {
                      final cb = widget.onOpenRepo;
                      if (cb != null) {
                        cb(repo);
                      } else {
                        openWeb(
                          context,
                          widget.state,
                          _repoWebUrl(repo),
                          title: repo.fullName,
                        );
                      }
                    },
                  ),
              ],
            ),
    );
  }
}
