// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（Device Flow）+「我的」页。
/// 未登录不显示「我的」标签也不占位，登录入口在设置主页；
/// 登录后收藏=星标，退出后「我的」立即消失回主页，本地收藏保留。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/accelerator.dart';
import '../engine/api.dart';
import '../engine/github_auth.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'browser.dart';
import 'common.dart';
import 'detail.dart';
import 'glyphs.dart';
import 'l10n.dart';

/// 登录流程：申请码 → 显示 userCode → 打开浏览器授权 → 轮询换 Token。
/// sheet 被划掉/关闭（含下滑手势）即真取消轮询；成功/失败只关
/// 还开着的 sheet，绝不误 pop 底层页面。
bool _loginInProgress = false;

Future<void> showGithubLogin(
  BuildContext context,
  AppState state, {
  bool starPrompt = true,
}) async {
  if (_loginInProgress) return;
  _loginInProgress = true;
  try {
    await _showGithubLogin(context, state, starPrompt: starPrompt);
  } finally {
    _loginInProgress = false;
  }
}

/// 登录半屏：点按立即打开，申请登录码在半屏内进行并显示加载态；
/// 初次安装时 GitHub 直连慢/失败也不再表现为「点按打不开」，
/// 失败在半屏内明示并可重试。关闭半屏即真取消申请与轮询。
class _GithubLoginSheet extends StatefulWidget {
  const _GithubLoginSheet({required this.state});
  final AppState state;
  @override
  State<_GithubLoginSheet> createState() => _GithubLoginSheetState();
}

