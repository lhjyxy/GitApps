// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 详情页（3.2 卡片流重新设计）：信息卡 → 版本筛选/资源选择 →
/// 最新版下载区（中间偏上，既定要求）→ 统计网格 → 更新内容 →
/// 关于此应用/关联应用 → 全部版本。排版借鉴上游信息层级，
/// 组件与布局为 UI2 自有实现；统计只用后端真数据，缺失隐藏不编造。
library;

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/install_collect.dart';
import '../engine/mirrors.dart' show resolveMirrors, topMirrorDownloadLinks;
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/progressive_loading.dart';
import '../engine/share_text.dart';
import '../engine/recommendation.dart';
import '../engine/recommendation_v2.dart';
import '../engine/repo_explore.dart';
import '../engine/state.dart';
import '../engine/swipe_feed_logic.dart'
    show appendRecommendSeen, seenDwellThresholdMs, shouldMarkSeen;
import '../engine/translate.dart';
import '../engine/update_logic.dart';
import '../engine/windows_install.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'markdown.dart';
import 'pages.dart';
import 'repo_pages.dart';
import 'repo_swipe_card.dart';
import 'settings_about.dart';

/// 相关推荐流顺序（用户定版）：首张优先当前仓库页
/// 软件本身（借推荐界面看其信息/曲线），其后才是
/// 相关推荐；按 fullName 大小写去重，种子不重复出现。
List<Repo> relatedFeedItems(Repo seed, List<Repo> related) {
  final seen = <String>{seed.fullName.toLowerCase()};
  return [
    seed,
    for (final e in related)
      if (seen.add(e.fullName.toLowerCase())) e,
  ];
}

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

  /// 从应用库待确认入口打开时传入：下载后核对 APK 包名，相同才自动关联。
  final String? expectedPackageName;

  /// 从分支列表打开时传入：直接在仓库界面看该分支，
  /// 不再跳内置浏览器 tree 页（lhj 定版）。
  final String? branchName;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  Repo? _repo;

  /// 三屏左右滑：0=返回、1=详情（初始）、2=相关推荐。
  final _pager = PageController(initialPage: 1);
  // 横屏两页不联动（只有首页同时拖动）：左信息页与右版本页联动滚动。
  final _scrollGroup = LinkedScrollGroup();
  late final _leftScroll = _scrollGroup.addAndGet();
  late final _rightScroll = _scrollGroup.addAndGet();
  int _page = 1; // 三屏顶栏随页切换，各页独立标题与操作
  List<Repo>? _related;
  Timer? _relatedPrefetchTimer;
  bool _relatedLoading = false;
  bool _relatedFailed = false;
  HttpCancelToken? _relatedToken;

  /// 详情停留预取相关推荐：停留约 1.2 秒（真在看详情、
  /// 不是路过）就后台并发拉相关路，滑过去时已就绪/已
  /// 增量上屏，不再滑到才启动串行等齐。
  void _scheduleRelatedPrefetch() {
    _relatedPrefetchTimer?.cancel();
    if (_related != null || _relatedLoading) return;
    _relatedPrefetchTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted && _page == 1) _loadRelated();
    });
  }

  List<Repo> _rankRelated(List<Repo> raw) => relatedFeedItems(
    repo,
    widget.state.rankReco(
      [
        for (final e in raw)
          if (e.fullName != repo.fullName &&
              widget.state.linkedAppForRepo(e.fullName) == null &&
              !widget.state.isFavorite(e.fullName) &&
              (!widget.state.settings.onlyAndroidApk || e.hasAndroidInstaller))
            e,
      ],
      surface: RecoSurface.related,
      seed: repo,
    ),
  );

  Future<void> _loadRelated() async {
    if (_related != null || _relatedLoading) return;
    _relatedPrefetchTimer?.cancel();
    setState(() {
      _relatedLoading = true;
      _relatedFailed = false;
    });
    final seedKey = repo.fullName.toLowerCase();
    try {
      final r = await Api.instance.search(
        '',
        0,
        relatedRepo: repo,
        cancelToken: _relatedToken = HttpCancelToken(),
        onPartial: (partial) {
          // 先到先出：任一路先回先显，后续帧冻结已显顺序
          // 只追加，不跳卡不重排。
          if (!mounted || repo.fullName.toLowerCase() != seedKey) return;
          final ranked = _rankRelated(partial.items);
          if (ranked.length <= 1) return;
          setState(() {
            _related = _related == null
                ? ranked
                : mergeFrozenFirst(_related!, ranked);
          });
        },
      );
      if (!mounted || repo.fullName.toLowerCase() != seedKey) return;
      setState(() {
        // 相关推荐切 v2.1（surface=related，种子=当前仓库）；
        // 回退开关关时 rankReco 内部走旧排序。终局冻结合并，
        // 已增量上屏的卡不重排。
        final ranked = _rankRelated(r.items);
        _related = _related == null
            ? ranked
            : mergeFrozenFirst(_related!, ranked);
        _relatedLoading = false;
        // 核实中相关项先隐藏，确认有包后追加上屏不重排。
        if (widget.state.settings.onlyAndroidApk) {
          Api.instance.verifyInstallersProgressive(
            r.items,
            shouldContinue: () =>
                mounted && repo.fullName.toLowerCase() == seedKey,
            onResolved: (resolved) {
              if (!mounted || !resolved.hasAndroidInstaller) return;
              final add = _rankRelated([resolved]);
              if (add.isEmpty) return;
              setState(() {
                _related = mergeFrozenFirst(_related ?? const [], add);
              });
            },
          );
        }
        // 后续多张卡同批预取：简介/理由预翻译 + README
        // 截图预加载 + 资产大小/架构，回来刷新卡片不跳序。
        final related = _related!;
        widget.state.recoPrefetchCards(related);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _relatedLoading = false;
        // 已有增量结果时保留显示，不整页失败覆盖。
        _relatedFailed = _related == null;
      });
    }
  }

  Widget _relatedPage(BuildContext context) {
    // 个性化挪到顶栏 actions 与标题同一行（见 build，
    // 与标签栏刷项目同一口径），不再悬浮压卡片。
    return _relatedScroll(context, _related);
  }

  Widget _relatedScroll(BuildContext context, List<Repo>? items) {
    return CustomScrollView(
      slivers: [
        if (items == null)
          // 骨架加载后续填入：与刷项目同一骨架卡，
          // 数据到达原地换真卡不跳版。
          SliverFillRemaining(
            child: Padding(
              padding: EdgeInsets.only(
                top: context.contentTopPadding,
                bottom: context.bottomInset + 12,
              ),
              child: const RepoSwipeSkeletonCard(),
            ),
          )
        else if (_relatedFailed && items.isEmpty)
          SliverToBoxAdapter(
            child: ErrorState(
              message: tr('相关推荐加载失败', 'Failed to load related'),
              onRetry: _loadRelated,
            ),
          )
        else if (items.isEmpty)
          SliverToBoxAdapter(
            child: EmptyState(
              glyph: AppGlyphs.compass,
              title: tr('暂无相关推荐', 'No related repositories'),
            ),
          )
        else
          SliverFillRemaining(
            child: Padding(
              padding: EdgeInsets.only(
                top: context.contentTopPadding,
                bottom: context.bottomInset + 12,
              ),
              child: PageView.builder(
                // 与刷项目同灵敏度：轻拖 10%/轻甩即换位。
                physics: ThresholdPagePhysics(
                  threshold: swipeCommitThreshold(),
                ),
                scrollDirection: Axis.vertical,
                itemCount: items.length,
                onPageChanged: _onFeedPage,
                itemBuilder: (context, i) {
                  if (i + 1 < items.length) {
                    SwipeDataBlock.prefetch(
                      items[i + 1],
                      widget.state.settings.swipeShownBlocks,
                    );
                  }
                  return RepaintBoundary(
                    key: ValueKey(items[i].fullName.toLowerCase()),
                    child: _feedCard(
                      context,
                      items[i],
                      isCurrent: i == _feedIndex,
                    ),
                  );
                },
              ),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 24 + context.bottomInset)),
      ],
    );
  }

  // 停稳单卡数据包缓存：星标曲线/提交曲线/版本下载/
  // 语言占比共 4 请求，首屏零新增、非当前卡不请求，
  // 限流/失败隐藏图表不造假。匿名走现有线路不带令牌。
  int _feedIndex = 0;
  Timer? _feedRerankTimer;
  DateTime _feedShownAt = DateTime.now();

  /// 刷流信号本地优化（参考大平台信息流只学思路）：
  /// 停留久加权、快速跳过负反馈、权重衰减、已看去重，
  /// 画像落本地设置不外发；剩余卡片按新画像重排。
  void _recordSignal(Repo item, RecommendSignal signal, {int dwellMs = 0}) {
    if (!widget.state.settings.personalizedRecommend) return;
    if (widget.state.settings.recommendV2Enabled) {
      // v2 埋点：停留/跳过/点开按真实行为发事件；
      // 下载/星标不在点按钮时记（完成/结果处另发）。
      final type = switch (signal) {
        RecommendSignal.skip => RecoEventType.skip,
        RecommendSignal.cardDwell => RecoEventType.cardDwell,
        RecommendSignal.detailDwell => RecoEventType.detailOpen,
        RecommendSignal.download => RecoEventType.detailOpen,
        RecommendSignal.star => RecoEventType.detailOpen,
      };
      widget.state.recoEvent(item, type, dwellMs: dwellMs);
      return;
    }
    widget.state.updateSettings((st) {
      st.recommendTopicWeights = applySignal(
        st.recommendTopicWeights,
        item,
        signal,
        dwellMs: dwellMs,
      );
      // 与刷项目统一 appendRecommendSeen 口径：最近在末尾、
      // 上限 500。旧路径把最新放头部且 take(200) 截掉尾部
      // 最近记录，与 fromJson 取尾 500 的口径打架。
      st.recommendSeen = appendRecommendSeen(st.recommendSeen, item.fullName);
    });
  }

  /// 不感兴趣：统一入口（78，原因+移除+可撤销，
  /// 与刷项目同一套，见 showNotInterestedSheet）。
  Future<void> _notInterested(Repo item) async {
    final before = _related;
    final beforeIndex = _feedIndex;
    await showNotInterestedSheet(
      context,
      widget.state,
      item,
      onApplied: (outcome) {
        if (!mounted) return;
        setState(() {
          _related = [
            for (final e in _related ?? const <Repo>[])
              if (outcome == NotInterestedOutcome.hideAuthor
                  ? e.owner.toLowerCase() != item.owner.toLowerCase()
                  : outcome == NotInterestedOutcome.hideTopic
                  ? e.topics.toSet().intersection(item.topics.toSet()).isEmpty
                  : e.fullName != item.fullName)
                e,
          ];
          if (_feedIndex >= (_related?.length ?? 0)) {
            _feedIndex = (_related?.isEmpty ?? true) ? 0 : _related!.length - 1;
          }
        });
      },
      onUndo: () {
        if (!mounted) return;
        setState(() {
          _related = before;
          _feedIndex = beforeIndex;
        });
      },
    );
  }

  void _onFeedPage(int page) {
    final items = _related;
    if (items == null || items.isEmpty) return;
    if (_feedIndex >= items.length) _feedIndex = items.length - 1;
    final dwell = DateTime.now().difference(_feedShownAt).inMilliseconds;
    _recordSignal(
      items[_feedIndex],
      dwell < seenDwellThresholdMs
          ? RecommendSignal.skip
          : RecommendSignal.cardDwell,
      dwellMs: dwell,
    );
    // 已看门槛（93，与刷项目一致）：停留够才记已看，
    // 误滑翻过不沉底；够门槛后未看优先不重复同一批。
    if (shouldMarkSeen(dwell)) {
      widget.state.recoMarkSeen(items[_feedIndex]);
    }
    // 有效曝光：整卡可见（可视≥50%）且停留≥800ms 才记。
    if (dwell >= seenDwellThresholdMs) {
      widget.state.recoEvent(
        items[_feedIndex],
        RecoEventType.impression,
        dwellMs: dwell,
        visibleRatio: 1,
        position: _feedIndex,
      );
    }
    if (mounted) setState(() => _feedIndex = page);
    _feedShownAt = DateTime.now();
    // 帧率优先：翻页动画中不做评分重排/预取/整页 setState
    // （旧实现每翻一页全量 rankReco+预取+重建全部缓存卡，
    // 视频页特别卡主因）。停稳 450ms 后只对最新页做一次，
    // 会话冻结口径不变：已曝光/当前卡不动，只重排尾部。
    _feedRerankTimer?.cancel();
    _feedRerankTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final current = _related;
      final at = _feedIndex;
      if (current == null || at + 1 >= current.length) return;
      final rest = widget.state.rankReco(
        current.sublist(at + 1),
        surface: RecoSurface.related,
        seed: repo,
      );
      setState(() => _related = [...current.sublist(0, at + 1), ...rest]);
      widget.state.recoPrefetchCards(_related!.skip(at + 1).toList());
    });
  }

  /// 相关推荐卡与标签栏刷项目共用同一张卡代码
  /// （RepoSwipeCard，以外面标签栏版为准）。
  Widget _feedCard(BuildContext context, Repo item, {bool isCurrent = false}) {
    void openDetail() {
      _recordSignal(
        item,
        RecommendSignal.detailDwell,
        dwellMs: DateTime.now().difference(_feedShownAt).inMilliseconds,
      );
      pushPage(context, () => DetailPage(state: widget.state, repo: item));
    }

    return RepoSwipeCard(
      state: widget.state,
      item: item,
      onTap: openDetail,
      onDownload: () => downloadLatestRepoAsset(context, widget.state, item),
      onNotInterested: () => _notInterested(item),
      onChanged: () {
        if (mounted) setState(() {});
      },
      onPersonalization: () => pushPage(
        context,
        () => SettingsPage(state: widget.state, category: 'personalization'),
      ),
    );
  }

  Widget _backPage(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const GlyphIcon(Glyphs.chevronBack, size: AppIconSize.lg),
        const SizedBox(height: AppSpace.md),
        Text(
          tr('松手返回', 'Release to go back'),
          style: AppTextStyle.headline.of(context),
        ),
      ],
    ),
  );

  /// 是否别人的分支：true 才显示「主仓库与其他派生」入口；
  /// 本身就是主仓库（false）不显示，未知（null）核实前也不先显示。
  bool? _isFork;
  List<Release> _releases = const [];
  bool _loading = true;
  String? _error;

  /// 版本列表单独失败原因（小改进 102）：仓库信息成功、
  /// 版本列表失败时不吞错误误报「没有发布版」，版本区
  /// 显示失败可重试；加载成功/真空列表时为 null。
  String? _releasesError;

  /// 版本筛选：稳定版/预发布/全部/有安装包，分段控件与
  /// 小筛选按钮共用同一状态（见 filterReleases）。
  ReleaseListFilter _filter = ReleaseListFilter.stable;
  String? _selectedTag;
  String? _selectedAssetName;
  bool _notesExpanded = false;

  /// 仓库界面翻译（免费多引擎链，见 engine/translate.dart）。
  String? _descTranslated;
  String? _descEngine;
  bool _descShowTranslated = false;
  bool _descTranslating = false;
  bool _descFailed = false;
  String? _notesTranslated;
  String? _notesEngine;
  String? _notesTranslatedTag;
  bool _notesShowTranslated = false;
  bool _notesTranslating = false;
  bool _notesFailed = false;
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

  /// 页面离开/切仓库真取消在途请求（慢网不白占带宽）：
  /// 代次只防迟到结果上屏，令牌才停底层请求；同 URL
  /// 还有其他订阅者时合并器不误杀（见 CoalescedRequests）。
  HttpCancelToken? _loadToken;
  TranslateCancelToken? _descToken;
  TranslateCancelToken? _notesToken;

  /// 星标/收藏切换进行中：禁用按钮防连点把状态翻回去，
  /// 完成提示只认本次结果，不读旧 authError 假报失败。
  bool _togglingFavorite = false;

  Repo get repo => _repo ?? widget.repo;

  DateTime _detailShownAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _detailShownAt = DateTime.now();
    widget.state.recoEvent(widget.repo, RecoEventType.detailOpen);
    _isFork = widget.repo.isFork;
    _hadPendingForRepo = _pendingForRepo != null;
    widget.state.addListener(_onInstallStateChanged);
    _load();
    _scheduleRelatedPrefetch();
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
              '安装完成：${linked.label} ${linked.versionName} 已自动关联收录到应用库',
              'Installed: ${linked.label} ${linked.versionName} has been collected into the library',
            ),
          );
        });
      }
    }
    _hadPendingForRepo = hasPending;
  }

  @override
  void dispose() {
    final dwell = DateTime.now().difference(_detailShownAt).inMilliseconds;
    widget.state.recoEvent(
      repo,
      dwell < 3000 ? RecoEventType.detailBounce : RecoEventType.detailDwell,
      dwellMs: dwell,
    );
    _feedRerankTimer?.cancel();
    _relatedPrefetchTimer?.cancel();
    _pager.dispose();
    _scrollGroup.dispose();
    _loadToken?.cancel();
    _relatedToken?.cancel();
    _descToken?.cancel();
    _notesToken?.cancel();
    widget.state.removeListener(_onInstallStateChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(DetailPage old) {
    super.didUpdateWidget(old);
    // 同一 State 被复用到另一个仓库时整页重置重载，
    // 不拿旧仓库的版本/译文冒充新仓库。
    if (old.repo.fullName.toLowerCase() != widget.repo.fullName.toLowerCase()) {
      _loadToken?.cancel();
      _relatedToken?.cancel();
      _relatedPrefetchTimer?.cancel();
      _descToken?.cancel();
      _notesToken?.cancel();
      _feedRerankTimer?.cancel();
      _loadGen++;
      _descGen++;
      _notesGen++;
      // 三屏/相关推荐/刷流状态一并重置：不拿旧仓库的
      // 相关推荐与页码冒充新仓库，回到详情页重新加载。
      _page = 1;
      _related = null;
      _relatedLoading = false;
      _relatedFailed = false;
      _feedIndex = 0;
      _feedShownAt = DateTime.now();
      _detailShownAt = DateTime.now();
      _loading = true;
      _repo = null;
      _isFork = widget.repo.isFork;
      _releases = const [];
      _error = null;
      _releasesError = null;
      _filter = ReleaseListFilter.stable;
      _selectedTag = null;
      _selectedAssetName = null;
      _notesExpanded = false;
      _descTranslated = null;
      _descEngine = null;
      _descShowTranslated = false;
      _descTranslating = false;
      _descFailed = false;
      _notesTranslated = null;
      _notesEngine = null;
      _notesTranslatedTag = null;
      _notesShowTranslated = false;
      _notesTranslating = false;
      _notesFailed = false;
      _descAutoDone = false;
      _notesAutoDone.clear();
      _topicsTranslateOverride = null;
      _directInstalling = false;
      _togglingFavorite = false;
      _hadPendingForRepo = _pendingForRepo != null;
      widget.state.recoEvent(widget.repo, RecoEventType.detailOpen);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_pager.hasClients && _pager.page?.round() != 1) {
          _pager.jumpToPage(1);
        }
        _load();
        _scheduleRelatedPrefetch();
      });
    }
    // 界面切英文等导致翻译目标变化：旧语种译文作废并按新目标重译。
    if (_translateTargetSeen != Translator.instance.target) {
      _translateTargetSeen = Translator.instance.target;
      _descToken?.cancel();
      _notesToken?.cancel();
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
    _loadToken?.cancel(); // 重试/重载先停上一轮在途请求
    final token = _loadToken = HttpCancelToken();
    final targetRepo = widget.repo;
    setState(() {
      _loading = true;
      _error = null;
      _releasesError = null;
    });
    // 渐进显示：仓库详情与版本列表两路独立，哪路先到先
    // 刷新哪块，不再等两路都加载完才整页出来。头部先用
    // 列表已有数据显示（repo getter 回落 widget.repo）。
    var repoDone = false;
    var releasesDone = false;
    String? repoError;
    String? releasesError;
    void finishIfBoth() {
      if (!repoDone || !releasesDone) return;
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _loading = false;
        // 已知无安装包仓库：版本路网络失败不整页报错，
        // 正常显示无包/源码信息（种子数据已在屏）。
        final knownNoPackage =
            !repo.hasAndroidInstaller && !repo.installerUnknown;
        if (knownNoPackage) releasesError = null;
        // 两路都失败才整页报错；一路成功就显示已到内容。
        if (_repo == null && _releases.isEmpty && !knownNoPackage) {
          _error = releasesError ?? repoError;
        }
        // 版本列表失败单独留痕（102）：仓库信息已到时
        // 版本区显示失败重试，不误报没有发布版。已有旧
        // 版本数据时保留旧数据不报错覆盖。
        if (_releases.isEmpty) _releasesError = releasesError;
      });
      _maybeAutoTranslate();
      _isFork = repo.isFork ?? widget.repo.isFork;
      if (_isFork == null) _checkForkStatus(gen, targetRepo);
    }

    final repoFuture = () async {
      try {
        final loaded = await Api.instance.repo(
          targetRepo.owner,
          targetRepo.repoName,
          cancelToken: token,
        );
        if (!mounted || gen != _loadGen) return;
        setState(() => _repo = _calibrateWithReleases(loaded, _releases));
        widget.state.recoRememberRepo(repo);
        // 分区填+随到随译：仓库信息一到就译简介，不等
        // 版本列表等齐才开始翻译。
        _maybeAutoTranslate();
      } on ApiException catch (e) {
        if (!e.cancelled) repoError = e.message;
      } catch (_) {
        // 非 ApiException（解析/类型等）也要给失败重试，
        // 不能两路错误都空显示错误空状态（审查 BUG-006）。
        repoError = tr('加载失败，请重试', 'Failed to load, please retry');
      } finally {
        repoDone = true;
        finishIfBoth();
      }
    }();
    final releasesFuture = () async {
      try {
        final loaded = await Api.instance.releases(
          targetRepo.owner,
          targetRepo.repoName,
          cancelToken: token,
        );
        if (!mounted || gen != _loadGen) return;
        setState(() {
          _releases = loaded;
          if (_repo != null) {
            _repo = _calibrateWithReleases(_repo!, loaded);
          }
          // 无稳定版时默认落到全部，避免下载区空白。
          if (loaded.isNotEmpty && loaded.every((r) => r.prerelease)) {
            _filter = ReleaseListFilter.all;
          }
        });
        if (loaded.isNotEmpty) {
          widget.state.recoRememberAssets(repo, loaded.first.assets);
        }
        // 版本一到就译更新内容，不等仓库信息等齐。
        _maybeAutoTranslate();
      } on ApiException catch (e) {
        if (!e.cancelled) releasesError = e.message;
      } catch (_) {
        releasesError = tr('加载失败，请重试', 'Failed to load, please retry');
      } finally {
        releasesDone = true;
        finishIfBoth();
      }
    }();
    await Future.wait([repoFuture, releasesFuture]);
  }

  /// 统计校准：最新发布/下载量以后端索引为准会滞后，
  /// 用刚拉到的 Release 列表校准（最新正式版优先；
  /// 下载量取后端汇总与近 100 版资产汇总的大者，
  /// 后者是真实下限，不冒充全量）。
  Repo _calibrateWithReleases(Repo base, List<Release> releases) {
    if (releases.isEmpty) return base;
    final latest =
        releases.where((r) => !r.prerelease).firstOrNull ?? releases.first;
    final assetDownloads = releases.fold<int>(
      0,
      (sum, r) => sum + r.assets.fold<int>(0, (a, e) => a + e.downloadCount),
    );
    return base.copyWith(
      latestTag: latest.tag,
      latestDate: latest.publishedAt.isNotEmpty
          ? latest.publishedAt
          : base.latestDate,
      downloadCount: assetDownloads > base.downloadCount
          ? assetDownloads
          : base.downloadCount,
    );
  }

  DownloadPlatform get _platform => widget.state.settings.downloadPlatform;

  List<Release> get _filtered =>
      filterReleases(_releases, _filter, platform: _platform);

  /// 所选系统口径的最新发布：优先带该系统包的最新稳定版，
  /// 其次带包的最新版；没有该系统包时回落仓库最新发布，
  /// 不拿别的系统的版本冒充该系统最新版。
  String get _platformLatestTag {
    if (_platform == DownloadPlatform.android) return repo.latestTag;
    final withPackage = _releases
        .where((r) => platformAssets(r.assets, _platform).isNotEmpty)
        .toList();
    if (withPackage.isEmpty) return repo.latestTag;
    return (withPackage.where((r) => !r.prerelease).firstOrNull ??
            withPackage.first)
        .tag;
  }

  /// 所选系统包下载量：只汇总该系统资产的 download_count；
  /// 安卓保持原汇总口径。无数据返回 0 隐藏，不编造。
  int get _platformDownloadCount {
    if (_platform == DownloadPlatform.android) return repo.downloadCount;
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
    final isFork = await Api.instance.repoIsFork(
      target.owner,
      target.repoName,
      cancelToken: _loadToken,
    );
    if (!mounted || gen != _loadGen || isFork == null) return;
    if (_isFork != isFork) setState(() => _isFork = isFork);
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
    // 降级防线口径（找茬 P1-8）：未手动选版本、默认最新版
    // 且比已装新（或已知资产 versionCode 已明确更旧）时
    // 是自动更新路径，传 forUpdate 停装明示；用户在版本
    // 选择器里显式选了版本（含旧版降级）不拦、放行。
    final linked =
        widget.state.linkedAppForRepo(repo.fullName) ??
        widget.state.installedApps
            .where((a) => a.packageName == widget.expectedPackageName)
            .firstOrNull;
    final knownVc = linked == null
        ? 0
        : widget.state.knownAssetVersionCode(
            packageName: linked.packageName,
            fullName: repo.fullName,
            tag: release.tag,
            assetName: asset.name,
            assetUrl: asset.url,
            assetSize: asset.size,
            assetDigest: asset.digest,
          );
    final forUpdate =
        _selectedTag == null &&
        linked != null &&
        (compareVersions(
                  latestTag: release.tag,
                  installedVersion: linked.versionName,
                ).verdict ==
                VersionVerdict.newer ||
            (knownVc > 0 && knownVc < linked.versionCode));
    // installNotice 是全局单槽且从不清除：本次开始前清掉，
    // 否则上一次的包名不符/静默失败提示会串到这次假报。
    widget.state.installNotice = null;
    try {
      final savedPath = await widget.state.downloadAsset(
        asset,
        repoFullName: repo.fullName,
        tag: release.tag,
        expectedPackageName: widget.expectedPackageName,
        line: line,
        autoInstall: autoInstall,
        installMethod: installMethod,
        forUpdate: forUpdate,
      );
      if (!mounted) return;
      setState(() {});
      final notice = widget.state.installNotice;
      final willInstall =
          install &&
          installMethod != 'downloadOnly' &&
          installMethod != 'openWith';
      if (notice == null && !willInstall && installMethod != 'openWith') {
        await showDownloadSavedDialog(
          context,
          state: widget.state,
          fileName: asset.name,
          path: savedPath,
          canInstall: asset.isApk || isWindowsInstallable(asset.name),
        );
        return;
      }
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
                    reused
                        ? '已下载包直接复用，已拉起安装，装好后自动收录到应用库'
                        : '下载完成，已拉起安装，装好后自动收录到应用库',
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
    widget.state.installNotice = null;
    try {
      await widget.state.installPendingInstall(pending);
      if (!mounted) return;
      setState(() {});
      showBanner(
        context,
        widget.state.installNotice ??
            (widget.state.pendingInstalls.containsKey(pending.packageName)
                ? tr(
                    '已拉起安装，装好后自动关联收录并删除待确认记录',
                    'The installation has been started. After installation, it will automatically be associated with the collection and delete the records to be confirmed.',
                  )
                : tr(
                    '安装完成，已自动关联收录到应用库',
                    'The installation is complete and has been automatically associated and included in the library.',
                  )),
      );
    } on ApiException catch (e) {
      if (mounted) showBanner(context, e.message, error: true);
    } catch (e) {
      if (mounted) {
        showBanner(
          context,
          tr(
            '安装失败：${friendlyError(e)}',
            'Installation failed: ${friendlyError(e)}',
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _directInstalling = false);
    }
  }

  /// 打开已下载文件（资产行/下载卡共用同一实现，找茬 7.8#9）。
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

  /// 分享已下载文件（资产行/下载卡/完成横幅共用同一实现）。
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

  /// 非 APK 资产下载：同一下载引擎，仅下载不安装，完成后可打开/分享。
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
        // 完成横幅带现成动作按钮：直接分享，不必再找资产行。
        actionLabel: tr('分享', 'Share'),
        onAction: () => _shareDownloadedFile(context, asset),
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

  @override
  Widget build(BuildContext context) {
    // 不整页监听 state：只有收藏星标/下载卡/关联区局部监听，
    // 状态变化不重建整页（信息卡/统计/更新内容不动）。
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: const GlassBackButton(),
          // 相关推荐标题+说明在顶栏（用户定版），下方
          // 不再重复标题行，卡片占满剩余高度。
          title: _page == 2
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('相关推荐', 'Related'), maxLines: 3),
                    Text(
                      tr('同话题、同作者与同语言', 'Same topics, author and language'),
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: context.colorScheme.onSurfaceVariant,
                          ),
                      maxLines: 3,
                    ),
                  ],
                )
              : ShrinkingTitle(
                  _page == 0 ? tr('返回', 'Back') : repo.repoName,
                  maxWrapLines: 2,
                ),
          // 相关推荐页顶栏只留返回+标题；下载/收藏/分享/
          // 不感兴趣在卡片侧边悬浮栏，个性化数据在标题行。
          actions: [
            // 相关推荐个性化进顶栏 actions 与标题同一行，
            // 显示在顶部淡入效果上（与标签栏刷项目一致），
            // 不再悬浮在卡片右上压作者。
            // 桌面显式入口：相关推荐/回详情靠按钮，不靠左右滑
            // （滑动翻页保留为触控路径，功能不丢）。
            if (_page == 1)
              AppTonalButton(
                layer: GlassLayer.floating,
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.compass,
                label: tr('相关推荐', 'Related'),
                onPressed: () {
                  tapHaptic();
                  _loadRelated();
                  _pager.animateToPage(
                    2,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  );
                },
              ),
            if (_page == 2)
              AppTonalButton(
                layer: GlassLayer.floating,
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.compass,
                label: tr('回详情', 'Back to details'),
                onPressed: () {
                  tapHaptic();
                  _pager.animateToPage(
                    1,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOut,
                  );
                },
              ),
            if (_page == 2)
              AppTonalButton(
                layer: GlassLayer.floating,
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.settings,
                label: tr('编辑', 'Edit'),
                onPressed: () =>
                    pushPage(context, () => swipeBlockEditPage(widget.state)),
              ),
            if (_page == 1)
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
                                        : tr(
                                            '已取消收藏',
                                            'Removed from favorites',
                                          )),
                              error: failed,
                            );
                          },
                    icon: GlyphIcon(
                      AppGlyphs.star,
                      // 星标选中实心、未选描边（用户定版）。
                      fill: favorite ? 1 : 0,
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
            if (_page == 1)
              IconButton(
                onPressed: () async {
                  tapHaptic();
                  final ok = await PlatformBridge.instance.shareText(
                    repoShareText(repo),
                    title: repo.repoName,
                  );
                  if (ok) widget.state.recoEvent(repo, RecoEventType.share);
                  if (!ok && context.mounted) {
                    showBanner(
                      context,
                      tr('分享失败', 'Failed to share'),
                      error: true,
                    );
                  }
                },
                icon: const GlyphIcon(AppGlyphs.share),
                tooltip: tr('分享', 'Share'),
              ),
            if (_page == 1 && repo.htmlUrl.isNotEmpty)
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
        paneBar: true,
      ),
      body: PageView(
        controller: _pager,
        onPageChanged: (page) {
          setState(() => _page = page);
          if (page == 0) {
            // 滑到返回页尝试退出；pop 失败（已是根路由等）
            // 必须滑回详情页，不停在「松手返回」空页。
            Navigator.of(context).maybePop().then((popped) {
              if (popped || !mounted) return;
              setState(() => _page = 1);
              if (_pager.hasClients) {
                _pager.animateToPage(
                  1,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut,
                );
              }
            });
          } else if (page == 2) {
            _loadRelated();
          }
        },
        children: [_backPage(context), _body(context), _relatedPage(context)],
      ),
    );
  }

  Widget _body(BuildContext context) {
    // 渐进显示（用户定版：不要所有的都加载完才出来）：
    // 头部先用列表已有数据立即显示，仓库详情/版本列表
    // 哪路先到先刷新哪块，版本区未到显示骨架行。
    final error = _error;
    if (error != null && _releases.isEmpty && _repo == null) {
      return ErrorState(message: error, onRetry: _load);
    }
    final selected = _selected;
    final others = [
      for (final release in _filtered)
        if (release.tag != selected?.tag) release,
    ];
    // 横屏详情分两页、两页不联动（只有首页同时拖动，
    // 覆盖左页固定）：左头部信息页，右下半部分
    // 版本/下载/统计页，各自独立滑动。
    final twoPane = landscapeTwoPane(context);
    // Sliver 懒构建：头部区块固定，全部版本列表按需构建，
    // 版本再多也不全量构建整页。
    final scroll = CustomScrollView(
      // 旋转保滚动（部分）：竖/横屏切换 controller 不同，
      // PageStorageKey 按仓库存偏移，切回恢复不跳顶。
      key: PageStorageKey<String>('detail-scroll-${repo.fullName}'),
      controller: twoPane ? _rightScroll : null,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            context.contentTopPadding,
            AppPageMetrics.horizontal,
            0,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!twoPane) _infoCard(context),
                if (widget.branchName != null &&
                    widget.branchName!.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.md),
                  Card(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppPageMetrics.horizontal,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        const GlyphIcon(AppGlyphs.link, size: AppIconSize.md),
                        const SizedBox(width: AppSpace.md),
                        Expanded(
                          child: Text(
                            tr(
                              '当前分支：${widget.branchName}（发布版本仍按仓库发布版）',
                              'Branch: ${widget.branchName} (releases still follow repository releases)',
                            ),
                            maxLines: 5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: AppSpace.lg),
                if (_releases.isNotEmpty) ...[
                  Row(
                    children: [
                      Expanded(
                        child: SegmentedControl<ReleaseListFilter>(
                          segments: [
                            (
                              ReleaseListFilter.stable,
                              tr('稳定版', 'Stable version'),
                            ),
                            (
                              ReleaseListFilter.prerelease,
                              tr('预发布', 'Pre-release'),
                            ),
                            (ReleaseListFilter.all, tr('全部', 'All')),
                          ],
                          // 有安装包不在分段内：分段落「全部」，
                          // 小按钮胶囊显示当前筛选名，不假装分段选中。
                          value: _filter == ReleaseListFilter.withApk
                              ? ReleaseListFilter.all
                              : _filter,
                          onChanged: (value) {
                            tapHaptic();
                            _setReleaseFilter(value);
                          },
                        ),
                      ),
                      const SizedBox(width: AppSpace.sm),
                      // 小筛选按钮：既有小列表玻璃胶囊（PopupAnchor
                      // 形变菜单），四项带真计数，选中打勾。
                      GlassMenuButton(
                        label: _filter == ReleaseListFilter.withApk
                            ? tr(
                                '有${_platform.shortLabel}包',
                                'With ${_platform.shortLabel} package',
                              )
                            : tr('筛选', 'Filter'),
                        semanticLabel: tr('筛选版本', 'Filter versions'),
                        items: () => [
                          for (final (filter, label) in [
                            (ReleaseListFilter.all, tr('全部', 'All')),
                            (
                              ReleaseListFilter.stable,
                              tr('稳定版', 'Stable version'),
                            ),
                            (
                              ReleaseListFilter.prerelease,
                              tr('预发布', 'Pre-release'),
                            ),
                            (
                              ReleaseListFilter.withApk,
                              tr(
                                '有${_platform.shortLabel}包',
                                'With ${_platform.shortLabel} package',
                              ),
                            ),
                          ])
                            PopupMenuItem(
                              label:
                                  '$label（${filterReleases(_releases, filter, platform: _platform).length}）',
                              checked: _filter == filter,
                              onPressed: () => _setReleaseFilter(filter),
                            ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                if (selected != null)
                  ListenableBuilder(
                    listenable: widget.state,
                    builder: (context, _) => _downloadCard(context, selected),
                  )
                else if (_loading && _releases.isEmpty)
                  const SkeletonList(count: 3)
                else if (_releases.isEmpty && _releasesError != null)
                  // 版本列表加载失败（102）：如实报失败可重试，
                  // 不误报没有发布版。文案含限流恢复时刻等
                  // 真实原因（ErrorState 内 friendlyError 收敛）。
                  ErrorState(message: _releasesError!, onRetry: _load)
                else if (_releases.isEmpty)
                  EmptyState(
                    glyph: AppGlyphs.download,
                    title: tr('没有发布版', 'No Release'),
                    subtitle: tr(
                      '这个仓库没有安装包，可查看下方源码与仓库信息',
                      'No installer package; see source and repository info below',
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
                // 下半部分骨架（用户定版）：上半信息先出，
                // 下半统计/说明/探索未到先骨架占位同版式，
                // 数据到达原地填入，不空白不跳版不假数据。
                // 分区填：种子/repo/releases 任一已到就显对应
                // 区（统计/关于用种子先填、更新内容随版本到），
                // 两路都未到才整段骨架，不再等 repo+releases
                // 等齐才出下半区。
                if (_loading && _repo == null && _releases.isEmpty) ...[
                  const SizedBox(height: AppSpace.xl),
                  const _DetailLowerSkeleton(),
                ] else ...[
                  _statsSection(context),
                  if (selected != null && selected.body.trim().isNotEmpty)
                    _notesSection(context, selected),
                  const SizedBox(height: AppSpace.xl),
                  _aboutSection(context),
                  const SizedBox(height: AppSpace.xl),
                  _exploreSection(context),
                  const SizedBox(height: AppSpace.xl),
                  ListenableBuilder(
                    listenable: widget.state,
                    builder: (context, _) => _associateSection(context),
                  ),
                ],
                if (others.isNotEmpty) ...[
                  const SizedBox(height: AppSpace.xl),
                  _sectionHeading(context, tr('全部版本', 'All versions')),
                ],
              ],
            ),
          ),
        ),
        if (others.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppPageMetrics.horizontal,
            ),
            sliver: SliverList.builder(
              itemCount: others.length,
              itemBuilder: (context, index) =>
                  _releaseTile(context, others[index]),
            ),
          ),
        SliverToBoxAdapter(child: SizedBox(height: 24 + context.bottomInset)),
      ],
    );
    if (!twoPane) return scroll;
    return TwoPaneSyncRow(
      left: SingleChildScrollView(
        key: PageStorageKey<String>('detail-left-${repo.fullName}'),
        controller: _leftScroll,
        // 外边距与右栏同为 12；栏间沟 = 左栏右 0 + 右栏左
        // 12，同列左线与页边距一致，不再 16/8 漂移。
        padding: EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          context.contentTopPadding,
          0,
          24 + context.bottomInset,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [_infoCard(context)],
        ),
      ),
      right: scroll,
    );
  }

  /// 详情骨架屏：信息卡/筛选/下载卡/统计网格先出框（同位置同尺寸），
  /// 数据到达原地填充。已知仓库名与头像直接真显示，不闪。
  Widget _infoCard(BuildContext context) {
    final scheme = context.colorScheme;
    return GlassSurface(
      radius: AppCorner.xl,
      padding: const EdgeInsets.all(12),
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
              Avatar(
                url: repo.ownerAvatar,
                size: AppAvatarSize.detail,
                radius: AppCorner.md,
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ShrinkingTitle(
                      repo.repoName,
                      style: AppTextStyle.title1.of(context),
                      maxWrapLines: 3,
                    ),
                    const SizedBox(height: AppSpace.xs),
                    Text(
                      repo.owner,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: scheme.primary),
                      maxLines: 3,
                    ),
                    if (repo.latestDate.length >= 10) ...[
                      const SizedBox(height: AppSpace.xs),
                      Text(
                        tr(
                          '最新发布 ${localDate10(repo.latestDate)}',
                          'Latest release ${localDate10(repo.latestDate)}',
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
            const SizedBox(height: AppSpace.md),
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
              const SizedBox(height: AppSpace.sm),
              _translateToggle(
                context,
                translating: _descTranslating,
                failed: _descFailed,
                showTranslated: _descShowTranslated,
                engine: _descEngine,
                onTap: _toggleDescTranslate,
              ),
            ],
          ],
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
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
            const SizedBox(height: AppSpace.md),
            // 标签翻译默认开：手动按钮可恢复原文。
            Align(
              alignment: Alignment.centerLeft,
              child: ValueListenableBuilder<TranslateActivity>(
                valueListenable: Translator.instance.activityFor('topics'),
                builder: (context, activity, _) => _translateToggle(
                  context,
                  translating: activity.translating,
                  failed: activity.failed,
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
            ),
            const SizedBox(height: AppSpace.sm),
            // 小标签在简介下方横向排列、自动换行，不再整行撑满；
            // 用库内 Chip 真组件，点按仍搜索该主题。
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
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
    final arch = widget.state.settings.effectiveTargetArch;
    final platform = _platform;
    final pick = pickPlatformAsset(
      release.assets,
      platform,
      arch,
      order: widget.state.settings.pickOrder,
      identityHints: [repo.repoName],
    );
    ReleaseAsset? chosen;
    for (final a in release.assets) {
      if (a.name == _selectedAssetName) chosen = a;
    }
    chosen ??= pick.found ? pick.asset : null;
    // 以实际选中/默认资产判定（找茬 7.8#7）：默认进入时手动
    // 选择为空，先算恒 false 会让已装最新版不切已安装状态。
    final chosenIsApk = chosen?.isApk ?? false;
    final linked = widget.state.linkedAppForRepo(repo.fullName);
    // 已知所选资产包 versionCode 时与 versionName 联合
    // 判定（找茬 P1-7）：tag 新但包不新不显下载更新，
    // 同名热修复 versionCode 更高显下载更新不漏报。
    final chosenKnownVc = (linked == null || chosen == null)
        ? 0
        : widget.state.knownAssetVersionCode(
            packageName: linked.packageName,
            fullName: repo.fullName,
            tag: release.tag,
            assetName: chosen.name,
            assetUrl: chosen.url,
            assetSize: chosen.size,
            assetDigest: chosen.digest,
          );
    final chosenVerdict = linked == null
        ? VersionVerdict.unknown
        : compareVersions(
            latestTag: release.tag,
            installedVersion: linked.versionName,
            latestVersionCode: chosenKnownVc,
            installedVersionCode: linked.versionCode,
          ).verdict;
    // 已装版本不低于所选版本：装好了就切已安装状态，
    // 不再恒显「直接安装（已下载）」让人以为没装上。
    final installedThisRelease =
        chosenIsApk &&
        linked != null &&
        chosenVerdict == VersionVerdict.upToDate;
    return GlassSurface(
      radius: AppCorner.xl,
      padding: const EdgeInsets.all(12),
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
            release.tag == _platformLatestTag
                ? tr(
                    '获取最新版（${platform.shortLabel}）',
                    'Get the latest (${platform.shortLabel})',
                  )
                : _releases.firstOrNull?.tag == release.tag
                ? tr('获取最新预发布版', 'Get the latest pre-release')
                : tr('获取此版本', 'Get this version'),
            style: AppTextStyle.title3.of(context),
          ),
          const SizedBox(height: AppSpace.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: _selectorBox(
                  context,
                  label: tr('资源', 'Resources'),
                  value:
                      chosen?.name ??
                      tr(
                        '无可用 ${platform.shortLabel} 包',
                        'No ${platform.shortLabel} package',
                      ),
                  onPressed: release.assets.isEmpty
                      ? null
                      : () => _pickAsset(context, release),
                ),
              ),
              const SizedBox(width: AppSpace.md),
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
          const SizedBox(height: AppSpace.md),
          // 复制直链放大小/选择方式说明行右端：与所选资产同行、
          // 各下载状态常显，不挤压下方主按钮，横竖屏平板都排得下。
          Row(
            children: [
              Expanded(
                child: Text(
                  chosen != null
                      ? '${formatBytes(chosen.size)} · '
                            '${_selectedAssetName == chosen.name ? tr('手动选择', 'Manual selection') : pick.reason}'
                            '${chosen.isApk || isWindowsInstallable(chosen.name) ? '' : tr(' · 此包仅下载保存，不在本机安装', ' · Download only, not installed here')}'
                      : pick.reason,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              if (chosen != null && assetDirectLink(chosen).isNotEmpty)
                IconButton(
                  onPressed: () => _copyAssetLink(context, chosen!),
                  icon: const GlyphIcon(AppGlyphs.link, size: AppIconSize.md),
                  tooltip: tr('复制下载直链', 'Copy download link'),
                  style: const ButtonStyle(minimumSize: Size.square(48)),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          // 当前版本无可用 APK 但本地有待确认包时，直接安装入口照样给。
          if (chosen == null &&
              platform == DownloadPlatform.android &&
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
            const SizedBox(height: AppSpace.md),
          ],
          if (chosen != null)
            ValueListenableBuilder<DownloadState>(
              valueListenable: widget.state.download,
              builder: (context, download, _) {
                // chosen 在此分支已判非空，取局部变量供闭包用。
                final asset = chosen as ReleaseAsset;
                // 下载身份绑仓库+文件名：别仓同名包不串。
                final isThis =
                    widget.state.downloadStateFor(asset.name, repo.fullName) !=
                        null ||
                    (download.running &&
                        download.fileName == asset.name &&
                        download.repoFullName.toLowerCase() ==
                            repo.fullName.toLowerCase());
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
                final busy = isThis || _directInstalling;
                // 待确认包版本已装上（确认收录可能还没跑完）：
                // 同样切已安装状态，不再给直接安装。
                final pendingSatisfied =
                    pending != null &&
                    linked != null &&
                    linked.packageName == pending.packageName &&
                    (pending.apkVersionCode > 0
                        ? linked.versionCode >= pending.apkVersionCode
                        : pending.apkVersionName.isNotEmpty &&
                              linked.versionName == pending.apkVersionName);
                final showDirect =
                    asset.isApk &&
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
                      const SizedBox(height: AppSpace.sm),
                      Text(
                        pending != null
                            ? '${tr('本地包：${pending.assetName}', 'Local package:${pending.assetName}')}${pending.tag.isNotEmpty ? ' · ${pending.tag}' : ''}${tr('，装好后自动关联收录', ', automatically associated and included after installation')}'
                            : tr(
                                '本地已有该版本安装包，直接拉起安装',
                                'You already have this version of the APK package locally, just pull it up and install it.',
                              ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: AppSpace.md),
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
                      const SizedBox(height: AppSpace.sm),
                      Text(
                        tr(
                          '该版本已安装完成，已自动关联收录到应用库',
                          'This version is installed and collected into the library',
                        ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: AppSpace.md),
                    ],
                    if (!asset.isApk) ...[
                      // 已下载的桌面/非 APK 包：下载卡直接给打开/分享
                      // 双按钮（复用资产行同一实现，找茬 7.8#9），
                      // 不再指向下方不存在的当前版本资产行；重新下载
                      // 保留为次按钮，不与完成横幅形成死循环。
                      if (downloadedChosen && !isThis) ...[
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                onPressed: () =>
                                    _openDownloadedFile(context, asset),
                                child: Text(tr('打开文件', 'Open file')),
                              ),
                            ),
                            const SizedBox(width: AppSpace.md),
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () =>
                                    _shareDownloadedFile(context, asset),
                                child: Text(tr('分享文件', 'Share file')),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpace.md),
                        OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => _downloadFile(asset, release),
                          child: Text(
                            tr(
                              '重新下载 ${platform.shortLabel} 包',
                              'Download ${platform.shortLabel} package again',
                            ),
                          ),
                        ),
                      ] else
                        FilledButton(
                          onPressed: busy
                              ? null
                              : () => _downloadFile(asset, release),
                          child: Text(
                            isThis
                                ? tr('下载中…', 'Downloading…')
                                : tr(
                                    '下载 ${platform.shortLabel} 包',
                                    'Download ${platform.shortLabel} package',
                                  ),
                          ),
                        ),
                      const SizedBox(height: AppSpace.sm),
                      Text(
                        downloadedChosen
                            ? tr(
                                '本地已有该包，可直接打开或分享',
                                'Already downloaded; open or share it directly',
                              )
                            : tr(
                                '非安卓包仅下载保存到下载目录，不在本机安装',
                                'Non-Android packages are saved to Downloads only and are not installed here',
                              ),
                        style: AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ] else if (showDirect || installedThisRelease)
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
                                    chosenVerdict == VersionVerdict.newer
                              ? tr('下载更新', 'Download updates')
                              : linked != null
                              ? tr(
                                  '下载并安装此版本',
                                  'Download and install this version',
                                )
                              : tr('下载并安装', 'Download and install'),
                        ),
                      ),
                    DownloadProgressBar(
                      state: widget.state,
                      fileName: asset.name,
                      padding: const EdgeInsets.only(top: 12),
                    ),
                  ],
                );
              },
            )
          else
            for (final asset in release.assets)
              _assetRow(context, asset, release),
          if (linked != null) ...[
            const SizedBox(height: AppSpace.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => _uninstall(context, linked),
                    child: Text(tr('卸载', 'Uninstall')),
                  ),
                ),
                if (!installedThisRelease) ...[
                  const SizedBox(width: AppSpace.md),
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
            const SizedBox(height: AppSpace.sm),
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

  /// 复制下载链接弹窗：原始直链置顶，其下测速前 10 的
  /// 镜像改写链接（按历史延迟/吞吐评分排序），点选复制；
  /// 链接均为资产下载链接（非仓库链接），不带 Token。
  Future<void> _copyAssetLink(BuildContext context, ReleaseAsset asset) async {
    final raw = assetDirectLink(asset);
    if (raw.isEmpty) return;
    tapHaptic();
    final settings = widget.state.settings;
    final mirrors = topMirrorDownloadLinks(
      raw,
      resolveMirrors(
        settings.mirrorOrder,
        settings.mirrorDisabled,
        forDownload: true,
      ),
    );
    final labels = <String>[
      tr('原始直链（GitHub）', 'Original link (GitHub)'),
      for (final m in mirrors)
        m.latencyMs != null && m.latencyMs! >= 0
            ? '${m.mirror.name} · ${m.latencyMs}ms'
            : m.mirror.name,
    ];
    final urls = <String>[raw, for (final m in mirrors) m.url];
    final picked = await showChoiceSheet(
      context,
      title: tr('复制下载链接', 'Copy download link'),
      labels: labels,
      subtitles: urls,
      current: -1,
    );
    if (picked == null || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: urls[picked]));
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '已复制下载链接（${labels[picked]}）：${asset.name}',
          'Download link copied (${labels[picked]}): ${asset.name}',
        ),
      );
    }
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
          radius: AppCorner.md,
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
                  mainAxisAlignment: MainAxisAlignment.start,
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
                  size: AppIconSize.sm,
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
            '${r.publishedAt.length >= 10 ? ' · ${localDate10(r.publishedAt)}' : ''}',
        selected: (r) => r.tag == _selected?.tag,
      ),
    );
    if (chosen == null || !mounted) return;
    widget.state.recoDeepBrowse(repo);
    setState(() {
      _selectedTag = chosen.tag;
      _selectedAssetName = null;
      _notesExpanded = false;
    });
    _maybeAutoTranslate();
  }

  Future<void> _pickAsset(BuildContext context, Release release) async {
    // 所选系统包排前，其余资产也能手选直接下载（反馈需求：
    // 能选包就行），不把用户锁死在一种系统包里。
    // Windows 资产按架构→类型（安装器/msix/压缩包/便携）
    // 分组排序，本机架构包排最前。
    final platformFirst = _platform == DownloadPlatform.windows
        ? sortWindowsAssets(platformAssets(release.assets, _platform))
        : platformAssets(release.assets, _platform);
    final rest = release.assets
        .where((a) => !platformFirst.contains(a))
        .toList();
    final items = [...platformFirst, ...rest];
    final chosen = await showSheet<ReleaseAsset>(
      context: context,
      builder: (context) => _pickerSheet<ReleaseAsset>(
        context,
        title: tr('选择资源', 'Select resources'),
        items: items,
        label: (a) =>
            '${a.name} · ${formatBytes(a.size)}'
            '${assetMatchesPlatform(a, _platform) ? ' · ${_platform.shortLabel}' : ''}'
            '${_platform == DownloadPlatform.windows && isWindowsInstallable(a.name) ? ' · ${windowsKindGroupLabel(classifyWindowsPackage(a.name))}' : ''}',
        selected: (a) =>
            a.name ==
            (_selectedAssetName ??
                pickPlatformAsset(
                  release.assets,
                  _platform,
                  widget.state.settings.effectiveTargetArch,
                  order: widget.state.settings.pickOrder,
                  identityHints: [repo.repoName],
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
          title: ShrinkingTitle(title, maxWrapLines: 2),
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
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 24),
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
                  const SizedBox(height: AppSpace.lg),
                  FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    child: Text(tr('卸载', 'Uninstall')),
                  ),
                  const SizedBox(height: AppSpace.md),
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
    // Windows 走注册表卸载入口，安卓走系统卸载确认，
    // state 内按平台分流并轮询确认消失。
    final launched = await widget.state.uninstallAndWait(linked.packageName);
    if (!launched) {
      if (context.mounted) {
        showBanner(
          context,
          tr('拉起卸载失败', 'Failed to start uninstall'),
          error: true,
        );
      }
      return;
    }
    // 等系统卸载真完成再报结果：只等 2 秒刷新会把还没
    // 卸载完/用户取消误报成已拉起，用户以为卸载没成功。
    var gone = false;
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      await widget.state.refreshInstalled();
      if (!widget.state.installedApps.any(
        (a) => a.packageName == linked.packageName,
      )) {
        gone = true;
        break;
      }
      if (!context.mounted) return;
    }
    if (!context.mounted) return;
    showBanner(
      context,
      gone
          ? tr('已卸载 ${linked.label}', 'Uninstalled ${linked.label}')
          : tr(
              '卸载未完成：应用还在，可能已取消或系统未处理',
              'Uninstall not completed: app is still installed',
            ),
      error: !gone,
    );
  }

  /// 统计网格：只放后端真数据，零/空隐藏。GitHub 功能增强
  /// 总开关开时格子可点进只读子页面（右上角 chevron +
  /// Semantics + 触感），新增安全公告/贡献者/关注者/话题
  /// 入口格（无计数数据只写「查看」，不编造数字），创建/
  /// 推送在格子总数不超过 12 时补入；总开关关时与旧版
  /// 完全一致：原八格、不可点、无 chevron。
  Widget _statsSection(BuildContext context) {
    final enabled = widget.state.settings.githubFeaturesEnabled;
    void push(Widget page) => pushPage(context, () => page);
    void sheet(_ExploreMode mode) => showSheet<void>(
      context: context,
      builder: (context) => _RepoExploreSheet(
        state: widget.state,
        repo: repo,
        mode: mode,
        currentBranch: widget.branchName,
      ),
    );
    VoidCallback? tap(VoidCallback action) => enabled ? action : null;
    final stats = <(String, String, VoidCallback?)>[
      if (repo.stars > 0)
        (
          tr('星标', 'Stars'),
          formatCount(repo.stars),
          tap(
            () => push(
              RepoUsersPage(
                state: widget.state,
                repo: repo,
                kind: RepoUsersKind.stargazers,
              ),
            ),
          ),
        ),
      if (repo.forks > 0)
        (
          tr('派生', 'Forks'),
          formatCount(repo.forks),
          tap(() => sheet(_ExploreMode.forks)),
        ),
      if (_platformDownloadCount > 0)
        (
          _platform == DownloadPlatform.android
              ? tr('下载量', 'Downloads')
              : tr(
                  '下载量（${_platform.shortLabel}）',
                  'Downloads (${_platform.shortLabel})',
                ),
          formatCount(_platformDownloadCount),
          tap(
            () => push(
              RepoDownloadsPage(
                state: widget.state,
                repo: repo,
                releases: _releases,
                platform: _platform,
              ),
            ),
          ),
        ),
      if (repo.licenseName.isNotEmpty)
        (
          tr('许可证', 'License'),
          repo.licenseName,
          tap(() => push(RepoLicensePage(state: widget.state, repo: repo))),
        ),
      if (repo.language.isNotEmpty)
        (
          tr('语言', 'Language'),
          repo.language,
          tap(() => push(RepoLanguagesPage(state: widget.state, repo: repo))),
        ),
      if (_platformLatestTag.isNotEmpty)
        (
          _platform == DownloadPlatform.android
              ? tr('最新发布', 'Latest release')
              : tr(
                  '最新发布（${_platform.shortLabel}）',
                  'Latest (${_platform.shortLabel})',
                ),
          _platformLatestTag,
          tap(
            () => push(
              RepoDownloadsPage(
                state: widget.state,
                repo: repo,
                releases: _releases,
                platform: _platform,
                focusTag: _platformLatestTag,
              ),
            ),
          ),
        ),
      if (repo.defaultBranch.isNotEmpty)
        (
          tr('默认分支', 'Default branch'),
          repo.defaultBranch,
          tap(() => sheet(_ExploreMode.branches)),
        ),
      if (repo.openIssues > 0)
        (
          tr('开放问题与合并请求', 'Open issues & PRs'),
          formatCount(repo.openIssues),
          tap(() => push(RepoIssuesPage(state: widget.state, repo: repo))),
        ),
      if (enabled) ...[
        if (repo.topics.isNotEmpty)
          (
            tr('话题', 'Topics'),
            repo.topics.length > 1
                ? '${repo.topics.first} +${repo.topics.length - 1}'
                : repo.topics.first,
            () => push(
              RepoTopicsPage(
                state: widget.state,
                repo: repo,
                // 点话题复用现有统一搜索入口（initialTopic），
                // 与详情页小标签同口径，不另做搜索。
                onTopic: (topic) =>
                    openSearchPage(context, widget.state, initialTopic: topic),
              ),
            ),
          ),
      ],
    ];
    if (stats.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpace.xl),
        _sectionHeading(context, tr('统计', 'Statistics')),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 8.0;
            // 桌面宽栏多列、窄栏少列：格宽保持可读，不再
            // 恒 3 列把宽窗格子拉得过宽/窄窗挤压。
            final columns = constraints.maxWidth >= 720
                ? 4
                : constraints.maxWidth >= 480
                ? 3
                : 2;
            final width =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final (label, value, onTap) in stats)
                  _statCell(context, width, label, value, onTap),
              ],
            );
          },
        ),
      ],
    );
  }

  /// 单个统计格子：可点时整格可点（chevron+Semantics+触感），
  /// 不可点时纯展示，与旧版外观一致。
  Widget _statCell(
    BuildContext context,
    double width,
    String label,
    String value,
    VoidCallback? onTap,
  ) {
    final scheme = context.colorScheme;
    final cell = GlassSurface(
      layer: GlassLayer.decorative,
      width: width,
      constraints: const BoxConstraints(minHeight: 78),
      radius: AppCorner.md,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      color: scheme.surfaceContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 3,
                ),
              ),
              if (onTap != null)
                GlyphIcon(
                  Glyphs.chevronForward,
                  size: AppIconSize.sm,
                  color: scheme.onSurfaceVariant,
                ),
            ],
          ),
          const SizedBox(height: AppSpace.xs),
          // 长值（话题/分支/版本）自动缩字号并换行，格子
          // 定高与同排一致，不溢出不裁切；连字符后允许断行。
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              value.replaceAll('-', '-\u200b'),
              style: AppTextStyle.title2
                  .of(context)
                  .copyWith(
                    fontSize: value.length <= 8
                        ? null
                        : value.length <= 14
                        ? 16
                        : 13,
                    height: 1.15,
                  ),
              maxLines: 5,
              softWrap: true,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return cell;
    return Semantics(
      button: true,
      label: tr('查看$label：$value', 'View $label: $value'),
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          tapHaptic();
          onTap();
        },
        child: cell,
      ),
    );
  }

  /// 翻译切换小按钮：未译「翻译为目标语种」、已译「恢复原文」
  /// （不叫取消翻译，译文保留再点可切回），附引擎来源标注。
  Widget _translateToggle(
    BuildContext context, {
    required bool translating,
    bool failed = false,
    required bool showTranslated,
    required String? engine,
    required VoidCallback onTap,
    String? translateLabel,
    String? restoreLabel,
  }) {
    final scheme = context.colorScheme;
    final label = translating
        ? tr('翻译中…', 'Translating…')
        : failed && !showTranslated
        ? tr('翻译失败·重试', 'Failed · Retry')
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
          layer: GlassLayer.control,
          radius: AppCorner.md,
          constraints: const BoxConstraints(minHeight: 36),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          color: scheme.primary.withValues(alpha: 0.14),
          tint: scheme.primary.withValues(alpha: 0.14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (translating)
                ActivityIndicator(size: AppIconSize.sm)
              else
                GlyphIcon(
                  AppGlyphs.translate,
                  size: AppIconSize.sm,
                  color: scheme.primary,
                ),
              const SizedBox(width: AppSpace.sm),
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
    _descToken?.cancel();
    final token = _descToken = TranslateCancelToken();
    final source = repo.description;
    final target = Translator.instance.target;
    setState(() {
      _descTranslating = true;
      _descFailed = false;
    });
    try {
      final result = await Translator.instance.translate(
        source,
        cancelToken: token,
        scope: 'detail',
        priority: 2,
      );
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
      if (e is TranslateCancelledException || !mounted || gen != _descGen) {
        return;
      }
      setState(() {
        _descTranslating = false;
        _descFailed = true;
      });
      if (!auto && Translator.instance.target == target) {
        showBanner(context, friendlyError(e), error: true);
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
    // 原文已是所选语言：不翻译、不发请求、排版不变。
    if (isMostlyTarget(release.body, Translator.instance.target)) return;
    final gen = ++_notesGen;
    _notesToken?.cancel();
    final token = _notesToken = TranslateCancelToken();
    setState(() {
      _notesTranslating = true;
      _notesFailed = false;
    });
    try {
      // 更新内容可能很长，翻译前 6000 字并如实标注截断。
      // 走 Markdown 保护翻译（小改进 40）：代码块/行内代码/
      // 链接/版本号先占位保护不译坏，与 README 同一套。
      final body = release.body.trim();
      final truncated = body.length > 6000;
      final source = truncated ? body.substring(0, 6000) : body;
      String? engine;
      final translated = await translateMarkdown(
        source,
        cancelToken: token,
        scope: 'detail',
        priority: 2,
        onEngine: (name) => engine ??= name,
      );
      // 全部引擎失败返回原文：如实失败，不把原文冒充译文。
      if (translated.trim().isEmpty || translated == source) {
        throw TranslateException(
          tr(
            '翻译未成功，已保留原文；稍后再试',
            'Translation did not succeed; original kept. Try again later',
          ),
        );
      }
      // 期间切了版本/语种：旧版本译文不冒充当前版本。
      if (!mounted || gen != _notesGen || _selected?.tag != release.tag) {
        if (mounted && gen == _notesGen) {
          setState(() => _notesTranslating = false);
        }
        return;
      }
      setState(() {
        _notesTranslated = truncated
            ? '$translated\n${tr('（更新内容较长，仅翻译前 6000 字）', '(Long notes: first 6000 characters translated)')}'
            : translated;
        _notesEngine = engine;
        _notesTranslatedTag = release.tag;
        _notesShowTranslated = true;
        _notesTranslating = false;
      });
    } catch (e) {
      if (e is TranslateCancelledException || !mounted || gen != _notesGen) {
        return;
      }
      setState(() {
        _notesTranslating = false;
        _notesFailed = true;
      });
      if (!auto) showBanner(context, friendlyError(e), error: true);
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
        const SizedBox(height: AppSpace.xl),
        Row(
          children: [
            Expanded(
              child: Text(
                tr('更新内容', 'Release notes'),
                style: AppTextStyle.headline.of(context),
                maxLines: 3,
                softWrap: true,
              ),
            ),
            if (!isMostlyTarget(release.body, Translator.instance.target)) ...[
              _translateToggle(
                context,
                translating: _notesTranslating,
                failed: _notesFailed,
                showTranslated:
                    _notesShowTranslated && _notesTranslatedTag == release.tag,
                engine: _notesTranslatedTag == release.tag
                    ? _notesEngine
                    : null,
                onTap: () => _toggleNotesTranslate(release),
              ),
              const SizedBox(width: AppSpace.sm),
            ],
          ],
        ),
        const SizedBox(height: AppSpace.xs),
        Text(
          [
            release.tag,
            if (release.publishedAt.length >= 10)
              localDate10(release.publishedAt),
          ].join(' · '),
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.onSurfaceVariant),
          maxLines: 3,
        ),
        const SizedBox(height: AppSpace.md),
        _sectionCard(
          context,
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              14,
              AppPageMetrics.horizontal,
              6,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 翻译后同样走 Markdown 块渲染，##/** 不原样显示。
                if (_notesShowTranslated &&
                    _notesTranslatedTag == release.tag &&
                    _notesTranslated != null)
                  for (final block in _noteBlocks(_notesTranslated!))
                    _noteBlock(context, block)
                else
                  for (final block in visible) _noteBlock(context, block),
              ],
            ),
          ),
        ),
        if (blocks.length > collapsedCount) ...[
          const SizedBox(height: AppSpace.sm),
          OutlinedButton(
            onPressed: () {
              tapHaptic();
              if (!_notesExpanded) widget.state.recoDeepBrowse(repo);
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
      padding: const EdgeInsets.only(left: 0, bottom: 8),
      child: Text(title, style: AppTextStyle.headline.of(context)),
    );
  }

  /// 板块卡片：统一底色/圆角，避免各板块各长各样。
  Widget _sectionCard(BuildContext context, Widget child) {
    return GlassSurface(
      radius: AppCorner.md,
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
    final facts = <(String, String)>[]; // 语言/许可证/最新发布/默认分支已在统计区，不重复
    final rows = <(String, String)>[
      if (repo.createdAt.length >= 10)
        (tr('创建时间', 'Created'), localDate10(repo.createdAt)),
      if (repo.pushedAt.length >= 10)
        (tr('最近推送', 'Last push'), localDate10(repo.pushedAt)),
      if (repo.updatedAt.length >= 10)
        (tr('更新时间', 'Updated'), localDate10(repo.updatedAt)),
      if (repo.homepage.isNotEmpty) (tr('主页', 'Homepage'), repo.homepage),
    ];
    Widget divider() => Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Container(
        height: 0.5,
        color: scheme.outlineVariant.withValues(alpha: 0.45),
      ),
    );
    Widget factCell((String, String) fact) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fact.$1,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
            maxLines: 3,
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            fact.$2,
            style: AppTextStyle.subheadline.of(context, emphasized: true),
            maxLines: 5,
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
                padding: const EdgeInsets.fromLTRB(
                  AppPageMetrics.horizontal,
                  16,
                  AppPageMetrics.horizontal,
                  12,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      repo.fullName,
                      style: AppTextStyle.callout.of(context, emphasized: true),
                    ),
                    if (repo.owner.isNotEmpty) ...[
                      const SizedBox(height: AppSpace.xs),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => pushPage(
                          context,
                          () => DeveloperPage(
                            state: widget.state,
                            login: repo.owner,
                            onOpenRepo: (r) => pushPage(
                              context,
                              () => DetailPage(state: widget.state, repo: r),
                            ),
                          ),
                        ),
                        child: Text(
                          '${tr('作者', 'Author')} · ${repo.owner} ›',
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.primary),
                          maxLines: 3,
                        ),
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
                    horizontal: AppPageMetrics.horizontal,
                    vertical: 12,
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
                    size: AppIconSize.md,
                    color: scheme.primary,
                  ),
                  title: Text(
                    tr('在 GitHub 打开', 'Open on GitHub'),
                    style: AppTextStyle.callout
                        .of(context)
                        .copyWith(color: scheme.primary),
                  ),
                  trailing: const GlyphIcon(
                    Glyphs.chevronForward,
                    size: AppIconSize.sm,
                  ),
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
  /// 不进页就烧匿名配额；失败在半屏内明示可重试。GitHub
  /// 功能增强总开关开时在下载卡之后的本区加 README /
  /// Issues / 安全公告三行（不顶下载按钮）；关时恢复原
  /// 三行，与旧版一致。
  Widget _exploreSection(BuildContext context) {
    final scheme = context.colorScheme;
    final enabled = widget.state.settings.githubFeaturesEnabled;
    Widget row({
      required Glyph glyph,
      required String title,
      required String subtitle,
      required VoidCallback onPressed,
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
        child: Semantics(
          button: true,
          label: title,
          onTap: onPressed,
          child: DecorationListItem(
            separated: false,
            leading: GlassSurface(
              layer: GlassLayer.decorative,
              width: 36,
              height: 36,
              radius: AppCorner.full,
              color: scheme.primary.withValues(alpha: 0.10),
              tint: scheme.primary.withValues(alpha: 0.10),
              child: Center(
                child: GlyphIcon(
                  glyph,
                  size: AppIconSize.md,
                  color: scheme.primary,
                ),
              ),
            ),
            title: Text(title, maxLines: 3, softWrap: true),
            subtitle: Text(subtitle, maxLines: 3),
            trailing: const GlyphIcon(
              Glyphs.chevronForward,
              size: AppIconSize.sm,
            ),
            onPressed: () {
              tapHaptic();
              onPressed();
            },
          ),
        ),
      );
    }

    void sheet(_ExploreMode mode) => showSheet<void>(
      context: context,
      builder: (context) => _RepoExploreSheet(
        state: widget.state,
        repo: repo,
        mode: mode,
        currentBranch: widget.branchName,
      ),
    );

    final rows = <(Glyph, String, String, VoidCallback)>[
      (
        AppGlyphs.branch,
        tr('查看分支', 'View branches'),
        repo.defaultBranch.isNotEmpty
            ? tr(
                '默认分支 ${repo.defaultBranch} · 全部分支',
                'Default ${repo.defaultBranch} · all branches',
              )
            : tr('这个仓库的全部分支', 'All branches of this repository'),
        () => sheet(_ExploreMode.branches),
      ),
      // 本身就是主仓库的不显示这一行（lhj 定版）；
      // 只有核实为别人的分支才出现，未知时不先占位。
      if (_isFork == true)
        (
          AppGlyphs.share,
          tr('主仓库与其他派生', 'Main repository and other forks'),
          tr('主仓库与同源的其他派生', 'Main repository and forks from the same source'),
          () => sheet(_ExploreMode.forks),
        ),
      if (enabled) ...[
        (
          AppGlyphs.file,
          tr('说明文档', 'README'),
          tr(
            '仓库说明全文，可手动翻译',
            'Full repository readme, manual translation available',
          ),
          () {
            widget.state.recoDeepBrowse(repo);
            pushPage(
              context,
              () => RepoReadmePage(state: widget.state, repo: repo),
            );
          },
        ),
        (
          AppGlyphs.log,
          tr('问题', 'Issues'),
          repo.openIssues > 0
              ? tr(
                  '开放 ${formatCount(repo.openIssues)}（GitHub 口径含合并请求）',
                  '${formatCount(repo.openIssues)} open (GitHub count includes PRs)',
                )
              : tr('查看这个仓库的问题', 'Issues of this repository'),
          () => pushPage(
            context,
            () => RepoIssuesPage(state: widget.state, repo: repo),
          ),
        ),
        (
          AppGlyphs.alert,
          tr('安全公告', 'Security advisories'),
          tr('已知漏洞公告与严重程度', 'Known vulnerability advisories and severity'),
          () => pushPage(
            context,
            () => RepoAdvisoriesPage(state: widget.state, repo: repo),
          ),
        ),
      ],
      (
        AppGlyphs.folder,
        tr('用到的开源项目', 'Open source projects used'),
        tr('按依赖图或依赖清单识别', 'From the dependency graph or manifests'),
        () => sheet(_ExploreMode.deps),
      ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionHeading(context, tr('分支与开源项目', 'Branches and open source')),
        _sectionCard(
          context,
          Column(
            children: [
              for (var i = 0; i < rows.length; i++)
                row(
                  glyph: rows[i].$1,
                  title: rows[i].$2,
                  subtitle: rows[i].$3,
                  onPressed: rows[i].$4,
                  last: i == rows.length - 1,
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
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (linked != null) ...[
                  Row(
                    children: [
                      AppIcon(packageName: linked.packageName, size: 44),
                      const SizedBox(width: AppSpace.md),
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
                            const SizedBox(height: AppSpace.xs),
                            Text(
                              linked.versionName,
                              style: AppTextStyle.footnote
                                  .of(context)
                                  .copyWith(color: scheme.onSurfaceVariant),
                              maxLines: 3,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpace.md),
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
                        layer: GlassLayer.decorative,
                        width: 36,
                        height: 36,
                        radius: AppCorner.full,
                        color: scheme.primary.withValues(alpha: 0.10),
                        tint: scheme.primary.withValues(alpha: 0.10),
                        child: Center(
                          child: GlyphIcon(
                            AppGlyphs.link,
                            size: AppIconSize.md,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpace.md),
                      Expanded(
                        child: Text(
                          tr(
                            '关联到已装应用后，应用库可自动检查更新、一键更新。',
                            'After being associated with installed applications, the library can automatically check for updates and update with one click.',
                          ),
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpace.md),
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
              '已关联，但更新检查失败，可在应用库重试：${friendlyError(e)}',
              'Linked, but the update check failed; retry in the library: ${friendlyError(e)}',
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
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(
                  child: Text(
                    '${release.tag}${release.prerelease ? tr('（预发布）', '(Pre-release)') : ''}',
                    style: AppTextStyle.headline.of(context),
                    maxLines: 3,
                  ),
                ),
                if (release.publishedAt.length >= 10) ...[
                  const SizedBox(width: AppSpace.md),
                  Text(
                    localDate10(release.publishedAt),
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
            size: AppIconSize.md,
            color: scheme.onSurfaceVariant,
          ),
          title: Text(asset.name, softWrap: true),
          subtitle: Text(
            '${formatBytes(asset.size)} · ${asset.isApk
                ? tr('APK，可下载安装', 'APK, downloadable and installable')
                : assetMatchesPlatform(asset, _platform)
                ? tr('${_platform.shortLabel} 包，可下载安装', '${_platform.shortLabel} package, downloadable and installable')
                : tr('文件，仅下载', 'File, download only')}'
            '${widget.state.isDownloaded(asset, repo: repo.fullName, tag: release.tag) ? tr(' · 已下载', '· Downloaded') : ''}',
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          // 只有点击右侧下载按钮才下载，点行本身不触发防误触。
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!asset.isApk &&
                  widget.state.isDownloaded(
                    asset,
                    repo: repo.fullName,
                    tag: release.tag,
                  )) ...[
                IconButton(
                  onPressed: () => _openDownloadedFile(context, asset),
                  icon: const GlyphIcon(
                    AppGlyphs.external,
                    size: AppIconSize.md,
                  ),
                  tooltip: tr('打开文件', 'Open file'),
                ),
                IconButton(
                  onPressed: () => _shareDownloadedFile(context, asset),
                  icon: const GlyphIcon(AppGlyphs.share, size: AppIconSize.md),
                  tooltip: tr('分享文件', 'Share files'),
                ),
              ],
              ValueListenableBuilder<DownloadState>(
                valueListenable: widget.state.download,
                builder: (context, download, _) => IconButton(
                  // 下载忙时排队，不再禁用。
                  onPressed: () =>
                      asset.isApk || isWindowsInstallable(asset.name)
                      ? _download(asset, release)
                      : _downloadFile(asset, release),
                  icon: GlyphIcon(
                    AppGlyphs.download,
                    size: AppIconSize.md,
                    color: scheme.primary,
                  ),
                  tooltip: asset.isApk || isWindowsInstallable(asset.name)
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
          padding: const EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            4,
            AppPageMetrics.horizontal,
            12,
          ),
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
/// 测试入口：更新内容 Markdown 块解析（翻译后同路）。
List<({String kind, String text})> noteBlocksForTest(String body) => [
  for (final b in _noteBlocks(body)) (kind: b.kind.name, text: b.text),
];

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
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              context.contentTopPadding,
              AppPageMetrics.horizontal,
              8,
            ),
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
                        title: ShrinkingTitle(app.label),
                        subtitle: Text(
                          '${app.packageName} · ${app.versionName}',
                          maxLines: 3,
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

/// 分支 / 主仓库与其他派生 / 开源项目半屏：点开才加载，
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
  HttpCancelToken? _token;

  String get _title => switch (widget.mode) {
    _ExploreMode.branches => tr('全部分支', 'All branches'),
    _ExploreMode.forks => tr('主仓库与其他派生', 'Main repository and other forks'),
    _ExploreMode.deps => tr('用到的开源项目', 'Open source projects used'),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _token?.cancel(); // 半屏关闭停在途请求，不占慢网带宽
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    _token?.cancel();
    final token = _token = HttpCancelToken();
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
            cancelToken: token,
          );
        case _ExploreMode.forks:
          _network = await Api.instance.repoForkNetwork(
            owner,
            name,
            cancelToken: token,
          );
          _enrichForkDownloads(gen);
        case _ExploreMode.deps:
          _deps = await Api.instance.openSourceDeps(
            owner,
            name,
            cancelToken: token,
          );
      }
      if (!mounted || gen != _gen) return;
      setState(() => _loading = false);
    } on ApiException catch (e) {
      if (e.cancelled || !mounted || gen != _gen) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || gen != _gen) return;
      setState(() {
        _error = tr('加载失败，请重试', 'Failed to load, please retry');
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
          final full = await Api.instance.repo(
            target.owner,
            target.repoName,
            cancelToken: _token,
          );
          if (!mounted || gen != _gen || _network == null) return;
          if (full.downloadCount <= 0 && full.latestTag.isEmpty) continue;
          // full 经 repo() 合并、星标/Fork/简介以官方实时为准，
          // 一并校准卡片，不只补下载量（同类问题复查）。
          Repo fill(Repo r) =>
              r.fullName.toLowerCase() == target.fullName.toLowerCase()
              ? r.copyWith(
                  description: full.description.isNotEmpty
                      ? full.description
                      : r.description,
                  stars: full.stars > 0 ? full.stars : r.stars,
                  forks: full.forks > 0 ? full.forks : r.forks,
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
          title: ShrinkingTitle(_title, maxWrapLines: 2),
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
                SizedBox(height: AppSpace.md),
                SkeletonPill(width: double.infinity, height: 52),
                SizedBox(height: AppSpace.md),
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
        AppPageMetrics.horizontal,
        context.contentTopPadding,
        AppPageMetrics.horizontal,
        24 + context.bottomInset,
      ),
      // 第 0 项是仓库头卡：头像/名称/星标等信息与主页卡片一致，
      // 不再只有光秃秃的分支名列表（lhj 反馈）。
      itemCount: _branches.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
            child: GlassSurface(
              radius: AppCorner.md,
              padding: const EdgeInsets.all(12),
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
                    size: AppAvatarSize.list,
                    radius: AppCorner.md,
                    cacheable: true,
                  ),
                  const SizedBox(width: AppSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          repo.repoName,
                          maxLines: 3,
                          style: AppTextStyle.headline.of(context),
                        ),
                        Text(
                          repo.fullName,
                          maxLines: 3,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.primary),
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Wrap(
                          spacing: AppSpace.sm,
                          runSpacing: AppSpace.sm,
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
                              ),
                            MetaChip(label: '★ ${formatCount(repo.stars)}'),
                            MetaChip(label: '⑂ ${formatCount(repo.forks)}'),
                            MetaChip(
                              label: '↓ ${formatCount(repo.downloadCount)}',
                            ),
                            if (repo.language.isNotEmpty)
                              MetaChip(label: repo.language),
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
            layer: GlassLayer.decorative,
            width: 38,
            height: 38,
            radius: AppCorner.full,
            color: scheme.primary.withValues(alpha: 0.10),
            tint: scheme.primary.withValues(alpha: 0.10),
            child: Center(
              child: GlyphIcon(
                branch.protectedBranch ? AppGlyphs.lock : AppGlyphs.branch,
                size: AppIconSize.md,
                color: scheme.primary,
              ),
            ),
          ),
          title: Text(branch.name, maxLines: 5),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.sm,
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
                  MetaChip(label: repo.fullName),
              ],
            ),
          ),
          trailing: const GlyphIcon(
            Glyphs.chevronForward,
            size: AppIconSize.sm,
          ),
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
        title: tr('没有派生数据', 'No fork data'),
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
            padding: const EdgeInsets.all(12),
            child: Text(
              tr(
                '这个仓库是别人的派生，但 GitHub 未返回主仓库信息。',
                'This repository is a fork, but GitHub returned no parent repository.',
              ),
            ),
          ),
        );
      }
    } else {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            8,
            AppPageMetrics.horizontal,
            4,
          ),
          child: Text(
            tr(
              '这个仓库不是别人的派生，它本身就是主仓库。',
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
                '同源的其他派生（共 ${network.forksTotal} 个，按星标序）',
                'Other forks from the same source (${network.forksTotal} total, by stars)',
              )
            : tr(
                '它的派生（共 ${network.forksTotal} 个，按星标序）',
                'Its forks (${network.forksTotal} total, by stars)',
              ),
      ),
    );
    if (network.forks.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            network.forksTotal > 0
                ? tr(
                    '派生列表加载失败或为空，可关闭后重新打开重试。',
                    'The fork list failed to load or is empty; reopen to retry.',
                  )
                : tr('还没有其他派生。', 'No other forks yet.'),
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
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        16,
        AppPageMetrics.horizontal,
        8,
      ),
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
          padding: EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            context.contentTopPadding,
            AppPageMetrics.horizontal,
            4,
          ),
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
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              4,
              AppPageMetrics.horizontal,
              24 + context.bottomInset,
            ),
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
                  layer: GlassLayer.decorative,
                  width: 38,
                  height: 38,
                  radius: AppCorner.full,
                  color: context.colorScheme.primary.withValues(alpha: 0.10),
                  tint: context.colorScheme.primary.withValues(alpha: 0.10),
                  child: Center(
                    child: GlyphIcon(
                      AppGlyphs.folder,
                      size: AppIconSize.md,
                      color: context.colorScheme.primary,
                    ),
                  ),
                ),
                title: Text(dep.name, maxLines: 3),
                subtitle: meta.isEmpty ? null : Text(meta),
                trailing: const GlyphIcon(
                  Glyphs.chevronForward,
                  size: AppIconSize.sm,
                ),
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

/// 仓库详情下半部分骨架：统计网格（3 列×2 行）+ 说明
/// 段落 + 探索列表行，与真内容同版式占位，组件库
/// SkeletonPill 脉冲，数据到达原地填入不跳版。
class _DetailLowerSkeleton extends StatelessWidget {
  const _DetailLowerSkeleton();

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('detail-lower-skeleton'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SkeletonPill(width: 120, height: 22),
        ),
        const SizedBox(height: AppSpace.md),
        for (var row = 0; row < 2; row++) ...[
          Row(
            children: [
              for (var col = 0; col < 3; col++) ...[
                if (col > 0) const SizedBox(width: AppSpace.md),
                const Expanded(
                  child: SkeletonPill(width: double.infinity, height: 76),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpace.md),
        ],
        const SizedBox(height: AppSpace.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: SkeletonPill(width: 140, height: 22),
        ),
        const SizedBox(height: AppSpace.md),
        const SkeletonPill(width: double.infinity, height: 16),
        const SizedBox(height: AppSpace.sm),
        const SkeletonPill(width: double.infinity, height: 16),
        const SizedBox(height: AppSpace.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: SkeletonPill(width: 220, height: 16),
        ),
        const SizedBox(height: AppSpace.xl),
        Align(
          alignment: Alignment.centerLeft,
          child: SkeletonPill(width: 120, height: 22),
        ),
        const SizedBox(height: AppSpace.md),
        for (var i = 0; i < 4; i++) ...[
          const SkeletonPill(width: double.infinity, height: 52),
          const SizedBox(height: AppSpace.md),
        ],
      ],
    );
  }
}
