// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 应用库：自动识别分组（可更新/已识别/待确认/未识别）+ 一键更新。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'link_open.dart';

class InstalledPage extends StatefulWidget {
  const InstalledPage({super.key, required this.state});

  final AppState state;

  @override
  State<InstalledPage> createState() => _InstalledPageState();
}

class _InstalledPageState extends State<InstalledPage> {
  final _scroll = ScrollController();
  bool _autoChecked = false;
  bool _refreshing = false;
  String _query = '';

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 下拉刷新：重读已装列表 + 重查更新，防重复触发。
  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      await state.refreshInstalled();
      if (!state.checkingUpdates) await state.checkAllUpdates();
    } finally {
      _refreshing = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
  }

  Future<void> _ensureLoaded() async {
    if (!widget.state.installedLoaded) {
      await widget.state.refreshInstalled();
    }
    if (!_autoChecked && widget.state.settings.autoCheckUpdates) {
      _autoChecked = true;
      await widget.state.checkAllUpdates();
    }
  }

  AppState get state => widget.state;

  Future<void> _oneTapUpdate(InstalledApp app, UpdateInfo info) async {
    tapHaptic();
    final asset = ReleaseAsset(
      name: info.assetName,
      size: info.assetSize,
      url: info.assetUrl,
    );
    try {
      await state.downloadAsset(
        asset,
        repoFullName: info.fullName,
        tag: info.latestTag,
        packageName: app.packageName,
      );
      if (!mounted) return;
      showBanner(
        context,
        state.settings.autoInstall
            ? '${app.label} 下载完成，已拉起系统安装'
            : '${app.label} 下载完成，手动安装即可',
      );
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    }
  }

  Future<void> _processPending(List<InstalledApp> pending) async {
    final chosen = await showSheet<InstalledApp>(
      context: context,
      builder: (context) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: '关闭',
            ),
            title: const Text('待确认 / 已跳过'),
            centerTitle: true,
          ),
        ),
        body: ListView.builder(
          padding: EdgeInsets.only(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemCount: pending.length,
          itemBuilder: (context, index) {
            final app = pending[index];
            return DecorationListItem(
              leading: AppIcon(packageName: app.packageName, size: 48),
              title: Text(
                app.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                state.matches[app.packageName]?.status == 'skipped'
                    ? '已跳过确认，点按手动选择关联'
                    : '可能是 ${state.matches[app.packageName]?.fullName ?? ''}，点按确认',
              ),
              trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
              onPressed: () => Navigator.of(context).pop(app),
            );
          },
        ),
      ),
    );
    if (chosen != null && mounted) await _confirmDialog(chosen);
  }

  Future<void> _confirmDialog(InstalledApp app) async {
    final record = state.matches[app.packageName];
    if (record == null || record.candidates.isEmpty) {
      // 空候选不走死路：给重新识别/手动关联/跳过出路。
      final action = await showFloatingDialog<String>(
        context: context,
        child: AlertDialog(
          title: '${app.label} 还没识别到仓库',
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.refresh),
                title: const Text('重新识别'),
                subtitle: const Text('重新匹配一次仓库'),
                onPressed: () => Navigator.of(context).pop('recognize'),
              ),
              DecorationListItem(
                leading: const GlyphIcon(Glyphs.search),
                title: const Text('搜索仓库关联'),
                subtitle: const Text('搜到仓库点选即关联'),
                onPressed: () => Navigator.of(context).pop('search'),
              ),
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.link),
                title: const Text('粘贴仓库链接手动关联'),
                onPressed: () => Navigator.of(context).pop('link'),
              ),
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.info),
                title: const Text('跳过确认'),
                subtitle: const Text('之后仍可手动关联'),
                onPressed: () => Navigator.of(context).pop('skip'),
              ),
            ],
          ),
        ),
      );
      if (!mounted) return;
      switch (action) {
        case 'recognize':
          await state.recognizeInstalled(force: true);
          if (mounted) await _confirmDialog(app);
        case 'search':
          await showSearchLinkSheet(context, state, app);
        case 'link':
          await showManualLinkDialog(context, state, app);
        case 'skip':
          state.skipMatch(app.packageName);
          if (mounted) showBanner(context, '已跳过确认，之后可手动关联');
      }
      return;
    }
    var wantReRecognize = false;
    var wantSkip = false;
    final chosen = await showFloatingDialog<MatchCandidate>(
      context: context,
      child: AlertDialog(
        title: '${app.label} 是哪个仓库？',
        actions: [
          TextButton(
            onPressed: () {
              wantReRecognize = true;
              Navigator.of(context).pop();
            },
            child: const Text('重新识别'),
          ),
          TextButton(
            onPressed: () {
              wantSkip = true;
              Navigator.of(context).pop();
            },
            child: const Text('不确认'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('都不是'),
          ),
        ],
        child: _CandidateList(
          candidates: record.candidates,
          onOpen: (fullName) => _openDetail(fullName, app.packageName),
        ),
      ),
    );
    if (!mounted) return;
    if (wantSkip) {
      state.skipMatch(app.packageName);
      if (mounted) showBanner(context, '已跳过确认，之后可手动关联');
      return;
    }
    if (wantReRecognize) {
      await state.recognizeInstalled(force: true);
      if (mounted) await _confirmDialog(app);
      return;
    }
    if (chosen != null) {
      state.confirmMatch(app.packageName, chosen);
      if (mounted) showBanner(context, '已关联 ${chosen.fullName}');
      await state.checkUpdate(app).catchError((_) => _dummyInfo(app));
    }
  }

  UpdateInfo _dummyInfo(InstalledApp app) => UpdateInfo(
    packageName: app.packageName,
    fullName: state.linkedFullName(app) ?? '',
    latestTag: '',
    verdict: VersionVerdict.unknown,
  );

  void _openDetail(String fullName, [String? expectedPackageName]) {
    final parts = fullName.split('/');
    if (parts.length < 2 || parts[0].isEmpty || parts[1].isEmpty) {
      showBanner(context, '仓库名不完整：$fullName', error: true);
      return;
    }
    pushPage(
      context,
      DetailPage(
        state: state,
        repo: Repo(
          name: parts.sublist(1).join('/'),
          fullName: fullName,
          ownerLogin: parts[0],
        ),
        expectedPackageName: expectedPackageName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        if (!state.installedLoaded) {
          // 首次加载先出骨架框（与真实行同尺寸），内容后填不跳。
          return SkeletonList(topPadding: context.contentTopPadding);
        }
        final updatable = <InstalledApp>[];
        final recognized = <InstalledApp>[];
        final pending = <InstalledApp>[];
        final unknown = <InstalledApp>[];
        final query = _query.toLowerCase();
        bool matchesQuery(InstalledApp app) {
          if (query.isEmpty) return true;
          return app.label.toLowerCase().contains(query) ||
              app.packageName.toLowerCase().contains(query) ||
              (state.linkedFullName(app) ?? '').toLowerCase().contains(query);
        }

        for (final app in state.installedApps.where(matchesQuery)) {
          final info = state.updateCache[app.packageName];
          if (info != null && info.hasUpdate) {
            updatable.add(app);
          } else if (state.linkedFullName(app) != null) {
            recognized.add(app);
          } else if (state.matches[app.packageName]?.status == 'pending' ||
              state.matches[app.packageName]?.status == 'skipped') {
            pending.add(app);
          } else {
            unknown.add(app);
          }
        }
        final total =
            updatable.length +
            pending.length +
            recognized.length +
            unknown.length;
        return RefreshScrollView(
          controller: _scroll,
          padding: EdgeInsets.only(
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          semanticChildCount: total,
          label: '下拉刷新',
          refreshingLabel: '刷新中',
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: _lazySliver(
            context,
            updatable,
            pending,
            recognized,
            unknown,
            total,
          ),
        );
      },
    );
  }

  /// 懒构建 + 分组收缩：库内 SliverCollapsibleGroups 真接法，
  /// 分组标题可点收缩/展开（计数在标题、箭头指示），默认不收缩，
  /// 收缩状态会话内记住（库内 toggled 集）；条目按需构建，
  /// 状态通知不再整表重建所有行。
  Widget _lazySliver(
    BuildContext context,
    List<InstalledApp> updatable,
    List<InstalledApp> pending,
    List<InstalledApp> recognized,
    List<InstalledApp> unknown,
    int total,
  ) {
    final groups =
        <
              (
                String,
                List<InstalledApp>,
                Widget Function(BuildContext, InstalledApp),
              )
            >[
              ('可更新', updatable, _updatableRow),
              ('待确认', pending, _pendingRow),
              ('已识别', recognized, _recognizedRow),
              ('未识别', unknown, _unknownRow),
            ]
            .where((g) => g.$2.isNotEmpty)
            .toList();
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(child: _topBar(context, updatable.length, pending)),
        if (total == 0)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 48),
              child: EmptyState(
                glyph: Glyphs.search,
                title: '没有匹配「$_query」的应用',
                subtitle: '按应用名、包名或关联仓库名搜索',
              ),
            ),
          ),
        SliverCollapsibleGroups(
          initiallyExpanded: true,
          groups: [
            for (final g in groups)
              CollapsibleGroup(key: g.$1, label: g.$1, itemCount: g.$2.length),
          ],
          itemBuilder: (context, group, index) {
            final app = groups[group].$2[index];
            return KeyedSubtree(
              key: ValueKey(app.packageName),
              child: groups[group].$3(context, app),
            );
          },
        ),
        SliverToBoxAdapter(child: _recognitionFooter(context)),
      ],
    );
  }

  /// 顶部：搜索 + 可更新状态 + 检查更新（识别区垫底，见 _recognitionFooter）。
  Widget _topBar(
    BuildContext context,
    int updateCount,
    List<InstalledApp> pending,
  ) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 正在下载（首页/详情/浏览器发起的含 zip 在内所有文件，
          // 统一走 state.download 单任务状态源，叶子监听不重建列表）。
          ValueListenableBuilder<DownloadState>(
            valueListenable: state.download,
            builder: (context, download, _) {
              if (!download.running) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          GlyphIcon(
                            AppGlyphs.download,
                            size: 20,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '正在下载',
                            style: AppTextStyle.headline.of(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        download.fileName,
                        softWrap: true,
                        style: AppTextStyle.footnote.of(context),
                      ),
                      const SizedBox(height: 8),
                      DownloadProgressBar(
                        state: state,
                        fileName: download.fileName,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          SearchField(
            hintText: '搜索应用名、包名或仓库名',
            onChanged: (value) => setState(() => _query = value.trim()),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  scheme.primary.withValues(alpha: 0.20),
                  scheme.surfaceContainerHighest,
                ],
              ),
              borderRadius: BorderRadius.circular(22),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.primary.withValues(alpha: 0.16),
                  ),
                  child: Center(
                    child: GlyphIcon(
                      AppGlyphs.update,
                      size: 26,
                      color: scheme.primary,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        updateCount > 0 ? '$updateCount 个应用有新版' : '应用都是最新',
                        style: AppTextStyle.title3.of(context),
                      ),
                      Text(
                        pending.isNotEmpty
                            ? '还有 ${pending.length} 个待确认关联'
                            : '已关联应用会自动检查更新',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (state.pendingInstalls.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '${state.pendingInstalls.length} 个应用待确认安装，装好后自动收录到应用库',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          if (state.updateError != null)
            Text(
              state.updateError ?? '',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          if (pending.isNotEmpty) ...[
            const SizedBox(height: 10),
            TonalButton(
              label: '${pending.length} 个待确认/已跳过，点此处理',
              glyph: AppGlyphs.info,
              onPressed: () => _processPending(pending),
            ),
          ],
          const SizedBox(height: 10),
          FilledButton(
            onPressed: state.checkingUpdates
                ? null
                : () async {
                    tapHaptic();
                    await state.checkAllUpdates();
                    if (context.mounted) {
                      showBanner(context, '更新检查完成');
                    }
                  },
            child: Text(state.checkingUpdates ? '检查中…' : '检查更新'),
          ),
        ],
      ),
    );
  }

  /// 底部：自动识别操作区（状态说明/开关/重新识别），垫底不抢顶部。
  Widget _recognitionFooter(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('自动识别', style: AppTextStyle.headline.of(context)),
          const SizedBox(height: 6),
          Text(
            state.settings.autoRecognize
                ? '自动识别会把包名、名称、签名指纹发给后端匹配仓库（匿名，不带账号）。'
                : '自动识别已关闭，不会发送已装信息。',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          if (state.recognizeError != null)
            Text(
              '识别失败：${state.recognizeError}',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          const SizedBox(height: 10),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.compass),
            title: const Text('自动识别开关'),
            subtitle: Text(state.settings.autoRecognize ? '已开启' : '已关闭'),
            trailing: Switch(
              value: state.settings.autoRecognize,
              onChanged: (v) {
                state.updateSettings((s) => s.autoRecognize = v);
                setState(() {});
              },
            ),
            onPressed: () {
              state.updateSettings((s) => s.autoRecognize = !s.autoRecognize);
              setState(() {});
            },
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: state.recognizing
                ? null
                : () async {
                    tapHaptic();
                    await state.refreshInstalled();
                    await state.recognizeInstalled(force: true);
                    if (context.mounted) {
                      showBanner(
                        context,
                        state.settings.autoRecognize
                            ? '重新识别完成'
                            : '自动识别已关闭，先打开开关',
                      );
                    }
                  },
            child: Text(state.recognizing ? '识别中…' : '重新识别'),
          ),
        ],
      ),
    );
  }

  Widget _updatableRow(BuildContext context, InstalledApp app) {
    final info = state.updateCache[app.packageName];
    if (info == null) return _recognizedRow(context, app);
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecorationListItem(
          leading: AppIcon(packageName: app.packageName, size: 48),
          title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${app.versionName} → ${info.latestTag}\n'
            '${info.assetName.isEmpty ? info.pickReason : '${info.assetName} · ${formatBytes(info.assetSize)}'}',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          trailing: info.canOneTapUpdate
              ? TonalButton(
                  label: '更新',
                  glyph: AppGlyphs.update,
                  onPressed: () => _oneTapUpdate(app, info),
                )
              : const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _openDetail(info.fullName),
        ),
        DownloadProgressBar(
          state: state,
          fileName: info.assetName,
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
        ),
      ],
    );
  }

  Widget _pendingRow(BuildContext context, InstalledApp app) {
    final record = state.matches[app.packageName];
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(packageName: app.packageName, size: 48),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        record?.status == 'skipped'
            ? '已跳过确认，点按手动选择关联'
            : '可能是 ${record?.fullName ?? ''}，点按确认',
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
      onPressed: () => _confirmDialog(app),
    );
  }

  Widget _recognizedRow(BuildContext context, InstalledApp app) {
    final fullName = state.linkedFullName(app) ?? app.packageName;
    final info = state.updateCache[app.packageName];
    final scheme = context.colorScheme;
    final status = switch (info?.verdict) {
      VersionVerdict.upToDate => '已是最新 ${app.versionName}',
      VersionVerdict.unknown => '版本待确认（已装 ${app.versionName}）',
      _ => app.versionName,
    };
    return DecorationListItem(
      leading: AppIcon(packageName: app.packageName, size: 48),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '$fullName\n$status',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: IconButton(
        onPressed: () => _unlinkDialog(app),
        icon: const GlyphIcon(AppGlyphs.trash, size: 18),
        tooltip: '解除关联',
      ),
      onPressed: () => _openDetail(fullName),
    );
  }

  Widget _unknownRow(BuildContext context, InstalledApp app) {
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(packageName: app.packageName, size: 48),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${app.packageName} · ${app.versionName}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      onPressed: () => _unknownDialog(app),
    );
  }

  Future<void> _unknownDialog(InstalledApp app) async {
    final action = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: app.label,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecorationListItem(
              leading: const GlyphIcon(Glyphs.search),
              title: const Text('搜索仓库关联'),
              subtitle: const Text('搜到仓库点选即关联'),
              onPressed: () => Navigator.of(context).pop('search'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: const Text('粘贴仓库链接手动关联'),
              subtitle: const Text('关联后可自动检查更新、一键更新'),
              onPressed: () => Navigator.of(context).pop('link'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.play),
              title: const Text('打开应用'),
              onPressed: () => Navigator.of(context).pop('open'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'search') {
      await showSearchLinkSheet(context, state, app);
    } else if (action == 'link') {
      await showManualLinkDialog(context, state, app);
    } else if (action == 'open') {
      await PlatformBridge.instance.openApp(app.packageName);
    }
  }

  Future<void> _unlinkDialog(InstalledApp app) async {
    final ok = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '解除 ${app.label} 的仓库关联？',
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('解除'),
          ),
        ],
        child: const Text('解除后不再自动认回，手动「重新识别」才会再试。'),
      ),
    );
    if (ok == true) {
      state.unlinkMatch(app.packageName);
      if (mounted) showBanner(context, '已解除关联');
    }
  }
}

