// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps iOS 开发者预览版4（测试版，非正式版）
/// Flutter + prism_ui，iOS 重构：下载安装 iOS 文件，五种侧载方式。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher, PointerDeviceKind;

import 'package:flutter/foundation.dart'
    show FlutterError, defaultTargetPlatform;

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart' as cui;

import 'engine/authorship.dart';
import 'engine/avatar_cache.dart';
import 'engine/diagnostics.dart';
import 'engine/link_parse.dart';
import 'engine/platform.dart';
import 'engine/settings.dart';
import 'engine/state.dart';
import 'ui/bar.dart';
import 'ui/browser.dart';
import 'ui/common.dart';
import 'ui/glyphs.dart';
import 'ui/installed.dart';
import 'ui/link_open.dart';
import 'ui/onboarding.dart';
import 'ui/l10n.dart';
import 'ui/pages.dart';
import 'ui/profile.dart';
import 'ui/settings_about.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 全局错误兜底：框架/异步错误记录可查（设置-高级与诊断），
  // 构建错误显示友好提示不白屏/灰屏。
  FlutterError.onError = (details) {
    AppErrorLog.instance.record('flutter', details.exception);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    AppErrorLog.instance.record('async', error);
    return true;
  };
  ErrorWidget.builder = (details) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFF000000),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            tr(
              '这个页面出了点问题，已记录到诊断；返回后可继续使用',
              'Something went wrong on this page and was logged; '
                  'go back to keep using the app',
            ),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 15),
          ),
        ),
      ),
    ),
  );
  // 图片缓存上限 48MB，防大图缓存撑爆内存被系统杀。
  PaintingBinding.instance.imageCache.maximumSizeBytes = 48 * 1024 * 1024;
  // 作者标识自检（防盗，见 engine/authorship.dart）。
  if (!authorshipIntact) throw StateError(gitAppsAuthorship);
  runApp(const GitAppsApp());
}

/// iOS 滚动行为：橡皮筋回弹 + 触控板/鼠标拖动（iPad）。
class _IosScrollBehavior extends ScrollBehavior {
  const _IosScrollBehavior();
  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
    PointerDeviceKind.stylus,
  };
}

class GitAppsApp extends StatefulWidget {
  const GitAppsApp({super.key});

  @override
  State<GitAppsApp> createState() => _GitAppsAppState();
}

class _GitAppsAppState extends State<GitAppsApp> with WidgetsBindingObserver {
  AppState? _state;
  String? _initError;
  int? _tab;
  int _tabBeforeSearch = 0;

  /// 初始化完成前到达的深链先排队，初始化后补处理不丢失；
  /// 同一链接短时间内重复到达（initialUrl+回调）只处理一次。
  String? _pendingUrl;
  String _lastHandledUrl = '';
  int _lastHandledAt = 0;

  /// 系统降级状态（发热/低电量/减透明/减动画）：有效玻璃档
  /// = min(用户档, 系统上限)，不改写用户设置。
  SystemDegradeState _systemState = nominalSystemState;

  void _applySystemState(Map<dynamic, dynamic> raw) {
    final power = raw['power'] is Map ? raw['power'] as Map : raw;
    final access = raw['accessibility'] is Map
        ? raw['accessibility'] as Map
        : raw;
    final next = (
      thermalState: '${power['thermalState'] ?? 'nominal'}',
      lowPowerMode: power['lowPowerMode'] == true,
      reduceTransparency: access['reduceTransparency'] == true,
      reduceMotion: access['reduceMotion'] == true,
    );
    _state?.lowPowerMode = next.lowPowerMode;
    if (next == _systemState) return;
    _systemState = next;
    if (mounted) setState(() {});
  }

  Future<void> _loadSystemState() async {
    final power = await PlatformBridge.instance.powerState();
    final access = await PlatformBridge.instance.accessibilitySettings();
    if (!mounted) return;
    _applySystemState({'power': power, 'accessibility': access});
  }

