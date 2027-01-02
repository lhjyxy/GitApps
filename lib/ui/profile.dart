// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitHub 登录（Device Flow）+「我的」页。
/// 标签栏 3 号位未登录是「收藏」、登录后同一位置替换为
/// 「我的」（不新增项，旧「星标」标签页已报废）；收藏页
/// 登录后仍可从设置主页打开。退出后该位换回「收藏」，
/// 本地收藏保留。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/accelerator.dart';
import '../engine/api.dart';
import '../engine/github_auth.dart';
import '../engine/github_preload.dart';
import '../engine/platform.dart';
import '../engine/qr_code.dart';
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

/// 登录失败上方提示（中性措辞）：失败/长时间无响应时
/// 换网络或用加速器等网络工具后重试。
const loginFailureNetworkHintZh = '如登录失败或长时间无响应，可尝试更换网络，或使用加速器等网络工具后重试。';
const loginFailureNetworkHintEn =
    'If sign-in fails or does not respond for a long time, try another network, or use a network accelerator or similar tool and retry.';

/// 授权码上方横幅显示条件：授权码页/流程还在就显示，
/// 切后台返回也保持；流程结束/取消/离开立即撤下。
/// 不靠自动消失计时器判定。
bool codeBannerShouldShow({
  required bool hasSession,
  required bool cancelled,
  required bool finished,
}) => hasSession && !cancelled && !finished;

