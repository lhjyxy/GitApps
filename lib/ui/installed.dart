// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 应用库：自动识别分组（可更新/zip 更新/已识别/待确认/未识别）+ 一键更新。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/hidden_apps.dart';
import '../engine/install_collect.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/recognition_logic.dart';
import '../engine/share_text.dart';
import '../engine/state.dart';
import '../engine/update_logic.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'link_open.dart';
import 'settings_about.dart' show SettingsPage;

typedef _GroupSpec = (
  String,
  List<InstalledApp>,
  Widget Function(BuildContext, InstalledApp),
);

/// 一键更新总大小汇总（纯逻辑可单测）：只累加已知
/// （>0）资产大小，未知单独计数，不拿 0 冒充总量。
@visibleForTesting
({int knownBytes, int unknownCount}) updateAllSizeSummary(
  Iterable<int> assetSizes,
) {
  var knownBytes = 0;
  var unknownCount = 0;
  for (final size in assetSizes) {
    if (size > 0) {
      knownBytes += size;
    } else {
      unknownCount++;
    }
  }
  return (knownBytes: knownBytes, unknownCount: unknownCount);
}

/// 一键更新按钮文案（纯逻辑可单测）：全已知写「共 X」；
/// 有未知且有已知写「至少 X」；全未知明说大小未知。
@visibleForTesting
String updateAllButtonLabel({
  required int count,
  required int knownBytes,
  required int unknownCount,
}) {
  if (unknownCount > 0) {
    return knownBytes > 0
        ? tr(
            '一键更新全部（$count 个，至少 ${formatBytes(knownBytes)}）',
            'Update all ($count, at least ${formatBytes(knownBytes)})',
          )
        : tr('一键更新全部（$count 个，大小未知）', 'Update all ($count, size unknown)');
  }
  return knownBytes > 0
      ? tr(
          '一键更新全部（$count 个，共 ${formatBytes(knownBytes)}）',
          'Update all ($count, ${formatBytes(knownBytes)} total)',
        )
      : tr('一键更新全部（$count 个）', 'Update all ($count)');
}

class InstalledPage extends StatefulWidget {
  const InstalledPage({super.key, required this.state});

  final AppState state;

  @override
  State<InstalledPage> createState() => _InstalledPageState();
}

class _InstalledPageState extends State<InstalledPage> {
  // 横屏两页不联动（只有首页同时拖动）：左状态页与右列表页联动滚动。
  final _scrollGroup = LinkedScrollGroup();
  late final _scroll = _scrollGroup.addAndGet();
  late final _leftScroll = _scrollGroup.addAndGet();
  bool _autoChecked = false;
  bool _refreshing = false;
  String _query = '';
  String? _installingPendingPackage;
  bool _twoPane = false;
  String? _highlightPackage;
  Timer? _highlightTimer;
  final _rowKeys = <String, GlobalKey>{};
  bool _failuresExpanded = false;

  /// 一键更新进行中的包名集：防连点重复下载/重复拉起安装。
  final Set<String> _updatingPackages = {};
  bool _updatingAll = false;
  bool _cancelUpdateAll = false;

