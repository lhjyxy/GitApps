// GitApps Windows clean rewrite — prism_ui 组件（与手机端同源，
// 用户 2027-01-02 定版：不用 Fluent/Material 自绘，组件用
// prism 现成件，桌面排版适配）。底层引擎与安卓同源兼容。
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'engine/app_settings.dart';
import 'engine/backup_codec.dart';
import 'engine/feed_logic.dart';
import 'engine/github_auth_service.dart';
import 'engine/translate_recommend_auth/auth_logic.dart';
import 'engine/github_data.dart';
import 'engine/search/search_pipeline.dart';
import 'engine/translate_recommend_auth/recommend_logic.dart';
import 'engine/translate_recommend_auth/translate_engines.dart';
import 'engine/motion.dart';
import 'engine/open_interface_logic.dart';
import 'engine/platform_bridge.dart';
import 'engine/self_update.dart';
import 'ui/browser_embed.dart';
import 'ui/glyphs.dart';
import 'ui/repo_avatar.dart';
import 'ui/ui_localizations.dart';

void _logCrash(Object error, StackTrace? stack) {
  try {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    final dir = Directory('$base\\GitApps')..createSync(recursive: true);
    File('${dir.path}\\crash.log').writeAsStringSync(
      '[${DateTime.now().toIso8601String()}] $error\n$stack\n',
      mode: FileMode.append,
    );
  } catch (_) {}
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    _logCrash(details.exception, details.stack);
    FlutterError.presentError(details);
  };
  ErrorWidget.builder = (details) => ColoredBox(
    color: const Color(0xFF1B1B1B),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          'GitApps 界面出错\n${details.exception}\n'
          '日志：%APPDATA%\\GitApps\\crash.log',
          style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 14),
        ),
      ),
    ),
  );
  loadSettings();
  runZonedGuarded(() {
    PlatformBridge.instance.init();
    runApp(const GitAppsWindowsApp());
  }, _logCrash);
}

final appSettings = ValueNotifier<AppSettings>(AppSettings());

File get _settingsFile {
  final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
  return File('$base\\GitApps\\settings.json');
}

void loadSettings() {
  try {
    if (_settingsFile.existsSync()) {
      appSettings.value = AppSettings.decode(_settingsFile.readAsStringSync());
    }
  } catch (_) {}
}

void saveSettings() {
  try {
    _settingsFile.parent.createSync(recursive: true);
    _settingsFile.writeAsStringSync(appSettings.value.encode());
  } catch (_) {}
  appSettings.value = AppSettings.decode(appSettings.value.encode());
}

class GitAppsWindowsApp extends StatelessWidget {
  const GitAppsWindowsApp({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<AppSettings>(
    valueListenable: appSettings,
    builder: (context, settings, _) {
      final dark = ColorScheme.fromSeed(
        seedColor: const Color(0xFF007AFF),
        brightness: Brightness.dark,
        style: ColorStyle.vivid,
      );
      // 纯黑档：表面全 #000，统一主题不一边黑一边白
      final pureBlack = dark.copyWith(
        surface: const Color(0xFF000000),
        surfaceBright: const Color(0xFF000000),
        surfaceContainerLowest: const Color(0xFF000000),
        surfaceContainerLow: const Color(0xFF0A0A0A),
        surfaceContainer: const Color(0xFF111111),
        surfaceContainerHigh: const Color(0xFF1A1A1A),
        surfaceContainerHighest: const Color(0xFF222222),
      );
      return PrismApp(
        title: 'GitApps',
        debugShowCheckedModeBanner: false,
        themeMode: switch (settings.theme) {
          ThemeChoice.light => ThemeMode.light,
          ThemeChoice.dark || ThemeChoice.pureBlack => ThemeMode.dark,
          ThemeChoice.system => ThemeMode.system,
        },
        locale: settings.language == 'system'
            ? null
            : Locale(
                settings.language.split('-').first,
                settings.language.contains('-')
                    ? settings.language.split('-').last
                    : null,
              ),
        // 缺此 delegate 时 prism 组件 UiLocalizations.of 对 null
        // 用 ! 崩溃（0.2.3 左侧栏整块黑根因），不得删。
        localizationsDelegates: const [
          GitAppsUiLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        supportedLocales: [
          for (final l in uiLanguages24)
            Locale(
              l.$1.split('-').first,
              l.$1.contains('-') ? l.$1.split('-').last : null,
            ),
        ],
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF007AFF),
            brightness: Brightness.light,
            style: ColorStyle.vivid,
          ),
        ),
        darkTheme: ThemeData(
          colorScheme: settings.theme == ThemeChoice.pureBlack
              ? pureBlack
              : dark,
        ),
        builder: (context, child) {
          final size = MediaQuery.sizeOf(context);
          return ViewScope(
            size: size,
            isMobile: size.width < 600,
            // SelectionArea 须有 Overlay 祖先，否则抛 No Overlay
            child: Overlay.wrap(
              child: SelectionArea(child: child ?? const SizedBox.shrink()),
            ),
          );
        },
        home: const DesktopShell(),
      );
    },
  );
}

const _sections = ['发现', '搜索', '应用库', '收藏', '刷项目', '下载', '设置', '关于'];
const _glyphs = [
  AppGlyphs.compass,
  Glyphs.search,
  AppGlyphs.phone,
  AppGlyphs.star,
  AppGlyphs.play,
  AppGlyphs.download,
  AppGlyphs.settings,
  AppGlyphs.info,
];