Future<void> showGithubLogin(
  BuildContext context,
  AppState state, {
  bool starPrompt = true,
}) async {
  if (_loginInProgress) return;
  _loginInProgress = true;
  // 进入登录入口即触发登录外壳预热（不等启动错峰链）：
  // 申请码/看码期间后台暖 /login 与设备码页外壳，点授权
  // 时外壳已就位；不被下方暂停门挡住，浏览器真加载停它。
  state.prewarmGithubLoginPages();
  // 登录全程暂停后台测速/预热（申请码、授权页、轮询换
  // Token 都算）：慢网带宽与连接全让给登录，延后的调度
  // 登录结束自动续跑；授权浏览器凭据页另持一层，计数配平。
  holdLoginBackgroundPause();
  try {
    await _showGithubLogin(context, state, starPrompt: starPrompt);
  } finally {
    releaseLoginBackgroundPause();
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

class _GithubLoginSheetState extends State<_GithubLoginSheet>
    with WidgetsBindingObserver {
  DeviceFlowSession? _session;
  String? _error;
  bool _cancelled = false;
  bool _finished = false;
  bool _browserOpen = false;
  String _stage = '';

  /// PAT 导入进行中/失败提示；登录选项开关区展开态。
  bool _patBusy = false;
  String? _patError;

  /// PAT 导入代次与半屏关闭标记：超时/关半屏即作废本代，
  /// 迟到成功按 Device Flow 口径撤销新增账号，不悄悄
  /// 把已取消/已超时的导入落成登录。
  int _patGeneration = 0;
  bool _sheetClosed = false;

  /// 登录轮询代次：刷新按钮重查时递增，旧轮询迟到结果作废。
  int _pollGen = 0;
  int _startGen = 0;
  BannerHostState? _codeBannerHost;
  String? _codeBannerMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopCodeBanner();
    _cancelled = true;
    _sheetClosed = true;
    _patGeneration++;
    // PAT 校验在途时关半屏：作废登录落定代次，迟到
    // 成功由 _importPat 的收尾撤销新增账号。
    if (_patBusy && !_finished) {
      widget.state.invalidatePendingGithubLogin();
    }
    if (!_finished) GithubAuth.instance.cancelPolling();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 回前台复核授权码页是否还在：还在横幅就保持/恢复
    // 显示，流程已结束/取消则撤下。浏览器互斥随之解除。
    if (state == AppLifecycleState.resumed) {
      final session = _session;
      if (session != null &&
          codeBannerShouldShow(
            hasSession: true,
            cancelled: _cancelled,
            finished: _finished,
          )) {
        _showCodeBanner(session.userCode);
      } else {
        _stopCodeBanner();
      }
      if (_browserOpen && mounted) setState(() => _browserOpen = false);
      // 回前台（系统浏览器授权完回来）立即重查，不等轮询间隔。
      final s = _session;
      if (s != null && !_cancelled && !_finished && _error == null) {
        _pollSession(s, immediate: true);
      }
    }
  }

  void _close((String, bool)? result) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    // 内部授权页还叠在上面时先关它，再关登录半屏，不误 pop 底层页面。
    if (_browserOpen) nav.pop();
    nav.pop(result);
  }

  void _cancel() {
    _stopCodeBanner();
    _cancelled = true;
    _sheetClosed = true;
    _patGeneration++;
    if (_patBusy && !_finished) {
      widget.state.invalidatePendingGithubLogin();
    }
    GithubAuth.instance.cancelPolling();
    _close(null);
  }

  void _setStage(String stage) {
    if (!mounted || _cancelled) return;
    setState(() {
      _stage = stage;
    });
  }

  /// 登录连不上时的提示（lhj 2026-12-25）：按当前加速状态
  /// 给对口径，不写死「切换加速器」——已开全部加速时再说
  /// 切换是错的，应说换线路/换网络；安全档/关加速时登录
  /// 是直连，提示开全部加速或换网络。
  String get _loginNetworkHint =>
      '$_loginNetworkHintBase ${tr(loginFailureNetworkHintZh, loginFailureNetworkHintEn)}';

  String get _loginNetworkHintBase {
    final s = widget.state.settings;
    if (!s.accelEnabled) {
      return tr(
        '提示：登录默认安全档不加速、直连不畅。开下方全局加速（弹窗警告）或换网络重试。',
        'Tip: this network cannot reach the GitHub sign-in server well and sign-in is direct. Enable GitHub acceleration (Full) in Settings → Download & updates and retry, or try another network.',
      );
    }
    if (s.accelMode != accelModeFull) {
      return tr(
        '提示：默认安全档登录不加速、直连不畅。开下方全局加速（弹窗警告）或换网络重试。',
        'Tip: Safe mode keeps sign-in direct without acceleration routes. If it cannot connect, switch the acceleration mode to Full in Settings → Download & updates and retry, or try another network.',
      );
    }
    return tr(
      '提示：全局加速已开、登录也加速。仍连不上多半线路与网络都不通，换线路或换网络重试。',
      'Tip: Full acceleration is on; the sign-in code is requested via routes and direct at once. If nothing happens for a while, the current routes and network are likely unreachable — move another route to the front in Settings → Download & updates → Acceleration routes, or retry on another network.',
    );
  }

  /// 全局加速开关（用户定版）：默认安全档登录不加速；
  /// 连接提示/重试界面下方显示此开关，开启先弹窗警告，
  /// 确认后全部加速含登录界面加速；关回安全档纯直连。
  Widget _globalAccelSwitch() {
    final s = widget.state.settings;
    final full = s.accelEnabled && s.accelMode == accelModeFull;
    return DecorationListItem(
      title: Text(tr('全局加速（全部加速）', 'Full acceleration')),
      subtitle: Text(
        full
            ? tr(
                '已开启：登录界面也走加速线路，点重试生效',
                'On: sign-in also uses routes; tap Retry to apply',
              )
            : tr(
                '默认安全档登录不加速；开启后登录界面也加速（先弹窗警告）',
                'Safe by default: sign-in not accelerated; turning on also accelerates sign-in (warning first)',
              ),
      ),
      trailing: AbsorbPointer(
        child: Switch(value: full, onChanged: (_) {}),
      ),
      onPressed: () async {
        tapHaptic();
        if (full) {
          widget.state.updateSettings((x) {
            x.accelMode = accelModeSafe;
            x.accelFullAck = false;
          });
          if (mounted) setState(() {});
          return;
        }
        final ok = await showConfirmDialog(
          context,
          title: tr('开启全部加速？', 'Enable full acceleration?'),
          body: tr(
            '开启后登录码与令牌经加速线路，运营方理论上可见。授权页永远直连官方。默认安全档登录不加速。',
            'Full acceleration also accelerates sign-in: the device code and polling go through routes, and the code/token pass through the winning route operator, who could theoretically see them. The authorization page always opens official GitHub directly. Safe mode (default) keeps sign-in fully direct; switch back anytime.',
          ),
          confirmLabel: tr('我已了解，开启全部加速', 'I understand, enable'),
          destructive: true,
        );
        if (ok == true && mounted) {
          widget.state.updateSettings((x) {
            x.accelEnabled = true;
            x.accelMode = accelModeFull;
            x.accelFullAck = true;
          });
          widget.state.probeAcceleratorNow();
          setState(() {});
        }
      },
    );
  }

  /// 授权码顶部通知：只用 prism_ui 组件库 BannerHost。
  /// 显示绑定授权码页存续：常驻不自动消失，点横幅复制
  /// 代码且横幅保留；登录成功/取消/离开/失败时撤下。
  void _showCodeBanner(String code) {
    if (!mounted ||
        !codeBannerShouldShow(
          hasSession: _session != null,
          cancelled: _cancelled,
          finished: _finished,
        )) {
      return;
    }
    _codeBannerHost = BannerHost.maybeOf(context);
    _codeBannerMessage = tr(
      'GitHub 授权码：$code',
      'GitHub authorization code: $code',
    );
    _codeBannerHost?.show(
      _codeBannerMessage!,
      actionLabel: tr('复制', 'Copy'),
      persistent: true,
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: code));
      },
    );
  }

  void _startCodeBanner(String code) => _showCodeBanner(code);

  void _stopCodeBanner() {
    final message = _codeBannerMessage;
    if (message != null) _codeBannerHost?.dismissText(message);
    _codeBannerMessage = null;
    _codeBannerHost = null;
  }

  /// 授权页地址：预填开关开时带 user_code（优先服务端
  /// verification_uri_complete，域名校验在 GithubAuth），
  /// 关时原样官方地址手输/粘贴，原入口与流程不变。
  String _verificationUrl(DeviceFlowSession session) =>
      GithubAuth.instance.verificationUrl(
        session,
        prefill: widget.state.settings.loginCodePrefill,
      );

  /// 二维码地址恒带预填码，与预填开关解耦：扫码设备
  /// 打开即带 user_code，不用再手输；预填开关只管本机
  /// 按钮打开的授权页。
  String _qrVerificationUrl(DeviceFlowSession session) =>
      GithubAuth.instance.verificationUrl(session, prefill: true);

  /// 令牌粘贴导入：校验格式→停 Device Flow 轮询→
  /// completeGithubLogin 真校验 /user 并入 Keystore
  /// （25 秒超时，内部 /user 另有 12 秒超时）；失败明示
  /// 并重启 Device Flow 回退原登录路径，不假登录。
  Future<void> _importPat() async {
    if (_patBusy) return;
    final raw = await showAppInputDialog(
      context,
      title: tr('粘贴个人访问令牌', 'Paste Personal Access Token'),
      hintText: 'ghp_… / github_pat_…',
      obscureText: true,
      validator: (v) => sanitizePatToken(v ?? '') == null
          ? tr(
              '令牌格式不对，请粘贴完整令牌',
              'Token format looks wrong; paste the full token',
            )
          : null,
    );
    if (raw == null || !mounted) return;
    final token = sanitizePatToken(raw);
    if (token == null) {
      setState(
        () => _patError = tr(
          '令牌格式不对，请粘贴完整令牌',
          'Token format looks wrong; paste the full token',
        ),
      );
      return;
    }
    final state = widget.state;
    final patGeneration = ++_patGeneration;
    setState(() {
      _patBusy = true;
      _patError = null;
      // 轮询已停，旧授权码不再可用：清掉会话防误用旧码。
      _session = null;
      _stage = tr(
        '正在直连校验令牌（不经加速线路）…',
        'Validating token directly (/user, no acceleration route)…',
      );
    });
    _stopCodeBanner();
    _cancelled = true;
    GithubAuth.instance.cancelPolling();
    // PAT 校验专用直连通道（系统解析+DoH），不经加速线路。
    final loginFuture = state.completeGithubLogin(token, directOnly: true);
    try {
      final result = await loginFuture.timeout(const Duration(seconds: 25));
      // 超时作废/关半屏后迟到成功：按 Device Flow 口径
      // 撤销（仅真新增且当前账号正是它时退出，同号添加
      // 本就已保存不误删），不悄悄落成登录。
      if (_sheetClosed || patGeneration != _patGeneration || !mounted) {
        await _revokeLatePatLogin(state, result);
        return;
      }
      if (result.login.isEmpty) {
        throw GithubAuthException(
          tr('登录状态已变化，请重新登录', 'Login state changed; please sign in again'),
        );
      }
      _finished = true;
      _close((
        result.alreadyExisted
            ? tr(
                '该账号已存在，未新增，已切换到 @${result.login}',
                'That account already exists; nothing added, switched to @${result.login}',
              )
            : tr('已登录 ${result.login}', 'Logged in as ${result.login}'),
        false,
      ));
    } on TimeoutException {
      // 超时先作废代次（迟到落定返回空 login 或被撤销），
      // 不立即重启 Device Flow：等底层校验真正落定并
      // 撤销迟到新增账号后，才回退授权码登录，防新旧
      // 两条登录链交叉落定互相撤销/覆盖。
      _patGeneration++;
      state.invalidatePendingGithubLogin();
      if (mounted && !_sheetClosed) {
        setState(() {
          _stage = tr(
            '令牌校验超时，已作废本次导入，正在确认迟到结果…',
            'PAT validation timed out; this import is voided, confirming the late result…',
          );
          _patError = tr(
            '令牌校验超时，已作废本次导入：迟到成功不会生效（新增账号将撤销）。确认完成后自动回退授权码登录。',
            'PAT validation timed out and this import is voided: a late success will not take effect (a newly added account will be revoked). Device-code sign-in resumes after confirmation.',
          );
        });
      }
      unawaited(
        loginFuture
            .then(
              (result) => _revokeLatePatLogin(state, result),
              onError: (_) {},
            )
            .whenComplete(() {
              if (!mounted || _sheetClosed) return;
              setState(() => _patBusy = false);
              _cancelled = false;
              _start();
            }),
      );
    } catch (e) {
      if (_sheetClosed || patGeneration != _patGeneration || !mounted) {
        return;
      }
      setState(() {
        _patBusy = false;
        _patError = tr(
          '令牌导入失败：$e。已回退授权码登录，可重试或用上方方式登录。',
          'PAT import failed: $e. Fell back to device-code sign-in; retry or use the options above.',
        );
      });
      // 回退原路径：重新申请授权码轮询（旧码已取消）。
      _cancelled = false;
      _start();
    }
  }

  /// 迟到 PAT 成功撤销（与 Device Flow 关半屏同口径）：
  /// 仅真新增账号且当前账号正是它时退出撤销；同号
  /// 添加本就已保存、或期间已换号，都不误退。
  Future<void> _revokeLatePatLogin(
    AppState state,
    ({bool alreadyExisted, String login}) result,
  ) async {
    if (result.login.isEmpty || result.alreadyExisted) return;
    if (state.githubUser?.login.toLowerCase() == result.login.toLowerCase()) {
      await state.logoutGithub();
    }
  }

  /// 登录选项已做进设置（用户定版），登录界面不再显示
  /// 选项区；只留设置开启时的令牌粘贴入口。
  List<Widget> _loginOptions() {
    final settings = widget.state.settings;
    return [
      if (settings.loginPatImport) ...[
        AppTonalButton(
          label: _patBusy
              ? tr('正在校验令牌…', 'Validating token…')
              : tr('粘贴令牌登录', 'Sign in with a PAT'),
          onPressed: _patBusy ? null : _importPat,
        ),
      ],
      if (_patError != null) ...[
        const SizedBox(height: AppSpace.sm),
        Text(_patError!),
      ],
    ];
  }

  Future<void> _start() async {
    // 申请代次：连点刷新只认最新申请，迟到旧码不覆盖
    // 已显示/已轮询的码。
    final gen = ++_startGen;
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
      if (_cancelled || !mounted || gen != _startGen) return;
      setState(() {
        _session = session;
        _stage = tr('等待授权…', 'Waiting for authorization…');
      });
      _startCodeBanner(session.userCode);
      await _pollSession(session);
    } catch (e) {
      if (gen != _startGen) return;
      _stopCodeBanner();
      if (_cancelled || !mounted) return;
      setState(() => _error = '$e');
    }
  }

  /// 轮询授权结果并完成登录。刷新按钮可重入：新一轮
  /// 取代旧轮询（GithubAuth 代次），旧轮询迟到抛错/成功
  /// 都按代次作废，不重复完成登录。
  Future<void> _pollSession(
    DeviceFlowSession session, {
    bool immediate = false,
  }) async {
    final gen = ++_pollGen;
    try {
      // 完整凭据束（access+refresh+过期时刻）一并落盘，
      // 只存 access 是账号老掉根因。
      final credential = await GithubAuth.instance.pollCredential(
        session,
        cancelled: () => _cancelled,
        onStage: _setStage,
        immediateFirst: immediate,
      );
      if (gen != _pollGen) return;
      // 拿到 Token 后用户已关半屏：尊重取消，不悄悄完成登录。
      if (_cancelled) return;
      _setStage(
        tr(
          '已授权，正在读取账号并同步星标…',
          'Authorized; loading account and syncing stars…',
        ),
      );
      final result = await widget.state.completeGithubLogin(
        credential.accessToken,
        credential: credential,
      );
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
      if (gen != _pollGen) return;
      _stopCodeBanner();
      if (_cancelled || !mounted) return;
      setState(() => _error = '$e');
    }
  }

  /// 刷新登录状态（用户定版）：已授权但界面没刷新时
  /// 立即重查——已登录直接关半屏报成功；未登录对同一
  /// 授权码立即重新轮询（不换新码，已授权的码仍有效）；
  /// 还没拿到码/已失败则重新申请。
  void _refreshLoginStatus() {
    if (_finished || _patBusy) return;
    tapHaptic();
    final user = widget.state.githubUser;
    if (widget.state.isLoggedIn && user != null) {
      _finished = true;
      _stopCodeBanner();
      _close((tr('已登录 ${user.login}', 'Logged in as ${user.login}'), false));
      return;
    }
    final session = _session;
    if (session == null || _error != null) {
      _cancelled = false;
      _start();
      return;
    }
    _setStage(tr('正在刷新登录状态…', 'Refreshing sign-in status…'));
    _pollSession(session, immediate: true);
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
          actions: [
            IconButton(
              onPressed: _refreshLoginStatus,
              icon: const GlyphIcon(AppGlyphs.refresh),
              tooltip: tr('刷新登录状态', 'Refresh sign-in status'),
            ),
          ],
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
                  const SizedBox(height: AppSpace.md),
                  Text(_loginNetworkHint),
                  const SizedBox(height: AppSpace.md),
                  // 连接提示重试界面下方显示全局加速开关。
                  _globalAccelSwitch(),
                  const SizedBox(height: AppSpace.lg),
                  FilledButton(
                    onPressed: _start,
                    child: Text(tr('重试', 'Retry')),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ] else if (session == null) ...[
                  const Center(child: ActivityIndicator()),
                  const SizedBox(height: AppSpace.md),
                  Center(child: Text(_stage)),
                  const SizedBox(height: AppSpace.md),
                  Text(_loginNetworkHint),
                  const SizedBox(height: AppSpace.md),
                  _globalAccelSwitch(),
                  const SizedBox(height: AppSpace.md),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ] else ...[
                  Text(
                    tr(
                      '点下方按钮打开授权页输入代码；令牌只存本机。',
                      'Open the authorization page below and enter the code; token stays on this device.',
                    ),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  Text(
                    tr(loginFailureNetworkHintZh, loginFailureNetworkHintEn),
                  ),
                  const SizedBox(height: AppSpace.xl),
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
                          radius: AppCorner.md,
                          color: context.colorScheme.surfaceContainerHighest,
                          constraints: const BoxConstraints(minHeight: 56),
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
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
                  const SizedBox(height: AppSpace.xs),
                  Center(child: Text(tr('点代码可复制', 'Click code to copy'))),
                  // 跨设备二维码：另一台已登录设备扫码打开预填
                  // 授权页，本机继续轮询；开关关/编码失败不显示，
                  // 回退授权码与下方按钮，原入口保留。
                  if (widget.state.settings.loginQrCode) ...[
                    const SizedBox(height: AppSpace.lg),
                    Center(
                      child: _QrCodeView(url: _qrVerificationUrl(session)),
                    ),
                    const SizedBox(height: AppSpace.sm),
                    Center(
                      child: Text(
                        tr(
                          '或用另一台已登录 GitHub 的设备相机/浏览器扫码（不用微信、不用本软件扫），在官方授权页确认，本机自动完成登录',
                          'Or scan with the camera/browser of another device signed in to GitHub (not WeChat, not this app), confirm on the official page, and this device finishes sign-in',
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpace.xl),
                  // 优先内部浏览器：授权页半屏叠在登录 sheet 上，
                  // 授权完下滑关闭即回登录页，轮询不中断；
                  // 内部打不开时下方系统浏览器回退。
                  // 授权浏览器防重复打开：_browserOpen 期间软件内
                  // 与系统浏览器按钮都禁用（setState 真刷新禁用
                  // 态，旧逻辑只改字段不重建、连点可叠开多层）。
                  FilledButton(
                    onPressed: _browserOpen
                        ? null
                        : () async {
                            setState(() => _browserOpen = true);
                            // 自动复制授权码：预填被重定向丢码时可直接粘贴。
                            await Clipboard.setData(
                              ClipboardData(text: session.userCode),
                            );
                            if (!context.mounted) return;
                            _startCodeBanner(session.userCode);
                            try {
                              await openWeb(
                                context,
                                widget.state,
                                _verificationUrl(session),
                                title: tr('GitHub 授权', 'GitHub authorization'),
                                forceBuiltIn: true,
                                // 看门狗扫码出口：关浏览器回本
                                // 登录半屏，跨设备二维码与授权
                                // 码都在这里，轮询不中断。
                                qrLoginExit: true,
                                deviceCode: session.userCode,
                              );
                            } finally {
                              if (mounted) {
                                setState(() => _browserOpen = false);
                              } else {
                                _browserOpen = false;
                              }
                              // 关闭授权浏览器回授权码页：页还在，
                              // 横幅保持显示（复核补发防丢失）。
                              if (_session != null) {
                                _showCodeBanner(_session!.userCode);
                              }
                              // 回登录半屏再触发预热：上轮成功被
                              // 节流挡住，失败不烧节流可重试，
                              // 用户再点授权时外壳更可能就位。
                              widget.state.prewarmGithubLoginPages();
                              // 关授权浏览器回来立即重查已授权状态。
                              if (!_cancelled && !_finished) {
                                _pollSession(session, immediate: true);
                              }
                            }
                          },
                    child: Text(tr('在软件内授权', 'Authorize within the software')),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  AppTonalButton(
                    label: tr('用系统浏览器授权', 'Authorize using system browser'),
                    onPressed: _browserOpen
                        ? null
                        : () async {
                            setState(() => _browserOpen = true);
                            await Clipboard.setData(
                              ClipboardData(text: session.userCode),
                            );
                            final ok = await PlatformBridge.instance
                                .openUrlChooser(_verificationUrl(session));
                            // 打开失败立即解除互斥；打开成功保持
                            // 禁用，回前台（resumed）时解除并撤横幅。
                            if (!ok && mounted) {
                              setState(() => _browserOpen = false);
                            }
                          },
                  ),
                  const SizedBox(height: AppSpace.md),
                  const Center(child: ActivityIndicator()),
                  const SizedBox(height: AppSpace.sm),
                  Center(child: Text(_stage)),
                  const SizedBox(height: AppSpace.md),
                  AppTonalButton(
                    label: tr('刷新登录状态', 'Refresh sign-in status'),
                    onPressed: _refreshLoginStatus,
                  ),
                  const SizedBox(height: AppSpace.sm),
                  AppTonalButton(label: tr('取消', 'Cancel'), onPressed: _cancel),
                ],
                const SizedBox(height: AppSpace.lg),
                ..._loginOptions(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 跨设备授权二维码（自绘零依赖）：白底黑码+4 模块静区
/// 保证扫码对比度（不随主题反色）；编码失败显示回退文案，
/// 授权码与按钮入口照常可用。
class _QrCodeView extends StatelessWidget {
  const _QrCodeView({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    final matrix = encodeQrCode(url);
    if (matrix == null) {
      return Text(
        tr(
          '二维码生成失败，请用授权码或下方按钮授权',
          'QR code unavailable; use the code or buttons below',
        ),
        textAlign: TextAlign.center,
      );
    }
    return Semantics(
      label: tr('跨设备授权二维码', 'Cross-device sign-in QR code'),
      child: Container(
        width: 196,
        height: 196,
        decoration: ShapeDecoration(
          color: const Color(0xFFFFFFFF),
          shape: AppShape.md,
        ),
        child: CustomPaint(painter: _QrPainter(matrix)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  const _QrPainter(this.matrix);
  final QrMatrix matrix;

  @override
  void paint(Canvas canvas, Size size) {
    final layout = qrCodeLayout(size.width, matrix.size);
    final cell = layout.cell;
    final offset = layout.offset;
    final paint = Paint()..color = const Color(0xFF000000);
    for (var y = 0; y < matrix.size; y++) {
      for (var x = 0; x < matrix.size; x++) {
        if (!matrix.isDark(x, y)) continue;
        // +0.5 重叠防模块间 hairline 缝影响扫码。
        canvas.drawRect(
          Rect.fromLTWH(
            offset + x * cell,
            offset + y * cell,
            cell + 0.5,
            cell + 0.5,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.matrix != matrix;
}

Future<void> _showGithubLogin(
  BuildContext context,
  AppState state, {
  bool starPrompt = true,
}) async {
  // 用根 Navigator 的 context 弹后续半屏：登录成功后标签栏
  // 多出「我的」、原页面可能重建/卸载，旧 context 失效会让
  // 星标弹窗静默不弹（lhj 2026-12-25 报告）。
  final rootContext = Navigator.of(context, rootNavigator: true).context;
  final result = await showSheet<(String, bool)>(
    context: rootContext,
    builder: (_) => _GithubLoginSheet(state: state),
  );
  if (result != null && rootContext.mounted) {
    showBanner(rootContext, result.$1, error: result.$2);
  }
  // 显式登录/添加账号成功后必弹星标弹窗（lhj 定版，不加
  // 开关）：已星标时第 1 页显示已星标状态，不再因已星标
  // 且无本地收藏就整弹窗不出现；启动恢复登录态不弹。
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
        _error = tr(
          '星标失败：${friendlyError(e)}',
          'Star failed: ${friendlyError(e)}',
        );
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
          decoration: ShapeDecoration(
            color: _page == page
                ? scheme.primary
                : scheme.onSurfaceVariant.withValues(alpha: 0.35),
            shape: AppShape.xs,
          ),
        ),
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        dot(0),
        dot(1),
        const SizedBox(width: AppSpace.sm),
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
                layer: GlassLayer.decorative,
                width: 34,
                height: 34,
                radius: AppCorner.full,
                color: scheme.primary,
                tint: scheme.primary,
                child: Center(
                  child: GlyphIcon(
                    AppGlyphs.star,
                    size: AppIconSize.md,
                    color: scheme.onPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: AppSpace.lg),
      Text(
        _done
            ? tr('已星标，感谢支持！', 'Starred, thank you!')
            : tr('登录成功，给 GitApps 点个星标吧', 'Signed in — star GitApps'),
        textAlign: TextAlign.center,
        style: AppTextStyle.title3.of(context),
      ),
      const SizedBox(height: AppSpace.sm),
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
        const SizedBox(height: AppSpace.md),
        Text(
          _error!,
          textAlign: TextAlign.center,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.error),
        ),
      ],
      const SizedBox(height: AppSpace.xxl),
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
                    const SizedBox(width: AppSpace.md),
                    Text(tr('星标中…', 'Starring…')),
                  ],
                )
              : Text(
                  _error == null
                      ? tr('给 GitApps 点星标', 'Star GitApps')
                      : tr('重试星标', 'Retry starring'),
                ),
        ),
      const SizedBox(height: AppSpace.sm),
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
      const SizedBox(height: AppSpace.sm),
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
        const SizedBox(height: AppSpace.md),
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
        const SizedBox(height: AppSpace.sm),
        for (final repo in items) ...[
          Card(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                // 勾选圈：选中主色实心星标，未选描边空圈。
                GlassSurface(
                  layer: GlassLayer.decorative,
                  width: 30,
                  height: 30,
                  radius: AppCorner.full,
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
                            size: AppIconSize.sm,
                            color: scheme.onPrimary,
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpace.sm),
        ],
      ],
      if (_batchError != null) ...[
        const SizedBox(height: AppSpace.sm),
        Text(
          _batchError!,
          textAlign: TextAlign.center,
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: scheme.error),
        ),
      ],
      if (_batchFinished && items.isEmpty) ...[
        const SizedBox(height: AppSpace.sm),
        Text(
          tr('已全部加入星标，感谢支持！', 'All starred, thank you!'),
          textAlign: TextAlign.center,
          style: AppTextStyle.subheadline.of(context),
        ),
      ],
      const SizedBox(height: AppSpace.md),
      if (items.isNotEmpty)
        FilledButton(
          onPressed: _batchBusy || selectedCount == 0 ? null : _starSelected,
          child: _batchBusy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ActivityIndicator(),
                    const SizedBox(width: AppSpace.md),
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
      if (items.isNotEmpty) const SizedBox(height: AppSpace.sm),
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
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageIndicator(context),
                const SizedBox(height: AppSpace.md),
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
  // 横屏两页不联动（只有首页同时拖动）：左账号页与右星标页联动滚动。
  final _scrollGroup = LinkedScrollGroup();
  late final _scroll = _scrollGroup.addAndGet();
  late final _leftScroll = _scrollGroup.addAndGet();
  bool _loggingOut = false;
  bool _refreshing = false;
  String? _switchingLogin;
  String? _removingLogin;
  bool _addingAccount = false;
  // 收藏/点赞切换在第一板块，列表在第二板块（用户定版）。
  bool _showLikes = false;

  /// 账号操作统一互斥：切换/移除/退出/退出全部/添加/刷新
  /// 任一进行中，其余入口一律守卫拒绝并禁用，防并发操作
  /// 把账号代次/索引互相踩踏（如切换中点移除、刷新中退出）。
  bool get _accountBusy =>
      _loggingOut ||
      _refreshing ||
      _switchingLogin != null ||
      _removingLogin != null ||
      _addingAccount;

  AppState get state => widget.state;

  /// 真刷新：同步账号资料（头像/简介/粉丝等）+ 星标，如实反馈。
  /// 在内置浏览器改完资料回来下拉刷新即更新。
  Future<void> _refresh() async {
    if (_accountBusy) return;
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
    if (_accountBusy) return;
    // 确认弹窗前就占 busy：弹窗期间其它账号操作不穿插。
    setState(() => _loggingOut = true);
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
              '退出后标签栏「我的」换回「收藏」，已收藏内容不会删除。',
              'After signing out, the "Me" tab becomes "Favorites" again; nothing is deleted.',
            ),
      confirmLabel: tr('退出当前账号', 'Sign out'),
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      if (mounted) setState(() => _loggingOut = false);
      return;
    }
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
    if (_accountBusy) return;
    setState(() => _loggingOut = true);
    final count = state.githubAccounts.length;
    final confirmed = await showConfirmDialog(
      context,
      title: tr('退出全部账号？', 'Sign out of all accounts?'),
      body: tr(
        '将退出全部 $count 个已保存账号，并删除本机保存的全部登录凭据；标签栏「我的」换回「收藏」，已收藏内容不会删除。GitHub 账号本身不受影响。',
        'Sign out of all $count saved accounts and delete every saved credential on this device; the "Me" tab becomes "Favorites" again and nothing is deleted. The GitHub accounts themselves are unaffected.',
      ),
      confirmLabel: tr('退出全部账号', 'Sign out of all'),
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      if (mounted) setState(() => _loggingOut = false);
      return;
    }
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
    if (_accountBusy) return;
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
    if (_accountBusy) return;
    // 确认弹窗前就占 busy，finally 统一释放。
    setState(() => _removingLogin = login);
    try {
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
    } finally {
      if (mounted) setState(() => _removingLogin = null);
    }
  }

  /// 添加账号：与其它账号操作统一互斥（登录入口另有全局
  /// _loginInProgress 锁防重复打开登录半屏）。
  Future<void> _addAccount() async {
    if (_accountBusy) return;
    setState(() => _addingAccount = true);
    try {
      await showGithubLogin(context, state);
    } finally {
      if (mounted) setState(() => _addingAccount = false);
    }
  }

  @override
  void dispose() {
    _scrollGroup.dispose();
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
            // 401 失效留痕：明说哪个账号失效，不静默掉登录。
            subtitle: state.hasAuthExpiredNotice
                ? state.authExpiredNotice
                : tr(
                    '登录后收藏就是 GitHub 星标',
                    'After logging in, the collection will be a GitHub star.',
                  ),
            actionLabel: state.hasAuthExpiredNotice
                ? tr(
                    '重新登录 @${state.expiredGithubLogin}',
                    'Sign in again as @${state.expiredGithubLogin}',
                  )
                : tr('登录 GitHub', 'Sign in to GitHub'),
            onAction: () => showGithubLogin(context, state),
          );
        }
        final favItems = state.visibleFavorites.toList()
          ..sort(
            (a, b) =>
                a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()),
          );
        final items = _showLikes ? state.likedRepos : favItems;
        final scheme = context.colorScheme;
        // 我的页横屏分两页、两页不联动：左页账号卡/
        // 账号管理，右页星标/收藏列表，各自独立滑动；竖屏单页。
        final twoPane = landscapeTwoPane(context);
        final leftSlivers = <Widget>[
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
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Avatar(
                          url: user.avatarUrl,
                          cacheable: true,
                          size: AppAvatarSize.detail,
                          radius: AppCorner.md,
                          fallbackGlyph: AppGlyphs.person,
                        ),
                        const SizedBox(width: AppSpace.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                user.name.isEmpty ? user.login : user.name,
                                maxLines: 3,
                                style: AppTextStyle.title3.of(context),
                              ),
                              const SizedBox(height: AppSpace.xs),
                              Text(
                                '@${user.login}',
                                maxLines: 3,
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(color: scheme.onSurfaceVariant),
                              ),
                              const SizedBox(height: AppSpace.sm),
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
                        const SizedBox(width: AppSpace.sm),
                        // 刷新按钮用组件库 IconButton，不自绘。
                        IconButton(
                          onPressed: _accountBusy ? null : _refresh,
                          tooltip: tr('同步账号与星标', 'Sync accounts and stars'),
                          style: ButtonStyle.from(
                            backgroundColor:
                                context.colorScheme.surfaceContainerHighest,
                            foregroundColor: scheme.primary,
                            fixedSize: const Size.square(44),
                          ),
                          icon: _refreshing
                              ? const ActivityIndicator()
                              : GlyphIcon(
                                  AppGlyphs.refresh,
                                  size: AppIconSize.md,
                                  color: scheme.primary,
                                ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.md),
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
                      _DetailRow(label: tr('网站', 'Website'), value: user.blog),
                    if (user.email.isNotEmpty)
                      _DetailRow(label: tr('邮箱', 'Email'), value: user.email),
                    if (user.twitterUsername.isNotEmpty)
                      _DetailRow(label: 'X', value: '@${user.twitterUsername}'),
                    const SizedBox(height: AppSpace.lg),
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
                    const SizedBox(height: AppSpace.md),
                    Row(
                      children: [
                        _StatCell(
                          label: tr('公开代码片段', 'Public Gist'),
                          value: '${user.publicGists}',
                        ),
                        _StatCell(
                          // 列表含本地收藏镜像，计数不冒充纯 GitHub 星标数；
                          // 切到点赞列表时也不能拿点赞数冒充星标/收藏数。
                          label: tr('星标/收藏', 'Stars/favorites'),
                          value: '${favItems.length}',
                        ),
                        _StatCell(
                          label: tr('加入 GitHub', 'Join GitHub'),
                          value: _joinedDate(user.createdAt),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpace.lg),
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
                              title: tr('编辑 GitHub 资料', 'Edit GitHub profile'),
                              forceBuiltIn: true,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                tr('编辑资料', 'Edit profile'),
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: AppTonalButton(
                            label: tr('GitHub 主页', 'GitHub Home Page'),
                            expand: true,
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
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: AppTonalButton(
                            label: tr('账号设置', 'Account settings'),
                            expand: true,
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
                    const SizedBox(height: AppSpace.sm),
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
              padding: EdgeInsets.fromLTRB(
                AppPageMetrics.horizontal,
                0,
                AppPageMetrics.horizontal,
                4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 401 失效留痕（已切到其它账号时也可见）：
                  // 可重新登录该账号，或手动关闭提示。
                  if (state.hasAuthExpiredNotice &&
                      state.expiredGithubLogin.toLowerCase() !=
                          user.login.toLowerCase()) ...[
                    Card(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            state.authExpiredNotice,
                            style: AppTextStyle.body
                                .of(context)
                                .copyWith(color: scheme.error),
                          ),
                          const SizedBox(height: AppSpace.sm),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton(
                                  onPressed: _accountBusy ? null : _addAccount,
                                  child: Text(
                                    tr(
                                      '重新登录 @${state.expiredGithubLogin}',
                                      'Sign in again as @${state.expiredGithubLogin}',
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: AppSpace.sm),
                              AppTonalButton(
                                label: tr('关闭提示', 'Dismiss'),
                                onPressed: () => state.clearAuthExpiredNotice(),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.sm),
                  ],
                  for (final account in state.githubAccounts) ...[
                    Card(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      onPressed:
                          account.login.toLowerCase() ==
                                  user.login.toLowerCase() ||
                              _accountBusy
                          ? null
                          : () => _switchAccount(account.login),
                      child: Row(
                        children: [
                          Avatar(
                            url: account.avatarUrl,
                            cacheable: true,
                            size: AppAvatarSize.list,
                            radius: AppCorner.md,
                            fallbackGlyph: AppGlyphs.person,
                          ),
                          const SizedBox(width: AppSpace.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  account.name.isEmpty
                                      ? account.login
                                      : account.name,
                                  maxLines: 3,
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
                                  maxLines: 3,
                                  style: AppTextStyle.footnote
                                      .of(context)
                                      .copyWith(color: scheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          if (_switchingLogin == account.login ||
                              _removingLogin == account.login)
                            const ActivityIndicator()
                          else if (account.login.toLowerCase() !=
                              user.login.toLowerCase())
                            TextButton(
                              onPressed: _accountBusy
                                  ? null
                                  : () => _removeAccount(account.login),
                              child: Text(tr('移除', 'Remove')),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpace.sm),
                  ],
                  AppTonalButton(
                    label: tr('添加账号', 'Add account'),
                    onPressed: _accountBusy ? null : _addAccount,
                  ),
                  const SizedBox(height: AppSpace.sm),
                  AppTonalButton(
                    label: _loggingOut
                        ? tr('退出中…', 'Exiting…')
                        : tr('退出当前账号', 'Sign out of current account'),
                    onPressed: _accountBusy ? null : _logout,
                  ),
                  if (state.githubAccounts.length > 1) ...[
                    const SizedBox(height: AppSpace.sm),
                    AppTonalButton(
                      label: _loggingOut
                          ? tr('退出中…', 'Exiting…')
                          : tr('退出全部账号', 'Sign out of all accounts'),
                      onPressed: _accountBusy ? null : _logoutAll,
                    ),
                  ],
                ],
              ),
            ),
          ),
          // 切换收藏和点赞在第一板块，别的按键也都在
          // 第一板块；各种列表只在第二板块显示。
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                AppPageMetrics.horizontal,
                12,
                AppPageMetrics.horizontal,
                8,
              ),
              child: SegmentedControl<bool>(
                segments: [
                  (
                    false,
                    tr(
                      '★ 收藏 ${favItems.length}',
                      '★ Favorites ${favItems.length}',
                    ),
                  ),
                  (
                    true,
                    tr(
                      '♥ 点赞 ${state.likedRepos.length}',
                      '♥ Liked ${state.likedRepos.length}',
                    ),
                  ),
                ],
                value: _showLikes,
                onChanged: (value) {
                  tapHaptic();
                  setState(() => _showLikes = value);
                },
              ),
            ),
          ),
        ];
        final rightSlivers = <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(
                // 右页上移一整块：顶栏只在左页，不预留顶栏高。
                top: twoPane ? MediaQuery.paddingOf(context).top + 8 : 0,
              ),
              child: SectionTitle(
                title: _showLikes
                    ? tr('我点赞的', 'Liked by me')
                    : tr('我的星标/收藏', 'My stars/favorites'),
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
          ),
          if (items.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(32, 8, 32, 32),
                child: Column(
                  children: [
                    GlyphIcon(
                      AppGlyphs.star,
                      size: AppIconSize.hero,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: AppSpace.md),
                    Text(
                      tr('还没有星标/收藏', 'No stars/favorites yet'),
                      style: AppTextStyle.headline.of(context),
                    ),
                    const SizedBox(height: AppSpace.xs),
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
            repoMasonrySliver(
              itemCount: items.length,
              columns: gridColumnsFor(
                MediaQuery.sizeOf(context).width * (twoPane ? 0.6 : 1.0),
                setting: widget.state.settings.gridColumns,
                landscape:
                    MediaQuery.sizeOf(context).width >
                    MediaQuery.sizeOf(context).height,
              ),
              itemBuilder: (i) {
                final repo = items[i];
                return RepoRow(
                  key: ValueKey(repo.fullName),
                  repo: repo,
                  state: state,
                  compact:
                      gridColumnsFor(
                        MediaQuery.sizeOf(context).width *
                            (twoPane ? 0.6 : 1.0),
                        setting: widget.state.settings.gridColumns,
                        landscape:
                            MediaQuery.sizeOf(context).width >
                            MediaQuery.sizeOf(context).height,
                      ) >
                      1,
                  onPressed: () => pushPage(
                    context,
                    () => DetailPage(state: state, repo: repo),
                  ),
                );
              },
            ),
        ];
        Widget refresh(List<Widget> slivers) => RefreshScrollView(
          controller: _scroll,
          semanticChildCount: items.length,
          padding: EdgeInsets.only(bottom: 24 + context.bottomInset),
          label: tr('下拉刷新', 'Pull to refresh'),
          refreshingLabel: tr('同步账号与星标中', 'Synchronizing account and stars'),
          refreshing: _refreshing,
          onRefresh: _refresh,
          sliver: SliverMainAxisGroup(slivers: slivers),
        );
        if (!twoPane) return refresh([...leftSlivers, ...rightSlivers]);
        return TwoPaneSyncRow(
          // 我的页第一板块只显示个人信息，另外一边显示
          // 星标/收藏各种界面，两页不能同时滑动（独立）。
          left: CustomScrollView(
            controller: _leftScroll,
            slivers: [...leftSlivers],
          ),
          right: refresh(rightSlivers),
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
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: AppTextStyle.headline.of(context),
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            label,
            maxLines: 3,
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
