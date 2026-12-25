// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 详情页（3.2 卡片流重新设计）：信息卡 → 版本筛选/资源选择 →
/// 最新版下载区（中间偏上，既定要求）→ 统计网格 → 更新内容 →
/// 关于此应用/关联应用 → 全部版本。排版借鉴上游信息层级，
/// 组件与布局为 UI2 自有实现；统计只用后端真数据，缺失隐藏不编造。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:cupertino_native_better/cupertino_native_better.dart';

import '../engine/api.dart';
import '../engine/install_collect.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/repo_explore.dart';
import '../engine/settings.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'pages.dart';

/// 版本筛选四档计数（纯逻辑可单测）：全部/稳定版/预发布/
/// 有所选系统包，计数走引擎 filterReleases 真口径
/// （默认 iOS），筛选菜单逐项显示，不编造。
({int stable, int prerelease, int all, int withPackage}) releaseFilterCounts(
  List<Release> releases, {
  DownloadPlatform platform = DownloadPlatform.ios,
}) => (
  stable: filterReleases(releases, ReleaseListFilter.stable).length,
  prerelease: filterReleases(releases, ReleaseListFilter.prerelease).length,
  all: releases.length,
  withPackage: filterReleases(
    releases,
    ReleaseListFilter.withApk,
    platform: platform,
  ).length,
);

class DetailPage extends StatefulWidget {
  const DetailPage({
    super.key,
    required this.state,
    required this.repo,
    this.expectedPackageName,
    this.branchName,
  });

  final AppState state;
  final Repo repo;

  /// 从应用库待确认入口打开时传入：下载后核对 IPA 包名，相同才自动关联。
  final String? expectedPackageName;

  /// 从分支列表打开时传入：直接在仓库界面看该分支，
  /// 不再跳内置浏览器 tree 页（lhj 定版）。
  final String? branchName;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Repo? _repo;

  /// 是否别人的分支：true 才显示「主仓库与其他分支」入口；
  /// 本身就是主仓库（false）不显示，未知（null）核实前也不先显示。
  bool? _isFork;
  List<Release> _releases = const [];
  bool _loading = true;
  String? _error;

  /// 版本筛选四档（引擎 ReleaseListFilter）：稳定版/预发布/
  /// 全部/有所选系统包，分段与小筛选按钮共用同一状态。
  ReleaseListFilter _filter = ReleaseListFilter.stable;
  String? _selectedTag;
  String? _selectedAssetName;
  bool _notesExpanded = false;

  /// 仓库界面翻译（免费多引擎链，见 engine/translate.dart）。
  String? _descTranslated;
  String? _descEngine;
  bool _descShowTranslated = false;
  bool _descTranslating = false;
  String? _notesTranslated;
  String? _notesEngine;
  String? _notesTranslatedTag;
  bool _notesShowTranslated = false;
  bool _notesTranslating = false;
  bool _descAutoDone = false;

  /// 主题标签手动翻译覆盖：null 跟随设置（默认关），
  /// true 手动翻译标签，false 手动恢复标签原文。
  bool? _topicsTranslateOverride;
  final Set<String> _notesAutoDone = {};
  String _translateTargetSeen = Translator.instance.target;

  /// 直接安装已下载包进行中（防重复拉起安装器）。
  bool _directInstalling = false;

  /// 本仓库待确认安装是否出现过：装好确认后待确认消失，
  /// 据此弹「安装完成」并让下载卡切到已安装状态。
  bool _hadPendingForRepo = false;

  /// 加载/翻译代次：迟到结果不覆盖新仓库/新语种/新版本状态。
  int _loadGen = 0;
  int _descGen = 0;
  int _notesGen = 0;

  /// 星标/收藏切换进行中：禁用按钮防连点把状态翻回去，
  /// 完成提示只认本次结果，不读旧 authError 假报失败。
  bool _togglingFavorite = false;

  Repo get repo => _repo ?? widget.repo;

  @override
  void initState() {
    super.initState();
    _isFork = widget.repo.isFork;
    _hadPendingForRepo = _pendingForRepo != null;
    widget.state.addListener(_onInstallStateChanged);
    PlatformBridge.instance.setCurrentActivity(
      type: 'com.lhjyxy99.gitapps.viewRepo',
      title: widget.repo.fullName,
      url: 'https://github.com/${widget.repo.fullName}',
    );
    _load();
  }

