// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置浏览器：内核为系统 WebView（原生平台视图自研封装，离线无
/// webview 插件），导航逻辑沿 UI1 思路，界面为 UI2 组件
/// （液态玻璃返回/顶栏/地址胶囊/进度条）。下载链接拦截走下载引擎。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/models.dart';
import '../engine/platform.dart';
import '../engine/state.dart';
import 'bar.dart';
import 'common.dart';
import 'glyphs.dart';

/// 打开网页：优先软件自带浏览器内核；设置关掉则弹系统浏览器
/// 选择器（默认选择，可选手机上任意浏览器）。
void openWeb(
  BuildContext context,
  AppState state,
  String url, {
  String title = '',
}) {
  if (url.isEmpty) return;
  if (!state.settings.useBuiltInBrowser) {
    PlatformBridge.instance.openUrlChooser(url);
    return;
  }
  // 应用内打开先弹半屏（约 55%），上滑拖到近全屏（97%），
  // 下滑关闭；用 prism_ui 吸附式 sheet 的 detents 真接法，
  // 顶栏拖拽把手由 PrismScaffold 在 sheet 内自动提供。
  showSheet<void>(
    context: context,
    props: const SheetProps(detents: [0.55, 0.97]),
    builder: (_) => BrowserPage(state: state, url: url, title: title),
  );
}

class BrowserPage extends StatefulWidget {
  const BrowserPage({
    super.key,
    required this.state,
    required this.url,
    this.title = '',
  });

  final AppState state;
  final String url;
  final String title;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  MethodChannel? _channel;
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
  int _findActive = 0;
  int _findTotal = 0;

  @override
  void initState() {
    super.initState();
    _url = widget.url;
    _title = widget.title;
  }

  @override
  void dispose() {
    // 注销原生回调，防 handler 泄漏与已销毁页面被回调。
    _channel?.setMethodCallHandler(null);
    _progress.dispose();
    super.dispose();
  }