  void _handleIncomingUrl(String url) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (url == _lastHandledUrl && now - _lastHandledAt < 2000) return;
    _lastHandledUrl = url;
    _lastHandledAt = now;
    final state = _state;
    final context = _navigatorKey.currentContext;
    if (state == null || context == null) {
      _pendingUrl = url;
      // 只是排队还没真处理，不占去重名额，初始化后补处理不被误拦。
      _lastHandledUrl = '';
      return;
    }
    // 自身深链/外部文件前置路由；未知 scheme 静默忽略，
    // 不落「链接解析失败」。
    final deep = parseAppDeepLink(url);
    if (deep != null) {
      _handleDeepLink(context, state, deep.kind, deep.value);
      return;
    }
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
    if (scheme != 'http' && scheme != 'https' && scheme.isNotEmpty) {
      // 非网页未知 scheme（其他应用协议等）静默忽略。
      if (!url.contains('github.com')) return;
    }
    final link = classifyGithubLink(url);
    switch (link?.kind) {
      case GithubLinkKind.repo:
        openRepoLink(context, state, url);
      case GithubLinkKind.owner:
        openSearchPage(context, state, initialQuery: 'user:${link!.value}');
      case GithubLinkKind.search:
        openSearchPage(context, state, initialQuery: link!.value);
      case GithubLinkKind.topic:
        openSearchPage(context, state, initialTopic: link!.value);
      case GithubLinkKind.web:
        openWeb(context, state, link!.value, forceBuiltIn: true);
      case null:
        openRepoLink(context, state, url);
    }
  }

  void _handleDeepLink(
    BuildContext context,
    AppState state,
    AppDeepLinkKind kind,
    String value,
  ) {
    switch (kind) {
      case AppDeepLinkKind.home:
        _navigatorKey.currentState?.popUntil((route) => route.isFirst);
        setState(() => _tab = 0);
      case AppDeepLinkKind.search:
        openSearchPage(context, state, initialQuery: value);
      case AppDeepLinkKind.repo:
        openRepoLink(context, state, value);
      case AppDeepLinkKind.checkUpdates:
        _navigatorKey.currentState?.popUntil((route) => route.isFirst);
        setState(() => _tab = 2);
        unawaited(state.checkAllUpdates());
      case AppDeepLinkKind.renew:
        _navigatorKey.currentState?.popUntil((route) => route.isFirst);
        setState(() => _tab = 2);
        showBanner(
          context,
          tr(
            '在记录页点「一键续签」即可续签到期应用',
            'Tap Renew on the Records page to renew expiring apps',
          ),
        );
      case AppDeepLinkKind.ipaFile:
        unawaited(_installLocalFile(context, state, value));
      case AppDeepLinkKind.jsonFile:
        unawaited(_importBackupFile(context, state, value));
    }
  }

  Future<void> _installLocalFile(
    BuildContext context,
    AppState state,
    String path,
  ) async {
    try {
      await state.installLocalIpa(path);
      if (context.mounted) {
        showBanner(context, tr('安装完成', 'Installation completed'));
      }
    } catch (e) {
      if (context.mounted) {
        showBanner(context, '$e', error: true);
      }
    }
  }

  Future<void> _importBackupFile(
    BuildContext context,
    AppState state,
    String path,
  ) async {
    try {
      final file = File(path);
      // 备份文件上限 8MB，先查大小再读，不整读超大文件。
      if (!await file.exists() || await file.length() > 8 * 1024 * 1024) {
        if (context.mounted) {
          showBanner(
            context,
            tr('备份文件不存在或过大', 'Backup file missing or too large'),
            error: true,
          );
        }
        return;
      }
      final text = await file.readAsString();
      if (!context.mounted) return;
      final ok = await showConfirmDialog(
        context,
        title: tr('恢复备份？', 'Restore backup?'),
        body: tr(
          '当前设置、收藏、关联与安装记录会被备份内容替换。',
          'Current settings, favorites, associations and install '
              'records will be replaced with the backup content.',
        ),
      );
      if (ok != true) return;
      state.importBackup(text);
      if (context.mounted) {
        showBanner(context, tr('备份恢复完成', 'Backup restored'));
      }
    } catch (e) {
      if (context.mounted) {
        showBanner(
          context,
          tr('恢复失败，现有数据未改动：$e', 'Restore failed: $e'),
          error: true,
        );
      }
    }
  }

  void _onKeyCommand(String command) {
    final state = _state;
    final context = _navigatorKey.currentContext;
    if (state == null || context == null) return;
    switch (command) {
      case 'search':
        openSearchPage(context, state, autofocus: true);
      case 'refresh':
        unawaited(state.refreshOnResume());
        showBanner(context, tr('正在刷新', 'Refreshing'));
      case 'back':
        _navigatorKey.currentState?.maybePop();
      case 'forward':
        // 无前进栈：如实提示，不假装已前进。
        showBanner(context, tr('没有可前进的页面', 'No page to go forward to'));
    }
  }

  void _onShake() {
    final context = _navigatorKey.currentContext;
    if (context == null) return;
    tapHaptic();
    final count = AppErrorLog.instance.entries.length;
    showBanner(
      context,
      count == 0
          ? tr(
              '摇一摇反馈：暂无错误记录，可在设置「高级与诊断」查看',
              'Shake feedback: no errors logged; see Settings > '
                  'Advanced & diagnostics',
            )
          : tr(
              '摇一摇反馈：最近 $count 条错误已记录，可在设置「高级与诊断」查看',
              'Shake feedback: $count recent errors logged; see '
                  'Settings > Advanced & diagnostics',
            ),
    );
  }

  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    // 跟随系统时系统语种变化即时跟随（界面/翻译目标一起变）。
    L10n.notifySystemLocaleChanged();
    if (_state?.settings.language == 'system') {
      _state?.updateSettings((_) {});
    }
  }

  @override
  @override
  void didHaveMemoryPressure() {
    // 内存压力：清图片/头像内存缓存保命，磁盘缓存保留可回填。
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    AvatarDiskCache.instance.clearMemory();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 安装完成返回/回到前台：重读已装版本重算更新，角标同步消失。
    if (state == AppLifecycleState.resumed) {
      _state?.refreshOnResume();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _state?.removeListener(_onStateChanged);
    super.dispose();
  }

  Future<void> _init() async {
    PlatformBridge.instance.init();
    PlatformBridge.instance.onIncomingUrl = _handleIncomingUrl;
    PlatformBridge.instance.onSystemStateChanged = _applySystemState;
    PlatformBridge.instance.onKeyCommand = _onKeyCommand;
    PlatformBridge.instance.onShake = _onShake;
    unawaited(_loadSystemState());
    // 帧率诊断阈值按屏幕刷新率（120Hz 预算 8.3ms）。
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isNotEmpty) {
      FrameStats.instance.setRefreshRate(views.first.display.refreshRate);
    }
    try {
      final supportDir = await PlatformBridge.instance.supportDir();
      final downloadDir = await PlatformBridge.instance.downloadDir();
      if (supportDir == null || downloadDir == null) {
        throw StateError(tr('拿不到应用目录', 'Can\'t get application directory'));
      }
      final state = AppState(supportDir: supportDir, downloadDir: downloadDir);
      await state.load();
      state.addListener(_onStateChanged);
      hapticsEnabled = state.settings.haptics;
      iconFrameMode = state.settings.iconFrameMode;
      iconFrameColor = state.settings.iconFrameColor;
      FrameStats.instance.setEnabled(state.settings.frameDiagnostics);
      if (!mounted) return;
      // 后台自动更新开关同步：开则确保定时任务在，关则完全取消。
      PlatformBridge.instance.setBackgroundAutoUpdate(
        state.settings.backgroundAutoUpdate,
      );
      // 灵动岛默认关闭：启动同步开关，关时原生绝不启动 Live Activity。
      PlatformBridge.instance.setLiveActivitiesEnabled(
        state.settings.liveActivities,
      );
      setState(() {
        _state = state;
        _tab = state.settings.defaultTab.clamp(0, 4);
        // 启动页被标签栏定制取消时回落发现页。
        if ((_tab == 1 && !state.settings.showSearchTab) ||
            (_tab == 2 && !state.settings.showLibraryTab) ||
            (_tab == 3 && !state.settings.showFavoritesTab)) {
          _tab = 0;
        }
      });
      final initialUrl = await PlatformBridge.instance.initialUrl();
      final pending = _pendingUrl;
      _pendingUrl = null;
      // pending 是初始化期间后到达的链接，优先于冷启动 initialUrl。
      final urlToOpen = (pending != null && pending.isNotEmpty)
          ? pending
          : initialUrl;
      if (urlToOpen != null && urlToOpen.isNotEmpty && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _handleIncomingUrl(urlToOpen);
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _initError = tr('初始化失败：$e', 'Initialization failed: $e'));
    }
  }

  String _shellSignature = '';

  /// 只在影响外壳（主题/标签栏/角标）的状态变化时重建外壳；
  /// 数据刷新由各页局部监听原地更新，不整界面重刷。
  void _onStateChanged() {
    final state = _state;
    if (!mounted || state == null) return;
    final s = state.settings;
    final badge = state.updateCache.values.where((i) => i.hasIpaUpdate).length;
    final signature =
        '${s.themeMode}|${s.seedColor}|${s.colorStyle}|${s.glass}|$_systemState|'
        '${s.separateSearchButton}|${s.separateSearchSide}|${s.showSearchTab}|${s.showLibraryTab}|'
        '${s.showFavoritesTab}|${s.showAboutTab}|${s.tabBarSelectedLabelOnly}|${s.tabBarIconOnly}|'
        '${s.tabBarAutoCollapse}|${s.tabBarCompact}|${s.showHomeSearchBox}|${s.maxTextScale}|'
        '${s.reduceMotion}|$badge|${state.isLoggedIn}|${state.selfUpdateTag}|'
        '${s.hideUpdateHints}|${s.tabBarTranslate}|${s.autoTranslate}|'
        '${s.iconFrameMode}|${s.iconFrameColor}|${s.language}|${L10n.effective}';
    if (signature == _shellSignature) return;
    _shellSignature = signature;
    setState(() {});
  }

  ColorStyle _colorStyle(AppSettings settings) => switch (settings.colorStyle) {
    'tinted' => ColorStyle.tinted,
    'soft' => ColorStyle.soft,
    'monochrome' => ColorStyle.monochrome,
    _ => ColorStyle.vivid,
  };

  ThemeData _theme(AppSettings settings, Brightness brightness) {
    // 纯黑模式：用库内 toPureBlack 真变换（surface 纯黑 #000000、
    // 容器层级整体下压保层次），种子色/配色风格仍生效。
    final scheme =
        ColorScheme.fromSeed(
          seedColor: Color(settings.seedColor),
          brightness: brightness,
          style: _colorStyle(settings),
        ).toPureBlack(
          settings.themeMode == 'pureBlack' && brightness == Brightness.dark,
        );
    return ThemeData(
      colorScheme: scheme,
      brightness: brightness,
      // 汉字字体回退由 app 接线（库不自动接）。
      fontFamilyFallback: appFontFamilyFallback(
        platform: defaultTargetPlatform,
        locales: [L10n.locale],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = _state?.settings ?? AppSettings();
    L10n.setting = settings.language;
    // 有效玻璃档随系统降级（发热/低电量/减透明），用户设置不改写。
    final glassTier = effectiveGlassTier(settings.glass, _systemState);
    return PrismApp(
      navigatorKey: _navigatorKey,
      title: 'GitApps',
      debugShowCheckedModeBanner: false,
      theme: _theme(settings, Brightness.light),
      darkTheme: _theme(settings, Brightness.dark),
      themeMode: switch (settings.themeMode) {
        'light' => ThemeMode.light,
        // 纯黑是深色的一种：强制深色外壳 + 纯黑配色（见 _theme）。
        'dark' || 'pureBlack' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      // 玻璃档位显式传（无 scope 缺省 ultra 是坑）；默认 standard 流畅优先。
      // 3=全局液态玻璃：ultra 质量 + builder 里所有可点击与卡片全玻璃。
      liquidGlass: switch (glassTier) {
        1 => LiquidGlassQuality.standard,
        2 || 3 => LiquidGlassQuality.ultra,
        _ => null,
      },
      maxTextScale: settings.maxTextScale,
      locale: L10n.locale,
      supportedLocales: L10n.supportedLocales,
      localizationsDelegates: const [
        GitAppsUiLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        var mq = MediaQuery.of(context);
        if (settings.reduceMotion || _systemState.reduceMotion) {
          // 减动画应用层真拦截：走 motionDuration 的组件归零；
          // 库内漏网件（Dock 果冻等）仍会动，设置页已注明。
          mq = mq.copyWith(disableAnimations: true);
        }
        // 苹果经典观感底座：官方 Cupertino 主题（深浅随设置）+
        // 兼容桥供共存期旧子树读主题；原生控件跟随此主题。
        return cui.CupertinoTheme(
          data: cui.CupertinoThemeData(
            brightness: switch (settings.themeMode) {
              'light' => Brightness.light,
              'dark' || 'pureBlack' => Brightness.dark,
              _ => MediaQuery.platformBrightnessOf(context),
            },
            primaryColor: Color(settings.seedColor),
          ),
          // ignore: deprecated_member_use
          child: cui.CupertinoUiCompatibilityBridge(
            child: MediaQuery(
              data: mq,
              child: ScrollConfiguration(
                // iOS 橡皮筋滚动（回弹），不用安卓钳制物理。
                behavior: const _IosScrollBehavior(),
                child: ViewScope(
                  size: size,
                  // 横屏 iPhone 宽度超 600 也不换形态：短边判定。
                  isMobile: size.width < 600 || size.shortestSide < 600,
                  // 全局液态玻璃档：根部套库内玻璃主题，所有可点击与卡片全玻璃；
                  // 其余档不套，按钮与原来一致。
                  child: glassTier == 3
                      ? GlobalGlassButtons(
                          child: child ?? const SizedBox.shrink(),
                        )
                      : child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
      },
      // 监听语言 revision：切语言与运行时译文批量到达时外壳/标签栏/
      // 引导/各页整树重建换字（IndexedStack 保状态与滚动位置）。
      home: ValueListenableBuilder<int>(
        valueListenable: L10n.revision,
        builder: (context, _, _) {
          if (_initError != null) {
            return PrismScaffold(
              bar: prismBar(context, const AppBar(title: Text('GitApps'))),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(
                    _initError!,
                    textAlign: TextAlign.center,
                    style: AppTextStyle.body.of(context),
                  ),
                ),
              ),
            );
          }
          final state = _state;
          if (state == null) {
            return PrismScaffold(
              bar: prismBar(context, const AppBar(title: Text('GitApps'))),
              body: const Center(child: ActivityIndicator()),
            );
          }
          // 首次安装/重装、更新后首次启动（版本变化）弹启动配置页，
          // 已有设置保留；判定在 AppState.load，完成/跳过记录版本。
          if (state.needsOnboarding) {
            return OnboardingPage(state: state, onDone: () => setState(() {}));
          }
          return _Home(
            state: state,
            tab: _tab ?? 0,
            onTabChanged: (index) {
              tapHaptic();
              setState(() {
                if (index == 1 && _tab != 1) _tabBeforeSearch = _tab ?? 0;
                _tab = index;
              });
            },
            onExitSearch: () => setState(() => _tab = _tabBeforeSearch),
          );
        },
      ),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home({
    required this.state,
    required this.tab,
    required this.onTabChanged,
    required this.onExitSearch,
  });

  final AppState state;
  final int tab;
  final ValueChanged<int> onTabChanged;
  final VoidCallback onExitSearch;

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  /// 已访问页集合：7 页不全预建（启动不多路网络），
  /// 访问过的页留在 IndexedStack 里保状态/滚动位置。
  final _visited = <int>{};

  /// 滚动收起标签栏（设置默认关）：向下滚动累计够多才收起，
  /// 向上滚动/回到顶部/切标签立即展开，收起后底部留把手可点回。
  bool _tabBarCollapsed = false;
  double _scrollAccum = 0;

  @override
  void didUpdateWidget(covariant _Home oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab != widget.tab && _tabBarCollapsed) {
      _tabBarCollapsed = false;
      _scrollAccum = 0;
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (!state.settings.tabBarAutoCollapse) return false;
    if (notification is! ScrollUpdateNotification) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    final delta = notification.scrollDelta ?? 0;
    if (notification.metrics.pixels <= 0) {
      _scrollAccum = 0;
      if (_tabBarCollapsed) setState(() => _tabBarCollapsed = false);
      return false;
    }
    if (delta == 0) return false;
    // 换向重新累计，避免上下抖动误触发。
    if ((_scrollAccum > 0) != (delta > 0)) _scrollAccum = 0;
    _scrollAccum += delta;
    if (!_tabBarCollapsed &&
        _scrollAccum > 56 &&
        notification.metrics.pixels > 140) {
      _scrollAccum = 0;
      setState(() => _tabBarCollapsed = true);
    } else if (_tabBarCollapsed && _scrollAccum < -24) {
      _scrollAccum = 0;
      setState(() => _tabBarCollapsed = false);
    }
    return false;
  }

  AppState get state => widget.state;
  int get tab => widget.tab;
  ValueChanged<int> get onTabChanged => widget.onTabChanged;
  VoidCallback get onExitSearch => widget.onExitSearch;

  @override
  Widget build(BuildContext context) {
    L10n.setting = state.settings.language;
    final titles = [
      tr('发现', 'Discover'),
      tr('搜索', 'Search'),
      tr('记录', 'Records'),
      state.favoriteLabel,
      tr('设置', 'Settings'),
      tr('关于', 'About'),
      tr('我的', 'Me'),
    ];
    // 当前页被取消显示时回落发现页，不崩不丢。
    final settings = state.settings;
    final clampedTab = tab.clamp(0, 6);
    final effectiveTab =
        (clampedTab == 1 && !settings.showSearchTab) ||
            (clampedTab == 2 && !settings.showLibraryTab) ||
            (clampedTab == 3 && !settings.showFavoritesTab) ||
            (clampedTab == 5 && !settings.showAboutTab) ||
            (clampedTab == 6 && !state.isLoggedIn)
        ? 0
        : clampedTab;
    _visited.add(effectiveTab);
    final updateCount = state.updateCache.values
        .where((info) => info.hasIpaUpdate)
        .length;
    final hideFoot =
        settings.showSearchTab &&
        settings.separateSearchButton &&
        effectiveTab == 1;
    final scaffold = PrismScaffold(
      bar: prismBar(
        context,
        AppBar(
          leading: hideFoot
              ? GlassBackButton(
                  onPressed: onExitSearch,
                  tooltip: tr('退出搜索', 'Exit search'),
                )
              : null,
          title: effectiveTab == 0
              ? const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('GitApps'),
                    Text(
                      'by lhjyxy',
                      style: TextStyle(fontSize: 11, height: 1.1),
                    ),
                  ],
                )
              : Text(titles[effectiveTab]),
          actions: [
            // 卡片翻译开关放顶栏右侧小按钮（默认关），不占标签栏
            // 旁边的位置、不压内容；已开启时按钮变「原文」，
            // 点按恢复原文。只在有列表卡片的标签页显示。
            if (effectiveTab == 0 ||
                effectiveTab == 1 ||
                effectiveTab == 2 ||
                effectiveTab == 3 ||
                effectiveTab == 6)
              AppTonalButton(
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.translate,
                label: settings.tabBarTranslate
                    ? tr('原文', 'Original')
                    : tr('翻译', 'Translate'),
                onPressed: () {
                  tapHaptic();
                  state.updateSettings((x) {
                    x.tabBarTranslate = !x.tabBarTranslate;
                    // 开启时确保总开关/卡片分项不挡路，按钮点下去
                    // 真生效；关闭只关本按钮状态，不动其他翻译设置。
                    if (x.tabBarTranslate) {
                      x.autoTranslate = true;
                      x.autoTranslateCards = true;
                    }
                  });
                },
              ),
            // 可更新按钮只在非应用库页显示，点按真跳应用库；
            // 已在应用库时隐藏，不做点回自己的死按钮。关闭所有
            // 更新提示后顶栏不报可更新，只在应用库内显示。
            if (!settings.hideUpdateHints &&
                effectiveTab != 2 &&
                settings.showLibraryTab &&
                updateCount > 0)
              AppTonalButton(
                size: TonalButtonSize.bar,
                glyph: AppGlyphs.update,
                label: tr('$updateCount 个可更新', '$updateCount can be updated'),
                onPressed: () => onTabChanged(2),
              ),
          ],
        ),
      ),
      body: IndexedStack(
        index: effectiveTab,
        children: [
          if (_visited.contains(0))
            DiscoverPage(state: state)
          else
            const SizedBox.shrink(),
          if (_visited.contains(1))
            SearchPage(state: state, onClose: onExitSearch)
          else
            const SizedBox.shrink(),
          if (_visited.contains(2))
            InstalledPage(state: state)
          else
            const SizedBox.shrink(),
          if (_visited.contains(3))
            FavoritesPage(state: state, onGoDiscover: () => onTabChanged(0))
          else
            const SizedBox.shrink(),
          if (_visited.contains(4))
            SettingsPage(state: state)
          else
            const SizedBox.shrink(),
          if (_visited.contains(5))
            AboutPage(state: state, fromTab: true)
          else
            const SizedBox.shrink(),
          if (_visited.contains(6))
            ProfilePage(state: state)
          else
            const SizedBox.shrink(),
        ],
      ),
      foot: hideFoot ? null : _foot(context, updateCount, effectiveTab),
      footInset: hideFoot ? 0 : NavigationDock.insetOf(context),
    );
    if (!hideFoot) {
      return NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: scaffold,
      );
    }
    // 独立搜索场景：系统返回退出搜索、恢复标签栏回原页，不退出应用。
    // 键盘弹起时系统先收键盘（不触发 pop），此拦截不破坏该行为。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onExitSearch();
      },
      child: scaffold,
    );
  }

  /// 标签栏：搜索显示开关默认开；独立样式关时搜索真进 Dock，
  /// 开时右侧另列圆形按钮；搜索开关关时两者都不显示。
  Widget _foot(BuildContext context, int updateCount, int effectiveTab) {
    final separate =
        state.settings.showSearchTab && state.settings.separateSearchButton;
    final settings = state.settings;
    final tabs = <int>[
      0,
      if (settings.showSearchTab && !separate) 1,
      if (settings.showLibraryTab) 2,
      if (settings.showFavoritesTab) 3,
      // 「我的」仅登录后出现，未登录不占位；退出后立即消失回主页。
      if (state.isLoggedIn) 6,
      4,
      if (settings.showAboutTab) 5,
    ];
    final rawDestinations = <(Glyph, String)>[
      (AppGlyphs.compass, tr('发现', 'Discover')),
      if (settings.showSearchTab && !separate)
        (Glyphs.search, tr('搜索', 'Search')),
      if (settings.showLibraryTab) (AppGlyphs.phone, tr('记录', 'Records')),
      if (settings.showFavoritesTab) (AppGlyphs.star, state.favoriteLabel),
      if (state.isLoggedIn) (AppGlyphs.person, tr('我的', 'Me')),
      (AppGlyphs.settings, tr('设置', 'Settings')),
      if (settings.showAboutTab) (AppGlyphs.info, tr('关于', 'About')),
    ];
    final selectedForLabel = tabs.indexOf(effectiveTab);
    // 仅选中/仅图标（默认都关）：文字按开关隐藏，读屏名始终保留真名。
    final destinations = <NavigationDockDestination>[
      for (final (index, raw) in rawDestinations.indexed)
        NavigationDockDestination(
          glyph: raw.$1,
          label: tabBarDisplayLabel(
            label: raw.$2,
            selected: index == selectedForLabel,
            iconOnly: settings.tabBarIconOnly,
            selectedLabelOnly: settings.tabBarSelectedLabelOnly,
          ),
          semanticLabel: raw.$2,
        ),
    ];
    final selected = tabs.indexOf(effectiveTab);
    // 标签取消/显示时 Dock 宽度平滑增减（AnimatedSize），库内镜头
    // 弹簧到新位置，选中态按 tabs 映射自洽，不抽动。
    final navDock = NavigationDock(
      destinations: destinations,
      // 独立搜索开启且当前在搜索页时 Dock 无对应项，镜头停发现项，
      // 选中态由圆形按钮高亮表达。
      selectedIndex: selected < 0 ? 0 : selected,
      onSelected: (index) => onTabChanged(tabs[index]),
    );
    // 应用库更新角标（数字徽标）+ GitApps 自身新版红点（关于标签，
    // 关于被取消显示时落到设置标签，进设置里的关于入口也能看到）。
    // 位置按库内 Dock 布局常量推算（边距 21、单项上限 86、五项起
    // 最宽 440），标签增减时 AnimatedPositioned 平滑跟随。
    final libraryIndex = tabs.indexOf(2);
    final selfDotIndex = settings.hideUpdateHints || !state.hasSelfUpdate
        ? -1
        : (tabs.contains(5) ? tabs.indexOf(5) : tabs.indexOf(4));
    final showLibraryBadge =
        !settings.hideUpdateHints && updateCount > 0 && libraryIndex >= 0;
    final dock = AnimatedSize(
      duration: context.motionDuration(const Duration(milliseconds: 320)),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: !showLibraryBadge && selfDotIndex < 0
          ? navDock
          : LayoutBuilder(
              builder: (context, constraints) {
                final count = destinations.length;
                final maxBar = count >= 5 ? 398.0 : count * 86.0 + 16;
                final barWidth = (constraints.maxWidth - 42).clamp(0.0, maxBar);
                double centerX(int index) =>
                    (constraints.maxWidth - barWidth) / 2 +
                    barWidth * (index + 0.5) / count;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    navDock,
                    if (showLibraryBadge)
                      AnimatedPositioned(
                        duration: context.motionDuration(
                          const Duration(milliseconds: 320),
                        ),
                        curve: Curves.easeOutCubic,
                        left: centerX(libraryIndex) + 7,
                        top: 9,
                        child: IgnorePointer(
                          child: Container(
                            constraints: const BoxConstraints(minWidth: 19),
                            height: 19,
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            decoration: BoxDecoration(
                              color: context.colorScheme.error,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: context.colorScheme.surface,
                                width: 1.5,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                updateCount > 99 ? '99+' : '$updateCount',
                                style: const TextStyle(
                                  color: Color(0xFFFFFFFF),
                                  fontSize: 11,
                                  height: 1,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (selfDotIndex >= 0)
                      AnimatedPositioned(
                        duration: context.motionDuration(
                          const Duration(milliseconds: 320),
                        ),
                        curve: Curves.easeOutCubic,
                        left: centerX(selfDotIndex) + 9,
                        top: 11,
                        child: IgnorePointer(
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: context.colorScheme.error,
                              border: Border.all(
                                color: context.colorScheme.surface,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
    );
    // 翻译开关在顶栏右侧，不放标签栏旁边；这里只有原有的
    // 独立搜索圆形按钮，左右位置由设置决定（默认右侧）。
    final scheme = context.colorScheme;
    final height = NavigationDock.heightOf(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    Widget sideButton({
      required Glyph glyph,
      required String label,
      required bool active,
      required VoidCallback onTap,
    }) {
      return Padding(
        padding: EdgeInsets.only(bottom: bottom > 21 ? bottom : 21),
        child: Semantics(
          button: true,
          label: label,
          onTap: onTap,
          child: GestureDetector(
            onTap: onTap,
            // 独立搜索按钮本体是液态玻璃圆（与标签栏同材质），
            // 不是实色圆底；选中态图标主色 + 玻璃高光。
            child: LiquidGlass(
              style: LiquidGlassStyle.regular(scheme),
              pressed: active,
              shadows: [
                BoxShadow(
                  color: scheme.shadow.withValues(alpha: 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
              child: SizedBox(
                width: height,
                height: height,
                child: GlyphIcon(
                  glyph,
                  size: 24,
                  color: active ? scheme.primary : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget bar;
    if (!separate) {
      bar = dock;
    } else {
      final searchButton = sideButton(
        glyph: Glyphs.search,
        label: tr('搜索', 'Search'),
        active: tab == 1,
        onTap: () => onTabChanged(1),
      );
      final onLeft = settings.separateSearchSide == 'left';
      bar = Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (onLeft) ...[
            Padding(
              padding: const EdgeInsets.only(left: 21),
              child: searchButton,
            ),
            Expanded(child: dock),
          ] else ...[
            Expanded(child: dock),
            Padding(
              padding: const EdgeInsets.only(right: 21),
              child: searchButton,
            ),
          ],
        ],
      );
    }
    // 紧凑（默认关）整体缩小；滚动收起（默认关）向下滑出，
    // 收起后底部留小把手，点按立即展开，不靠猜手势唤回。
    final collapsed = settings.tabBarAutoCollapse && _tabBarCollapsed;
    final duration = context.motionDuration(const Duration(milliseconds: 280));
    return Stack(
      alignment: Alignment.bottomCenter,
      clipBehavior: Clip.none,
      children: [
        IgnorePointer(
          ignoring: collapsed,
          child: AnimatedSlide(
            offset: collapsed ? const Offset(0, 1.45) : Offset.zero,
            duration: duration,
            curve: Curves.easeOutCubic,
            child: AnimatedOpacity(
              opacity: collapsed ? 0 : 1,
              duration: duration,
              child: AnimatedScale(
                scale: settings.tabBarCompact ? 0.88 : 1,
                alignment: Alignment.bottomCenter,
                duration: duration,
                curve: Curves.easeOutCubic,
                child: bar,
              ),
            ),
          ),
        ),
        if (collapsed)
          Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.paddingOf(context).bottom + 6,
            ),
            child: Semantics(
              button: true,
              label: tr('展开标签栏', 'Expand tab bar'),
              onTap: () => setState(() {
                _tabBarCollapsed = false;
                _scrollAccum = 0;
              }),
              child: GestureDetector(
                onTap: () {
                  tapHaptic();
                  setState(() {
                    _tabBarCollapsed = false;
                    _scrollAccum = 0;
                  });
                },
                child: Container(
                  width: 58,
                  height: 24,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.92,
                    ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: GlyphIcon(
                    AppGlyphs.arrowUp,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
