// GitApps Windows clean rewrite — prism_ui 组件（与手机端同源，
// 用户 2027-01-02 定版：不用 Fluent/Material 自绘，组件用
// prism 现成件，桌面排版适配）。底层引擎与安卓同源兼容。
import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import 'engine/github_data.dart';
import 'engine/motion.dart';
import 'engine/open_interface_logic.dart';
import 'engine/platform_bridge.dart';
import 'engine/self_update.dart';
import 'ui/glyphs.dart';

void _logCrash(Object error, StackTrace? stack) {
  try {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    final dir = Directory('$base\\GitApps')..createSync(recursive: true);
    File('${dir.path}\\crash.log').writeAsStringSync(
        '[${DateTime.now().toIso8601String()}] $error\n$stack\n',
        mode: FileMode.append);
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
  runZonedGuarded(() {
    PlatformBridge.instance.init();
    runApp(const GitAppsWindowsApp());
  }, _logCrash);
}

class GitAppsWindowsApp extends StatelessWidget {
  const GitAppsWindowsApp({super.key});
  @override
  Widget build(BuildContext context) => PrismApp(
        title: 'GitApps',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF007AFF),
            brightness: Brightness.light,
            style: ColorStyle.vivid,
          ),
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF007AFF),
            brightness: Brightness.dark,
            style: ColorStyle.vivid,
          ),
        ),
        builder: (context, child) {
          final size = MediaQuery.sizeOf(context);
          return ViewScope(
            size: size,
            isMobile: size.width < 600,
            child: SelectionArea(child: child ?? const SizedBox.shrink()),
          );
        },
        home: const DesktopShell(),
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
  final _tabs =
      DesktopTabs(const DesktopRoute(RouteKind.section, '发现', id: '0'));
  bool _railExpanded = true;
  bool _reduceMotion = false;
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
      final r = await _data.search(_searchCtl.text.trim());
      _setRepos(r, '${r.length} 个结果');
    } catch (e) {
      if (mounted) setState(() => _status = '搜索失败：$e');
    }
  }

  DesktopRoute get _route => _tabs.current.history.current;
  int get _section =>
      _route.kind == RouteKind.section ? int.tryParse(_route.id) ?? 0 : 0;

  void _goSection(int i) => setState(() => _tabs.current.history
      .visit(DesktopRoute(RouteKind.section, _sections[i], id: '$i')));

  void _openDetail(String name, {bool newTab = false, bool background = false}) {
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
              control: true): () => _goSection(i),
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
                          glyph: _glyphs[i], label: _sections[i]),
                  ],
                  selectedIndex: _section,
                  expanded: expanded,
                  onSelected: _goSection,
                  onToggle: () =>
                      setState(() => _railExpanded = !_railExpanded),
                ),
              ),
              Expanded(
                child: Column(children: [
                  _tabStrip(),
                  _commandBar(),
                  Expanded(child: _body(tier)),
                  _statusBar(),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tabStrip() => SizedBox(
        height: 36,
        child: Row(children: [
          for (var i = 0; i < _tabs.tabs.length; i++)
            GestureDetector(
              onTap: () => setState(() => _tabs.active = i),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: i == _tabs.active
                    ? context.colorScheme.surfaceContainerHighest
                    : null,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(_tabs.tabs[i].title),
                  if (_tabs.tabs.length > 1)
                    GestureDetector(
                      onTap: () => setState(() => _tabs.close(i)),
                      child: const GlyphIcon(Glyphs.close, size: 14),
                    ),
                ]),
              ),
            ),
          IconButton(
            icon: const GlyphIcon(AppGlyphs.plus, size: 18),
            tooltip: '新标签 (Ctrl+T)',
            onPressed: () => setState(() => _tabs.open(_route)),
          ),
        ]),
      );

  Widget _commandBar() {
    final crumbs = _tabs.current.history.breadcrumb;
    return SizedBox(
      height: 48,
      child: Row(children: [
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
              onPressed: () =>
                  setState(() => _reduceMotion = !_reduceMotion),
            ),
          ],
          child: const Padding(
            padding: EdgeInsets.all(10),
            child: GlyphIcon(Glyphs.more),
          ),
        ),
      ]),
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
          position:
              anim.drive(Tween(begin: const Offset(0, 0.03), end: Offset.zero)),
          child: child,
        ),
      ),
      child: KeyedSubtree(
          key: ValueKey('${_tabs.current.id}-${_route.kind}-${_route.id}'),
          child: page),
    );
  }

  Widget _sectionPage(WindowTier tier) {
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
                  onPressed: () => Clipboard.setData(
                      ClipboardData(text: repo.fullName)),
                ),
              ],
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  if (HardwareKeyboard.instance.isControlPressed) {
                    _openDetail(repo.fullName,
                        newTab: true, background: true);
                  } else if (tier == WindowTier.wideSplit) {
                    setState(() => _preview = repo.fullName);
                  } else {
                    _openDetail(repo.fullName);
                  }
                },
                onDoubleTap: () => _openDetail(repo.fullName),
                child: ColoredBox(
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
      ],
    );
    if (tier != WindowTier.wideSplit) return list;
    // 列表占宽修复：列表 3 : 预览 2，预览默认首项不空
    return Row(children: [
      Expanded(flex: 3, child: list),
      Expanded(
        flex: 2,
        child: _preview == null
            ? const Center(child: Text('单击选中预览，双击打开详情'))
            : _detailPage(_preview!),
      ),
    ]);
  }

  Widget _detailPage(String name) => FutureBuilder(
        future: _data.releaseAssets(name),
        builder: (ctx, snap) => ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Text(name, style: const TextStyle(fontSize: 22)),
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
                  subtitle:
                      Text('${(a.size / 1048576).toStringAsFixed(1)} MB'),
                  trailing: FilledButton(
                    onPressed: () => _downloadAsset(a),
                    child: const Text('下载安装'),
                  ),
                ),
            TextButton(
              onPressed: () => setState(() => _tabs.current.history.visit(
                  DesktopRoute(RouteKind.browser, 'github.com', id: name))),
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
      final f = await _data.download(a, dir, onProgress: (v) {
        PlatformBridge.instance.taskbarProgress(v);
        if (mounted) {
          setState(() => _status = '下载 ${(v * 100).toStringAsFixed(0)}%');
        }
      });
      PlatformBridge.instance.taskbarProgress(null);
      final ok = await PlatformBridge.instance.installWindowsPackage(f.path);
      if (mounted) {
        setState(() =>
            _status = ok ? '已拉起安装程序' : '已下载到 ${f.path}，请手动运行安装');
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
            return const Center(
                child: Text('未读到已装软件（注册表/快捷方式枚举为空或平台通道不可用）'));
          }
          return ListView(children: [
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
          ]);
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
                return Text(r.status == SelfUpdateStatus.noWindowsPackage
                    ? '没有 Windows 更新包（不会下载安卓包冒充）'
                    : '已是最新版 v$appVersion');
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
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(v.isEmpty
                  ? '内置浏览器不可用（WebView2 运行时缺失或图形捕获不支持）'
                  : 'WebView2 $v'),
              const SizedBox(height: 8),
              Text(url),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => PlatformBridge.instance.openUrl(url),
                child: const Text('在系统浏览器打开'),
              ),
            ]),
          );
        },
      );

  Widget _settingsPage() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          ListRow(
            title: const Text('翻译'),
            subtitle: const Text('AI 翻译'),
            trailing: const GlyphIcon(Glyphs.chevronForward),
          ),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _tabs.current.history.visit(
                const DesktopRoute(RouteKind.settingsSub, 'AI 翻译', id: 'ai'))),
            child: const ListRow(title: Text('AI 翻译设置')),
          ),
          ListRow(
            title: const Text('减少动效'),
            trailing: Switch(
              value: _reduceMotion,
              onChanged: (v) => setState(() => _reduceMotion = v),
            ),
          ),
        ],
      );

  Widget _statusBar() {
    final quota = _data.rateRemaining;
    return SizedBox(
      height: 28,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          Text('GitApps Windows · $_status'),
          const Spacer(),
          // 配额只在状态栏小字，不占列表顶部（截图修复）
          if (quota != null) Text('API 配额剩余 $quota'),
        ]),
      ),
    );
  }
}
