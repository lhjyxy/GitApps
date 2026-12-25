// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 记录页：iOS 安装/续签记录（到期倒计时+一键续签）+ 更新检查。
/// iOS 读不到已装列表，不冒充已安装检测。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/install_collect.dart';
import '../engine/ios_records.dart' as iosr;
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/recognition_logic.dart';
import '../engine/state.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'link_open.dart';

typedef _GroupSpec = (
  String,
  List<InstalledApp>,
  Widget Function(BuildContext, InstalledApp),
);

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
  String? _installingPendingPackage;

  /// 一键更新进行中的包名集：防连点重复下载/重复拉起安装。
  final Set<String> _updatingPackages = {};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 下拉刷新：重读已装列表 + 重查更新，防重复触发。
  Future<void> _refresh() async {
    if (_refreshing) return;
    // 必须 setState：否则刷新指示只靠 state 通知偶然重建，
    // 结束时也可能一直显示刷新中（假状态）。
    setState(() => _refreshing = true);
    try {
      await state.refreshInstalled();
      if (!state.checkingUpdates) await state.checkAllUpdates();
      if (mounted && state.updateError != null) {
        showBanner(context, state.updateError!, error: true);
      }
    } catch (e) {
      if (mounted) {
        showBanner(context, tr('刷新失败：$e', 'Refresh failed: $e'), error: true);
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureLoaded());
  }

  Future<void> _ensureLoaded() async {
    try {
      if (!widget.state.installedLoaded) {
        await widget.state.refreshInstalled();
      }
      if (!mounted) return;
      if (!_autoChecked && widget.state.settings.autoCheckUpdates) {
        _autoChecked = true;
        await widget.state.checkAllUpdates();
      }
    } catch (_) {
      // 首次加载失败由列表空态/下拉刷新重试，不让未捕获异常冒泡；
      // 自动检查标记复位，下次进页还能再试，不假装已检查。
      _autoChecked = false;
    }
  }

  AppState get state => widget.state;

  Future<void> _oneTapUpdate(
    InstalledApp app,
    UpdateInfo info, {
    String line = 'auto',
  }) async {
    if (_updatingPackages.contains(app.packageName)) return;
    tapHaptic();
    final autoInstall = state.settings.autoInstall;
    // 清上一次的安装提示，防串到本次假报静默失败/包名不符。
    state.installNotice = null;
    setState(() => _updatingPackages.add(app.packageName));
    // 无 IPA 的 zip 更新走 alt 资产：只下载保存、不触发安装链，
    // 横幅文案与 IPA 更新分开，不假报已拉起安装。
    final asset = info.canOneTapUpdate
        ? ReleaseAsset(
            name: info.assetName,
            size: info.assetSize,
            url: info.assetUrl,
          )
        : ReleaseAsset(
            name: info.altAssetName,
            size: info.altAssetSize,
            url: info.altAssetUrl,
          );
    try {
      await state.downloadAsset(
        asset,
        repoFullName: info.fullName,
        tag: info.latestTag,
        packageName: app.packageName,
        line: line,
      );
      if (!mounted) return;
      showBanner(
        context,
        state.installNotice ??
            (!asset.isIpa
                ? tr(
                    '${app.label} zip 已下载，按该应用的方式安装/刷入即可',
                    '${app.label} ZIP downloaded; install/flash it the way this app requires',
                  )
                : autoInstall
                ? tr(
                    '${app.label} 下载完成，已按所选 iOS 方式处理',
                    '${app.label} The download is completed and has been pulled up/silently installed according to the installation method.',
                  )
                : tr(
                    '${app.label} 下载完成，手动安装即可',
                    '${app.label} Download completed, just install manually',
                  )),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      // 直连连接类失败且未启用镜像：给一键「镜像重试」（用户点按
      // 即明确同意走第三方镜像，不绕过镜像风险确认口径），
      // 不再只弹一句「可换镜像」让用户自己去设置里找。
      final canMirrorRetry =
          e.connectionFailure &&
          line == 'auto' &&
          !state.settings.mirrorEnabled;
      showBanner(
        context,
        e.message,
        error: true,
        actionLabel: canMirrorRetry ? tr('镜像重试', 'Retry via mirror') : null,
        onAction: canMirrorRetry
            ? () => _oneTapUpdate(app, info, line: 'mirror')
            : null,
      );
    } finally {
      if (mounted) {
        setState(() => _updatingPackages.remove(app.packageName));
      } else {
        _updatingPackages.remove(app.packageName);
      }
    }
  }

  /// 待确认副标题：候选仓库名为空时不拼「可能是 ，点按确认」假文案。
  String _pendingSubtitle(InstalledApp app) {
    final record = state.matches[app.packageName];
    if (record?.status == 'skipped') {
      return tr(
        '已跳过确认，点按手动选择关联',
        'Confirmation skipped, tap to select association manually',
      );
    }
    final fullName = record?.fullName ?? '';
    if (fullName.isEmpty) {
      return tr('还没识别到仓库，点按处理', 'No repository identified yet; tap to handle');
    }
    // 候选元信息辅助判断：星标/下载量/最新版有真实数据才拼，
    // 缺失不拼 0 冒充。
    final top = record?.candidates
        .where((c) => c.fullName == fullName)
        .firstOrNull;
    final meta = [
      if (top != null && top.stars > 0) '★ ${formatCount(top.stars)}',
      if (top != null && top.downloads > 0)
        tr(
          '下载 ${formatCount(top.downloads)}',
          '${formatCount(top.downloads)} downloads',
        ),
      if (top != null && top.latestTag.isNotEmpty)
        tr('最新 ${top.latestTag}', 'Latest ${top.latestTag}'),
    ].join(' · ');
    return tr(
      '可能是 $fullName${meta.isEmpty ? '' : ' · $meta'}，点按确认',
      'It may be $fullName${meta.isEmpty ? '' : ' · $meta'}; tap to confirm',
    );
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
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('待确认 / 已跳过', 'Pending confirmation / skipped')),
            centerTitle: true,
          ),
        ),
        body: ListView.separated(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          itemCount: pending.length,
          separatorBuilder: (_, _) => const Divider(height: 1, thickness: 1),
          itemBuilder: (context, index) {
            final app = pending[index];
            return FlatMenuItem(
              leading: AppIcon(packageName: app.packageName, size: 48),
              title: Text(
                app.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(_pendingSubtitle(app)),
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
    // 列表快照期间可能已被关联（详情页/手动关联竞态）：
    // 不再弹确认覆盖已有真关联。
    final linked = state.linkedFullName(app);
    if (linked != null) {
      if (mounted) {
        showBanner(context, tr('已关联 $linked', 'Already linked to $linked'));
      }
      return;
    }
    final record = state.matches[app.packageName];
    if (record == null || record.candidates.isEmpty) {
      // 空候选不走死路：给重新识别/手动关联/跳过出路。
      final action = await showFloatingDialog<String>(
        context: context,
        child: AlertDialog(
          title: tr(
            '${app.label} 还没识别到仓库',
            '${app.label} The repository has not been identified yet',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('取消', 'Cancel')),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: flatMenuRows([
              FlatMenuItem(
                leading: const GlyphIcon(Glyphs.search),
                title: Text(tr('搜索仓库关联', 'Search repository associations')),
                subtitle: Text(
                  tr(
                    '自动搜索「${app.label}」，点选即关联',
                    'Automatically searches "${app.label}"; tap to link',
                  ),
                ),
                onPressed: () => Navigator.of(context).pop('search'),
              ),
              FlatMenuItem(
                leading: const GlyphIcon(AppGlyphs.link),
                title: Text(
                  tr(
                    '粘贴仓库链接手动关联',
                    'Paste the repository link to manually associate',
                  ),
                ),
                onPressed: () => Navigator.of(context).pop('link'),
              ),
              FlatMenuItem(
                leading: const GlyphIcon(AppGlyphs.info),
                title: Text(tr('跳过确认', 'Skip confirmation')),
                subtitle: Text(
                  tr('之后仍可手动关联', 'You can still link manually later'),
                ),
                onPressed: () => Navigator.of(context).pop('skip'),
              ),
            ]),
          ),
        ),
      );
      if (!mounted) return;
      switch (action) {
        case 'search':
          await showSearchLinkSheet(context, state, app);
        case 'link':
          await showManualLinkDialog(context, state, app);
        case 'skip':
          state.skipMatch(app.packageName);
          if (mounted)
            showBanner(
              context,
              tr(
                '已跳过确认，之后可手动关联',
                'Confirmation has been skipped and can be associated manually later',
              ),
            );
      }
      return;
    }
    var wantSkip = false;
    var wantSearch = false;
    var wantLink = false;
    // 旧版本存下的候选可能没有下载量/版本字段：打开列表即
    // 后台补拉靠前候选，列表随状态通知刷新，不阻塞弹窗。
    unawaited(state.enrichMatchCandidates(app.packageName));
    final chosen = await showFloatingDialog<MatchCandidate>(
      context: context,
      child: AlertDialog(
        title: tr(
          '${app.label} 是哪个仓库？',
          '${app.label} Which repository is it?',
        ),
        actions: [
          TextButton(
            onPressed: () {
              wantSkip = true;
              Navigator.of(context).pop();
            },
            child: Text(tr('不确认', 'Not confirmed')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(tr('取消', 'Cancel')),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 补拉完成后字段原地刷新（星标/下载量/版本对比），
            // 不用关掉弹窗重开才看得到。
            ListenableBuilder(
              listenable: state,
              builder: (context, _) => _CandidateList(
                app: app,
                candidates:
                    state.matches[app.packageName]?.candidates ??
                    record.candidates,
                maxHeight: 340,
                onOpen: (fullName) => _openDetail(fullName, app.packageName),
                autoTranslate:
                    state.settings.autoTranslate &&
                    state.settings.autoTranslateCards &&
                    state.settings.tabBarTranslate,
              ),
            ),
            const Divider(height: 1, thickness: 1),
            // 待确认同样给搜索关联/粘贴链接出路：候选都不对时
            // 不用先跳过再去未识别里找入口。无背景、只分割线。
            FlatMenuItem(
              leading: const GlyphIcon(Glyphs.search),
              title: Text(tr('搜索仓库关联', 'Search repository associations')),
              subtitle: Text(
                tr(
                  '候选都不对时，自动搜索「${app.label}」点选关联',
                  'If none of the candidates match, automatically search "${app.label}" and tap to link',
                ),
              ),
              onPressed: () {
                wantSearch = true;
                Navigator.of(context).pop();
              },
            ),
            const Divider(height: 1, thickness: 1),
            FlatMenuItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(
                tr(
                  '粘贴仓库链接手动关联',
                  'Paste the repository link to manually associate',
                ),
              ),
              onPressed: () {
                wantLink = true;
                Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (wantSearch) {
      await showSearchLinkSheet(
        context,
        state,
        app,
        candidates: record.candidates,
      );
      return;
    }
    if (wantLink) {
      await showManualLinkDialog(context, state, app);
      return;
    }
    if (wantSkip) {
      state.skipMatch(app.packageName);
      if (mounted)
        showBanner(
          context,
          tr(
            '已跳过确认，之后可手动关联',
            'Confirmation has been skipped and can be associated manually later',
          ),
        );
      return;
    }
    if (chosen != null) {
      state.confirmMatch(app.packageName, chosen);
      if (mounted)
        showBanner(
          context,
          tr('已关联 ${chosen.fullName}', 'Linked ${chosen.fullName}'),
        );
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
      showBanner(
        context,
        tr('仓库名不完整：$fullName', 'Incomplete repository name: $fullName'),
        error: true,
      );
      return;
    }
    pushPage(
      context,
      () => DetailPage(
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
        final zipUpdatable = <InstalledApp>[];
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

        // 顶部状态计数走未过滤全量：搜索筛选不能把「有更新/
        // 待确认」筛没后假报「都是最新」。
        var allUpdatable = 0;
        var allZipUpdatable = 0;
        var linkedCount = 0;
        final allPendingApps = <InstalledApp>[];
        for (final app in state.installedApps) {
          final info = state.updateCache[app.packageName];
          final isPending =
              state.matches[app.packageName]?.status == 'pending' ||
              state.matches[app.packageName]?.status == 'skipped';
          if (state.linkedFullName(app) != null) linkedCount++;
          // 无 IPA 资产的 zip 更新不计入更新提示计数。
          if (info != null && info.hasIpaUpdate) allUpdatable++;
          if (info != null && info.hasNonIpaUpdate) allZipUpdatable++;
          if (isPending && state.linkedFullName(app) == null) {
            allPendingApps.add(app);
          }
          if (!matchesQuery(app)) continue;
          if (info != null && info.hasIpaUpdate) {
            updatable.add(app);
          } else if (info != null && info.hasNonIpaUpdate) {
            zipUpdatable.add(app);
          } else if (state.linkedFullName(app) != null) {
            recognized.add(app);
          } else if (isPending) {
            pending.add(app);
          } else {
            unknown.add(app);
          }
        }
        final total =
            updatable.length +
            zipUpdatable.length +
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
          label: tr('下拉刷新', 'Pull to refresh'),
          refreshingLabel: tr('刷新中', 'Refreshing'),
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: _lazySliver(
            context,
            updatable,
            zipUpdatable,
            pending,
            recognized,
            unknown,
            total,
            allUpdatable: allUpdatable,
            allZipUpdatable: allZipUpdatable,
            allPendingApps: allPendingApps,
            linkedCount: linkedCount,
          ),
        );
      },
    );
  }

  /// 懒构建 + 分组收缩：库内 SliverCollapsibleGroups 真接法，
  /// 分组标题可点收缩/展开（计数在标题、箭头指示），收缩状态
  /// 会话内记住（库内 toggled 集）；条目按需构建，状态通知
  /// 不再整表重建所有行。zip 更新（无 IPA 资产）单独一栏紧跟
  /// 可更新下方、默认收缩，没有这类应用时整栏不显示；其余
  /// 分组默认展开。initiallyExpanded 是整组开关，故按段拆
  /// 三个 SliverCollapsibleGroups（段 key 稳定，展开状态不串）。
  Widget _lazySliver(
    BuildContext context,
    List<InstalledApp> updatable,
    List<InstalledApp> zipUpdatable,
    List<InstalledApp> pending,
    List<InstalledApp> recognized,
    List<InstalledApp> unknown,
    int total, {
    required int allUpdatable,
    required int allZipUpdatable,
    required List<InstalledApp> allPendingApps,
    required int linkedCount,
  }) {
    Widget segment(String id, bool expanded, List<_GroupSpec> specs) {
      final groups = specs.where((g) => g.$2.isNotEmpty).toList();
      if (groups.isEmpty) return const SliverToBoxAdapter(child: SizedBox());
      return SliverCollapsibleGroups(
        key: ValueKey('installed-groups-$id'),
        initiallyExpanded: expanded,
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
      );
    }

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: _topBar(
            context,
            allUpdatable,
            allZipUpdatable,
            allPendingApps,
            linkedCount,
          ),
        ),
        SliverToBoxAdapter(child: _iosRecordsSection(context)),
        if (total == 0 && state.iosRecords.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 48),
              child: EmptyState(
                glyph: Glyphs.search,
                title: _query.isEmpty
                    ? tr('暂无安装记录', 'No install records yet')
                    : tr(
                        '没有匹配「$_query」的应用',
                        'There are no applications matching "$_query"',
                      ),
                subtitle: _query.isEmpty
                    ? tr(
                        '从发现或搜索下载 iOS 安装包并安装后，这里会显示到期与续签入口',
                        'Install an iOS package from Discover or Search and expiry/renewal will appear here',
                      )
                    : tr(
                        '按应用名、包名或关联仓库名搜索',
                        'Search by application name, package name or associated repository name',
                      ),
              ),
            ),
          ),
        segment('ipa', true, [
          (tr('可更新', 'Updates available'), updatable, _updatableRow),
        ]),
        segment('zip', false, [
          (
            tr('zip 更新（无 IPA 资产）', 'ZIP updates (no IPA asset)'),
            zipUpdatable,
            _zipUpdatableRow,
          ),
        ]),
        segment('rest', true, [
          (tr('待确认', 'To confirm'), pending, _pendingRow),
          (tr('已识别', 'Identified'), recognized, _recognizedRow),
          (tr('未识别', 'Unidentified'), unknown, _unknownRow),
        ]),
        SliverToBoxAdapter(child: _recognitionFooter(context)),
      ],
    );
  }

  /// iOS 安装/续签记录区：到期倒计时 + 一键续签 + 滑动删除记录
  /// （删记录不卸载应用，iOS 不允许应用卸载其他应用）。
  Widget _iosRecordsSection(BuildContext context) {
    final records = iosr.sortedByUrgency(state.iosRecords.values.toList());
    if (records.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Text(
          tr(
            '暂无安装记录。从发现/搜索下载 iOS 安装包并安装后，这里会显示签名到期与续签入口。',
            'No install records yet. Install an iOS package and signing expiry will show here.',
          ),
          style: AppTextStyle.footnote.of(context),
        ),
      );
    }
    final now = DateTime.now();
    String expiryLabel(iosr.IosInstallRecord r) => switch (r.statusAt(now)) {
      iosr.RecordExpiryStatus.permanent => tr('永久有效', 'Permanent'),
      iosr.RecordExpiryStatus.expired => tr(
        '已过期，图标可能还在但打不开，请续签',
        'Expired; renew to reopen',
      ),
      iosr.RecordExpiryStatus.expiringSoon => tr(
        '签名 ${r.daysRemainingAt(now)} 天后到期',
        'Signing expires in ${r.daysRemainingAt(now)} days',
      ),
      iosr.RecordExpiryStatus.ok => tr(
        '签名 ${r.daysRemainingAt(now)} 天后到期',
        'Signing expires in ${r.daysRemainingAt(now)} days',
      ),
      iosr.RecordExpiryStatus.unknown => tr(
        '到期时间未知（外部工具安装）',
        'Expiry unknown (external tool)',
      ),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('安装/续签记录', 'Install / renewal records'),
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: 8),
          for (final r in records)
            Dismissible(
              key: ValueKey('ios-record-${r.bundleId}'),
              direction: DismissDirection.endToStart,
              background: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 16),
                child: Text(tr('删除记录', 'Delete record')),
              ),
              onDismissed: (_) {
                state.iosRecords.remove(r.bundleId);
                state.saveIosRecordsPublic();
                setState(() {});
              },
              child: DecorationListItem(
                title: Text(
                  r.repoFullName.isEmpty ? r.bundleId : r.repoFullName,
                ),
                subtitle: Text(
                  '${r.version} · ${r.method.label} · ${expiryLabel(r)}',
                ),
                trailing: r.isPermanent
                    ? null
                    : TextButton(
                        onPressed: () async {
                          try {
                            await state.refreshIosRecord(r);
                            if (context.mounted) {
                              showBanner(context, tr('续签完成', 'Renewed'));
                            }
                          } catch (e) {
                            if (context.mounted) {
                              showBanner(context, '$e', error: true);
                            }
                          }
                          if (mounted) setState(() {});
                        },
                        child: Text(tr('续签', 'Renew')),
                      ),
              ),
            ),
        ],
      ),
    );
  }

  /// 顶部：搜索 + 可更新状态 + 检查更新（识别区垫底，见 _recognitionFooter）。
  Widget _topBar(
    BuildContext context,
    int updateCount,
    int zipUpdateCount,
    List<InstalledApp> pending,
    int linkedCount,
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
                child: GlassSurface(
                  radius: 22,
                  padding: const EdgeInsets.all(16),
                  color: scheme.surfaceContainerHighest,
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
                            tr('正在下载', 'Downloading'),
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
            hintText: tr(
              '搜索应用名、包名或仓库名',
              'Search application name, package name or repository name',
            ),
            onChanged: (value) => setState(() => _query = value.trim()),
          ),
          const SizedBox(height: 14),
          GlassSurface(
            radius: 22,
            padding: const EdgeInsets.all(16),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                scheme.primary.withValues(alpha: 0.20),
                scheme.surfaceContainerHighest,
              ],
            ),
            child: Row(
              children: [
                GlassSurface(
                  width: 52,
                  height: 52,
                  radius: 999,
                  color: scheme.primary.withValues(alpha: 0.16),
                  tint: scheme.primary.withValues(alpha: 0.16),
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
                        // 未检查/检查中/检查失败/无关联时都不假报最新。
                        state.checkingUpdates
                            ? tr('正在检查更新…', 'Checking for updates…')
                            : updateCount > 0
                            ? tr(
                                '$updateCount 个应用有新版',
                                '$updateCount apps have new versions',
                              )
                            : state.updateError != null
                            ? tr('更新检查未完成', 'Update check did not finish')
                            : linkedCount == 0
                            ? tr('尚无已关联应用', 'No linked apps yet')
                            : zipUpdateCount > 0
                            // zip 更新不作更新提示，但也不假报都是最新。
                            ? tr(
                                '已关联应用无 IPA 更新',
                                'No IPA updates for linked apps',
                              )
                            : tr('已关联应用都是最新', 'Linked apps are all up to date'),
                        style: AppTextStyle.title3.of(context),
                      ),
                      Text(
                        pending.isNotEmpty
                            ? tr(
                                '还有 ${pending.length} 个待确认关联',
                                'There are ${pending.length} links to be confirmed',
                              )
                            : tr(
                                '已关联应用会自动检查更新',
                                'Linked apps will automatically check for updates',
                              ),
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
          if (state.pendingInstalls.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 8),
              child: Text(
                tr(
                  '${state.pendingInstalls.length} 个已下载安装包待处理；完成安装后可在记录中查看到期与续签',
                  '${state.pendingInstalls.length} applications need to be confirmed for installation. After installation, they will be automatically included in the library and the records below will be deleted.',
                ),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            // 待确认安装包逐条列在下面：仓库/安装包名/版本一目了然，
            // 点按进仓库详情，右侧「安装」用本地包按设置方式直接安装；
            // 装好确认后记录自动删除（_confirmPendingInstalls），
            // 取消安装的可点垃圾桶手动移除记录（不卸载应用、不删已下载包）。
            generateSection(
              items: [
                for (final pending in _sortedPendingInstalls())
                  _pendingInstallRow(context, pending),
              ],
            ),
          ],
          if (state.updateError != null)
            Text(
              state.updateError ?? '',
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          if (pending.isNotEmpty) ...[
            const SizedBox(height: 10),
            AppTonalButton(
              label: tr(
                '${pending.length} 个待确认/已跳过，点此处理',
                '${pending.length} To be confirmed/skipped, click here to process',
              ),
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
                    if (linkedCount == 0) {
                      showBanner(
                        context,
                        tr(
                          '尚无已关联应用，先关联仓库再检查更新',
                          'No linked apps yet; link a repository first',
                        ),
                        error: true,
                      );
                      return;
                    }
                    await state.checkAllUpdates();
                    if (context.mounted) {
                      final err = state.updateError;
                      showBanner(
                        context,
                        err ?? tr('更新检查完成', 'Update check completed'),
                        error: err != null,
                      );
                    }
                  },
            child: Text(
              state.checkingUpdates
                  ? tr('检查中…', 'Checking…')
                  : tr('检查更新', 'Check for updates'),
            ),
          ),
        ],
      ),
    );
  }

  /// 待确认安装按发起时间倒序（最近的在最上面）。
  List<PendingInstall> _sortedPendingInstalls() =>
      state.pendingInstalls.values.toList()
        ..sort((a, b) => b.time.compareTo(a.time));

  /// 未安装包旁置「安装」：直接用本地已下载包按设置安装方式安装，
  /// 不重新下载；装好确认后记录自动删除（静默安装立即确认，
  /// 系统/第三方安装器回前台确认），失败如实提示并保留记录可重试。
  Future<void> _installPending(PendingInstall pending) async {
    if (_installingPendingPackage != null) return;
    tapHaptic();
    setState(() => _installingPendingPackage = pending.packageName);
    try {
      await state.installPendingInstall(pending);
      if (!mounted) return;
      showBanner(
        context,
        state.pendingInstalls.containsKey(pending.packageName)
            ? tr(
                '已按所选方式处理安装；包与记录已保留，可重试或改其他方式',
                'Install handled with the selected method; package and record kept for retry.',
              )
            : tr('安装处理完成，记录已更新', 'Install handling complete; records updated.'),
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
      if (mounted) setState(() => _installingPendingPackage = null);
    }
  }

  Widget _pendingInstallRow(BuildContext context, PendingInstall pending) {
    final scheme = context.colorScheme;
    final version = pending.ipaVersionName.isNotEmpty
        ? pending.ipaVersionName
        : pending.tag;
    final title = pending.assetName.isNotEmpty
        ? pending.assetName
        : pending.fullName;
    return DecorationListItem(
      leading: AppIcon(packageName: pending.packageName, size: 48),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${pending.fullName}'
                '${version.isNotEmpty ? ' · $version' : ''}\n' +
            tr(
              '${pending.packageName} · 已下载，点安装按所选 iOS 方式处理',
              '${pending.packageName} · To be confirmed for installation, it will be automatically deleted after installation.',
            ),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppTonalButton(
            label: _installingPendingPackage == pending.packageName
                ? tr('安装中…', 'Installing…')
                : tr('安装', 'Install'),
            glyph: AppGlyphs.download,
            onPressed: _installingPendingPackage == null
                ? () => _installPending(pending)
                : null,
          ),
          IconButton(
            onPressed: _installingPendingPackage == null
                ? () {
                    state.removePendingInstall(pending.packageName);
                    showBanner(
                      context,
                      tr(
                        '已移除待确认记录（未卸载应用）',
                        'The pending confirmation record has been removed (the app has not been uninstalled)',
                      ),
                    );
                  }
                : null,
            icon: const GlyphIcon(AppGlyphs.trash, size: 18),
            tooltip: tr('移除待确认记录', 'Remove records pending confirmation'),
          ),
        ],
      ),
      onPressed: () => _openDetail(pending.fullName, pending.packageName),
    );
  }

  /// 底部说明：iOS 读不到已装列表，记录只来自 GitApps 发起的安装。
  Widget _recognitionFooter(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 28, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('关于记录', 'About records'),
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: 6),
          Text(
            tr(
              'iOS 不允许应用读取已装应用列表，GitApps 不会冒充检测已装状态。记录来自本应用发起的下载与安装；用外部工具安装的应用可通过搜索仓库或粘贴链接手动关联，到期时间可能未知。',
              'iOS does not let apps read the installed-app list, so GitApps does not pretend to detect installed state. Records come from installs started here; externally installed apps can be linked manually and may have unknown expiry.',
            ),
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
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
              ? AppTonalButton(
                  label: _updatingPackages.contains(app.packageName)
                      ? tr('更新中…', 'Updating…')
                      : tr('更新', 'Update'),
                  glyph: AppGlyphs.update,
                  onPressed: _updatingPackages.contains(app.packageName)
                      ? null
                      : () => _oneTapUpdate(app, info),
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

  /// zip 更新行：无 IPA 资产不作更新提示，只在此栏列出；
  /// 有 zip 资产给「下载」按钮（只下载保存、按该应用方式
  /// 安装/刷入），没有 zip 资产如实显示挑包原因，点按进详情。
  Widget _zipUpdatableRow(BuildContext context, InstalledApp app) {
    final info = state.updateCache[app.packageName];
    if (info == null) return _recognizedRow(context, app);
    final scheme = context.colorScheme;
    final assetLine = info.altAssetName.isNotEmpty
        ? '${info.altAssetName} · ${formatBytes(info.altAssetSize)}'
        : info.pickReason;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecorationListItem(
          leading: AppIcon(packageName: app.packageName, size: 48),
          title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            '${app.versionName} → ${info.latestTag}\n$assetLine',
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          trailing: info.canDownloadAlt
              ? AppTonalButton(
                  label: _updatingPackages.contains(app.packageName)
                      ? tr('下载中…', 'Downloading…')
                      : tr('下载', 'Download'),
                  glyph: AppGlyphs.download,
                  onPressed: _updatingPackages.contains(app.packageName)
                      ? null
                      : () => _oneTapUpdate(app, info),
                )
              : const GlyphIcon(Glyphs.chevronForward, size: 16),
          onPressed: () => _openDetail(info.fullName),
        ),
        DownloadProgressBar(
          state: state,
          fileName: info.altAssetName,
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
        ),
      ],
    );
  }

  Widget _pendingRow(BuildContext context, InstalledApp app) {
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(packageName: app.packageName, size: 48),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        _pendingSubtitle(app),
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: const GlyphIcon(Glyphs.chevronForward, size: 16),
      onPressed: () => _confirmDialog(app),
    );
  }

  Widget _recognizedRow(BuildContext context, InstalledApp app) {
    // 未关联不拿包名冒充仓库名。
    final fullName =
        state.linkedFullName(app) ?? tr('未关联仓库', 'No linked repository');
    final info = state.updateCache[app.packageName];
    final scheme = context.colorScheme;
    final status = switch (info?.verdict) {
      VersionVerdict.newer when info!.hasNonIpaUpdate => tr(
        '有新版 ${info.latestTag}，无 IPA 资产（已装 ${app.versionName}）',
        'New version ${info.latestTag} has no IPA asset (installed ${app.versionName})',
      ),
      VersionVerdict.newer => tr(
        '有新版 ${info!.latestTag}（已装 ${app.versionName}）',
        'Update ${info.latestTag} available (installed ${app.versionName})',
      ),
      VersionVerdict.upToDate => tr(
        '已是最新 ${app.versionName}',
        'Already the latest ${app.versionName}',
      ),
      VersionVerdict.unknown => tr(
        '版本待确认（已装 ${app.versionName}）',
        'Version to be confirmed (already installed ${app.versionName})',
      ),
      _ => tr(
        '已装 ${app.versionName}，尚未检查更新',
        'Installed ${app.versionName}; update not checked yet',
      ),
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
        tooltip: tr('解除关联', 'Disassociate'),
      ),
      onPressed: state.linkedFullName(app) == null
          ? () => _unknownDialog(app)
          : () => _openDetail(fullName),
    );
  }

  Widget _unknownRow(BuildContext context, InstalledApp app) {
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(packageName: app.packageName, size: 48),
      title: Text(app.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${app.packageName}\n${app.versionName}',
        maxLines: 2,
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
            child: Text(tr('取消', 'Cancel')),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecorationListItem(
              leading: const GlyphIcon(Glyphs.search),
              title: Text(tr('搜索仓库关联', 'Search repository associations')),
              subtitle: Text(
                tr(
                  '自动搜索「${app.label}」，点选即关联',
                  'Automatically searches "${app.label}"; tap to link',
                ),
              ),
              onPressed: () => Navigator.of(context).pop('search'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.link),
              title: Text(
                tr(
                  '粘贴仓库链接手动关联',
                  'Paste the repository link to manually associate',
                ),
              ),
              subtitle: Text(
                tr(
                  '关联后可自动检查更新、一键更新',
                  'After association, you can automatically check for updates and update with one click.',
                ),
              ),
              onPressed: () => Navigator.of(context).pop('link'),
            ),
            DecorationListItem(
              leading: const GlyphIcon(AppGlyphs.play),
              title: Text(tr('打开应用', 'Open app')),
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
      final ok = await PlatformBridge.instance.openApp(app.packageName);
      if (!ok && mounted) {
        showBanner(
          context,
          tr(
            '打开失败，应用可能没有启动入口',
            'Failed to open; the app may have no launcher entry',
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _unlinkDialog(InstalledApp app) async {
    final ok = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: tr(
          '解除 ${app.label} 的仓库关联？',
          'Unlink the repository of ${app.label}?',
        ),
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('解除', 'Lift')),
          ),
        ],
        child: Text(
          tr(
            '解除后不再自动认回，手动「重新识别」才会再试。',
            'After being released, it will no longer be recognized automatically. You will have to manually "re-recognize" it before trying again.',
          ),
        ),
      ),
    );
    if (ok == true) {
      state.unlinkMatch(app.packageName);
      if (mounted) showBanner(context, tr('已解除关联', 'Disassociated'));
    }
  }
}

