// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 打开链接跳转仓库 + 手动关联（粘贴链接）。
/// 仓库存在性经后端匿名接口验证，验证失败不假关联、不假跳转。
library;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/api.dart';
import '../engine/link_parse.dart';
import '../engine/models.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';

/// 输入/粘贴 GitHub 仓库链接，直达详情页。
Future<void> showOpenLinkDialog(BuildContext context, AppState state) async {
  final text = await showAppInputDialog(
    context,
    title: '打开仓库链接',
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
  final parsed = parseRepoLink(raw);
  if (parsed == null) {
    if (context.mounted) {
      showBanner(context, '链接解析失败，请粘贴 GitHub 仓库链接', error: true);
    }
    return;
  }
  try {
    final repo = await Api.instance.repo(parsed.owner, parsed.repo);
    if (!context.mounted) return;
    await pushPage(context, DetailPage(state: state, repo: repo));
  } on ApiException catch (e) {
    if (context.mounted) {
      showBanner(
        context,
        '仓库验证失败：${parsed.owner}/${parsed.repo}（${e.message}）',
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
  final text = await showAppInputDialog(
    context,
    title: '关联 ${app.label} 到仓库',
    keyboardType: TextInputType.url,
    hintText: '粘贴 GitHub 仓库链接',
  );
  if (text == null || text.trim().isEmpty || !context.mounted) return;
  final parsed = parseRepoLink(text);
  if (parsed == null) {
    if (context.mounted) {
      showBanner(context, '链接解析失败，请粘贴 GitHub 仓库链接', error: true);
    }
    return;
  }
  try {
    final repo = await Api.instance.repo(parsed.owner, parsed.repo);
    state.linkManually(app.packageName, repo.fullName);
    if (context.mounted) {
      showBanner(context, '已关联 ${app.label} → ${repo.fullName}');
    }
    try {
      await state.checkUpdate(app);
    } catch (_) {
      // 更新检查失败不影响已完成的关联。
    }
  } on ApiException catch (e) {
    if (context.mounted) {
      showBanner(context, '仓库验证失败，未关联（${e.message}）', error: true);
    }
  }
}

/// 顶栏「打开链接」按钮。
Widget openLinkButton(BuildContext context, AppState state) {
  return IconButton(
    onPressed: () => showOpenLinkDialog(context, state),
    icon: const GlyphIcon(AppGlyphs.link),
    tooltip: '打开仓库链接',
  );
}

/// 搜索仓库手动关联：输入关键词搜仓库，点选即关联（搜索结果本身即验证）。
Future<void> showSearchLinkSheet(
  BuildContext context,
  AppState state,
  InstalledApp app,
) async {
  final chosen = await showSheet<Repo>(
    context: context,
    builder: (context) => _SearchLinkSheet(state: state, app: app),
  );
  if (chosen == null || !context.mounted) return;
  state.linkManually(app.packageName, chosen.fullName);
  showBanner(context, '已关联 ${app.label} → ${chosen.fullName}');
  try {
    await state.checkUpdate(app);
  } catch (_) {}
}

class _SearchLinkSheet extends StatefulWidget {
  const _SearchLinkSheet({required this.state, required this.app});
  final AppState state;
  final InstalledApp app;

  @override
  State<_SearchLinkSheet> createState() => _SearchLinkSheetState();
}

class _SearchLinkSheetState extends State<_SearchLinkSheet> {
  final _controller = TextEditingController();
  List<Repo> _results = const [];
  bool _searching = false;
  String? _error;
  int _gen = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String query) async {
    if (query.trim().isEmpty) return;
    final gen = ++_gen;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final result = await Api.instance.search(query.trim(), 0);
      if (mounted && gen == _gen) setState(() => _results = result.items);
    } on ApiException catch (e) {
      if (mounted && gen == _gen) setState(() => _error = e.message);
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
            tooltip: '关闭',
          ),
          title: Text(
            '为 ${widget.app.label} 搜索仓库',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          centerTitle: true,
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(16, context.contentTopPadding, 16, 12),
            child: SearchField(
              controller: _controller,
              hintText: '搜索仓库名或 owner/repo',
              onSubmitted: () => _search(_controller.text),
            ),
          ),
          if (_searching) const Center(child: ActivityIndicator()),
          Expanded(
            child: _error != null
                ? EmptyState(
                    glyph: AppGlyphs.alert,
                    title: '搜索失败',
                    subtitle: _error,
                    actionLabel: '重试',
                    onAction: () => _search(_controller.text),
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
