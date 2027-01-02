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
import 'engine/github_data.dart';
import 'engine/search/search_pipeline.dart';
import 'engine/translate_recommend_auth/recommend_logic.dart';
import 'engine/translate_recommend_auth/translate_engines.dart';
import 'engine/motion.dart';
import 'engine/open_interface_logic.dart';
import 'engine/platform_bridge.dart';
import 'engine/self_update.dart';
import 'ui/glyphs.dart';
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

const _sections = ['发现', '搜索', '应用库', '收藏', '下载', '设置', '关于'];
const _glyphs = [
  AppGlyphs.compass,
  Glyphs.search,
  AppGlyphs.phone,
  AppGlyphs.star,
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
  final _data = GithubData();
  List<RepoItem> _repos = const [];
  String _status = '加载中…';
  final _searchCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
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
            _goSection(5),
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
    if (_section == 4) return _downloadsPage();
    if (_section == 5) return _settingsPage();
    if (_section == 2) return _libraryPage();
    if (_section == 6) return _aboutPage();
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
                      title: Text(repo.fullName),
                      subtitle: Text(
                        '${repo.description}\n★${repo.stars} ${repo.language}',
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
    if (favs.isEmpty) {
      return const Center(child: Text('暂无收藏，详情页点收藏后在此显示'));
    }
    return ListView(
      children: [
        for (final name in favs)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openDetail(name),
            child: ListRow(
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
      ],
    );
  }

  Widget _downloadsPage() =>
      const Center(child: Text('下载任务在状态栏与任务栏进度显示，完成后拉起安装程序'));

  Widget _detailPage(String name) => FutureBuilder(
    future: _data.releaseAssets(name),
    builder: (ctx, snap) => ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Hero(
          tag: 'repo-$name',
          child: Text(name, style: const TextStyle(fontSize: 22)),
        ),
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
              onPressed: () => Clipboard.setData(
                ClipboardData(text: 'https://github.com/$name'),
              ),
              child: const Text('复制链接'),
            ),
            TextButton(
              onPressed: () async {
                final repo = _repos.where((r) => r.fullName == name);
                if (repo.isEmpty) return;
                try {
                  final out = await TranslateEngineChain().translate(
                    repo.first.description,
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
        if (snap.connectionState != ConnectionState.done)
          const LoadingBar(active: true)
        else if (snap.hasError)
          Text('获取发行版失败：${snap.error}')
        else if ((snap.data ?? const []).isEmpty)
          const Text('该软件最新发行版没有 Windows 包（不会拿安卓包冒充）')
        else
          for (final a in snap.data!)
            ListRow(
              title: Text(a.name),
              subtitle: Text('${(a.size / 1048576).toStringAsFixed(1)} MB'),
              trailing: FilledButton(
                onPressed: () => _downloadAsset(a),
                child: const Text('下载安装'),
              ),
            ),
        TextButton(
          onPressed: () => setState(
            () => _tabs.current.history.visit(
              DesktopRoute(RouteKind.browser, 'github.com', id: name),
            ),
          ),
          child: const Text('在内置浏览器打开'),
        ),
      ],
    ),
  );

  Future<void> _downloadAsset(dynamic a) async {
    setState(() => _status = '下载 ${a.name}…');
    try {
      final dirPath = await PlatformBridge.instance.downloadDir();
      final dir = Directory(dirPath ?? Directory.systemTemp.path);
      final f = await _data.download(
        a,
        dir,
        onProgress: (v) {
          PlatformBridge.instance.taskbarProgress(v);
          if (mounted) {
            setState(() => _status = '下载 ${(v * 100).toStringAsFixed(0)}%');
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
      return ListView(
        children: [
          for (final a in apps)
            ListRow(
              title: Text(a.label),
              subtitle: Text('${a.versionName} · ${a.installerKind}'),
              trailing: TextButton(
                onPressed: () =>
                    PlatformBridge.instance.uninstallWindowsApp(a.packageName),
                child: const Text('卸载'),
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

  Widget _browserPage(String repo) => FutureBuilder(
    future: PlatformBridge.instance.webViewVersion(),
    builder: (ctx, snap) {
      final v = snap.data ?? '';
      final url = 'https://github.com/$repo';
      return Column(
        children: [
          Row(
            children: [
              IconButton(
                icon: const GlyphIcon(Glyphs.arrowBack),
                onPressed: null,
              ),
              IconButton(
                icon: const GlyphIcon(Glyphs.chevronForward),
                onPressed: null,
              ),
              Expanded(child: Text(url)),
              TextButton(
                onPressed: () => Clipboard.setData(ClipboardData(text: url)),
                child: const Text('复制链接'),
              ),
            ],
          ),
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    v.isEmpty
                        ? '内置浏览器不可用（WebView2 运行时缺失或图形捕获不支持）'
                        : 'WebView2 $v',
                  ),
                  const SizedBox(height: 8),
                  Text(url),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => PlatformBridge.instance.openUrl(url),
                    child: const Text('在系统浏览器打开'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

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
        const ListRow(title: Text('架构'), subtitle: Text('自动（按本机架构）')),
        const ListRow(title: Text('侧边栏'), subtitle: Text('左侧（默认），Ctrl+B 折叠')),
      ],
    );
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