  void _onInstallStateChanged() {
    final hasPending = _pendingForRepo != null;
    if (_hadPendingForRepo && !hasPending && mounted) {
      final linked = widget.state.linkedAppForRepo(repo.fullName);
      if (linked != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          showBanner(
            context,
            tr(
              '已记录：${linked.label} ${linked.versionName} 已写入安装记录',
              'Recorded: ${linked.label} ${linked.versionName} has been saved to install records',
            ),
          );
        });
      }
    }
    _hadPendingForRepo = hasPending;
  }

  @override
  void dispose() {
    widget.state.removeListener(_onInstallStateChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(DetailPage old) {
    super.didUpdateWidget(old);
    // 同一 State 被复用到另一个仓库时整页重置重载，
    // 不拿旧仓库的版本/译文冒充新仓库。
    if (old.repo.fullName.toLowerCase() != widget.repo.fullName.toLowerCase()) {
      _loadGen++;
      _descGen++;
      _notesGen++;
      _repo = null;
      _isFork = widget.repo.isFork;
      _releases = const [];
      _error = null;
      _filter = ReleaseListFilter.stable;
      _selectedTag = null;
      _selectedAssetName = null;
      _notesExpanded = false;
      _descTranslated = null;
      _descEngine = null;
      _descShowTranslated = false;
      _descTranslating = false;
      _notesTranslated = null;
      _notesEngine = null;
      _notesTranslatedTag = null;
      _notesShowTranslated = false;
      _notesTranslating = false;
      _descAutoDone = false;
      _notesAutoDone.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _load();
      });
    }
    // 界面切英文等导致翻译目标变化：旧语种译文作废并按新目标重译。
    if (_translateTargetSeen != Translator.instance.target) {
      _translateTargetSeen = Translator.instance.target;
      _descGen++;
      _notesGen++;
      _descTranslating = false;
      _notesTranslating = false;
      _descTranslated = null;
      _descEngine = null;
      _descShowTranslated = false;
      _notesTranslated = null;
      _notesEngine = null;
      _notesTranslatedTag = null;
      _notesShowTranslated = false;
      _descAutoDone = false;
      _notesAutoDone.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeAutoTranslate();
      });
    }
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    final targetRepo = widget.repo;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await withLoadFailureGrace(
        () => Future.wait([
          Api.instance.repo(targetRepo.owner, targetRepo.repoName),
          Api.instance.releases(targetRepo.owner, targetRepo.repoName),
        ]),
        wait: Duration(
          seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
        ),
        shouldContinue: () => mounted && gen == _loadGen,
      );
      if (!mounted || gen != _loadGen) return;
      final loadedReleases = results[1] as List<Release>;
      var loadedRepo = results[0] as Repo;
      if (loadedReleases.isNotEmpty) {
        // 统计校准（与安卓同口径）：最新发布/下载量以后端
        // 索引为准会滞后，用刚拉到的 Release 列表校准
        // （最新正式版优先；下载量取后端汇总与近 100 版
        // 资产汇总的大者，后者是真实下限，不冒充全量）。
        final latest =
            loadedReleases.where((r) => !r.prerelease).firstOrNull ??
            loadedReleases.first;
        final assetDownloads = loadedReleases.fold<int>(
          0,
          (sum, r) =>
              sum + r.assets.fold<int>(0, (a, e) => a + e.downloadCount),
        );
        loadedRepo = loadedRepo.copyWith(
          latestTag: latest.tag,
          latestDate: latest.publishedAt.isNotEmpty
              ? latest.publishedAt
              : loadedRepo.latestDate,
          downloadCount: assetDownloads > loadedRepo.downloadCount
              ? assetDownloads
              : loadedRepo.downloadCount,
        );
      }
      setState(() {
        _repo = loadedRepo;
        _releases = loadedReleases;
        _loading = false;
        // 无稳定版时默认落到全部，避免下载区空白。
        if (_releases.isNotEmpty && _releases.every((r) => r.prerelease)) {
          _filter = ReleaseListFilter.all;
        }
      });
      _maybeAutoTranslate();
      // 主仓库不显示「主仓库与其他分支」：后端条目常不给 fork 字段，
      // 加载后后台向 GitHub 核实一次（会话缓存），确认是别人的
      // 分支才出现入口，不阻塞详情页、不先闪现再消失。
      _isFork = repo.isFork ?? widget.repo.isFork;
      if (_isFork == null) _checkForkStatus(gen, targetRepo);
    } on ApiException catch (e) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  DownloadPlatform get _platform => widget.state.settings.downloadPlatform;

  List<Release> get _filtered =>
      filterReleases(_releases, _filter, platform: _platform);

  /// 所选系统口径的最新发布：优先带该系统包的最新稳定版，
  /// 其次带包的最新版；没有该系统包时回落仓库最新发布，
  /// 不拿别的系统的版本冒充该系统最新版。iOS 为本机系统
  /// 保持原口径（校准后的 repo.latestTag）。
  String get _platformLatestTag {
    if (_platform == DownloadPlatform.ios) return repo.latestTag;
    final withPackage = _releases
        .where((r) => platformAssets(r.assets, _platform).isNotEmpty)
        .toList();
    if (withPackage.isEmpty) return repo.latestTag;
    return (withPackage.where((r) => !r.prerelease).firstOrNull ??
            withPackage.first)
        .tag;
  }

  /// 所选系统包下载量：只汇总该系统资产的 download_count；
  /// iOS 保持原汇总口径。无数据返回 0 隐藏，不编造。
  int get _platformDownloadCount {
    if (_platform == DownloadPlatform.ios) return repo.downloadCount;
    return _releases.fold<int>(
      0,
      (sum, r) =>
          sum +
          platformAssets(
            r.assets,
            _platform,
          ).fold<int>(0, (a, e) => a + e.downloadCount),
    );
  }

  /// 切版本筛选：选中版本/资源/更新内容展开一并重置，
  /// 不拿上一筛选的选中态串到新列表。
  void _setReleaseFilter(ReleaseListFilter filter) {
    if (_filter == filter) return;
    setState(() {
      _filter = filter;
      _selectedTag = null;
      _selectedAssetName = null;
      _notesExpanded = false;
    });
    _maybeAutoTranslate();
  }

  Release? get _selected {
    final list = _filtered;
    if (list.isEmpty) return null;
    for (final r in list) {
      if (r.tag == _selectedTag) return r;
    }
    // 默认落到带所选系统包的最新版，详情数据与下载按钮
    // 都对应该系统；该筛选下无此系统包才落第一版如实显示。
    for (final r in list) {
      if (platformAssets(r.assets, _platform).isNotEmpty) return r;
    }
    return list.first;
  }

  Future<void> _checkForkStatus(int gen, Repo target) async {
    final isFork = await Api.instance.repoIsFork(target.owner, target.repoName);
    if (!mounted || gen != _loadGen || isFork == null) return;
    if (_isFork != isFork) setState(() => _isFork = isFork);
  }

  /// 打开已下载文件（资产行/下载卡共用同一实现）。
  Future<void> _openDownloadedFile(
    BuildContext context,
    ReleaseAsset asset,
  ) async {
    final ok = await PlatformBridge.instance.openFile(
      '${widget.state.downloadDir}/${widget.state.downloadedFileName(asset)}',
    );
    if (!ok && context.mounted) {
      showBanner(
        context,
        tr('打开文件失败，文件可能已被移动', 'Failed to open file, file may have been moved'),
        error: true,
      );
    }
  }

  /// 分享已下载文件（资产行/下载卡共用同一实现）。
  Future<void> _shareDownloadedFile(
    BuildContext context,
    ReleaseAsset asset,
  ) async {
    final ok = await PlatformBridge.instance.shareFile(
      '${widget.state.downloadDir}/${widget.state.downloadedFileName(asset)}',
    );
    if (!ok && context.mounted) {
      showBanner(
        context,
        tr('分享文件失败，文件可能已被移动', 'Failed to share file, file may have been moved'),
        error: true,
      );
    }
  }

  Future<void> _download(
    ReleaseAsset asset,
    Release release, {
    String line = 'auto',
    bool? autoInstall,
    String installMethod = 'installer',
  }) async {
    tapHaptic();
    final reused = widget.state.isDownloaded(
      asset,
      repo: repo.fullName,
      tag: release.tag,
    );
    final install = autoInstall ?? widget.state.settings.autoInstall;
    // installNotice 是全局单槽且从不清除：本次开始前清掉，
    // 否则上一次的包名不符/静默失败提示会串到这次假报。
    widget.state.installNotice = null;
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
      final notice = widget.state.installNotice;
      final willInstall =
          install &&
          installMethod != 'downloadOnly' &&
          installMethod != 'openWith';
      showBanner(
        context,
        notice ??
            (installMethod == 'openWith'
                ? tr(
                    reused ? '已下载包直接复用，已交给其他应用打开' : '下载完成，已交给其他应用打开',
                    reused
                        ? 'Reused the downloaded package and handed it to another app.'
                        : 'Download complete; handed to another app to open.',
                  )
                : willInstall
                ? tr(
                    reused ? '已下载包直接复用，已拉起安装，安装后写入记录' : '下载完成，已拉起安装，安装后写入记录',
                    reused
                        ? 'Reused the downloaded package; installation started and it will be collected into the library once installed.'
                        : 'The download is completed, the installation has been started, and it will be automatically included in the library after installation.',
                  )
                : tr(
                    reused ? '已下载包直接复用，未重新下载，包已保留可直接安装' : '下载完成，包已保留，可直接安装',
                    reused
                        ? 'Reused the downloaded package without re-downloading; it is kept and can be installed directly.'
                        : 'The download is complete, the package has been retained and can be installed directly.',
                  )),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      final canMirrorRetry =
          e.connectionFailure &&
          line == 'auto' &&
          !widget.state.settings.mirrorEnabled;
      showBanner(
        context,
        e.message,
        error: true,
        actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
        onAction: canMirrorRetry
            ? () => _download(
                asset,
                release,
                line: 'mirror',
                autoInstall: autoInstall,
                installMethod: installMethod,
              )
            : null,
      );
    }
  }

  /// 本仓库的待确认安装包（从应用库安装包列表进来时就是它）：
  /// 优先包名与入口期望一致的，其次最近一条。详情页据此给
  /// 「直接安装」入口，不必对着最新版再走一遍重新下载。
  PendingInstall? get _pendingForRepo {
    final matches =
        widget.state.pendingInstalls.values
            .where((p) => p.fullName == repo.fullName)
            .toList()
          ..sort((a, b) => b.time.compareTo(a.time));
    if (matches.isEmpty) return null;
    for (final p in matches) {
      if (p.packageName == widget.expectedPackageName) return p;
    }
    return matches.first;
  }

  /// 直接安装已下载的待确认包：走应用库旁置「安装」同一链路
  /// （核对记录/包名/版本后按设置安装方式拉起），不重新下载；
  /// 装好确认后自动关联收录并删除待确认记录，失败保留记录可重试。
  Future<void> _installDirect(PendingInstall pending) async {
    if (_directInstalling) return;
    tapHaptic();
    setState(() => _directInstalling = true);
    try {
      await widget.state.installPendingInstall(pending);
      if (!mounted) return;
      setState(() {});
      showBanner(
        context,
        widget.state.pendingInstalls.containsKey(pending.packageName)
            ? tr(
                '已拉起安装，装好后自动关联收录并删除待确认记录',
                'The installation has been started. After installation, it will automatically be associated with the collection and delete the records to be confirmed.',
              )
            : tr(
                '已写入安装记录',
                'The installation is complete and has been automatically associated and included in the library.',
              ),
      );
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } catch (e) {
      if (mounted)
        showBanner(
          context,
          tr('安装失败：$e', 'Installation failed: $e'),
          error: true,
        );
    } finally {
      if (mounted) setState(() => _directInstalling = false);
    }
  }

  /// 非 IPA 资产下载：同一下载引擎，仅下载不安装，完成后可打开/分享。
  Future<void> _downloadFile(
    ReleaseAsset asset,
    Release release, {
    String line = 'auto',
  }) async {
    tapHaptic();
    final reused = widget.state.isDownloaded(
      asset,
      repo: repo.fullName,
      tag: release.tag,
    );
    try {
      await widget.state.downloadAsset(
        asset,
        repoFullName: repo.fullName,
        tag: release.tag,
        line: line,
        autoInstall: false,
        installMethod: 'downloadOnly',
      );
      if (!mounted) return;
      setState(() {});
      showBanner(
        context,
        tr(
          reused ? '本地已有该文件，未重新下载，可打开或分享' : '下载完成，已保存到下载目录，可打开或分享',
          reused
              ? 'This file already exists locally; not re-downloaded. You can open or share it.'
              : 'The download is complete and has been saved to the download directory and can be opened or shared.',
        ),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      final canMirrorRetry =
          e.connectionFailure &&
          line == 'auto' &&
          !widget.state.settings.mirrorEnabled;
      showBanner(
        context,
        e.message,
        error: true,
        actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
        onAction: canMirrorRetry
            ? () => _downloadFile(asset, release, line: 'mirror')
            : null,
      );
    }
  }

  /// 自定义安装完整面板：安装方式 + 下载线路 + 版本/资源 + 下载后动作，
  /// 一次选完确认执行；默认值跟随设置。
  Future<void> _customInstall(ReleaseAsset asset, Release release) async {
    final settings = widget.state.settings;
    var method = settings.installMethod; // iOS 五种
    // 设置里存了未知值时回落自动，防 methodLabels[-1] 越界崩。
    if (!const {
      'auto',
      'inApp',
      'certificate',
      'trollStore',
      'container',
      'share',
    }.contains(method)) {
      method = 'auto';
    }
    var line = 'auto'; // auto/direct/mirror
    var action = 0; // 0 安装 1 仅下载 2 其他应用打开
    final status = await PlatformBridge.instance.installMethodStatus();
    if (!mounted) return;
    const methods = [
      'auto',
      'inApp',
      'certificate',
      'trollStore',
      'container',
      'share',
    ];
    final methodLabels = [
      tr('自动（按优先级）', 'Auto (by priority)'),
      tr('应用内安装', 'In-app install'),
      tr('证书安装', 'Certificate install'),
      tr('巨魔/越狱安装', 'TrollStore / jailbreak'),
      tr('容器运行', 'Container'),
      tr('分享/下载', 'Share / download'),
    ];
    const lines = ['auto', 'direct', 'mirror'];
    final lineLabels = [
      tr('自动（按设置）', 'Automatic (by setting)'),
      tr('直连 GitHub', 'Direct to GitHub'),
      tr('镜像', 'Mirror'),
    ];
    final actionLabels = [
      tr('下载后安装', 'Install after download'),
      tr('仅下载保留包', 'Download only, keep package'),
      tr('用其他应用打开', 'Open with another app'),
    ];
    String methodSubtitle() => switch (method) {
      'auto' =>
        settings.installPriority
            .map((m) => installMethodLabels[m] ?? m)
            .join(' → '),
      'inApp' =>
        status.paired && status.appleIdLoggedIn
            ? tr('已配对并登录，可应用内重签安装', 'Paired and signed in')
            : tr(
                '未就绪：需电脑配对一次并登录 Apple ID（免费账号 7 天续签、最多 3 个）',
                'Not ready: pair with a computer once and sign in with Apple ID',
              ),
      'certificate' =>
        status.hasCertificate
            ? tr('已导入证书，机内重签安装', 'Certificate imported')
            : tr('未导入证书，先在设置里导入 .p12 与描述文件', 'No certificate imported yet'),
      'trollStore' => tr(
        '仅 iOS 14.0–17.0 特定版本，系统检测不了是否已装巨魔，请自选',
        'iOS 14.0-17.0 only; TrollStore cannot be detected',
      ),
      'container' =>
        status.liveContainerDetected
            ? tr('已检测到容器应用，突破 3 个上限（推送/扩展不支持）', 'Container detected')
            : tr('未检测到容器应用，将打开分享', 'Container not detected; share instead'),
      _ => tr('分享给侧载工具或存到文件', 'Share to a sideload tool or Files'),
    };
    final confirmed = await showSheet<bool>(
      context: context,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final currentRelease = _selected ?? release;
          ReleaseAsset? currentAsset;
          for (final a in currentRelease.assets) {
            if (a.name == _selectedAssetName && a.isIpa) currentAsset = a;
          }
          // 切到无 IPA 的版本不回落旧版资产串包：无包明示并禁用执行。
          currentAsset ??= pickAsset(
            currentRelease.assets,
            settings.targetArch,
            order: settings.pickOrder,
          ).asset;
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
                  tooltip: tr('关闭', 'Close'),
                ),
                title: Text(tr('自定义安装', 'Custom installation')),
                centerTitle: true,
              ),
            ),
            body: SectionsView(
              children: [
                generateSection(
                  title: tr('版本与资源', 'Versions and resources'),
                  items: [
                    row(
                      tr('版本', 'Version'),
                      '${currentRelease.tag}${currentRelease.prerelease ? tr('（预发布）', '(Pre-release)') : ''}',
                      () => _pickRelease(sheetContext),
                    ),
                    row(
                      tr('资源', 'Resources'),
                      currentAsset == null
                          ? tr(
                              '该版本没有 iOS 安装包',
                              'This version has no iOS package',
                            )
                          : '${currentAsset.name} · ${formatBytes(currentAsset.size)}',
                      () => _pickAsset(sheetContext, currentRelease),
                    ),
                  ],
                ),
                generateSection(
                  title: tr('安装方式', 'Installation method'),
                  footer: tr(
                    '默认值跟随设置；未就绪会明确提示并可降级分享，不假装成功。',
                    'Follows settings; if not ready it will say so and fall back to share.',
                  ),
                  items: [
                    row(
                      tr('安装方式', 'Installation method'),
                      '${methodLabels[methods.indexOf(method)]} · ${methodSubtitle()}',
                      () async {
                        final i = await showChoiceSheet(
                          sheetContext,
                          title: tr('安装方式', 'Installation method'),
                          labels: methodLabels,
                          current: methods.indexOf(method),
                        );
                        if (i != null) method = methods[i];
                      },
                    ),
                    row(
                      tr('下载线路', 'Download line'),
                      lineLabels[lines.indexOf(line)],
                      () async {
                        final i = await showChoiceSheet(
                          sheetContext,
                          title: tr('下载线路', 'Download line'),
                          labels: lineLabels,
                          current: lines.indexOf(line),
                        );
                        if (i != null) line = lines[i];
                      },
                    ),
                    row(
                      tr('下载后动作', 'Action after download'),
                      actionLabels[action],
                      () async {
                        final i = await showChoiceSheet(
                          sheetContext,
                          title: tr('下载后动作', 'Action after download'),
                          labels: actionLabels,
                          current: action,
                        );
                        if (i != null) action = i;
                      },
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  child: FilledButton(
                    onPressed: currentAsset == null
                        ? null
                        : () => Navigator.of(sheetContext).pop(true),
                    child: Text(
                      currentAsset == null
                          ? tr(
                              '该版本无安装包',
                              'There is no IPA package for this version',
                            )
                          : tr('确认执行', 'Confirm execution'),
                    ),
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
      if (a.name == _selectedAssetName && a.isIpa) currentAsset = a;
    }
    currentAsset ??= pickAsset(
      currentRelease.assets,
      settings.targetArch,
      order: settings.pickOrder,
    ).asset;
    if (currentAsset == null) {
      showBanner(
        context,
        tr(
          '该版本没有 iOS 安装包，已取消',
          'This version has no iOS package and has been cancelled.',
        ),
        error: true,
      );
      return;
    }
    await _download(
      currentAsset,
      currentRelease,
      line: line,
      autoInstall: action != 1,
      installMethod: action == 2 ? 'share' : method,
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
                  onPressed: _togglingFavorite
                      ? null
                      : () async {
                          tapHaptic();
                          final wasLoggedIn = widget.state.isLoggedIn;
                          // 清旧同步错误：完成提示只认本次结果，
                          // 不把上次失败串成本次假失败。
                          widget.state.authError = null;
                          setState(() => _togglingFavorite = true);
                          try {
                            await widget.state.toggleFavorite(repo);
                          } finally {
                            if (mounted) {
                              setState(() => _togglingFavorite = false);
                            }
                          }
                          if (!context.mounted) return;
                          final err = widget.state.authError;
                          final now = widget.state.isFavorite(repo.fullName);
                          final failed = err != null && now == favorite;
                          // 只有切换前后都登录着，才敢说星标已同步；
                          // 中途退出登录只报本地收藏，不假报星标。
                          final starSynced =
                              wasLoggedIn && widget.state.isLoggedIn;
                          showBanner(
                            context,
                            failed
                                ? tr(
                                    '${widget.state.favoriteLabel}同步失败：$err',
                                    '${widget.state.favoriteLabel} sync failed: $err',
                                  )
                                : now
                                ? (starSynced
                                      ? tr(
                                          '已加星标并同步到 GitHub',
                                          'Starred and synced to GitHub',
                                        )
                                      : tr(
                                          '已收藏到收藏页',
                                          'Saved to favorites page',
                                        ))
                                : (starSynced
                                      ? tr('已取消星标', 'Unstarred')
                                      : tr('已取消收藏', 'Removed from favorites')),
                            error: failed,
                          );
                        },
                  icon: GlyphIcon(
                    AppGlyphs.star,
                    color: favorite
                        ? context.colorScheme.primary
                        : context.colorScheme.onSurfaceVariant,
                  ),
                  tooltip: favorite
                      ? tr(
                          '取消${widget.state.favoriteLabel}',
                          'Remove ${widget.state.favoriteLabel}',
                        )
                      : widget.state.favoriteLabel,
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
                tooltip: tr('在 GitHub 打开', 'Open on GitHub'),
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
                if (widget.branchName != null &&
                    widget.branchName!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Card(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        const GlyphIcon(AppGlyphs.link, size: 18),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            tr(
                              '当前分支：${widget.branchName}（发布版本仍按仓库 Release）',
                              'Branch: ${widget.branchName} (releases still follow repository releases)',
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                if (_releases.isNotEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        // 原生分段控件（UISegmentedControl，
                        // 经典观感）：稳定版/预发布/全部三档。
                        child: CNSegmentedControl(
                          labels: [
                            tr('稳定版', 'Stable version'),
                            tr('预发布', 'Pre-release'),
                            tr('全部', 'All'),
                          ],
                          // 有安装包不在分段内：分段落「全部」，
                          // 小按钮胶囊显示当前筛选名，不假装选中。
                          selectedIndex: switch (_filter) {
                            ReleaseListFilter.stable => 0,
                            ReleaseListFilter.prerelease => 1,
                            _ => 2,
                          },
                          semanticLabel: tr('筛选版本', 'Filter versions'),
                          onValueChanged: (value) {
                            tapHaptic();
                            _setReleaseFilter(switch (value) {
                              0 => ReleaseListFilter.stable,
                              1 => ReleaseListFilter.prerelease,
                              _ => ReleaseListFilter.all,
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      // 小筛选按钮：既有小列表玻璃胶囊，四档
                      // 带真计数，选中打勾（与安卓同口径）。
                      GlassMenuButton(
                        label: _filter == ReleaseListFilter.withApk
                            ? tr(
                                '有${_platform.shortLabel}包',
                                'With ${_platform.shortLabel} package',
                              )
                            : tr('筛选', 'Filter'),
                        semanticLabel: tr('筛选版本', 'Filter versions'),
                        items: () {
                          final counts = releaseFilterCounts(
                            _releases,
                            platform: _platform,
                          );
                          return [
                            for (final (filter, label, count) in [
                              (
                                ReleaseListFilter.all,
                                tr('全部', 'All'),
                                counts.all,
                              ),
                              (
                                ReleaseListFilter.stable,
                                tr('稳定版', 'Stable version'),
                                counts.stable,
                              ),
                              (
                                ReleaseListFilter.prerelease,
                                tr('预发布', 'Pre-release'),
                                counts.prerelease,
                              ),
                              (
                                ReleaseListFilter.withApk,
                                tr(
                                  '有${_platform.shortLabel}包',
                                  'With ${_platform.shortLabel} package',
                                ),
                                counts.withPackage,
                              ),
                            ])
                              PopupMenuItem(
                                label: '$label（$count）',
                                checked: _filter == filter,
                                onPressed: () => _setReleaseFilter(filter),
                              ),
                          ];
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                if (selected != null)
                  ListenableBuilder(
                    listenable: widget.state,
                    builder: (context, _) => _downloadCard(context, selected),
                  )
                else if (_releases.isEmpty)
                  EmptyState(
                    glyph: AppGlyphs.download,
                    title: tr('没有 Release', 'No Release'),
                    subtitle: tr(
                      '这个仓库还没有发布版本',
                      'This repository has not released a version yet',
                    ),
                  )
                else
                  EmptyState(
                    glyph: AppGlyphs.download,
                    title: tr(
                      '该筛选下没有版本',
                      'There is no version under this filter',
                    ),
                    subtitle: tr('换个筛选看看', 'Change the filter to see'),
                  ),
                _statsSection(context),
                if (selected != null && selected.body.trim().isNotEmpty)
                  _notesSection(context, selected),
                const SizedBox(height: 20),
                _aboutSection(context),
                const SizedBox(height: 20),
                _exploreSection(context),
                const SizedBox(height: 20),
                ListenableBuilder(
                  listenable: widget.state,
                  builder: (context, _) => _associateSection(context),
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _sectionHeading(context, tr('全部版本', 'All versions')),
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
    Widget card(Widget child) => GlassSurface(
      radius: 20,
      padding: const EdgeInsets.all(16),
      color: scheme.surfaceContainerHighest,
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
    return GlassSurface(
      radius: 24,
      padding: const EdgeInsets.all(18),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          scheme.primary.withValues(alpha: 0.20),
          scheme.surfaceContainerHighest,
        ],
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
                        tr(
                          '最新发布 ${repo.latestDate.substring(0, 10)}',
                          'Latest release ${repo.latestDate.substring(0, 10)}',
                        ),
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
            Text(
              _descShowTranslated && _descTranslated != null
                  ? _descTranslated!
                  : repo.description,
              style: AppTextStyle.body.of(context),
            ),
            if (!isMostlyTarget(
              repo.description,
              Translator.instance.target,
            )) ...[
              const SizedBox(height: 8),
              _translateToggle(
                context,
                translating: _descTranslating,
                showTranslated: _descShowTranslated,
                engine: _descEngine,
                onTap: _toggleDescTranslate,
              ),
            ],
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              AppGlassChip(
                label: tr('相关应用', 'Related apps'),
                onPressed: () {
                  tapHaptic();
                  openSearchPage(context, widget.state, relatedRepo: repo);
                },
              ),
              AppGlassChip(
                label: tr('作者的其他应用', 'Other applications by the author'),
                onPressed: () {
                  tapHaptic();
                  openSearchPage(
                    context,
                    widget.state,
                    initialQuery: 'user:${repo.owner}',
                  );
                },
              ),
            ],
          ),
          if (repo.topics.isNotEmpty) ...[
            const SizedBox(height: 10),
            // 标签翻译默认关：手动按钮开启才译，已译点按恢复原文。
            Align(
              alignment: Alignment.centerLeft,
              child: _translateToggle(
                context,
                translating: false,
                showTranslated:
                    _topicsTranslateOverride ??
                    (widget.state.settings.autoTranslate &&
                        widget.state.settings.autoTranslateTopics),
                engine: null,
                onTap: () => setState(() {
                  final current =
                      _topicsTranslateOverride ??
                      (widget.state.settings.autoTranslate &&
                          widget.state.settings.autoTranslateTopics);
                  _topicsTranslateOverride = !current;
                }),
                translateLabel: tr(
                  '翻译标签为${Translator.instance.targetLabel}',
                  'Translate tags to ${Translator.instance.targetLabel}',
                ),
                restoreLabel: tr('恢复标签原文', 'Show original tags'),
              ),
            ),
            const SizedBox(height: 8),
            // 小标签在简介下方横向排列、自动换行，不再整行撑满；
            // 用库内 Chip 真组件，点按仍搜索该主题。
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final topic in repo.topics.take(8))
                  Semantics(
                    button: true,
                    label: tr('搜索主题 $topic', 'Search topic $topic'),
                    child: AutoTranslatedLabel(
                      text: topic,
                      enabled:
                          _topicsTranslateOverride ??
                          (widget.state.settings.autoTranslate &&
                              widget.state.settings.autoTranslateTopics),
                      builder: (label) => AppGlassChip(
                        label: label,
                        onPressed: () {
                          tapHaptic();
                          openSearchPage(
                            context,
                            widget.state,
                            initialTopic: topic,
                          );
                        },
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
      if (a.name == _selectedAssetName && a.isIpa) chosen = a;
    }
    chosen ??= pick.found ? pick.asset : null;
    final linked = widget.state.linkedAppForRepo(repo.fullName);
    // 已装版本不低于所选版本：装好了就切已安装状态，
    // 不再恒显「直接安装（已下载）」让人以为没装上。
    final installedThisRelease =
        linked != null &&
        compareVersions(
              latestTag: release.tag,
              installedVersion: linked.versionName,
            ).verdict ==
            VersionVerdict.upToDate;
    return GlassSurface(
      radius: 24,
      padding: const EdgeInsets.all(18),
      color: scheme.surfaceContainerHighest,
      border: Border.all(
        color: scheme.primary.withValues(alpha: 0.35),
        width: 1.2,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            // 选了旧版/预发布就如实说此版本，不恒称最新版。
            _releases.where((r) => !r.prerelease).firstOrNull?.tag ==
                    release.tag
                ? tr('获取最新版', 'Get the latest version')
                : _releases.firstOrNull?.tag == release.tag
                ? tr('获取最新预发布版', 'Get the latest pre-release')
                : tr('获取此版本', 'Get this version'),
            style: AppTextStyle.title3.of(context),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _selectorBox(
                  context,
                  label: tr('资源', 'Resources'),
                  value: chosen?.name ?? tr('无可用 IPA', 'No IPA available'),
                  onPressed: release.ipaAssets.isEmpty
                      ? null
                      : () => _pickAsset(context, release),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: _selectorBox(
                  context,
                  label: tr('版本', 'Version'),
                  value:
                      '${release.tag}${release.prerelease ? tr(' 预发布', 'Pre-release') : ''}',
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
                      '${_selectedAssetName == chosen.name ? tr('手动选择', 'Manual selection') : tr('已按 ${arch.id} 挑包：${pick.reason}', 'Pressed ${arch.id} to pick a bag: ${pick.reason}')}'
                : pick.reason,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          // 当前版本无可用 IPA 但本地有待确认包时，直接安装入口照样给。
          if (chosen == null &&
              _pendingForRepo != null &&
              !installedThisRelease) ...[
            FilledButton(
              onPressed: _directInstalling
                  ? null
                  : () => _installDirect(_pendingForRepo!),
              child: Text(
                _directInstalling
                    ? tr('安装中…', 'Installing…')
                    : tr(
                        '直接安装（已下载，不重新下载）',
                        'Direct installation (already downloaded, no re-downloading)',
                      ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          if (chosen != null)
            ValueListenableBuilder<DownloadState>(
              valueListenable: widget.state.download,
              builder: (context, download, _) {
                // chosen 在此分支已判非空，取局部变量供闭包用。
                final asset = chosen as ReleaseAsset;
                final isThis =
                    download.running && download.fileName == asset.name;
                final downloadedChosen = widget.state.isDownloaded(
                  asset,
                  repo: repo.fullName,
                  tag: release.tag,
                );
                // 从安装包列表进来（或本仓库有待确认包）时，本地已有
                // 下载好的包：给独立的「直接安装」主按钮，不重新下载；
                // 待确认包可能不是当前选中的最新版资源，也照样能装。
                // 无待确认但选中资源已下载时同样直接安装（复用本地包）。
                final pending = _pendingForRepo;
                final busy = download.running || _directInstalling;
                // 待确认包版本已装上（确认收录可能还没跑完）：
                // 同样切已安装状态，不再给直接安装。
                final pendingSatisfied =
                    pending != null &&
                    linked != null &&
                    linked.packageName == pending.packageName &&
                    (pending.ipaVersionCode > 0
                        ? linked.versionCode >= pending.ipaVersionCode
                        : pending.ipaVersionName.isNotEmpty &&
                              linked.versionName == pending.ipaVersionName);
                final showDirect =
                    (pending != null || downloadedChosen) &&
                    !installedThisRelease &&
                    !pendingSatisfied;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (showDirect) ...[
                      FilledButton(
                        onPressed: busy
                            ? null
                            : pending != null
                            ? () => _installDirect(pending)
                            : () =>
                                  _download(asset, release, autoInstall: true),
                        child: Text(
                          _directInstalling
                              ? tr('安装中…', 'Installing…')
                              : tr(
                                  '直接安装（已下载，不重新下载）',
                                  'Direct installation (already downloaded, no re-downloading)',
                                ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        pending != null
                            ? tr(
                                    '本地包：${pending.assetName}',
                                    'Local package:${pending.assetName}',
                                  ) +
                                  '${pending.tag.isNotEmpty ? ' · ${pending.tag}' : ''}' +
                                  tr(
                                    '，装好后自动关联收录',
                                    ', automatically associated and included after installation',
                                  )
                            : tr(
                                '本地已有该版本安装包，直接拉起安装',
                                'You already have this version of the IPA package locally, just pull it up and install it.',
                              ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (installedThisRelease) ...[
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () async {
                                final ok = await PlatformBridge.instance
                                    .openApp(linked.packageName);
                                if (!ok && context.mounted) {
                                  showBanner(
                                    context,
                                    tr(
                                      '打开失败，应用可能没有启动入口',
                                      'Failed to open, the application may not have a startup entry',
                                    ),
                                    error: true,
                                  );
                                }
                              },
                        child: Text(
                          tr(
                            '已安装 ${linked.versionName} · 打开',
                            'Installed ${linked.versionName} · Open',
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        tr(
                          '该版本已写入安装记录',
                          'This version is installed and collected into the library',
                        ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (showDirect || installedThisRelease)
                      OutlinedButton(
                        onPressed: busy
                            ? null
                            : () => _download(asset, release),
                        child: Text(
                          isThis
                              ? tr('下载中…', 'Downloading…')
                              : !widget.state.settings.autoInstall
                              ? tr(
                                  '重新下载（不自动安装）',
                                  'Download again (no automatic installation)',
                                )
                              : tr('重新下载并安装', 'Download and install again'),
                        ),
                      )
                    else
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () => _download(asset, release),
                        child: Text(
                          isThis
                              ? tr('下载中…', 'Downloading…')
                              : !widget.state.settings.autoInstall
                              ? tr(
                                  '下载（不自动安装）',
                                  'Download (does not install automatically)',
                                )
                              : linked != null &&
                                    compareVersions(
                                          latestTag: release.tag,
                                          installedVersion: linked.versionName,
                                        ).verdict ==
                                        VersionVerdict.newer
                              ? tr('下载更新', 'Download updates')
                              : linked != null
                              ? tr(
                                  '下载并安装此版本',
                                  'Download and install this version',
                                )
                              : tr('下载并安装', 'Download and install'),
                        ),
                      ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => _customInstall(asset, release),
                      child: Text(tr('自定义安装', 'Custom installation')),
                    ),
                    // 已下载的包：下载卡直接给打开/分享（原生
                    // CNButton bordered 经典观感），不必再去
                    // 资产行找；与安卓下载卡同口径。
                    if (downloadedChosen) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: CNButton(
                              label: tr('打开文件', 'Open file'),
                              enabled: !busy,
                              config: const CNButtonConfig(
                                style: CNButtonStyle.bordered,
                                minHeight: 44,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _openDownloadedFile(context, asset),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: CNButton(
                              label: tr('分享文件', 'Share file'),
                              enabled: !busy,
                              config: const CNButtonConfig(
                                style: CNButtonStyle.bordered,
                                minHeight: 44,
                              ),
                              onPressed: busy
                                  ? null
                                  : () => _shareDownloadedFile(context, asset),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        tr(
                          '本地已有该包，可直接打开或分享',
                          'Already downloaded; open or share it directly',
                        ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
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
                    child: Text(tr('卸载', 'Uninstall')),
                  ),
                ),
                if (!installedThisRelease) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () async {
                        final ok = await PlatformBridge.instance.openApp(
                          linked.packageName,
                        );
                        if (!ok && context.mounted) {
                          showBanner(
                            context,
                            tr(
                              '打开失败，应用可能没有启动入口',
                              'Failed to open, the application may not have a startup entry',
                            ),
                            error: true,
                          );
                        }
                      },
                      child: Text(
                        tr('打开 ${linked.label}', 'Open ${linked.label}'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              tr(
                '已装版本 ${linked.versionName}',
                'Installed version ${linked.versionName}',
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
        child: GlassSurface(
          radius: 14,
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: scheme.surface,
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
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
        title: tr('选择版本', 'Select version'),
        items: _filtered,
        label: (r) =>
            '${r.tag}${r.prerelease ? tr('（预发布）', '(Pre-release)') : ''}'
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
    _maybeAutoTranslate();
  }

  Future<void> _pickAsset(BuildContext context, Release release) async {
    final chosen = await showSheet<ReleaseAsset>(
      context: context,
      builder: (context) => _pickerSheet<ReleaseAsset>(
        context,
        title: tr('选择资源', 'Select resources'),
        items: release.ipaAssets,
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
            tooltip: tr('关闭', 'Close'),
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
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('卸载应用', 'Uninstall app')),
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
                    tr(
                          '卸载「${linked.label}」？将拉起系统卸载确认，',
                          'Uninstall "${linked.label}"? Will pull up system uninstall to confirm,',
                        ) +
                        tr(
                          'GitApps 里的关联记录保留。',
                          'Associated record retention in GitApps.',
                        ),
                    style: AppTextStyle.body.of(context),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(tr('卸载', 'Uninstall')),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    child: Text(tr('取消', 'Cancel')),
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
    showBanner(
      context,
      ok
          ? tr('已拉起系统卸载', 'System uninstall has been initiated')
          : tr('拉起卸载失败', 'Failed to pull up and uninstall'),
      error: !ok,
    );
    if (ok) {
      await Future<void>.delayed(const Duration(seconds: 2));
      await widget.state.refreshInstalled();
    }
  }

  /// 统计网格：只放后端真数据，零/空隐藏。
  Widget _statsSection(BuildContext context) {
    final stats = <(String, String)>[
      if (repo.stars > 0) (tr('星标', 'Stars'), formatCount(repo.stars)),
      if (repo.forks > 0) ('Fork', formatCount(repo.forks)),
      if (_platformDownloadCount > 0)
        (
          _platform == DownloadPlatform.ios
              ? tr('下载量', 'Downloads')
              : tr(
                  '下载量（${_platform.shortLabel}）',
                  'Downloads (${_platform.shortLabel})',
                ),
          formatCount(_platformDownloadCount),
        ),
      if (repo.licenseName.isNotEmpty) (tr('许可证', 'License'), repo.licenseName),
      if (repo.language.isNotEmpty) (tr('语言', 'Language'), repo.language),
      if (_platformLatestTag.isNotEmpty)
        (
          _platform == DownloadPlatform.ios
              ? tr('最新发布', 'Latest release')
              : tr(
                  '最新发布（${_platform.shortLabel}）',
                  'Latest (${_platform.shortLabel})',
                ),
          _platformLatestTag,
        ),
      if (repo.defaultBranch.isNotEmpty)
        (tr('默认分支', 'Default branch'), repo.defaultBranch),
      if (repo.openIssues > 0)
        (tr('开放 Issue', 'Open Issue'), formatCount(repo.openIssues)),
    ];
    if (stats.isEmpty) return const SizedBox.shrink();
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 20),
        _sectionHeading(context, tr('统计', 'Statistics')),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 8.0;
            final width = (constraints.maxWidth - gap * 2) / 3;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final (label, value) in stats)
                  GlassSurface(
                    width: width,
                    radius: 14,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    color: scheme.surfaceContainer,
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

  /// 翻译切换小按钮：未译「翻译为目标语种」、已译「恢复原文」
  /// （不叫取消翻译，译文保留再点可切回），附引擎来源标注。
  Widget _translateToggle(
    BuildContext context, {
    required bool translating,
    required bool showTranslated,
    required String? engine,
    required VoidCallback onTap,
    String? translateLabel,
    String? restoreLabel,
  }) {
    final scheme = context.colorScheme;
    final label = translating
        ? tr('翻译中…', 'Translating…')
        : showTranslated
        ? (restoreLabel ?? tr('恢复原文', 'Show original'))
        : translateLabel ??
              tr(
                '翻译为${Translator.instance.targetLabel}',
                'Translate to ${Translator.instance.targetLabel}',
              );
    return Semantics(
      button: true,
      label: label,
      onTap: translating ? null : onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: translating
            ? null
            : () {
                tapHaptic();
                onTap();
              },
        child: GlassSurface(
          radius: 18,
          constraints: const BoxConstraints(minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          color: scheme.primary.withValues(alpha: 0.14),
          tint: scheme.primary.withValues(alpha: 0.14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GlyphIcon(AppGlyphs.translate, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                showTranslated && engine != null
                    ? '$label · ${engine == '原文' ? tr('原文', 'Original') : engine}'
                    : label,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.primary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 自动翻译（设置分项，默认全开）：详情简介/更新内容进页自动译，
  /// 失败保留原文不弹错；用户手动切回原文后不反复自动译。
  void _maybeAutoTranslate() {
    final st = widget.state.settings;
    if (!st.autoTranslate) return;
    if (st.autoTranslateDetail &&
        !_descAutoDone &&
        repo.description.isNotEmpty &&
        !isMostlyTarget(repo.description, Translator.instance.target)) {
      _descAutoDone = true;
      _toggleDescTranslate(auto: true);
    }
    final sel = _selected;
    if (st.autoTranslateNotes &&
        sel != null &&
        sel.body.trim().isNotEmpty &&
        !_notesAutoDone.contains(sel.tag) &&
        !isMostlyTarget(sel.body, Translator.instance.target)) {
      _notesAutoDone.add(sel.tag);
      _toggleNotesTranslate(sel, auto: true);
    }
  }

  Future<void> _toggleDescTranslate({bool auto = false}) async {
    if (_descShowTranslated) {
      setState(() => _descShowTranslated = false);
      return;
    }
    if (_descTranslated != null) {
      setState(() => _descShowTranslated = true);
      return;
    }
    final gen = ++_descGen;
    final source = repo.description;
    final target = Translator.instance.target;
    setState(() => _descTranslating = true);
    try {
      final result = await Translator.instance.translate(source);
      // 期间切了语种/仓库：旧译文作废，不回填假状态。
      if (!mounted || gen != _descGen || repo.description != source) {
        if (mounted && gen == _descGen) {
          setState(() => _descTranslating = false);
        }
        return;
      }
      setState(() {
        _descTranslated = result.text;
        _descEngine = result.engine;
        _descShowTranslated = true;
        _descTranslating = false;
      });
    } catch (e) {
      if (!mounted || gen != _descGen) return;
      setState(() => _descTranslating = false);
      if (!auto && Translator.instance.target == target) {
        showBanner(context, '$e', error: true);
      }
    }
  }

  Future<void> _toggleNotesTranslate(
    Release release, {
    bool auto = false,
  }) async {
    if (_notesShowTranslated && _notesTranslatedTag == release.tag) {
      setState(() => _notesShowTranslated = false);
      return;
    }
    if (_notesTranslated != null && _notesTranslatedTag == release.tag) {
      setState(() => _notesShowTranslated = true);
      return;
    }
    final gen = ++_notesGen;
    setState(() => _notesTranslating = true);
    try {
      // 更新内容可能很长，翻译前 6000 字并如实标注截断。
      final body = release.body.trim();
      final truncated = body.length > 6000;
      final result = await Translator.instance.translate(
        truncated ? body.substring(0, 6000) : body,
      );
      // 期间切了版本/语种：旧版本译文不冒充当前版本。
      if (!mounted || gen != _notesGen || _selected?.tag != release.tag) {
        if (mounted && gen == _notesGen) {
          setState(() => _notesTranslating = false);
        }
        return;
      }
      setState(() {
        _notesTranslated = truncated
            ? '${result.text}\n${tr('（更新内容较长，仅翻译前 6000 字）', '(Long notes: first 6000 characters translated)')}'
            : result.text;
        _notesEngine = result.engine;
        _notesTranslatedTag = release.tag;
        _notesShowTranslated = true;
        _notesTranslating = false;
      });
    } catch (e) {
      if (!mounted || gen != _notesGen) return;
      setState(() => _notesTranslating = false);
      if (!auto) showBanner(context, '$e', error: true);
    }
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
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                tr('更新内容', 'Release notes'),
                style: AppTextStyle.headline.of(context),
              ),
            ),
            if (!isMostlyTarget(release.body, Translator.instance.target)) ...[
              _translateToggle(
                context,
                translating: _notesTranslating,
                showTranslated:
                    _notesShowTranslated && _notesTranslatedTag == release.tag,
                engine: _notesTranslatedTag == release.tag
                    ? _notesEngine
                    : null,
                onTap: () => _toggleNotesTranslate(release),
              ),
              const SizedBox(width: 8),
            ],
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
        if (_notesShowTranslated &&
            _notesTranslatedTag == release.tag &&
            _notesTranslated != null)
          for (final para in _notesTranslated!.split('\n'))
            if (para.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(para, style: AppTextStyle.body.of(context)),
              )
            else
              const SizedBox.shrink()
        else
          for (final block in visible) _noteBlock(context, block),
        if (blocks.length > collapsedCount) ...[
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () {
              tapHaptic();
              setState(() => _notesExpanded = !_notesExpanded);
            },
            child: Text(
              _notesExpanded ? tr('收起', 'Close') : tr('阅读更多', 'Read more'),
            ),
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

  /// 板块标题：详情页下半区统一层级（标题在卡外、左对齐）。
  Widget _sectionHeading(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 8),
      child: Text(title, style: AppTextStyle.headline.of(context)),
    );
  }

  /// 板块卡片：统一底色/圆角，避免各板块各长各样。
  Widget _sectionCard(BuildContext context, Widget child) {
    return GlassSurface(
      radius: 18,
      color: context.colorScheme.surfaceContainer,
      border: Border.all(
        color: context.colorScheme.outlineVariant.withValues(alpha: 0.35),
        width: 0.5,
      ),
      clip: true,
      child: child,
    );
  }

  /// 关于此应用：身份行 + 关键事实两列网格 + 日期等次要行，
  /// 不再九行等高长列表把页面拉得很长；信息一条不删。
  Widget _aboutSection(BuildContext context) {
    final scheme = context.colorScheme;
    final facts = <(String, String)>[
      if (repo.language.isNotEmpty) (tr('语言', 'Language'), repo.language),
      if (repo.licenseName.isNotEmpty) (tr('许可证', 'License'), repo.licenseName),
      if (_platformLatestTag.isNotEmpty)
        (
          _platform == DownloadPlatform.ios
              ? tr('最新发布', 'Latest release')
              : tr(
                  '最新发布（${_platform.shortLabel}）',
                  'Latest (${_platform.shortLabel})',
                ),
          _platformLatestTag,
        ),
      if (repo.defaultBranch.isNotEmpty)
        (tr('默认分支', 'Default branch'), repo.defaultBranch),
    ];
    final rows = <(String, String)>[
      if (repo.createdAt.length >= 10)
        (tr('创建时间', 'Created'), repo.createdAt.substring(0, 10)),
      if (repo.pushedAt.length >= 10)
        (tr('最近推送', 'Last push'), repo.pushedAt.substring(0, 10)),
      if (repo.updatedAt.length >= 10)
        (tr('更新时间', 'Updated'), repo.updatedAt.substring(0, 10)),
      if (repo.homepage.isNotEmpty) (tr('主页', 'Homepage'), repo.homepage),
    ];
    Widget divider() => Padding(
      padding: const EdgeInsets.only(left: 16),
      child: Container(
        height: 0.5,
        color: scheme.outlineVariant.withValues(alpha: 0.45),
      ),
    );
    Widget factCell((String, String) fact) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fact.$1,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            fact.$2,
            style: AppTextStyle.subheadline.of(context, emphasized: true),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeading(context, tr('关于此应用', 'About this app')),
        _sectionCard(
          context,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 身份行：仓库全名为主、作者为辅，不再占两行等高列表。
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      repo.fullName,
                      style: AppTextStyle.callout.of(context, emphasized: true),
                    ),
                    if (repo.owner.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        '${tr('作者', 'Author')} · ${repo.owner}',
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (facts.isNotEmpty) ...[
                divider(),
                for (var i = 0; i < facts.length; i += 2) ...[
                  if (i > 0) divider(),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: factCell(facts[i])),
                        Expanded(
                          child: i + 1 < facts.length
                              ? factCell(facts[i + 1])
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
              for (final row in rows) ...[
                divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 88,
                        child: Text(
                          row.$1,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          row.$2,
                          style: AppTextStyle.callout.of(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (repo.htmlUrl.isNotEmpty) ...[
                divider(),
                DecorationListItem(
                  separated: false,
                  leading: GlyphIcon(
                    AppGlyphs.external,
                    size: 20,
                    color: scheme.primary,
                  ),
                  title: Text(
                    tr('在 GitHub 打开', 'Open on GitHub'),
                    style: AppTextStyle.callout
                        .of(context)
                        .copyWith(color: scheme.primary),
                  ),
                  trailing: const GlyphIcon(Glyphs.chevronForward, size: 15),
                  onPressed: () => openWeb(
                    context,
                    widget.state,
                    repo.htmlUrl,
                    title: repo.fullName,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 分支与开源项目：分支列表 / Fork 主仓与同源其他分支 /
  /// 用到的开源项目（SBOM 或依赖清单）。点按才联网加载，
  /// 不进页就烧匿名配额；失败在半屏内明示可重试。
  Widget _exploreSection(BuildContext context) {
    final scheme = context.colorScheme;
    Widget row({
      required Glyph glyph,
      required String title,
      required String subtitle,
      required _ExploreMode mode,
      required bool last,
    }) {
      return Container(
        decoration: last
            ? null
            : BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.5),
                    width: 0.5,
                  ),
                ),
              ),
        child: DecorationListItem(
          separated: false,
          leading: GlassSurface(
            width: 36,
            height: 36,
            radius: 999,
            color: scheme.primary.withValues(alpha: 0.10),
            tint: scheme.primary.withValues(alpha: 0.10),
            child: Center(
              child: GlyphIcon(glyph, size: 19, color: scheme.primary),
            ),
          ),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 15),
          onPressed: () {
            tapHaptic();
            showSheet<void>(
              context: context,
              builder: (context) => _RepoExploreSheet(
                state: widget.state,
                repo: repo,
                mode: mode,
                currentBranch: widget.branchName,
              ),
            );
          },
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeading(context, tr('分支与开源项目', 'Branches and open source')),
        _sectionCard(
          context,
          Column(
            children: [
              row(
                glyph: AppGlyphs.branch,
                title: tr('查看分支', 'View branches'),
                subtitle: repo.defaultBranch.isNotEmpty
                    ? tr(
                        '默认分支 ${repo.defaultBranch} · 全部分支',
                        'Default ${repo.defaultBranch} · all branches',
                      )
                    : tr('这个仓库的全部分支', 'All branches of this repository'),
                mode: _ExploreMode.branches,
                last: false,
              ),
              // 本身就是主仓库的不显示这一行（lhj 定版）；
              // 只有核实为别人的分支才出现，未知时不先占位。
              if (_isFork == true)
                row(
                  glyph: AppGlyphs.share,
                  title: tr('主仓库与其他分支', 'Main repository and other forks'),
                  subtitle: tr(
                    '主仓库与同源的其他分支',
                    'Main repository and forks from the same source',
                  ),
                  mode: _ExploreMode.forks,
                  last: false,
                ),
              row(
                glyph: AppGlyphs.folder,
                title: tr('用到的开源项目', 'Open source projects used'),
                subtitle: tr(
                  '按依赖图或依赖清单识别',
                  'From the dependency graph or manifests',
                ),
                mode: _ExploreMode.deps,
                last: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 关联应用：已关联显示应用+解除；未关联可选已装应用关联（带搜索）。
  /// 标题与其它板块一致放卡外，卡内只放状态与动作。
  Widget _associateSection(BuildContext context) {
    final scheme = context.colorScheme;
    final linked = widget.state.linkedAppForRepo(repo.fullName);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeading(context, tr('关联应用', 'Related applications')),
        _sectionCard(
          context,
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (linked != null) ...[
                  Row(
                    children: [
                      AppIcon(packageName: linked.packageName, size: 44),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              linked.label,
                              style: AppTextStyle.callout.of(
                                context,
                                emphasized: true,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              linked.versionName,
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(color: scheme.onSurfaceVariant),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () async {
                      widget.state.unlinkMatch(linked.packageName);
                      if (context.mounted) {
                        showBanner(context, tr('已解除关联', 'Disassociated'));
                      }
                    },
                    child: Text(tr('解除关联', 'Disassociate')),
                  ),
                ] else ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GlassSurface(
                        width: 36,
                        height: 36,
                        radius: 999,
                        color: scheme.primary.withValues(alpha: 0.10),
                        tint: scheme.primary.withValues(alpha: 0.10),
                        child: Center(
                          child: GlyphIcon(
                            AppGlyphs.link,
                            size: 19,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          tr(
                            '关联到记录后，可在记录页检查更新并一键续签或更新。',
                            'After being associated with installed applications, the library can automatically check for updates and update with one click.',
                          ),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => _pickAppToLink(context),
                    child: Text(tr('关联应用', 'Related applications')),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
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
        // 横幅以实际关联结果为准（GitApps 自身只许关联自家仓库）。
        final linked = widget.state.linkedFullName(chosen) ?? verified.fullName;
        showBanner(
          context,
          tr(
            '已关联 ${chosen.label} → $linked',
            'Linked ${chosen.label} → $linked',
          ),
        );
      }
      try {
        await widget.state.checkUpdate(chosen);
      } catch (e) {
        if (context.mounted) {
          showBanner(
            context,
            tr(
              '已关联，但更新检查失败，可在记录页重试：$e',
              'Linked, but the update check failed; retry in the library: $e',
            ),
            error: true,
          );
        }
      }
    } on ApiException catch (e) {
      if (context.mounted) {
        showBanner(
          context,
          tr(
            '仓库验证失败，未关联（${e.message}）',
            'Repository verification failed, not associated (${e.message})',
          ),
          error: true,
        );
      }
    }
  }

  Widget _releaseTile(BuildContext context, Release release) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(
                    '${release.tag}${release.prerelease ? tr('（预发布）', '(Pre-release)') : ''}',
                    style: AppTextStyle.headline.of(context),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (release.publishedAt.length >= 10) ...[
                  const SizedBox(width: 12),
                  Text(
                    release.publishedAt.substring(0, 10),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          if (release.assets.isNotEmpty)
            _sectionCard(
              context,
              Column(
                children: [
                  for (var i = 0; i < release.assets.length; i++)
                    _assetRow(
                      context,
                      release.assets[i],
                      release,
                      last: i == release.assets.length - 1,
                    ),
                ],
              ),
            ),
          if (release.assets.isEmpty)
            Text(
              tr('无资产文件', 'No asset file'),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }

  Widget _assetRow(
    BuildContext context,
    ReleaseAsset asset,
    Release release, {
    bool last = true,
  }) {
    final scheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecorationListItem(
          separated: !last,
          leading: GlyphIcon(
            AppGlyphs.file,
            size: 20,
            color: scheme.onSurfaceVariant,
          ),
          title: Text(asset.name, softWrap: true),
          subtitle: Text(
            '${formatBytes(asset.size)} · ${asset.isIpa ? tr('IPA，可下载安装', 'IPA, downloadable and installable') : tr('文件，仅下载', 'File, download only')}'
            '${widget.state.isDownloaded(asset, repo: repo.fullName, tag: release.tag) ? tr(' · 已下载', '· Downloaded') : ''}',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          // 只有点击右侧下载按钮才下载，点行本身不触发防误触。
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.state.isDownloaded(
                asset,
                repo: repo.fullName,
                tag: release.tag,
              )) ...[
                IconButton(
                  onPressed: () => _openDownloadedFile(context, asset),
                  icon: const GlyphIcon(AppGlyphs.external, size: 20),
                  tooltip: tr('打开文件', 'Open file'),
                ),
                IconButton(
                  onPressed: () => _shareDownloadedFile(context, asset),
                  icon: const GlyphIcon(AppGlyphs.share, size: 20),
                  tooltip: tr('分享文件', 'Share files'),
                ),
              ],
              ValueListenableBuilder<DownloadState>(
                valueListenable: widget.state.download,
                builder: (context, download, _) => IconButton(
                  // 已有下载进行中禁用，防连点只换来一条假失败提示。
                  onPressed: download.running
                      ? null
                      : () => asset.isIpa
                            ? _download(asset, release)
                            : _downloadFile(asset, release),
                  icon: GlyphIcon(
                    AppGlyphs.download,
                    size: 22,
                    color: download.running
                        ? scheme.onSurfaceVariant
                        : scheme.primary,
                  ),
                  tooltip: download.running
                      ? tr('已有下载进行中', 'A download is already running')
                      : asset.isIpa
                      ? tr('下载并安装', 'Download and install')
                      : tr('下载文件', 'Download file'),
                ),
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
            tooltip: tr('关闭', 'Close'),
          ),
          title: Text(tr('选择要关联的应用', 'Select the app you want to link')),
          centerTitle: true,
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 8),
            child: SearchField(
              hintText: tr('搜索已装应用', 'Search installed apps'),
              onChanged: (value) => setState(() => _query = value.trim()),
            ),
          ),
          Expanded(
            child: apps.isEmpty
                ? EmptyState(
                    glyph: AppGlyphs.phone,
                    title: tr('没有匹配的应用', 'No matching app'),
                  )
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

enum _ExploreMode { branches, forks, deps }

/// 分支 / 主仓库与其他分支 / 开源项目半屏：点开才加载，
/// 加载中骨架、失败明示重试、空结果如实说明，不假成功。
class _RepoExploreSheet extends StatefulWidget {
  const _RepoExploreSheet({
    required this.state,
    required this.repo,
    required this.mode,
    this.currentBranch,
  });

  final AppState state;
  final Repo repo;
  final _ExploreMode mode;

  /// 当前正在看的分支（从分支打开的详情页传入），列表里标注。
  final String? currentBranch;

  @override
  State<_RepoExploreSheet> createState() => _RepoExploreSheetState();
}

class _RepoExploreSheetState extends State<_RepoExploreSheet> {
  bool _loading = true;
  String? _error;
  List<RepoBranch> _branches = const [];
  RepoForkNetwork? _network;
  List<OpenSourceDep> _deps = const [];
  int _gen = 0;

  String get _title => switch (widget.mode) {
    _ExploreMode.branches => tr('全部分支', 'All branches'),
    _ExploreMode.forks => tr('主仓库与其他分支', 'Main repository and other forks'),
    _ExploreMode.deps => tr('用到的开源项目', 'Open source projects used'),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final owner = widget.repo.owner;
      final name = widget.repo.repoName;
      switch (widget.mode) {
        case _ExploreMode.branches:
          _branches = await Api.instance.repoBranches(
            owner,
            name,
            defaultBranch: widget.repo.defaultBranch,
          );
        case _ExploreMode.forks:
          _network = await Api.instance.repoForkNetwork(owner, name);
          _enrichForkDownloads(gen);
        case _ExploreMode.deps:
          _deps = await Api.instance.openSourceDeps(owner, name);
      }
      if (!mounted || gen != _gen) return;
      setState(() => _loading = false);
    } on ApiException catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    }
  }

  /// GitHub forks 接口没有下载量：后台逐个用后端仓库数据补齐
  /// 下载量/最新版本（6 路并发，失败保留 0 如实显示），
  /// 补到一个刷新一个，不阻塞列表先显示星标/Fork。
  Future<void> _enrichForkDownloads(int gen) async {
    final network = _network;
    if (network == null) return;
    final targets = <Repo>[
      if (network.source != null) network.source!,
      if (network.parent != null) network.parent!,
      ...network.forks,
    ].where((r) => r.downloadCount <= 0).toList();
    var next = 0;
    Future<void> worker() async {
      while (next < targets.length) {
        final target = targets[next++];
        try {
          final full = await Api.instance.repo(target.owner, target.repoName);
          if (!mounted || gen != _gen || _network == null) return;
          if (full.downloadCount <= 0 && full.latestTag.isEmpty) continue;
          Repo fill(Repo r) =>
              r.fullName.toLowerCase() == target.fullName.toLowerCase()
              ? r.copyWith(
                  downloadCount: full.downloadCount,
                  latestTag: r.latestTag.isEmpty ? full.latestTag : r.latestTag,
                )
              : r;
          final cur = _network!;
          setState(() {
            _network = RepoForkNetwork(
              isFork: cur.isFork,
              parent: cur.parent == null ? null : fill(cur.parent!),
              source: cur.source == null ? null : fill(cur.source!),
              forks: [for (final f in cur.forks) fill(f)],
              forksTotal: cur.forksTotal,
            );
          });
        } catch (_) {}
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
  }

  void _openRepo(Repo repo) {
    tapHaptic();
    Navigator.of(context).pop();
    pushPage(context, () => DetailPage(state: widget.state, repo: repo));
  }

  @override
  Widget build(BuildContext context) {
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const GlyphIcon(Glyphs.close),
            tooltip: tr('关闭', 'Close'),
          ),
          title: Text(_title, maxLines: 1, overflow: TextOverflow.ellipsis),
          centerTitle: true,
        ),
      ),
      body: _loading
          ? ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                context.contentTopPadding,
                16,
                24,
              ),
              children: const [
                SkeletonPill(width: double.infinity, height: 52),
                SizedBox(height: 10),
                SkeletonPill(width: double.infinity, height: 52),
                SizedBox(height: 10),
                SkeletonPill(width: double.infinity, height: 52),
              ],
            )
          : _error != null
          ? ErrorState(message: _error!, onRetry: _load)
          : switch (widget.mode) {
              _ExploreMode.branches => _branchList(context),
              _ExploreMode.forks => _forkList(context),
              _ExploreMode.deps => _depList(context),
            },
    );
  }

  Widget _branchList(BuildContext context) {
    if (_branches.isEmpty) {
      return EmptyState(
        glyph: AppGlyphs.branch,
        title: tr('没有分支数据', 'No branch data'),
        subtitle: tr(
          'GitHub 未返回这个仓库的分支',
          'GitHub returned no branches for this repository',
        ),
      );
    }
    final scheme = context.colorScheme;
    final repo = widget.repo;
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        8,
        context.contentTopPadding,
        8,
        24 + context.bottomInset,
      ),
      // 第 0 项是仓库头卡：头像/名称/星标等信息与主页卡片一致，
      // 不再只有光秃秃的分支名列表（lhj 反馈）。
      itemCount: _branches.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
            child: GlassSurface(
              radius: 18,
              padding: const EdgeInsets.all(14),
              color: scheme.surfaceContainer,
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.5),
                width: 0.5,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Avatar(
                    url: repo.ownerAvatar,
                    size: 52,
                    radius: 15,
                    cacheable: true,
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repo.repoName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.headline.of(context),
                        ),
                        Text(
                          repo.fullName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.primary),
                        ),
                        const SizedBox(height: 9),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            MetaChip(
                              label: tr(
                                '共 ${_branches.length} 个分支${_branches.length >= 100 ? '（显示前 100 个）' : ''}',
                                '${_branches.length} branches${_branches.length >= 100 ? ' (first 100 shown)' : ''}',
                              ),
                              emphasized: true,
                            ),
                            if (repo.defaultBranch.isNotEmpty)
                              MetaChip(
                                label: tr(
                                  '默认 ${repo.defaultBranch}',
                                  'Default ${repo.defaultBranch}',
                                ),
                                maxWidth: 160,
                              ),
                            MetaChip(label: '★ ${formatCount(repo.stars)}'),
                            MetaChip(label: '⑂ ${formatCount(repo.forks)}'),
                            MetaChip(
                              label: '↓ ${formatCount(repo.downloadCount)}',
                            ),
                            if (repo.language.isNotEmpty)
                              MetaChip(label: repo.language, maxWidth: 96),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        final branch = _branches[index - 1];
        final isDefault = branch.name == repo.defaultBranch;
        final isCurrent = branch.name == widget.currentBranch;
        return DecorationListItem(
          leading: GlassSurface(
            width: 38,
            height: 38,
            radius: 999,
            color: scheme.primary.withValues(alpha: 0.10),
            tint: scheme.primary.withValues(alpha: 0.10),
            child: Center(
              child: GlyphIcon(
                branch.protectedBranch ? AppGlyphs.lock : AppGlyphs.branch,
                size: 20,
                color: scheme.primary,
              ),
            ),
          ),
          title: Text(
            branch.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (isCurrent)
                  MetaChip(label: tr('当前查看', 'Viewing'), emphasized: true),
                if (isDefault)
                  MetaChip(
                    label: tr('默认分支', 'Default branch'),
                    emphasized: !isCurrent,
                  ),
                if (branch.protectedBranch)
                  MetaChip(label: tr('受保护', 'Protected')),
                if (branch.sha.length >= 7)
                  MetaChip(label: branch.sha.substring(0, 7)),
                if (!isCurrent &&
                    !isDefault &&
                    !branch.protectedBranch &&
                    branch.sha.length < 7)
                  MetaChip(label: repo.fullName, maxWidth: 200),
              ],
            ),
          ),
          trailing: const GlyphIcon(Glyphs.chevronForward, size: 15),
          onPressed: () {
            tapHaptic();
            // 直接在仓库界面打开该分支，不跳浏览器（lhj 定版）。
            Navigator.of(context).pop();
            pushPage(
              context,
              () => DetailPage(
                state: widget.state,
                repo: repo,
                branchName: branch.name,
              ),
            );
          },
        );
      },
    );
  }

  Widget _forkList(BuildContext context) {
    final network = _network;
    if (network == null) {
      return EmptyState(
        glyph: AppGlyphs.info,
        title: tr('没有 Fork 数据', 'No fork data'),
      );
    }
    final children = <Widget>[];
    if (network.isFork) {
      if (network.source != null) {
        children.add(
          _sectionLabel(context, tr('主仓库（源头）', 'Main repository (source)')),
        );
        children.add(
          RepoRow(
            showMetaAlways: true,
            repo: network.source!,
            onPressed: () => _openRepo(network.source!),
          ),
        );
      }
      if (network.parent != null &&
          network.parent!.fullName.toLowerCase() !=
              network.source?.fullName.toLowerCase()) {
        children.add(
          _sectionLabel(context, tr('直接主仓库', 'Direct parent repository')),
        );
        children.add(
          RepoRow(
            showMetaAlways: true,
            repo: network.parent!,
            onPressed: () => _openRepo(network.parent!),
          ),
        );
      }
      if (network.source == null && network.parent == null) {
        children.add(
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              tr(
                '这个仓库是别人的分支，但 GitHub 未返回主仓库信息。',
                'This repository is a fork, but GitHub returned no parent repository.',
              ),
            ),
          ),
        );
      }
    } else {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Text(
            tr(
              '这个仓库不是别人的分支，它本身就是主仓库。',
              'This repository is not a fork; it is the main repository itself.',
            ),
          ),
        ),
      );
    }
    children.add(
      _sectionLabel(
        context,
        network.isFork
            ? tr(
                '同源的其他分支（共 ${network.forksTotal} 个，按星标序）',
                'Other forks from the same source (${network.forksTotal} total, by stars)',
              )
            : tr(
                '它的分支（共 ${network.forksTotal} 个，按星标序）',
                'Its forks (${network.forksTotal} total, by stars)',
              ),
      ),
    );
    if (network.forks.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            network.forksTotal > 0
                ? tr(
                    '分支列表加载失败或为空，可关闭后重新打开重试。',
                    'The fork list failed to load or is empty; reopen to retry.',
                  )
                : tr('还没有其他分支。', 'No other forks yet.'),
          ),
        ),
      );
    } else {
      for (final fork in network.forks) {
        children.add(
          RepoRow(
            showMetaAlways: true,
            repo: fork,
            onPressed: () => _openRepo(fork),
          ),
        );
      }
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(
        0,
        context.contentTopPadding,
        0,
        24 + context.bottomInset,
      ),
      children: children,
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(text, style: AppTextStyle.headline.of(context)),
    );
  }

  Widget _depList(BuildContext context) {
    if (_deps.isEmpty) {
      return EmptyState(
        glyph: AppGlyphs.info,
        title: tr('未识别到开源依赖', 'No open source dependencies identified'),
        subtitle: tr(
          'GitHub 依赖图不可用，仓库根目录也没有可识别的依赖清单（pubspec/package.json/Cargo/go.mod/Gradle 等）。',
          'The GitHub dependency graph is unavailable and no recognizable dependency manifest was found in the repository root.',
        ),
      );
    }
    final source = _deps.first.source;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 4),
          child: Text(
            tr(
              '共 ${_deps.length} 个 · 来源 ${source == 'SBOM' ? 'GitHub 依赖图 SBOM' : source}',
              '${_deps.length} total · Source ${source == 'SBOM' ? 'GitHub dependency graph SBOM' : source}',
            ),
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: context.colorScheme.onSurfaceVariant),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(8, 4, 8, 24 + context.bottomInset),
            itemCount: _deps.length,
            itemBuilder: (context, index) {
              final dep = _deps[index];
              final meta = [
                if (dep.ecosystem.isNotEmpty) dep.ecosystem,
                if (dep.version.isNotEmpty) dep.version,
                if (dep.licenseName.isNotEmpty) dep.licenseName,
              ].join(' · ');
              return DecorationListItem(
                leading: GlassSurface(
                  width: 38,
                  height: 38,
                  radius: 999,
                  color: context.colorScheme.primary.withValues(alpha: 0.10),
                  tint: context.colorScheme.primary.withValues(alpha: 0.10),
                  child: Center(
                    child: GlyphIcon(
                      AppGlyphs.folder,
                      size: 20,
                      color: context.colorScheme.primary,
                    ),
                  ),
                ),
                title: Text(
                  dep.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: meta.isEmpty ? null : Text(meta),
                trailing: const GlyphIcon(Glyphs.chevronForward, size: 15),
                onPressed: () {
                  tapHaptic();
                  openSearchPage(
                    context,
                    widget.state,
                    initialQuery: dep.name.split(':').last,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
