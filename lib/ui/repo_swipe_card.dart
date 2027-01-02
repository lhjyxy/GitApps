// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 刷项目（标签栏版）与相关推荐共用同一张卡代码
/// （用户定版：两界面代码相同，以外面标签栏版为准；
/// 组装厂模式只组装 prism 现成件）。
///
/// 1.8.0.21 板块拆分：原 chart 数据板块内部 7 路拆为
/// 独立板块（活跃曲线/各版本下载/语言占比/贡献者/
/// 资料完整度/更新公告），补推荐理由/作者信息/最新版
/// 资产/关注者，共 15 块可添加；默认启用=原四板块
/// 展开，老用户视觉不变，新增默认关。按启用板块门控
/// 取数（关掉的块不发请求不占配额），高度预算折叠
/// 低优先块、弹性块唯一撑满、空块塌陷不占位。
/// 更新公告走现有 MarkdownView 真渲染（不露 #/- 符号）
/// 并按自动翻译设置翻译；曲线无数据自动换公告/其他
/// 数据填满，不留大片空白骨架。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/github_models.dart';
import '../engine/github_read.dart';
import '../engine/models.dart';
import '../engine/state.dart';
import '../engine/swipe_layout.dart';
import '../engine/translate.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'markdown.dart';

class RepoSwipeCard extends StatelessWidget {
  const RepoSwipeCard({
    super.key,
    required this.state,
    required this.item,
    required this.onTap,
    required this.onDownload,
    required this.onNotInterested,
    this.onChanged,
    this.onPersonalization,
  });
  final AppState state;
  final Repo item;
  final VoidCallback onTap;
  final VoidCallback onDownload;
  final VoidCallback onNotInterested;
  final VoidCallback? onChanged;
  final VoidCallback? onPersonalization;

  Widget actions(BuildContext context) => RepoSideActions(
    state: state,
    item: item,
    onDownload: onDownload,
    onNotInterested: onNotInterested,
    onChanged: onChanged,
    onPersonalization: onPersonalization,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _cardSized(context, constraints),
  );

