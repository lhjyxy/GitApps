// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// GitApps 开发者预览版3.2·UI 完全重新设计（卡片流）
/// Flutter + prism_ui（GPL-3.0），功能对照 komi-store / 预览版2。
library;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'engine/authorship.dart';
import 'engine/platform.dart';
import 'engine/settings.dart';
import 'engine/state.dart';
import 'ui/bar.dart';
import 'ui/common.dart';
import 'ui/glyphs.dart';
import 'ui/installed.dart';
import 'ui/link_open.dart';
import 'ui/l10n.dart';
import 'ui/pages.dart';
import 'ui/profile.dart';
import 'ui/settings_about.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 作者标识自检（防盗，见 engine/authorship.dart）。
  if (!authorshipIntact) throw StateError(gitAppsAuthorship);
  runApp(const GitAppsApp());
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
    openRepoLink(context, state, url);
  }

  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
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
    try {
      final supportDir = await PlatformBridge.instance.supportDir();
      final downloadDir = await PlatformBridge.instance.downloadDir();
      if (supportDir == null || downloadDir == null) {
        throw StateError('拿不到应用目录');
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
      setState(() => _initError = '初始化失败：$e');
    }
  }

  String _shellSignature = '';

  /// 只在影响外壳（主题/标签栏/角标）的状态变化时重建外壳；
  /// 数据刷新由各页局部监听原地更新，不整界面重刷。
  void _onStateChanged() {
    final state = _state;
    if (!mounted || state == null) return;
    final s = state.settings;
    final badge = state.updateCache.values.where((i) => i.hasUpdate).length;
    final signature =
        '${s.themeMode}|${s.seedColor}|${s.colorStyle}|${s.glass}|'
        '${s.separateSearchButton}|${s.showSearchTab}|${s.showLibraryTab}|'
        '${s.showFavoritesTab}|${s.showAboutTab}|${s.maxTextScale}|'
        '${s.reduceMotion}|$badge|${state.isLoggedIn}|'
        '${s.iconFrameMode}|${s.iconFrameColor}';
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
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Color(settings.seedColor),
        brightness: brightness,
        style: _colorStyle(settings),
      ),
      brightness: brightness,
      // 汉字字体回退由 app 接线（库不自动接）。
      fontFamilyFallback: appFontFamilyFallback(
        platform: defaultTargetPlatform,
        locales: const [Locale('zh', 'CN')],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = _state?.settings ?? AppSettings();
    return PrismApp(
      navigatorKey: _navigatorKey,
      title: 'GitApps',
      debugShowCheckedModeBanner: false,
      theme: _theme(settings, Brightness.light),
      darkTheme: _theme(settings, Brightness.dark),
      themeMode: switch (settings.themeMode) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      },
      // 玻璃档位显式传（无 scope 缺省 ultra 是坑）；默认 standard 流畅优先。
      liquidGlass: switch (settings.glass) {
        1 => LiquidGlassQuality.standard,
        2 => LiquidGlassQuality.ultra,
        _ => null,
      },
      maxTextScale: settings.maxTextScale,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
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
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      home: Builder(
        builder: (context) {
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

  AppState get state => widget.state;
  int get tab => widget.tab;
  ValueChanged<int> get onTabChanged => widget.onTabChanged;
  VoidCallback get onExitSearch => widget.onExitSearch;

  @override
  Widget build(BuildContext context) {
    const titles = ['发现', '搜索', '应用库', '收藏', '设置', '关于', '我的'];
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
        .where((info) => info.hasUpdate)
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
              ? GlassBackButton(onPressed: onExitSearch, tooltip: '退出搜索')
              : null,
          title: effectiveTab == 0
              ? const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('GitApps'),
                    Text(
                      'by lhjyxy99',
                      style: TextStyle(fontSize: 11, height: 1.1),
                    ),
                  ],
                )
              : Text(titles[effectiveTab]),
          actions: effectiveTab == 2 && updateCount > 0
              ? [
                  TonalButton(
                    size: TonalButtonSize.bar,
                    glyph: AppGlyphs.update,
                    label: '$updateCount 个可更新',
                    onPressed: () => onTabChanged(2),
                  ),
                ]
              : const [],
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
    final destinations = <NavigationDockDestination>[
      const NavigationDockDestination(glyph: AppGlyphs.compass, label: '发现'),
      if (settings.showSearchTab && !separate)
        const NavigationDockDestination(glyph: Glyphs.search, label: '搜索'),
      if (settings.showLibraryTab)
        NavigationDockDestination(glyph: AppGlyphs.phone, label: '应用库'),
      if (settings.showFavoritesTab)
        const NavigationDockDestination(glyph: AppGlyphs.star, label: '收藏'),
      if (state.isLoggedIn)
        const NavigationDockDestination(glyph: AppGlyphs.person, label: '我的'),
      const NavigationDockDestination(glyph: AppGlyphs.settings, label: '设置'),
      if (settings.showAboutTab)
        const NavigationDockDestination(glyph: AppGlyphs.info, label: '关于'),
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
    // 应用库更新角标：图标右上角数字徽标（3.2，去掉「·N」文字后缀）。
    // 位置按库内 Dock 布局常量推算（边距 21、单项上限 86、五项起
    // 最宽 440），标签增减时 AnimatedPositioned 平滑跟随。
    final libraryIndex = tabs.indexOf(2);
    final dock = AnimatedSize(
      duration: context.motionDuration(const Duration(milliseconds: 320)),
      curve: Curves.easeOutCubic,
      alignment: Alignment.bottomCenter,
      child: updateCount <= 0 || libraryIndex < 0
          ? navDock
          : LayoutBuilder(
              builder: (context, constraints) {
                final count = destinations.length;
                final maxBar = count >= 5 ? 398.0 : count * 86.0 + 16;
                final barWidth = (constraints.maxWidth - 42).clamp(0.0, maxBar);
                final centerX =
                    (constraints.maxWidth - barWidth) / 2 +
                    barWidth * (libraryIndex + 0.5) / count;
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    navDock,
                    AnimatedPositioned(
                      duration: context.motionDuration(
                        const Duration(milliseconds: 320),
                      ),
                      curve: Curves.easeOutCubic,
                      left: centerX + 7,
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
                  ],
                );
              },
            ),
    );
    if (!separate) return dock;
    final scheme = context.colorScheme;
    final height = NavigationDock.heightOf(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(child: dock),
        Padding(
          padding: EdgeInsets.only(
            right: 21,
            bottom: bottom > 21 ? bottom : 21,
          ),
          child: Semantics(
            button: true,
            label: '搜索',
            onTap: () => onTabChanged(1),
            child: GestureDetector(
              onTap: () => onTabChanged(1),
              child: Container(
                width: height,
                height: height,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tab == 1
                      ? scheme.primary
                      : scheme.surfaceContainerHigh,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.shadow.withValues(alpha: 0.18),
                      blurRadius: 16,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: GlyphIcon(
                  Glyphs.search,
                  size: 24,
                  color: tab == 1 ? scheme.onPrimary : scheme.onSurface,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
