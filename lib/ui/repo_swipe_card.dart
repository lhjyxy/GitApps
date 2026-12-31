// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 刷项目（标签栏版）与相关推荐共用同一张卡代码
/// （用户定版：两界面代码相同，以外面标签栏版为准；
/// 组装厂模式只组装 prism 现成件）。排版收紧：
/// 板块内边距/间距压缩，详细格补安装包大小/仓库类型
/// （不显示主页），标签小玻璃胶囊一行至多 8 个。
/// 字段口径两边一致：有就都显示、没有不占位不写「—」。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/github_models.dart';
import '../engine/github_read.dart';
import '../engine/models.dart';
import '../engine/state.dart';
import '../engine/swipe_layout.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';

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
  Widget build(BuildContext context) => _card(context);

  Widget _card(BuildContext context) {
    // 按卡可用尺寸分档（非整屏高）：矮屏/平板比例都对。
    return LayoutBuilder(
      builder: (context, constraints) => _cardSized(context, constraints),
    );
  }

  Widget _cardSized(BuildContext context, BoxConstraints constraints) {
    final scheme = context.colorScheme;
    final state = this.state;
    void openDetail() => onTap();
    // 与相关推荐卡同一统计格排版（用户定版以第2种为准）。
    Widget statGrid(List<(String, String)> cells, int columns) =>
        RepoStatGrid(cells: cells, columns: columns);

    String date10(String v) => v.length >= 10 ? v.substring(0, 10) : v;
    final latest = item.latestTag.isEmpty
        ? date10(item.latestDate)
        : item.latestTag;
    final updated = date10(item.pushedAt);
    // 字段统一口径（刷项目与相关推荐同一套卡）：有就都
    // 显示、没有不占位不写「—」，两边排版间距一致。
    final heroCells = <(String, String)>[
      (tr('下载', 'Downloads'), formatCount(item.downloadCount)),
      ('★ ${tr('星标', 'Stars')}', formatCount(item.stars)),
      if (latest.isNotEmpty) (tr('最新', 'Latest'), latest),
      if (updated.isNotEmpty) (tr('更新', 'Updated'), updated),
    ];
    // 派生/开放问题/安卓包/创建已删（用户定版不恢复）；
    // 主页两边都不显示（用户定版）。详细格只留许可证/
    // 语言/安装包大小/仓库类型，有才显示。
    final hint = state.settings.recoAssetHints[item.fullName.toLowerCase()];
    final sizeBytes = hint == null
        ? 0
        : int.tryParse(hint.split('|').first) ?? 0;
    final detailCells = <(String, String)>[
      if (item.licenseName.isNotEmpty) (tr('许可证', 'License'), item.licenseName),
      if (item.language.isNotEmpty) (tr('语言', 'Language'), item.language),
      // 要下载的安装包大小（系统架构包优先，预取资产
      // 提示；未知不占位，预取到达后卡片原地刷新补上）。
      if (sizeBytes > 0) (tr('安装包大小', 'Package size'), formatBytes(sizeBytes)),
      if (item.isFork != null)
        (
          tr('仓库类型', 'Type'),
          item.isFork! ? tr('派生仓库', 'Fork') : tr('主仓库', 'Original'),
        ),
    ];

    // 三部分排版（用户定版）：顶部头部区铺满往旁边展开、
    // 下部数据区（中间标签区改曲线图）、下部侧边操作栏；
    // 横屏直接两部分左右分栏。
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
              Text(
                item.repoName,
                style: AppTextStyle.title1.of(context),
                maxLines: landscape ? 2 : 3,
                softWrap: true,
              ),
              // 仓库全名与作者分行显示，不挤一排（用户定版；
              // 刷项目与相关推荐共用此卡，改一处两界面同改）。
              Text(
                item.fullName,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.primary),
                maxLines: 3,
                softWrap: true,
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
    // 4板块只排版：不加玻璃不加底（用户定版）。
    Widget block(Widget child) => Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 10,
        vertical: landscape ? 4 : 7,
      ),
      child: child,
    );
    Widget topPart(double width) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        const SizedBox(height: AppSpace.sm),
        AutoTranslatedText(
          text: item.description.isEmpty
              ? item.topics.join(' · ')
              : item.description,
          enabled: state.settings.autoTranslate,
          style: AppTextStyle.title3.of(context),
          maxLines: landscape ? 2 : 5,
        ),
        if (item.topics.isNotEmpty && state.settings.swipeShowTopics) ...[
          const SizedBox(height: AppSpace.sm),
          // 标签自动换行显示全，空间大不溢出不缩字。
          Wrap(
            spacing: 10,
            runSpacing: 6,
            children: [
              for (final t in item.topics.take(8))
                AutoTranslatedLabel(
                  text: t,
                  enabled:
                      state.settings.autoTranslate &&
                      state.settings.autoTranslateTopics,
                  // 中间标签加玻璃小胶囊，跟随设置玻璃档位
                  // （GlassSurface 按档位判定，关档退实色）。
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
        ],
      ],
    );
    // 4板块：1头部 2关键数字 3曲线 4详细，整块玻璃无小底。
    Widget topBlocks(double width) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        block(topPart(width)),
        const SizedBox(height: AppSpace.xs),
        // 横屏左栏宽足够一行 4 格，省一整行高防下半截断。
        if (state.settings.swipeShowStats)
          block(statGrid(heroCells, landscape ? 4 : heroStatColumns(width))),
      ],
    );
    Widget dataPart(double width, double height) {
      final fit = swipeLayoutForAvailable(height);
      final sideLeft = state.settings.recoActionSide == 'left';
      // 4板块比例：头部/关键数字自然高，曲线板块撑满
      // 剩余空白（不再 spaceBetween 留大片空），详细
      // 板块贴底；按钮做进数据板块内侧边中下，随卡走。
      final chartBlock = Expanded(
        child: block(
          RepoDataCharts(
            item: item,
            layout: fit,
            fullNotes: state.settings.fullReleaseNotesInReco,
            mode: state.settings.swipeChartMode,
          ),
        ),
      );
      final detailBlock = block(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            statGrid(detailCells, detailStatColumns(width)),
            Text(
              tr('上下滑连续刷，点卡片进详情', 'Swipe up/down, tap card for details'),
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      );
      final blocks = <String, Widget>{
        if (state.settings.swipeShowChart) 'chart': chartBlock,
        if (state.settings.swipeShowDetail) 'detail': detailBlock,
      };
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final id in state.settings.swipeBlockOrder)
            if (blocks[id] != null) blocks[id]!,
        ],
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
      // 横屏两部分：左头部信息、右数据+侧边操作栏。
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 5,
            child: LayoutBuilder(
              // 矮横屏左栏内容超高时等比适配完整显示，
              // 不再 SingleChildScrollView 静默截断下半
              // （用户截图统计行被卡底切掉）。
              builder: (context, inner) => SizedBox(
                height: inner.maxHeight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: inner.maxWidth,
                    child: topBlocks(inner.maxWidth),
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
      // 竖屏三部分：顶部铺满、下部数据、下部侧边栏。
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(builder: (context, inner) => topBlocks(inner.maxWidth)),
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
          : const EdgeInsets.fromLTRB(12, 6, 12, 6),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: swipeCardMaxWidth(constraints.maxWidth),
          ),
          child: GestureDetector(
            onTap: openDetail,
            // 每个做成一个卡片：每张单独玻璃卡，按钮
            // 在卡片板块内，横竖屏同理。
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
    );
  }
}

