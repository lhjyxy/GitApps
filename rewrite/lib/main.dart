// GitApps Windows clean rewrite — desktop-first shell.
// 分层口径：底层引擎/数据/协议与安卓同源兼容共用（同名同义、
// bug 双向同步，见 SYNC-LEDGER.md）；上层 UI/操作/平台按
// Windows 重做（打开新界面+动画 UI 两报告逐项销账）。
import 'package:flutter/gestures.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'dart:async';
import 'dart:io';

import 'engine/github_data.dart';
import 'engine/self_update.dart';
import 'engine/motion.dart';
import 'engine/platform_bridge.dart';
import 'engine/open_interface_logic.dart';

/// 崩溃日志落盘：%APPDATA%\GitApps\crash.log（失败回退临时目录）。
/// 白屏教训（2027-01-02 模拟机实证）：main 未 ensureInitialized
/// 就 setMethodCallHandler，首帧前抛错、窗口全白无任何提示。
/// 此后任何首帧/运行期异常都必须可见（错误页）+可查（日志）。
void _logCrash(Object error, StackTrace? stack) {
  try {
    final base = Platform.environment['APPDATA'] ?? Directory.systemTemp.path;
    final dir = Directory('$base\\GitApps')..createSync(recursive: true);
    File('${dir.path}\\crash.log').writeAsStringSync(
        '[${DateTime.now().toIso8601String()}] $error\n$stack\n',
        mode: FileMode.append);
  } catch (_) {
    // 日志本身失败不再抛，避免掩盖原异常
  }
}

void main() {
  // 必须先于一切通道调用：setMethodCallHandler 依赖 ServicesBinding，
  // 未初始化直接抛 StateError 且 runApp 永不执行（白屏根因）。
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    _logCrash(details.exception, details.stack);
    FlutterError.presentError(details);
  };
  // 构建期异常显示可见错误页，不再白屏/白字白底
  ErrorWidget.builder = (details) => Material(
        color: const Color(0xFF1B1B1B),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'GitApps 界面出错\n${details.exception}\n'
              '日志：%APPDATA%\\GitApps\\crash.log',
              style: const TextStyle(color: Colors.white, fontSize: 14),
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
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        // 材质纯色近似 Mica：三主题统一，不一边黑一边白（报告§9）
        theme: ThemeData(useMaterial3: true, brightness: Brightness.light),
        darkTheme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        home: const DesktopShell(),
      );
}

const _sections = ['发现', '搜索', '应用库', '收藏', '下载', '设置', '关于'];
const _icons = [
  Icons.explore, Icons.search, Icons.apps, Icons.star,
  Icons.download, Icons.settings, Icons.info,
];