  Widget _cardSized(BuildContext context, BoxConstraints constraints) {
    final scheme = context.colorScheme;
    final state = this.state;
    void openDetail() => onTap();
    String date10(String v) => v.length >= 10 ? v.substring(0, 10) : v;
    final latest = item.latestTag.isEmpty
        ? date10(item.latestDate)
        : item.latestTag;
    final updated = date10(item.pushedAt);
    final heroCells = <(String, String)>[
      (tr('下载', 'Downloads'), formatCount(item.downloadCount)),
      ('★ ${tr('星标', 'Stars')}', formatCount(item.stars)),
      if (latest.isNotEmpty) (tr('最新', 'Latest'), latest),
      if (updated.isNotEmpty) (tr('更新', 'Updated'), updated),
    ];
    // 派生/开放问题/安卓包/创建/主页已删（用户定版不恢复）。
    final hint = state.settings.recoAssetHints[item.fullName.toLowerCase()];
    final sizeBytes = hint == null
        ? 0
        : int.tryParse(hint.split('|').first) ?? 0;
    final detailCells = <(String, String)>[
      if (item.licenseName.isNotEmpty) (tr('许可证', 'License'), item.licenseName),
      if (item.language.isNotEmpty) (tr('语言', 'Language'), item.language),
      if (sizeBytes > 0) (tr('安装包大小', 'Package size'), formatBytes(sizeBytes)),
      if (item.isFork != null)
        (
          tr('仓库类型', 'Type'),
          item.isFork! ? tr('派生仓库', 'Fork') : tr('主仓库', 'Original'),
        ),
    ];
    final landscape = constraints.maxWidth > constraints.maxHeight;
    final header = Row(
      children: [
        Avatar(
          url: item.ownerAvatar,
          size: landscape ? 48 : AppAvatarSize.detail,
          radius: AppCorner.md,
          cacheable: true,
        ),
        const SizedBox(width: AppSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ShrinkingTitle(
                item.repoName,
                style: AppTextStyle.title1.of(context),
                maxWrapLines: 2,
              ),
              ShrinkingTitle(
                item.fullName,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.primary),
              ),
              Text(
                '${tr('作者', 'by')} ${item.owner}',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
                maxLines: 3,
                softWrap: true,
              ),
            ],
          ),
        ),
      ],
    );
    var compactBlocks = false;
    Widget block(Widget child) => Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        // 板块多时压缩块间距保一屏完整（高度预算同口径）。
        vertical: landscape || compactBlocks ? 4 : 7,
      ),
      child: child,
    );
    Widget topPart(double width) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        if (item.archived == true) ...[
          const SizedBox(height: AppSpace.sm),
          MetaChip(
            label: tr('已归档 · 不再维护更新', 'Archived · no longer maintained'),
            emphasized: true,
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        AutoTranslatedText(
          text: item.description.isEmpty
              ? item.topics.join(' · ')
              : item.description,
          enabled: state.settings.autoTranslate,
          style: AppTextStyle.title3.of(context),
          maxLines: landscape
              ? 2
              : swipeLayoutForAvailable(
                  constraints.maxHeight,
                  textScale: MediaQuery.textScalerOf(context).scale(1),
                ).introLines,
        ),
      ],
    );

    Widget dataPart(double width, double height) {
      final settings = state.settings;
      final orderedShown = [
        for (final id in settings.swipeBlockOrder)
          if (settings.swipeShownBlocks.contains(id)) id,
      ];
      final plan = planSwipeBlocks(
        orderedShown,
        availableHeight: height,
        textScale: MediaQuery.textScalerOf(context).scale(1),
      );
      compactBlocks = plan.visible.length > 8;
      final sideLeft = settings.recoActionSide == 'left';
      Widget blockWidget(String id) {
        final elastic = plan.elastic == id;
        final Widget inner = switch (id) {
          'stats' => RepoStatGrid(
            cells: heroCells,
            columns: landscape ? 4 : heroStatColumns(width),
          ),
          'topics' =>
            item.topics.isEmpty
                ? Text(
                    tr('标签：暂无数据', 'Topics: no data yet'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                    maxLines: 2,
                  )
                : Wrap(
                    spacing: 10,
                    runSpacing: 6,
                    children: [
                      for (final t in item.topics.take(12))
                        AutoTranslatedLabel(
                          text: t,
                          enabled:
                              settings.autoTranslate &&
                              settings.autoTranslateTopics,
                          builder: (label) => GlassSurface(
                            layer: GlassLayer.control,
                            radius: 999,
                            color: scheme.surfaceContainerHighest,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            child: Text(
                              label,
                              style: AppTextStyle.caption2
                                  .of(context)
                                  .copyWith(color: scheme.onSurfaceVariant),
                              maxLines: 2,
                              softWrap: true,
                            ),
                          ),
                        ),
                    ],
                  ),
          'detail' => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RepoStatGrid(
                cells: detailCells,
                columns: detailStatColumns(width),
              ),
              Text(
                tr('上下滑连续刷，点卡片进详情', 'Swipe up/down, tap card for details'),
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
          'reason' => _ReasonBlock(item: item),
          _ => SwipeDataBlock(
            state: state,
            item: item,
            blockId: id,
            elastic: elastic,
            shown: settings.swipeShownBlocks,
          ),
        };
        final wrapped = block(inner);
        return elastic ? Expanded(child: wrapped) : wrapped;
      }

      final column = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final id in plan.visible) blockWidget(id),
          if (plan.elastic == null) const Spacer(),
        ],
      );
      // 板块编辑真生效：启用块全渲染，超高整体等比压缩
      // 一屏完整，不静默折叠用户加的块。
      final content = plan.scale >= 1
          ? column
          : FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width / plan.scale,
                height: height / plan.scale,
                child: column,
              ),
            );
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sideLeft) ...[
            Align(alignment: const Alignment(0, 0.35), child: actions(context)),
            const SizedBox(width: 8),
          ],
          Expanded(child: content),
          if (!sideLeft) ...[
            const SizedBox(width: 8),
            Align(alignment: const Alignment(0, 0.35), child: actions(context)),
          ],
        ],
      );
    }

    final Widget body;
    if (landscape) {
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 5,
            child: LayoutBuilder(
              builder: (context, inner) => SizedBox(
                height: inner.maxHeight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: inner.maxWidth,
                    child: block(topPart(inner.maxWidth)),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpace.lg),
          Expanded(
            flex: 6,
            child: LayoutBuilder(
              builder: (context, inner) =>
                  dataPart(inner.maxWidth, inner.maxHeight),
            ),
          ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, inner) => block(topPart(inner.maxWidth)),
          ),
          const SizedBox(height: AppSpace.sm),
          Expanded(
            child: LayoutBuilder(
              builder: (context, inner) =>
                  dataPart(inner.maxWidth, inner.maxHeight),
            ),
          ),
        ],
      );
    }

    return Padding(
      padding: landscape
          ? const EdgeInsets.fromLTRB(8, 2, 8, 2)
          : const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              6,
              AppPageMetrics.horizontal,
              6,
            ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: swipeCardMaxWidth(constraints.maxWidth),
          ),
          child: Semantics(
            button: true,
            label: tr(
              '打开 ${item.repoName} 详情',
              'Open ${item.repoName} details',
            ),
            onTap: openDetail,
            child: GestureDetector(
              onTap: openDetail,
              child: GlassSurface(
                radius: AppCorner.lg,
                color: scheme.surfaceContainer,
                child: Padding(
                  padding: EdgeInsets.all(landscape ? 8 : 12),
                  child: body,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 推荐理由（本地派生，不发请求）：只陈述可核实事实，
/// 无事实时塌陷不占位、不编套话。
class _ReasonBlock extends StatelessWidget {
  const _ReasonBlock({required this.item});
  final Repo item;

  @override
  Widget build(BuildContext context) {
    final reasons = <String>[
      if (item.hasAndroidInstaller)
        tr('有安卓安装包，可直接下载安装', 'Android package available'),
      if (item.stars >= 1000)
        tr(
          '热门软件，星标 ${formatCount(item.stars)}',
          'Popular, ${formatCount(item.stars)} stars',
        ),
      if (item.downloadCount >= 10000)
        tr(
          '下载量 ${formatCount(item.downloadCount)}',
          '${formatCount(item.downloadCount)} downloads',
        ),
      if (item.topics.isNotEmpty)
        tr(
          '话题：${item.topics.take(3).join(' · ')}',
          'Topics: ${item.topics.take(3).join(' · ')}',
        ),
    ];
    if (reasons.isEmpty) {
      return Text(
        tr('推荐理由：暂无数据', 'Why recommended: no data yet'),
        style: AppTextStyle.footnote
            .of(context)
            .copyWith(color: context.colorScheme.onSurfaceVariant),
        maxLines: 2,
      );
    }
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('推荐理由', 'Why recommended'),
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          reasons.take(3).join('；'),
          style: AppTextStyle.footnote.of(context),
          maxLines: 3,
          softWrap: true,
        ),
      ],
    );
  }
}

/// 板块数据快照：7 路原数据 + 作者/资产/关注者，
/// 按启用板块门控取数，逐路到达逐块填（渐进加载）。
class _BlockData {
  const _BlockData({
    this.stars = const [],
    this.commits = const [],
    this.releases = const [],
    this.languages = const [],
    this.contributors = const [],
    this.health = -1,
    this.notesTag = '',
    this.notesBody = '',
    this.author,
    this.assets = const [],
    this.watchers = const [],
    this.webStatsText = '',
    this.communityTitles = const [],
    this.doneRoutes = const {},
  });
  final List<int> stars;
  final List<int> commits;
  final List<({String tag, int downloads})> releases;
  final List<({String name, double pct})> languages;
  final List<GhUser> contributors;
  final int health;
  final String notesTag;
  final String notesBody;
  final GhDeveloper? author;
  final List<({String name, int size, int downloads})> assets;
  final List<GhUser> watchers;
  final String webStatsText;
  final List<String> communityTitles;
  final Set<String> doneRoutes;

  _BlockData copyWith({
    List<int>? stars,
    List<int>? commits,
    List<({String tag, int downloads})>? releases,
    List<({String name, double pct})>? languages,
    List<GhUser>? contributors,
    int? health,
    String? notesTag,
    String? notesBody,
    GhDeveloper? author,
    List<({String name, int size, int downloads})>? assets,
    List<GhUser>? watchers,
    String? webStatsText,
    List<String>? communityTitles,
    Set<String>? doneRoutes,
  }) => _BlockData(
    stars: stars ?? this.stars,
    commits: commits ?? this.commits,
    releases: releases ?? this.releases,
    languages: languages ?? this.languages,
    contributors: contributors ?? this.contributors,
    health: health ?? this.health,
    notesTag: notesTag ?? this.notesTag,
    notesBody: notesBody ?? this.notesBody,
    author: author ?? this.author,
    assets: assets ?? this.assets,
    watchers: watchers ?? this.watchers,
    webStatsText: webStatsText ?? this.webStatsText,
    communityTitles: communityTitles ?? this.communityTitles,
    doneRoutes: doneRoutes ?? this.doneRoutes,
  );
}

/// 板块 -> 取数路：activity 含 notes 路（曲线无数据
/// 自动换公告兜底，公告与资产同 path 共享缓存）。
const swipeBlockRoutes = <String, Set<String>>{
  'activity': {'stars', 'commits', 'notes'},
  'downloads': {'releases'},
  'languages': {'languages'},
  'contributors': {'contributors'},
  'health': {'health'},
  'notes': {'notes'},
  'author': {'author'},
  'assets': {'assets'},
  'watchers': {'watchers'},
  'webstats': {'webstats'},
  'community': {'community'},
};

Set<String> swipeRoutesForShown(Set<String> shown) => {
  for (final id in shown) ...?swipeBlockRoutes[id],
};

class SwipeDataBlock extends StatefulWidget {
  const SwipeDataBlock({
    super.key,
    required this.state,
    required this.item,
    required this.blockId,
    required this.elastic,
    required this.shown,
  });
  final AppState state;
  final Repo item;
  final String blockId;
  final bool elastic;
  final Set<String> shown;

  static final _snapshots = <String, ValueNotifier<_BlockData>>{};
  static final _startedRoutes = <String, Set<String>>{};
  static final _cacheAtMs = <String, int>{};
  static const cacheTtl = Duration(minutes: 30);

  static void _capCache() {
    while (_snapshots.length > 24) {
      final k = _snapshots.keys.first;
      _snapshots.remove(k);
      _startedRoutes.remove(k);
      _cacheAtMs.remove(k);
    }
  }

  static void evict(Repo item) {
    final key = item.fullName.toLowerCase();
    _snapshots.remove(key);
    _startedRoutes.remove(key);
    _cacheAtMs.remove(key);
  }

  /// 预取下一张卡（只取启用板块的路，不增配额）。
  static void prefetch(Repo item, Set<String> shown) =>
      _ensureLoad(item, shown);

  static ValueNotifier<_BlockData> _ensureLoad(Repo item, Set<String> shown) {
    final key = item.fullName.toLowerCase();
    final cachedAt = _cacheAtMs[key] ?? 0;
    if (cachedAt > 0 &&
        DateTime.now().millisecondsSinceEpoch - cachedAt >
            cacheTtl.inMilliseconds) {
      evict(item);
    }
    final notifier = _snapshots.putIfAbsent(
      key,
      () => ValueNotifier<_BlockData>(const _BlockData()),
    );
    _cacheAtMs.putIfAbsent(key, () => DateTime.now().millisecondsSinceEpoch);
    _capCache();
    final started = _startedRoutes.putIfAbsent(key, () => <String>{});
    final needed = swipeRoutesForShown(shown).difference(started);
    if (needed.isEmpty) return notifier;
    started.addAll(needed);
    final read = GithubRead.instance;
    void emit(_BlockData Function(_BlockData) update) {
      if (identical(_snapshots[key], notifier)) {
        notifier.value = update(notifier.value);
      }
    }

    Future<void> route<T>(
      String name,
      Future<T> future,
      _BlockData Function(_BlockData, T) apply,
    ) async {
      try {
        final value = await future;
        emit(
          (c) => apply(c, value).copyWith(doneRoutes: {...c.doneRoutes, name}),
        );
      } catch (_) {
        // 单路失败该块塌陷/兜底，不拖其余块；标记完成
        // 使兜底判定（曲线换公告）能落定不无限骨架。
        emit((c) => c.copyWith(doneRoutes: {...c.doneRoutes, name}));
      }
    }

    for (final name in needed) {
      switch (name) {
        case 'stars':
          route(
            name,
            read
                .starHistory(item.owner, item.repoName)
                .timeout(const Duration(seconds: 8), onTimeout: () => const []),
            (c, v) => c.copyWith(stars: v),
          );
        case 'commits':
          route(
            name,
            read
                .commitActivity(item.owner, item.repoName)
                .timeout(const Duration(seconds: 8), onTimeout: () => const []),
            (c, v) => c.copyWith(commits: v),
          );
        case 'releases':
          route(
            name,
            read
                .releaseDownloads(item.owner, item.repoName)
                .timeout(const Duration(seconds: 6), onTimeout: () => const []),
            (c, v) => c.copyWith(releases: v),
          );
        case 'languages':
          route(
            name,
            read
                .languageShares(item.owner, item.repoName)
                .timeout(const Duration(seconds: 6), onTimeout: () => const []),
            (c, v) => c.copyWith(languages: v),
          );
        case 'contributors':
          route(
            name,
            read
                .contributors(item.owner, item.repoName, 1)
                .timeout(const Duration(seconds: 6))
                .then((p) => p.items.take(8).toList()),
            (c, v) => c.copyWith(contributors: v),
          );
        case 'notes':
          route(
            name,
            read
                .latestReleaseNotes(item.owner, item.repoName)
                .timeout(
                  const Duration(seconds: 6),
                  onTimeout: () => (tag: '', body: ''),
                ),
            (c, v) => c.copyWith(notesTag: v.tag, notesBody: v.body),
          );
        case 'health':
          route(
            name,
            read
                .communityHealth(item.owner, item.repoName)
                .timeout(const Duration(seconds: 6), onTimeout: () => -1),
            (c, v) => c.copyWith(health: v),
          );
        case 'author':
          route(
            name,
            read.developer(item.owner).timeout(const Duration(seconds: 8)),
            (c, v) => c.copyWith(author: v),
          );
        case 'assets':
          route(
            name,
            read
                .latestReleaseAssets(item.owner, item.repoName)
                .timeout(const Duration(seconds: 6), onTimeout: () => const []),
            (c, v) => c.copyWith(assets: v),
          );
        case 'watchers':
          route(
            name,
            read
                .subscribers(item.owner, item.repoName, 1)
                .timeout(const Duration(seconds: 6))
                .then((p) => p.items.take(8).toList()),
            (c, v) => c.copyWith(watchers: v),
          );
        case 'webstats':
          route(
            name,
            read
                .repoWebStats(item.owner, item.repoName)
                .timeout(const Duration(seconds: 8)),
            (c, v) => c.copyWith(
              webStatsText: [
                if (v.commits > 0)
                  '${tr('提交', 'Commits')} ${formatCount(v.commits)}',
                if (v.branches > 0) '${tr('分支', 'Branches')} ${v.branches}',
                if (v.tags > 0) '${tr('标签', 'Tags')} ${v.tags}',
                if (v.releases > 0) '${tr('发布', 'Releases')} ${v.releases}',
                if (v.contributors > 0)
                  '${tr('贡献者', 'Contributors')} ${formatCount(v.contributors)}',
                if (v.watching > 0)
                  '${tr('关注', 'Watching')} ${formatCount(v.watching)}',
              ].join(' · '),
            ),
          );
        case 'community':
          route(
            name,
            Future.wait([
              read
                  .pullRequests(item.owner, item.repoName)
                  .catchError((_) => const <({int number, String title})>[]),
              read
                  .discussions(item.owner, item.repoName)
                  .catchError((_) => const <({int number, String title})>[]),
            ]).timeout(const Duration(seconds: 8)),
            (c, v) => c.copyWith(
              communityTitles: [
                for (final e in v[0].take(3)) 'PR #${e.number} ${e.title}',
                for (final e in v[1].take(3))
                  '${tr('讨论', 'Discussion')} #${e.number} ${e.title}',
              ],
            ),
          );
      }
    }
    return notifier;
  }

  @override
  State<SwipeDataBlock> createState() => _SwipeDataBlockState();
}

class _SwipeDataBlockState extends State<SwipeDataBlock> {
  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return ValueListenableBuilder<_BlockData>(
      key: ValueKey('${item.fullName.toLowerCase()}|${widget.blockId}'),
      valueListenable: SwipeDataBlock._ensureLoad(item, widget.shown),
      builder: (context, d, _) => _buildBlock(context, d),
    );
  }

  TextStyle _label(BuildContext context) => AppTextStyle.footnote
      .of(context)
      .copyWith(color: context.colorScheme.onSurfaceVariant);

  Widget _skeleton(double height) => SizedBox(
    height: height,
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        SkeletonPill(width: double.infinity, height: height < 32 ? 10 : 14),
        if (height >= 32)
          const SkeletonPill(width: double.infinity, height: 14),
      ],
    ),
  );

  Widget _notesWidget(BuildContext context, _BlockData d) {
    final body = _TranslatedMarkdown(
      state: widget.state,
      item: widget.item,
      tag: d.notesTag,
      body: d.notesBody,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('最新更新公告 ${d.notesTag}', 'Latest release notes ${d.notesTag}'),
          style: _label(context),
          maxLines: 2,
          softWrap: true,
        ),
        const SizedBox(height: AppSpace.xs),
        if (widget.elastic)
          Expanded(child: ClipRect(child: body))
        else
          SizedBox(height: 150, child: ClipRect(child: body)),
      ],
    );
    return content;
  }

  /// 已启用但本仓无数据：显示占位行让用户确认板块已
  /// 生效，不塌陷成「加了等于没加」。
  Widget _emptyBlock(BuildContext context, String zh, String en) => Text(
    tr('$zh：暂无数据', '$en: no data yet'),
    style: _label(context),
    maxLines: 2,
    softWrap: true,
  );

  Widget _buildBlock(BuildContext context, _BlockData d) {
    final scheme = context.colorScheme;
    final done = d.doneRoutes;
    switch (widget.blockId) {
      case 'activity':
        final hasChart = d.stars.length >= 2 || d.commits.length >= 2;
        if (hasChart) {
          final weeks = d.stars.length >= 2 && d.commits.length >= 2
              ? (d.stars.length < d.commits.length
                    ? d.stars.length
                    : d.commits.length)
              : (d.stars.length >= 2 ? d.stars.length : d.commits.length);
          List<int> window(List<int> v) =>
              v.length > weeks ? v.sublist(v.length - weeks) : v;
          final stars = window(d.stars);
          final commits = window(d.commits);
          final parts = [
            if (d.stars.length >= 2)
              '${tr('近$weeks周星标增长', 'Stars, last $weeks weeks')} '
                  '${formatCount(stars.fold(0, (a, b) => a + b))}',
            if (d.commits.length >= 2)
              '${tr('提交活跃', 'Commits')} '
                  '${formatCount(commits.fold(0, (a, b) => a + b))}',
          ];
          final chart = SizedBox(
            height: widget.elastic ? double.infinity : 96,
            width: double.infinity,
            child: Stack(
              children: [
                if (d.stars.length >= 2)
                  Positioned.fill(child: _activityChart(stars, scheme.primary)),
                if (d.commits.length >= 2)
                  Positioned.fill(
                    child: _activityChart(commits, scheme.tertiary),
                  ),
              ],
            ),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(parts.join(' · '), style: _label(context), maxLines: 2),
              const SizedBox(height: AppSpace.xs),
              if (widget.elastic) Expanded(child: chart) else chart,
            ],
          );
        }
        final activityDone = done.contains('stars') && done.contains('commits');
        if (!activityDone || (!done.contains('notes') && d.notesBody.isEmpty)) {
          // 加载中骨架只占曲线槽位，不撑大片空白。
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('星标与提交曲线加载中…', 'Loading star & commit charts…'),
                style: _label(context),
                maxLines: 2,
              ),
              const SizedBox(height: AppSpace.xs),
              _skeleton(72),
            ],
          );
        }
        // 曲线无数据/失败：自动换更新公告真渲染填满；
        // 公告也无则换其他已到数据，仍无则塌陷+重试行，
        // 绝不留「暂无数据」大片空白骨架。
        if (d.notesBody.isNotEmpty) return _notesWidget(context, d);
        if (d.releases.any((e) => e.downloads > 0)) {
          return _downloadsWidget(context, d);
        }
        if (d.languages.isNotEmpty) return _languagesWidget(context, d);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => SwipeDataBlock.evict(widget.item)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              tr('曲线暂无数据，点按重试', 'No chart data yet, tap to retry'),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.primary),
            ),
          ),
        );
      case 'notes':
        if (d.notesBody.isNotEmpty) return _notesWidget(context, d);
        if (!done.contains('notes')) return _skeleton(72);
        return _emptyBlock(context, '更新公告', 'Release notes');
      case 'downloads':
        if (d.releases.any((e) => e.downloads > 0)) {
          return _downloadsWidget(context, d);
        }
        if (!done.contains('releases')) return _skeleton(48);
        return _emptyBlock(context, '各版本下载量', 'Downloads by version');
      case 'languages':
        if (d.languages.isNotEmpty) return _languagesWidget(context, d);
        if (!done.contains('languages')) return _skeleton(36);
        return _emptyBlock(context, '语言占比', 'Languages');
      case 'contributors':
        if (d.contributors.isNotEmpty) {
          return _usersRow(context, tr('贡献者', 'Contributors'), d.contributors);
        }
        if (!done.contains('contributors')) return _skeleton(32);
        return _emptyBlock(context, '贡献者', 'Contributors');
      case 'watchers':
        if (d.watchers.isNotEmpty) {
          return _usersRow(context, tr('关注者', 'Watchers'), d.watchers);
        }
        if (!done.contains('watchers')) return _skeleton(32);
        return _emptyBlock(context, '关注者', 'Watchers');
      case 'webstats':
        if (d.webStatsText.isNotEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('仓库统计', 'Repository stats'), style: _label(context)),
              const SizedBox(height: AppSpace.xs),
              Text(
                d.webStatsText,
                style: AppTextStyle.footnote.of(context),
                maxLines: 3,
                softWrap: true,
              ),
            ],
          );
        }
        if (!done.contains('webstats')) return _skeleton(36);
        return _emptyBlock(context, '仓库统计', 'Repository stats');
      case 'community':
        if (d.communityTitles.isNotEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('合并请求与讨论', 'Pull requests & discussions'),
                style: _label(context),
              ),
              const SizedBox(height: AppSpace.xs),
              for (final t in d.communityTitles.take(4))
                Text(
                  t,
                  style: AppTextStyle.footnote.of(context),
                  maxLines: 2,
                  softWrap: true,
                ),
            ],
          );
        }
        if (!done.contains('community')) return _skeleton(48);
        return _emptyBlock(context, '合并请求与讨论', 'Pull requests & discussions');
      case 'health':
        if (d.health >= 0) {
          return Text(
            tr('资料完整度 ${d.health}%', 'Profile completeness ${d.health}%'),
            style: _label(context),
            maxLines: 2,
          );
        }
        if (!done.contains('health')) return _skeleton(24);
        return _emptyBlock(context, '资料完整度', 'Profile completeness');
      case 'author':
        final author = d.author;
        if (author != null) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Avatar(
                url: author.avatarUrl,
                size: 40,
                radius: AppCorner.md,
                fallbackGlyph: AppGlyphs.person,
                cacheable: true,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      author.name.isEmpty ? author.login : author.name,
                      style: AppTextStyle.body.of(context),
                      maxLines: 2,
                      softWrap: true,
                    ),
                    Text(
                      tr(
                        '仓库 ${author.publicRepos} · 关注者 ${formatCount(author.followers)}',
                        '${author.publicRepos} repos · ${formatCount(author.followers)} followers',
                      ),
                      style: _label(context),
                      maxLines: 2,
                      softWrap: true,
                    ),
                    if (author.bio.isNotEmpty)
                      AutoTranslatedText(
                        text: author.bio,
                        enabled: widget.state.settings.autoTranslate,
                        style: AppTextStyle.footnote.of(context),
                        maxLines: 2,
                      ),
                  ],
                ),
              ),
            ],
          );
        }
        if (!done.contains('author')) return _skeleton(44);
        return _emptyBlock(context, '作者信息', 'Author');
      case 'assets':
        if (d.assets.isNotEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('最新版资产', 'Latest release assets'),
                style: _label(context),
              ),
              const SizedBox(height: AppSpace.xs),
              for (final a in d.assets.take(6))
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          a.name,
                          style: AppTextStyle.footnote.of(context),
                          maxLines: 2,
                          softWrap: true,
                        ),
                      ),
                      Text(
                        '${formatBytes(a.size)} · ↓${formatCount(a.downloads)}',
                        style: _label(context),
                      ),
                    ],
                  ),
                ),
            ],
          );
        }
        if (!done.contains('assets')) return _skeleton(48);
        return _emptyBlock(context, '最新版资产', 'Latest release assets');
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _downloadsWidget(BuildContext context, _BlockData d) {
    final bars = SizedBox(
      height: widget.elastic && widget.blockId == 'downloads'
          ? double.infinity
          : 44,
      width: double.infinity,
      child: CustomPaint(
        painter: _BarsPainter([
          for (final e in d.releases) e.downloads,
        ], context.colorScheme.primary),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('各版本下载量', 'Downloads by version'), style: _label(context)),
        const SizedBox(height: AppSpace.xs),
        if (widget.elastic && widget.blockId == 'downloads')
          Expanded(child: bars)
        else
          bars,
        Text(
          d.releases
              .map((e) => '${e.tag} ${formatCount(e.downloads)}')
              .join(' · '),
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: context.colorScheme.onSurfaceVariant),
          maxLines: 2,
          softWrap: true,
        ),
      ],
    );
  }

  Widget _languagesWidget(BuildContext context, _BlockData d) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ProportionBar(
          segments: [
            for (var i = 0; i < d.languages.length; i++)
              (
                value: (d.languages[i].pct * 1000).round().clamp(1, 1000),
                color: [
                  scheme.primary,
                  scheme.tertiary,
                  scheme.secondary,
                  scheme.onSurfaceVariant,
                ][i % 4],
              ),
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          d.languages
              .map((e) => '${e.name} ${(e.pct * 100).toStringAsFixed(0)}%')
              .join(' · '),
          style: AppTextStyle.caption1
              .of(context)
              .copyWith(color: scheme.onSurfaceVariant),
          maxLines: 2,
          softWrap: true,
        ),
      ],
    );
  }

  Widget _usersRow(BuildContext context, String label, List<GhUser> users) {
    return Row(
      children: [
        Text(label, style: _label(context)),
        const SizedBox(width: AppSpace.sm),
        for (final u in users)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Avatar(
              url: u.avatarUrl,
              size: 24,
              radius: AppCorner.sm,
              fallbackGlyph: AppGlyphs.person,
              cacheable: true,
            ),
          ),
      ],
    );
  }
}

