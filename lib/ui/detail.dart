// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 详情页（3.2 卡片流重新设计）：信息卡 → 版本筛选/资源选择 →
/// 最新版下载区（中间偏上，既定要求）→ 统计网格 → 更新内容 →
/// 关于此应用/关联应用 → 全部版本。排版借鉴上游信息层级，
/// 组件与布局为 UI2 自有实现；统计只用后端真数据，缺失隐藏不编造。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'glyphs.dart';
import 'pages.dart';

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.state,
    required this.repo,
    this.expectedPackageName,
  });

  final AppState state;
  final Repo repo;

  /// 从应用库待确认入口打开时传入：下载后核对 APK 包名，相同才自动关联。
  final String? expectedPackageName;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Repo? _repo;
  List<Release> _releases = const [];
  bool _loading = true;
  String? _error;

  /// 版本筛选：0 稳定版 / 1 预发布 / 2 全部。
  int _filter = 0;
  String? _selectedTag;
  String? _selectedAssetName;
  bool _notesExpanded = false;

  Repo get repo => _repo ?? widget.repo;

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
    try {
      final results = await Future.wait([
        Api.instance.repo(widget.repo.owner, widget.repo.repoName),
        Api.instance.releases(widget.repo.owner, widget.repo.repoName),
      ]);
      if (!mounted) return;
      setState(() {
        _repo = results[0] as Repo;
        _releases = results[1] as List<Release>;
        _loading = false;
        // 无稳定版时默认落到全部，避免下载区空白。
        if (_releases.isNotEmpty && _releases.every((r) => r.prerelease)) {
          _filter = 2;
        }
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  List<Release> get _filtered => switch (_filter) {
    0 => _releases.where((r) => !r.prerelease).toList(),
    1 => _releases.where((r) => r.prerelease).toList(),
    _ => _releases,
  };

  Release? get _selected {
    final list = _filtered;
    if (list.isEmpty) return null;
    for (final r in list) {
      if (r.tag == _selectedTag) return r;
    }
    return list.first;
  }

  Future<void> _download(
    ReleaseAsset asset,
    Release release, {
    String line = 'auto',
    bool? autoInstall,
    String installMethod = 'installer',
  }) async {
    tapHaptic();
    final reused = widget.state.isDownloaded(asset);
    try {
      await widget.state.downloadAsset(
        asset,
        repoFullName: repo.fullName,
        tag: release.tag,
        expectedPackageName: widget.expectedPackageName,
        line: line,
        autoInstall: autoInstall,
        installMethod: installMethod,
      );
      if (!mounted) return;
      setState(() {});
      final install = autoInstall ?? widget.state.settings.autoInstall;
      final notice = widget.state.installNotice;
      showBanner(
        context,
        notice ??
            (reused
                ? '已下载包直接复用，未重新下载'
                : install && installMethod != 'downloadOnly'
                ? '下载完成，已拉起安装，装好后自动收录到应用库'
                : '下载完成，包已保留，可直接安装'),
      );
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    }
  }

  /// 非 APK 资产下载：同一下载引擎，仅下载不安装，完成后可打开/分享。
  Future<void> _downloadFile(ReleaseAsset asset, Release release) async {
    tapHaptic();
    try {
      await widget.state.downloadAsset(
        asset,
        repoFullName: repo.fullName,
        tag: release.tag,
        autoInstall: false,
        installMethod: 'downloadOnly',
      );
      if (!mounted) return;
      setState(() {});
      showBanner(context, '下载完成，已保存到下载目录，可打开或分享');
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    }
  }

  /// 自定义安装完整面板：安装方式 + 下载线路 + 版本/资源 + 下载后动作，
  /// 一次选完确认执行；默认值跟随设置。
  Future<void> _customInstall(ReleaseAsset asset, Release release) async {
    final settings = widget.state.settings;
    var method = settings.installMethod; // system/root/shizuku/thirdParty
    // 设置里存了未知值时回落自动，防 methodLabels[-1] 越界崩。
    if (!const {
      'auto',
      'root',
      'shizuku',
      'dhizuku',
      'system',
      'thirdParty',
    }.contains(method)) {
      method = 'auto';
    }
    var line = 'auto'; // auto/direct/mirror
    var action = 0; // 0 安装 1 仅下载 2 其他应用打开
    final status = await PlatformBridge.instance.installMethodStatus();
    if (!mounted) return;
    const methods = [
      'auto',
      'root',
      'shizuku',
      'dhizuku',
      'system',
      'thirdParty',
    ];
    const methodLabels = [
      '自动（按优先级）',
      'Root 静默',
      'Shizuku 静默',
      'Dhizuku 静默',
      '系统安装器',
      '第三方安装器',
    ];
    const lines = ['auto', 'direct', 'mirror'];
    const lineLabels = ['自动（按设置）', '直连 GitHub', '镜像'];
    const actionLabels = ['下载后安装', '仅下载保留包', '用其他应用打开'];
    String methodSubtitle() => switch (method) {
      'auto' =>
        settings.installPriority
            .map((m) => installMethodLabels[m] ?? m)
            .join(' → '),
      'root' => status.root ? '已检测到 Root' : '未检测到 Root，未就绪',
      'shizuku' =>
        !status.shizukuInstalled
            ? '未安装 Shizuku，未就绪'
            : !status.shizukuRunning
            ? 'Shizuku 未运行，未就绪'
            : status.shizukuPermission
            ? 'Shizuku 已运行并授权'
            : 'Shizuku 已运行，首次会请求授权',
      'dhizuku' =>
        status.dhizukuInstalled
            ? '已检测到 Dhizuku，需在 Dhizuku 中授权本应用'
            : '未安装 Dhizuku，未就绪',
      'thirdParty' =>
        settings.thirdPartyInstallerLabel.isEmpty
            ? '未选择安装器，先在设置里选'
            : settings.thirdPartyInstallerLabel,
      _ => '系统确认安装',
    };
    final confirmed = await showSheet<bool>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final currentRelease = _selected ?? release;
          ReleaseAsset? currentAsset;
          for (final a in currentRelease.assets) {
            if (a.name == _selectedAssetName && a.isApk) currentAsset = a;
          }
          currentAsset ??=
              pickAsset(
                currentRelease.assets,
                settings.targetArch,
                order: settings.pickOrder,
              ).asset ??
              asset;
          Widget row(
            String title,
            String value,
            Future<void> Function() onTap,
          ) => DecorationListItem(
            title: Text(title),
            subtitle: Text(value, softWrap: true),
            trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
            onPressed: () async {
              await onTap();
              if (sheetContext.mounted) setSheetState(() {});
            },
          );
          return PrismScaffold(
            bar: prismBar(
              sheetContext,
              AppBar(
                leading: IconButton(
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                  icon: const GlyphIcon(Glyphs.close),
                  tooltip: '关闭',
                ),
                title: const Text('自定义安装'),
                centerTitle: true,
              ),
            ),
            body: SectionsView(
              children: [
                generateSection(
                  title: '版本与资源',
                  items: [
                    row(
                      '版本',
                      '${currentRelease.tag}${currentRelease.prerelease ? '（预发布）' : ''}',
                      () => _pickRelease(sheetContext),
                    ),
                    row(
                      '资源',
                      '${currentAsset.name} · ${formatBytes(currentAsset.size)}',
                      () => _pickAsset(sheetContext, currentRelease),
                    ),
                  ],
                ),
                generateSection(
                  title: '安装方式',
                  footer: '默认值跟随设置；Root/Shizuku 未就绪会明确提示，不假装成功。',
                  items: [
                    row(
                      '安装方式',
                      '${methodLabels[methods.indexOf(method)]} · ${methodSubtitle()}',
                      () async {
                        final i = await showChoiceSheet(
                          sheetContext,
                          title: '安装方式',
                          labels: methodLabels,
                          current: methods.indexOf(method),
                        );
                        if (i != null) method = methods[i];
                      },
                    ),
                    row('下载线路', lineLabels[lines.indexOf(line)], () async {
                      final i = await showChoiceSheet(
                        sheetContext,
                        title: '下载线路',
                        labels: lineLabels,
                        current: lines.indexOf(line),
                      );
                      if (i != null) line = lines[i];
                    }),
                    row('下载后动作', actionLabels[action], () async {
                      final i = await showChoiceSheet(
                        sheetContext,
                        title: '下载后动作',
                        labels: actionLabels,
                        current: action,
                      );
                      if (i != null) action = i;
                    }),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: FilledButton(
                    onPressed: () => Navigator.of(sheetContext).pop(true),
                    child: const Text('确认执行'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;
    final currentRelease = _selected ?? release;
    ReleaseAsset? currentAsset;
    for (final a in currentRelease.assets) {
      if (a.name == _selectedAssetName && a.isApk) currentAsset = a;
    }
    currentAsset ??=
        pickAsset(
          currentRelease.assets,
          settings.targetArch,
          order: settings.pickOrder,
        ).asset ??
        asset;
    await _download(
      currentAsset,
      currentRelease,
      line: line,
      autoInstall: action != 1,
      installMethod: action == 2 ? 'openWith' : method,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 不整页监听 state：只有收藏星标/下载卡/关联区局部监听，
    // 状态变化不重建整页（信息卡/统计/更新内容不动）。
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          title: Text(
            repo.repoName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            ListenableBuilder(
              listenable: widget.state,
              builder: (context, _) {
                final favorite = widget.state.isFavorite(repo.fullName);
                return IconButton(
                  onPressed: () {
                    tapHaptic();
                    widget.state.toggleFavorite(repo);
                    showBanner(context, favorite ? '已取消收藏' : '已收藏到收藏页');
                  },
                  icon: GlyphIcon(
                    AppGlyphs.star,
                    color: favorite
                        ? context.colorScheme.primary
                        : context.colorScheme.onSurfaceVariant,
                  ),
                  tooltip: favorite ? '取消收藏' : '收藏',
                );
              },
            ),
            if (repo.htmlUrl.isNotEmpty)
              IconButton(
                onPressed: () => openWeb(
                  context,
                  widget.state,
                  repo.htmlUrl,
                  title: repo.fullName,
                ),
                icon: const GlyphIcon(AppGlyphs.external),
                tooltip: '在 GitHub 打开',
              ),
          ],
        ),
      ),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return _skeleton(context);
    final error = _error;
    if (error != null) return ErrorState(message: error, onRetry: _load);
    final selected = _selected;
    final others = [
      for (final release in _filtered)
        if (release.tag != selected?.tag) release,
    ];
    // Sliver 懒构建：头部区块固定，全部版本列表按需构建，
    // 版本再多也不全量构建整页。
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _infoCard(context),
                const SizedBox(height: 16),
                if (_releases.isNotEmpty) ...[
                  SegmentedControl<int>(
                    segments: const [(0, '稳定版'), (1, '预发布'), (2, '全部')],
                    value: _filter,
                    onChanged: (value) {
                      tapHaptic();
                      setState(() {
                        _filter = value;
                        _selectedTag = null;
                        _selectedAssetName = null;
                        _notesExpanded = false;
                      });
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                if (selected != null)
                  ListenableBuilder(
                    listenable: widget.state,
                    builder: (context, _) => _downloadCard(context, selected),
                  )
                else if (_releases.isEmpty)
                  const EmptyState(
                    glyph: AppGlyphs.download,
                    title: '没有 Release',
                    subtitle: '这个仓库还没有发布版本',
                  )
                else
                  const EmptyState(
                    glyph: AppGlyphs.download,
                    title: '该筛选下没有版本',
                    subtitle: '换个筛选看看',
                  ),
                _statsSection(context),
                if (selected != null && selected.body.trim().isNotEmpty)
                  _notesSection(context, selected),
                const SizedBox(height: 24),
                _aboutSection(context),
                const SizedBox(height: 16),
                ListenableBuilder(
                  listenable: widget.state,
                  builder: (context, _) => _associateSection(context),
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Text('全部版本', style: AppTextStyle.headline.of(context)),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ),
        if (others.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              itemCount: others.length,
              itemBuilder: (context, index) =>
                  _releaseTile(context, others[index]),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 24 + context.bottomInset)),
      ],
    );
  }

  /// 详情骨架屏：信息卡/筛选/下载卡/统计网格先出框（同位置同尺寸），
  /// 数据到达原地填充。已知仓库名与头像直接真显示，不闪。
  Widget _skeleton(BuildContext context) {
    final scheme = context.colorScheme;
    Widget card(Widget child) => Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: child,
    );
    return ListView(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        16,
        context.contentTopPadding,
        16,
        24 + context.bottomInset,
      ),
      children: [
        card(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Avatar(url: repo.ownerAvatar, size: 64, radius: 16),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repo.repoName,
                          style: AppTextStyle.title2.of(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 4),
                        const SkeletonText(width: 96),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              const SkeletonText(width: 280),
              const SkeletonText(width: 220),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const SkeletonPill(width: double.infinity, height: 36),
        const SizedBox(height: 12),
        card(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: const [
              SkeletonText(width: 140),
              SizedBox(height: 10),
              SkeletonPill(width: double.infinity, height: 44),
              SizedBox(height: 10),
              SkeletonPill(width: double.infinity, height: 48),
            ],
          ),
        ),
        const SizedBox(height: 24),
        Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(
                child: card(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: const [
                      SkeletonText(width: 44),
                      SizedBox(height: 6),
                      SkeletonText(width: 64),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// 顶部信息卡：图标 + 仓库名 + 作者 + 简介 + 主题。
  Widget _infoCard(BuildContext context) {
    final scheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            scheme.primary.withValues(alpha: 0.20),
            scheme.surfaceContainerHighest,
          ],
        ),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Avatar(url: repo.ownerAvatar, size: 72, radius: 18),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      repo.repoName,
                      style: AppTextStyle.title1.of(context),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      repo.owner,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.primary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (repo.latestDate.length >= 10) ...[
                      const SizedBox(height: 2),
                      Text(
                        '最新发布 ${repo.latestDate.substring(0, 10)}',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (repo.description.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(repo.description, style: AppTextStyle.body.of(context)),
          ],
          if (repo.topics.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final topic in repo.topics.take(8))
                  Semantics(
                    button: true,
                    label: '搜索主题 $topic',
                    onTap: () {
                      tapHaptic();
                      pushPage(
                        context,
                        SearchPage(state: widget.state, initialQuery: topic),
                      );
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        tapHaptic();
                        pushPage(
                          context,
                          SearchPage(state: widget.state, initialQuery: topic),
                        );
                      },
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: context.colorScheme.primary.withValues(
                            alpha: 0.14,
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          topic,
                          style: AppTextStyle.subheadline
                              .of(context)
                              .copyWith(color: context.colorScheme.primary),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 下载区（中间偏上）：版本/资源选择 + 主操作 + 已装操作。
  Widget _downloadCard(BuildContext context, Release release) {
    final scheme = context.colorScheme;
    final arch = widget.state.settings.targetArch;
    final pick = pickAsset(
      release.assets,
      arch,
      order: widget.state.settings.pickOrder,
    );
    ReleaseAsset? chosen;
    for (final a in release.assets) {
      if (a.name == _selectedAssetName && a.isApk) chosen = a;
    }
    chosen ??= pick.found ? pick.asset : null;
    final linked = widget.state.linkedAppForRepo(repo.fullName);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.35),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('获取最新版', style: AppTextStyle.title3.of(context)),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _selectorBox(
                  context,
                  label: '资源',
                  value: chosen?.name ?? '无可用 APK',
                  onPressed: release.apkAssets.isEmpty
                      ? null
                      : () => _pickAsset(context, release),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: _selectorBox(
                  context,
                  label: '版本',
                  value: '${release.tag}${release.prerelease ? ' 预发布' : ''}',
                  onPressed: _filtered.length < 2
                      ? null
                      : () => _pickRelease(context),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            chosen != null
                ? '${formatBytes(chosen.size)} · '
                      '${_selectedAssetName == chosen.name ? '手动选择' : '已按 ${arch.id} 挑包：${pick.reason}'}'
                : pick.reason,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          if (chosen != null)
            ValueListenableBuilder<DownloadState>(
              valueListenable: widget.state.download,
              builder: (context, download, _) {
                // chosen 在此分支已判非空，取局部变量供闭包用。
                final asset = chosen as ReleaseAsset;
                final isThis =
                    download.running && download.fileName == asset.name;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: download.running
                          ? null
                          : () => _download(asset, release),
                      child: Text(
                        isThis
                            ? '下载中…'
                            : widget.state.isDownloaded(asset)
                            ? '已下载，可直接安装'
                            : linked != null
                            ? '下载更新'
                            : '下载并安装',
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: download.running
                          ? null
                          : () => _customInstall(asset, release),
                      child: const Text('自定义安装'),
                    ),
                    DownloadProgressBar(
                      state: widget.state,
                      fileName: asset.name,
                      padding: const EdgeInsets.only(top: 10),
                    ),
                  ],
                );
              },
            )
          else
            for (final asset in release.assets)
              _assetRow(context, asset, release),
          if (linked != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _uninstall(context, linked),
                    child: const Text('卸载'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: () async {
                      final ok = await PlatformBridge.instance.openApp(
                        linked.packageName,
                      );
                      if (!ok && context.mounted) {
                        showBanner(context, '打开失败，应用可能没有启动入口', error: true);
                      }
                    },
                    child: Text('打开 ${linked.label}'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '已装版本 ${linked.versionName}',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  Widget _selectorBox(
    BuildContext context, {
    required String label,
    required String value,
    required VoidCallback? onPressed,
  }) {
    final scheme = context.colorScheme;
    return Semantics(
      button: onPressed != null,
      enabled: onPressed != null,
      label: '$label：$value',
      onTap: onPressed == null
          ? null
          : () {
              tapHaptic();
              onPressed();
            },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed == null
            ? null
            : () {
                tapHaptic();
                onPressed();
              },
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                    Text(value, style: AppTextStyle.body.of(context)),
                  ],
                ),
              ),
              if (onPressed != null)
                GlyphIcon(
                  Glyphs.chevronForward,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pickRelease(BuildContext context) async {
    final chosen = await showSheet<Release>(
      context: context,
      builder: (context) => _pickerSheet<Release>(
        context,
        title: '选择版本',
        items: _filtered,
        label: (r) =>
            '${r.tag}${r.prerelease ? '（预发布）' : ''}'
            '${r.publishedAt.length >= 10 ? ' · ${r.publishedAt.substring(0, 10)}' : ''}',
        selected: (r) => r.tag == _selected?.tag,
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _selectedTag = chosen.tag;
      _selectedAssetName = null;
      _notesExpanded = false;
    });
  }

  Future<void> _pickAsset(BuildContext context, Release release) async {
    final chosen = await showSheet<ReleaseAsset>(
      context: context,
      builder: (context) => _pickerSheet<ReleaseAsset>(
        context,
        title: '选择资源',
        items: release.apkAssets,
        label: (a) => '${a.name} · ${formatBytes(a.size)}',
        selected: (a) =>
            a.name ==
            (_selectedAssetName ??
                pickAsset(
                  release.assets,
                  widget.state.settings.targetArch,
                  order: widget.state.settings.pickOrder,
                ).asset?.name),
      ),
    );
    if (chosen == null || !mounted) return;
    setState(() => _selectedAssetName = chosen.name);
  }

  Widget _pickerSheet<T>(
    BuildContext context, {
    required String title,
    required List<T> items,
    required String Function(T) label,
    required bool Function(T) selected,
  }) {
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const GlyphIcon(Glyphs.close),
            tooltip: '关闭',
          ),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          centerTitle: true,
        ),
      ),
      body: SectionsView(
        children: [
          groupedChoiceSection(
            labels: [for (final item in items) label(item)],
            selected: items.indexWhere(selected),
            onSelected: (i) => Navigator.of(context).pop(items[i]),
          ),
        ],
      ),
    );
  }

  Future<void> _uninstall(BuildContext context, InstalledApp linked) async {
    final confirmed = await showSheet<bool>(
      context: context,
      builder: (context) => PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(context).pop(false),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: '关闭',
            ),
            title: const Text('卸载应用'),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '卸载「${linked.label}」？将拉起系统卸载确认，'
                    'GitApps 里的关联记录保留。',
                    style: AppTextStyle.body.of(context),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: const Text('卸载'),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final ok = await PlatformBridge.instance.uninstallApp(linked.packageName);
    if (!context.mounted) return;
    showBanner(context, ok ? '已拉起系统卸载' : '拉起卸载失败', error: !ok);
    if (ok) {
      await Future<void>.delayed(const Duration(seconds: 2));
      await widget.state.refreshInstalled();
    }
  }

  /// 统计网格：只放后端真数据，零/空隐藏。
  Widget _statsSection(BuildContext context) {
    final stats = <(String, String)>[
      if (repo.stars > 0) ('星标', formatCount(repo.stars)),
      if (repo.forks > 0) ('Fork', formatCount(repo.forks)),
      if (repo.downloadCount > 0) ('下载量', formatCount(repo.downloadCount)),
      if (repo.licenseName.isNotEmpty) ('许可证', repo.licenseName),
      if (repo.language.isNotEmpty) ('语言', repo.language),
      if (repo.latestTag.isNotEmpty) ('最新版', repo.latestTag),
      if (repo.defaultBranch.isNotEmpty) ('默认分支', repo.defaultBranch),
      if (repo.openIssues > 0) ('开放 Issue', formatCount(repo.openIssues)),
    ];
    if (stats.isEmpty) return const SizedBox.shrink();
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text('统计', style: AppTextStyle.headline.of(context)),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 10.0;
            final width = (constraints.maxWidth - gap * 2) / 3;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final (label, value) in stats)
                  Container(
                    width: width,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 4),
                        // 数值完整显示：过长时整体缩小而非省略号截断
                        // （星标/下载量不被格子宽度顶掉）。
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            value,
                            style: AppTextStyle.title2.of(context),
                            maxLines: 1,
                            softWrap: false,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 更新内容：Release notes 轻量渲染，折叠 + 阅读更多。
  Widget _notesSection(BuildContext context, Release release) {
    final scheme = context.colorScheme;
    final blocks = _noteBlocks(release.body);
    if (blocks.isEmpty) return const SizedBox.shrink();
    const collapsedCount = 8;
    final visible = _notesExpanded
        ? blocks
        : blocks.take(collapsedCount).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: Text('更新内容', style: AppTextStyle.headline.of(context)),
            ),
            Text(
              release.tag,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.primary),
            ),
            if (release.publishedAt.length >= 10) ...[
              const SizedBox(width: 8),
              Text(
                release.publishedAt.substring(0, 10),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        for (final block in visible) _noteBlock(context, block),
        if (blocks.length > collapsedCount) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () {
              tapHaptic();
              setState(() => _notesExpanded = !_notesExpanded);
            },
            child: Text(_notesExpanded ? '收起' : '阅读更多'),
          ),
        ],
      ],
    );
  }

  Widget _noteBlock(BuildContext context, _NoteBlock block) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: switch (block.kind) {
        _NoteKind.heading => Text(
          block.text,
          style: AppTextStyle.headline.of(context),
        ),
        _NoteKind.bullet => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('•  ', style: AppTextStyle.body.of(context)),
            Expanded(
              child: Text(block.text, style: AppTextStyle.body.of(context)),
            ),
          ],
        ),
        _NoteKind.quote => Container(
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: scheme.primary, width: 3)),
          ),
          child: Text(
            block.text,
            style: AppTextStyle.body
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        _NoteKind.text => Text(
          block.text,
          style: AppTextStyle.body.of(context),
        ),
      },
    );
  }

  /// 关于此应用：仓库元信息行 + GitHub 入口。
  Widget _aboutSection(BuildContext context) {
    final scheme = context.colorScheme;
    final rows = <(String, String)>[
      ('仓库', repo.fullName),
      if (repo.owner.isNotEmpty) ('作者', repo.owner),
      if (repo.language.isNotEmpty) ('语言', repo.language),
      if (repo.licenseName.isNotEmpty) ('许可证', repo.licenseName),
      if (repo.latestTag.isNotEmpty) ('最新发布', repo.latestTag),
      if (repo.defaultBranch.isNotEmpty) ('默认分支', repo.defaultBranch),
      if (repo.createdAt.length >= 10)
        ('创建时间', repo.createdAt.substring(0, 10)),
      if (repo.pushedAt.length >= 10) ('最近推送', repo.pushedAt.substring(0, 10)),
      if (repo.updatedAt.length >= 10)
        ('更新时间', repo.updatedAt.substring(0, 10)),
      if (repo.homepage.isNotEmpty) ('主页', repo.homepage),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('关于此应用', style: AppTextStyle.headline.of(context)),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++)
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: i == rows.length - 1
                      ? null
                      : BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: scheme.outlineVariant.withValues(
                                alpha: 0.5,
                              ),
                              width: 0.5,
                            ),
                          ),
                        ),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 72,
                        child: Text(
                          rows[i].$1,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          rows[i].$2,
                          style: AppTextStyle.body.of(context),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (repo.htmlUrl.isNotEmpty) ...[
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: () => openWeb(
              context,
              widget.state,
              repo.htmlUrl,
              title: repo.fullName,
            ),
            child: const Text('在 GitHub 打开'),
          ),
        ],
      ],
    );
  }

  /// 关联应用：已关联显示应用+解除；未关联可选已装应用关联（带搜索）。
  Widget _associateSection(BuildContext context) {
    final scheme = context.colorScheme;
    final linked = widget.state.linkedAppForRepo(repo.fullName);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('关联应用', style: AppTextStyle.headline.of(context)),
          const SizedBox(height: 8),
          if (linked != null) ...[
            Row(
              children: [
                AppIcon(packageName: linked.packageName, size: 40),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${linked.label} · ${linked.versionName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: () async {
                widget.state.unlinkMatch(linked.packageName);
                if (context.mounted) showBanner(context, '已解除关联');
              },
              child: const Text('解除关联'),
            ),
          ] else ...[
            Text(
              '关联到已装应用后，应用库可自动检查更新、一键更新。',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () => _pickAppToLink(context),
              child: const Text('关联应用'),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _pickAppToLink(BuildContext context) async {
    if (!widget.state.installedLoaded) {
      await widget.state.refreshInstalled();
    }
    if (!context.mounted) return;
    final chosen = await showSheet<InstalledApp>(
      context: context,
      builder: (context) => _AppPickerSheet(state: widget.state),
    );
    if (chosen == null || !context.mounted) return;
    try {
      // 仓库存在性验证（详情已加载也再验一次，失败不假关联）。
      final verified = await Api.instance.repo(repo.owner, repo.repoName);
      widget.state.linkManually(chosen.packageName, verified.fullName);
      if (context.mounted) {
        showBanner(context, '已关联 ${chosen.label} → ${verified.fullName}');
      }
      try {
        await widget.state.checkUpdate(chosen);
      } catch (_) {}
    } on ApiException catch (e) {
      if (context.mounted) {
        showBanner(context, '仓库验证失败，未关联（${e.message}）', error: true);
      }
    }
  }

  Widget _releaseTile(BuildContext context, Release release) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${release.tag}${release.prerelease ? '（预发布）' : ''}',
            style: AppTextStyle.headline.of(context),
          ),
          if (release.publishedAt.length >= 10)
            Text(
              release.publishedAt.substring(0, 10),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          const SizedBox(height: 4),
          for (final asset in release.assets)
            _assetRow(context, asset, release),
          if (release.assets.isEmpty)
            Text(
              '无资产文件',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  Widget _assetRow(BuildContext context, ReleaseAsset asset, Release release) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecorationListItem(
          leading: GlyphIcon(
            asset.isApk ? AppGlyphs.download : AppGlyphs.file,
            size: 20,
            color: asset.isApk ? scheme.primary : scheme.onSurfaceVariant,
          ),
          title: Text(asset.name, softWrap: true),
          subtitle: Text(
            '${formatBytes(asset.size)} · ${asset.isApk ? 'APK，可下载安装' : '文件，仅下载'}'
            '${widget.state.isDownloaded(asset) ? ' · 已下载' : ''}',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          // 只有点击右侧下载按钮才下载，点行本身不触发防误触。
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!asset.isApk && widget.state.isDownloaded(asset)) ...[
                IconButton(
                  onPressed: () => PlatformBridge.instance.openFile(
                    '${widget.state.downloadDir}/${asset.name}',
                  ),
                  icon: const GlyphIcon(AppGlyphs.external, size: 20),
                  tooltip: '打开文件',
                ),
                IconButton(
                  onPressed: () => PlatformBridge.instance.shareFile(
                    '${widget.state.downloadDir}/${asset.name}',
                  ),
                  icon: const GlyphIcon(AppGlyphs.share, size: 20),
                  tooltip: '分享文件',
                ),
              ],
              IconButton(
                onPressed: () => asset.isApk
                    ? _download(asset, release)
                    : _downloadFile(asset, release),
                icon: GlyphIcon(
                  AppGlyphs.download,
                  size: 22,
                  color: scheme.primary,
                ),
                tooltip: asset.isApk ? '下载并安装' : '下载文件',
              ),
            ],
          ),
          onPressed: null,
        ),
        DownloadProgressBar(
          state: widget.state,
          fileName: asset.name,
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
        ),
      ],
    );
  }
}

enum _NoteKind { heading, bullet, quote, text }

class _NoteBlock {
  const _NoteBlock(this.kind, this.text);
  final _NoteKind kind;
  final String text;
}

/// Release notes 轻量解析：标题/列表/引用/段落，去 Markdown 标记与 HTML，
/// 图片与表格行跳过（不渲染成代码块冒充内容）。
List<_NoteBlock> _noteBlocks(String body) {
  final blocks = <_NoteBlock>[];
  for (final raw in body.split('\n')) {
    var line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('|') || line.startsWith('![')) continue;
    if (RegExp(r'^-{3,}$').hasMatch(line)) continue;
    var kind = _NoteKind.text;
    if (line.startsWith('#')) {
      kind = _NoteKind.heading;
      line = line.replaceFirst(RegExp(r'^#+\s*'), '');
    } else if (RegExp(r'^[-*+]\s+').hasMatch(line)) {
      kind = _NoteKind.bullet;
      line = line.replaceFirst(RegExp(r'^[-*+]\s+'), '');
      line = line.replaceFirst(RegExp(r'^\[[ xX]\]\s*'), '');
    } else if (line.startsWith('>')) {
      kind = _NoteKind.quote;
      line = line.replaceFirst(RegExp(r'^>\s?'), '');
    }
    line = line
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
        .replaceAllMapped(
          RegExp(r'\[([^\]]+)\]\([^)]*\)'),
          (m) => m.group(1) ?? '',
        )
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('**', '')
        .replaceAll('__', '')
        .replaceAll('`', '')
        .trim();
    if (line.isEmpty) continue;
    blocks.add(_NoteBlock(kind, line));
  }
  return blocks;
}

