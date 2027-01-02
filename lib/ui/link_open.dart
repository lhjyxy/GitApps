// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 打开链接跳转仓库 + 手动关联（粘贴链接）。
/// 仓库存在性经后端匿名接口验证，验证失败不假关联、不假跳转。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/link_parse.dart';
import '../engine/models.dart';
import '../engine/recognition_logic.dart';
import '../engine/search_logic.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'l10n.dart';
import 'repo_pages.dart' show DeveloperPage;

/// 防连点竞态：打开链接/手动关联/搜索关联同一时间只跑一个，
/// 不叠两个输入框、不重复关联与重复检查更新。
bool _openLinkBusy = false;
bool _manualLinkBusy = false;
bool _searchLinkBusy = false;

/// 输入/粘贴 GitHub 仓库链接，直达详情页。
Future<void> showOpenLinkDialog(BuildContext context, AppState state) async {
  if (_openLinkBusy) return;
  _openLinkBusy = true;
  try {
    await _showOpenLinkDialog(context, state);
  } finally {
    _openLinkBusy = false;
  }
}

Future<void> _showOpenLinkDialog(BuildContext context, AppState state) async {
  final text = await showAppInputDialog(
    context,
    title: tr('打开仓库/作者链接', 'Open repository/author link'),
    keyboardType: TextInputType.url,
    hintText: 'https://github.com/owner/repo',
  );
  if (text == null || text.trim().isEmpty || !context.mounted) return;
  await openRepoLink(context, state, text);
}

/// 解析并验证链接后跳详情；失败明确提示。
Future<void> openRepoLink(
  BuildContext context,
  AppState state,
  String raw,
) async {
  // 作者/组织主页链接：打开其仓库列表，不报解析失败。
  final owner = parseOwnerLink(raw);
  if (owner != null) {
    await pushPage(context, () => DeveloperPage(state: state, login: owner));
    return;
  }
  final parsed = parseRepoLink(raw);
  if (parsed == null) {
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '链接解析失败，请粘贴 GitHub 仓库链接',
          'Link resolution failed, please paste the GitHub repository link',
        ),
        error: true,
      );
    }
    return;
  }
  try {
    final repo = await withLoadFailureGrace(
      () => Api.instance.repo(parsed.owner, parsed.repo),
      wait: Duration(
        seconds: state.settings.loadFailureWaitSeconds.clamp(0, 30),
      ),
      shouldContinue: () => context.mounted,
    );
    if (!context.mounted) return;
    await pushPage(context, () => DetailPage(state: state, repo: repo));
  } on ApiException catch (e) {
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '仓库验证失败：${parsed.owner}/${parsed.repo}（${e.message}）',
          'Repository verification failed: ${parsed.owner}/${parsed.repo} (${e.message})',
        ),
        error: true,
      );
    }
  } catch (e) {
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '打开链接失败：${friendlyError(e)}',
          'Failed to open link: ${friendlyError(e)}',
        ),
        error: true,
      );
    }
  }
}

/// 未识别应用手动关联：粘贴仓库链接 → 验证 → 关联 → 检查更新。
Future<void> showManualLinkDialog(
  BuildContext context,
  AppState state,
  InstalledApp app,
) async {
  if (_manualLinkBusy) return;
  _manualLinkBusy = true;
  try {
    await _showManualLinkDialog(context, state, app);
  } finally {
    _manualLinkBusy = false;
  }
}

Future<void> _showManualLinkDialog(
  BuildContext context,
  AppState state,
  InstalledApp app,
) async {
  final text = await showAppInputDialog(
    context,
    title: tr(
      '关联 ${app.label} 到仓库',
      'Associate ${app.label} to the repository',
    ),
    keyboardType: TextInputType.url,
    hintText: tr('粘贴 GitHub 仓库链接', 'Paste the GitHub repository link'),
  );
  if (text == null || text.trim().isEmpty || !context.mounted) return;
  final parsed = parseRepoLink(text);
  if (parsed == null) {
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '链接解析失败，请粘贴 GitHub 仓库链接',
          'Link resolution failed, please paste the GitHub repository link',
        ),
        error: true,
      );
    }
    return;
  }
  try {
    final repo = await withLoadFailureGrace(
      () => Api.instance.repo(parsed.owner, parsed.repo),
      wait: Duration(
        seconds: state.settings.loadFailureWaitSeconds.clamp(0, 30),
      ),
      shouldContinue: () => context.mounted,
    );
    state.linkManually(app.packageName, repo.fullName);
    if (context.mounted) {
      // 横幅以实际关联结果为准（自身只许关联自家仓库时
      // 不假报已关联到用户粘贴的别的仓库）。
      final linked = state.linkedFullName(app) ?? repo.fullName;
      showBanner(
        context,
        tr('已关联 ${app.label} → $linked', 'Linked ${app.label} → $linked'),
      );
    }
    try {
      await state.checkUpdate(app);
    } catch (e) {
      // 关联已完成但更新检查失败要如实说，不静默假装全成功。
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
  } catch (e) {
    if (context.mounted) {
      showBanner(
        context,
        tr(
          '关联失败，未关联：${friendlyError(e)}',
          'Linking failed; not linked: ${friendlyError(e)}',
        ),
        error: true,
      );
    }
  }
}