/// 识别候选列表：全量可滚 + 库内可见滚动条；右侧跳转按钮触控区 56、
/// 图标放大并靠右，文字左移扩宽；行点确认与按钮防误触分离不变。
class _CandidateList extends StatefulWidget {
  const _CandidateList({
    required this.app,
    required this.candidates,
    required this.onOpen,
    this.autoTranslate = true,
    this.maxHeight = 420,
  });

  /// 待关联的已装应用（版本对比的当前版本来源）。
  final InstalledApp app;
  final List<MatchCandidate> candidates;
  final ValueChanged<String> onOpen;
  final bool autoTranslate;
  final double maxHeight;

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

  /// 置信度/星标/下载量行：有真实数据才显示对应项，
  /// 缺失（0）不拼假零。置信度报候选来源分（后端/搜索），
  /// 不叠本地加权虚报到 100%；强证据另在版本行说明。
  String _metaLine(MatchCandidate candidate) {
    final confidence = (candidate.confidence * 100).round();
    return [
      tr('置信度 $confidence%', 'Confidence $confidence%'),
      if (candidate.stars > 0) '★ ${formatCount(candidate.stars)}',
      if (candidate.downloads > 0)
        tr(
          '下载 ${formatCount(candidate.downloads)}',
          '${formatCount(candidate.downloads)} downloads',
        ),
    ].join(' · ');
  }

