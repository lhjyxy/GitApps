// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps v1.6.5.0 正式版
/// Flutter + prism_ui（GPL-3.0），功能对照 komi-store / 预览版2。
library;

import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart'
    show DeviceOrientation, SystemChrome, SystemUiMode;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'engine/authorship.dart';
import 'engine/crash_log.dart';
import 'engine/dock_tabs.dart';
import 'engine/link_parse.dart';
import 'engine/platform.dart';
import 'engine/settings.dart';
import 'engine/state.dart';
import 'engine/swipe_layout.dart' show landscapeDockWidth;
import 'engine/translate.dart';
import 'engine/update_logic.dart' show SignatureRiskChoice;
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
import 'ui/swipe_feed.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ensureChoiceTapRoute(); // 小列表锚点：首点前装好，防首次左下角
  // ImageCache 上限（beta26）：默认 1000 张/100MB 对低内存机
  // 偏大，头像/图标小图为主，封顶 300 张/50MB 防解码缓存
  // 挤占内存；超限 LRU 淘汰，显示路径有磁盘缓存兜底。
  // 先按中档封顶，原生性能参数回来后按分档预算调整
  // （低150张/24MB、中220/36MB、高300/50MB）。
  PaintingBinding.instance.imageCache
    ..maximumSize = 220
    ..maximumSizeBytes = 36 << 20;
  // 作者标识自检（防盗，见 engine/authorship.dart）。
  if (!authorshipIntact) throw StateError(gitAppsAuthorship);
  // 崩溃落盘：Dart 异常写 crash.log 不静默吞，界面照常。
  FlutterError.onError = (details) {
    CrashLog.instance.log('flutter', details.exception, details.stack);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    CrashLog.instance.log('platform', error, stack);
    return true;
  };
  runApp(const GitAppsApp());
}

/// 外壳重建签名（纯函数可单测）：凡是 PrismApp/外壳直接消费的
/// 设置都必须进签名，否则改了设置却因签名不变不重建、界面不生效。
/// maxTextScale 直接传给 PrismApp，漏了它时调字号上限外壳不刷新
/// （审计 P2），故与主题字段同列；主题缓存键同样含它（见 _theme）。
/// pageTransition 在 build 里赋给全局 pageTransitionMode，漏了它时
/// 切滑入/淡入签名不变、外壳不重建、转场模式不生效，同样入签名。
String shellSignature(
  AppSettings s, {
  required int badge,
  required bool isLoggedIn,
  required String? selfUpdateTag,
  required String effectiveLanguage,
}) =>
    '${s.themeMode}|${s.seedColor}|${s.colorStyle}|${s.glass}|${s.preloadTier}|'
    '${s.maxTextScale}|'
    '${s.separateSearchButton}|${s.separateSearchSide}|${s.showSearchTab}|${s.showLibraryTab}|${s.showFavoritesTab}|${s.showAboutTab}|${s.showSwipeTab}|'
    '${s.reduceMotion}|${s.pageTransition}|$badge|$isLoggedIn|$selfUpdateTag|'
    '${s.hideUpdateHints}|${s.tabBarTranslate}|${s.autoTranslate}|'
    '${s.hideInstalledHome}|${s.hideInstalledSearch}|${s.autoTranslateCards}|${s.translateTarget}|'
    '${s.iconFrameMode}|${s.iconFrameColor}|${s.language}|$effectiveLanguage|'
    '${s.dockStyle}|${s.landscapeDockMode}|${s.landscapeDockSide}|'
    '${s.showHomeSearchBox}|${s.hideTabBarOnScroll}|${s.showFloatingTopButtons}|'
    '${s.gridColumns}|${s.onlyAndroidApk}';

class GitAppsApp extends StatefulWidget {
  const GitAppsApp({super.key});

  @override
  State<GitAppsApp> createState() => _GitAppsAppState();
}

class _GitAppsAppState extends State<GitAppsApp> with WidgetsBindingObserver {
  AppState? _state;
  String? _initError;
  bool _initBusy = false;
  int _shownPersistErrorSeq = 0;
  int? _tab;
  int _tabBeforeSearch = 0;

  /// 初始化完成前到达的深链先排队，初始化后补处理不丢失；
  /// 同一链接短时间内重复到达（initialUrl+回调）只处理一次。
  String? _pendingUrl;
  String _lastHandledUrl = '';
  int _lastHandledAt = 0;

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

  String? _pendingImportText;