class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});
  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  final _tabs = DesktopTabs(
    const DesktopRoute(RouteKind.section, '发现', id: '0'),
  );
  bool _railExpanded = true;
  bool get _reduceMotion => effectiveReduceMotion(
    inApp: appSettings.value.reduceMotion,
    systemDisableAnimations:
        MediaQuery.maybeDisableAnimationsOf(context) ?? false,
  );
  String? _preview;
  final _auth = GithubAuthService();
  late final _data = GithubData(tokenProvider: _auth.activeToken);
  int _swipeIndex = 0;
  final _tasks = <({String name, double progress, String state})>[];
  final _translated = <String, String>{};
  List<RepoItem> _repos = const [];
  String _status = '加载中…';
  final _searchCtl = TextEditingController();
  final _patternCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _patternCtl.text = appSettings.value.assetPattern;
    _loadDiscover();
    PlatformBridge.instance.registerProtocol();
    PlatformBridge.instance.updateJumpList(_sections);
  }

  void _setRepos(List<RepoItem> r, String status) {
    if (!mounted) return;
    setState(() {
      _repos = r;
      _status = status;
      // 预览区不空：默认选中第一项（截图右侧大空白修复）
      if (_preview == null && r.isNotEmpty) _preview = r.first.fullName;
    });
  }

  Future<void> _loadDiscover() async {
    try {
      final r = await _data.discover();
      _setRepos(r, '就绪');
    } catch (e) {
      if (mounted) setState(() => _status = '加载失败：$e');
    }
  }

  Future<void> _doSearch() async {
    setState(() => _status = '搜索中…');
    try {
      final queries = expansionQueries(_searchCtl.text.trim(), cap: 4);
      final routes = <List<RepoItem>>[];
      for (final q in queries) {
        routes.add(await _data.search(q));
      }
      final fused = fuseSearchResults([
        for (final route in routes)
          [
            for (final r in route)
              RankedRepo(r.fullName, r.stars, r.description),
          ],
      ]);
      final byName = {
        for (final route in routes)
          for (final r in route) r.fullName.toLowerCase(): r,
      };
      final r = [for (final f in fused) byName[f.fullName.toLowerCase()]!];
      _setRepos(r, '${r.length} 个结果');
    } catch (e) {
      if (mounted) setState(() => _status = '搜索失败：$e');
    }
  }

  DesktopRoute get _route => _tabs.current.history.current;
  int get _section =>
      _route.kind == RouteKind.section ? int.tryParse(_route.id) ?? 0 : 0;

  void _goSection(int i) => setState(
    () => _tabs.current.history.visit(
      DesktopRoute(RouteKind.section, _sections[i], id: '$i'),
    ),
  );

  void _openDetail(
    String name, {
    bool newTab = false,
    bool background = false,
  }) {
    appSettings.value.ledger.recordRecent(name);
    appSettings.value.ledger.record(name, RecoSignal.detailOpen);
    saveSettings();
    final r = DesktopRoute(RouteKind.detail, name, id: name);
    setState(() {
      if (newTab) {
        _tabs.open(r, background: background);
      } else {
        _tabs.current.history.visit(r);
      }
    });
  }

  Future<void> _confirmDialog(String title) async {
    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: title,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('确认'),
          ),
        ],
        child: const Text('确认后继续；Esc 取消。'),
      ),
    );
  }

  /// 列表键盘导航（手势等价）：↑↓ 移预览，Enter 打开。
  void _movePreview(int delta) {
    if (_repos.isEmpty) return;
    final i = _repos.indexWhere((r) => r.fullName == _preview);
    final next = (i + delta).clamp(0, _repos.length - 1);
    setState(() => _preview = _repos[next].fullName);
  }

  Future<void> _keyboardMenu() async {
    final name = _route.kind == RouteKind.detail
        ? _route.title
        : (_preview ?? (_repos.isEmpty ? null : _repos.first.fullName));
    if (name == null) return;
    await showFloatingDialog<void>(
      context: context,
      child: AlertDialog(
        title: name,
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭')),
        ],
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: () { Navigator.of(context).pop(); _openDetail(name); }, child: const Text('打开详情')),
          TextButton(onPressed: () { Navigator.of(context).pop(); _openDetail(name, newTab: true); }, child: const Text('在新标签打开')),
          TextButton(onPressed: () { appSettings.value.ledger.toggleFavorite(name); saveSettings(); Navigator.of(context).pop(); setState(() {}); }, child: const Text('收藏/取消收藏')),
          TextButton(onPressed: () { Clipboard.setData(ClipboardData(text: 'https://github.com/$name')); Navigator.of(context).pop(); }, child: const Text('复制链接')),
        ]),
      ),
    );
  }

  void _esc() {
    final action = escAction(
      flyoutOpen: false,
      dialogOpen: false,
      canBack: _tabs.current.history.canBack,
    );
    if (action == EscLayer.navigateBack) {
      setState(() => _tabs.current.history.back());
    }
  }

  @override
  Widget build(BuildContext context) {
    final tier = windowTier(MediaQuery.sizeOf(context).width);
    final expanded = _railExpanded && tier != WindowTier.narrowRail;
    return CallbackShortcuts(
      bindings: {
        for (var i = 0; i < _sections.length; i++)
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            control: true,
          ): () =>
              _goSection(i),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            _goSection(1),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _goSection(1),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            setState(() => _railExpanded = !_railExpanded),
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () =>
            _goSection(6),
        const SingleActivator(LogicalKeyboardKey.keyT, control: true): () =>
            setState(() => _tabs.open(_route)),
        const SingleActivator(LogicalKeyboardKey.keyW, control: true): () =>
            setState(() => _tabs.close()),
        const SingleActivator(LogicalKeyboardKey.tab, control: true): () =>
            setState(() => _tabs.cycle(1)),
        SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () =>
            setState(() => _tabs.current.history.back()),
        SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () =>
            setState(() => _tabs.current.history.forward()),
        const SingleActivator(LogicalKeyboardKey.keyR, control: true):
            _loadDiscover,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true):
            _keyboardMenu,
        const SingleActivator(LogicalKeyboardKey.contextMenu): _keyboardMenu,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _movePreview(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _movePreview(-1),
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (_preview != null) _openDetail(_preview!);
        },
        const SingleActivator(LogicalKeyboardKey.escape): _esc,
      },
      child: Focus(
        autofocus: true,
        child: Surface(
          color: context.colorScheme.surface,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // prism 现成桌面侧边栏（与手机端同库，展开 220/收起 48）
              SizedBox(
                width: expanded ? 220 : 48,
                child: NavigationSidebar(
                  destinations: [
                    for (var i = 0; i < _sections.length; i++)
                      SidebarDestination(
                        glyph: _glyphs[i],
                        label: _sections[i],
                      ),
                  ],
                  selectedIndex: _section,
                  expanded: expanded,
                  onSelected: _goSection,
                  onToggle: () =>
                      setState(() => _railExpanded = !_railExpanded),
                ),
              ),
              Expanded(
                child: Column(
                  children: [
                    _tabStrip(),
                    _commandBar(),
                    Expanded(child: _body(tier)),
                    _statusBar(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabStrip() => SizedBox(
    height: 36,
    child: Row(
      children: [
        for (var i = 0; i < _tabs.tabs.length; i++)
          GestureDetector(
            onTap: () => setState(() => _tabs.active = i),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: i == _tabs.active
                  ? context.colorScheme.surfaceContainerHighest
                  : null,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_tabs.tabs[i].title),
                  if (_tabs.tabs.length > 1)
                    GestureDetector(
                      onTap: () => setState(() => _tabs.close(i)),
                      child: const GlyphIcon(Glyphs.close, size: 14),
                    ),
                ],
              ),
            ),
          ),
        IconButton(
          icon: const GlyphIcon(AppGlyphs.plus, size: 18),
          tooltip: '新标签 (Ctrl+T)',
          onPressed: () => setState(() => _tabs.open(_route)),
        ),
      ],
    ),
  );

  Widget _commandBar() {
    final crumbs = _tabs.current.history.breadcrumb;
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          IconButton(
            icon: const GlyphIcon(Glyphs.arrowBack),
            onPressed: _tabs.current.history.canBack
                ? () => setState(() => _tabs.current.history.back())
                : null,
          ),
          IconButton(
            icon: const GlyphIcon(Glyphs.chevronForward),
            onPressed: _tabs.current.history.canForward
                ? () => setState(() => _tabs.current.history.forward())
                : null,
          ),
          for (var i = 0; i < crumbs.length; i++) ...[
            if (i > 0) const GlyphIcon(Glyphs.chevronForward, size: 16),
            TextButton(
              onPressed: () =>
                  setState(() => _tabs.current.history.jumpToBreadcrumb(i)),
              child: Text(crumbs[i].title),
            ),
          ],
          IconButton(
            icon: const GlyphIcon(AppGlyphs.refresh),
            tooltip: '刷新 (Ctrl+R)',
            onPressed: _loadDiscover,
          ),
          const Spacer(),
          ContextMenuRegion(
            menuItems: [
              PopupMenuItem(
                label: '安装确认',
                onPressed: () => _confirmDialog('安装确认'),
              ),
              PopupMenuItem(
                label: '减少动效：${_reduceMotion ? '开' : '关'}',
                onPressed: () {
                  appSettings.value.reduceMotion =
                      !appSettings.value.reduceMotion;
                  saveSettings();
                  setState(() {});
                },
              ),
            ],
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: GlyphIcon(Glyphs.more),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(WindowTier tier) {
    final page = switch (_route.kind) {
      RouteKind.detail => _detailPage(_route.title),
      RouteKind.settingsSub => _settingsPage(),
      RouteKind.browser => _browserPage(_route.id),
      _ => _sectionPage(tier),
    };
    return AnimatedSwitcher(
      duration: WinMotion.resolve(WinMotion.page, reduceMotion: _reduceMotion),
      switchInCurve: WinMotion.entrance,
      switchOutCurve: WinMotion.exit,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: anim.drive(
            Tween(begin: const Offset(0, 0.03), end: Offset.zero),
          ),
          child: child,
        ),
      ),
      child: KeyedSubtree(
        key: ValueKey('${_tabs.current.id}-${_route.kind}-${_route.id}'),
        child: page,
      ),
    );
  }

  Widget _sectionPage(WindowTier tier) {
    if (_section == 3) return _favoritesPage();
    if (_section == 4) return _swipePage();
    if (_section == 5) return _downloadsPage();
    if (_section == 6) return _settingsPage();
    if (_section == 2) return _libraryPage();
    if (_section == 7) return _aboutPage();
    if (appSettings.value.gridView && _section == 0 && _repos.isNotEmpty) {
      return GridView.builder(
        padding: const EdgeInsets.all(12),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 260, mainAxisExtent: 150),
        itemCount: _repos.length,
        itemBuilder: (ctx, i) {
          final repo = _repos[i];
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openDetail(repo.fullName),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RepoAvatar(owner: repo.owner, avatarUrl: repo.avatarUrl, size: 48),
                  Text(repo.fullName, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('★${repo.stars} ${repo.language}'),
                ],
              ),
            ),
          );
        },
      );
    }
    final list = ListView(
      children: [
        if (_section == 1)
          Padding(
            padding: const EdgeInsets.all(12),
            child: SearchField(
              controller: _searchCtl,
              autofocus: true,
              hintText: '搜索 GitHub 软件，回车搜索',
              onSubmitted: _doSearch,
            ),
          ),
        if (_repos.isEmpty && _status.startsWith('加载'))
          for (var i = 0; i < 6; i++)
            const ListRow(
              title: SkeletonText(width: 180),
              subtitle: SkeletonText(width: 260),
            ),
        for (final repo in _repos)
          Listener(
            onPointerDown: (e) {
              if (e.buttons == kMiddleMouseButton) {
                _openDetail(repo.fullName, newTab: true, background: true);
              }
            },
            child: ContextMenuRegion(
              menuItems: [
                PopupMenuItem(
                  label: '在新标签打开',
                  onPressed: () => _openDetail(repo.fullName, newTab: true),
                ),
                PopupMenuItem(
                  label: '翻译简介',
                  onPressed: () async {
                    try {
                      final out = await TranslateEngineChain()
                          .translate(repo.description, 'zh-CN');
                      if (mounted) {
                        setState(() => _translated[repo.fullName] = out.text);
                      }
                    } catch (e) {
                      if (mounted) setState(() => _status = '翻译失败：$e');
                    }
                  },
                ),
                PopupMenuItem(
                  label: '复制链接',
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: repo.fullName)),
                ),
              ],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (HardwareKeyboard.instance.isControlPressed) {
                    _openDetail(repo.fullName, newTab: true, background: true);
                  } else if (tier == WindowTier.wideSplit) {
                    setState(() => _preview = repo.fullName);
                  } else {
                    _openDetail(repo.fullName);
                  }
                },
                onDoubleTap: () => _openDetail(repo.fullName),
                child: _stagger(
                  _repos.indexOf(repo),
                  ColoredBox(
                    color: _preview == repo.fullName
                        ? context.colorScheme.surfaceContainerHighest
                        : const Color(0x00000000),
                    child: ListRow(
                      leading: RepoAvatar(
                          owner: repo.owner, avatarUrl: repo.avatarUrl),
                      title: Text(repo.fullName),
                      subtitle: Text(
                        '${_translated[repo.fullName] ?? repo.description}\n★${repo.stars} ${repo.language}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    if (tier != WindowTier.wideSplit) return list;
    // 列表占宽修复：列表 3 : 预览 2，预览默认首项不空
    return Row(
      children: [
        Expanded(flex: 3, child: list),
        Expanded(
          flex: 2,
          child: _preview == null
              ? const Center(child: Text('单击选中预览，双击打开详情'))
              : _detailPage(_preview!),
        ),
      ],
    );
  }

  /// 列表增删/续载动画：逐行淡入上滑，减动效直接落位。
  Widget _stagger(int index, Widget child) {
    if (_reduceMotion || index > 12) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: WinMotion.normal,
      curve: WinMotion.entrance,
      builder: (ctx, v, c) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset(0, 8 * (1 - v)), child: c),
      ),
      child: child,
    );
  }

  Widget _favoritesPage() {
    final favs = appSettings.value.ledger.favorites.toList()..sort();
    final recent = appSettings.value.ledger.recent;
    return ListView(
      children: [
        if (recent.isNotEmpty) ...[
          const Padding(padding: EdgeInsets.all(12), child: Text('最近查看', style: TextStyle(fontSize: 16))),
          for (final name in recent.take(10))
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _openDetail(name),
              child: ListRow(
                leading: RepoAvatar(owner: name.split('/').first),
                title: Text(name),
              ),
            ),
          const Padding(padding: EdgeInsets.all(12), child: Text('收藏', style: TextStyle(fontSize: 16))),
        ],
        if (favs.isEmpty)
          const Padding(padding: EdgeInsets.all(12), child: Text('暂无收藏，详情页点收藏后在此显示')),
        for (final name in favs)
          ContextMenuRegion(
            menuItems: [
              PopupMenuItem(label: '打开详情', onPressed: () => _openDetail(name)),
              PopupMenuItem(label: '在新标签打开', onPressed: () => _openDetail(name, newTab: true)),
              PopupMenuItem(label: '复制链接', onPressed: () => Clipboard.setData(ClipboardData(text: 'https://github.com/$name'))),
              PopupMenuItem(label: '取消收藏', onPressed: () { appSettings.value.ledger.toggleFavorite(name); saveSettings(); setState(() {}); }),
            ],
            child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openDetail(name),
            child: ListRow(
              leading: RepoAvatar(owner: name.split('/').first),
              title: Text(name),
              trailing: TextButton(
                onPressed: () {
                  appSettings.value.ledger.toggleFavorite(name);
                  saveSettings();
                  setState(() {});
                },
                child: const Text('取消收藏'),
              ),
            ),
          ),
          ),
      ],
    );
  }

  Widget _downloadsPage() {
    if (_tasks.isEmpty) {
      return const Center(child: Text('暂无下载任务，详情页点下载安装后在此显示进度'));
    }
    return ListView(children: [
      for (final t in _tasks.reversed)
        ListRow(
          title: Text(t.name),
          subtitle: Text('${t.state} ${(t.progress * 100).toStringAsFixed(0)}%'),
        ),
    ]);
  }

  RepoItem _repoOf(String name) {
    for (final r in _repos) {
      if (r.fullName == name) return r;
    }
    return RepoItem(name, '', 0, '', owner: name.split('/').first);
  }

  Widget _detailPage(String name) {
    final repo = _repoOf(name);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        ContextMenuRegion(
          menuItems: [
            PopupMenuItem(label: '复制链接', onPressed: () => Clipboard.setData(ClipboardData(text: 'https://github.com/$name'))),
            PopupMenuItem(label: '在新标签打开', onPressed: () => _openDetail(name, newTab: true)),
            PopupMenuItem(label: '收藏/取消收藏', onPressed: () { appSettings.value.ledger.toggleFavorite(name); saveSettings(); setState(() {}); }),
          ],
          child: Row(children: [
          RepoAvatar(owner: repo.owner, avatarUrl: repo.avatarUrl, size: 56),
          const SizedBox(width: 12),
          Expanded(
            child: Hero(
              tag: 'repo-$name',
              child: Text(name, style: const TextStyle(fontSize: 22)),
            ),
          ),
        ]),
        ),
        if (repo.description.isNotEmpty) Text(repo.description),
        Row(
          children: [
            TextButton(
              onPressed: () {
                appSettings.value.ledger.toggleFavorite(name);
                saveSettings();
                setState(() {});
              },
              child: Text(
                appSettings.value.ledger.favorites.contains(name)
                    ? '已收藏'
                    : '收藏',
              ),
            ),
            TextButton(
              onPressed: () async {
                final ok = await _data.setStarred(name, true);
                if (mounted) {
                  setState(() => _status =
                      ok ? '已星标 $name' : '星标失败（需先登录）');
                }
                if (ok) {
                  appSettings.value.ledger.record(name, RecoSignal.star);
                  saveSettings();
                }
              },
              child: const Text('星标'),
            ),
            TextButton(
              onPressed: () => Clipboard.setData(
                ClipboardData(text: 'https://github.com/$name'),
              ),
              child: const Text('复制链接'),
            ),
            TextButton(
              onPressed: () async {
                if (repo.description.isEmpty) return;
                try {
                  final out = await TranslateEngineChain().translate(
                    repo.description,
                    'zh-CN',
                  );
                  if (mounted) {
                    setState(() => _status = '译文（${out.engine}）：${out.text}');
                  }
                } catch (e) {
                  if (mounted) setState(() => _status = '翻译失败：$e');
                }
              },
              child: const Text('翻译简介'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text('发行版（可选任意版本，只列 Windows 包）',
            style: TextStyle(fontSize: 16)),
        FutureBuilder(
          future: _data.releases(name),
          builder: (ctx, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const LoadingBar(active: true);
            }
            if (snap.hasError) return Text('获取发行版失败：${snap.error}');
            final releases = (snap.data ?? const [])
                .where((r) => r.assets.isNotEmpty)
                .toList();
            if (releases.isEmpty) {
              return const Text('没有带 Windows 包的发行版（不会拿安卓包冒充）');
            }
            return Column(children: [
              for (final rel in releases.take(5)) ...[
                ListRow(title: Text(rel.tag)),
                for (final a in filterAssetsByPattern(rel.assets, appSettings.value.ledger.updateRules[name] ?? appSettings.value.assetPattern, (a) => a.name))
                  ListRow(
                    title: Text(a.name),
                    subtitle:
                        Text('${(a.size / 1048576).toStringAsFixed(1)} MB'),
                    trailing: FilledButton(
                      onPressed: () => _downloadAsset(a),
                      child: const Text('下载安装'),
                    ),
                  ),
              ],
            ]);
          },
        ),
        TextButton(
          onPressed: () => setState(
            () => _tabs.current.history.visit(
              DesktopRoute(RouteKind.browser, 'github.com', id: name),
            ),
          ),
          child: const Text('在内置浏览器打开'),
        ),
        TextButton(
          onPressed: () {
            final pattern = _patternCtl.text.trim();
            if (pattern.isEmpty) {
              appSettings.value.ledger.updateRules.remove(name);
            } else {
              appSettings.value.ledger.updateRules[name] = pattern;
            }
            saveSettings();
            setState(() => _status = pattern.isEmpty
                ? '已清除 $name 更新规则'
                : '已设 $name 更新规则：$pattern');
          },
          child: const Text('把当前变体过滤设为本应用更新规则'),
        ),
        const SizedBox(height: 16),
        const Text('问题（Issues）', style: TextStyle(fontSize: 16)),
        FutureBuilder(
          future: _data.issues(name),
          builder: (ctx, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const LoadingBar(active: true);
            }
            if (snap.hasError) return Text('获取问题失败：${snap.error}');
            final list = snap.data ?? const [];
            if (list.isEmpty) return const Text('暂无开放问题');
            return Column(children: [
              for (final i in list)
                ListRow(title: Text('#${i.number} ${i.title}')),
            ]);
          },
        ),
        const SizedBox(height: 16),
        const Text('相关推荐', style: TextStyle(fontSize: 16)),
        FutureBuilder(
          future: _data.relatedCandidates(repo),
          builder: (ctx, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const LoadingBar(active: true);
            }
            final related = rankRelated(repo, snap.data ?? const [],
                boostFor: appSettings.value.ledger.boostFor);
            if (related.isEmpty) return const Text('暂无相关推荐');
            return Column(children: [
              for (final r in related)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _openDetail(r.fullName),
                  child: ListRow(
                    leading:
                        RepoAvatar(owner: r.owner, avatarUrl: r.avatarUrl),
                    title: Text(r.fullName),
                    subtitle: Text('★${r.stars} ${r.language}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
            ]);
          },
        ),
      ],
    );
  }

  Widget _swipePage() {
    final feed = orderSwipeFeed(_repos,
        seen: appSettings.value.ledger.seen,
        boostFor: appSettings.value.ledger.boostFor);
    if (feed.isEmpty) {
      return const Center(child: Text('加载中…（Ctrl+R 刷新）'));
    }
    final idx = _swipeIndex.clamp(0, feed.length - 1);
    final repo = feed[idx];
    void next(RecoSignal signal) {
      appSettings.value.ledger.seen.add(repo.fullName);
      appSettings.value.ledger.record(repo.fullName, signal);
      saveSettings();
      setState(() => _swipeIndex = idx + 1);
    }

    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.arrowDown ||
                event.logicalKey == LogicalKeyboardKey.pageDown ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          next(RecoSignal.skip);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('刷项目 ${idx + 1}/${feed.length}（↓/空格下一张）'),
            const SizedBox(height: 16),
            Row(children: [
              RepoAvatar(owner: repo.owner, avatarUrl: repo.avatarUrl, size: 72),
              const SizedBox(width: 16),
              Expanded(
                  child: Text(repo.fullName,
                      style: const TextStyle(fontSize: 26))),
            ]),
            const SizedBox(height: 12),
            Text(repo.description, style: const TextStyle(fontSize: 16)),
            Text('★${repo.stars} ${repo.language} ${repo.topics.join(' ')}'),
            const Spacer(),
            Row(children: [
              FilledButton(
                onPressed: () => _openDetail(repo.fullName),
                child: const Text('查看详情/下载'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: () => next(RecoSignal.favorite),
                child: const Text('收藏'),
              ),
              TextButton(
                onPressed: () => next(RecoSignal.skip),
                child: const Text('跳过'),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  Future<void> _downloadAsset(dynamic a) async {
    setState(() {
      _status = '下载 ${a.name}…';
      _tasks.add((name: a.name, progress: 0, state: '下载中'));
    });
    try {
      final dirPath = await PlatformBridge.instance.downloadDir();
      final dir = Directory(dirPath ?? Directory.systemTemp.path);
      final f = await _data.download(
        a,
        dir,
        onProgress: (v) {
          PlatformBridge.instance.taskbarProgress(v);
          if (mounted) {
            setState(() {
              _status = '下载 ${(v * 100).toStringAsFixed(0)}%';
              if (_tasks.isNotEmpty) {
                _tasks[_tasks.length - 1] =
                    (name: a.name, progress: v, state: '下载中');
              }
            });
          }
        },
      );
      PlatformBridge.instance.taskbarProgress(null);
      appSettings.value.ledger.record(
        _preview ?? a.name,
        RecoSignal.downloadComplete,
      );
      saveSettings();
      final ok = await PlatformBridge.instance.installWindowsPackage(f.path);
      if (mounted) {
        setState(() => _status = ok ? '已拉起安装程序' : '已下载到 ${f.path}，请手动运行安装');
      }
    } catch (e) {
      PlatformBridge.instance.taskbarProgress(null);
      if (mounted) setState(() => _status = '下载失败：$e');
    }
  }

  Widget _libraryPage() => FutureBuilder(
    future: PlatformBridge.instance.installedApps(),
    builder: (ctx, snap) {
      final apps = snap.data ?? const [];
      if (snap.connectionState != ConnectionState.done) {
        return const Center(child: ActivityIndicator());
      }
      if (apps.isEmpty) {
        return const Center(child: Text('未读到已装软件（注册表/快捷方式枚举为空或平台通道不可用）'));
      }
      final hidden = appSettings.value.ledger.hidden;
      return ListView(
        children: [
          for (final a in apps)
            ContextMenuRegion(
              menuItems: [
                PopupMenuItem(label: hidden.contains(a.label) ? '取消隐藏' : '隐藏（不检测更新）', onPressed: () {
                  if (hidden.contains(a.label)) { hidden.remove(a.label); } else { hidden.add(a.label); }
                  saveSettings(); setState(() {});
                }),
                PopupMenuItem(label: '卸载', onPressed: () => PlatformBridge.instance.uninstallWindowsApp(a.packageName)),
                PopupMenuItem(label: '复制名称', onPressed: () => Clipboard.setData(ClipboardData(text: a.label))),
              ],
              child: ListRow(
              title: Text(a.label),
              subtitle: Text(
                  '${a.versionName} · ${a.installerKind}${hidden.contains(a.label) ? ' · 已隐藏（不检测更新）' : ''}'),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                TextButton(
                  onPressed: () {
                    if (hidden.contains(a.label)) {
                      hidden.remove(a.label);
                    } else {
                      hidden.add(a.label);
                    }
                    saveSettings();
                    setState(() {});
                  },
                  child: Text(hidden.contains(a.label) ? '取消隐藏' : '隐藏'),
                ),
                TextButton(
                  onPressed: () => PlatformBridge.instance
                      .uninstallWindowsApp(a.packageName),
                  child: const Text('卸载'),
                ),
              ]),
            ),
            ),
        ],
      );
    },
  );

  Widget _aboutPage() => ListView(
    padding: const EdgeInsets.all(12),
    children: [
      const Text('GitApps Windows', style: TextStyle(fontSize: 22)),
      const Text('发现、更新 GitHub 开源应用'),
      const SizedBox(height: 12),
      FutureBuilder(
        future: _data.checkSelfUpdate(),
        builder: (ctx, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Text('检查更新中…');
          }
          if (snap.hasError) return Text('检查更新失败：${snap.error}');
          final r = snap.data!;
          if (!r.hasUpdate) {
            return Text(
              r.status == SelfUpdateStatus.noWindowsPackage
                  ? '没有 Windows 更新包（不会下载安卓包冒充）'
                  : '已是最新版 v$appVersion',
            );
          }
          return ListRow(
            title: Text('有新版 v${r.version}：${r.asset!.name}'),
            trailing: FilledButton(
              onPressed: () => _downloadAsset(r.asset!),
              child: const Text('下载更新'),
            ),
          );
        },
      ),
    ],
  );

  Widget _browserPage(String repo) =>
      EmbeddedBrowser(url: 'https://github.com/$repo');

  Widget _settingsPage() {
    final settings = appSettings.value;
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        const Text('外观', style: TextStyle(fontSize: 18)),
        for (final t in ThemeChoice.values)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              settings.theme = t;
              saveSettings();
              setState(() {});
            },
            child: ListRow(
              title: Text(switch (t) {
                ThemeChoice.system => '跟随系统',
                ThemeChoice.light => '浅色',
                ThemeChoice.dark => '深色',
                ThemeChoice.pureBlack => '纯黑',
              }),
              trailing: settings.theme == t
                  ? const GlyphIcon(Glyphs.check)
                  : null,
            ),
          ),
        ListRow(
          title: const Text('网格视图'),
          subtitle: const Text('发现/搜索列表与网格切换'),
          trailing: Switch(
            value: settings.gridView,
            onChanged: (v) {
              settings.gridView = v;
              saveSettings();
              setState(() {});
            },
          ),
        ),
        ListRow(
          title: const Text('减少动效'),
          subtitle: const Text('系统动画关闭时自动生效'),
          trailing: Switch(
            value: settings.reduceMotion,
            onChanged: (v) {
              settings.reduceMotion = v;
              saveSettings();
              setState(() {});
            },
          ),
        ),
        const SizedBox(height: 16),
        const Text('界面语言（24 种）', style: TextStyle(fontSize: 18)),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            settings.language = 'system';
            saveSettings();
            setState(() {});
          },
          child: ListRow(
            title: const Text('跟随系统'),
            trailing: settings.language == 'system'
                ? const GlyphIcon(Glyphs.check)
                : null,
          ),
        ),
        for (final lang in uiLanguages24)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              settings.language = lang.$1;
              saveSettings();
              setState(() {});
            },
            child: ListRow(
              title: Text(lang.$2),
              trailing: settings.language == lang.$1
                  ? const GlyphIcon(Glyphs.check)
                  : null,
            ),
          ),
        const SizedBox(height: 16),
        const Text('翻译', style: TextStyle(fontSize: 18)),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(
            () => _tabs.current.history.visit(
              const DesktopRoute(RouteKind.settingsSub, 'AI 翻译', id: 'ai'),
            ),
          ),
          child: const ListRow(
            title: Text('AI 翻译设置'),
            subtitle: Text('默认关，密钥只存本机'),
          ),
        ),
        const SizedBox(height: 16),
        const Text('账号（多账号）', style: TextStyle(fontSize: 18)),
        ..._accountRows(),
        const SizedBox(height: 16),
        const Text('资产变体过滤', style: TextStyle(fontSize: 18)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: SearchField(
            controller: _patternCtl,
            hintText: '正则，如 x64|stable（空=不过滤）',
            onSubmitted: () {
              settings.assetPattern = _patternCtl.text.trim();
              saveSettings();
              setState(() => _status = '变体过滤已保存');
            },
          ),
        ),
        const SizedBox(height: 16),
        const Text('备份', style: TextStyle(fontSize: 18)),
        Row(children: [
          TextButton(onPressed: _exportBackup, child: const Text('导出备份')),
          TextButton(onPressed: () => _importBackup(merge: true), child: const Text('导入合并')),
          TextButton(onPressed: () => _importBackup(merge: false), child: const Text('导入替换')),
        ]),
        const ListRow(title: Text('架构'), subtitle: Text('自动（按本机架构）')),
        const ListRow(title: Text('侧边栏'), subtitle: Text('左侧（默认），Ctrl+B 折叠')),
      ],
    );
  }

  List<Widget> _accountRows() {
    final index = _auth.loadIndex();
    return [
      if (index.accounts.isEmpty)
        const ListRow(title: Text('未登录'), subtitle: Text('登录后配额更高、可星标收藏同步')),
      for (final a in index.accounts)
        ListRow(
          leading: RepoAvatar(owner: a.login, size: 32),
          title: Text(a.login),
          subtitle: Text(a.login == index.active ? '当前账号' : ''),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (a.login != index.active)
              TextButton(
                onPressed: () {
                  _auth.saveIndex(a.login, index.accounts);
                  setState(() => _status = '已切换账号 ${a.login}');
                },
                child: const Text('切换'),
              ),
            TextButton(
              onPressed: () async {
                await _auth.deleteCredential(a.login);
                final rest = index.accounts
                    .where((x) => x.login != a.login)
                    .toList();
                _auth.saveIndex(
                    rest.isEmpty ? '' : rest.first.login, rest);
                setState(() => _status = '已移除账号 ${a.login}');
              },
              child: const Text('移除'),
            ),
          ]),
        ),
      TextButton(onPressed: _loginDeviceFlow, child: const Text('添加账号（设备码登录）')),
      TextButton(onPressed: _loginPat, child: const Text('添加账号（令牌粘贴）')),
      if (index.active.isNotEmpty)
        TextButton(
          onPressed: () async {
            try {
              final starred = await _data.starredOf(index.active);
              for (final r in starred) {
                appSettings.value.ledger.favorites.add(r.fullName);
              }
              saveSettings();
              setState(() => _status = '已导入 ${starred.length} 个星标到收藏');
            } catch (e) {
              setState(() => _status = '导入星标失败：$e');
            }
          },
          child: const Text('导入我的星标到收藏'),
        ),
    ];
  }

  Future<void> _loginDeviceFlow() async {
    try {
      final start = await _auth.startDeviceFlow();
      await Clipboard.setData(ClipboardData(text: start.userCode));
      setState(() => _status =
          '授权码 ${start.userCode} 已复制，浏览器打开授权页确认…');
      await PlatformBridge.instance.openUrl(start.verificationUrl);
      final deadline = DateTime.now()
          .add(Duration(seconds: start.expiresInSeconds));
      var interval = start.intervalSeconds;
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(Duration(seconds: interval));
        final cred = await _auth.pollOnce(start.deviceCode);
        if (cred != null) {
          final user = await _auth.fetchUser(cred.accessToken);
          await _auth.storeCredential(user.login, cred);
          final index = _auth.loadIndex();
          _auth.saveIndex(user.login,
              upsertGithubAccount(index.accounts, GithubAccountRef(user.login)));
          if (mounted) {
            setState(() => _status = '已登录 ${user.login}');
          }
          return;
        }
        interval = deviceFlowSlowDownInterval(
            current: interval, responseInterval: null);
      }
      if (mounted) setState(() => _status = '授权码已过期，请重新登录');
    } catch (e) {
      if (mounted) setState(() => _status = '登录失败：$e');
    }
  }

  Future<void> _loginPat() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final token = sanitizePatToken(data?.text ?? '');
    if (token == null) {
      setState(() => _status = '剪贴板里没有有效令牌（先复制令牌再点）');
      return;
    }
    try {
      final user = await _auth.fetchUser(token);
      await _auth.storeCredential(
          user.login, GithubCredential(accessToken: token));
      final index = _auth.loadIndex();
      _auth.saveIndex(user.login,
          upsertGithubAccount(index.accounts, GithubAccountRef(user.login)));
      if (mounted) setState(() => _status = '已登录 ${user.login}');
    } catch (e) {
      if (mounted) setState(() => _status = '令牌登录失败：$e');
    }
  }

  File get _backupFile {
    final base = Platform.environment['USERPROFILE'] ??
        Platform.environment['APPDATA'] ??
        Directory.systemTemp.path;
    return File('$base\\Downloads\\GitApps-backup.json');
  }

  Future<void> _exportBackup() async {
    try {
      await _backupFile.parent.create(recursive: true);
      await _backupFile.writeAsString(encodeBackup(appSettings.value,
          activeAccount: _auth.loadIndex().active));
      setState(() => _status = '备份已导出到 ${_backupFile.path}（不含令牌）');
    } catch (e) {
      setState(() => _status = '导出失败：$e');
    }
  }

  Future<void> _importBackup({required bool merge}) async {
    try {
      if (!await _backupFile.exists()) {
        setState(() => _status = '未找到备份文件 ${_backupFile.path}');
        return;
      }
      final data = decodeBackup(await _backupFile.readAsString());
      if (data == null) {
        setState(() => _status = '备份文件无效，已拒绝导入');
        return;
      }
      appSettings.value = merge
          ? mergeBackup(appSettings.value, data.settings)
          : data.settings;
      saveSettings();
      setState(() => _status = merge ? '备份已合并导入' : '备份已替换导入');
    } catch (e) {
      setState(() => _status = '导入失败：$e');
    }
  }

  Widget _statusBar() {
    final quota = _data.rateRemaining;
    return SizedBox(
      height: 28,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'GitApps Windows · $_status',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // 配额只在状态栏小字，不占列表顶部（截图修复）
            if (quota != null) Text('API 配额剩余 $quota'),
          ],
        ),
      ),
    );
  }
}