  /// 当前已装版本与候选最新/历史版本对比行；候选没有版本
  /// 数据（补拉失败/无 Release）返回空不展示，不编造。
  String _versionLine(MatchCandidate candidate) {
    final current = widget.app.versionName.trim();
    final latest = candidate.latestTag.trim();
    final history = candidate.historyTags;
    if (latest.isEmpty && history.isEmpty) return '';
    final hasCurrent = candidateHasInstalledVersion(widget.app, candidate);
    final sameAsLatest =
        current.isNotEmpty && versionsNormalizedEqual(current, latest);
    final parts = <String>[
      if (current.isNotEmpty) tr('当前 $current', 'Current $current'),
      if (latest.isNotEmpty) tr('最新 $latest', 'Latest $latest'),
      if (latest.isEmpty && history.isNotEmpty)
        tr(
          '历史 ${history.take(3).join('、')}',
          'History ${history.take(3).join(', ')}',
        ),
      if (sameAsLatest)
        tr('与当前版本相同', 'Same as current version')
      else if (hasCurrent)
        tr('历史含当前版本', 'History includes current version'),
      if (hasVersionNameStrongEvidence(widget.app, candidate))
        tr('版本与下载名称均相同', 'Version and download name both match'),
    ];
    return parts.join(' · ');
  }