class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});
  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  final _tabs = DesktopTabs(const DesktopRoute(RouteKind.section, '发现', id: '0'));
  bool _railExpanded = true;
  bool _reduceMotion = false;
  String? _preview; // 宽窗主从：单击选中即换详情预览
  bool _flyoutOpen = false;
  final _data = GithubData();
  List<RepoItem> _repos = const [];
  String _status = '加载中…';
  final _searchCtl = TextEditingController();
  @override
  void initState() { super.initState(); _loadDiscover();
    PlatformBridge.instance.registerProtocol();
    PlatformBridge.instance.updateJumpList(_sections);
  }
  Future<void> _loadDiscover() async {
    try { final r = await _data.discover();
      if (mounted) setState(() { _repos = r; _status = '配额剩余 ${_data.rateRemaining ?? '未知'}'; });
    } catch (e) { if (mounted) setState(() => _status = '加载失败：$e'); }
  }
  Future<void> _doSearch() async {
    setState(() => _status = '搜索中…');
    try { final r = await _data.search(_searchCtl.text.trim());
      if (mounted) setState(() { _repos = r; _status = '${r.length} 个结果'; });
    } catch (e) { if (mounted) setState(() => _status = '搜索失败：$e'); }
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
    // ContentDialog：短决策、最多三按钮、默认安全项、Esc 取消、Smoke 压暗
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: const Text('确认后继续；Esc 取消。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('确认')),
        ],
      ),
    );
  }

  void _esc() {
    final action = escAction(
      flyoutOpen: _flyoutOpen,
      dialogOpen: false, // Dialog 由框架 Esc 关闭（逐层第一层）
      canBack: _tabs.current.history.canBack,
    );
    setState(() {
      switch (action) {
        case EscLayer.flyout:
          _flyoutOpen = false;
        case EscLayer.navigateBack:
          _tabs.current.history.back();
        case EscLayer.dialog:
        case EscLayer.none:
          break; // 不退应用
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final tier = windowTier(MediaQuery.sizeOf(context).width);
    final railExpanded = _railExpanded && tier != WindowTier.narrowRail;
    return CallbackShortcuts(
      bindings: {
        for (var i = 0; i < _sections.length; i++)
          SingleActivator(LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
              control: true): () => _goSection(i),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () => _goSection(1),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _goSection(1),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            setState(() => _railExpanded = !_railExpanded),
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () => _goSection(5),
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
        child: Scaffold(
          body: Row(children: [
            // 左 NavigationView：指示器连续（AnimatedContainer 位移）、
            // 折叠 200/100ms 图标不跳（报告§2）
            AnimatedContainer(
              duration: WinMotion.resolve(
                  railExpanded ? WinMotion.railOpen : WinMotion.railClose,
                  reduceMotion: _reduceMotion),
              curve: WinMotion.move,
              width: railExpanded ? 200 : 64,
              child: NavigationRail(
                selectedIndex: _section,
                onDestinationSelected: _goSection,
                extended: railExpanded,
                labelType: railExpanded
                    ? NavigationRailLabelType.none
                    : NavigationRailLabelType.none,
                destinations: [
                  for (var i = 0; i < _sections.length; i++)
                    NavigationRailDestination(
                        icon: Icon(_icons[i]), label: Text(_sections[i])),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: Column(children: [
                _tabStrip(),
                _commandBar(),
                Expanded(child: _body(tier)),
                _statusBar(),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _tabStrip() => SizedBox(
        height: 36,
        child: Row(children: [
          for (var i = 0; i < _tabs.tabs.length; i++)
            InkWell(
              onTap: () => setState(() => _tabs.active = i),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: i == _tabs.active
                    ? Theme.of(context).colorScheme.surfaceContainerHighest
                    : null,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(_tabs.tabs[i].title),
                  if (_tabs.tabs.length > 1)
                    InkWell(
                      onTap: () => setState(() => _tabs.close(i)),
                      child: const Icon(Icons.close, size: 14),
                    ),
                ]),
              ),
            ),
          IconButton(
            icon: const Icon(Icons.add, size: 18),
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
        // 返回无历史禁用不隐藏防布局跳；前进同理
        IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: _tabs.current.history.canBack
              ? () => setState(() => _tabs.current.history.back())
              : null,
        ),
        IconButton(
          icon: const Icon(Icons.arrow_forward),
          onPressed: _tabs.current.history.canForward
              ? () => setState(() => _tabs.current.history.forward())
              : null,
        ),
        // 面包屑：可点回任意层
        for (var i = 0; i < crumbs.length; i++) ...[
          if (i > 0) const Icon(Icons.chevron_right, size: 16),
          TextButton(
            onPressed: () =>
                setState(() => _tabs.current.history.jumpToBreadcrumb(i)),
            child: Text(crumbs[i].title),
          ),
        ],
        const Spacer(),
        // Flyout 锚定触发处、点外/Esc 关闭；删底部抽屉
        MenuAnchor(
          onOpen: () => _flyoutOpen = true,
          onClose: () => _flyoutOpen = false,
          menuChildren: [
            MenuItemButton(
                onPressed: () => _confirmDialog('安装确认'),
                child: const Text('安装确认 (ContentDialog)')),
            MenuItemButton(
                onPressed: () => setState(() => _reduceMotion = !_reduceMotion),
                child: Text('减少动效：${_reduceMotion ? '开' : '关'}')),
          ],
          builder: (ctx, controller, _) => IconButton(
            icon: const Icon(Icons.more_horiz),
            tooltip: '更多 (Flyout)',
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
          ),
        ),
      ]),
    );
  }

  Widget _body(WindowTier tier) {
    // 转场分工：切页 Page refresh 淡入上滑；详情 Drill（报告§3）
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
          position: anim.drive(Tween(begin: const Offset(0, 0.03), end: Offset.zero)),
          child: child,
        ),
      ),
      child: KeyedSubtree(key: ValueKey('${_tabs.current.id}-${_route.kind}-${_route.id}'), child: page),
    );
  }

  Widget _sectionPage(WindowTier tier) {
    if (_section == 5) return _settingsPage();
    if (_section == 2) return _libraryPage();
    if (_section == 6) return _aboutPage();
    final list = ListView(
      children: [
        if (_section == 1)
          Padding(padding: const EdgeInsets.all(12), child: TextField(
            controller: _searchCtl, autofocus: true,
            decoration: const InputDecoration(hintText: '搜索 GitHub 软件，回车搜索'),
            onSubmitted: (_) => _doSearch())),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(_status)),
        // 骨架先显：首帧即有侧栏+骨架行，数据后到只填入不跳版；
        // 加载阻塞/失败时用户能分清「在加载」与「白屏死了」
        if (_repos.isEmpty && _status.startsWith('加载'))
          for (var i = 0; i < 6; i++)
            const ListTile(
              leading: SizedBox(
                  width: 40, height: 40,
                  child: ColoredBox(color: Color(0x22000000))),
              title: SizedBox(
                  height: 14, child: ColoredBox(color: Color(0x22000000))),
              subtitle: SizedBox(
                  height: 12, child: ColoredBox(color: Color(0x14000000))),
            ),
        for (final repo in _repos) ...[ Builder(builder: (_) { final name = repo.fullName; return
          Listener(
            // 中键新标签不切走；Ctrl+单击同理（onTap 内判）
            onPointerDown: (e) {
              if (e.buttons == kMiddleMouseButton) {
                _openDetail(name, newTab: true, background: true);
              }
            },
            child: ListTile(
              title: Text(name), subtitle: Text('${repo.description}\n★${repo.stars} ${repo.language}', maxLines: 2),
              selected: _preview == name,
              // 单击选中预览（宽窗主从跟随）；双击/Enter 全页详情
              onTap: () {
                if (HardwareKeyboard.instance.isControlPressed) {
                  _openDetail(name, newTab: true, background: true);
                } else if (tier == WindowTier.wideSplit) {
                  setState(() => _preview = name);
                } else {
                  _openDetail(name);
                }
              },
              onLongPress: null, // 长按主路径删（安卓残留）
              trailing: MenuAnchor(
                menuChildren: [
                  MenuItemButton(
                      onPressed: () => _openDetail(name, newTab: true),
                      child: const Text('在新标签打开')),
                  MenuItemButton(
                      onPressed: () => _openDetail(name, newTab: true),
                      child: const Text('在新窗口打开（单实例转发）')),
                  MenuItemButton(
                      onPressed: () =>
                          Clipboard.setData(ClipboardData(text: name)),
                      child: const Text('复制链接')),
                ],
                builder: (ctx, controller, _) => IconButton(
                  icon: const Icon(Icons.more_vert),
                  onPressed: () =>
                      controller.isOpen ? controller.close() : controller.open(),
                ),
              ),
            ),
          ); }),
        ],
      ],
    );
    // 双击进详情：GestureDetector 包列表项区（宽窗）
    final master = GestureDetector(
      onDoubleTap: () {
        if (_preview != null) _openDetail(_preview!);
      },
      child: list,
    );
    if (tier != WindowTier.wideSplit) return master;
    return Row(children: [
      Expanded(flex: 2, child: master),
      const VerticalDivider(width: 1),
      Expanded(
        flex: 3,
        child: _preview == null
            ? const Center(child: Text('单击选中预览，双击打开详情'))
            : _detailPage(_preview!),
      ),
    ]);
  }

  Widget _detailPage(String name) => FutureBuilder(
        future: _data.releaseAssets(name),
        builder: (ctx, snap) => ListView(padding: const EdgeInsets.all(12), children: [
          Text(name, style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          if (snap.connectionState != ConnectionState.done)
            const LinearProgressIndicator()
          else if (snap.hasError)
            Text('获取发行版失败：${snap.error}')
          else if ((snap.data ?? const []).isEmpty)
            const Text('该软件最新发行版没有 Windows 包（不会拿安卓包冒充）')
          else
            for (final a in snap.data!)
              ListTile(title: Text(a.name),
                subtitle: Text('${(a.size / 1048576).toStringAsFixed(1)} MB'),
                trailing: FilledButton(
                  onPressed: () => _downloadAsset(a),
                  child: const Text('下载安装'))),
          TextButton(
            onPressed: () => setState(() => _tabs.current.history.visit(
                DesktopRoute(RouteKind.browser, 'github.com', id: name))),
            child: const Text('在内置浏览器打开')),
        ]),
      );

  Future<void> _downloadAsset(dynamic a) async {
    setState(() => _status = '下载 ${a.name}…');
    try {
      final dirPath = await PlatformBridge.instance.downloadDir();
      final dir = Directory(dirPath ?? Directory.systemTemp.path);
      final f = await _data.download(a, dir, onProgress: (v) {
        PlatformBridge.instance.taskbarProgress(v);
        if (mounted) setState(() => _status = '下载 ${(v * 100).toStringAsFixed(0)}%');
      });
      PlatformBridge.instance.taskbarProgress(null);
      final ok = await PlatformBridge.instance.installWindowsPackage(f.path);
      if (mounted) setState(() => _status = ok ? '已拉起安装程序' : '已下载到 ${f.path}，请手动运行安装');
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
            return const Center(child: CircularProgressIndicator());
          }
          if (apps.isEmpty) {
            return const Center(child: Text('未读到已装软件（注册表/快捷方式枚举为空或平台通道不可用）'));
          }
          return ListView(children: [
            for (final a in apps)
              ListTile(title: Text(a.label),
                subtitle: Text('${a.versionName} · ${a.installerKind}'),
                trailing: TextButton(
                  onPressed: () => PlatformBridge.instance.uninstallWindowsApp(a.packageName),
                  child: const Text('卸载'))),
          ]);
        },
      );

  Widget _aboutPage() => ListView(padding: const EdgeInsets.all(12), children: [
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
            return ListTile(title: Text('有新版 v${r.version}：${r.asset!.name}'),
              trailing: FilledButton(onPressed: () => _downloadAsset(r.asset!),
                  child: const Text('下载更新')));
          },
        ),
      ]);

  Widget _browserPage(String repo) => FutureBuilder(
        future: PlatformBridge.instance.webViewVersion(),
        builder: (ctx, snap) {
          final v = snap.data ?? '';
          final url = 'https://github.com/$repo';
          // WebView2 降级：运行时缺失/图形捕获不支持时人话明示
          // + 一键系统浏览器，不裸露原始异常（截图 0x8007041D 教训）
          return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(v.isEmpty
                ? '内置浏览器不可用（WebView2 运行时缺失或图形捕获不支持）'
                : 'WebView2 $v'),
            const SizedBox(height: 8),
            Text(url),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => PlatformBridge.instance.openUrl(url),
              child: const Text('在系统浏览器打开')),
          ]));
        },
      );

  Widget _settingsPage() => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // Expander 推开式展开（报告§5），设置同窗左导航二级+面包屑
          ExpansionTile(
            title: const Text('翻译'),
            children: [
              ListTile(
                title: const Text('AI 翻译'),
                onTap: () => setState(() => _tabs.current.history.visit(
                    const DesktopRoute(RouteKind.settingsSub, 'AI 翻译', id: 'ai'))),
              ),
            ],
          ),
          SwitchListTile(
            title: const Text('减少动效（应用内，系统开关平台批接入）'),
            value: _reduceMotion,
            onChanged: (v) => setState(() => _reduceMotion = v),
          ),
        ],
      );

  Widget _statusBar() => const SizedBox(
        height: 28,
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Text('GitApps Windows · 下载进度在此显示，不每任务弹窗'),
          ),
        ),
      );
}