  @override
  void dispose() {
    _highlightTimer?.cancel();
    _scrollGroup.dispose();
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
        showBanner(
          context,
          tr('刷新失败：${friendlyError(e)}', 'Refresh failed: ${friendlyError(e)}'),
          error: true,
        );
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
    bool fromUpdateAll = false,
  }) async {
    if (_updatingPackages.contains(app.packageName)) return;
    tapHaptic();
    final autoInstall = state.settings.autoInstall;
    // 清上一次的安装提示，防串到本次假报静默失败/包名不符。
    state.installNotice = null;
    setState(() => _updatingPackages.add(app.packageName));
    // 无 APK 的 zip 更新走 alt 资产：只下载保存、不触发安装链，
    // 横幅文案与 APK 更新分开，不假报已拉起安装。
    final asset = info.canOneTapUpdate
        ? ReleaseAsset(
            name: info.assetName,
            size: info.assetSize,
            url: info.assetUrl,
            // 资产指纹一并带上：下载校验与旧包停装记
            // veto 都靠 digest/updated_at 认同一资产，
            // 丢了会弱化身份、同名新资产可能被误杀。
            digest: info.assetDigest,
            updatedAt: info.assetUpdatedAt,
          )
        : ReleaseAsset(
            name: info.altAssetName,
            size: info.altAssetSize,
            url: info.altAssetUrl,
          );
    try {
      final savedPath = await state.downloadAsset(
        asset,
        repoFullName: info.fullName,
        tag: info.latestTag,
        packageName: app.packageName,
        line: line,
        forUpdate: true,
      );
      if (!mounted) return;
      if (fromUpdateAll) {
        showBanner(
          context,
          tr('${app.label} 下载完成', '${app.label} download completed'),
        );
        return;
      }
      if (state.installNotice == null && (!asset.isApk || !autoInstall)) {
        await showDownloadSavedDialog(
          context,
          state: state,
          fileName: asset.name,
          path: savedPath,
          canInstall: asset.isApk,
        );
        return;
      }
      showBanner(
        context,
        state.installNotice ??
            (!asset.isApk
                ? tr(
                    '${app.label} zip 已下载，按该应用的方式安装/刷入即可',
                    '${app.label} ZIP downloaded; install/flash it the way this app requires',
                  )
                : autoInstall
                ? tr(
                    '${app.label} 下载完成，已按安装方式拉起/静默安装',
                    '${app.label} The download is completed and has been pulled up/silently installed according to the installation method.',
                  )
                : tr(
                    '${app.label} 下载完成，手动安装即可',
                    '${app.label} Download completed, just install manually',
                  )),
      );
    } on ApiException catch (e) {
      if (!mounted) return;
      // 一键取消：不弹失败横幅，取消横幅由一键取消统一提示。
      if (_cancelUpdateAll) return;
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

  /// 一键更新目标筛选（按钮计数/总大小与实际执行共用
  /// 同一份，防按钮写 N 个实际更新 M 个）：跳系统应用
  /// （按设置）、同包去重、隐藏不计、已关联且有 APK
  /// 更新才入选。
  List<(InstalledApp, UpdateInfo)> _updateAllTargets() {
    final targets = <(InstalledApp, UpdateInfo)>[];
    final seen = <String>{};
    for (final app in state.installedApps) {
      if (state.settings.skipSystemApps && app.isSystemApp) continue;
      if (!seen.add(app.packageName)) continue;
      final linked = state.linkedFullName(app) != null;
      if (isHiddenFromLibrary(
        app.packageName,
        manualHidden: state.settings.hiddenPackages,
        builtinEnabled: state.settings.hideBuiltinCommonApps,
        openHit: state.hasOpenRecognitionHit(app.packageName),
        linked: linked,
      )) {
        continue;
      }
      final info = state.updateCache[app.packageName];
      if (linked && info != null && info.hasApkUpdate) {
        targets.add((app, info));
      }
    }
    return targets;
  }

  /// 一键更新全部：全部入下载队列真并行（上限
  /// settings.parallelDownloads，超限排队），验签/安装
  /// 串行；失败项由单项横幅提示，不挡其它项。
  Future<void> _updateAll() async {
    if (_updatingAll) return;
    final targets = _updateAllTargets();
    if (targets.isEmpty) return;
    setState(() {
      _updatingAll = true;
      _cancelUpdateAll = false;
    });
    try {
      await Future.wait([
        for (final (app, info) in targets)
          _oneTapUpdate(app, info, fromUpdateAll: true),
      ]);
    } finally {
      _cancelUpdateAll = false;
      if (mounted) setState(() => _updatingAll = false);
    }
  }

  /// 名称显示：空名称兜底包名，长名称缩字/换行完整显示不省略。
  String _displayName(InstalledApp app) =>
      app.label.trim().isEmpty ? app.packageName : app.label;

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
      return isGithubPackageApp(app.packageName)
          ? tr(
              '包名含 github 段，点按确认关联\n${app.packageName} · ${displayVersion(app.versionName)}',
              'Package contains a github segment; tap to confirm\n${app.packageName} · ${displayVersion(app.versionName)}',
            )
          : tr(
              '还没识别到仓库，点按处理\n${app.packageName} · ${displayVersion(app.versionName)}',
              'No repository identified yet; tap to handle\n${app.packageName} · ${displayVersion(app.versionName)}',
            );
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
    final evidence = top == null
        ? const <String>[]
        : candidateEvidence(app, top);
    final why = evidence.isEmpty ? '' : '（${evidence.join('、')}）';
    return tr(
      '可能是 $fullName$why${meta.isEmpty ? '' : ' · $meta'}，点按确认\n${app.packageName} · ${displayVersion(app.versionName)}',
      'It may be $fullName${meta.isEmpty ? '' : ' · $meta'}; tap to confirm\n${app.packageName} · ${displayVersion(app.versionName)}',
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
              leading: AppIcon(
                packageName: app.packageName,
                size: AppListMetrics.leadingSlot,
              ),
              title: ShrinkingTitle(app.label),
              subtitle: Text(_pendingSubtitle(app)),
              trailing: const GlyphIcon(
                Glyphs.chevronForward,
                size: AppIconSize.sm,
              ),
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
                leading: const GlyphIcon(AppGlyphs.refresh),
                title: Text(tr('重新识别', 'Re-identify')),
                subtitle: Text(tr('重新匹配一次仓库', 'Match the repository again')),
                onPressed: () => Navigator.of(context).pop('recognize'),
              ),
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
                leading: const GlyphIcon(Glyphs.eyeOff),
                title: Text(tr('不开源，隐藏', 'Not open source, hide')),
                subtitle: Text(
                  tr(
                    '不在应用库显示，可在设置中恢复',
                    'Hidden from the library; restore in Settings',
                  ),
                ),
                onPressed: () => Navigator.of(context).pop('hide'),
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
        case 'recognize':
          if (!state.settings.appRecognition) {
            showBanner(
              context,
              tr(
                '应用识别已关闭，先打开应用库底部开关',
                'Automatic recognition is turned off, first turn on the switch at the bottom of the library',
              ),
              error: true,
            );
            return;
          }
          await state.recognizeInstalled(force: true);
          if (!mounted) return;
          if (state.recognizeError != null) {
            showBanner(context, state.recognizeError!, error: true);
            return;
          }
          await _confirmDialog(app);
        case 'search':
          await showSearchLinkSheet(context, state, app);
        case 'link':
          await showManualLinkDialog(context, state, app);
        case 'hide':
          state.updateSettings((st) {
            if (!st.hiddenPackages.contains(app.packageName)) {
              st.hiddenPackages = [...st.hiddenPackages, app.packageName];
            }
          });
          if (mounted) {
            showBanner(
              context,
              tr(
                '已隐藏 ${app.label}，可在设置中恢复',
                '${app.label} hidden; restore it in Settings',
              ),
            );
          }
        case 'skip':
          state.skipMatch(app.packageName);
          if (mounted) {
            showBanner(
              context,
              tr(
                '已跳过确认，之后可手动关联',
                'Confirmation has been skipped and can be associated manually later',
              ),
            );
          }
      }
      return;
    }
    var wantReRecognize = false;
    var wantSkip = false;
    var wantSearch = false;
    var wantLink = false;
    var wantHide = false;
    // 旧版本存下的候选可能没有下载量/版本字段：打开列表即
    // 后台补拉靠前候选，列表随状态通知刷新，不阻塞弹窗。
    unawaited(state.enrichMatchCandidates(app.packageName));
    final chosen = await showFloatingDialog<MatchCandidate>(
      context: context,
      child: AlertDialog(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          6,
          AppPageMetrics.horizontal,
          12,
        ),
        title: tr(
          '${app.label} 是哪个仓库？',
          '${app.label} Which repository is it?',
        ),
        actions: [
          TextButton(
            onPressed: () {
              wantReRecognize = true;
              Navigator.of(context).pop();
            },
            child: Text(tr('重新识别', 'Re-identify')),
          ),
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
              leading: const GlyphIcon(Glyphs.eyeOff),
              title: Text(tr('不开源，隐藏', 'Not open source, hide')),
              subtitle: Text(
                tr(
                  '不在应用库显示，可在设置中恢复',
                  'Hidden from the library; restore in Settings',
                ),
              ),
              onPressed: () {
                wantHide = true;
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
    if (wantHide) {
      state.updateSettings((st) {
        if (!st.hiddenPackages.contains(app.packageName)) {
          st.hiddenPackages = [...st.hiddenPackages, app.packageName];
        }
      });
      if (mounted) {
        showBanner(
          context,
          tr(
            '已隐藏 ${app.label}，可在设置中恢复',
            '${app.label} hidden; restore it in Settings',
          ),
        );
      }
      return;
    }
    if (wantSkip) {
      state.skipMatch(app.packageName);
      if (mounted) {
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
    if (wantReRecognize) {
      if (!state.settings.appRecognition) {
        showBanner(
          context,
          tr(
            '应用识别已关闭，先打开应用库底部开关',
            'Automatic recognition is turned off, first turn on the switch at the bottom of the library',
          ),
          error: true,
        );
        return;
      }
      await state.recognizeInstalled(force: true);
      if (!mounted) return;
      if (state.recognizeError != null) {
        showBanner(context, state.recognizeError!, error: true);
        return;
      }
      await _confirmDialog(app);
      return;
    }
    if (chosen != null) {
      state.confirmMatch(app.packageName, chosen);
      if (mounted) {
        showBanner(
          context,
          tr('已关联 ${chosen.fullName}', 'Linked ${chosen.fullName}'),
        );
      }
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
          // 视口裁在悬浮标题下方：滚动内容不钻到大标题下重叠
          // （截图「应用库」压「未识别 64」根因）。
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
        final seenPackages = <String>{};
        for (final app in state.installedApps) {
          // 不检测系统软件（默认开）：先过滤再去重，防同包
          // 系统版占位吞掉非系统版整条消失。
          if (state.settings.skipSystemApps && app.isSystemApp) continue;
          // 同包重复条目只显示一条（LSPosed 重复样本）。
          if (!seenPackages.add(app.packageName)) continue;
          // 隐藏应用各分区都不显示，计数/搜索同步不计。
          // 关联只查一次：旧版每应用查 6 次，检查中反复
          // 全页重建时是卡顿源之一。
          final linkedName = state.linkedFullName(app);
          final linked = linkedName != null;
          if (isHiddenFromLibrary(
            app.packageName,
            manualHidden: state.settings.hiddenPackages,
            builtinEnabled: state.settings.hideBuiltinCommonApps,
            // 判定顺序：开源库精确命中与已关联不被闭源屏蔽。
            openHit: state.hasOpenRecognitionHit(app.packageName),
            linked: linked,
          )) {
            continue;
          }
          final info = state.updateCache[app.packageName];
          // 包名含 github 段（官方除外）不进未识别，优先待确认。
          final isPending =
              state.matches[app.packageName]?.status == 'pending' ||
              state.matches[app.packageName]?.status == 'skipped' ||
              (!linked && isGithubPackageApp(app.packageName));
          if (linked) linkedCount++;
          if (linked && info != null && info.hasApkUpdate) allUpdatable++;
          if (linked && info != null && info.hasNonApkUpdate) {
            allZipUpdatable++;
          }
          if (isPending && !linked) {
            allPendingApps.add(app);
          }
          if (!matchesQuery(app)) continue;
          if (linked && info != null && info.hasApkUpdate) {
            updatable.add(app);
          } else if (linked && info != null && info.hasNonApkUpdate) {
            zipUpdatable.add(app);
          } else if (linked) {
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
        // AppBarClearance 把滚动视口裁在悬浮大标题下方，
        // 分区计数滚动时不再与标题文字重叠；顶部只留档位间距。
        // 横屏分两页、不联动（只有首页同时拖动）：左状态/
        // 搜索/更新操作与各种开关，右页只显示应用分组列表
        // 并上移一整块；竖屏保持单列原样。
        final size = MediaQuery.sizeOf(context);
        final twoPane = landscapeTwoPane(context);
        _twoPane = twoPane;
        final list = RefreshScrollView(
          controller: _scroll,
          padding: EdgeInsets.only(
            // 两页时右页上移整块：顶栏只在左页，右页只留小间距。
            top: twoPane ? 4 : context.contentTopPadding,
            bottom: 24 + context.bottomInset,
          ),
          semanticChildCount: total,
          label: tr('刷新', 'Refresh'),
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
            includeHeader: !twoPane,
            includeFooter: !twoPane,
          ),
        );
        if (!twoPane) return list; // 与主页统一顶部淡入：内容滚入淡入层下，不再裁视口
        // 不再整行 AppBarClearance 把右页一起压低：左页自留
        // 顶栏避让，右页列表上移一整块完整显示。
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              // 左页按屏宽收窄（旧固定 340 把右页挤到尾部
              // 更新/分享/隐藏三钮溢出裁切，真机横屏圈出）：
              // 右页至少留足行尾三钮与标题，平板封顶 340。
              width: (size.width * 0.36).clamp(260.0, 340.0),
              child: SingleChildScrollView(
                controller: _leftScroll,
                padding: EdgeInsets.only(
                  top: context.appBarInset + AppSpace.md,
                  bottom: 24 + context.bottomInset,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _localDbBanner(context),
                    _topBar(
                      context,
                      allUpdatable,
                      allZipUpdatable,
                      allPendingApps,
                      linkedCount,
                    ),
                    // 这边的各种开关移到另一边（左页）：应用识别
                    // 开关/重新识别不在右页列表底部。
                    _recognitionFooter(context),
                  ],
                ),
              ),
            ),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  /// 应用识别横幅：单开关默认开，本地识别已生效；
  /// 外发未同意时说明并提供同意入口，不再弹「开启」提示。
  Widget _localDbBanner(BuildContext context) {
    if (!state.settings.appRecognition ||
        state.settings.autoRecognizeConsent ||
        state.settings.localDbBannerDismissed) {
      return const SizedBox.shrink();
    }
    return DecorationListItem(
      leading: const GlyphIcon(AppGlyphs.compass),
      title: Text(tr('应用识别已开启（本地识别）', 'App recognition is on (local)')),
      subtitle: Text(
        tr(
          '正在本机按包名匹配已装应用，不外发清单。点此同意外发后端识别可认出更多；点右侧关闭不再提示。',
          'Matching installed apps by package name on-device; your list is not sent. Tap to consent to backend recognition for more matches; tap the close icon to stop showing this.',
        ),
      ),
      // 关闭图标视觉 22，热区补 48×48（批D），语义带 onTap。
      trailing: Semantics(
        button: true,
        label: tr('不再提示', 'Do not show again'),
        onTap: () =>
            state.updateSettings((s) => s.localDbBannerDismissed = true),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () =>
              state.updateSettings((s) => s.localDbBannerDismissed = true),
          child: const MinTouchTarget(
            child: GlyphIcon(Glyphs.close, size: AppIconSize.md),
          ),
        ),
      ),
      onPressed: () async {
        final consent = await ensureAutoRecognizeConsent(
          context,
          alreadyConsented: false,
        );
        if (!consent || !context.mounted) return;
        await state.setAppRecognition(true, consentGranted: true);
        if (context.mounted) {
          showBanner(context, tr('外发识别已开启', 'Backend recognition enabled'));
        }
      },
    );
  }

  /// 懒构建 + 分组收缩：库内 SliverCollapsibleGroups 真接法，
  /// 分组标题可点收缩/展开（计数在标题、箭头指示），收缩状态
  /// 会话内记住（库内 toggled 集）；条目按需构建，状态通知
  /// 不再整表重建所有行。zip 更新（无 APK 资产）单独一栏紧跟
  /// 可更新下方、默认收缩，没有这类应用时整栏不显示；其余
  /// 分组默认展开。initiallyExpanded 是整组开关，故按段拆
  /// 三个 SliverCollapsibleGroups（段 key 稳定，展开状态不串）。
  /// 应用库列表行卡（唯一实现）：玻璃卡+右键菜单+高亮，
  /// 主列表与检查失败展开共用同一套排版/操作，不另做一套
  /// （用户定版）。[horizontalPadding] 主列表贴页面边距，
  /// 展开区已在顶栏 padding 内传 0 防双倍边距。
  Widget _libraryRowCard(
    BuildContext context,
    InstalledApp app,
    Widget row, {
    double horizontalPadding = AppPageMetrics.horizontal,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontalPadding, 4, horizontalPadding, 4),
      child: SwipeRevealActions(
        // 右键菜单按包名绑定，列表增删/重排不串到别的行。
        key: ValueKey('installed-swipe-${app.packageName}'),
        actions: [
          // 忽略此版本进右键菜单（行面不再放链接），
          // 点选先二次弹窗确认再忽略。
          if (state.updateCache[app.packageName] case final info?
              when info.latestTag.isNotEmpty)
            SwipeRevealAction(
              label: tr('忽略此版本', 'Ignore version'),
              glyph: Glyphs.eyeOff,
              onPressed: () => _confirmIgnoreVersion(app, info),
            ),
          SwipeRevealAction(
            label: tr('更新规则', 'Update rule'),
            glyph: AppGlyphs.update,
            onPressed: () => _editUpdateRule(app),
          ),
          SwipeRevealAction(
            label: tr('分享', 'Share'),
            glyph: AppGlyphs.share,
            onPressed: () => _shareSheet(app),
          ),
          SwipeRevealAction(
            label: tr('隐藏', 'Hide'),
            glyph: Glyphs.eyeOff,
            danger: true,
            onPressed: () => _hideApp(app),
          ),
        ],
        // 每行独立卡：外层与内层 DecorationListItem 同
        // listGroup 圆角，位置按 startAndEnd 四角全圆。
        child: GlassSurface(
          radius: AppCorner.listGroup,
          color: app.packageName == _highlightPackage
              ? context.colorScheme.primaryContainer
              : context.colorScheme.surfaceContainer,
          child: ItemPositionProvider(
            position: ItemPosition.startAndEnd,
            child: row,
          ),
        ),
      ),
    );
  }

  /// 检查失败展开行：与应用库主列表同一行组件/排版/操作
  /// （有更新走可更新行、其余走已识别行，右键/点按/尾按钮
  /// 全同），卡内下方补失败原因一行。应用已卸载找不到时
  /// 退化为同款 DecorationListItem 显示名称+原因，不编造。
  Widget _failureRow(
    BuildContext context,
    ({String packageName, String label, String reason}) failure,
  ) {
    InstalledApp? app;
    for (final a in state.installedApps) {
      if (a.packageName == failure.packageName) app = a;
    }
    final scheme = context.colorScheme;
    final reasonLine = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        0,
        AppPageMetrics.horizontal,
        12,
      ),
      child: Text(
        tr('检查失败：${failure.reason}', 'Check failed: ${failure.reason}'),
        style: AppTextStyle.footnote.of(context).copyWith(color: scheme.error),
      ),
    );
    if (app == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: GlassSurface(
          radius: AppCorner.listGroup,
          color: scheme.surfaceContainer,
          child: ItemPositionProvider(
            position: ItemPosition.startAndEnd,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.info),
                  title: ShrinkingTitle(failure.label, maxWrapLines: 2),
                  subtitle: Text(failure.packageName),
                ),
                reasonLine,
              ],
            ),
          ),
        ),
      );
    }
    final info = state.updateCache[app.packageName];
    final row = info != null && info.verdict == VersionVerdict.newer
        ? _updatableRow(context, app)
        : _recognizedRow(context, app);
    return _libraryRowCard(
      context,
      app,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [row, reasonLine],
      ),
      horizontalPadding: 0,
    );
  }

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
    bool includeHeader = true,
    bool includeFooter = true,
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
          // 与发现页一致的卡片样式（旧列表行样式淘汰）：
          // 每行一张 prism 玻璃卡，间距统一。
          return KeyedSubtree(
            key: _rowKeys.putIfAbsent(app.packageName, GlobalKey.new),
            child: _libraryRowCard(
              context,
              app,
              groups[group].$3(context, app),
            ),
          );
        },
      );
    }

    return SliverMainAxisGroup(
      slivers: [
        if (includeHeader) ...[
          SliverToBoxAdapter(child: _localDbBanner(context)),
          SliverToBoxAdapter(
            child: _topBar(
              context,
              allUpdatable,
              allZipUpdatable,
              allPendingApps,
              linkedCount,
            ),
          ),
        ],
        if (total == 0)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 32),
              child: EmptyState(
                glyph: Glyphs.search,
                title: tr(
                  '没有匹配「$_query」的应用',
                  'There are no applications matching "$_query"',
                ),
                subtitle: tr(
                  '按应用名、包名或关联仓库名搜索',
                  'Search by application name, package name or associated repository name',
                ),
              ),
            ),
          ),
        segment('apk', true, [
          (tr('可更新', 'Updates available'), updatable, _updatableRow),
        ]),
        segment('zip', false, [
          (
            tr('zip 更新（无 APK 资产）', 'ZIP updates (no APK asset)'),
            zipUpdatable,
            _zipUpdatableRow,
          ),
        ]),
        segment('rest', true, [
          (tr('待确认', 'To confirm'), pending, _pendingRow),
          (tr('已识别', 'Identified'), recognized, _recognizedRow),
          (tr('未识别', 'Unidentified'), unknown, _unknownRow),
        ]),
        if (includeFooter) ...[
          SliverToBoxAdapter(child: _ignoredVersionsSection(context)),
          SliverToBoxAdapter(child: _recognitionFooter(context)),
        ],
      ],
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
    // 一键更新按钮与实际执行共用筛选，一次算清个数/大小。
    final updateTargets = _updateAllTargets();
    final updateSize = updateAllSizeSummary(
      updateTargets.map((t) => t.$2.assetSize),
    );
    // 提示行自带左右 12，须在外层 padding 之外，否则左线
    // 漂到 24 与搜索框/卡片不对齐。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SwipeHintText(),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppPageMetrics.horizontal,
            0,
            AppPageMetrics.horizontal,
            12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 下载失败/中断任务卡（62/208）：失败保留入口，
              // 可重试续传或关闭；杀进程恢复的任务也在这里。
              if (state.downloadTask != null &&
                  state.downloadTask!.status != 'running')
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: GlassSurface(
                    radius: AppCorner.lg,
                    padding: const EdgeInsets.all(12),
                    color: scheme.errorContainer,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            GlyphIcon(
                              AppGlyphs.download,
                              size: AppIconSize.md,
                              color: scheme.error,
                            ),
                            const SizedBox(width: AppSpace.sm),
                            Expanded(
                              child: Text(
                                state.downloadTask!.status == 'cancelled'
                                    ? tr('下载已取消', 'Download cancelled')
                                    : tr('下载未完成', 'Download incomplete'),
                                style: AppTextStyle.headline.of(context),
                              ),
                            ),
                            IconButton(
                              onPressed: () {
                                state.dismissDownloadTask();
                                setState(() {});
                              },
                              icon: const GlyphIcon(Glyphs.close),
                              tooltip: tr('关闭', 'Close'),
                            ),
                          ],
                        ),
                        Text(
                          state.downloadTask!.assetName,
                          softWrap: true,
                          style: AppTextStyle.footnote.of(context),
                        ),
                        if (state.downloadTask!.error.isNotEmpty) ...[
                          const SizedBox(height: AppSpace.xs),
                          Text(
                            state.downloadTask!.error,
                            softWrap: true,
                            style: AppTextStyle.footnote
                                .of(context)
                                .copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                        const SizedBox(height: AppSpace.sm),
                        AppTonalButton(
                          label: tr('重试下载（续传）', 'Retry download (resume)'),
                          glyph: AppGlyphs.download,
                          onPressed: () async {
                            tapHaptic();
                            try {
                              await state.retryDownloadTask();
                              if (!context.mounted) return;
                              showBanner(
                                context,
                                state.installNotice ??
                                    tr('下载完成', 'Download completed'),
                              );
                            } on ApiException catch (e) {
                              if (!context.mounted) return;
                              showBanner(context, e.message, error: true);
                            }
                            if (mounted) setState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              // 正在下载（并行全部列出 + 排队数；叶子监听
              // 全局进度触发重建，分槽进度各认自己那条）。
              ValueListenableBuilder<DownloadState>(
                valueListenable: state.download,
                builder: (context, download, _) {
                  final actives = state.activeDownloadStates;
                  if (actives.isEmpty && state.queuedDownloadCount == 0) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: GlassSurface(
                      radius: AppCorner.lg,
                      padding: const EdgeInsets.all(12),
                      color: scheme.surfaceContainerHighest,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              GlyphIcon(
                                AppGlyphs.download,
                                size: AppIconSize.md,
                                color: scheme.primary,
                              ),
                              const SizedBox(width: AppSpace.sm),
                              Text(
                                tr(
                                  '正在下载 ${actives.length} 个${state.queuedDownloadCount > 0 ? '，排队 ${state.queuedDownloadCount} 个' : ''}',
                                  'Downloading ${actives.length}${state.queuedDownloadCount > 0 ? ', ${state.queuedDownloadCount} queued' : ''}',
                                ),
                                style: AppTextStyle.headline.of(context),
                              ),
                            ],
                          ),
                          for (final active in actives) ...[
                            const SizedBox(height: AppSpace.sm),
                            Text(
                              active.fileName,
                              softWrap: true,
                              style: AppTextStyle.footnote.of(context),
                            ),
                            DownloadProgressBar(
                              state: state,
                              fileName: active.fileName,
                              repoFullName: active.repoFullName.isEmpty
                                  ? null
                                  : active.repoFullName,
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
              Row(
                children: [
                  Expanded(
                    child: SearchField(
                      hintText: tr(
                        '搜索应用名、包名或仓库名',
                        'Search application name, package name or repository name',
                      ),
                      onChanged: (value) =>
                          setState(() => _query = value.trim()),
                    ),
                  ),
                  const SizedBox(width: AppSpace.sm),
                  // 桌面显式刷新（重读已装+重查更新），不靠下拉。
                  IconButton(
                    onPressed: _refresh,
                    icon: const GlyphIcon(AppGlyphs.refresh),
                    tooltip: tr('刷新', 'Refresh'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.md),
              GlassSurface(
                radius: AppCorner.lg,
                padding: const EdgeInsets.all(12),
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
                      layer: GlassLayer.decorative,
                      width: 52,
                      height: 52,
                      radius: AppCorner.full,
                      color: scheme.primary.withValues(alpha: 0.16),
                      tint: scheme.primary.withValues(alpha: 0.16),
                      child: Center(
                        child: GlyphIcon(
                          AppGlyphs.update,
                          size: AppIconSize.lg,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // 进度单独监听：只重绘这一行文字，
                          // 不整页重建防检查中卡顿。
                          ValueListenableBuilder<(int, int)>(
                            valueListenable: state.updateCheckProgress,
                            builder: (context, progress, _) => Text(
                              // 未检查/检查中/检查失败/无关联时都不假报最新。
                              state.checkingUpdates
                                  ? tr(
                                      '正在检查更新 ${progress.$1}/${progress.$2}…',
                                      'Checking for updates ${progress.$1}/${progress.$2}…',
                                    )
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
                                      '已关联应用无 APK 更新',
                                      'No APK updates for linked apps',
                                    )
                                  : tr(
                                      '已关联应用都是最新',
                                      'Linked apps are all up to date',
                                    ),
                              style: AppTextStyle.title3.of(context),
                            ),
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
              if (updateTargets.isNotEmpty || _updatingAll) ...[
                const SizedBox(height: AppSpace.md),
                AppTonalButton(
                  label: _updatingAll
                      ? tr('一键取消', 'Cancel all')
                      : updateAllButtonLabel(
                          count: updateTargets.length,
                          knownBytes: updateSize.knownBytes,
                          unknownCount: updateSize.unknownCount,
                        ),
                  glyph: AppGlyphs.update,
                  onPressed: _updatingAll
                      ? () {
                          // 一键取消：停当前下载（安装包真删）且
                          // 不再继续下一个。
                          if (_cancelUpdateAll) return;
                          _cancelUpdateAll = true;
                          final stopped = state.cancelDownload();
                          showBanner(
                            context,
                            stopped
                                ? tr('已取消一键更新', 'Update all canceled')
                                : tr(
                                    '当前应用已在安装，装完后停止后续更新',
                                    'Current app is installing; remaining updates will stop after it',
                                  ),
                          );
                        }
                      : _updateAll,
                ),
              ],
              if (state.pendingInstalls.isNotEmpty) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 8),
                  child: Text(
                    tr(
                      '${state.pendingInstalls.length} 个应用待确认安装，装好后自动收录到应用库并删除下方记录',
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
                // 取消安装的右键删除手动移除记录（不卸载应用、不删已下载包）。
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
                const SizedBox(height: AppSpace.md),
                AppTonalButton(
                  label: tr(
                    '${pending.length} 个待确认/已跳过，点此处理',
                    '${pending.length} To be confirmed/skipped, click here to process',
                  ),
                  glyph: AppGlyphs.info,
                  onPressed: () => _processPending(pending),
                ),
              ],
              const SizedBox(height: AppSpace.md),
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
              if (state.updateCheckFailures.isNotEmpty) ...[
                const SizedBox(height: AppSpace.sm),
                // 不展开只显示「应用检查失败 N」；展开才详情+解决办法。
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.info),
                  title: Text(
                    tr(
                      '应用检查失败 ${state.updateCheckFailures.length}',
                      '${state.updateCheckFailures.length} app checks failed',
                    ),
                  ),
                  trailing: GlyphIcon(
                    _failuresExpanded
                        ? Glyphs.chevronDown
                        : Glyphs.chevronForward,
                    size: AppIconSize.sm,
                  ),
                  onPressed: () =>
                      setState(() => _failuresExpanded = !_failuresExpanded),
                ),
                if (_failuresExpanded) ...[
                  Text(
                    tr(
                      '解决办法：点应用进详情或只重试失败项；网络问题换镜像线路；关联错仓库解除关联重新关联。',
                      'Fix: tap an app for details or retry failed only; switch mirror route for network issues; unlink and re-link if matched to the wrong repo.',
                    ),
                  ),
                  const SizedBox(height: AppSpace.xs),
                  // 展开列表与应用库主列表同一行组件/排版/操作
                  // （用户定版），不再 chip 另做一套。
                  for (final f in state.updateCheckFailures)
                    _failureRow(context, f),
                  Row(
                    children: [
                      TextButton(
                        onPressed: state.checkingUpdates
                            ? null
                            : () async {
                                await state.retryFailedUpdateChecks();
                                if (context.mounted) {
                                  showBanner(
                                    context,
                                    state.updateError ??
                                        tr('重试完成', 'Retry completed'),
                                    error: state.updateError != null,
                                  );
                                }
                              },
                        child: Text(tr('只重试失败项', 'Retry failed only')),
                      ),
                      TextButton(
                        onPressed: () => pushPage(
                          context,
                          () => SettingsPage(state: state, category: 'mirror'),
                        ),
                        child: Text(tr('换线（镜像设置）', 'Switch route')),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ],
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
    state.installNotice = null;
    try {
      await state.installPendingInstall(pending);
      if (!mounted) return;
      showBanner(
        context,
        state.installNotice ??
            (state.pendingInstalls.containsKey(pending.packageName)
                ? tr(
                    '已拉起安装，装好后自动收录并删除这条记录',
                    'The installation has been started. This record will be automatically included and deleted after installation.',
                  )
                : tr(
                    '安装完成，已收录到应用库',
                    'The installation is complete and has been included in the library.',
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
      if (mounted) setState(() => _installingPendingPackage = null);
    }
  }

  Widget _pendingInstallRow(BuildContext context, PendingInstall pending) {
    final scheme = context.colorScheme;
    final version = pending.apkVersionName.isNotEmpty
        ? pending.apkVersionName
        : pending.tag;
    final title = pending.assetName.isNotEmpty
        ? pending.assetName
        : pending.fullName;
    // 行面只保留「安装」，删除进右键菜单（Windows 定版）：
    // 文字区不再被垃圾桶挤窄，占满剩余宽。
    return SwipeRevealActions(
      // 右键菜单按包名绑定，记录增删不串到别的行。
      key: ValueKey('pending-swipe-${pending.packageName}'),
      actions: [
        SwipeRevealAction(
          label: tr('删除', 'Delete'),
          glyph: AppGlyphs.trash,
          danger: true,
          onPressed: () async {
            if (_installingPendingPackage != null) return;
            final r = await state.removePendingInstall(pending.packageName);
            if (!context.mounted) return;
            showBanner(
              context,
              r.error != null
                  ? tr(
                      '删除失败：${r.error}（记录已移除，未卸载应用）',
                      'Delete failed: ${r.error} (record removed, app not uninstalled)',
                    )
                  : r.deleted
                  ? tr(
                      '已删除安装包与待确认记录，下次将重新下载（未卸载应用）',
                      'Package and pending record deleted; next time it will download again (app not uninstalled)',
                    )
                  : tr(
                      '已移除待确认记录（未找到安装包，未卸载应用）',
                      'Pending record removed (package not found, app not uninstalled)',
                    ),
              error: r.error != null,
            );
          },
        ),
      ],
      child: DecorationListItem(
        leading: AppIcon(
          packageName: pending.packageName,
          size: AppListMetrics.leadingSlot,
        ),
        title: Text(title, maxLines: 5, softWrap: true),
        subtitle: Text(
          '${pending.fullName}${version.isNotEmpty ? ' · $version' : ''}\n${tr('${pending.packageName} · 待确认安装，装好后自动删除', '${pending.packageName} · To be confirmed for installation, it will be automatically deleted after installation.')}',
          maxLines: 6,
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
        trailing: AppTonalButton(
          label: _installingPendingPackage == pending.packageName
              ? tr('安装中…', 'Installing…')
              : tr('安装', 'Install'),
          glyph: AppGlyphs.download,
          onPressed: _installingPendingPackage == null
              ? () => _installPending(pending)
              : null,
        ),
        onPressed: () => _openDetail(pending.fullName, pending.packageName),
      ),
    );
  }

  /// 自动识别开关：首次打开先披露外发字段/用途（审计
  /// P1，与设置/引导同一弹窗），取消保持关闭不记同意。
  /// 应用识别单开关：取消外发同意仍开本地部分；
  /// 即时生效不需重启。整行与 Switch 只触发一次
  /// （Switch 吸收点按，修此前双触发抵消「动不了」）。
  Future<void> _setAppRecognition(bool v) async {
    var consent = state.settings.autoRecognizeConsent;
    if (v && !consent) {
      consent = await ensureAutoRecognizeConsent(
        context,
        alreadyConsented: false,
      );
    }
    if (!mounted) return;
    await state.setAppRecognition(v, consentGranted: consent);
    if (mounted) setState(() {});
  }

  /// 底部：自动识别操作区（状态说明/开关/重新识别），垫底不抢顶部。
  Widget _recognitionFooter(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        24,
        AppPageMetrics.horizontal,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('应用识别', 'App recognition'),
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: AppSpace.sm),
          Text(
            state.settings.appRecognition
                ? appRecognitionSubtitle(
                    consented: state.settings.autoRecognizeConsent,
                    openCount: state.recognitionOpenCount,
                    closedCount: state.recognitionClosedCount,
                  )
                : tr(
                    '应用识别已关闭：不跑本地匹配，也不发送已装信息。打开后本地识别立即生效，外发识别需同意后启用。',
                    'App recognition is off: no local matching and no installed-app information is sent. Turning it on enables local recognition immediately; backend recognition needs your consent.',
                  ),
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          if (state.recognizeError != null)
            Text(
              tr(
                '识别失败：${state.recognizeError}',
                'Recognition failed: ${state.recognizeError}',
              ),
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          const SizedBox(height: AppSpace.md),
          DecorationListItem(
            leading: const GlyphIcon(AppGlyphs.compass),
            title: Text(tr('应用识别开关', 'App recognition switch')),
            subtitle: Text(
              state.settings.appRecognition
                  ? tr('已开启', 'Already turned on')
                  : tr('已关闭', 'Closed'),
            ),
            trailing: AbsorbPointer(
              child: Switch(
                value: state.settings.appRecognition,
                onChanged: _setAppRecognition,
              ),
            ),
            onPressed: () => _setAppRecognition(!state.settings.appRecognition),
          ),
          const SizedBox(height: AppSpace.md),
          OutlinedButton(
            onPressed: state.recognizing
                ? null
                : () async {
                    tapHaptic();
                    if (!state.settings.appRecognition) {
                      showBanner(
                        context,
                        tr(
                          '应用识别已关闭，先打开开关',
                          'Automatic recognition is turned off, please turn on the switch first',
                        ),
                        error: true,
                      );
                      return;
                    }
                    await state.refreshInstalled();
                    await state.recognizeInstalled(force: true);
                    if (context.mounted) {
                      final err = state.recognizeError;
                      showBanner(
                        context,
                        err ?? tr('重新识别完成', 'Re-identification completed'),
                        error: err != null,
                      );
                    }
                  },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state.recognizing)
                  ActivityIndicator(color: context.colorScheme.primary),
                Text(
                  state.recognizing
                      ? tr('识别中…', 'Recognizing…')
                      : tr('重新识别', 'Re-identify'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Windows 分享：复制/分享仓库链接（APK 提取已删除）。
  Future<void> _shareSheet(InstalledApp app) async {
    final linked = state.linkedFullName(app);
    final ok = await PlatformBridge.instance.shareText(
      installedShareText(app, linkedFullName: linked),
      title: app.label,
    );
    if (!ok && mounted) {
      showBanner(context, tr('分享失败', 'Failed to share'), error: true);
    }
  }

  /// 隐藏按键（各分区每项都有）：先弹确认，文案写明隐藏后
  /// 不在应用库显示、可在设置中恢复；确认才隐藏并持久化。
  Future<void> _hideApp(InstalledApp app) async {
    final confirmed = await showConfirmDialog(
      context,
      title: tr('隐藏 ${app.label}？', 'Hide ${app.label}?'),
      body: tr(
        '隐藏后该应用不在应用库各分区显示，不卸载、不影响系统与其它功能。可在「设置 → 应用库与识别 → 已隐藏应用」中恢复显示。',
        'After hiding, this app will not appear in any library section. It is not uninstalled and nothing else is affected. You can restore it in Settings → Library & recognition → Hidden apps.',
      ),
      confirmLabel: tr('隐藏', 'Hide'),
      cancelLabel: tr('取消', 'Cancel'),
    );
    if (confirmed != true || !mounted) return;
    state.updateSettings((s) {
      if (!s.hiddenPackages.contains(app.packageName)) {
        s.hiddenPackages = [...s.hiddenPackages, app.packageName];
      }
    });
    if (mounted) {
      showBanner(
        context,
        tr(
          '已隐藏 ${app.label}，可在设置中恢复',
          '${app.label} hidden; restore it in Settings',
        ),
      );
    }
  }

  Widget _withHide(InstalledApp app, Widget trailing) {
    // 行尾按内容自适应宽，不固定占位：文字占满剩余宽度，
    // 箭头行不再右侧留大片空白（用户定版提高占比）。
    return FittedBox(fit: BoxFit.scaleDown, child: trailing);
  }

  /// 忽略此版本（56）：该 tag 不再提示更新，新版发布
  /// 照常提示；横幅可撤销，已忽略列表在页尾可取消。
  void _ignoreVersion(InstalledApp app, UpdateInfo info) {
    tapHaptic();
    state.ignoreUpdateVersion(app.packageName, info.latestTag);
    setState(() {});
    showBanner(
      context,
      tr(
        '已忽略 ${app.label} ${info.latestTag}，新版发布后照常提示',
        'Ignored ${app.label} ${info.latestTag}; newer releases will still prompt',
      ),
      actionLabel: tr('撤销', 'Undo'),
      onAction: () => _unignoreVersion(app),
    );
  }

  Future<void> _unignoreVersion(InstalledApp app) async {
    state.unignoreUpdateVersion(app.packageName);
    if (mounted) setState(() {});
    try {
      await state.checkUpdate(app);
    } catch (_) {
      // 重查失败保留现状，下次检查更新自动恢复提示。
    }
    if (mounted) setState(() {});
  }

  /// 右键菜单「忽略此版本」二次弹窗确认，确认才忽略。
  Future<void> _confirmIgnoreVersion(InstalledApp app, UpdateInfo info) async {
    final ok = await showConfirmDialog(
      context,
      title: tr('忽略此版本', 'Ignore this version'),
      body: tr(
        '忽略 ${app.label} ${displayVersion(info.latestTag)} 后，该版本不再提示更新；新版发布后照常提示。',
        'After ignoring ${app.label} ${displayVersion(info.latestTag)}, this version will no longer prompt; newer releases will still prompt.',
      ),
      confirmLabel: tr('忽略', 'Ignore'),
    );
    if (ok == true && mounted) _ignoreVersion(app, info);
  }

  /// 每应用更新规则：正则指定发布分支 + 强制预览版。
  Future<void> _editUpdateRule(InstalledApp app) async {
    var pattern = state.settings.repoTagRegex[app.packageName] ?? '';
    final controller = TextEditingController(text: pattern);
    var force = state.settings.repoForcePrerelease[app.packageName] == true;
    final saved = await showFloatingDialog<bool>(
      context: context,
      child: StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: tr('${app.label} 更新规则', '${app.label} update rule'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(tr('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () {
                if (!isValidTagRegex(pattern)) {
                  showBanner(
                    context,
                    tr('正则格式不对', 'Invalid regular expression'),
                    error: true,
                  );
                  return;
                }
                Navigator.of(context).pop(true);
              },
              child: Text(tr('保存', 'Save')),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(
                  '正则指定分支：只认 tag/发布名匹配的版本，如 ^v.*-nightly\$ 只跟夜版，留空不限。',
                  'Branch regex: only releases whose tag/name matches, e.g. ^v.*-nightly\$ for nightly only; empty means no limit.',
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              SearchField(
                controller: controller,
                hintText: r'^v.*-nightly$',
                autocorrect: false,
                onChanged: (v) => pattern = v.trim(),
              ),
              const SizedBox(height: AppSpace.sm),
              DecorationListItem(
                leading: const GlyphIcon(AppGlyphs.update),
                title: Text(tr('强制预览版', 'Force pre-release')),
                subtitle: Text(
                  tr(
                    '只推送预发布版，正式版不抢',
                    'Only pre-releases are offered; stable will not take over',
                  ),
                ),
                trailing: Switch(
                  value: force,
                  onChanged: (v) => setLocal(() => force = v),
                ),
                onPressed: () => setLocal(() => force = !force),
              ),
            ],
          ),
        ),
      ),
    );
    controller.dispose();
    if (saved != true || !mounted) return;
    state.setRepoUpdateRule(
      app.packageName,
      tagRegex: pattern,
      forcePrerelease: force,
    );
    showBanner(context, tr('更新规则已保存', 'Update rule saved'));
    try {
      await state.checkUpdate(app);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// 已忽略版本列表（56）：页尾列出全部忽略记录，
  /// 逐条可取消忽略并立即重查恢复提示。
  Widget _ignoredVersionsSection(BuildContext context) {
    final ignored = state.settings.ignoredUpdateTags;
    if (ignored.isEmpty || _query.isNotEmpty) {
      return const SizedBox.shrink();
    }
    final byPackage = {for (final a in state.installedApps) a.packageName: a};
    final entries = ignored.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppPageMetrics.horizontal,
        24,
        AppPageMetrics.horizontal,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('已忽略的版本', 'Ignored versions'),
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: AppSpace.sm),
          for (final e in entries)
            DecorationListItem(
              leading: AppIcon(
                packageName: e.key,
                size: AppListMetrics.leadingSlot,
              ),
              title: Text(byPackage[e.key]?.label ?? e.key, maxLines: 3),
              subtitle: Text(
                tr(
                  '已忽略 ${e.value}，新版发布后照常提示',
                  'Ignored ${e.value}; newer releases will still prompt',
                ),
              ),
              trailing: TextButton(
                onPressed: byPackage[e.key] == null
                    ? () {
                        state.unignoreUpdateVersion(e.key);
                        setState(() {});
                      }
                    : () => _unignoreVersion(byPackage[e.key]!),
                child: Text(tr('取消忽略', 'Unignore')),
              ),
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
          leading: AppIcon(
            packageName: app.packageName,
            size: AppListMetrics.leadingSlot,
          ),
          title: ShrinkingTitle(_displayName(app), maxWrapLines: 2),
          subtitle: Text(
            '${displayVersion(app.versionName)} → ${displayVersion(info.latestTag)}\n'
            '${info.assetName.isEmpty ? info.pickReason : '${shortAssetName(info.assetName)} · ${formatBytes(info.assetSize)}'}',
            maxLines: 4,
            softWrap: true,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          trailing: _withHide(
            app,
            info.canOneTapUpdate
                ? AppTonalButton(
                    size: _twoPane
                        ? TonalButtonSize.compact
                        : TonalButtonSize.section,
                    label: _updatingPackages.contains(app.packageName)
                        ? tr('更新中', 'Updating')
                        : tr('更新', 'Update'),
                    glyph: AppGlyphs.update,
                    onPressed: _updatingPackages.contains(app.packageName)
                        ? null
                        : () => _oneTapUpdate(app, info),
                  )
                : const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
          ),
          onPressed: () => _openDetail(info.fullName),
        ),
        DownloadProgressBar(
          state: state,
          fileName: info.assetName,
          repoFullName: info.fullName,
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

  /// zip 更新行：无 APK 资产不作更新提示，只在此栏列出；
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
          leading: AppIcon(
            packageName: app.packageName,
            size: AppListMetrics.leadingSlot,
          ),
          title: ShrinkingTitle(_displayName(app), maxWrapLines: 2),
          subtitle: Text(
            '${displayVersion(app.versionName)} → ${displayVersion(info.latestTag)}\n$assetLine',
            maxLines: 4,
            softWrap: true,
            style: TextStyle(color: scheme.onSurfaceVariant),
          ),
          trailing: _withHide(
            app,
            info.canDownloadAlt
                ? AppTonalButton(
                    size: _twoPane
                        ? TonalButtonSize.compact
                        : TonalButtonSize.section,
                    label: _updatingPackages.contains(app.packageName)
                        ? tr('下载中', 'Downloading')
                        : tr('下载', 'Download'),
                    glyph: AppGlyphs.download,
                    onPressed: _updatingPackages.contains(app.packageName)
                        ? null
                        : () => _oneTapUpdate(app, info),
                  )
                : const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
          ),
          onPressed: () => _openDetail(info.fullName),
        ),
        DownloadProgressBar(
          state: state,
          fileName: info.altAssetName,
          repoFullName: info.fullName,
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

  Widget _pendingRow(BuildContext context, InstalledApp app) {
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(
        packageName: app.packageName,
        size: AppListMetrics.leadingSlot,
      ),
      title: ShrinkingTitle(_displayName(app), maxWrapLines: 2),
      subtitle: Text(
        _pendingSubtitle(app),
        maxLines: 4,
        softWrap: true,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: _withHide(
        app,
        const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
      ),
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
      VersionVerdict.newer when info!.hasNonApkUpdate => tr(
        '有新版 ${displayVersion(info.latestTag)}，无 APK 资产（已装 ${displayVersion(app.versionName)}）',
        'New version ${displayVersion(info.latestTag)} has no APK asset (installed ${displayVersion(app.versionName)})',
      ),
      VersionVerdict.newer => tr(
        '有新版 ${displayVersion(info!.latestTag)}（已装 ${displayVersion(app.versionName)}）',
        'Update ${displayVersion(info.latestTag)} available (installed ${displayVersion(app.versionName)})',
      ),
      VersionVerdict.upToDate => tr(
        '已是最新 ${displayVersion(app.versionName)}',
        'Already the latest ${displayVersion(app.versionName)}',
      ),
      VersionVerdict.unknown => tr(
        '版本待确认（已装 ${displayVersion(app.versionName)}）',
        'Version to be confirmed (already installed ${displayVersion(app.versionName)})',
      ),
      _ => tr(
        '已装 ${displayVersion(app.versionName)}，尚未检查更新',
        'Installed ${displayVersion(app.versionName)}; update not checked yet',
      ),
    };
    return DecorationListItem(
      leading: AppIcon(
        packageName: app.packageName,
        size: AppListMetrics.leadingSlot,
      ),
      title: ShrinkingTitle(_displayName(app), maxWrapLines: 2),
      subtitle: Text(
        '$fullName\n$status',
        maxLines: 4,
        softWrap: true,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: _withHide(
        app,
        IconButton(
          onPressed: () => _unlinkDialog(app),
          icon: const GlyphIcon(AppGlyphs.trash, size: AppIconSize.md),
          tooltip: tr('解除关联', 'Disassociate'),
        ),
      ),
      onPressed: state.linkedFullName(app) == null
          ? () => _unknownDialog(app)
          : () => _openDetail(fullName),
    );
  }

  Widget _unknownRow(BuildContext context, InstalledApp app) {
    final scheme = context.colorScheme;
    return DecorationListItem(
      leading: AppIcon(
        packageName: app.packageName,
        size: AppListMetrics.leadingSlot,
      ),
      title: ShrinkingTitle(_displayName(app), maxWrapLines: 2),
      subtitle: Text(
        '${app.packageName}\n${displayVersion(app.versionName)}',
        maxLines: 4,
        softWrap: true,
        style: TextStyle(color: scheme.onSurfaceVariant),
      ),
      trailing: _withHide(
        app,
        const GlyphIcon(Glyphs.chevronForward, size: AppIconSize.sm),
      ),
      onPressed: () => _unknownDialog(app),
    );
  }

  Future<void> _unknownDialog(InstalledApp app) async {
    final action = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        padding: const EdgeInsets.fromLTRB(
          AppPageMetrics.horizontal,
          6,
          AppPageMetrics.horizontal,
          12,
        ),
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
              subtitle: Text(
                tr(
                  '关联后可自动检查更新、一键更新',
                  'After association, you can automatically check for updates and update with one click.',
                ),
              ),
              onPressed: () => Navigator.of(context).pop('link'),
            ),
            FlatMenuItem(
              leading: const GlyphIcon(AppGlyphs.play),
              title: Text(tr('打开应用', 'Open app')),
              onPressed: () => Navigator.of(context).pop('open'),
            ),
          ]),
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
        Text(_metaLine(candidate), maxLines: 3, softWrap: true),
        if (versionLine.isNotEmpty)
          Text(versionLine, maxLines: 3, softWrap: true),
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
          padding: const EdgeInsets.only(right: 2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: flatMenuRows([
              for (final candidate in candidates)
                FlatMenuItem(
                  // 候选行前图标：仓库作者头像（虚线框与应用图标区分），
                  // 加载骨架+淡入，失败占位不空白。
                  leading: Avatar(
                    url: 'https://github.com/${candidate.owner}.png?size=88',
                    size: AppAvatarSize.list,
                  ),
                  title: Text(candidate.fullName),
                  subtitle: _subtitle(candidate),
                  trailing: SizedBox(
                    width: 40,
                    height: 44,
                    child: IconButton(
                      onPressed: () => widget.onOpen(candidate.fullName),
                      icon: const GlyphIcon(
                        AppGlyphs.external,
                        size: AppIconSize.lg,
                      ),
                      iconSize: AppIconSize.lg,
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

/// 资产文件名精简显示：去版本号/架构/哈希长串，只留主名+扩展，
/// 副标题不再折行难看；完整名详情页仍可见。
String shortAssetName(String name) {
  var base = name.trim();
  final dot = base.lastIndexOf('.');
  final ext = dot > 0 ? base.substring(dot) : '';
  if (dot > 0) base = base.substring(0, dot);
  base = base
      // 只吞版本号本身，不吞其后变体后缀：旧正则把
      // -4.0.18-Old-32bit 整段吞掉，卡片显示 PlainApp.apk
      // 与实际下载文件不一致，用户看不出选错旧包。
      .replaceAll(RegExp(r'[-_]v?\d+(\.\d+){1,}'), '')
      .replaceAll(
        RegExp(
          r'[-_](arm64-v8a|armeabi-v7a|x86_64|x86|universal|release|debug|signed|unsigned)',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp(r'[-_][0-9a-f]{8,}'), '')
      .replaceAll(RegExp(r'[-_]+$'), '');
  if (base.isEmpty) base = name;
  if (base.length > 28) base = '${base.substring(0, 28)}…';
  return '$base$ext';
}