class _RepoChartData {
  const _RepoChartData({
    required this.stars,
    required this.commits,
    required this.releases,
    required this.languages,
    required this.contributors,
    required this.health,
    this.notesTag = '',
    this.notesBody = '',
  });
  final List<int> stars;
  final List<int> commits;
  final List<({String tag, int downloads})> releases;
  final List<({String name, double pct})> languages;
  final List contributors;
  final int health;
  final String notesTag;
  final String notesBody;
  bool get isEmpty =>
      stars.length < 2 &&
      commits.length < 2 &&
      !releases.any((e) => e.downloads > 0) &&
      languages.isEmpty &&
      contributors.isEmpty &&
      health < 0;
}

/// 各版本下载量柱状（最小自绘，官方累计下载真实数据）。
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
/// 容量按数据长度对齐（库内窗口=capacity+5），基线贴底，
/// revision 恒 0 表示静态整窗替换不做流式追加。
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

/// 刷项目卡数据板块（与相关推荐同口径）：星标/提交曲线、
/// 各版本下载柱状、语言占比、贡献者、资料完整度。
/// 官方真实数据，无数据整块隐藏不造假；静态缓存防重复请求。
class RepoDataCharts extends StatelessWidget {
  const RepoDataCharts({
    super.key,
    required this.item,
    required this.layout,
    this.fullNotes = false,
    this.mode = 'curve',
  });
  final Repo item;
  final SwipeLayoutSpec layout;