  void _onCreated(int id) {
    final channel = MethodChannel('com.lhjyxy99.gitapps/webview/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted) return null;
      switch (call.method) {
        case 'progress':
          _progress.value = (call.arguments as num?)?.toInt() ?? 0;
        case 'page':
          final args = (call.arguments as Map?) ?? const {};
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
            _url = url;
            if (t.isNotEmpty) _title = t;
            _canBack = canBack;
            _canForward = canForward;
          });
        case 'findResult':
          final args = (call.arguments as Map?) ?? const {};
          final active = (args['active'] as num?)?.toInt() ?? 0;
          final total = (args['total'] as num?)?.toInt() ?? 0;
          if (active != _findActive || total != _findTotal) {
            setState(() {
              _findActive = active;
              _findTotal = total;
            });
          }
        case 'download':
          _interceptDownload('${call.arguments}');
        case 'external':
          _openExternal('${call.arguments}');
      }
      return null;
    });
  }

  /// 外链 scheme 白名单：只放行 http/https/mailto/tel/sms，
  /// file/content/intent/javascript/data/blob 等一律拦截不外跳。
  void _openExternal(String url) {
    final scheme = Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
    if (!const {'http', 'https', 'mailto', 'tel', 'sms'}.contains(scheme)) {
      if (mounted) showBanner(context, '已拦截不安全的外链：$scheme', error: true);
      return;
    }
    PlatformBridge.instance.openUrl(url);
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
        showBanner(context, '已拦截不安全的下载链接：$scheme', error: true);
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
    _downloadPromptOpen = true;
    bool? confirmed;
    try {
      confirmed = await showConfirmDialog(
        context,
        title: '下载文件？',
        body:
            '文件名：${asset.name}\n来源：$source\n'
            '${asset.isApk ? '这是安装包：只下载不自动安装，下载后由你手动确认安装。' : '文件只下载保存，不自动打开。'}',
        confirmLabel: '下载',
      );
    } finally {
      _downloadPromptOpen = false;
    }
    if (confirmed != true || !mounted) return;
    try {
      final path = await widget.state.downloadAsset(
        asset,
        autoInstall: false,
        installMethod: 'downloadOnly',
      );
      if (!mounted) return;
      if (!asset.isApk) {
        showBanner(context, '下载完成：${asset.name}，已保存到下载目录');
        return;
      }
      final install = await showConfirmDialog(
        context,
        title: '下载完成',
        body: '${asset.name} 已下载。浏览器来源不自动安装，现在手动安装吗？',
        confirmLabel: '手动安装',
        cancelLabel: '稍后',
      );
      if (install == true && mounted) {
        final ok = await PlatformBridge.instance.installApk(path);
        if (!ok && mounted) {
          showBanner(context, '拉起系统安装失败，包已保留在下载目录', error: true);
        }
      }
    } catch (e) {
      if (mounted) showBanner(context, '下载失败：$e', error: true);
    }
  }

  Future<void> _editAddress() async {
    final text = await showAppInputDialog(
      context,
      title: '输入网址',
      value: _url,
      keyboardType: TextInputType.url,
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    var url = text.trim();
    if (!url.contains('://')) url = 'https://$url';
    _channel?.invokeMethod('load', url);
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
              tooltip: '关闭',
            ),
            title: const Text('更多'),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: '页面',
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.compass, size: 20),
                  title: Text(_desktop ? '切换到手机版' : '访问电脑版'),
                  subtitle: Text(_desktop ? '当前：电脑版' : '当前：手机版'),
                  trailing: SelectionCheck(visible: _desktop),
                  onPressed: () => Navigator.of(sheetContext).pop('desktop'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.refresh, size: 20),
                  title: const Text('刷新'),
                  onPressed: () => Navigator.of(sheetContext).pop('reload'),
                ),
                if (_canForward)
                  DecorationListItem(
                    leading: const GlyphIcon(Glyphs.chevronForward, size: 20),
                    title: const Text('前进'),
                    onPressed: () => Navigator.of(sheetContext).pop('forward'),
                  ),
                if (_progress.value > 0 && _progress.value < 100)
                  DecorationListItem(
                    leading: const GlyphIcon(AppGlyphs.pause, size: 20),
                    title: const Text('停止加载'),
                    onPressed: () => Navigator.of(sheetContext).pop('stop'),
                  ),
              ],
            ),
            generateSection(
              title: '链接',
              footer: _url,
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.link, size: 20),
                  title: const Text('复制链接'),
                  onPressed: () => Navigator.of(sheetContext).pop('copy'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.share, size: 20),
                  title: const Text('分享链接'),
                  onPressed: () => Navigator.of(sheetContext).pop('share'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.external, size: 20),
                  title: const Text('在浏览器中打开'),
                  subtitle: const Text('选择手机上的浏览器'),
                  onPressed: () => Navigator.of(sheetContext).pop('chooser'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.settings, size: 20),
                  title: const Text('输入网址'),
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
        setState(() => _desktop = !_desktop);
        await _channel?.invokeMethod('setDesktopMode', _desktop);
        if (mounted) {
          showBanner(context, _desktop ? '已切换电脑版' : '已切换手机版');
        }
      case 'reload':
        _channel?.invokeMethod('reload');
      case 'forward':
        _channel?.invokeMethod('forward');
      case 'stop':
        _channel?.invokeMethod('stop');
      case 'copy':
        await Clipboard.setData(ClipboardData(text: _url));
        if (mounted) showBanner(context, '链接已复制');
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
    final text = await showAppInputDialog(context, title: '查找页内文字');
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() {
      _finding = true;
      _findActive = 0;
      _findTotal = 0;
    });
    await _channel?.invokeMethod('find', text.trim());
  }

  void _closeFind() {
    _channel?.invokeMethod('clearFind');
    setState(() => _finding = false);
  }

  Future<void> _setTextZoom(int zoom) async {
    final applied = await _channel?.invokeMethod<int>('setTextZoom', zoom);
    if (!mounted) return;
    setState(() => _textZoom = applied ?? zoom);
    showBanner(context, '文字大小 $_textZoom%');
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
              tooltip: '关闭',
            ),
            title: const Text('页面工具'),
            centerTitle: true,
          ),
        ),
        body: SectionsView(
          children: [
            generateSection(
              title: '页内工具',
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(Glyphs.search, size: 20),
                  title: const Text('查找页内文字'),
                  onPressed: () => Navigator.of(sheetContext).pop('find'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.plus, size: 20),
                  title: const Text('放大文字'),
                  subtitle: Text('当前 $_textZoom%'),
                  onPressed: () => Navigator.of(sheetContext).pop('zoomIn'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.arrowUp, size: 20),
                  title: const Text('缩小文字'),
                  subtitle: Text('当前 $_textZoom%'),
                  onPressed: () => Navigator.of(sheetContext).pop('zoomOut'),
                ),
                if (_textZoom != 100)
                  DecorationListItem(
                    leading: const GlyphIcon(AppGlyphs.refresh, size: 20),
                    title: const Text('恢复默认文字大小'),
                    onPressed: () =>
                        Navigator.of(sheetContext).pop('zoomReset'),
                  ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.file, size: 20),
                  title: const Text('无图模式'),
                  subtitle: Text(_blockImages ? '已开启，省流量' : '关闭'),
                  trailing: SelectionCheck(visible: _blockImages),
                  onPressed: () => Navigator.of(sheetContext).pop('images'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.arrowUp, size: 20),
                  title: const Text('回到顶部'),
                  onPressed: () => Navigator.of(sheetContext).pop('top'),
                ),
              ],
            ),
            generateSection(
              title: '浏览数据',
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.trash, size: 20),
                  title: const Text('清除缓存'),
                  onPressed: () => Navigator.of(sheetContext).pop('cache'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.trash, size: 20),
                  title: const Text('清除 Cookie'),
                  subtitle: const Text('网页登录状态会失效'),
                  onPressed: () => Navigator.of(sheetContext).pop('cookies'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.log, size: 20),
                  title: const Text('清除历史记录'),
                  onPressed: () => Navigator.of(sheetContext).pop('history'),
                ),
              ],
            ),
            generateSection(
              title: '本页',
              footer: _url,
              items: [
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.info, size: 20),
                  title: const Text('页面信息'),
                  subtitle: Text(
                    _title.isEmpty ? _url : _title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () => Navigator.of(sheetContext).pop('info'),
                ),
                DecorationListItem(
                  leading: const GlyphIcon(AppGlyphs.link, size: 20),
                  title: const Text('复制页面标题'),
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
      case 'find':
        _findInPage();
      case 'zoomIn':
        _setTextZoom((_textZoom + 10).clamp(50, 300));
      case 'zoomOut':
        _setTextZoom((_textZoom - 10).clamp(50, 300));
      case 'zoomReset':
        _setTextZoom(100);
      case 'images':
        setState(() => _blockImages = !_blockImages);
        await _channel?.invokeMethod('setBlockImages', _blockImages);
        if (mounted) {
          showBanner(context, _blockImages ? '无图模式已开启' : '无图模式已关闭');
        }
      case 'top':
        _channel?.invokeMethod('scrollTop');
      case 'cache':
        await _channel?.invokeMethod('clearCache');
        if (mounted) showBanner(context, '缓存已清除');
      case 'cookies':
        await _channel?.invokeMethod('clearCookies');
        if (mounted) showBanner(context, 'Cookie 已清除');
      case 'history':
        await _channel?.invokeMethod('clearHistory');
        if (mounted) showBanner(context, '历史记录已清除');
      case 'copyTitle':
        await Clipboard.setData(
          ClipboardData(text: _title.isEmpty ? _url : _title),
        );
        if (mounted) showBanner(context, '标题已复制');
      case 'info':
        showBanner(
          context,
          '${Uri.tryParse(_url)?.host ?? _url}'
          '${_desktop ? ' · 电脑版' : ' · 手机版'} · 文字 $_textZoom%',
        );
    }
  }

  /// 底部液态玻璃工具栏：后退/前进/刷新（加载中变停止）/查找/菜单。
  /// 不可用按钮置灰；菜单开底部二级菜单（页面工具）。
  Widget _bottomBar(BuildContext context) {
    final scheme = context.colorScheme;
    Widget btn(Glyph glyph, String tooltip, VoidCallback? onPressed) {
      return IconButton(
        onPressed: onPressed,
        icon: GlyphIcon(
          glyph,
          color: onPressed == null ? scheme.onSurfaceVariant : null,
        ),
        tooltip: tooltip,
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: _progress,
      builder: (context, progress, _) {
        final loading = progress > 0 && progress < 100;
        return LiquidGlass(
          style: LiquidGlassStyle.regular(scheme),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                btn(
                  Glyphs.chevronBack,
                  '后退',
                  _canBack ? () => _channel?.invokeMethod('back') : null,
                ),
                btn(
                  Glyphs.chevronForward,
                  '前进',
                  _canForward ? () => _channel?.invokeMethod('forward') : null,
                ),
                btn(
                  loading ? AppGlyphs.pause : AppGlyphs.refresh,
                  loading ? '停止加载' : '刷新',
                  () => _channel?.invokeMethod(loading ? 'stop' : 'reload'),
                ),
                btn(Glyphs.search, '查找页内文字', _findInPage),
                btn(Glyphs.more, '页面工具', _showBottomMenu),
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
    return LiquidGlass(
      style: LiquidGlassStyle.regular(scheme),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                _findTotal == 0 ? '无匹配' : '${_findActive + 1}/$_findTotal',
                style: TextStyle(fontSize: 14, color: scheme.onSurface),
              ),
            ),
            IconButton(
              onPressed: _findTotal == 0
                  ? null
                  : () => _channel?.invokeMethod('findNext', false),
              icon: const GlyphIcon(AppGlyphs.arrowUp),
              tooltip: '上一个',
            ),
            IconButton(
              onPressed: _findTotal == 0
                  ? null
                  : () => _channel?.invokeMethod('findNext', true),
              icon: const GlyphIcon(Glyphs.chevronDown),
              tooltip: '下一个',
            ),
            IconButton(
              onPressed: _closeFind,
              icon: const GlyphIcon(Glyphs.close),
              tooltip: '关闭查找',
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
        if (!didPop) _channel?.invokeMethod('back');
      },
      child: PrismScaffold(
        bar: prismBar(
          context,
          AppBar(
            leading: GlassBackButton(
              onPressed: () {
                if (_canBack) {
                  _channel?.invokeMethod('back');
                } else {
                  Navigator.of(context).maybePop();
                }
              },
            ),
            title: Text(
              _title.isEmpty ? host : _title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            // 顶栏两个按钮：左边返回（leading），右边在浏览器中
            // 打开——弹系统浏览器选择器，可选手机上任意浏览器。
            actions: [
              IconButton(
                onPressed: _showMore,
                icon: const GlyphIcon(Glyphs.more),
                tooltip: '更多',
              ),
              IconButton(
                onPressed: () => PlatformBridge.instance.openUrlChooser(_url),
                icon: const GlyphIcon(AppGlyphs.external),
                tooltip: '在浏览器中打开',
              ),
            ],
          ),
        ),
        body: Column(
          children: [
            SizedBox(height: context.contentTopPadding),
            // 地址胶囊：点按用统一输入弹窗改网址。
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: '地址栏，点按输入网址，当前 $_url',
                      onTap: _editAddress,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _editAddress,
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          decoration: BoxDecoration(
                            color: context.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                    child: AndroidView(
                      viewType: 'com.lhjyxy99.gitapps/webview',
                      creationParams: {'url': widget.url},
                      creationParamsCodec: const StandardMessageCodec(),
                      onPlatformViewCreated: _onCreated,
                    ),
                  ),
                  // 底部液态玻璃工具栏（悬浮），查找条在其上方。
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 12 + MediaQuery.paddingOf(context).bottom,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_finding) ...[
                          _findBar(context),
                          const SizedBox(height: 8),
                        ],
                        _bottomBar(context),
                      ],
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
