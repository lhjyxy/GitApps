// GitApps Windows clean rewrite — desktop-first shell.
// Layers: app (shell/nav) / ui (pages) / platform (Win32 bridge)
// / engine (pure logic reused from reference implementation).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'engine/desktop_logic.dart';

void main() => runApp(const GitAppsWindowsApp());

class GitAppsWindowsApp extends StatelessWidget {
  const GitAppsWindowsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true, brightness: Brightness.light),
      darkTheme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
      home: const DesktopShell(),
    );
  }
}

/// Desktop shell: fixed left sidebar, command bar, status bar,
/// Alt+Left/Right history, Ctrl+1..6 / Ctrl+K / Ctrl+, shortcuts.
/// Pages are filled batch by batch per FEATURE-MATRIX.md;
/// no Android tab bar / swipe / long-press primary paths.
class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  static const _titles = ['发现', '搜索', '应用库', '收藏', '设置', '关于'];
  static const _icons = [
    Icons.explore,
    Icons.search,
    Icons.apps,
    Icons.star,
    Icons.settings,
    Icons.info,
  ];
  int _tab = 0;
  bool _railExpanded = true;
  final _history = DesktopNavHistory(0);

  void _go(int tab) {
    if (tab == _tab) return;
    _history.visit(tab);
    setState(() => _tab = tab);
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        for (var i = 0; i < _titles.length; i++)
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            control: true,
          ): () => _go(i),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            _go(1),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            _go(1),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            setState(() => _railExpanded = !_railExpanded),
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () =>
            _go(4),
        const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () {
          final t = _history.back();
          if (t != null) setState(() => _tab = t);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () {
          final t = _history.forward();
          if (t != null) setState(() => _tab = t);
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            children: [
              NavigationRail(
                selectedIndex: _tab,
                onDestinationSelected: _go,
                labelType: _railExpanded
                    ? NavigationRailLabelType.all
                    : NavigationRailLabelType.none,
                extended: _railExpanded,
                destinations: [
                  for (var i = 0; i < _titles.length; i++)
                    NavigationRailDestination(
                      icon: Icon(_icons[i]),
                      label: Text(_titles[i]),
                    ),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Column(
                  children: [
                    AppBar(
                      title: Text(_titles[_tab]),
                      leading: IconButton(
                        icon: const Icon(Icons.arrow_back),
                        onPressed: _history.canBack
                            ? () => setState(() => _tab = _history.back()!)
                            : null,
                      ),
                      actions: [
                        IconButton(
                          icon: const Icon(Icons.arrow_forward),
                          onPressed: _history.canForward
                              ? () =>
                                    setState(() => _tab = _history.forward()!)
                              : null,
                        ),
                      ],
                    ),
                    Expanded(child: Center(child: Text(_titles[_tab]))),
                    const SizedBox(
                      height: 28,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text('GitApps Windows'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