  /// 分享/打开配置文件到 GitApps：进导入预览确认才生效，
  /// 不静默应用（成熟方案口径）。
  void _handleIncomingImportText(String text) {
    // 分享链接先分流（175）：GitHub 链接走深链打开，
    // 不当线路配置导入；真配置（JSON/模板）照常预览。
    final sharedUrl = sharedTextGithubUrl(text);
    if (sharedUrl != null) {
      _handleIncomingUrl(sharedUrl);
      return;
    }
    final state = _state;
    final context = _navigatorKey.currentContext;
    if (state == null || context == null) {
      _pendingImportText = text;
      return;
    }
    showRouteConfigImportPreview(context, state, text);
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
    // 跟随系统时系统语种变化即时跟随（界面/翻译目标一起变）；
    // 原生系统列表一并重读，不只信引擎上报的 locale。
    _refreshSystemLocales();
    L10n.notifySystemLocaleChanged();
    if (_state?.settings.language == 'system') {
      _state?.updateSettings((_) {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 安装完成返回/回到前台：重读已装版本重算更新，角标同步消失。
    if (state == AppLifecycleState.resumed) {
      CrashLog.instance.resumeSession();
      // 回前台重读系统语言：后台期间改系统/单应用语言也跟随。
      _refreshSystemLocales();
      _state?.refreshOnResume();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // 正常退后台删会话标记；下次启动标记还在=异常退出。
      CrashLog.instance.endSession();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _state?.removeListener(_onStateChanged);
    super.dispose();
  }

  /// 原生系统语言列表注入 L10n（跟随系统识别以它为准）；
  /// 变化时外壳签名含 L10n.effective，会自动重建换字。
  Future<void> _refreshSystemLocales() async {
    final tags = await PlatformBridge.instance.systemLocales();
    if (tags.isNotEmpty) L10n.setSystemLocales(tags);
  }

  Future<void> _init() async {
    if (_initBusy) return;
    _initBusy = true;
    try {
      await _initOnce();
    } finally {
      _initBusy = false;
    }
  }

  Future<void> _initOnce() async {
    PlatformBridge.instance.init();
    // 先读系统语言再加载设置，首帧跟随系统就不误判英文。
    await _refreshSystemLocales();
    PlatformBridge.instance.onIncomingUrl = _handleIncomingUrl;
    PlatformBridge.instance.onIncomingImportText = _handleIncomingImportText;
    try {
      final supportDir = await PlatformBridge.instance.supportDir();
      final downloadDir = await PlatformBridge.instance.downloadDir();
      if (supportDir == null || downloadDir == null) {
        throw StateError(tr('拿不到应用目录', 'Can\'t get application directory'));
      }
      CrashLog.instance.configure(supportDir);
      CrashLog.instance.beginSession();
      final state = AppState(supportDir: supportDir, downloadDir: downloadDir);
      // 签名风险弹窗：校验失败时引擎回调到这里弹 prism
      // Dialog，用户确认才放行；无界面/取消一律不放行。
      state.signatureRiskConfirmer = (prompt) async {
        final context = _navigatorKey.currentContext;
        if (context == null || !context.mounted) {
          return SignatureRiskChoice.cancel;
        }
        return showSignatureRiskDialog(context, prompt, state: state);
      };
      await state.load();
      // 默认锁定竖屏；设置关闭后横屏布局按宽度适配列数。
      await SystemChrome.setPreferredOrientations(
        state.settings.lockPortrait
            ? const [
                DeviceOrientation.portraitUp,
                DeviceOrientation.portraitDown,
              ]
            : DeviceOrientation.values,
      );
      // edge-to-edge：内容自避让状态栏/导航栏。
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      state.addListener(_onStateChanged);
      hapticsEnabled = state.settings.haptics;
      iconFrameMode = state.settings.iconFrameMode;
      iconFrameColor = state.settings.iconFrameColor;
      FrameStats.instance.setEnabled(state.settings.frameDiagnostics);
      if (!mounted) return;
      // 后台自动更新开关同步：开则确保定时任务在，关则完全取消。
      PlatformBridge.instance.setBackgroundAutoUpdate(
        state.settings.backgroundAutoUpdate && state.settings.autoCheckUpdates,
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
      final pendingImport =
          _pendingImportText ??
          await PlatformBridge.instance.takePendingImportText();
      _pendingImportText = null;
      if (pendingImport != null && pendingImport.trim().isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _handleIncomingImportText(pendingImport);
        });
      }
      // 恢复的未完成下载（208）：启动提示一次，任务卡
      // 在应用库顶部可重试续传。
      if (state.restoredDownloadTask && state.downloadTask != null) {
        final taskName = state.downloadTask!.assetName;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final navContext = _navigatorKey.currentContext;
          if (mounted && navContext != null) {
            showBanner(
              navContext,
              tr(
                '上次下载未完成：$taskName，可在应用库顶部重试续传',
                'Last download incomplete: $taskName. Retry from the top of Library to resume',
              ),
            );
          }
        });
      }
      if (state.persistError != null) {
        final msg = state.persistError!;
        _shownPersistErrorSeq = state.persistErrorSeq;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // 外壳 context 在 BannerHost 之上弹不出横幅，
          // 必须用 navigator 的 context（106 根因之一）。
          final navContext = _navigatorKey.currentContext;
          if (mounted && navContext != null) {
            showBanner(navContext, msg, error: true);
          }
        });
      }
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
    // 保存失败逐次可见：每次新失败弹横幅，不只启动一次。
    if (state.persistErrorSeq != _shownPersistErrorSeq &&
        state.persistError != null) {
      _shownPersistErrorSeq = state.persistErrorSeq;
      final msg = state.persistError!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final navContext = _navigatorKey.currentContext;
        if (mounted && navContext != null) {
          showBanner(navContext, msg, error: true);
        }
      });
    }
    final signature = shellSignature(
      state.settings,
      badge: state.apkUpdateBadgeCount,
      isLoggedIn: state.isLoggedIn,
      selfUpdateTag: state.selfUpdateTag,
      effectiveLanguage: L10n.effective,
    );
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

  final _themeCache = <String, ThemeData>{};
  ThemeData _theme(AppSettings settings, Brightness brightness) {
    // ThemeData 无 ==，每 build 新建触发全量重建+玻璃重画（UI2）；
    // 按影响字段缓存实例。
    final key =
        '${settings.themeMode}|${settings.seedColor}|${settings.colorStyle}|'
        '${settings.maxTextScale}|$brightness|${L10n.locale}';
    final hit = _themeCache[key];
    if (hit != null) return hit;
    final built = _buildTheme(settings, brightness);
    if (_themeCache.length > 8) _themeCache.clear();
    return _themeCache[key] = built;
  }

  ThemeData _buildTheme(AppSettings settings, Brightness brightness) {
    // 纯黑模式：用库内 toPureBlack 真变换（surface 纯黑 #000000、
    // 容器层级整体下压保层次），种子色/配色风格仍生效。
    final scheme =
        ColorScheme.fromSeed(
          seedColor: Color(
            settings.seedColor | 0xFF000000,
          ), // 种子去 alpha 防漏进 primary（UI2）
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
    pageTransitionMode = settings.pageTransition;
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
      // 玻璃四档质量映射（覆盖与质量解耦）：G1 轻盈 standard、
      // G2 浓郁 ultra、G3 全局实验降回 standard 换覆盖（护栏），
      // G0 真关 null。显式传参防库内无 scope 缺省 ultra；
      // PrismApp 恒注入 scope，应用侧 GlassTierScope 另行判定
      // 分层覆盖，恒玻璃件在 G0 条件渲染实色不靠库降级。
      // 玻璃生效档即用户设置值。
      liquidGlass: switch (_state?.effectiveGlassTier ?? settings.glass) {
        1 || 3 => LiquidGlassQuality.standard,
        2 => LiquidGlassQuality.ultra,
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
        if (settings.reduceMotion) {
          // 减动画应用层真拦截：走 motionDuration 的组件归零；
          // 库内漏网件（Dock 果冻等）仍会动，设置页已注明。
          mq = mq.copyWith(disableAnimations: true);
        }
        return MediaQuery(
          data: mq,
          child: ViewScope(
            size: size,
            isMobile: size.width < 600,
            // 玻璃档位根部注入：各表面按层判定（悬浮/控件/
            // 内容/装饰），不再整树套全局玻璃主题逐行 pane。
            child: GlassTierScope(
              tier: _state?.effectiveGlassTier ?? settings.glass,
              child: child ?? const SizedBox.shrink(),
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _initError!,
                        textAlign: TextAlign.center,
                        style: AppTextStyle.body.of(context),
                      ),
                      const SizedBox(height: 16),
                      // 初始化失败可重试，不再是死页面只能杀进程。
                      AppTonalButton(
                        label: _initBusy
                            ? tr('重试中…', 'Retrying…')
                            : tr('重试初始化', 'Retry initialization'),
                        onPressed: _initBusy
                            ? null
                            : () {
                                setState(() => _initError = null);
                                _init();
                              },
                      ),
                    ],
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
  bool _dockHidden = false;

  /// 横屏侧边栏展开态（组件库 NavigationSidebar 现成形态：
  /// 展开 220 图标+文字整块贴边，收起 48 只图标；切换钮
  /// 原地变宽，与 prism demo 同接法）。默认收起（用户定版）。
  bool _sidebarExpanded = false;
  bool _sidebarWasOnSide = false;
  final _bodyKey = GlobalKey();
  double get _sidebarWidth => _sidebarExpanded ? 220 : 48;

  /// 上滑隐藏的方向滞回累计（默认关，设置可开）。
  final _dockHideTracker = DockHideTracker();

  /// 已访问页集合：6 页不全预建（启动不多路网络），
  /// 访问过的页留在 IndexedStack 里保状态/滚动位置。
  final _visited = <int>{};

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
      tr('应用库', 'Library'),
      // 3 号位定版：未登录「收藏」，登录后同一位置换「我的」，
      // 不新增项；旧登录态「星标」标签页已报废。
      state.favoritesTabLabel,
      tr('设置', 'Settings'),
      tr('关于', 'About'),
      tr('刷项目', 'Swipe projects'),
    ];
    // 当前页被取消显示时回落发现页，不崩不丢。
    final settings = state.settings;
    final clampedTab = tab.clamp(0, 6);
    final effectiveTab =
        (clampedTab == 1 && !settings.showSearchTab) ||
            (clampedTab == 2 && !settings.showLibraryTab) ||
            (clampedTab == 3 && !settings.showFavoritesTab) ||
            (clampedTab == 5 && !settings.showAboutTab) ||
            (clampedTab == 6 && !settings.showSwipeTab)
        ? 0
        : clampedTab;
    _visited.add(effectiveTab);
    // 当前标签被隐藏：父级 _tab 同步修正回发现，不留
    // 隐藏页状态在重新开启时突然跳回（同类不一致）。
    if (effectiveTab != clampedTab) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.tab == clampedTab) onTabChanged(0);
      });
    }
    final updateCount = state.apkUpdateBadgeCount;
    // Dock 恒不超过 5 项：溢出先收关于、再把搜索改独立按钮、
    // 窄屏独立按钮时收关于（见 engine/dock_tabs.dart）。登录
    // 只换 3 号位身份（收藏→我的），不改变项数。独立搜索场景
    // （含溢出强制独立）进入搜索页时收起标签栏，返回退出搜索。
    final dockLayout = resolveDockTabs(
      showSearchTab: settings.showSearchTab,
      separateSearchButton: settings.separateSearchButton,
      showLibraryTab: settings.showLibraryTab,
      showFavoritesTab: settings.showFavoritesTab,
      showAboutTab: settings.showAboutTab,
      showSwipeTab: settings.showSwipeTab,
      narrow: MediaQuery.sizeOf(context).width < 400,
    );
    final hideFoot =
        settings.showSearchTab &&
        dockLayout.separateSearchButton &&
        effectiveTab == 1;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final dockOnSide =
        landscape && !hideFoot && settings.landscapeDockMode != 'bottom';
    // 个性化/翻译按键：竖屏进顶栏，横屏无顶栏改悬浮。
    final topActions = <Widget>[
      // 卡片翻译开关放顶栏右侧小按钮（默认关），不占标签栏
      // 旁边的位置、不压内容；已开启时按钮变「原文」，
      // 点按恢复原文。只在有列表卡片的标签页显示。
      if (effectiveTab == 0 ||
          effectiveTab == 1 ||
          effectiveTab == 2 ||
          effectiveTab == 3)
        // 按键状态与卡片翻译任务绑定：进行中显示「翻译中…」
        // （不再误显「原文」），失败显示可重试，全部完成才
        // 显示「原文」可切回；切标签共用同一 cards 作用域，
        // 状态不串、后台返回按活动计数如实显示。
        ValueListenableBuilder<TranslateActivity>(
          valueListenable: Translator.instance.activityFor('cards'),
          builder: (context, activity, _) {
            final btnState = resolveTranslateButtonState(
              enabled: settings.tabBarTranslate,
              activity: activity,
            );
            return AppTonalButton(
              layer: GlassLayer.floating,
              size: TonalButtonSize.bar,
              glyph: AppGlyphs.translate,
              label: switch (btnState) {
                TranslateButtonState.translating => tr('翻译中…', 'Translating…'),
                TranslateButtonState.failedRetry => tr(
                  '翻译失败·重试',
                  'Failed · Retry',
                ),
                TranslateButtonState.showOriginal => tr('原文', 'Original'),
                TranslateButtonState.translate => tr('翻译', 'Translate'),
              },
              onPressed: () {
                tapHaptic();
                if (btnState == TranslateButtonState.failedRetry) {
                  Translator.instance.requestCardRetry();
                  return;
                }
                if (btnState == TranslateButtonState.translating) {
                  // 翻译中点按取消本轮（关开关），不假装完成。
                  state.updateSettings((x) => x.tabBarTranslate = false);
                  return;
                }
                state.updateSettings((x) {
                  x.tabBarTranslate = !x.tabBarTranslate;
                  if (x.tabBarTranslate) {
                    x.autoTranslate = true;
                    x.autoTranslateCards = true;
                    Translator.instance.warmUp();
                  }
                });
              },
            );
          },
        ),
      // 刷项目个性化直接进顶栏 actions 现成槽位，与标题
      // 同一行显示在顶部淡入效果上，不再在卡片上方单独
      // 占一行留大片空白（用户截图圈空）。
      if (effectiveTab == 6)
        AppTonalButton(
          layer: GlassLayer.floating,
          size: TonalButtonSize.bar,
          glyph: AppGlyphs.settings,
          label: tr('修改', 'Edit'),
          onPressed: () => pushPage(context, () => swipeBlockEditPage(state)),
        ),
      if (effectiveTab == 6)
        AppTonalButton(
          layer: GlassLayer.floating,
          size: TonalButtonSize.bar,
          glyph: AppGlyphs.person,
          label: tr('个性化', 'Personal'),
          onPressed: () => pushPage(
            context,
            () => SettingsPage(state: state, category: 'personalization'),
          ),
        ),
      // 主页更新提示已砍（用户定版）：更新只在应用库徽标/内显示。
    ];
    final scaffold = PrismScaffold(
      // 切标签顶栏回位，不带着上一页的上滑消失状态。
      barResetKey: effectiveTab,
      // 刷项目页置顶按钮没用（翻页不是长列表），去掉。
      showTopButton: effectiveTab != 6 && effectiveTab != 4,
      bar: prismBar(
        context,
        AppBar(
          // 横屏顶栏遮挡压缩到特别小：工具栏 40，不挤压内容。
          toolbarHeight: landscape ? 32 : 40,
          leading: hideFoot
              ? GlassBackButton(
                  onPressed: onExitSearch,
                  tooltip: tr('退出搜索', 'Exit search'),
                )
              : null,
          // 顶栏尽量小：单行标题，不叠副标题占高。
          title: Text(titles[effectiveTab]),
          actions: topActions,
        ),
        // 横屏无顶栏：内容贴状态栏，空白砍掉。
        hidden: landscape,
      ),
      body: Stack(
        children: [
          _withSideDock(
            context,
            updateCount,
            effectiveTab,
            dockLayout,
            dockOnSide,
            NotificationListener<ScrollNotification>(
              onNotification: (n) {
                if (!state.settings.hideTabBarOnScroll) {
                  if (_dockHidden) setState(() => _dockHidden = false);
                  return false;
                }
                // 只认最外层纵向滚动：横滑截图/分段条等嵌套滚动
                // 不触发标签栏收起，避免误收与动画抖动。
                if (n.depth != 0 ||
                    n.metrics.axisDirection == AxisDirection.left ||
                    n.metrics.axisDirection == AxisDirection.right) {
                  return false;
                }
                final hide = _dockHideTracker.update(n.metrics.pixels);
                if (hide != _dockHidden) setState(() => _dockHidden = hide);
                return false;
              },
              child: IndexedStack(
                index: effectiveTab,
                // 隐藏页停 ticker：骨架脉冲/玻璃动画不在后台页
                // 持续驱动帧与捕获，抢当前页重绘（切标签内容
                // 不切换、图标占位久不加载的放大因素）。
                children: [
                  for (final (i, page) in <Widget>[
                    if (_visited.contains(0))
                      DiscoverPage(
                        key: const PageStorageKey('discover'),
                        state: state,
                        // 主页悬浮翻译按钮进头部行尾随流排版，不再
                        // 悬浮覆盖排序/链接错位（用户截图定版）；
                        // 默认关，设置开启才传。
                        headerTrailing:
                            landscape &&
                                effectiveTab == 0 &&
                                settings.showFloatingTopButtons &&
                                topActions.isNotEmpty
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: topActions,
                              )
                            : null,
                      )
                    else
                      const SizedBox.shrink(),
                    if (_visited.contains(1))
                      SearchPage(state: state, onClose: onExitSearch)
                    else
                      const SizedBox.shrink(),
                    if (_visited.contains(2))
                      InstalledPage(
                        key: const PageStorageKey('library'),
                        state: state,
                      )
                    else
                      const SizedBox.shrink(),
                    if (_visited.contains(3))
                      // 同一位置：未登录收藏页，登录后换「我的」页；
                      // 收藏页登录后仍可从设置主页快捷入口打开。
                      state.isLoggedIn
                          ? ProfilePage(state: state)
                          : FavoritesPage(
                              state: state,
                              onGoDiscover: () => onTabChanged(0),
                            )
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
                      SwipeFeedPage(
                        key: const PageStorageKey('swipe'),
                        state: state,
                      )
                    else
                      const SizedBox.shrink(),
                  ].indexed)
                    TickerMode(enabled: i == effectiveTab, child: page),
                ],
              ),
            ),
          ),
          // 主页已进头部行尾（见 DiscoverPage.headerTrailing），
          // 悬浮层只剩其余界面，避免主页双份与错位。
          if (landscape &&
              effectiveTab != 0 &&
              settings.showFloatingTopButtons &&
              topActions.isNotEmpty)
            Positioned(
              // 贴系统状态栏下方不错位；我的集中第一板块，
              // 首页/收藏两边摊开靠右悬浮。
              top: MediaQuery.paddingOf(context).top + 4,
              left: effectiveTab == 3 && state.isLoggedIn
                  ? (dockOnSide ? _sidebarWidth : 0)
                  : null,
              right: effectiveTab == 3 && state.isLoggedIn ? null : 12,
              width: effectiveTab == 3 && state.isLoggedIn
                  ? (size.width - (dockOnSide ? _sidebarWidth : 0)) * 0.4 - 16
                  : null,
              child: Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: topActions,
                ),
              ),
            ),
        ],
      ),
      // 标签栏收起走滑动+淡出动画（旧 footHidden 是整栏瞬间
      // 移除、毫无动画）：foot 恒在树上保状态，隐藏时下移
      // 出屏并淡出、禁点按；展开反向滑回。减动画设置下
      // motionDuration 归零即瞬时切换。
      // 标签栏按 prism 现有代码原形态：悬浮玻璃栏直接悬浮，
      // 不加自绘蒙版/渐变遮罩（用户指出多余且上方有淡边线）。
      foot: dockOnSide
          ? const SizedBox.shrink()
          : IgnorePointer(
              ignoring: hideFoot || _dockHidden,
              child: AnimatedSlide(
                offset: (hideFoot || _dockHidden)
                    ? const Offset(0, 1.6)
                    : Offset.zero,
                duration: context.motionDuration(
                  const Duration(milliseconds: 300),
                ),
                curve: Curves.easeOutCubic,
                // 底栏不做淡入淡出（用户定版），只滑出/滑回。
                child: _foot(context, updateCount, effectiveTab, dockLayout),
              ),
            ),
      // 底栏避让留足净空（根因：footInset 只算栏高+边距，
      // 设置等长列表末行正好贴栏下被压住）：额外 +24，
      // 内容末端与悬浮底栏之间留可见间隙。
      // 横屏标签栏只在左/右一板块内贴边，另一边完整显示：
      // 不再全宽预留底栏避让把另一页也压短，只留小净空，
      // 栏悬浮在所在板块底部（玻璃透出内容）。
      footInset: hideFoot || dockOnSide
          ? 0
          : landscape
          ? 10
          : NavigationDock.insetOf(context, labelMode: _tabLabelMode) +
                (settings.dockStyle == 'floating' ? 40 : 24),
    );
    if (!hideFoot) return scaffold;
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

  /// 标签栏文字模式（组件库 NavigationDockLabelMode）：恒全显。
  NavigationDockLabelMode get _tabLabelMode => NavigationDockLabelMode.all;

  /// 横屏侧边栏（用户定版）：组件库现成 NavigationSidebar
  /// 整块贴边、全高、多按键往下排一屏排下，不悬浮胶囊、
  /// 不自绘、不改组件形态。内容区按栏宽避让（展开 220 /
  /// 收起 48，组件库写死尺寸），树结构恒定（Stack+Padding），
  /// 横竖屏切换不重挂页面、不刷新数据、保留滚动状态。
  Widget _withSideDock(
    BuildContext context,
    int updateCount,
    int effectiveTab,
    ({List<int> tabs, bool separateSearchButton}) dockLayout,
    bool dockOnSide,
    Widget body,
  ) {
    // 侧边栏默认收起（用户定版）：每次进入横屏侧栏形态都收起。
    if (dockOnSide && !_sidebarWasOnSide) _sidebarExpanded = false;
    _sidebarWasOnSide = dockOnSide;
    final onLeft = state.settings.landscapeDockSide != 'right';
    // 整块贴边融入布局（integrated attached sidebar）：
    // Row 内侧栏占真实布局宽、chrome 底与分隔线与整体
    // 一体，不再 Stack 悬浮叠加在内容上。body 用 GlobalKey
    // 保横竖屏/左右切换不重挂、不刷新、保滚动状态。
    final sidebar = dockOnSide
        ? SizedBox(
            width: _sidebarWidth,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.colorScheme.surfaceContainerLow,
                border: Border(
                  left: onLeft
                      ? BorderSide.none
                      : BorderSide(
                          color: context.colorScheme.outlineVariant,
                          width: 0.5,
                        ),
                  right: onLeft
                      ? BorderSide(
                          color: context.colorScheme.outlineVariant,
                          width: 0.5,
                        )
                      : BorderSide.none,
                ),
              ),
              child: _sideDock(context, updateCount, effectiveTab, dockLayout),
            ),
          )
        : const SizedBox.shrink();
    final content = Expanded(key: _bodyKey, child: body);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: onLeft ? [sidebar, content] : [content, sidebar],
    );
  }

  Widget _sideDock(
    BuildContext context,
    int updateCount,
    int effectiveTab,
    ({List<int> tabs, bool separateSearchButton}) dockLayout,
  ) {
    final settings = state.settings;
    final tabs = [
      ...dockLayout.tabs,
      if (dockLayout.separateSearchButton && settings.showSearchTab) 1,
    ];
    (Glyph, String) destOf(int tab) => switch (tab) {
      1 => (Glyphs.search, tr('搜索', 'Search')),
      2 => (AppGlyphs.phone, tr('应用库', 'Library')),
      3 => (
        state.isLoggedIn ? AppGlyphs.person : AppGlyphs.star,
        state.favoritesTabLabel,
      ),
      4 => (AppGlyphs.settings, tr('设置', 'Settings')),
      5 => (AppGlyphs.info, tr('关于', 'About')),
      6 => (AppGlyphs.compass, tr('刷项目', 'Swipe projects')),
      _ => (AppGlyphs.compass, tr('发现', 'Discover')),
    };
    // 完全用组件库现有 NavigationSidebar（与 prism demo
    // 同接法）：整块贴边全高，展开图标+文字正常显示，
    // 切换钮原地收起/展开；不包玻璃胶囊、不封顶居中、
    // 不加悬浮边距。项数至多 6（Dock 上限 5+独立搜索），
    // 横屏高度一屏排下，不靠滚动找按键。
    return NavigationSidebar(
      destinations: [
        for (final tab in tabs)
          SidebarDestination(glyph: destOf(tab).$1, label: destOf(tab).$2),
      ],
      // 选中映射与底栏一致：关于停靠设置，其余不在栏内
      // 不高亮任何项，不再 clamp 误亮发现。
      selectedIndex: tabs.contains(effectiveTab)
          ? tabs.indexOf(effectiveTab)
          : effectiveTab == 5
          ? tabs.indexOf(4)
          : -1,
      expanded: _sidebarExpanded,
      onSelected: (index) => onTabChanged(tabs[index]),
      onToggle: () => setState(() => _sidebarExpanded = !_sidebarExpanded),
    );
  }

  Widget _searchCircle(
    BuildContext context,
    ColorScheme scheme,
    double height,
    Glyph glyph,
    bool active,
  ) {
    final inner = SizedBox(
      width: height,
      height: height,
      child: GlyphIcon(
        glyph,
        size: AppIconSize.lg,
        color: active ? scheme.primary : scheme.onSurface,
      ),
    );
    if (!context.glassEnabled(GlassLayer.floating)) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withValues(alpha: 0.18),
              blurRadius: 16,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: inner,
      );
    }
    return LiquidGlass(
      style: LiquidGlassStyle.regular(scheme),
      pressed: active,
      shadows: [
        BoxShadow(
          color: scheme.shadow.withValues(alpha: 0.18),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
      ],
      child: inner,
    );
  }

  /// 标签栏：按 resolveDockTabs 解析结果生成，Dock 恒不超过
  /// 5 项；独立样式（含溢出强制）时搜索走旁边的圆形按钮，
  /// 搜索开关关时两者都不显示。
  Widget _foot(
    BuildContext context,
    int updateCount,
    int effectiveTab,
    ({List<int> tabs, bool separateSearchButton}) dockLayout,
  ) {
    final separate = dockLayout.separateSearchButton;
    final settings = state.settings;
    final tabs = dockLayout.tabs;
    (Glyph, String) rawDestinationOf(int tab) => switch (tab) {
      1 => (Glyphs.search, tr('搜索', 'Search')),
      2 => (AppGlyphs.phone, tr('应用库', 'Library')),
      3 => (
        state.isLoggedIn ? AppGlyphs.person : AppGlyphs.star,
        state.favoritesTabLabel,
      ),
      4 => (AppGlyphs.settings, tr('设置', 'Settings')),
      5 => (AppGlyphs.info, tr('关于', 'About')),
      6 => (AppGlyphs.compass, tr('刷项目', 'Swipe projects')),
      _ => (AppGlyphs.compass, tr('发现', 'Discover')),
    };
    final rawDestinations = [for (final tab in tabs) rawDestinationOf(tab)];
    // 照搬正式版/beta22：prism NavigationDock，真实标签名始终
    // 传给组件库，徽标/红点由库按单元格真实中心绘制。
    final selfDotIndex = settings.hideUpdateHints || !state.hasSelfUpdate
        ? -1
        : (tabs.contains(5) ? tabs.indexOf(5) : tabs.indexOf(4));
    final destinations = <NavigationDockDestination>[
      for (final (index, raw) in rawDestinations.indexed)
        NavigationDockDestination(
          glyph: raw.$1,
          label: raw.$2,
          semanticLabel: raw.$2,
          // 可用更新只在应用库内显示，底栏不挂徽标。
          badgeCount: 0,
          showDot: index == selfDotIndex,
        ),
    ];
    final selected = tabs.indexOf(effectiveTab);
    // 当前页不在标签栏时 pill 停靠：被溢出收起的关于停设置项
    // （入口在设置主页），独立搜索页停发现项。
    final pillIndex = selected >= 0
        ? selected
        : effectiveTab == 5
        ? tabs.indexOf(4)
        : 0;
    // 标签取消/显示时栏宽平滑增减（AnimatedSize），选中态
    // 按 tabs 映射自洽，不抽动。
    // 扁平整块液态玻璃底栏（参考图式）：贴底整块、
    // 选中胶囊高亮、图标上文字下，prism LiquidGlass。
    final dockScheme = context.colorScheme;
    final dockRow = Row(
      children: [
        for (final (index, dest) in destinations.indexed)
          Expanded(
            child: Semantics(
              button: true,
              selected: index == pillIndex,
              label: dest.label,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTabChanged(tabs[index]),
                child: AnimatedContainer(
                  duration: context.motionDuration(
                    const Duration(milliseconds: 240),
                  ),
                  curve: Curves.easeOutCubic,
                  margin: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  decoration: ShapeDecoration(
                    color: index == pillIndex
                        ? dockScheme.primary.withValues(alpha: 0.18)
                        : dockScheme.surfaceContainerHighest.withValues(
                            alpha: 0,
                          ),
                    shape: AppShape.full,
                  ),
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.center,
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          GlyphIcon(
                            dest.glyph,
                            color: index == pillIndex
                                ? Color.lerp(
                                    dockScheme.primary,
                                    dockScheme.onSurface,
                                    0.45,
                                  )
                                : null,
                          ),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              dest.label,
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(
                                    color: index == pillIndex
                                        ? Color.lerp(
                                            dockScheme.primary,
                                            dockScheme.onSurface,
                                            0.45,
                                          )
                                        : null,
                                  ),
                              maxLines: 1,
                            ),
                          ),
                        ],
                      ),
                      if (dest.badgeCount > 0)
                        Positioned(
                          top: 2,
                          right: 8,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              color: dockScheme.error,
                              shape: AppShape.full,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              child: Text(
                                '${dest.badgeCount}',
                                style: AppTextStyle.caption2
                                    .of(context)
                                    .copyWith(color: dockScheme.onError),
                              ),
                            ),
                          ),
                        )
                      else if (dest.showDot)
                        Positioned(
                          top: 4,
                          right: 10,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              color: dockScheme.error,
                              shape: AppShape.full,
                            ),
                            child: const SizedBox(width: 8, height: 8),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    final dockHeight =
        NavigationDock.heightOf(context, labelMode: _tabLabelMode) +
        MediaQuery.paddingOf(context).bottom;
    final floatingDock = settings.dockStyle != 'flush';
    final dockRadius = floatingDock ? AppRadius.lg : BorderRadius.zero;
    // 悬浮（默认）：组件库标准液态玻璃 NavigationDock，
    // 透镜可拖动跟随切换；贴边：整块只能点击（用户定版）。
    final Widget dock = floatingDock
        ? NavigationDock(
            destinations: destinations,
            selectedIndex: pillIndex,
            onSelected: (index) => onTabChanged(tabs[index]),
            labelMode: _tabLabelMode,
          )
        : SizedBox(
            height: dockHeight,
            child: context.glassEnabled(GlassLayer.floating)
                ? LiquidGlass(
                    style: LiquidGlassStyle.regular(dockScheme),
                    borderRadius: dockRadius,
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom,
                      ),
                      child: dockRow,
                    ),
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: dockScheme.surfaceContainerHighest,
                      borderRadius: dockRadius,
                    ),
                    child: Padding(
                      padding: EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom,
                      ),
                      child: dockRow,
                    ),
                  ),
          );
    // 翻译开关在顶栏右侧，不放标签栏旁边；这里只有原有的
    // 独立搜索圆形按钮，左右位置由设置决定（默认右侧）。
    final scheme = context.colorScheme;
    final height = NavigationDock.heightOf(context, labelMode: _tabLabelMode);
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
            // 独立搜索圆钮（悬浮层）：G1 起液态玻璃圆与 Dock
            // 同材质，G0 真关退实色圆底与 Dock 实色一致。
            child: _searchCircle(context, scheme, height, glyph, active),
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
    final size = MediaQuery.sizeOf(context);
    if (size.width > size.height) {
      // 横屏底部形态：悬浮靠左/靠右（设置可切换）；
      // 贴边整宽贴底。
      if (!floatingDock) return bar;
      final onLeft = settings.landscapeDockSide != 'right';
      // 横屏标签栏靠左/靠右更贴边（用户截图圈栏）：
      // 外框收至组件库栏体上限宽（见 landscapeDockWidth，
      // 旧 520 外框两侧各多留约 61 空隙），外边距压到
      // 2，只剩组件库自带边距，真正贴所选一侧。
      return Align(
        alignment: onLeft ? Alignment.bottomLeft : Alignment.bottomRight,
        child: Padding(
          padding: EdgeInsets.only(
            left: onLeft ? 2 : 0,
            right: onLeft ? 0 : 2,
            bottom: 2,
          ),
          child: SizedBox(
            width: landscapeDockWidth(
              size.width,
              separate: separate,
              onLeft: onLeft,
              tabCount: tabs.length,
            ),
            child: bar,
          ),
        ),
      );
    }
    // 竖屏：悬浮标准 Dock 自带边距，贴边整宽贴底。
    return bar;
  }
}