/// 识别候选列表：全量可滚 + 库内可见滚动条；右侧跳转按钮触控区 56、
/// 图标放大并靠右，文字左移扩宽；行点确认与按钮防误触分离不变。
class _CandidateList extends StatefulWidget {
  const _CandidateList({required this.candidates, required this.onOpen});

  final List<MatchCandidate> candidates;
  final ValueChanged<String> onOpen;

  @override
  State<_CandidateList> createState() => _CandidateListState();
}

class _CandidateListState extends State<_CandidateList> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final candidates = widget.candidates;
    // 分组列表样式（与单选统一）：generateSection 圆角组+分隔线，
    // 不再是 ListView 灰色内框；整行触控确认，跳转按钮防误触分离。
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 420),
      child: Scrollbar(
        controller: _controller,
        thumbVisibility: candidates.length > 3,
        child: SingleChildScrollView(
          controller: _controller,
          padding: const EdgeInsets.only(right: 10),
          child: generateSection(
            items: [
              for (final candidate in candidates)
                DecorationListItem(
                  // 候选行前图标：仓库作者头像（虚线框与应用图标区分），
                  // 加载骨架+淡入，失败占位不空白。
                  leading: Avatar(
                    url: 'https://github.com/${candidate.owner}.png?size=88',
                    size: 44,
                  ),
                  title: Text(candidate.fullName),
                  // 描述与置信度/星标分行独立限行：描述再长也顶不掉
                  // 星标行（此前合拼 maxLines 3 会把星标挤出省略）。
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (candidate.description.isNotEmpty)
                        Text(
                          candidate.description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      Text(
                        '置信度 ${(candidate.confidence * 100).round()}%'
                        '${candidate.stars > 0 ? ' · ★ ${formatCount(candidate.stars)}' : ''}',
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ],
                  ),
                  trailing: SizedBox(
                    width: 56,
                    height: 56,
                    child: IconButton(
                      onPressed: () => widget.onOpen(candidate.fullName),
                      icon: const GlyphIcon(AppGlyphs.external, size: 26),
                      iconSize: 26,
                      padding: EdgeInsets.zero,
                      tooltip: '打开原仓库',
                    ),
                  ),
                  onPressed: () => Navigator.of(context).pop(candidate),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
