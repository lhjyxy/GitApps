// WebView2 真嵌入：组装 webview_flutter_windows 1.4.0
// （选型见 WINDOWS-WEBVIEW2-SELECTION.md，18 候选）。
// 图形捕获不支持（模拟机/远程桌面 0x8007041D）时自动
// 软件渲染参数重试一次；仍失败人话降级+系统浏览器，
// 不裸露原始异常。逐函数审阅旧 browser_windows.dart 后
// 按 rewrite 外壳重写，不搬旧外壳协议。
import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../engine/platform_bridge.dart';

class EmbeddedBrowser extends StatefulWidget {
  const EmbeddedBrowser({super.key, required this.url});
  final String url;
  @override
  State<EmbeddedBrowser> createState() => _EmbeddedBrowserState();
}

class _EmbeddedBrowserState extends State<EmbeddedBrowser> {
  final _controller = WebviewController();
  final _subs = <StreamSubscription<dynamic>>[];
  bool _ready = false;
  bool _failed = false;
  bool _retriedSoftware = false;
  bool _disposed = false;
  String _currentUrl = '';
  String _title = '';
  bool _canBack = false;
  bool _canForward = false;
  bool _loading = false;

  static Future<void>? _envInit;

  Future<void> _ensureEnv({bool software = false}) {
    if (software) {
      return WebviewController.initializeEnvironment(
        additionalArguments:
            '--disable-gpu --disable-gpu-compositing --use-angle=swiftshader',
      );
    }
    return _envInit ??= () async {
      try {
        final support = await PlatformBridge.instance.supportDir();
        await WebviewController.initializeEnvironment(
          userDataPath: support == null ? null : '$support\\WebView2',
        );
      } catch (_) {
        _envInit = null;
        rethrow;
      }
    }();
  }

  @override
  void initState() {
    super.initState();
    _currentUrl = widget.url;
    _start();
  }

  Future<void> _start() async {
    try {
      await _ensureEnv();
      _subscribe();
      await _controller.initialize();
      await _controller.setPopupWindowPolicy(
        WebviewPopupWindowPolicy.sameWindow,
      );
      await _controller.setDefaultContextMenusEnabled(true);
      await _controller.setDevToolsEnabled(false);
      await _controller.loadUrl(widget.url);
      if (!_disposed && mounted) setState(() => _ready = true);
    } catch (e) {
      final raw = '$e';
      final captureUnsupported =
          raw.contains('GraphicsCapture') ||
          raw.contains('unsupported_platform') ||
          raw.contains('0x8007041D');
      if (captureUnsupported && !_retriedSoftware) {
        _retriedSoftware = true;
        try {
          await _ensureEnv(software: true);
          await _controller.initialize();
          await _controller.loadUrl(widget.url);
          if (!_disposed && mounted) setState(() => _ready = true);
          return;
        } catch (_) {}
      }
      if (!_disposed && mounted) setState(() => _failed = true);
    }
  }

  void _subscribe() {
    _subs.add(_controller.url.listen((u) {
      if (mounted) setState(() => _currentUrl = u);
    }));
    _subs.add(_controller.title.listen((t) {
      if (mounted) setState(() => _title = t);
    }));
    _subs.add(_controller.historyChanged.listen((h) {
      if (mounted) {
        setState(() {
          _canBack = h.canGoBack;
          _canForward = h.canGoForward;
        });
      }
    }));
    _subs.add(_controller.loadingState.listen((s) {
      if (mounted) setState(() => _loading = s == LoadingState.loading);
    }));
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            _navBtn('←', _canBack ? () => _controller.goBack() : null),
            _navBtn('→', _canForward ? () => _controller.goForward() : null),
            _navBtn('↻', _ready ? () => _controller.reload() : null),
            Expanded(
              child: Text(
                _title.isEmpty ? _currentUrl : '$_title · $_currentUrl',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_loading) const Text('加载中…'),
          ],
        ),
        Expanded(
          child: _failed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('内置浏览器不可用（WebView2 运行时缺失或图形捕获不支持，软件渲染重试仍失败）'),
                      const SizedBox(height: 8),
                      Text(widget.url),
                      const SizedBox(height: 12),
                      GestureDetector(
                        onTap: () =>
                            PlatformBridge.instance.openUrl(widget.url),
                        child: const Text('在系统浏览器打开',
                            style: TextStyle(color: Color(0xFF007AFF))),
                      ),
                    ],
                  ),
                )
              : _ready
              ? Webview(_controller)
              : const Center(child: Text('内置浏览器启动中…')),
        ),
      ],
    );
  }

  Widget _navBtn(String label, VoidCallback? onTap) => GestureDetector(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.all(10),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 16,
          color: onTap == null ? const Color(0xFF999999) : null,
        ),
      ),
    ),
  );
}

/// 失败分类纯判定（测试友好）：图形捕获不支持可软件渲染重试。
bool isCaptureUnsupported(String raw) =>
    raw.contains('GraphicsCapture') ||
    raw.contains('unsupported_platform') ||
    raw.contains('0x8007041D');