  /// 曲线失败换更新公告完全显示（设置个性化，默认省略）。
  final bool fullNotes;
  final String mode; // curve/notes 用户可选
  static final _cache = <String, Future<_RepoChartData>>{};

  static void _capCache() {
    while (_cache.length > 24) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<_RepoChartData> _load() async {
    final read = GithubRead.instance;
    // 每路单独限时：慢路不拖死整组（旧整组等齐+30 秒
    // 超时判空，已到数据也丢，折线一直暂无数据）。
    Future<List<int>> commits() => read
        .commitActivity(item.owner, item.repoName)
        .timeout(const Duration(seconds: 18), onTimeout: () => const <int>[])
        .catchError((_) => const <int>[]);

    final r = await Future.wait<Object>([
      read
          .starHistory(item.owner, item.repoName)
          .timeout(const Duration(seconds: 18), onTimeout: () => const <int>[])
          .catchError((_) => const <int>[]),
      commits(),
      read
          .releaseDownloads(item.owner, item.repoName)
          .catchError((_) => const <({String tag, int downloads})>[]),
      read
          .languageShares(item.owner, item.repoName)
          .catchError((_) => const <({String name, double pct})>[]),
      read
          .contributors(item.owner, item.repoName, 1)
          .then((p) => p.items.take(8).toList())
          .catchError((_) => const <GhUser>[]),
      read
          .latestReleaseNotes(item.owner, item.repoName)
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => (tag: '', body: ''),
          )
          .catchError((_) => (tag: '', body: '')),
      // 健康分单独短超时，不拖死整组曲线（旧根因）。
      read
          .communityHealth(item.owner, item.repoName)
          .timeout(const Duration(seconds: 6), onTimeout: () => -1)
          .catchError((_) => -1),
    ]);
    return _RepoChartData(
      stars: r[0] as List<int>,
      commits: r[1] as List<int>,
      releases: r[2] as List<({String tag, int downloads})>,
      languages: r[3] as List<({String name, double pct})>,
      contributors: r[4] as List,
      health: r[6] as int,
      notesTag: (r[5] as ({String tag, String body})).tag,
      notesBody: (r[5] as ({String tag, String body})).body,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    _capCache();
    // 按仓库 key 挂载：槽位换仓库时不保留旧 snapshot
    // 图表顶新标题（同类状态不一致）。
    return FutureBuilder<_RepoChartData>(
      key: ValueKey(item.fullName.toLowerCase()),
      future: _cache.putIfAbsent(
        item.fullName.toLowerCase(),
        () => _load().timeout(
          const Duration(seconds: 20),
          onTimeout: () => const _RepoChartData(
            stars: [],
            commits: [],
            releases: [],
            languages: [],
            contributors: [],
            health: -1,
          ),
        ),
      ),
      builder: (context, snap) {
        final d = snap.data;
        // Reserve the chart slot up front: charts arriving late
        // must not grow the block and squeeze/overlap the card.
        final reserved =
            24 +
            layout.chartHeight +
            layout.spacing +
            (layout.showDownloadBars
                ? 24 + layout.chartHeight * 0.4 + layout.spacing
                : 0) +
            40;
        if (d != null &&
            d.notesBody.isNotEmpty &&
            (mode == 'notes' || (d.stars.length < 2 && d.commits.length < 2))) {
          // 用户选更新公告或曲线无数据时显示公告（可选设置，
          // 非无奈兜底）；旁标一行小字。
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  '最新更新公告 ${d.notesTag}',
                  'Latest release notes ${d.notesTag}',
                ),
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
                maxLines: 3,
                softWrap: true,
              ),
              const SizedBox(height: AppSpace.xs),
              Expanded(
                child: ClipRect(
                  child: Text(
                    d.notesBody,
                    style: AppTextStyle.footnote.of(context),
                    maxLines: fullNotes ? null : 8,
                    softWrap: true,
                  ),
                ),
              ),
            ],
          );
        }
        if (d == null || d.isEmpty) {
          // 折线图板块始终在位：加载/无数据明示，不留空白
          // 让人以为没了；空结果不缓存，下次进入重试取数。
          if (d != null) {
            RepoDataCharts._cache.remove(item.fullName.toLowerCase());
          }
          // 曲线板块撑满可用高度填空白（有界时），
          // 无界时回固定槽位防挤压。
          return LayoutBuilder(
            builder: (context, constraints) => SizedBox(
              height: constraints.maxHeight.isFinite
                  ? constraints.maxHeight
                  : layout.chartHeight + 44,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    d == null
                        ? tr('星标与提交曲线加载中…', 'Loading star & commit charts…')
                        : tr('星标与提交曲线暂无数据', 'No star/commit chart data yet'),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                    maxLines: 3,
                    softWrap: true,
                  ),
                  const SizedBox(height: AppSpace.xs),
                  // 加载中用组件库现成 SkeletonPill 脉冲占位
                  // 撑满曲线槽位，不再一条平线加大片空白；
                  // 无数据同样占位明示，下次进入重试。
                  const Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        SkeletonPill(width: double.infinity, height: 18),
                        SkeletonPill(width: double.infinity, height: 18),
                        SkeletonPill(width: double.infinity, height: 18),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        final label = AppTextStyle.footnote
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant);
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: reserved),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (d.stars.length >= 2 || d.commits.length >= 2) ...[
                // 窗口口径（218）：双线叠加先对齐共同窗口
                // （取两者较短的最近 N 周），求和与标签同窗；
                // 只有一条有数据时只报那条，不报另一条的 0。
                Builder(
                  builder: (context) {
                    final weeks = d.stars.length >= 2 && d.commits.length >= 2
                        ? (d.stars.length < d.commits.length
                              ? d.stars.length
                              : d.commits.length)
                        : (d.stars.length >= 2
                              ? d.stars.length
                              : d.commits.length);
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
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          parts.join(' · '),
                          style: label,
                          maxLines: 3,
                          softWrap: true,
                        ),
                        const SizedBox(height: AppSpace.xs),
                        SizedBox(
                          height: layout.chartHeight,
                          width: double.infinity,
                          child: Stack(
                            children: [
                              // prism LineChart 现成件双线叠加，不自绘曲线。
                              if (d.stars.length >= 2)
                                Positioned.fill(
                                  child: _activityChart(stars, scheme.primary),
                                ),
                              if (d.commits.length >= 2)
                                Positioned.fill(
                                  child: _activityChart(
                                    commits,
                                    scheme.tertiary,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                SizedBox(height: layout.spacing),
              ],
              if (layout.showDownloadBars &&
                  d.releases.any((e) => e.downloads > 0)) ...[
                Text(
                  tr('各版本下载量', 'Downloads by version'),
                  style: label,
                  maxLines: 3,
                  softWrap: true,
                ),
                const SizedBox(height: AppSpace.xs),
                SizedBox(
                  height: layout.chartHeight * 0.4,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _BarsPainter([
                      for (final e in d.releases) e.downloads,
                    ], scheme.primary),
                  ),
                ),
                SizedBox(height: layout.spacing),
              ],
              if (d.languages.isNotEmpty) ...[
                // prism ProportionBar 现成件，不手拼色段 Row。
                ProportionBar(
                  segments: [
                    for (var i = 0; i < d.languages.length; i++)
                      (
                        value: (d.languages[i].pct * 1000).round().clamp(
                          1,
                          1000,
                        ),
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
                      .map(
                        (e) => '${e.name} ${(e.pct * 100).toStringAsFixed(0)}%',
                      )
                      .join(' · '),
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 3,
                  softWrap: true,
                ),
              ],
              if (layout.showContributors && d.contributors.isNotEmpty) ...[
                const SizedBox(height: AppSpace.sm),
                Row(
                  children: [
                    Text(tr('贡献者', 'Contributors'), style: label),
                    const SizedBox(width: AppSpace.sm),
                    for (final u in d.contributors)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Avatar(
                          url: u.avatarUrl as String,
                          size: 24,
                          radius: AppCorner.sm,
                          fallbackGlyph: AppGlyphs.person,
                          cacheable: true,
                        ),
                      ),
                  ],
                ),
              ],
              if (d.health >= 0) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  tr('资料完整度 ${d.health}%', 'Profile completeness ${d.health}%'),
                  style: label,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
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
        padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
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