/// 更新公告 Markdown 真渲染 + 自动翻译：原文先渲染
/// 上屏（不露 #/##/- 符号），译文到达后原地替换；
/// 翻译失败保留原文渲染，不冒充译文。
class _TranslatedMarkdown extends StatefulWidget {
  const _TranslatedMarkdown({
    required this.state,
    required this.item,
    required this.tag,
    required this.body,
  });
  final AppState state;
  final Repo item;
  final String tag;
  final String body;

  static final _cache = <String, Future<String>>{};

  @override
  State<_TranslatedMarkdown> createState() => _TranslatedMarkdownState();
}

class _TranslatedMarkdownState extends State<_TranslatedMarkdown> {
  String? _translated;

  @override
  void initState() {
    super.initState();
    _maybeTranslate();
  }

  @override
  void didUpdateWidget(_TranslatedMarkdown old) {
    super.didUpdateWidget(old);
    if (old.body != widget.body || old.tag != widget.tag) {
      _translated = null;
      _maybeTranslate();
    }
  }

  void _maybeTranslate() {
    final settings = widget.state.settings;
    if (!settings.autoTranslate || !settings.autoTranslateNotes) return;
    final body = widget.body.trim();
    if (body.isEmpty || isMostlyTarget(body, Translator.instance.target)) {
      return;
    }
    final source = body.length > 6000 ? body.substring(0, 6000) : body;
    final key =
        '${widget.item.fullName.toLowerCase()}|${widget.tag}|'
        '${Translator.instance.target}|${source.length}';
    if (_TranslatedMarkdown._cache.length > 24) {
      _TranslatedMarkdown._cache.remove(_TranslatedMarkdown._cache.keys.first);
    }
    final future = _TranslatedMarkdown._cache.putIfAbsent(
      key,
      () => translateMarkdown(source, scope: 'swipe', priority: 1),
    );
    future.then((text) {
      if (!mounted || text.trim().isEmpty || text == source) return;
      setState(() => _translated = text);
    }, onError: (_) {});
  }