/// 顶栏「打开链接」按钮。
Widget openLinkButton(BuildContext context, AppState state) {
  return IconButton(
    onPressed: () => showOpenLinkDialog(context, state),
    icon: const GlyphIcon(AppGlyphs.link),
    tooltip: tr('打开仓库链接', 'Open repository link'),
  );
}

/// 搜索仓库手动关联：打开即自动按软件名称搜索，点选即关联
/// （搜索结果本身即验证）；也可改词，防抖自动搜，不用回车。
/// 未识别与待确认共用：待确认传入已有候选，初始结果合并候选
/// 不丢失；搜索走完整搜索引擎（翻译扩展/模糊纠错/白名单/
/// 后端→GitHub→镜像），初始还按包名尾段/作者段多路召回。
Future<void> showSearchLinkSheet(
  BuildContext context,
  AppState state,
  InstalledApp app, {
  List<MatchCandidate> candidates = const [],
}) async {
  if (_searchLinkBusy) return;
  _searchLinkBusy = true;
  try {
    await _showSearchLinkSheet(context, state, app, candidates);
  } finally {
    _searchLinkBusy = false;
  }
}

Future<void> _showSearchLinkSheet(
  BuildContext context,
  AppState state,
  InstalledApp app,
  List<MatchCandidate> candidates,
) async {
  final chosen = await showSheet<Repo>(
    context: context,
    builder: (context) =>
        _SearchLinkSheet(state: state, app: app, candidates: candidates),
  );
  if (chosen == null || !context.mounted) return;
  state.linkManually(app.packageName, chosen.fullName);
  final linked = state.linkedFullName(app) ?? chosen.fullName;
  showBanner(
    context,
    tr('已关联 ${app.label} → $linked', 'Linked ${app.label} → $linked'),
  );
  try {
    await state.checkUpdate(app);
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
}

class _SearchLinkSheet extends StatefulWidget {
  const _SearchLinkSheet({
    required this.state,
    required this.app,
    this.candidates = const [],
  });
  final AppState state;
  final InstalledApp app;
  final List<MatchCandidate> candidates;

  @override
  State<_SearchLinkSheet> createState() => _SearchLinkSheetState();
}

class _SearchLinkSheetState extends State<_SearchLinkSheet> {
  late final _controller = TextEditingController(text: widget.app.label);
  List<Repo> _results = const [];
  bool _searching = false;
  bool _searched = false;
  String? _error;
  String _source = '';
  String? _suggestion;
  int _gen = 0;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    // 点「搜索仓库关联」打开即自动搜索软件名称，不让用户再打一遍。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _search(_controller.text, initial: true);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      _gen++;
      setState(() {
        _results = const [];
        _error = null;
        _searching = false;
        _searched = false;
      });
      return;
    }
    // 与搜索页同口径：450ms 防抖自动搜，改词作废在途旧搜索。
    _gen++;
    _debounce = Timer(const Duration(milliseconds: 450), () {
      if (mounted) _search(_controller.text);
    });
  }

  String? _ownerQueryOf(String query) {
    final q = query.trim().toLowerCase();
    if ({'lhjyxy', 'lhjyxy99', '雪鉴憬潜', '开发者', '开发者旗下'}.contains(q)) {
      return 'lhjyxy';
    }
    return RegExp(r'^(?:user|owner):([a-z0-9-]+)$').firstMatch(q)?.group(1);
  }

  Future<({List<Repo> items, int total, String source})> _searchOnce(
    String query,
  ) {
    final settings = widget.state.settings;
    return Api.instance.search(
      query.trim(),
      0,
      translationSearch: settings.autoTranslate && settings.translationSearch,
      searchMirror: settings.mirrorEnabled && settings.searchMirrorAuto,
      preferredMirrorTemplate: settings.mirrorTemplate,
    );
  }

  /// 完整搜索引擎：与搜索页同口径——翻译扩展、后端→GitHub→镜像、
  /// 白名单注入、结果 <50 模糊纠错补召回、模糊/识别分排序。
  /// initial（打开自动搜）额外按包名尾段/作者段多路召回并合并
  /// 待确认已有候选；改词后只按新词搜，不拿旧候选污染结果。
  Future<({List<Repo> items, String source, String? suggestion})> _runSearch(
    String query, {
    required bool initial,
  }) async {
    final settings = widget.state.settings;
    final ownerQuery = _ownerQueryOf(query);
    if (ownerQuery != null && !initial) {
      final items = await Api.instance.ownerRepos(
        ownerQuery,
        searchMirror: settings.mirrorEnabled && settings.searchMirrorAuto,
        preferredMirrorTemplate: settings.mirrorTemplate,
      );
      return (
        items: rankRecognitionRepos(widget.app, items),
        source: 'github',
        suggestion: null,
      );
    }
    final routes = initial
        ? recognitionSearchQueries(widget.app)
        : [query.trim()];
    final merged = <String, Repo>{};
    if (initial) {
      for (final c in widget.candidates) {
        merged[c.fullName.toLowerCase()] = Repo(
          name: c.repo,
          fullName: c.fullName,
          ownerLogin: c.owner,
          ownerAvatar: 'https://github.com/${c.owner}.png?size=88',
          description: c.description,
          stars: c.stars,
          // 候选已补拉的下载量/最新版带进搜索关联列表，
          // 不在转 Repo 时丢掉（星标/下载量/版本号辅助判断）。
          latestTag: c.latestTag,
          downloadCount: c.downloads,
          installerUnknown: true,
        );
      }
    }
    var total = 0;
    var source = '';
    String? suggestion;
    ApiException? lastError;
    var anySuccess = merged.isNotEmpty;
    for (final route in routes) {
      try {
        final result = await _searchOnce(route);
        anySuccess = true;
        if (result.total > total) total = result.total;
        if (source.isEmpty) source = result.source;
        for (final repo in result.items) {
          merged.putIfAbsent(repo.fullName.toLowerCase(), () => repo);
        }
      } on ApiException catch (e) {
        lastError = e;
        continue;
      }
      // 初始多路：已找到强证据真仓库就收工，省匿名配额。
      if (initial && merged.isNotEmpty) {
        final ranked = rankRecognitionRepos(widget.app, merged.values.toList());
        if (hasStrongRecognitionEvidence(
          widget.app,
          searchCandidate(widget.app, ranked.first),
        )) {
          break;
        }
      }
    }
    var items = merged.values.toList();
    // 白名单注入：搜旗下产品仍捞不到时拉开发者全部仓库合并置顶。
    if (isWhitelistQuery(query) &&
        !items.any((r) => whitelistPinScore(query, r) >= 90000)) {
      try {
        final owned = await Api.instance.ownerRepos(
          'lhjyxy',
          searchMirror: settings.mirrorEnabled && settings.searchMirrorAuto,
          preferredMirrorTemplate: settings.mirrorTemplate,
        );
        final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
        items = [
          ...owned.where((r) => seen.add(r.fullName.toLowerCase())),
          ...items,
        ];
        anySuccess = true;
      } on ApiException {
        // 注入失败保留原结果，不报错打断。
      }
    }
    // 结果少于 50 自动模糊：纠错词再召回一轮合并（与搜索页同口径）。
    if (total < 50) {
      final typo = typoSuggestion(query);
      if (typo != null && typo.toLowerCase() != query.trim().toLowerCase()) {
        try {
          final fuzzy = await _searchOnce(typo);
          if (fuzzy.items.isNotEmpty) {
            suggestion = typo;
            final seen = items.map((r) => r.fullName.toLowerCase()).toSet();
            items = [
              ...items,
              ...fuzzy.items.where((r) => seen.add(r.fullName.toLowerCase())),
            ];
            anySuccess = true;
          }
        } on ApiException {
          // 模糊补召回失败保留原结果。
        }
      }
    }
    if (!anySuccess && lastError != null) throw lastError;
    return (
      items: initial
          ? rankRecognitionRepos(widget.app, items)
          : applySearchView(query, items),
      source: source,
      suggestion: suggestion,
    );
  }

  Future<void> _search(String query, {bool initial = false}) async {
    if (query.trim().isEmpty) {
      // 清空查询不留旧结果/旧错误冒充当前搜索。
      _gen++;
      setState(() {
        _results = const [];
        _error = null;
        _source = '';
        _suggestion = null;
        _searching = false;
      });
      return;
    }
    final gen = ++_gen;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final result = await withLoadFailureGrace(
        () => _runSearch(query, initial: initial),
        wait: Duration(
          seconds: widget.state.settings.loadFailureWaitSeconds.clamp(0, 30),
        ),
        shouldContinue: () => mounted && gen == _gen,
      );
      if (mounted && gen == _gen) {
        setState(() {
          _results = result.items;
          _source = result.source;
          _suggestion = result.suggestion;
          _searched = true;
        });
      }
    } on ApiException catch (e) {
      if (mounted && gen == _gen) {
        setState(() {
          _error = e.message;
          _results = const [];
          _source = '';
          _suggestion = null;
          _searched = true;
        });
      }
    } catch (e) {
      if (mounted && gen == _gen) {
        setState(() {
          _error = '$e';
          _results = const [];
          _source = '';
          _suggestion = null;
          _searched = true;
        });
      }
    } finally {
      if (mounted && gen == _gen) setState(() => _searching = false);
    }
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
          title: Text(
            tr(
              '为 ${widget.app.label} 搜索仓库',
              'Search repository for ${widget.app.label}',
            ),
            maxLines: 3,
          ),
          centerTitle: true,
        ),
      ),
      body: Column(
        children: [
          // 应用头：图标+名称+包名版本，一眼确认在给哪个软件找仓库。
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              context.contentTopPadding,
              AppPageMetrics.horizontal,
              12,
            ),
            child: Row(
              children: [
                AppIcon(packageName: widget.app.packageName, size: 48),
                const SizedBox(width: AppSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.app.label,
                        maxLines: 3,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: AppSpace.xs),
                      Text(
                        '${widget.app.packageName} · ${widget.app.versionName}',
                        maxLines: 3,
                        style: TextStyle(
                          fontSize: 13,
                          color: context.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              0,
              AppPageMetrics.horizontal,
              8,
            ),
            child: SearchField(
              controller: _controller,
              hintText: tr(
                '搜索仓库名或 owner/repo',
                'Search for repository name or owner/repo',
              ),
              onChanged: _onChanged,
              onSubmitted: () {
                _debounce?.cancel();
                _search(_controller.text);
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppPageMetrics.horizontal,
              0,
              AppPageMetrics.horizontal,
              8,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _searching
                    ? tr(
                        '正在自动搜索「${_controller.text.trim()}」…',
                        'Automatically searching "${_controller.text.trim()}"…',
                      )
                    : _results.isNotEmpty
                    ? tr(
                        '找到 ${_results.length} 个仓库，点选即关联'
                            '${_suggestion != null ? '（含纠错「$_suggestion」补召回）' : ''}'
                            '${_source.isNotEmpty ? ' · $_source' : ''}',
                        '${_results.length} repositories found; tap one to link'
                            '${_suggestion != null ? ' (includes typo correction "$_suggestion")' : ''}'
                            '${_source.isNotEmpty ? ' · $_source' : ''}',
                      )
                    : tr(
                        '已按软件名称自动搜索，点选仓库即关联',
                        'Searched automatically by app name; tap a repository to link',
                      ),
                style: TextStyle(
                  fontSize: 13,
                  color: context.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          if (_searching && _results.isEmpty)
            const Expanded(child: Center(child: ActivityIndicator()))
          else
            Expanded(
              child: _error != null
                  ? EmptyState(
                      glyph: AppGlyphs.alert,
                      title: tr('搜索失败', 'Search failed'),
                      subtitle: _error,
                      actionLabel: tr('重试', 'Retry'),
                      onAction: () => _search(_controller.text),
                    )
                  : _results.isEmpty
                  ? EmptyState(
                      glyph: Glyphs.search,
                      title: _searched
                          ? tr('没有搜到仓库', 'No repositories found')
                          : tr('输入名称搜索仓库', 'Type a name to search'),
                      subtitle: _searched
                          ? tr(
                              '换个关键词试试，或返回粘贴仓库链接手动关联',
                              'Try another keyword, or go back and paste a repository link',
                            )
                          : null,
                      actionLabel: _searched
                          ? tr('按软件名称再搜一次', 'Search by app name again')
                          : null,
                      onAction: _searched
                          ? () {
                              _controller.text = widget.app.label;
                              _search(widget.app.label, initial: true);
                            }
                          : null,
                    )
                  : ListView.builder(
                      padding: EdgeInsets.only(
                        bottom:
                            24 +
                            context.bottomInset +
                            MediaQuery.viewInsetsOf(context).bottom,
                      ),
                      itemCount: _results.length,
                      itemBuilder: (context, index) {
                        final repo = _results[index];
                        return RepoRow(
                          key: ValueKey(repo.fullName),
                          repo: repo,
                          onPressed: () => Navigator.of(context).pop(repo),
                        );
                      },
                    ),
            ),
        ],
      ),
    );
  }
}