class _GithubLoginSheetState extends State<_GithubLoginSheet> {
  DeviceFlowSession? _session;
  String? _error;
  bool _cancelled = false;
  bool _finished = false;
  bool _browserOpen = false;
  Route<dynamic>? _route;
  bool _closed = false;
  String _stage = '';
  Timer? _codeBannerTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route ??= ModalRoute.of(context);
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _stopCodeBanner();
    _cancelled = true;
    if (!_finished) GithubAuth.instance.cancelPolling();
    super.dispose();
  }

  void _close((String, bool)? result) {
    if (!mounted || _closed) return;
    _closed = true;
    final nav = Navigator.of(context);
    final route = _route;
    // 按 route 身份关闭：只关登录半屏自己，绝不误 pop 底层页。
    // 内部授权页还叠在上面时先关它，再关本 route。
    if (route == null || !route.isActive) return;
    if (_browserOpen && !route.isCurrent) nav.pop();
    if (route.isCurrent) {
      nav.pop(result);
    } else if (route.isActive) {
      nav.removeRoute(route, result);
    }
  }

  void _cancel() {
    _stopCodeBanner();
    _cancelled = true;
    GithubAuth.instance.cancelPolling();
    _close(null);
  }

  void _setStage(String stage) {
    if (!mounted || _cancelled) return;
    setState(() => _stage = stage);
  }

  /// 登录连不上提示（与安卓同口径）：按当前加速状态给对
  /// 说法——已开全部加速时不写死「切换加速器」，应换线路/
  /// 换网络；安全档/关加速时登录直连，提示开全部加速。
  String get _loginNetworkHint {
    final s = widget.state.settings;
    if (!s.accelEnabled) {
      return tr(
        '提示：当前网络连接 GitHub 登录服务器不畅，登录走的是直连。可到「设置 → 下载与更新」开启 GitHub 加速（全部加速）后重试，或换一个网络再试。',
        'Tip: this network cannot reach the GitHub sign-in server well and sign-in is direct. Enable GitHub acceleration (Full) in Settings → Download & updates and retry, or try another network.',
      );
    }
    if (s.accelMode != accelModeFull) {
      return tr(
        '提示：当前为安全档，登录不走加速线路、直连 GitHub。连不上时可到「设置 → 下载与更新」把加速档位切到「全部加速」后重试，或换一个网络再试。',
        'Tip: Safe mode keeps sign-in direct without acceleration routes. If it cannot connect, switch the acceleration mode to Full in Settings → Download & updates and retry, or try another network.',
      );
    }
    return tr(
      '提示：已开启全部加速，登录码由加速线路与直连同时尝试。长时间没反应多半是当前线路与网络都不通，可到「设置 → 下载与更新 → 加速线路与优先级」换一条线路靠前，或换一个网络后重试。',
      'Tip: Full acceleration is on; the sign-in code is requested via routes and direct at once. If nothing happens for a while, the current routes and network are likely unreachable — move another route to the front in Settings → Download & updates → Acceleration routes, or retry on another network.',
    );
  }

  /// 授权码顶部横幅：只用组件库 BannerHost（iOS 通知横幅
  /// 同款），不自绘灵动岛/悬浮窗。单条最长显示 6 秒，等待
  /// 授权期间每 5 秒重发同一条（组件内合并并重置计时），
  /// 授权页打开后代码仍在顶部可见；点横幅复制代码。关掉
  /// 授权浏览器/取消/完成/失败立即停重发（见 _stopCodeBanner
  /// 调用点）；当前一条由组件计时自行消失（prism_ui 横幅
  /// 无 dismissText API，无法强制立即撤下，顺延组件层）。
  void _showCodeBanner(String code) {
    if (!mounted || _cancelled || _finished) return;
    showBanner(
      context,
      tr('GitHub 授权码：$code', 'GitHub authorization code: $code'),
      actionLabel: tr('复制', 'Copy'),
      onAction: () async {
        await Clipboard.setData(ClipboardData(text: code));
        if (mounted) showBanner(context, tr('代码已复制', 'Code copied'));
      },
    );
  }

  void _startCodeBanner(String code) {
    _codeBannerTimer?.cancel();
    _showCodeBanner(code);
    _codeBannerTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _showCodeBanner(code),
    );
  }

  void _stopCodeBanner() {
    _codeBannerTimer?.cancel();
    _codeBannerTimer = null;
  }

  Future<void> _start() async {
    if (mounted) {
      setState(() {
        _session = null;
        _error = null;
        _stage = tr(
          '正在申请登录码（加速线路与直连同时尝试）…',
          'Requesting sign-in code (routes and direct at once)…',
        );
      });
    }
    _stopCodeBanner();
    try {
      final session = await GithubAuth.instance.startDeviceFlow(
        onStage: _setStage,
      );
      if (_cancelled || !mounted) return;
      setState(() {
        _session = session;
        _stage = tr('等待授权…', 'Waiting for authorization…');
      });
      _startCodeBanner(session.userCode);
      final token = await GithubAuth.instance.pollToken(
        session,
        cancelled: () => _cancelled,
        onStage: _setStage,
      );
      // 拿到 Token 后用户已关半屏：尊重取消，不悄悄完成登录。
      if (_cancelled) return;
      _setStage(
        tr(
          '已授权，正在读取账号并同步星标…',
          'Authorized; loading account and syncing stars…',
        ),
      );
      final result = await widget.state.completeGithubLogin(token);
      // 落 Token/同步期间用户关了半屏：仅真新增账号才
      // 撤销退出；同号添加本就已保存，退出会误删原账号，
      // 不撤销。当前账号已不是刚登录的这个（期间换号）
      // 时也不误退别人的账号。
      if (_cancelled) {
        _finished = true;
        if (result.login.isNotEmpty &&
            !result.alreadyExisted &&
            widget.state.githubUser?.login.toLowerCase() ==
                result.login.toLowerCase()) {
          await widget.state.logoutGithub();
        }
        return;
      }
      _stopCodeBanner();
      _finished = true;
      // 代次变化（期间退出/换号）时不报「已登录」假成功；
      // 同号添加明示未新增、已切换，不假报新增了一个账号。
      final current = widget.state.isLoggedIn
          ? widget.state.githubUser?.login
          : null;
      final settled =
          result.login.isNotEmpty &&
          current != null &&
          current.toLowerCase() == result.login.toLowerCase();
      _close((
        !settled
            ? tr('登录状态已变化，请重新登录', 'Login state changed; please sign in again')
            : result.alreadyExisted
            ? tr(
                '该账号已存在，未新增，已切换到 @${result.login}',
                'That account already exists; nothing added, switched to @${result.login}',
              )
            : tr('已登录 ${result.login}', 'Logged in as ${result.login}'),
        !settled,
      ));
    } catch (e) {
      _stopCodeBanner();
      if (_cancelled || !mounted) return;
      // 申请码/轮询失败留在半屏内明示并可重试，不关掉装没事。
      setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final error = _error;
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: IconButton(
            onPressed: _cancel,
            icon: const GlyphIcon(Glyphs.close),
            tooltip: tr('关闭', 'Close'),
          ),
          title: Text(tr('登录 GitHub', 'Sign in to GitHub')),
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
                if (error != null) ...[
                  Text(error),
                  const SizedBox(height: 12),
                  Text(_loginNetworkHint),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _start,
                    child: Text(tr('重试', 'Retry')),
                  ),
                  const SizedBox(height: 8),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ] else if (session == null) ...[
                  const Center(child: ActivityIndicator()),
                  const SizedBox(height: 12),
                  Center(child: Text(_stage)),
                  const SizedBox(height: 12),
                  Text(_loginNetworkHint),
                  const SizedBox(height: 12),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ] else ...[
                  Text(
                    tr(
                          '点下方按钮在软件内打开授权页，输入下面的代码完成授权；',
                          'Click the button below to open the authorization page in the software, enter the code below to complete the authorization;',
                        ) +
                        tr(
                          '软件内打不开时可用系统浏览器授权。',
                          'If the software cannot be opened, you can use the system browser to authorize it.',
                        ) +
                        tr(
                          '授权后收藏就是 GitHub 星标；Token 只存本机加密存储。',
                          'After authorization, favorites become GitHub stars; the token is kept only in local encrypted storage.',
                        ) +
                        '\n${GithubAuth.scopeDescription}',
                  ),
                  const SizedBox(height: 20),
                  Center(
                    child: Semantics(
                      button: true,
                      label: tr(
                        '复制登录代码 ${session.userCode}',
                        'Copy login code ${session.userCode}',
                      ),
                      onTap: () async {
                        await Clipboard.setData(
                          ClipboardData(text: session.userCode),
                        );
                        if (context.mounted) {
                          showBanner(context, tr('代码已复制', 'Code copied'));
                        }
                      },
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () async {
                          await Clipboard.setData(
                            ClipboardData(text: session.userCode),
                          );
                          if (context.mounted) {
                            showBanner(context, tr('代码已复制', 'Code copied'));
                          }
                        },
                        child: GlassSurface(
                          radius: 18,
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
                  Center(child: Text(tr('点代码可复制', 'Click code to copy'))),
                  const SizedBox(height: 20),
                  // 优先内部浏览器：授权页半屏叠在登录 sheet 上，
                  // 授权完下滑关闭即回登录页，轮询不中断；
                  // 内部打不开时下方系统浏览器回退。
                  FilledButton(
                    onPressed: () async {
                      _browserOpen = true;
                      _startCodeBanner(session.userCode);
                      try {
                        await openWeb(
                          context,
                          widget.state,
                          GithubAuth.instance.verificationUrl(session),
                          title: tr('GitHub 授权', 'GitHub authorization'),
                          forceBuiltIn: true,
                        );
                      } finally {
                        _browserOpen = false;
                        // 关闭授权浏览器后横幅立即停重发消失；
                        // 登录半屏里仍有大号授权码可看/复制。
                        _stopCodeBanner();
                      }
                    },
                    child: Text(tr('在软件内授权', 'Authorize within the software')),
                  ),
                  const SizedBox(height: 8),
                  AppTonalButton(
                    label: tr('用系统浏览器授权', 'Authorize using system browser'),
                    onPressed: () => PlatformBridge.instance.openUrlChooser(
                      session.verificationUri,
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Center(child: ActivityIndicator()),
                  const SizedBox(height: 8),
                  Center(child: Text(_stage)),
                  const SizedBox(height: 12),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> _showGithubLogin(
  BuildContext context,
  AppState state, {
  bool starPrompt = true,
}) async {
  // 用根 Navigator 的 context 弹后续半屏：登录成功后标签栏
  // 多出「我的」、原页面可能重建/卸载，旧 context 失效会让
  // 星标弹窗静默不弹（与安卓同修复）。
  final rootContext = Navigator.of(context, rootNavigator: true).context;
  final result = await showSheet<(String, bool)>(
    context: rootContext,
    builder: (_) => _GithubLoginSheet(state: state),
  );
  if (result != null && rootContext.mounted) {
    showBanner(rootContext, result.$1, error: result.$2);
  }
  // 显式登录成功后必弹星标弹窗（lhj 定版，不加开关）：
  // 已星标时第 1 页显示已星标状态，不再因已星标且无本地
  // 收藏就整弹窗不出现；启动恢复登录态不弹。弹窗两页：
  // 第 1 页给 GitApps 点星标，第 2 页本地收藏一键加入星标。
  if (starPrompt &&
      result != null &&
      !result.$2 &&
      rootContext.mounted &&
      state.isLoggedIn) {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (rootContext.mounted && state.isLoggedIn) {
      await showStarGitAppsSheet(rootContext, state, initialPage: 0);
    }
  }
}

/// 登录后自动弹出的星标半屏（两页，lhj 2026-12-24 定版）：
/// 第 1 页给 GitApps 点星标（品牌标 + 星标主按钮 + 下一页）；
/// 第 2 页收藏一键加入星标——本地独有收藏逐个可勾选、默认全选，
/// 点一次全部真打 GitHub 星标接口，进度/成功/失败如实反馈，
/// 失败的保留勾选可重试，不假成功。完全自愿、不解锁任何功能，
/// 无设置开关。收藏页入口直接落在第 2 页。
Future<void> showStarGitAppsSheet(
  BuildContext context,
  AppState state, {
  int initialPage = 0,
}) {
  return showSheet<void>(
    context: context,
    builder: (_) => _StarGitAppsSheet(state: state, initialPage: initialPage),
  );
}

class _StarGitAppsSheet extends StatefulWidget {
  const _StarGitAppsSheet({required this.state, this.initialPage = 0});
  final AppState state;
  final int initialPage;
  @override
  State<_StarGitAppsSheet> createState() => _StarGitAppsSheetState();
}

class _StarGitAppsSheetState extends State<_StarGitAppsSheet> {
  bool _busy = false;
  late bool _done = widget.state.isStarred('lhjyxy/GitApps');
  String? _error;

  /// 当前页：0=给 GitApps 点星标，1=收藏一键加入星标。
  late int _page = widget.initialPage == 1 ? 1 : 0;

  /// 第 2 页勾选集（fullName 小写），默认全选本地独有收藏。
  late final Set<String> _selected = {
    for (final r in widget.state.localOnlyFavorites) r.fullName.toLowerCase(),
  };
  bool _batchBusy = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String? _batchError;
  bool _batchFinished = false;

  /// 一键把勾选的本地收藏加入星标：逐个真打接口（串行防
  /// 限流/落盘竞态），成功的即时从待加入列表消失，失败的
  /// 保留勾选并明示个数，可直接重试。手动点按才执行，
  /// 登录本身绝不自动星标任何仓库。
  Future<void> _starSelected() async {
    if (_batchBusy) return;
    final targets = widget.state.localOnlyFavorites
        .where((r) => _selected.contains(r.fullName.toLowerCase()))
        .toList();
    if (targets.isEmpty) return;
    setState(() {
      _batchBusy = true;
      _batchDone = 0;
      _batchTotal = targets.length;
      _batchError = null;
      _batchFinished = false;
    });
    var failed = 0;
    String? firstError;
    for (final repo in targets) {
      if (!mounted) return;
      final error = await widget.state.ensureStarred(repo);
      if (!mounted) return;
      if (error == null) {
        _selected.remove(repo.fullName.toLowerCase());
      } else {
        failed++;
        firstError ??= error;
      }
      setState(() => _batchDone++);
    }
    if (!mounted) return;
    setState(() {
      _batchBusy = false;
      _batchFinished = failed == 0;
      _batchError = failed == 0
          ? null
          : tr(
              '$failed 个加入星标失败，已保留勾选可重试：$firstError',
              '$failed failed to star; kept selected for retry: $firstError',
            );
    });
    if (failed == 0) tapHaptic();
  }

  Future<void> _star() async {
    if (_busy || _done) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repo = await Api.instance.repo('lhjyxy', 'GitApps');
      final error = await widget.state.ensureStarred(repo);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _done = error == null;
        _error = error;
      });
      if (error == null) tapHaptic();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = tr('星标失败：$e', 'Star failed: $e');
      });
    }
  }

  /// 页码指示：两点 + 1/2，仅指示不点按（导航只有下一页/完成）。
  Widget _pageIndicator(BuildContext context) {
    final scheme = context.colorScheme;
    Widget dot(int page) => Semantics(
      selected: _page == page,
      label: tr('第 ${page + 1} 页', 'Page ${page + 1}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Container(
          width: _page == page ? 22 : 8,
          height: 8,
          decoration: BoxDecoration(
            color: _page == page
                ? scheme.primary
                : scheme.onSurfaceVariant.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(4),
          ),
        ),
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        dot(0),
        dot(1),
        const SizedBox(width: 8),
        Text(
          '${_page + 1}/2',
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }

  /// 第 1 页：给 GitApps 点星标（原单页内容，按钮改为可去第 2 页）。
  List<Widget> _firstPage(BuildContext context) {
    final scheme = context.colorScheme;
    final login = widget.state.githubUser?.login ?? '';
    final pending = widget.state.localOnlyFavorites.length;
    return [
      Center(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            const BrandMark(size: 84),
            Positioned(
              right: -10,
              bottom: -6,
              child: GlassSurface(
                width: 34,
                height: 34,
                radius: 999,
                color: scheme.primary,
                tint: scheme.primary,
                child: Center(
                  child: GlyphIcon(
                    AppGlyphs.star,
                    size: 19,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      Text(
        _done
            ? tr('已星标，感谢支持！', 'Starred, thank you!')
            : tr('登录成功，给 GitApps 点个星标吧', 'Signed in — star GitApps'),
        textAlign: TextAlign.center,
        style: AppTextStyle.title3.of(context),
      ),
      const SizedBox(height: 8),
      Text(
        _done
            ? tr(
                '星标已同步到 GitHub，可随时在仓库详情取消。',
                'The star is synced to GitHub; unstar anytime in repository details.',
              )
            : tr(
                '用${login.isEmpty ? '' : ' @$login'} 的账号给 '
                    'lhjyxy/GitApps 点星标，完全自愿，'
                    '不解锁任何功能，不点也不影响使用。',
                'Star lhjyxy/GitApps${login.isEmpty ? '' : ' as @$login'}. '
                    'Entirely voluntary, unlocks nothing, '
                    'and skipping changes nothing.',
              ),
        textAlign: TextAlign.center,
        style: AppTextStyle.subheadline
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant),
      ),
      if (_error != null) ...[
        const SizedBox(height: 14),
        Text(
          _error!,
          textAlign: TextAlign.center,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.error),
        ),
      ],
      const SizedBox(height: 22),
      if (_done)
        FilledButton(
          onPressed: () => setState(() => _page = 1),
          child: Text(
            pending > 0
                ? tr(
                    '下一页：$pending 个收藏一键加入星标',
                    'Next: star $pending favorites at once',
                  )
                : tr('下一页', 'Next'),
          ),
        )
      else
        FilledButton(
          onPressed: _busy ? null : _star,
          child: _busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ActivityIndicator(),
                    const SizedBox(width: 10),
                    Text(tr('星标中…', 'Starring…')),
                  ],
                )
              : Text(
                  _error == null
                      ? tr('给 GitApps 点星标', 'Star GitApps')
                      : tr('重试星标', 'Retry starring'),
                ),
        ),
      const SizedBox(height: 8),
      if (!_done)
        AppTonalButton(
          label: pending > 0
              ? tr(
                  '下一页：$pending 个收藏一键加入星标',
                  'Next: star $pending favorites at once',
                )
              : tr('下一页', 'Next'),
          onPressed: _busy ? null : () => setState(() => _page = 1),
        ),
    ];
  }

  /// 第 2 页：收藏一键加入星标。本地独有收藏逐个勾选（默认全选），
  /// 一键全部真加入；已星标的不出现在此列，成功的即时消失。
  List<Widget> _secondPage(BuildContext context) {
    final scheme = context.colorScheme;
    final login = widget.state.githubUser?.login ?? '';
    final items = widget.state.localOnlyFavorites;
    final selectedCount = items
        .where((r) => _selected.contains(r.fullName.toLowerCase()))
        .length;
    final allSelected = items.isNotEmpty && selectedCount == items.length;
    return [
      Text(
        tr('收藏一键加入星标', 'Star your favorites at once'),
        textAlign: TextAlign.center,
        style: AppTextStyle.title3.of(context),
      ),
      const SizedBox(height: 8),
      Text(
        items.isEmpty
            ? tr(
                '没有待加入星标的本地收藏，收藏都已同步到 GitHub。',
                'No local favorites waiting; all are already starred on GitHub.',
              )
            : tr(
                '这 ${items.length} 个收藏还没加入${login.isEmpty ? '' : ' @$login'} 的 GitHub 星标，'
                    '勾选后一键全部加入；不勾选的保留本地收藏，不影响使用。',
                'These ${items.length} favorites are not yet GitHub stars${login.isEmpty ? '' : ' for @$login'}. '
                    'Select and star them all at once; unselected ones stay local favorites.',
              ),
        textAlign: TextAlign.center,
        style: AppTextStyle.subheadline
            .of(context)
            .copyWith(color: scheme.onSurfaceVariant),
      ),
      if (items.isNotEmpty) ...[
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Text(
                tr(
                  '已选 $selectedCount / ${items.length}',
                  'Selected $selectedCount / ${items.length}',
                ),
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
            TextButton(
              onPressed: _batchBusy
                  ? null
                  : () => setState(() {
                      if (allSelected) {
                        _selected.clear();
                      } else {
                        _selected.addAll(
                          items.map((r) => r.fullName.toLowerCase()),
                        );
                      }
                    }),
              child: Text(
                allSelected ? tr('全不选', 'Select none') : tr('全选', 'Select all'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // 懒构建：收藏再多也只建可见行，整表 Column 是闪退源。
        SizedBox(
          height: items.length > 5 ? 380 : items.length * 76.0,
          child: ListView.builder(
            itemCount: items.length,
            itemBuilder: (context, index) {
              final repo = items[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  onPressed: _batchBusy
                      ? null
                      : () {
                          tapHaptic();
                          setState(() {
                            final key = repo.fullName.toLowerCase();
                            if (!_selected.remove(key)) _selected.add(key);
                          });
                        },
                  child: Row(
                    children: [
                      Avatar(
                        url: repo.ownerAvatar,
                        size: 40,
                        radius: 12,
                        cacheable: true,
                      ),
                      const SizedBox(width: 12),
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
                                  .copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // 勾选圈：选中主色实心星标，未选描边空圈。
                      GlassSurface(
                        width: 30,
                        height: 30,
                        radius: 999,
                        color: _selected.contains(repo.fullName.toLowerCase())
                            ? scheme.primary
                            : null,
                        tint: _selected.contains(repo.fullName.toLowerCase())
                            ? scheme.primary
                            : null,
                        border: Border.all(
                          color: _selected.contains(repo.fullName.toLowerCase())
                              ? scheme.primary
                              : scheme.onSurfaceVariant.withValues(alpha: 0.5),
                          width: 1.6,
                        ),
                        child: _selected.contains(repo.fullName.toLowerCase())
                            ? Center(
                                child: GlyphIcon(
                                  AppGlyphs.star,
                                  size: 16,
                                  color: scheme.onPrimary,
                                ),
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
      if (_batchError != null) ...[
        const SizedBox(height: 6),
        Text(
          _batchError!,
          textAlign: TextAlign.center,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.error),
        ),
      ],
      if (_batchFinished && items.isEmpty) ...[
        const SizedBox(height: 6),
        Text(
          tr('已全部加入星标，感谢支持！', 'All starred, thank you!'),
          textAlign: TextAlign.center,
          style: AppTextStyle.subheadline.of(context),
        ),
      ],
      const SizedBox(height: 14),
      if (items.isNotEmpty)
        FilledButton(
          onPressed: _batchBusy || selectedCount == 0 ? null : _starSelected,
          child: _batchBusy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ActivityIndicator(),
                    const SizedBox(width: 10),
                    Text(
                      tr(
                        '加入星标中 $_batchDone/$_batchTotal…',
                        'Starring $_batchDone/$_batchTotal…',
                      ),
                    ),
                  ],
                )
              : Text(
                  _batchError == null
                      ? tr(
                          '一键加入星标（$selectedCount）',
                          'Star selected ($selectedCount)',
                        )
                      : tr(
                          '重试加入星标（$selectedCount）',
                          'Retry starring ($selectedCount)',
                        ),
                ),
        ),
      if (items.isNotEmpty) const SizedBox(height: 8),
      AppTonalButton(
        label: tr('完成', 'Done'),
        onPressed: _batchBusy ? null : () => Navigator.of(context).pop(),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          title: Text(
            _page == 0
                ? tr('给 GitApps 点个星标', 'Star GitApps')
                : tr('收藏一键加入星标', 'Star your favorites'),
          ),
          centerTitle: true,
        ),
      ),
      body: SectionsView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageIndicator(context),
                const SizedBox(height: 10),
                // 切页淡入淡出，不整屏跳变；减动画由库内 AnimatedSwitcher 口径。
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: Column(
                    key: ValueKey(_page),
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _page == 0
                        ? _firstPage(context)
                        : _secondPage(context),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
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
  bool _refreshing = false;
  String? _switchingLogin;

  AppState get state => widget.state;

  /// 真刷新：同步账号资料（头像/简介/粉丝等）+ 星标，如实反馈。
  /// 在内置浏览器改完资料回来下拉刷新即更新。
  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      // 两步各自记错误：后一步成功会清 authError，
      // 不能把前一步失败抹掉假报全同步成功。
      await state.syncStarred();
      final starError = state.authError;
      await state.refreshGithubProfile();
      final profileError = state.authError;
      if (!mounted) return;
      final error = starError ?? profileError;
      showBanner(
        context,
        error == null
            ? tr('账号与星标已同步', 'Account and star have been synchronized')
            : tr('同步失败：$error', 'Sync failed: $error'),
        error: error != null,
      );
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  /// 退出当前账号先确认：只删当前账号，有其它已保存账号
  /// 自动切换过去；本地收藏保留。
  Future<void> _logout() async {
    if (_loggingOut) return;
    final current = state.githubUser?.login ?? '';
    final others = state.githubAccounts.length - 1;
    final confirmed = await showConfirmDialog(
      context,
      title: tr('退出当前账号？', 'Sign out of current account?'),
      body: others > 0
          ? tr(
              '将退出 @$current 并自动切换到下一个已保存账号；本地收藏不会删除。',
              'Sign out of @$current and switch to the next saved account; local favorites are kept.',
            )
          : tr(
              '退出后「我的」标签消失，收藏回到本地收藏，已收藏内容不会删除。',
              'After signing out, the "My" tab disappears and favorites become local; nothing is deleted.',
            ),
      confirmLabel: tr('退出当前账号', 'Sign out'),
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _loggingOut = true);
    try {
      final ok = await state.logoutGithub();
      if (mounted) {
        final now = state.githubUser?.login;
        showBanner(
          context,
          ok
              ? (now == null
                    ? tr('已退出登录，本地收藏保留', 'Logged out, local favorites retained')
                    : tr(
                        '已退出 @$current，已切换到 @$now',
                        'Signed out of @$current, switched to @$now',
                      ))
              : tr(
                  '已退出，但该账号凭据删除失败；请重新添加该账号后再退出一次',
                  'Signed out, but deleting that account credential failed; add it again and sign out once more',
                ),
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  /// 退出全部账号先确认：清全部已保存账号与本机凭据，
  /// 本地收藏保留，GitHub 账号本身不受影响。仅账号数
  /// 大于 1 时显示入口（单账号用退出当前账号即可）。
  Future<void> _logoutAll() async {
    if (_loggingOut) return;
    final count = state.githubAccounts.length;
    final confirmed = await showConfirmDialog(
      context,
      title: tr('退出全部账号？', 'Sign out of all accounts?'),
      body: tr(
        '将退出全部 $count 个已保存账号，并删除本机保存的全部登录凭据；「我的」标签消失，收藏回到本地收藏，已收藏内容不会删除。GitHub 账号本身不受影响。',
        'Sign out of all $count saved accounts and delete every saved credential on this device; the "My" tab disappears and favorites become local, nothing is deleted. The GitHub accounts themselves are unaffected.',
      ),
      confirmLabel: tr('退出全部账号', 'Sign out of all'),
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _loggingOut = true);
    try {
      final ok = await state.logoutAllGithub();
      if (mounted) {
        showBanner(
          context,
          ok
              ? tr(
                  '已退出全部账号，本地收藏保留',
                  'Signed out of all accounts, local favorites retained',
                )
              : tr(
                  '已退出全部账号，但部分凭据删除失败；请重新添加对应账号后再退出一次',
                  'Signed out of all accounts, but deleting some credentials failed; add those accounts again and sign out once more',
                ),
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  Future<void> _switchAccount(String login) async {
    if (_switchingLogin != null) return;
    setState(() => _switchingLogin = login);
    try {
      final error = await state.switchGithubAccount(login);
      if (!mounted) return;
      showBanner(
        context,
        error ?? tr('已切换到 @$login', 'Switched to @$login'),
        error: error != null,
      );
    } finally {
      if (mounted) setState(() => _switchingLogin = null);
    }
  }

  Future<void> _removeAccount(String login) async {
    final confirmed = await showConfirmDialog(
      context,
      title: tr('移除账号 @$login？', 'Remove account @$login?'),
      body: tr(
        '只删除本机保存的该账号登录凭据，不影响 GitHub 账号本身；本地收藏保留。',
        'Only deletes the saved credential on this device; the GitHub account itself is unaffected and local favorites are kept.',
      ),
      confirmLabel: tr('移除', 'Remove'),
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    final ok = await state.removeGithubAccount(login);
    if (!mounted) return;
    showBanner(
      context,
      ok
          ? tr('已移除 @$login', 'Removed @$login')
          : tr(
              '已移除 @$login，但凭据删除失败',
              'Removed @$login, but credential deletion failed',
            ),
      error: !ok,
    );
  }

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
        // 只有缓存资料、没有 Token 不是真登录：不展示账号页假状态。
        if (user == null || !state.isLoggedIn) {
          return EmptyState(
            glyph: AppGlyphs.star,
            title: tr('未登录', 'Not signed in'),
            subtitle: tr(
              '登录后收藏就是 GitHub 星标',
              'After logging in, the collection will be a GitHub star.',
            ),
            actionLabel: tr('登录 GitHub', 'Sign in to GitHub'),
            onAction: () => showGithubLogin(context, state),
          );
        }
        final items = state.favorites.values.toList()
          ..sort(
            (a, b) =>
                a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
          );
        final scheme = context.colorScheme;
        return RefreshScrollView(
          controller: _scroll,
          semanticChildCount: items.length,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          label: tr('下拉刷新', 'Pull to refresh'),
          refreshingLabel: tr('同步账号与星标中', 'Synchronizing account and stars'),
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: SliverMainAxisGroup(
            slivers: [
              // 顶部栏避让：原 padding 只有 12，标题「我的」压住账号卡
              // （截图重叠根因）；与收藏页同走 contentTopPadding。
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    context.contentTopPadding,
                    16,
                    4,
                  ),
                  child: Card(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Avatar(
                              url: user.avatarUrl,
                              cacheable: true,
                              size: 64,
                              radius: 20,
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
                                  const SizedBox(height: 2),
                                  Text(
                                    '@${user.login}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.subheadline
                                        .of(context)
                                        .copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                  ),
                                  const SizedBox(height: 8),
                                  MetaChip(
                                    // 同步中只在真刷新时显示；失败如实标，
                                    // 平时不恒挂「同步中」假状态。
                                    label: _refreshing
                                        ? tr('星标同步中', 'Star sync in progress')
                                        : state.authError != null
                                        ? tr(
                                            '同步失败，下拉重试',
                                            'Sync failed; pull to retry',
                                          )
                                        : tr('已登录', 'Signed in'),
                                    emphasized: true,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Semantics(
                              button: true,
                              enabled: !_refreshing,
                              label: tr('同步账号与星标', 'Sync accounts and stars'),
                              onTap: _refreshing ? null : _refresh,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _refreshing ? null : _refresh,
                                child: GlassSurface(
                                  width: 44,
                                  height: 44,
                                  radius: 999,
                                  child: Center(
                                    child: _refreshing
                                        ? const ActivityIndicator()
                                        : GlyphIcon(
                                            AppGlyphs.refresh,
                                            size: 20,
                                            color: scheme.primary,
                                          ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        // 简介真数据；未填写如实提示并可去编辑。
                        Text(
                          user.bio.isEmpty
                              ? tr(
                                  '暂未填写简介',
                                  'No introduction has been filled in yet',
                                )
                              : user.bio,
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(
                                color: user.bio.isEmpty
                                    ? scheme.onSurfaceVariant
                                    : null,
                              ),
                        ),
                        if (user.company.isNotEmpty)
                          _DetailRow(
                            label: tr('公司', 'Company'),
                            value: user.company,
                          ),
                        if (user.location.isNotEmpty)
                          _DetailRow(
                            label: tr('所在地', 'Location'),
                            value: user.location,
                          ),
                        if (user.blog.isNotEmpty)
                          _DetailRow(
                            label: tr('网站', 'Website'),
                            value: user.blog,
                          ),
                        if (user.email.isNotEmpty)
                          _DetailRow(
                            label: tr('邮箱', 'Email'),
                            value: user.email,
                          ),
                        if (user.twitterUsername.isNotEmpty)
                          _DetailRow(
                            label: 'X',
                            value: '@${user.twitterUsername}',
                          ),
                        const SizedBox(height: 16),
                        // 账号详细数据（GitHub /user 真数据 + 本地星标数）。
                        Row(
                          children: [
                            _StatCell(
                              label: tr('粉丝', 'Fans'),
                              value: '${user.followers}',
                            ),
                            _StatCell(
                              label: tr('关注', 'Follow'),
                              value: '${user.following}',
                            ),
                            _StatCell(
                              label: tr('公开仓库', 'Public repository'),
                              value: '${user.publicRepos}',
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            _StatCell(
                              label: tr('公开 Gist', 'Public Gist'),
                              value: '${user.publicGists}',
                            ),
                            _StatCell(
                              // 列表含本地收藏镜像，计数不冒充纯 GitHub 星标数。
                              label: tr('星标/收藏', 'Stars/favorites'),
                              value: '${items.length}',
                            ),
                            _StatCell(
                              label: tr('加入 GitHub', 'Join GitHub'),
                              value: _joinedDate(user.createdAt),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        // 修改走内置浏览器 GitHub 官方设置页（头像/名称/
                        // 简介等都在此页改），不受内置浏览器开关影响。
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                onPressed: () => openWeb(
                                  context,
                                  state,
                                  'https://github.com/settings/profile',
                                  title: tr(
                                    '编辑 GitHub 资料',
                                    'Edit GitHub profile',
                                  ),
                                  forceBuiltIn: true,
                                ),
                                child: Text(tr('编辑资料', 'Edit profile')),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AppTonalButton(
                                label: tr('GitHub 主页', 'GitHub Home Page'),
                                onPressed: () => openWeb(
                                  context,
                                  state,
                                  user.htmlUrl.isEmpty
                                      ? 'https://github.com/${user.login}'
                                      : user.htmlUrl,
                                  title: tr('GitHub 主页', 'GitHub Home Page'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: AppTonalButton(
                                label: tr('账号设置', 'Account settings'),
                                onPressed: () => openWeb(
                                  context,
                                  state,
                                  'https://github.com/settings',
                                  title: tr(
                                    'GitHub 账号设置',
                                    'GitHub account settings',
                                  ),
                                  forceBuiltIn: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          tr(
                            '头像、名称、简介在内置浏览器修改，回来下拉刷新同步',
                            'The avatar, name, and introduction can be modified in the built-in browser. Come back and pull down to refresh and synchronize.',
                          ),
                          textAlign: TextAlign.center,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SectionTitle(
                  title: tr('账号管理', 'Accounts'),
                  subtitle: tr(
                    '共 ${state.githubAccounts.length} 个已保存账号，点按切换',
                    '${state.githubAccounts.length} saved account(s); tap to switch',
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final account in state.githubAccounts) ...[
                        Card(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          onPressed:
                              account.login.toLowerCase() ==
                                      user.login.toLowerCase() ||
                                  _switchingLogin != null
                              ? null
                              : () => _switchAccount(account.login),
                          child: Row(
                            children: [
                              Avatar(
                                url: account.avatarUrl,
                                cacheable: true,
                                size: 44,
                                radius: 14,
                                fallbackGlyph: AppGlyphs.person,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      account.name.isEmpty
                                          ? account.login
                                          : account.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyle.headline.of(context),
                                    ),
                                    Text(
                                      account.login.toLowerCase() ==
                                              user.login.toLowerCase()
                                          ? tr(
                                              '@${account.login} · 当前账号',
                                              '@${account.login} · Current',
                                            )
                                          : '@${account.login}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyle.footnote
                                          .of(context)
                                          .copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_switchingLogin == account.login)
                                const ActivityIndicator()
                              else if (account.login.toLowerCase() !=
                                  user.login.toLowerCase())
                                TextButton(
                                  onPressed: () =>
                                      _removeAccount(account.login),
                                  child: Text(tr('移除', 'Remove')),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      AppTonalButton(
                        label: tr('添加账号', 'Add account'),
                        onPressed: () => showGithubLogin(context, state),
                      ),
                      const SizedBox(height: 8),
                      AppTonalButton(
                        label: _loggingOut
                            ? tr('退出中…', 'Exiting…')
                            : tr('退出当前账号', 'Sign out of current account'),
                        onPressed: _loggingOut ? null : _logout,
                      ),
                      if (state.githubAccounts.length > 1) ...[
                        const SizedBox(height: 8),
                        AppTonalButton(
                          label: _loggingOut
                              ? tr('退出中…', 'Exiting…')
                              : tr('退出全部账号', 'Sign out of all accounts'),
                          onPressed: _loggingOut ? null : _logoutAll,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: SectionTitle(
                  title: tr('我的星标/收藏', 'My stars/favorites'),
                  subtitle: items.isEmpty
                      ? tr(
                          '下拉刷新同步 GitHub 星标',
                          'Pull down to refresh and synchronize GitHub stars',
                        )
                      : tr(
                          '共 ${items.length} 个仓库，下拉刷新同步',
                          'There are ${items.length} repositorys in total, pull down to refresh and synchronize',
                        ),
                ),
              ),
              if (items.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(32, 8, 32, 32),
                    child: Column(
                      children: [
                        GlyphIcon(
                          AppGlyphs.star,
                          size: 34,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          tr('还没有星标/收藏', 'No stars/favorites yet'),
                          style: AppTextStyle.headline.of(context),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          tr(
                            '去发现页给仓库点星标，登录状态下会同步到 GitHub',
                            'Star a repository on Discover; while signed in it syncs to GitHub.',
                          ),
                          textAlign: TextAlign.center,
                          style: AppTextStyle.footnote
                              .of(context)
                              .copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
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
                        () => DetailPage(state: state, repo: repo),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 账号详细数据一格：数值在上、标签在下，三等分。
class _StatCell extends StatelessWidget {
  const _StatCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 资料详情一行（公司/所在地/网站/邮箱/X），有值才显示。
class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            child: Text(
              label,
              style: AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          Expanded(
            child: Text(value, style: AppTextStyle.subheadline.of(context)),
          ),
        ],
      ),
    );
  }
}

/// 加入日期：ISO 时间只取日期部分，异常回退「—」不编造。
String _joinedDate(String createdAt) {
  final at = DateTime.tryParse(createdAt);
  if (at == null) return '—';
  final local = at.toLocal();
  final mm = local.month.toString().padLeft(2, '0');
  final dd = local.day.toString().padLeft(2, '0');
  return '${local.year}-$mm-$dd';
}