  @override
  Widget build(BuildContext context) {
    return MarkdownView(
      markdown: _translated ?? widget.body,
      state: widget.state,
      repoFullName: widget.item.fullName,
      branch: widget.item.defaultBranch.isEmpty
          ? null
          : widget.item.defaultBranch,
    );
  }
}

/// 各版本下载量柱状（官方累计下载真实数据）。
class _BarsPainter extends CustomPainter {
  const _BarsPainter(this.data, this.color);
  final List<int> data;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (data.isEmpty || size.isEmpty) return;
    final maxV = data.reduce((a, b) => a > b ? a : b).toDouble();
    if (maxV <= 0) return;
    final slot = size.width / data.length;
    final barW = slot * 0.55;
    final paint = Paint()..color = color.withValues(alpha: 0.85);
    for (var i = 0; i < data.length; i++) {
      final h = (data[i] / maxV) * (size.height - 4);
      final x = i * slot + (slot - barW) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - h, barW, h),
          const Radius.circular(3),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      old.data != data || old.color != color;
}

/// 星标/提交曲线：prism LineChart.monotone 现成件。
Widget _activityChart(List<int> data, Color color) {
  final maxV = data.reduce((a, b) => a > b ? a : b).toDouble();
  return LineChart.monotone(
    values: [for (final v in data) v.toDouble()],
    revision: 0,
    capacity: data.length > 7 ? data.length - 5 : 2,
    minScale: maxV <= 0 ? 1 : maxV,
    color: color,
  );
}

