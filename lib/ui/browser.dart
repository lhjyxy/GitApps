// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置浏览器：内核为系统 WebView（原生平台视图自研封装，离线无
/// webview 插件），导航逻辑沿 UI1 思路，界面为 UI2 组件
/// （液态玻璃返回/顶栏/地址胶囊/进度条）。下载链接拦截走下载引擎。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/accelerator.dart';
import '../engine/github_preload.dart';
import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import '../engine/translate.dart';
import 'bar.dart';
import 'browser_windows.dart';
import 'common.dart';
import 'glyphs.dart';
import 'l10n.dart';

/// 浏览器凭据页判定（纯逻辑可单测）：GitHub 凭据路径不分
/// http/https 都算凭据页不抽取翻译。github_preload 的
/// isGithubCredentialUrl 只认 https（预热/直连口径），但
/// http://github.com/login 在重定向到 https 前 DOM 里已有
/// 登录表单，翻译抽取不能等 scheme 升级。非 GitHub 站点
/// 同名 /login 不靠 URL 误判，靠抽取 JS 的密码框自检整页
/// 拦截（见 browserTranslateExtractJs）。
bool isBrowserCredentialUrl(String url) {
  if (isGithubCredentialUrl(url)) return true;
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  if (host != 'github.com' && host != 'www.github.com') return false;
  final path = normalizeGithubWebPath(uri.path);
  for (final root in githubCredentialPathRoots) {
    if (path == root || path.startsWith('$root/')) return true;
  }
  return RegExp(r'^/(orgs|organizations|enterprises)/[^/]+/settings(/|$)')
      .hasMatch(path);
}

/// 当前页是否允许翻译：开关开且不在凭据页（http 登录页同停）。
bool shouldTranslateBrowserPage(String url, {required bool translateOn}) =>
    translateOn && !isBrowserCredentialUrl(url);

/// 登录/授权页看门狗（2026-12-26 慢问题 P0）：凭据页官方
/// 直连在大陆慢网下外壳 CSS/JS 渲染阻塞可无限白屏（进度
/// 停 ~10% 无 onPageFinished），旧实现无看门狗、无
/// onReceivedError、页内无出口。现进度停滞
/// [browserWatchdogStallAfter] 且进度未过
/// [browserWatchdogUsableProgress]（页面大概率还没渲染出
/// 可用表单），或主框架加载失败，页内显示三出口：重试、
/// 系统浏览器打开、扫码登录（回登录半屏）。进度已高位
/// （表单大概率可用）不弹遮罩打扰；加载完成即撤。
/// 键盘避让：键盘弹起时底部工具栏隐藏（不压密码框/表单），
/// 收起恢复。阈值避开手势条等小 inset 误判。
bool browserToolbarVisibleForKeyboard(double keyboardInset) =>
    keyboardInset <= 80;

const browserWatchdogStallAfter = Duration(seconds: 8);
const browserWatchdogUsableProgress = 80;

bool browserWatchdogShouldShow({
  required bool credentialPage,
  required int progress,
  required Duration sinceProgressChange,
  bool loadFailed = false,
  bool loadFinished = false,
}) {
  if (!credentialPage || loadFinished) return false;
  if (loadFailed) return true;
  if (progress >= browserWatchdogUsableProgress) return false;
  return sinceProgressChange >= browserWatchdogStallAfter;
}

/// 空页（抽不到可译段落）自动重试上限与退避：旧实现空页
/// 不记账，3 秒轮询每轮重抽整页 DOM 无谓耗电/抢主线程；
/// 现在退避重试、封顶后停轮询抽取，DOM 脏标记/手动刷新/
/// 加载完成仍可唤醒。
const browserTranslateEmptyMaxAttempts = 5;
Duration browserTranslateEmptyRetryDelay(int attempts) {
  const delays = [3, 6, 12, 30, 30];
  final i = attempts.clamp(1, delays.length) - 1;
  return Duration(seconds: delays[i]);
}

/// 增量早译（用户要求：界面还没加载好、文字出来就开始翻译）：
/// 进度过 [browserTranslateEarlyMinProgress] 即防抖调度抽取，
/// 不等 100%；抽取 JS 的 seen 记录保证已翻节点不重复，
/// 后续进度/DOM 脏标记再增量补新文字，100% 收尾一轮。
/// 防抖合并频繁进度事件，两轮早译间隔不低于
/// [browserTranslateEarlyMinInterval]，慢网不抢带宽/CPU。
const browserTranslateEarlyMinProgress = 5;

/// 预翻译并发上限（用户定版）：加载中增量早译至多 2 路
/// 并行跑，不抢登录/页面加载带宽；加载完成收尾轮 6 路。
const browserPreTranslateMaxConcurrent = 2;
const browserTranslateEarlyDebounce = Duration(milliseconds: 700);
const browserTranslateEarlyMinInterval = Duration(milliseconds: 1500);

bool browserTranslateShouldStartEarly({
  required int progress,
  required bool translateOn,
  required bool credentialPage,
  bool passwordBlocked = false,
  bool loadFinished = false,
}) =>
    translateOn &&
    !credentialPage &&
    !passwordBlocked &&
    !loadFinished &&
    progress >= browserTranslateEarlyMinProgress &&
    progress < 100;

Duration browserTranslateEarlyDelay({
  required DateTime now,
  DateTime? lastStartedAt,
}) {
  if (lastStartedAt == null) return browserTranslateEarlyDebounce;
  final since = now.difference(lastStartedAt);
  final remain = browserTranslateEarlyMinInterval - since;
  return remain > browserTranslateEarlyDebounce
      ? remain
      : browserTranslateEarlyDebounce;
}

/// 在途翻译是否仍属当前页/当前代次（纯逻辑可单测）：跳页、
/// 关翻译、进凭据页任一发生，旧轮结果一律作废不回填。
bool browserTranslateRunCurrent({
  required int generation,
  required int currentGeneration,
  required String urlAtStart,
  required String currentUrl,
  required bool translateOn,
  required bool credentialPage,
}) =>
    generation == currentGeneration &&
    urlAtStart == currentUrl &&
    translateOn &&
    !credentialPage;

/// 打开网页：优先软件自带浏览器内核；设置关掉则弹系统浏览器
/// 选择器（默认选择，可选手机上任意浏览器）。
Future<void> openWeb(
  BuildContext context,
  AppState state,
  String url, {
  String title = '',
  bool forceBuiltIn = false,

  /// 登录授权场景：看门狗扫码出口关浏览器回登录半屏
  /// （跨设备二维码在那里）。非登录场景不显示该出口。
  bool qrLoginExit = false,

  /// 设备授权码：授权页自动填入（官方预填被重定向丢码时兜底）。
  String deviceCode = '',
}) {
  if (url.trim().isEmpty) return Future.value();
  // 全部加速档：GitHub 普通网页走加速线路；登录/授权/账号
  // 设置等凭据页永远直连官方不改写（webUrl 内拦截，P1-2）；
  // 入口本身就是镜像域名下的凭据路径时同样改回官方直连
  // （P1-3，页内跳转由原生层同口径拦截）；安全档/关闭直连，
  // Cookie 不串到线路域名。
  url =
      Accelerator.instance.credentialDirectUrl(url.trim()) ??
      Accelerator.instance.webUrl(url.trim());
  final scheme = Uri.tryParse(url.trim())?.scheme.toLowerCase() ?? '';
  if (scheme != 'http' && scheme != 'https') {
    // 非网页链接不塞进 WebView 假装打开，也不外跳未知 scheme。
    showBanner(
      context,
      tr('已拦截非网页链接：$scheme', 'Blocked non-web link: $scheme'),
      error: true,
    );
    return Future.value();
  }
  // forceBuiltIn：账号资料修改等明确要求内置浏览器的入口，
  // 不受「内置浏览器」开关影响（GitHub 登录态在内置 WebView 内）。
  if (!forceBuiltIn && !state.settings.useBuiltInBrowser) {
    PlatformBridge.instance.openUrlChooser(url);
    return Future.value();
  }
  // 应用内打开先弹半屏（约 55%），上滑拖到近全屏（97%），
  // 下滑关闭；用 prism_ui 吸附式 sheet 的 detents 真接法，
  // 顶栏拖拽把手由 PrismScaffold 在 sheet 内自动提供。
  return showSheet<void>(
    context: context,
    props: const SheetProps(detents: [0.55, 0.97]),
    builder: (_) => BrowserPage(
      state: state,
      url: url,
      title: title,
      qrLoginExit: qrLoginExit,
      deviceCode: deviceCode,
    ),
  );
}

/// 登录/授权页本地词典翻译 JS（用户定版给翻译）：只按
/// 内置词典替换已知静态文案，不抽取、不联网、不读输入框
/// 值与账号信息，翻译获取不到账户信息。文字一出来即可
/// 预翻译（进度事件触发，幂等标记防重复）。
const browserLoginDictJs = r'''
(function(){
  var dict={
    'Sign in to GitHub':'登录 GitHub','Sign in':'登录','Sign up':'注册',
    'Username or email address':'用户名或邮箱','Password':'密码',
    'Forgot password?':'忘记密码？','New to GitHub?':'还没有 GitHub 账号？',
    'Create an account':'创建账号','Device activation':'设备授权',
    'Authorize GitApps':'授权 GitApps','Authorize':'授权','Cancel':'取消',
    'Continue':'继续','Verify':'验证','Authentication code':'验证码',
    'Two-factor authentication':'双重验证','Use your authenticator app':'使用验证器应用',
    'Enter the code from your authenticator app':'输入验证器应用中的代码',
    'Recovery code':'恢复代码','Use a recovery code':'使用恢复代码',
    'Passkey':'通行密钥','Sign in with a passkey':'使用通行密钥登录',
    'Terms':'条款','Privacy':'隐私','Security':'安全','Contact GitHub':'联系 GitHub',
    'Incorrect username or password.':'用户名或密码不正确。',
    'Device code':'设备代码','Enter code':'输入代码',
    'Congratulations, you are all set!':'恭喜，授权完成！',
    'Your device is now connected.':'设备已连接。',
    'Enter the code displayed on your device':'输入设备上显示的代码',
    'Enter the code shown on your device':'输入设备上显示的代码',
    'GitApps by lhjyxy':'lhjyxy 的 GitApps',
    'wants to access your GitHub account':'想访问你的 GitHub 账号',
    'Authorize application':'授权应用',
    'This application will be able to':'此应用将能够',
    'Read your public information':'读取你的公开信息',
    'Access public repositories':'访问公开仓库',
    'You are being redirected':'正在跳转',
    'Please wait':'请稍候',
    'Something went wrong':'出了点问题',
    'Please try again':'请重试',
    'The code you entered is incorrect':'你输入的代码不正确',
    'This code has expired':'此代码已过期',
    'Rate limit exceeded':'请求过于频繁',
    'Verify your identity':'验证你的身份',
    'Confirm your password':'确认密码',
    'Sign in':'登录','Next':'下一步','Back':'返回','Done':'完成',
    'Email address':'邮箱地址','Or':'或','and':'和',
    'By continuing, you agree to':'继续即表示你同意',
    'Terms of Service':'服务条款','Privacy Policy':'隐私政策',
    'Forgot your password?':'忘记密码？',
    'Need help?':'需要帮助？','Contact support':'联系支持'
  };
  // 最长键优先子串替换：提示文案常与其它词同节点，
  // 整段精确匹配会漏译（提示没翻译根因）。
  var keys=Object.keys(dict).sort(function(a,b){return b.length-a.length;});
  function tr(t){
    var out=t,hit=false;
    for(var i=0;i<keys.length;i++){
      if(out.indexOf(keys[i])>=0){out=out.split(keys[i]).join(dict[keys[i]]);hit=true;}
    }
    return hit?out:null;
  }
  var walker=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT);
  var n;while(n=walker.nextNode()){
    var p=n.parentElement;
    if(!p||p.closest('input,textarea,script,style'))continue;
    var v=tr(n.nodeValue);if(v)n.nodeValue=v;
  }
  document.querySelectorAll('input[placeholder]').forEach(function(e){
    var v=tr(e.placeholder);if(v)e.placeholder=v;
  });
  document.querySelectorAll('input[type=submit],button').forEach(function(e){
    var v=tr(e.value||e.textContent||'');
    if(v){if(e.value)e.value=v;else e.textContent=v;}
  });
  return true;
})()
''';