  /// 描述/置信度星标下载量/版本对比分行独立限行：描述再长
  /// 也顶不掉元信息行（此前合拼 maxLines 3 会把星标挤出省略）。
  Widget _subtitle(MatchCandidate candidate) {
    final versionLine = _versionLine(candidate);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (candidate.description.isNotEmpty)
          AutoTranslatedText(
            text: candidate.description,
            enabled: widget.autoTranslate,
            maxLines: 2,
          ),
        Text(
          _metaLine(candidate),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        if (versionLine.isNotEmpty)
          Text(
            versionLine,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final candidates = widget.candidates;
    // 二级菜单样式（lhj 定版）：无背景、只分割线；
    // 整行触控确认，跳转按钮防误触分离。
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      child: Scrollbar(
        controller: _controller,
        thumbVisibility: candidates.length > 3,
        child: SingleChildScrollView(
          controller: _controller,
          padding: const EdgeInsets.only(right: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: flatMenuRows([
              for (final candidate in candidates)
                FlatMenuItem(
                  // 候选行前图标：仓库作者头像（虚线框与应用图标区分），
                  // 加载骨架+淡入，失败占位不空白。
                  leading: Avatar(
                    url: 'https://github.com/${candidate.owner}.png?size=88',
                    size: 44,
                  ),
                  title: Text(candidate.fullName),
                  subtitle: _subtitle(candidate),
                  trailing: SizedBox(
                    width: 56,
                    height: 56,
                    child: IconButton(
                      onPressed: () => widget.onOpen(candidate.fullName),
                      icon: const GlyphIcon(AppGlyphs.external, size: 26),
                      iconSize: 26,
                      padding: EdgeInsets.zero,
                      tooltip: tr('打开原仓库', 'Open the original repository'),
                    ),
                  ),
                  onPressed: () => Navigator.of(context).pop(candidate),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