/// 刷项目/相关推荐骨架卡（共用一套）：加载中先占整卡
/// 版式（头部/介绍/标签/统计/曲线槽位），数据到达后
/// 原地填入真卡，不留「加载中…」文字空白、不跳版。
/// 组装厂模式：组件库现成 SkeletonPill 脉冲占位。
class RepoSwipeSkeletonCard extends StatelessWidget {
  const RepoSwipeSkeletonCard({super.key});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: tr('加载中', 'Loading'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          8,
          AppPageMetrics.horizontal,
          8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                SkeletonPill(width: 56, height: 56),
                SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonPill(width: 180, height: 22),
                      SizedBox(height: 8),
                      SkeletonPill(width: 140, height: 16),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const SkeletonPill(width: double.infinity, height: 18),
            const SizedBox(height: 8),
            const SkeletonPill(width: double.infinity, height: 18),
            const SizedBox(height: 8),
            const SkeletonPill(width: 220, height: 18),
            const SizedBox(height: 16),
            const Row(
              children: [
                SkeletonPill(width: 72, height: 26),
                SizedBox(width: 8),
                SkeletonPill(width: 72, height: 26),
                SizedBox(width: 8),
                SkeletonPill(width: 72, height: 26),
              ],
            ),
            const SizedBox(height: 20),
            const Row(
              children: [
                Expanded(
                  child: SkeletonPill(width: double.infinity, height: 40),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: SkeletonPill(width: double.infinity, height: 40),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: SkeletonPill(width: double.infinity, height: 40),
                ),
                SizedBox(width: 12),
                Expanded(
                  child: SkeletonPill(width: double.infinity, height: 40),
                ),
              ],
            ),
            const SizedBox(height: 20),
            const Expanded(
              child: SkeletonPill(
                width: double.infinity,
                height: double.infinity,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