/// 已装应用选择（带搜索）。
class _AppPickerSheet extends StatefulWidget {
  const _AppPickerSheet({required this.state});

  final AppState state;

  @override
  State<_AppPickerSheet> createState() => _AppPickerSheetState();
}

class _AppPickerSheetState extends State<_AppPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final apps = widget.state.installedApps.where((app) {
      if (_query.isEmpty) return true;
      final q = _query.toLowerCase();
      return app.label.toLowerCase().contains(q) ||
          app.packageName.toLowerCase().contains(q);
    }).toList();
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const GlyphIcon(Glyphs.close),
            tooltip: '关闭',
          ),
          title: const Text('选择要关联的应用'),
          centerTitle: true,
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 8),
            child: SearchField(
              hintText: '搜索已装应用',
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
          ),
          Expanded(
            child: apps.isEmpty
                ? const EmptyState(glyph: AppGlyphs.phone, title: '没有匹配的应用')
                : ListView.builder(
                    padding: EdgeInsets.only(
                      bottom:
                          24 +
                          context.bottomInset +
                          MediaQuery.viewInsetsOf(context).bottom,
                    ),
                    itemCount: apps.length,
                    itemBuilder: (context, index) {
                      final app = apps[index];
                      return DecorationListItem(
                        leading: AppIcon(packageName: app.packageName),
                        title: Text(
                          app.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${app.packageName} · ${app.versionName}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () => Navigator.of(context).pop(app),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