/// 网页翻译抽取 JS（供回归测试断言密码框自检在抽取之前、
/// 整页拦截哨兵存在；生产只经 BrowserPage 内部调用）。
const browserTranslateExtractJs = _BrowserPageState._extractJs;

/// 设备授权码自动填入 JS：只填 user_code 输入框（单框或
/// 分段单字框），派发 input/change，不自动提交、不读密码。
String browserDeviceCodeFillJs(String code) {
  final safe = code.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
  return """
(function(){
  var code='$safe'; if(!code) return false;
  var set=function(e,v){
    var d=Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype,'value');
    if(d&&d.set)d.set.call(e,v);else e.value=v;
    e.dispatchEvent(new Event('input',{bubbles:true}));
    e.dispatchEvent(new Event('change',{bubbles:true}));
  };
  var one=document.querySelector('input[name="user_code"],input#user_code,input[autocomplete="one-time-code"]');
  if(one){ if(one.value!==code) set(one,code); return true; }
  var boxes=[].slice.call(document.querySelectorAll('input[maxlength="1"]'));
  var chars=code.replace(/-/g,'').split('');
  if(boxes.length>=chars.length){
    boxes.slice(0,chars.length).forEach(function(e,i){ if(e.value!==chars[i]) set(e,chars[i]); });
    return true;
  }
  return false;
})()
""";
}

class BrowserPage extends StatefulWidget {
  const BrowserPage({
    super.key,
    required this.state,
    required this.url,
    this.title = '',
    this.qrLoginExit = false,
    this.deviceCode = '',
  });

  final AppState state;
  final String url;
  final String title;
  final bool qrLoginExit;
  final String deviceCode;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  MethodChannel? _channel;

  /// Windows WebView2 适配层（安卓为 null 走原生通道）。
  /// 方法/事件协议与安卓一致，见 browser_windows.dart。
  WindowsWebview? _win;

  bool get _engineReady => _channel != null || (_win?.isReady ?? false);

  /// 统一引擎调用：安卓走 MethodChannel，Windows 走
  /// WebView2 适配层。未就绪时安卓回 null、Windows 抛
  /// StateError，调用方既有守卫（_engineReady/try）同口径。
  Future<T?> _invoke<T>(String method, [Object? args]) {
    final win = _win;
    if (win != null) {
      // 未就绪回 null 与安卓同口径，不让 fire-and-forget
      // 调用变成未处理异步错误；需要报错的入口已先查
      // _engineReady 自行抛。
      if (!win.isReady) return Future<T?>.value(null);
      return win.invoke<T>(method, args);
    }
    return _channel?.invokeMethod<T>(method, args) ?? Future<T?>.value(null);
  }

  String _url = '';
  String _title = '';

  /// 加载进度单独通知：进度变化只重建进度条/底部栏，
  /// 不整页重建（含 AndroidView）。
  final _progress = ValueNotifier<int>(0);
  bool _downloadPromptOpen = false;
  bool _canBack = false;
  bool _canForward = false;
  bool _desktop = false;
  int _textZoom = 100;
  bool _blockImages = false;
  bool _finding = false;

  /// 查找结果未回前不显示「无匹配」假状态。
  bool _findPending = false;
  int _findActive = 0;
  int _findTotal = 0;

  /// 网页翻译：默认开（设置分项持久化），菜单开启后翻译当前页，
  /// 之后新页面加载完成自动续译；关闭恢复原文。
  bool _translateOn = false;
  bool _translating = false;
  String _translatedUrl = '';

  /// 翻译代次：跳页/关闭时递增作废在途翻译；翻译中又有新请求
  /// 排队补译；动态内容脏标记轮询定时器。
  int _translateGeneration = 0;
  bool _translateQueued = false;
  Timer? _translateWatch;
  Timer? _translateEarlyTimer;
  DateTime? _translateEarlyLastAt;

  /// 上一轮有段落没译成（失败保留原文）：轮询冷却后自动重试
  /// 未译段，不用等用户再点；每页自动重试封顶，手动刷新重置。
  bool _translateHasFailed = false;
  int _translateAutoRetries = 0;
  DateTime? _translateFailedAt;

  /// 抽取 JS 自检发现密码框的页面 URL（非 GitHub 登录页等）：
  /// 整页不抽不译，轮询也不再反复抽取；跳页/手动刷新重检。
  String _passwordBlockedUrl = '';

  /// 空页退避记账：连续抽不到段落的次数与下次允许重试时刻。
  int _translateEmptyAttempts = 0;
  DateTime? _translateEmptyRetryAt;

  /// 当前页是 GitHub 凭据页（登录/会话/二次验证等）：关自动
  /// 翻译（不抽文案送翻译引擎、不回填 DOM 抢主线程），并
  /// 持有后台暂停门让测速/预热让路；离开凭据页自动恢复，
  /// 不改用户翻译设置。
  bool _credentialPauseHeld = false;

  /// 登录页看门狗状态：最近进度变化时刻、主框架失败、
  /// 本轮加载完成、三出口遮罩是否显示。1 秒定时器只在
  /// 凭据页加载中跑，离开/完成即停，不常驻耗电。
  DateTime _lastProgressChangeAt = DateTime.now();
  bool _loadFailed = false;
  bool _loadFinished = false;
  bool _watchdogShown = false;
  Timer? _watchdogTimer;
  bool get _onCredentialPage => isBrowserCredentialUrl(_url);
  bool get _translateAllowedHere =>
      shouldTranslateBrowserPage(_url, translateOn: _translateOn);

  void _syncCredentialPause() {
    final want = _onCredentialPage;
    if (want == _credentialPauseHeld) return;
    _credentialPauseHeld = want;
    if (want) {
      holdLoginBackgroundPause();
      // 在途翻译作废、排队清掉、轮询停掉：凭据页期间不抽取
      // 不联网；已回填的旧页译文随跳页 DOM 一起消失。
      _translateGeneration++;
      _translateQueued = false;
      _translateWatch?.cancel();
      _cancelEarlyTranslate();
    } else {
      releaseLoginBackgroundPause();
      if (_translateOn) _startTranslateWatch();
    }
  }

