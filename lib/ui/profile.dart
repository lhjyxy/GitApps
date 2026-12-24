// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（Device Flow）+「我的」页。
/// 未登录不显示「我的」标签也不占位，登录入口在设置主页；
/// 登录后收藏=星标，退出后「我的」立即消失回主页，本地收藏保留。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/github_auth.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';

/// 登录流程：申请码 → 显示 userCode → 打开浏览器授权 → 轮询换 Token。
/// sheet 被划掉/关闭（含下滑手势）即真取消轮询；成功/失败只关
/// 还开着的 sheet，绝不误 pop 底层页面。
bool _loginInProgress = false;

Future<void> showGithubLogin(BuildContext context, AppState state) async {
  if (_loginInProgress) return;
  _loginInProgress = true;
  try {
    await _showGithubLogin(context, state);
  } finally {
    _loginInProgress = false;
  }
}

Future<void> _showGithubLogin(BuildContext context, AppState state) async {
  DeviceFlowSession session;
  try {
    session = await GithubAuth.instance.startDeviceFlow();
  } catch (e) {
    if (context.mounted) showBanner(context, '$e', error: true);
    return;
  }
  if (!context.mounted) return;
  var cancelled = false;
  var sheetOpen = true;
  var finished = false;
  final done = showSheet<bool>(
    context: context,
    builder: (sheetContext) => PrismScaffold(
      bar: prismBar(
        sheetContext,
        AppBar(
          leading: IconButton(
            onPressed: () {
              cancelled = true;
              Navigator.of(sheetContext).pop(false);
            },
            icon: const GlyphIcon(Glyphs.close),
            tooltip: '关闭',
          ),
          title: const Text('登录 GitHub'),
          centerTitle: true,
        ),
      ),
      // 必须走 SectionsView：它带顶部栏避让，裸 Padding 会与标题重叠。
      body: SectionsView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '在浏览器打开 github.com/login/device，输入下面的代码完成授权。'
                  '授权后收藏就是 GitHub 星标；Token 只存本机，不转发任何服务器。'
                  '\n${GithubAuth.scopeDescription}',
                ),
                const SizedBox(height: 20),
                Center(
                  child: Semantics(
                    button: true,
                    label: '复制登录代码 ${session.userCode}',
                    onTap: () async {
                      await Clipboard.setData(
                        ClipboardData(text: session.userCode),
                      );
                      if (sheetContext.mounted) {
                        showBanner(sheetContext, '代码已复制');
                      }
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: session.userCode),
                        );
                        if (sheetContext.mounted) {
                          showBanner(sheetContext, '代码已复制');
                        }
                      },
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 56),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          session.userCode,
                          style: const TextStyle(
                            fontSize: 34,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 4,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const Center(child: Text('点代码可复制')),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () => PlatformBridge.instance.openUrlChooser(
                    session.verificationUri,
                  ),
                  child: const Text('打开浏览器授权'),
                ),
                const SizedBox(height: 12),
                const Center(child: ActivityIndicator()),
                const SizedBox(height: 8),
                const Center(child: Text('等待授权…')),
                const SizedBox(height: 12),
                TonalButton(
                  label: '取消',
                  onPressed: () {
                    cancelled = true;
                    Navigator.of(sheetContext).pop(false);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
  // sheet 以任何方式关闭（下滑划掉/关闭钮/取消钮）都停轮询；
  // 正常完成时 finished 已置位，不误标取消。
  done.then((_) {
    sheetOpen = false;
    if (!finished) {
      cancelled = true;
      GithubAuth.instance.cancelPolling();
    }
  });
  void closeSheetIfOpen() {
    if (sheetOpen && context.mounted) Navigator.of(context).pop();
  }

  try {
    final token = await GithubAuth.instance.pollToken(
      session,
      cancelled: () => cancelled,
    );
    // 拿到 Token 后用户已关 sheet：尊重取消，不悄悄完成登录。
    if (cancelled) return;
    await state.completeGithubLogin(token);
    finished = true;
    if (context.mounted) {
      closeSheetIfOpen();
      showBanner(context, '已登录 ${state.githubUser?.login ?? ''}');
    }
  } catch (e) {
    finished = true;
    if (!cancelled && context.mounted) {
      closeSheetIfOpen();
      showBanner(context, '$e', error: true);
    }
  }
  await done;
}

/// 「我的」页：账号信息、我的星标/收藏、退出登录（按使用频率排）。
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key, required this.state});

  final AppState state;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _scroll = ScrollController();
  bool _loggingOut = false;

  AppState get state => widget.state;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final user = state.githubUser;
        if (user == null) {
          return EmptyState(
            glyph: AppGlyphs.star,
            title: '未登录',
            subtitle: '登录后收藏就是 GitHub 星标',
            actionLabel: '登录 GitHub',
            onAction: () => showGithubLogin(context, state),
          );
        }
        final items = state.favorites.values.toList()
          ..sort((a, b) => a.fullName.compareTo(b.fullName));
        return RefreshScrollView(
          controller: _scroll,
          semanticChildCount: items.length,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          label: '下拉刷新',
          refreshingLabel: '刷新中',
          refreshing: false,
          onRefresh: state.syncStarred,
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Card(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Avatar(
                          url: user.avatarUrl,
                          size: 56,
                          radius: 16,
                          fallbackGlyph: AppGlyphs.person,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                user.name.isEmpty ? user.login : user.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.title3.of(context),
                              ),
                              Text(
                                '@${user.login}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text('星标/收藏 ${items.length} 个'),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (items.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: Text('还没有星标，去发现页收藏吧')),
                  ),
                )
              else
                SliverList.builder(
                  itemCount: items.length,
                  itemBuilder: (context, index) {
                    final repo = items[index];
                    return RepoRow(
                      key: ValueKey(repo.fullName),
                      repo: repo,
                      state: state,
                      onPressed: () => pushPage(
                        context,
                        DetailPage(state: state, repo: repo),
                      ),
                    );
                  },
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: TonalButton(
                    label: _loggingOut ? '退出中…' : '退出登录',
                    onPressed: _loggingOut
                        ? null
                        : () async {
                            setState(() => _loggingOut = true);
                            try {
                              final ok = await state.logoutGithub();
                              if (context.mounted) {
                                showBanner(
                                  context,
                                  ok ? '已退出登录，本地收藏保留' : '已退出，但本地登录凭据删除失败，请重试',
                                  error: !ok,
                                );
                              }
                            } finally {
                              if (mounted) {
                                setState(() => _loggingOut = false);
                              }
                            }
                          },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