  /// 看门狗同步：凭据页且未完成才跑 1 秒检查；判定变化
  /// 才 setState。进度变化/新页面/完成/失败都经这里收口。
  void _syncWatchdog() {
    final active = _onCredentialPage && !_loadFinished;
    if (active && _watchdogTimer == null) {
      _watchdogTimer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => _syncWatchdog(),
      );
    } else if (!active) {
      _watchdogTimer?.cancel();
      _watchdogTimer = null;
    }
    final show = browserWatchdogShouldShow(
      credentialPage: _onCredentialPage,
      progress: _progress.value,
      sinceProgressChange: DateTime.now().difference(_lastProgressChangeAt),
      loadFailed: _loadFailed,
      loadFinished: _loadFinished,
    );
    if (show != _watchdogShown && mounted) {
      setState(() => _watchdogShown = show);
    }
  }

  void _cancelEarlyTranslate() {
    _translateEarlyTimer?.cancel();
    _translateEarlyTimer = null;
  }

  /// 进度事件驱动的增量早译调度：防抖合并、限频，触发时
  /// 复核开关/凭据页/密码框记账；翻译中则排队补译不并发抽。
  void _scheduleEarlyTranslate() {
    if (_translateEarlyTimer != null) return;
    if (!browserTranslateShouldStartEarly(
      progress: _progress.value,
      translateOn: _translateOn,
      credentialPage: _onCredentialPage,
      passwordBlocked: _passwordBlockedUrl == _url && _url.isNotEmpty,
      loadFinished: _loadFinished,
    )) {
      return;
    }
    _translateEarlyTimer = Timer(
      browserTranslateEarlyDelay(
        now: DateTime.now(),
        lastStartedAt: _translateEarlyLastAt,
      ),
      () {
        _translateEarlyTimer = null;
        if (!mounted ||
            !_engineReady ||
            !browserTranslateShouldStartEarly(
              progress: _progress.value,
              translateOn: _translateOn,
              credentialPage: _onCredentialPage,
              passwordBlocked: _passwordBlockedUrl == _url && _url.isNotEmpty,
              loadFinished: _loadFinished,
            )) {
          return;
        }
        _translateEarlyLastAt = DateTime.now();
        if (_translating) {
          _translateQueued = true;
          return;
        }
        _translatePage(auto: true, incremental: true, early: true);
      },
    );
  }

  /// 新一轮加载（跳页/重试/刷新）：看门狗重新计时，
  /// 旧失败/完成标记清掉，遮罩先撤等真停滞再出。
  void _resetWatchdog() {
    _lastProgressChangeAt = DateTime.now();
    _loadFailed = false;
    _loadFinished = false;
    if (_watchdogShown && mounted) {
      setState(() => _watchdogShown = false);
    }
    _syncWatchdog();
  }

  /// 看门狗三出口之一：重试加载当前页（官方直连不变）。
  void _watchdogRetry() {
    _resetWatchdog();
    _invoke('reload');
  }

  /// 看门狗遮罩：白屏卡死/加载失败时页内三出口（重试、
  /// 系统浏览器打开当前官方地址、扫码登录回登录半屏），
  /// 不再让用户对着白屏猜。凭据仍只进官方页/系统浏览器，
  /// 本遮罩不读页面、不碰密码。
  Widget _watchdogOverlay(BuildContext context) {
    final scheme = context.colorScheme;
    return Positioned.fill(
      child: ColoredBox(
        color: scheme.surface.withValues(alpha: 0.92),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _loadFailed
                      ? tr(
                          '登录页加载失败，网络可能不稳定',
                          'Sign-in page failed to load; the network may be unstable',
                        )
                      : tr(
                          '登录页加载很慢，官方直连在当前网络下可能卡住',
                          'Sign-in page is loading slowly; the direct connection may be stuck on this network',
                        ),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 16, color: scheme.onSurface),
                ),
                const SizedBox(height: AppSpace.lg),
                FilledButton(
                  onPressed: _watchdogRetry,
                  child: Text(tr('重试加载', 'Retry')),
                ),
                const SizedBox(height: AppSpace.sm),
                AppTonalButton(
                  label: tr('用系统浏览器打开', 'Open in system browser'),
                  onPressed: () => PlatformBridge.instance.openUrlChooser(_url),
                ),
                if (widget.qrLoginExit) ...[
                  const SizedBox(height: AppSpace.sm),
                  AppTonalButton(
                    label: tr('扫码登录', 'Sign in by QR code'),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _url = widget.url;
    _title = widget.title;
    _translateOn =
        widget.state.settings.autoTranslate &&
        widget.state.settings.browserTranslate;
    _syncCredentialPause();
    _resetWatchdog();
    if (defaultTargetPlatform == TargetPlatform.windows) {
      _win = WindowsWebview(
        initialUrl: widget.url,
        onEvent: _handleWebEvent,
        onReadyChanged: () {
          if (mounted) setState(() {});
        },
      )..start();
    }
    if (_translateAllowedHere) {
      _startTranslateWatch();
      // 与页面加载并行预热翻译会话，首段翻译省掉会话往返；
      // 凭据页不预热，会话往返也让路给登录主文档。
      Translator.instance.warmUp();
    }
  }

  @override
  void dispose() {
    if (_credentialPauseHeld) {
      _credentialPauseHeld = false;
      releaseLoginBackgroundPause();
    }
    _translateGeneration++;
    _translateWatch?.cancel();
    _cancelEarlyTranslate();
    _watchdogTimer?.cancel();
    // 注销原生回调，防 handler 泄漏与已销毁页面被回调。
    _channel?.setMethodCallHandler(null);
    _win?.dispose();
    _progress.dispose();
    super.dispose();
  }

  void _onCreated(int id) {
    final channel = MethodChannel('com.lhjyxy99.gitapps/webview/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      _handleWebEvent(call.method, call.arguments);
      return null;
    });
  }

  /// 引擎事件统一处理：安卓通道与 Windows WebView2 适配层
  /// 同名同形事件都进这里，外壳逻辑零分叉。
  void _handleWebEvent(String method, Object? arguments) {
    if (!mounted) return;
    switch (method) {
      case 'progress':
        final prevProgress = _progress.value;
        _progress.value = (arguments as num?)?.toInt() ?? 0;
        // 看门狗：进度真变化才刷新停滞计时；到 100 视为
        // 本轮完成撤遮罩（onPageFinished 亦会确认）。
        if (_progress.value != prevProgress) {
          _lastProgressChangeAt = DateTime.now();
          if (_progress.value < 100) _loadFinished = false;
        }
        if (_progress.value >= 100) _loadFinished = true;
        _syncWatchdog();
        // 翻译开启时新页面加载完成自动续译（同 URL 只译一次）；
        // 凭据页不自动翻译（见 _syncCredentialPause）。空页
        // 退避封顶后靠加载完成事件唤醒一次（只认 <100→100
        // 跳变，重复 100 事件不反复抽取）。
        // 文字先出来就增量早译，不等加载完成；到 100 撤早译
        // 调度并走下面收尾一轮补齐。
        if (_progress.value < 100) {
          _scheduleEarlyTranslate();
          // 登录页预翻译：文字出来就本地词典替换，不等加载完。
          if (_onCredentialPage &&
              _translateOn &&
              _progress.value >= browserTranslateEarlyMinProgress) {
            _evalJs(browserLoginDictJs);
          }
        } else {
          _cancelEarlyTranslate();
          if (_onCredentialPage && _translateOn) {
            _evalJs(browserLoginDictJs);
          }
          _fillDeviceCode();
        }
        final loadJustFinished = prevProgress < 100 && _progress.value >= 100;
        if (_progress.value >= 100 &&
            _translateAllowedHere &&
            _url.isNotEmpty &&
            _passwordBlockedUrl != _url &&
            (_url != _translatedUrl ||
                (loadJustFinished && _translateEmptyAttempts > 0))) {
          if (loadJustFinished) {
            _translateEmptyAttempts = 0;
            _translateEmptyRetryAt = null;
            if (_translatedUrl == _url) _translatedUrl = '';
          }
          // 翻译中则排队补译，不丢新页面。
          _translatePage(auto: true);
        }
      case 'page':
        final args = (arguments as Map?) ?? const {};
        final url = '${args['url'] ?? _url}';
        final t = '${args['title'] ?? ''}';
        final canBack = args['canBack'] == true;
        final canForward = args['canForward'] == true;
        // 无变化不重建整页。
        if (url == _url &&
            (t.isEmpty || t == _title) &&
            canBack == _canBack &&
            canForward == _canForward) {
          break;
        }
        setState(() {
          if (url != _url) {
            // 新页面 DOM 是原文：旧页翻译标记/标题/查找计数作废，
            // 回到曾译过的 URL 也要重新翻译，不假装已译；在途
            // 旧页翻译作废，翻译开启则排队译新页面。
            _translateGeneration++;
            // 凭据页不排队翻译；离开凭据页由轮询恢复续译。
            if (_translateOn && !isBrowserCredentialUrl(url)) {
              _translateQueued = true;
            }
            _translatedUrl = '';
            _passwordBlockedUrl = '';
            _translateEmptyAttempts = 0;
            _translateEmptyRetryAt = null;
            _translateHasFailed = false;
            _translateAutoRetries = 0;
            _translateFailedAt = null;
            _title = '';
            _lastProgressChangeAt = DateTime.now();
            _loadFailed = false;
            _loadFinished = false;
            _watchdogShown = false;
            _findActive = 0;
            _findTotal = 0;
            _findPending = false;
          }
          _url = url;
          if (t.isNotEmpty) _title = t;
          _canBack = canBack;
          _canForward = canForward;
        });
        // 进/出凭据页同步翻译停启与后台暂停门（重定向到
        // /login、二次验证跳转、登录成功跳回首页都走这里）。
        _syncCredentialPause();
        _syncWatchdog();
      case 'pageStarted':
        // 新一轮主框架加载：看门狗重新计时（重试/跳转），
        // 旧页早译调度作废，等新页进度事件再调度。
        _cancelEarlyTranslate();
        _resetWatchdog();
      case 'pageFinished':
        _fillDeviceCode();
        _cancelEarlyTranslate();
        _loadFinished = true;
        _loadFailed = false;
        _syncWatchdog();
        // 首帧译文兜底：进度 100 事件可能不发（拦截
        // 转发/缓存页），加载完成即触发翻译/登录词典，
        // 不等轮询。
        if (_onCredentialPage && _translateOn) {
          _evalJs(browserLoginDictJs);
        } else if (_translateAllowedHere &&
            _url.isNotEmpty &&
            _translatedUrl != _url) {
          _translatePage(auto: true);
        }
      case 'loadError':
        // 主框架失败：凭据页立即出三出口，非凭据页不打扰
        // （判定在 browserWatchdogShouldShow 内收口）。
        _loadFailed = true;
        _loadFinished = false;
        _syncWatchdog();
      case 'findResult':
        final args = (arguments as Map?) ?? const {};
        final active = (args['active'] as num?)?.toInt() ?? 0;
        final total = (args['total'] as num?)?.toInt() ?? 0;
        if (active != _findActive || total != _findTotal || _findPending) {
          setState(() {
            _findActive = active;
            _findTotal = total;
            _findPending = false;
          });
        }
      case 'download':
        _interceptDownload('$arguments');
      case 'external':
        _openExternal('$arguments');
      case 'downloadStarted':
        // Windows 独有：脚本主动触发的下载已落系统下载
        // 目录且无法拦截，如实提示不假装走了应用内确认。
        final args = (arguments as Map?) ?? const {};
        final path = '${args['path'] ?? ''}';
        showBanner(
          context,
          tr(
            '下载已开始（系统下载目录）：$path',
            'Download started (system Downloads folder): $path',
          ),
        );
    }
  }

  /// 外链白名单：http/https/mailto/tel/sms，以及校验过的酷安
  /// 深链（coolmarket / intent 包装，锁定官方包名）——酷安网页
  /// 「在酷安App内打开」走这条；file/content/javascript/data/blob
  /// 与任意 intent 组件仍一律拦截不外跳。
  void _openExternal(String url) {
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
    if (!PlatformBridge.isSafeExternalUrl(url)) {
      if (mounted) {
        showBanner(
          context,
          tr('已拦截不安全的外链：$scheme', 'Unsafe external links blocked: $scheme'),
          error: true,
        );
      }
      return;
    }
    PlatformBridge.instance.openUrl(url).then((ok) {
      if (!ok && mounted) {
        showBanner(
          context,
          PlatformBridge.isCoolapkDeepLink(url)
              ? tr(
                  '未能打开酷安 App（可能未安装），已留在当前网页',
                  'Could not open the Coolapk app (it may not be installed); staying on this page',
                )
              : tr('打开外链失败：$scheme', 'Failed to open external link: $scheme'),
          error: true,
        );
      }
    });
  }

  /// 下载链接拦截：任意网页触发的下载先弹确认（文件名/来源），
  /// 确认后走下载引擎；浏览器来源永不静默安装——即使设置开着
  /// 自动安装也只下载，完成后提示并由用户手动确认安装。
  Future<void> _interceptDownload(String url) async {
    if (_downloadPromptOpen) return;
    final uri = Uri.tryParse(url);
    final scheme = uri?.scheme.toLowerCase() ?? '';
    if (scheme != 'http' && scheme != 'https') {
      if (mounted) {
        showBanner(
          context,
          tr('已拦截不安全的下载链接：$scheme', 'Unsafe download links blocked: $scheme'),
          error: true,
        );
      }
      return;
    }
    // 文件名只取最后一段并解码，防路径穿越式命名。
    var name = uri?.pathSegments.lastOrNull ?? '';
    try {
      name = Uri.decodeComponent(name);
    } catch (_) {}
    name = name.replaceAll(RegExp(r'[/\\]'), '_').trim();
    if (name.isEmpty || name == '.' || name == '..') name = 'download.bin';
    final asset = ReleaseAsset(name: name, size: 0, url: url);
    final source = uri?.host ?? url;
    // 守卫覆盖确认+下载全程：下载中再触发下载不叠第二个确认框，
    // 免得确认后只换来「已有下载」假失败。
    _downloadPromptOpen = true;
    try {
      final confirmed = await showConfirmDialog(
        context,
        title: tr('下载文件？', 'Download a file?'),
        body:
            '${tr('文件名：${asset.name}\n来源：$source\n', 'File name:${asset.name} \nSource:$source')}'
            '${asset.isApk ? tr('这是安装包：只下载不自动安装，下载后由你手动确认安装。', 'This is the APK package: it is only downloaded and not installed automatically. After downloading, you have to manually confirm the installation.') : tr('文件只下载保存，不自动打开。', 'The file is only downloaded and saved, not automatically opened.')}',
        confirmLabel: tr('下载', 'Download'),
      );
      if (confirmed != true || !mounted) return;
      final path = await widget.state.downloadAsset(
        asset,
        autoInstall: false,
        installMethod: 'downloadOnly',
      );
      if (!mounted) return;
      await showDownloadSavedDialog(
        context,
        state: widget.state,
        fileName: asset.name,
        path: path,
        canInstall: asset.isApk,
      );
    } catch (e) {
      if (mounted) {
        showBanner(
          context,
          tr(
            '下载失败：${friendlyError(e)}',
            'Download failed: ${friendlyError(e)}',
          ),
          error: true,
        );
      }
    } finally {
      _downloadPromptOpen = false;
    }
  }

  Future<void> _editAddress() async {
    final text = await showAppInputDialog(
      context,
      title: tr('输入网址', 'Enter URL'),
      value: _url,
      keyboardType: TextInputType.url,
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    var url = text.trim();
    if (!url.contains('://')) url = 'https://$url';
    final uri = Uri.tryParse(url);
    final scheme = uri?.scheme.toLowerCase() ?? '';
    final host = uri?.host ?? '';
    if ((scheme != 'http' && scheme != 'https') ||
        host.isEmpty ||
        (!host.contains('.') && host != 'localhost')) {
      showBanner(
        context,
        tr('网址不完整，请输入如 example.com', 'Incomplete URL; enter e.g. example.com'),
        error: true,
      );
      return;
    }
    if (!_engineReady) {
      showBanner(
        context,
        tr('浏览器尚未就绪，请稍后再试', 'Browser is not ready yet; try again shortly'),
        error: true,
      );
      return;
    }
    // 手输镜像域名凭据路径改回官方直连（P1-3，原生 load
    // 同口径兜底）；普通网址原样加载不误拦。
    _invoke('load', Accelerator.instance.credentialDirectUrl(url) ?? url);
  }

  void _fillDeviceCode() {
    final code = widget.deviceCode;
    if (code.isEmpty) return;
    final uri = Uri.tryParse(_url);
    if (uri == null ||
        uri.host != 'github.com' ||
        !uri.path.contains('/login/device')) {
      return;
    }
    _evalJs(browserDeviceCodeFillJs(code));
    // 有界重试：登录回跳后 DOM 晚渲染时单次填码会落空。
    for (final ms in const [500, 1500, 3000]) {
      Future<void>.delayed(Duration(milliseconds: ms), () {
        if (!mounted || widget.deviceCode != code) return;
        final u = Uri.tryParse(_url);
        if (u != null &&
            u.host == 'github.com' &&
            u.path.contains('/login/device')) {
          _evalJs(browserDeviceCodeFillJs(code));
        }
      });
    }
  }

  /// 执行自有 JS 并解码返回值（原生 evalJs 回 JSON 编码字符串，
  /// 脚本本身 return JSON 字符串时需解两层）。
  Future<Object?> _evalJs(String script) async {
    final raw = await _invoke<String>('evalJs', script);
    if (raw == null || raw == 'null') return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is String &&
          (decoded.startsWith('[') || decoded.startsWith('{'))) {
        return jsonDecode(decoded);
      }
      return decoded;
    } catch (_) {
      return raw;
    }
  }

  /// 增量抽取网页文字：正文文本节点 + 标题 + placeholder/title/
  /// alt/aria-label 属性，含同源 iframe 与开放 Shadow DOM；跳过
  /// 脚本/样式/代码/编辑区/隐藏祖先。已处理节点记在 WeakMap，
  /// 重复抽取只返回新出现或被页面改过的内容（SPA/懒加载续译），
  /// 原文存 window.__gitappsOrig 供按下标回填与整体恢复。
  /// MutationObserver 只置脏标记，Dart 侧定时查脏增量续译；
  /// 自身回填/恢复期间置 applying 标记，观察器忽略不自触发。
  static const _extractJs = r'''
(function(){
  // 凭据页自检（抽取前第一步，堵 Dart 侧 _url 时序竞态：
  // 页面已跳到登录页但 page 回调还没更新 _url 时，轮询/进度
  // 触发的抽取跑在新 DOM 上）：本页/同源 iframe/开放
  // Shadow DOM 任一处有密码框（或 autocomplete 标明
  // current/new-password，含「显示密码」切成 text 的情况），
  // 整页不抽、只回哨兵，不读任何文本节点/属性外发。
  // 跨源 iframe 读不到密码框，其文本同样抽不到，不泄漏。
  function hasPassword(root){
    try{
      if(root.querySelector&&root.querySelector('input[type="password"],input[autocomplete="current-password"],input[autocomplete="new-password"]'))return true;
      var all=root.querySelectorAll?root.querySelectorAll('*'):[];
      for(var i=0;i<all.length;i++){
        if(all[i].shadowRoot&&hasPassword(all[i].shadowRoot))return true;
        if(all[i].tagName==='IFRAME'){
          try{
            var d=all[i].contentDocument;
            if(d&&hasPassword(d))return true;
          }catch(e){}
        }
      }
    }catch(e){}
    return false;
  }
  if(hasPassword(document))return JSON.stringify({blocked:'password'});
  var skip={SCRIPT:1,STYLE:1,NOSCRIPT:1,TEXTAREA:1,SELECT:1,OPTION:1,CODE:1,PRE:1,SVG:1,MATH:1,CANVAS:1};
  if(!window.__gitappsOrig){window.__gitappsOrig=[];window.__gitappsSeen=new WeakMap();window.__gitappsAttrSeen=new WeakMap();}
  var orig=window.__gitappsOrig,seen=window.__gitappsSeen,attrSeen=window.__gitappsAttrSeen;
  if(document.body&&window.__gitappsObservedBody!==document.body){
    // SPA 整页换 body 后旧观察器盯着已脱离的节点，界面变了
    // 也置不了脏标记、翻译唤不醒：发现 body 换了就重装。
    try{
      if(window.__gitappsObserver)window.__gitappsObserver.disconnect();
      window.__gitappsObserver=new MutationObserver(function(){
        if(!window.__gitappsApplying)window.__gitappsDirty=true;
      });
      // class/hidden/aria-hidden 变化会让原先隐藏的内容显形，
      // 只看 childList 会漏掉这类界面变化。
      window.__gitappsObserver.observe(document.body,{childList:true,subtree:true,characterData:true,attributes:true,attributeFilter:['class','hidden','aria-hidden']});
      window.__gitappsObservedBody=document.body;
    }catch(e){}
  }
  window.__gitappsDirty=false;
  function usable(s){
    if(!s)return false;
    if(s.length<2&&!/[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(s))return false;
    if(s.length>3000)return false;
    if(!/\p{L}/u.test(s))return false;
    if(/^(https?:\/\/|www\.)\S+$/i.test(s))return false;
    if(/^[\w.+-]+@[\w-]+(\.[\w-]+)+$/.test(s))return false;
    return true;
  }
  function hidden(el){
    for(var e=el;e&&e.nodeType===1;e=e.parentElement){
      if(skip[e.tagName])return true;
      if(e.hidden||e.getAttribute&&e.getAttribute('aria-hidden')==='true')return true;
      if(e.isContentEditable)return true;
      try{
        var st=getComputedStyle(e);
        if(st.display==='none'||st.visibility==='hidden'||st.opacity==='0')return true;
      }catch(err){}
      if(e===document.body)break;
    }
    return false;
  }
  var out=[];
  function add(entry,y){
    if(orig.length>=1200||out.length>=500)return;
    entry.i=orig.length;orig.push(entry);
    out.push({i:entry.i,t:entry.text,y:Math.round(y||0)});
  }
  function scanRoot(root,doc){
    if(!root||out.length>=500)return;
    var walker=doc.createTreeWalker(root,NodeFilter.SHOW_TEXT);
    var n;
    while((n=walker.nextNode())&&out.length<500){
      var p=n.parentElement;if(!p||hidden(p))continue;
      var s=(n.nodeValue||'').trim();if(!usable(s))continue;
      if(seen.get(n)===s)continue;
      var r=p.getBoundingClientRect();
      if(r.width===0&&r.height===0)continue;
      seen.set(n,s);
      add({kind:'text',node:n,text:s},r.top);
    }
    var els=root.querySelectorAll?root.querySelectorAll('[placeholder],[title],[alt],[aria-label]'):[];
    for(var k=0;k<els.length&&out.length<500;k++){
      var el=els[k];if(hidden(el))continue;
      var rec=attrSeen.get(el)||{};
      var attrs=['placeholder','title','alt','aria-label'];
      for(var a=0;a<attrs.length;a++){
        var v=(el.getAttribute(attrs[a])||'').trim();
        if(!usable(v)||rec[attrs[a]]===v)continue;
        rec[attrs[a]]=v;attrSeen.set(el,rec);
        add({kind:'attr',node:el,attr:attrs[a],text:v},el.getBoundingClientRect().top);
      }
    }
    var all=root.querySelectorAll?root.querySelectorAll('*'):[];
    for(var m=0;m<all.length&&out.length<500;m++){
      if(all[m].shadowRoot)scanRoot(all[m].shadowRoot,doc);
      if(all[m].tagName==='IFRAME'){
        try{
          var d=all[m].contentDocument;
          if(d&&d.body)scanRoot(d.body,d);
        }catch(e){}
      }
    }
  }
  var title=(document.title||'').trim();
  if(usable(title)&&window.__gitappsTitleSeen!==title){
    window.__gitappsTitleSeen=title;
    add({kind:'title',text:title},-1);
  }
  if(document.body)scanRoot(document.body,document);
  return JSON.stringify(out);
})()
''';

  static const _dirtyJs = r'''
(function(){var d=!!window.__gitappsDirty;return d?1:0;})()
''';

  static const _restoreJs = r'''
(function(){
  window.__gitappsApplying=true;
  var list=window.__gitappsOrig||[];var count=0;
  list.forEach(function(e){
    try{
      if(e.kind==='title'){document.title=e.text;count++;}
      else if(e.kind==='attr'&&e.node&&e.node.isConnected){e.node.setAttribute(e.attr,e.text);count++;}
      else if(e.node&&e.node.isConnected){
        var v=e.node.nodeValue||'';
        var lead=v.match(/^\s*/)[0];var tail=v.match(/\s*$/)[0];
        e.node.nodeValue=lead+e.text+tail;count++;
      }
    }catch(err){}
  });
  window.__gitappsOrig=null;window.__gitappsSeen=null;window.__gitappsAttrSeen=null;
  window.__gitappsTitleSeen=null;window.__gitappsDirty=false;
  if(window.__gitappsObserver){window.__gitappsObserver.disconnect();window.__gitappsObserver=null;}
  window.__gitappsObservedBody=null;
  window.__gitappsApplying=false;
  return count;
})()
''';

  /// 刷新翻译前清掉「抽过但没译成」的已处理标记：抽取时就记
  /// seen，翻译失败/被跳页作废的段落若不清标记，再抽永远跳过、
  /// 点刷新也译不出来。只清仍是原文的未回填段，已译段不动；
  /// 顺手压掉已脱离文档的旧记录，腾出抽取上限。
  static const _retryUnappliedJs = r'''
(function(){
  var list=window.__gitappsOrig||[];
  var seen=window.__gitappsSeen,attrSeen=window.__gitappsAttrSeen;
  var kept=[];
  list.forEach(function(e){
    if(e.kind==='title'||!e.node||e.node.isConnected)kept.push(e);
  });
  kept.forEach(function(e,idx){e.i=idx;});
  window.__gitappsOrig=kept;
  var cleared=0;
  kept.forEach(function(e){
    if(e.applied)return;
    try{
      if(e.kind==='title'){
        if(document.title===e.text){window.__gitappsTitleSeen=null;cleared++;}
      }else if(e.kind==='attr'){
        var rec=attrSeen&&attrSeen.get(e.node);
        if(rec&&rec[e.attr]===e.text){delete rec[e.attr];cleared++;}
      }else if(seen&&seen.get(e.node)===e.text){
        seen.delete(e.node);cleared++;
      }
    }catch(err){}
  });
  window.__gitappsDirty=false;
  return cleared;
})()
''';

  /// 按下标回填一批译文（渐进回填：哪批先回来先显示哪批，
  /// 不等整页译完）。回填后更新 seen 记录，增量抽取不重译。
  String _applyJs(Map<int, String> translated) {
    final payload = jsonEncode({
      for (final e in translated.entries) '${e.key}': e.value,
    });
    return '''
(function(){
  window.__gitappsApplying=true;
  var list=window.__gitappsOrig||[];
  var tr=$payload;var count=0;
  Object.keys(tr).forEach(function(k){
    var e=list[+k];if(!e||!tr[k])return;
    try{
      if(e.kind==='title'){document.title=tr[k];window.__gitappsTitleSeen=tr[k];e.applied=true;count++;}
      else if(e.kind==='attr'&&e.node&&e.node.isConnected){
        e.node.setAttribute(e.attr,tr[k]);
        var rec=window.__gitappsAttrSeen.get(e.node)||{};rec[e.attr]=tr[k];
        window.__gitappsAttrSeen.set(e.node,rec);e.applied=true;count++;
      }else if(e.node&&e.node.isConnected){
        var v=e.node.nodeValue||'';
        var lead=v.match(/^\\s*/)[0];var tail=v.match(/\\s*\$/)[0];
        e.node.nodeValue=lead+tr[k]+tail;
        window.__gitappsSeen.set(e.node,tr[k]);e.applied=true;count++;
      }
    }catch(err){}
  });
  window.__gitappsApplying=false;
  return count;
})()
''';
  }

  /// 一批唯一文本翻译：编号分隔标记拼批，标记对不上逐段兜底。
  /// 返回 (译文列表, 引擎名)；整批失败抛错由调用方隔离，
  /// 不拖垮其它批次（部分成功先回填）。
  Future<(List<String>, String)> _translateBatch(List<String> texts) async {
    // 单段缓存先行：导航/按钮等重复文案跨页零联网，只送未译段。
    final out = List<String?>.filled(texts.length, null);
    final missIdx = <int>[];
    var engine = '';
    for (var i = 0; i < texts.length; i++) {
      final hit = Translator.instance.cachedSegment(texts[i]);
      if (hit != null) {
        out[i] = hit.text;
        engine = hit.engine;
      } else {
        missIdx.add(i);
      }
    }
    if (missIdx.isEmpty) return ([for (final v in out) v!], engine);
    final miss = [for (final i in missIdx) texts[i]];
    if (miss.length == 1) {
      final r = await Translator.instance.translate(
        miss.single,
        scope: 'browser',
        priority: 2,
      );
      out[missIdx.single] = r.text;
      return ([for (final v in out) v!], r.engine);
    }
    final joined = [for (var i = 0; i < miss.length; i++) '⟦GA$i⟧${miss[i]}']
        .join('\n');
    final result = await Translator.instance.translate(
      joined,
      scope: 'browser',
      priority: 2,
    );
    final parts = <int, String>{};
    final re = RegExp(r'⟦\s*GA\s*(\d+)\s*⟧');
    final matches = re.allMatches(result.text).toList();
    for (var m = 0; m < matches.length; m++) {
      final idx = int.tryParse(matches[m].group(1) ?? '');
      if (idx == null || idx < 0 || idx >= miss.length) continue;
      final end = m + 1 < matches.length
          ? matches[m + 1].start
          : result.text.length;
      parts[idx] = result.text.substring(matches[m].end, end).trim();
    }
    if (parts.length == miss.length &&
        parts.values.every((v) => v.isNotEmpty)) {
      for (var k = 0; k < miss.length; k++) {
        out[missIdx[k]] = parts[k]!;
        // 逐段存缓存，下次同文案（跨页导航等）零联网。
        Translator.instance.rememberSegment(
          miss[k],
          TranslateResult(parts[k]!, result.engine),
        );
      }
      return ([for (final v in out) v!], result.engine);
    }
    // 标记被引擎改动：逐段并行翻译兜底（旧实现逐段串行等，
    // 一批 16 段能等十几秒），不错位回填。
    final singles = await Future.wait([
      for (final t in miss)
        Translator.instance.translate(t, scope: 'browser', priority: 2),
    ]);
    for (var k = 0; k < miss.length; k++) {
      out[missIdx[k]] = singles[k].text;
    }
    return ([for (final v in out) v!], singles.first.engine);
  }

  void _setTranslating(bool v) {
    if (!mounted) {
      _translating = v;
      return;
    }
    if (_translating != v) setState(() => _translating = v);
  }

  /// 动态内容续译轮询：翻译开启时每 3 秒查一次唤醒条件——
  /// 当前页还没译过（SPA 跳页后进度事件可能不再来、排队标记
  /// 无人消费，旧版就此睡死）、有段落失败待重试（冷却后）、
  /// 或 DOM 脏标记有新内容，任一成立就自动补译；都没有只读
  /// 一个标记，不抽取不联网。
  void _startTranslateWatch() {
    _translateWatch?.cancel();
    _translateWatch = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (!mounted || !_translateAllowedHere || _translating || !_engineReady) {
        return;
      }
      // 本页已自检出密码框：整页不译，轮询也不反复抽取；
      // 跳页清标记、手动刷新重检（密码框可能已被 SPA 移除）。
      if (_passwordBlockedUrl == _url && _url.isNotEmpty) return;
      // 新页面还没译：不等进度到 100（长加载页进度迟迟不满，
      // 界面已经变了翻译却没唤醒），直接译当前内容，之后
      // 动态续译再补后来加载的部分。空页退避期内不重抽，
      // 落到下面脏标记检查，新内容出现仍可提前唤醒。
      final emptyRetryAt = _translateEmptyRetryAt;
      final emptyBackoffActive =
          emptyRetryAt != null && DateTime.now().isBefore(emptyRetryAt);
      if (_url.isNotEmpty && _url != _translatedUrl && !emptyBackoffActive) {
        _translateQueued = false;
        _translatePage(auto: true);
        return;
      }
      // 有失败段落：冷却 15 秒后清标记重试，每页最多自动
      // 重试 3 次防引擎全挂时反复联网；手动刷新不受限。
      if (_translateHasFailed && _translateAutoRetries < 3) {
        final failedAt = _translateFailedAt;
        if (failedAt == null ||
            DateTime.now().difference(failedAt) >=
                const Duration(seconds: 15)) {
          _translateAutoRetries++;
          try {
            await _evalJs(_retryUnappliedJs);
          } catch (_) {}
          if (mounted && _translateAllowedHere && !_translating) {
            _translatePage(auto: true, incremental: true, retrying: true);
          }
          return;
        }
      }
      try {
        final dirty = await _evalJs(_dirtyJs);
        if (dirty is num && dirty > 0 && mounted && _translateAllowedHere) {
          _translatePage(auto: true, incremental: true);
        }
      } catch (_) {}
    });
  }

  Future<void> _translatePage({
    bool auto = false,
    bool incremental = false,
    bool refresh = false,
    bool retrying = false,
    bool early = false,
  }) async {
    if (!_engineReady) return;
    // 凭据页一律不翻译（含排队补译误入）：不抽文案、不联网。
    // 手动入口另有明示横幅，这里静默兜底防自动路径漏网。
    if (_onCredentialPage) {
      _translateQueued = false;
      return;
    }
    if (_translating) {
      // 翻译中跳页/新内容到达：排队，当前轮结束自动补译，
      // 不再因 _translating 挡掉导致新页面永远不译。
      _translateQueued = true;
      return;
    }
    final generation = _translateGeneration;
    final urlAtStart = _url;
    bool stale() =>
        !mounted ||
        !browserTranslateRunCurrent(
          generation: generation,
          currentGeneration: _translateGeneration,
          urlAtStart: urlAtStart,
          currentUrl: _url,
          translateOn: _translateOn,
          credentialPage: _onCredentialPage,
        );
    _setTranslating(true);
    try {
      final extracted = await _evalJs(_extractJs);
      if (stale() || !mounted) return;
      // 密码框自检哨兵：非 GitHub 登录页等整页不抽不译。
      // 记账停轮询（不记失败、不自动重试），手动点翻译明示。
      if (extracted is Map && extracted['blocked'] == 'password') {
        _passwordBlockedUrl = urlAtStart;
        _translatedUrl = urlAtStart;
        _translateQueued = false;
        _translateHasFailed = false;
        _translateFailedAt = null;
        if (!auto && mounted) {
          showBanner(
            context,
            tr(
              '本页含密码输入框，已暂停翻译，离开后自动恢复',
              'This page has a password field; translation is paused and resumes after leaving',
            ),
          );
        }
        return;
      }
      final segments = <({int i, String text, int y})>[];
      if (extracted is List) {
        for (final e in extracted) {
          if (e is Map && e['i'] is num && '${e['t'] ?? ''}'.isNotEmpty) {
            segments.add((
              i: (e['i'] as num).toInt(),
              text: '${e['t']}',
              y: (e['y'] as num?)?.toInt() ?? 0,
            ));
          }
        }
      }
      if (segments.isEmpty) {
        if (early) {
          // 加载中文字还没出来：不记空页账、不标记已译，
          // 短暂退避后由进度事件/轮询再抽，文字出现即译。
          _translateEmptyRetryAt = DateTime.now().add(
            const Duration(milliseconds: 1200),
          );
          return;
        }
        // 空页记账退避（旧实现不记账，3 秒轮询每轮重抽整页）：
        // 退避重试封顶后标记已处理停抽取；脏标记/加载完成/
        // 手动刷新仍可唤醒。刷新/重试后仍空：失败账清掉。
        _translateEmptyAttempts++;
        if (_translateEmptyAttempts >= browserTranslateEmptyMaxAttempts) {
          _translatedUrl = urlAtStart;
          _translateEmptyRetryAt = null;
        } else {
          _translateEmptyRetryAt = DateTime.now().add(
            browserTranslateEmptyRetryDelay(_translateEmptyAttempts),
          );
        }
        if (refresh || retrying) {
          _translatedUrl = urlAtStart;
          _translateHasFailed = false;
          _translateFailedAt = null;
          _translateAutoRetries = 0;
        }
        if (!auto && mounted) {
          showBanner(
            context,
            refresh
                ? tr(
                    '本页已翻译，没有新的可翻译内容',
                    'Already translated; nothing new to translate',
                  )
                : tr('本页没有可翻译的文字', 'No translatable text on this page'),
          );
        }
        return;
      }
      _translateEmptyAttempts = 0;
      _translateEmptyRetryAt = null;
      // 视口内优先：可见区先译先显示，其次下方、最后上方。
      final viewH = MediaQuery.sizeOf(context).height;
      int rank(int y) =>
          (y >= 0 && y <= viewH) ? y : (y > viewH ? 100000 + y : 200000 - y);
      segments.sort((a, b) => rank(a.y).compareTo(rank(b.y)));
      // 去重：导航/按钮等重复文案只译一次，译文回填全部下标；
      // 已是目标语种为主的段落不送翻译。
      final byText = <String, List<int>>{};
      var skippedCredential = 0;
      for (final s in segments) {
        // 疑似凭据段落逐段跳过保留原文，不外发、也不拖垮
        // 整批（引擎入口另有整段拦截兜底）。
        if (looksLikeCredentialText(s.text)) {
          skippedCredential++;
          continue;
        }
        if (isMostlyTarget(s.text, Translator.instance.target)) continue;
        byText.putIfAbsent(s.text, () => []).add(s.i);
      }
      if (byText.isEmpty) {
        _translatedUrl = urlAtStart;
        if (refresh || retrying) {
          _translateHasFailed = false;
          _translateFailedAt = null;
          _translateAutoRetries = 0;
        }
        if (!auto && mounted) {
          showBanner(
            context,
            skippedCredential > 0
                ? tr(
                    '疑似凭据内容已跳过翻译，其余无可翻译文字',
                    'Possible credential content was skipped; nothing else to translate',
                  )
                : refresh
                ? tr(
                    '本页已翻译，没有新的可翻译内容',
                    'Already translated; nothing new to translate',
                  )
                : tr(
                    '本页已是${Translator.instance.targetLabel}，无需翻译',
                    'This page is already in ${Translator.instance.targetLabel}; no translation needed',
                  ),
          );
        }
        return;
      }
      if (!auto && mounted) {
        showBanner(context, tr('正在翻译本页…', 'Translating this page…'));
      }
      // 分批（每批 ≤24 段/≤1200 字，单段超长自成一批由引擎内
      // 分片），6 路并行 + 渐进回填；单批失败隔离保留原文。
      // 旧 16 段/700 字 + 3 路时整页要排很多轮往返，体感极慢。
      final unique = byText.keys.toList();
      final batches = <List<String>>[];
      var batch = <String>[];
      var chars = 0;
      for (final t in unique) {
        if (batch.isNotEmpty &&
            (batch.length >= 24 || chars + t.length > 1200)) {
          batches.add(batch);
          batch = [];
          chars = 0;
        }
        batch.add(t);
        chars += t.length + 12;
      }
      if (batch.isNotEmpty) batches.add(batch);
      var appliedCount = 0;
      var failedCount = 0;
      var engine = '';
      var nextBatch = 0;
      Future<void> worker() async {
        while (nextBatch < batches.length) {
          if (stale()) return;
          final texts = batches[nextBatch++];
          try {
            final (translated, eng) = await _translateBatch(texts);
            if (stale()) return;
            if (eng.isNotEmpty && eng != '原文') engine = eng;
            final payload = <int, String>{};
            for (var k = 0; k < texts.length; k++) {
              for (final idx in byText[texts[k]]!) {
                payload[idx] = translated[k];
              }
            }
            final applied = await _evalJs(_applyJs(payload));
            if (applied is num) appliedCount += applied.toInt();
          } catch (_) {
            failedCount += texts.length;
          }
        }
      }

      // 预翻译（early/incremental）并发上限 2，收尾轮 6。
      final maxConcurrent = (early || incremental)
          ? browserPreTranslateMaxConcurrent
          : 6;
      await Future.wait([
        for (var w = 0; w < maxConcurrent && w < batches.length; w++) worker(),
      ]);
      if (stale()) return;
      _translatedUrl = urlAtStart;
      // 失败段落记账：轮询冷却后清标记自动重试，手动刷新
      // 立即重试；只有刷新/重试轮全部译成才清账，普通增量
      // 成功不能误清之前失败的段落。
      if (failedCount > 0) {
        _translateHasFailed = true;
        _translateFailedAt = DateTime.now();
      } else if (refresh || retrying) {
        _translateHasFailed = false;
        _translateFailedAt = null;
        _translateAutoRetries = 0;
      }
      if (appliedCount == 0) {
        // 一处都没译成不报假成功；自动续译失败不反复弹横幅。
        if (!incremental && mounted) {
          showBanner(
            context,
            tr(
              '网页翻译失败，可点底部翻译按钮重试',
              'Page translation failed; tap the translate button to retry',
            ),
            error: true,
          );
        }
        return;
      }
      if (!incremental && mounted) {
        showBanner(
          context,
          failedCount > 0
              ? tr(
                  '已翻译 $appliedCount 处为${Translator.instance.targetLabel}（$engine），$failedCount 段失败保留原文，点底部翻译按钮可刷新重试，菜单可关闭恢复',
                  'Translated $appliedCount passages to ${Translator.instance.targetLabel} ($engine); $failedCount failed and kept original — tap the translate button to retry',
                )
              : refresh
              ? tr(
                  '已刷新翻译 $appliedCount 处为${Translator.instance.targetLabel}（$engine），菜单可关闭恢复原文',
                  'Refreshed translation of $appliedCount passages to ${Translator.instance.targetLabel} ($engine); turn off in the menu to restore',
                )
              : tr(
                  '已翻译 $appliedCount 处文字为${Translator.instance.targetLabel}（$engine），菜单可关闭恢复原文',
                  'Translated $appliedCount passages to ${Translator.instance.targetLabel} ($engine); turn off in the menu to restore',
                ),
        );
      }
    } catch (e) {
      if (!stale()) {
        _translateHasFailed = true;
        _translateFailedAt = DateTime.now();
        // 记账已处理本页：轮询走失败冷却/封顶重试，不再因
        // 「未译」分支每 3 秒重抽重译绕过冷却。
        _translatedUrl = urlAtStart;
      }
      if (!stale() && mounted && !incremental) {
        showBanner(
          context,
          auto
              ? tr(
                  '网页翻译失败，可点底部翻译按钮重试',
                  'Page translation failed; tap the translate button to retry',
                )
              : '${tr('网页翻译失败', 'Page translation failed')}：${friendlyError(e)}',
          error: true,
        );
      }
    } finally {
      _setTranslating(false);
      if (_translateQueued &&
          mounted &&
          _translateAllowedHere &&
          _passwordBlockedUrl != _url) {
        _translateQueued = false;
        _translatePage(auto: true, incremental: true);
      } else {
        _translateQueued = false;
      }
    }
  }

  /// 底部翻译按钮（lhj 定版：不再是开关）：没开启时点按开启
  /// 并直接翻译本页；已开启时点按刷新翻译——清掉失败段落的
  /// 已处理标记、重抽当前界面新内容立即补译，界面变了翻译
  /// 没唤醒时点一下就醒。恢复原文走菜单开关。
  Future<void> _refreshTranslate() async {
    if (_onCredentialPage) {
      // 凭据页手动点翻译也暂停：不改设置，离开后自动恢复。
      showBanner(
        context,
        tr(
          '登录/账号页面已暂停翻译，离开后自动恢复',
          'Translation is paused on sign-in/account pages and resumes after leaving',
        ),
      );
      return;
    }
    if (!_engineReady) {
      showBanner(
        context,
        tr('浏览器尚未就绪，请稍后再试', 'Browser is not ready yet; try again shortly'),
        error: true,
      );
      return;
    }
    if (!_translateOn) {
      setState(() => _translateOn = true);
      widget.state.updateSettings((s) {
        s.browserTranslate = true;
        s.autoTranslate = true;
      });
      _translatedUrl = '';
      _passwordBlockedUrl = '';
      _translateEmptyAttempts = 0;
      _translateEmptyRetryAt = null;
      _translateHasFailed = false;
      _translateAutoRetries = 0;
      _translateFailedAt = null;
      _startTranslateWatch();
      Translator.instance.warmUp();
      await _translatePage();
      return;
    }
    // 已开启：确保轮询活着，翻译中则排队补译新内容，
    // 不打断在途批次也不丢这次刷新。
    _startTranslateWatch();
    if (_translating) {
      _translateQueued = true;
      showBanner(
        context,
        tr(
          '正在翻译，完成后自动补译新内容',
          'Translating; new content will follow automatically',
        ),
      );
      return;
    }
    _translateAutoRetries = 0;
    // 手动刷新重检：空页退避与密码框记账清掉，抽取 JS
    // 自检仍整页拦截密码页（只回哨兵不抽文本）。
    _passwordBlockedUrl = '';
    _translateEmptyAttempts = 0;
    _translateEmptyRetryAt = null;
    try {
      await _evalJs(_retryUnappliedJs);
    } catch (_) {}
    if (!mounted || !_translateOn) return;
    _translatedUrl = '';
    await _translatePage(refresh: true);
  }

  /// 菜单开关：持久化分项设置；开启立即翻译当前页，关闭恢复原文。
  /// 凭据页上开启只记设置不译本页（离开后轮询自动续译）。
  Future<void> _toggleTranslate() async {
    final next = !_translateOn;
    _translateGeneration++; // 作废在途翻译，防关掉后译文又回填
    _translateQueued = false;
    _passwordBlockedUrl = '';
    _translateEmptyAttempts = 0;
    _translateEmptyRetryAt = null;
    _translateHasFailed = false;
    _translateAutoRetries = 0;
    _translateFailedAt = null;
    setState(() => _translateOn = next);
    widget.state.updateSettings((s) {
      s.browserTranslate = next;
      if (next) s.autoTranslate = true;
    });
    if (next) {
      _translatedUrl = '';
      if (_onCredentialPage) {
        showBanner(
          context,
          tr(
            '翻译已开启，登录/账号页面暂停翻译，离开后自动恢复',
            'Translation on; paused on sign-in/account pages and resumes after leaving',
          ),
        );
        return;
      }
      _startTranslateWatch();
      await _translatePage();
    } else {
      _translateWatch?.cancel();
      _cancelEarlyTranslate();
      _translatedUrl = '';
      final restored = await _evalJs(_restoreJs);
      if (mounted) {
        showBanner(
          context,
          restored is num && restored > 0
              ? tr('网页翻译已关闭，已恢复原文', 'Page translation off; original restored')
              : tr('网页翻译已关闭', 'Page translation off'),
        );
      }
    }
  }

  /// 更多菜单（UI2 分组列表 sheet）：电脑版/手机版真切换（换 UA
  /// 重载）、刷新/前进/停止、复制/分享链接、系统浏览器选择器打开。
  Future<void> _showMore() async {
    final action = await showSheet<String>(
      context: context,
      builder: (sheetContext) => PrismScaffold(
        bar: prismBar(
          sheetContext,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('更多', 'More')),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: tr('页面', 'Page'),
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.compass,
                    size: AppIconSize.md,
                  ),
                  title: Text(
                    _desktop
                        ? tr('切换到手机版', 'Switch to mobile version')
                        : tr('访问电脑版', 'Visit PC version'),
                  ),
                  subtitle: Text(
                    _desktop
                        ? tr('当前：电脑版', 'Current: PC version')
                        : tr('当前：手机版', 'Current: Mobile version'),
                  ),
                  trailing: SelectionCheck(visible: _desktop),
                  onPressed: () => Navigator.of(sheetContext).pop('desktop'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.refresh,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('刷新', 'Refresh')),
                  onPressed: () => Navigator.of(sheetContext).pop('reload'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.translate,
                    size: AppIconSize.md,
                  ),
                  title: Text(
                    _translateOn
                        ? tr('恢复原文', 'Show original')
                        : tr(
                            '翻译本页为${Translator.instance.targetLabel}',
                            'Translate page to ${Translator.instance.targetLabel}',
                          ),
                  ),
                  subtitle: Text(
                    _translating
                        ? tr('翻译中…', 'Translating…')
                        : _translateOn
                        ? tr('已开启，新页面自动翻译', 'On — new pages auto-translate')
                        : tr(
                            '已关闭，开启后译为${Translator.instance.targetLabel}',
                            'Off; turn on to translate to ${Translator.instance.targetLabel}',
                          ),
                  ),
                  trailing: SelectionCheck(visible: _translateOn),
                  onPressed: () => Navigator.of(sheetContext).pop('translate'),
                ),
                if (_canForward)
                  DecorationListItem(
                    leading: const GlyphIcon(
                      Glyphs.chevronForward,
                      size: AppIconSize.md,
                    ),
                    title: Text(tr('前进', 'Move forward')),
                    onPressed: () => Navigator.of(sheetContext).pop('forward'),
                  ),
                if (_progress.value > 0 && _progress.value < 100)
                  DecorationListItem(
                    leading: const GlyphIcon(
                      AppGlyphs.pause,
                      size: AppIconSize.md,
                    ),
                    title: Text(tr('停止加载', 'Stop loading')),
                    onPressed: () => Navigator.of(sheetContext).pop('stop'),
                  ),
              ],
            ),
            generateSection(
              title: tr('链接', 'Link'),
              footer: _url,
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.link,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('复制链接', 'Copy link')),
                  onPressed: () => Navigator.of(sheetContext).pop('copy'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.share,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('分享链接', 'Share link')),
                  onPressed: () => Navigator.of(sheetContext).pop('share'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.external,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('在浏览器中打开', 'Open in browser')),
                  subtitle: Text(
                    tr('选择手机上的浏览器', 'Choose the browser on your phone'),
                  ),
                  onPressed: () => Navigator.of(sheetContext).pop('chooser'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.settings,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('输入网址', 'Enter URL')),
                  onPressed: () => Navigator.of(sheetContext).pop('edit'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'desktop':
        final nextDesktop = !_desktop;
        try {
          if (!_engineReady) throw StateError('webview not ready');
          await _invoke('setDesktopMode', nextDesktop);
          if (!mounted) return;
          setState(() => _desktop = nextDesktop);
          showBanner(
            context,
            _desktop
                ? tr('已切换电脑版', 'Switched to PC version')
                : tr('已切换手机版', 'Switched to mobile version'),
          );
        } catch (_) {
          if (mounted) {
            showBanner(
              context,
              tr('切换失败，浏览器尚未就绪', 'Switch failed; browser not ready'),
              error: true,
            );
          }
        }
      case 'reload':
        _translatedUrl = '';
        _resetWatchdog();
        _invoke('reload');
      case 'translate':
        _toggleTranslate();
      case 'forward':
        _invoke('forward');
      case 'stop':
        _invoke('stop');
      case 'copy':
        await Clipboard.setData(ClipboardData(text: _url));
        if (mounted) showBanner(context, tr('链接已复制', 'Link copied'));
      case 'share':
        PlatformBridge.instance.shareText(_url, title: _title);
      case 'chooser':
        PlatformBridge.instance.openUrlChooser(_url);
      case 'edit':
        _editAddress();
    }
  }

  /// 页内查找：统一输入弹窗输入，原生 findAllAsync 高亮，
  /// 底部查找条上一个/下一个/关闭。
  Future<void> _findInPage() async {
    final text = await showAppInputDialog(
      context,
      title: tr('查找页内文字', 'Find text on page'),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() {
      _finding = true;
      _findPending = true;
      _findActive = 0;
      _findTotal = 0;
    });
    try {
      if (!_engineReady) throw StateError('webview not ready');
      await _invoke('find', text.trim());
    } catch (_) {
      if (mounted) {
        setState(() {
          _finding = false;
          _findPending = false;
        });
        showBanner(
          context,
          tr('查找失败，浏览器尚未就绪', 'Find failed; browser not ready'),
          error: true,
        );
      }
    }
  }

  void _closeFind() {
    _invoke('clearFind');
    setState(() {
      _finding = false;
      _findPending = false;
    });
  }

  Future<void> _setTextZoom(int zoom) async {
    int? applied;
    try {
      applied = await _invoke<int>('setTextZoom', zoom);
    } catch (_) {
      applied = null;
    }
    if (!mounted) return;
    if (applied == null) {
      showBanner(
        context,
        tr('文字大小调整失败，浏览器尚未就绪', 'Text size failed; browser not ready'),
        error: true,
      );
      return;
    }
    setState(() => _textZoom = applied!);
    showBanner(context, tr('文字大小 $_textZoom%', 'Text size $_textZoom%'));
  }

  /// 底部工具栏二级菜单（分组列表 sheet）：与顶部「更多」分工——
  /// 顶部管电脑版/复制/分享/系统浏览器；底部管页内工具与浏览数据。
  Future<void> _showBottomMenu() async {
    final action = await showSheet<String>(
      context: context,
      builder: (sheetContext) => PrismScaffold(
        bar: prismBar(
          sheetContext,
          AppBar(
            leading: IconButton(
              onPressed: () => Navigator.of(sheetContext).pop(),
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭', 'Close'),
            ),
            title: Text(tr('页面工具', 'Page tools')),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: tr('页内工具', 'In-page tools'),
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.translate,
                    size: AppIconSize.md,
                  ),
                  title: Text(
                    _translateOn
                        ? tr('恢复原文', 'Show original')
                        : tr(
                            '翻译本页为${Translator.instance.targetLabel}',
                            'Translate page to ${Translator.instance.targetLabel}',
                          ),
                  ),
                  subtitle: Text(
                    _translating
                        ? tr('翻译中…', 'Translating…')
                        : _translateOn
                        ? tr('已开启，新页面自动翻译', 'On — new pages auto-translate')
                        : tr(
                            '已关闭，开启后译为${Translator.instance.targetLabel}',
                            'Off; turn on to translate to ${Translator.instance.targetLabel}',
                          ),
                  ),
                  trailing: SelectionCheck(visible: _translateOn),
                  onPressed: () => Navigator.of(sheetContext).pop('translate'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(Glyphs.search, size: AppIconSize.md),
                  title: Text(tr('查找页内文字', 'Find text on page')),
                  onPressed: () => Navigator.of(sheetContext).pop('find'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.plus,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('放大文字', 'Enlarge text')),
                  subtitle: Text(tr('当前 $_textZoom%', 'Current $_textZoom%')),
                  onPressed: () => Navigator.of(sheetContext).pop('zoomIn'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.arrowUp,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('缩小文字', 'Reduce text')),
                  subtitle: Text(tr('当前 $_textZoom%', 'Current $_textZoom%')),
                  onPressed: () => Navigator.of(sheetContext).pop('zoomOut'),
                ),
                if (_textZoom != 100)
                  DecorationListItem(
                    leading: const GlyphIcon(
                      AppGlyphs.refresh,
                      size: AppIconSize.md,
                    ),
                    title: Text(tr('恢复默认文字大小', 'Restore default text size')),
                    onPressed: () =>
                        Navigator.of(sheetContext).pop('zoomReset'),
                  ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.file,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('无图模式', 'No picture mode')),
                  subtitle: Text(
                    _blockImages
                        ? tr('已开启，省流量', 'Already enabled, save traffic')
                        : tr('关闭', 'Close'),
                  ),
                  trailing: SelectionCheck(visible: _blockImages),
                  onPressed: () => Navigator.of(sheetContext).pop('images'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.arrowUp,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('回到顶部', 'Back to top')),
                  onPressed: () => Navigator.of(sheetContext).pop('top'),
                ),
              ],
            ),
            generateSection(
              title: tr('浏览数据', 'Browse data'),
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.trash,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('清除缓存', 'Clear cache')),
                  onPressed: () => Navigator.of(sheetContext).pop('cache'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.trash,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('清除浏览数据', 'Clear cookies')),
                  subtitle: Text(
                    tr('网页登录状态会失效', 'Web page login status will be invalid'),
                  ),
                  onPressed: () => Navigator.of(sheetContext).pop('cookies'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.log, size: AppIconSize.md),
                  title: Text(tr('清除历史记录', 'Clear history')),
                  onPressed: () => Navigator.of(sheetContext).pop('history'),
                ),
              ],
            ),
            generateSection(
              title: tr('本页', 'This page'),
              footer: _url,
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.info,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('页面信息', 'Page information')),
                  subtitle: Text(
                    _title.isEmpty ? _url : _title,
                    maxLines: 3,
                    softWrap: true,
                  ),
                  onPressed: () => Navigator.of(sheetContext).pop('info'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(
                    AppGlyphs.link,
                    size: AppIconSize.md,
                  ),
                  title: Text(tr('复制页面标题', 'Copy page title')),
                  onPressed: () => Navigator.of(sheetContext).pop('copyTitle'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'translate':
        _toggleTranslate();
      case 'find':
        _findInPage();
      case 'zoomIn':
        _setTextZoom((_textZoom + 10).clamp(50, 300));
      case 'zoomOut':
        _setTextZoom((_textZoom - 10).clamp(50, 300));
      case 'zoomReset':
        _setTextZoom(100);
      case 'images':
        final nextBlock = !_blockImages;
        try {
          if (!_engineReady) throw StateError('webview not ready');
          await _invoke('setBlockImages', nextBlock);
          if (!mounted) return;
          setState(() => _blockImages = nextBlock);
          showBanner(
            context,
            _blockImages
                ? tr('无图模式已开启', 'No picture mode is on')
                : tr('无图模式已关闭', 'Pictureless mode is turned off'),
          );
        } catch (_) {
          if (mounted) {
            showBanner(
              context,
              tr(
                '无图模式切换失败，浏览器尚未就绪',
                'No-picture toggle failed; browser not ready',
              ),
              error: true,
            );
          }
        }
      case 'top':
        _invoke('scrollTop');
      case 'cache':
        try {
          if (!_engineReady) throw StateError('webview not ready');
          await _invoke('clearCache');
          if (mounted) showBanner(context, tr('缓存已清除', 'Cache cleared'));
        } catch (_) {
          if (mounted) {
            showBanner(
              context,
              tr('清除失败，浏览器尚未就绪', 'Clear failed; browser not ready'),
              error: true,
            );
          }
        }
      case 'cookies':
        try {
          if (!_engineReady) throw StateError('webview not ready');
          await _invoke('clearCookies');
          if (mounted) showBanner(context, tr('浏览数据已清除', 'Cookie cleared'));
        } catch (_) {
          if (mounted) {
            showBanner(
              context,
              tr('清除失败，浏览器尚未就绪', 'Clear failed; browser not ready'),
              error: true,
            );
          }
        }
      case 'history':
        try {
          if (!_engineReady) throw StateError('webview not ready');
          await _invoke('clearHistory');
          if (mounted) showBanner(context, tr('历史记录已清除', 'History cleared'));
        } catch (_) {
          if (mounted) {
            showBanner(
              context,
              tr('清除失败，浏览器尚未就绪', 'Clear failed; browser not ready'),
              error: true,
            );
          }
        }
      case 'copyTitle':
        final copyTitle = _title.isEmpty ? _url : _title;
        await Clipboard.setData(ClipboardData(text: copyTitle));
        if (mounted) {
          showBanner(
            context,
            _title.isEmpty
                ? tr('本页暂无标题，已复制链接', 'No page title yet; link copied')
                : tr('标题已复制', 'Title copied'),
          );
        }
      case 'info':
        showBanner(
          context,
          '${Uri.tryParse(_url)?.host ?? _url}'
          '${tr('${_desktop ? tr(' · 电脑版', '· PC version') : tr(' · 手机版', '·Mobile version')} · 文字 $_textZoom%', '${_desktop ? tr(' · 电脑版', '· PC version') : tr(' · 手机版', '·Mobile version')} · Text $_textZoom%')}',
        );
    }
  }

  /// 悬浮整栏面（底栏/查找栏）：G1 起整栏一 pane、内钮
  /// 实色不再套，G0 真关退实色栏（修旧霜面漏网+双层）。
  Widget _floatingBar(BuildContext context, Widget child) {
    final scheme = context.colorScheme;
    if (!context.glassEnabled(GlassLayer.floating)) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: scheme.surfaceContainerHighest,
          shape: AppShape.full,
        ),
        child: child,
      );
    }
    return LiquidGlass(
      style: LiquidGlassStyle.regular(scheme),
      child: GlassDepthScope(depth: 1, child: child),
    );
  }

  /// 底部工具栏：后退/前进/刷新（加载中变停止）/查找/菜单。
  /// 不可用按钮置灰；菜单开底部二级菜单（页面工具）。
  Widget _bottomBar(BuildContext context, {bool compact = false}) {
    final scheme = context.colorScheme;
    Widget btn(
      Glyph glyph,
      String tooltip,
      VoidCallback? onPressed, {
      bool active = false,
    }) {
      return IconButton(
        onPressed: onPressed,
        iconSize: 20,
        padding: const EdgeInsets.all(4),
        style: const ButtonStyle(minimumSize: Size.square(36)),
        icon: GlyphIcon(
          glyph,
          size: AppIconSize.sm,
          color: onPressed == null
              ? scheme.onSurfaceVariant
              : active
              ? scheme.primary
              : null,
        ),
        tooltip: tooltip,
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: _progress,
      builder: (context, progress, _) {
        final loading = progress > 0 && progress < 100;
        return _floatingBar(
          context,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 输入时操作栏留在下面收缩成更多（三个点），
                // 不跟键盘弹上去、不整条消失。
                if (compact)
                  btn(Glyphs.more, tr('更多', 'More'), _showBottomMenu)
                else ...[
                  btn(
                    Glyphs.chevronBack,
                    tr('后退', 'Back'),
                    _canBack ? () => _invoke('back') : null,
                  ),
                  btn(
                    Glyphs.chevronForward,
                    tr('前进', 'Move forward'),
                    _canForward ? () => _invoke('forward') : null,
                  ),
                  btn(
                    loading ? AppGlyphs.pause : AppGlyphs.refresh,
                    loading ? tr('停止加载', 'Stop loading') : tr('刷新', 'Refresh'),
                    () {
                      if (!loading) {
                        _translatedUrl = '';
                        _resetWatchdog();
                      }
                      _invoke(loading ? 'stop' : 'reload');
                    },
                  ),
                  btn(
                    Glyphs.search,
                    tr('查找页内文字', 'Find text on page'),
                    _findInPage,
                  ),
                  // 可见翻译按钮：不是开关——未开启点按开启并翻译
                  // 本页，已开启点按刷新翻译（补译新界面/失败段落），
                  // 高亮表示已开启；恢复原文在菜单里。
                  btn(
                    AppGlyphs.translate,
                    _translating
                        ? tr('翻译中…', 'Translating…')
                        : _translateOn
                        ? tr('刷新翻译', 'Refresh translation')
                        : tr(
                            '翻译本页为${Translator.instance.targetLabel}',
                            'Translate page to ${Translator.instance.targetLabel}',
                          ),
                    _refreshTranslate,
                    active: _translateOn,
                  ),
                  btn(Glyphs.more, tr('页面工具', 'Page tools'), _showBottomMenu),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// 查找条：命中计数 + 上一个/下一个/关闭，悬浮于底部工具栏上方。
  Widget _findBar(BuildContext context) {
    final scheme = context.colorScheme;
    return _floatingBar(
      context,
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                _findPending
                    ? tr('查找中…', 'Finding…')
                    : _findTotal == 0
                    ? tr('无匹配', 'No match')
                    : '${_findActive + 1}/$_findTotal',
                style: TextStyle(fontSize: 14, color: scheme.onSurface),
              ),
            ),
            IconButton(
              iconSize: 20,
              padding: const EdgeInsets.all(4),
              style: const ButtonStyle(minimumSize: Size.square(36)),
              onPressed: _findTotal == 0
                  ? null
                  : () => _invoke('findNext', false),
              icon: const GlyphIcon(AppGlyphs.arrowUp),
              tooltip: tr('上一个', 'Previous'),
            ),
            IconButton(
              iconSize: 20,
              padding: const EdgeInsets.all(4),
              style: const ButtonStyle(minimumSize: Size.square(36)),
              onPressed: _findTotal == 0
                  ? null
                  : () => _invoke('findNext', true),
              icon: const GlyphIcon(Glyphs.chevronDown),
              tooltip: tr('下一个', 'Next'),
            ),
            IconButton(
              iconSize: 20,
              padding: const EdgeInsets.all(4),
              style: const ButtonStyle(minimumSize: Size.square(36)),
              onPressed: _closeFind,
              icon: const GlyphIcon(Glyphs.close),
              tooltip: tr('关闭查找', 'Close search'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = Uri.tryParse(_url)?.host ?? _url;
    return PopScope(
      canPop: !_canBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _invoke('back');
      },
      child: PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: GlassBackButton(
              onPressed: () {
                if (_canBack) {
                  _invoke('back');
                } else {
                  Navigator.of(context).maybePop();
                }
              },
            ),
            title: Text(
              _title.isEmpty ? host : _title,
              maxLines: 3,
              softWrap: true,
            ),
            // 顶栏两个按钮：左边返回（leading），右边在浏览器中
            // 打开——弹系统浏览器选择器，可选手机上任意浏览器。
            actions: [
              IconButton(
                onPressed: _showMore,
                icon: const GlyphIcon(Glyphs.more),
                tooltip: tr('更多', 'More'),
              ),
              IconButton(
                onPressed: () => PlatformBridge.instance.openUrlChooser(_url),
                icon: const GlyphIcon(AppGlyphs.external),
                tooltip: tr('在浏览器中打开', 'Open in browser'),
              ),
            ],
          ),
        ),
        body: Column(
          children: [
            SizedBox(height: context.contentTopPadding),
            // 地址胶囊：点按用统一输入弹窗改网址。
            Padding(
              padding: EdgeInsets.fromLTRB(
                AppPageMetrics.horizontal,
                2,
                AppPageMetrics.horizontal,
                6,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: tr(
                        '地址栏，点按输入网址，当前 $_url',
                        'In the address bar, tap to enter the URL, currently $_url',
                      ),
                      onTap: _editAddress,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _editAddress,
                        child: GlassSurface(
                          layer: GlassLayer.floating,
                          radius: AppCorner.lg,
                          padding: EdgeInsets.fromLTRB(
                            AppPageMetrics.horizontal,
                            8,
                            AppPageMetrics.horizontal,
                            8,
                          ),
                          color: context.colorScheme.surfaceContainerHighest,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _url,
                            maxLines: 3,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 14,
                              color: context.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 加载进度条（原生 WebChromeClient 回报）。
            SizedBox(
              height: 3,
              child: ValueListenableBuilder<int>(
                valueListenable: _progress,
                builder: (context, progress, _) =>
                    progress > 0 && progress < 100
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: progress / 100,
                          child: Container(color: context.colorScheme.primary),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Positioned.fill(
                    // Windows 走 WebView2（browser_windows.dart
                    // 适配层，Texture 合成）；初始化失败（多为
                    // WebView2 Runtime 缺失）如实占位并引导系统
                    // 浏览器打开，不假装已加载。
                    child: defaultTargetPlatform == TargetPlatform.windows
                        ? (_win?.failed ?? false)
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          '${_win?.failure ?? ''}\n$_url',
                                          textAlign: TextAlign.center,
                                        ),
                                        const SizedBox(height: 16),
                                        AppTonalButton(
                                          label: tr(
                                            '用系统浏览器打开',
                                            'Open in system browser',
                                          ),
                                          onPressed: () => PlatformBridge
                                              .instance
                                              .openUrlChooser(_url),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : (_win?.isReady ?? false)
                              ? _win!.buildView()
                              : const Center(
                                  child: Padding(
                                    padding: EdgeInsets.all(24),
                                    child: Text(
                                      '…',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                                )
                        : AndroidView(
                            viewType: 'com.lhjyxy99.gitapps/webview',
                            creationParams: {
                              'url': widget.url,
                              // 已知加速镜像域名+前缀：原生层据此拦截
                              // 页内相对跳转到凭据路径并改回官方直连，
                              // 无关站点同名路径不误拦（P1-3）。
                              'mirrorSpecs': [
                                for (final spec
                                    in Accelerator.instance.webMirrorSpecs())
                                  spec.encoded,
                              ],
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                            onPlatformViewCreated: _onCreated,
                          ),
                  ),
                  // 登录页看门狗三出口遮罩（卡死/失败才出）。
                  if (_watchdogShown) _watchdogOverlay(context),
                  // 底部液态玻璃工具栏（悬浮），查找条在其上方。
                  // 键盘弹起隐藏避让，不压登录密码框；收起滑回。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 8 + MediaQuery.paddingOf(context).bottom,
                    child: Builder(
                      builder: (context) {
                        final keyboardUp = !browserToolbarVisibleForKeyboard(
                          MediaQuery.viewInsetsOf(context).bottom,
                        );
                        // 操作栏固定在屏幕底部（不加键盘 inset，
                        // 不跟键盘弹上去）；输入时收缩成更多。
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_finding && !keyboardUp) ...[
                              _findBar(context),
                              const SizedBox(height: AppSpace.sm),
                            ],
                            _bottomBar(context, compact: keyboardUp),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
