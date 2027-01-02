// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 内置浏览器适配层：把 webview_flutter_windows
/// （WebView2 离屏合成 Texture，维护 fork，BSD-3）接到
/// browser.dart 既有的通道协议上——方法名与事件名与安卓
/// WebViewPlatformView 一致，外壳（地址胶囊/工具栏/翻译/
/// 看门狗/下载确认）零分叉。选型证据见
/// WINDOWS-WEBVIEW2-SELECTION.md。
///
/// 与安卓的已知差异（如实记录，不冒充等价）：
/// - 无加载百分比：loadingState 只有 loading/completed，
///   progress 事件映射 10/100，进度条不假装精确。
/// - 下载无法取消：插件 DownloadStarting 只回报不拦截，
///   点击触发的下载链接先经页内脚本拦截走应用内确认；
///   脚本主动触发的下载仍落系统下载目录并回报提示。
/// - 无图模式是页内隐藏图片（不省流量，图片照常下载）。
/// - 页内查找计数按正文文本估算（隐藏文本不计）。
/// - 清除历史无对应 API：清缓存+Cookie 并如实回报失败，
///   不假装已清（见 invoke 的 clearHistory）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../engine/accelerator.dart';
import '../engine/platform.dart';

/// 事件回调：(method, arguments) 与安卓通道同名同形
/// （progress/page/pageStarted/pageFinished/loadError/
/// findResult/download/external），外加 Windows 独有的
/// downloadStarted（系统下载目录已开始，无法拦截）。
typedef WindowsWebEvent = void Function(String method, Object? arguments);

class WindowsWebview {
  WindowsWebview({
    required this.initialUrl,
    required this.onEvent,
    required this.onReadyChanged,
  });

  final String initialUrl;
  final WindowsWebEvent onEvent;

  /// isReady/failed 变化时回调，外壳据此重建（占位↔网页）。
  final VoidCallback onReadyChanged;

  final WebviewController controller = WebviewController();

  bool isReady = false;
  bool failed = false;

  /// 初始化失败原因（Runtime 缺失等），占位页如实显示。
  String failure = '';

  final List<StreamSubscription<dynamic>> _subs = [];
  String _url = '';
  String _title = '';
  bool _canBack = false;
  bool _canForward = false;
  bool _disposed = false;
  bool _retriedSoftwareRender = false;

  String _findQuery = '';
  int _findActive = 0;
  bool _blockImages = false;
  ScriptID? _blockImagesScript;

  // 环境（userDataPath）全进程共享且引用计数：最后一个
  // controller 释放后环境被回收，下次打开必须重新配置，
  // 否则 profile 换到默认目录、登录 Cookie 像丢了一样。
  static Future<void>? _envInit;
  static int _live = 0;

  Future<void> _ensureEnvironment() {
    return _envInit ??= () async {
      try {
        final support = await PlatformBridge.instance.supportDir();
        await WebviewController.initializeEnvironment(
          userDataPath: support == null ? null : '$support\\WebView2',
        );
      } catch (_) {
        // 失败不缓存：装好 Runtime 后重开浏览器可重试，
        // 不被一次失败毒化整个进程。
        _envInit = null;
        rethrow;
      }
    }();
  }

  Future<void> start() async {
    _live++;
    try {
      await _ensureEnvironment();
      _subscribe();
      await controller.initialize();
      // 弹窗同窗打开（target=_blank 不丢页）；右键菜单用
      // WebView2 原生（复制/另存为等桌面习惯）；DevTools
      // 用户入口关（与安卓无此入口一致，非安全边界）。
      await controller.setPopupWindowPolicy(
        WebviewPopupWindowPolicy.sameWindow,
      );
      await controller.setDefaultContextMenusEnabled(true);
      await controller.setDevToolsEnabled(false);
      await controller.addScriptToExecuteOnDocumentCreated(_clickGuardJs);
      final target =
          Accelerator.instance.credentialDirectUrl(initialUrl) ?? initialUrl;
      _url = target;
      await controller.loadUrl(target);
      if (_disposed) return;
      isReady = true;
      onReadyChanged();
    } catch (e) {
      if (_disposed) return;
      final raw = '$e';
      final captureUnsupported =
          raw.contains('GraphicsCapture') ||
          raw.contains('unsupported_platform') ||
          raw.contains('0x8007041D');
      // 图形捕获不支持（模拟机/远程桌面常见）：降级软件渲染
      // 参数重试一次；仍失败人话明示，不裸露原始异常。
      if (captureUnsupported && !_retriedSoftwareRender) {
        _retriedSoftwareRender = true;
        try {
          await WebviewController.initializeEnvironment(
            additionalArguments:
                '--disable-gpu --disable-gpu-compositing --use-angle=swiftshader',
          );
          await controller.initialize();
          await controller.loadUrl(initialUrl);
          if (_disposed) return;
          isReady = true;
          onReadyChanged();
          return;
        } catch (_) {
          // 落入下方人话失败。
        }
      }
      failed = true;
      failure = captureUnsupported
          ? '当前设备/模拟机不支持图形捕获，内置浏览器无法渲染（已尝试软件渲染降级）'
          : 'WebView2 启动失败（可能缺少 WebView2 Runtime）';
      onReadyChanged();
    }
  }

  void _subscribe() {
    _subs.add(
      controller.url.listen((url) {
        // 镜像域名下凭据路径改回官方直连（与安卓原生拦截
        // 同口径 P1-3）：页内相对跳转到 /login 等不进镜像。
        final direct = Accelerator.instance.credentialDirectUrl(url);
        if (direct != null && direct != url) {
          controller.loadUrl(direct);
          return;
        }
        _url = url;
        _emitPage();
      }),
    );
    _subs.add(
      controller.title.listen((title) {
        _title = title;
        _emitPage();
      }),
    );
    _subs.add(
      controller.historyChanged.listen((h) {
        _canBack = h.canGoBack;
        _canForward = h.canGoForward;
        _emitPage();
      }),
    );
    _subs.add(
      controller.loadingState.listen((state) {
        switch (state) {
          case LoadingState.loading:
            onEvent('pageStarted', null);
            onEvent('progress', 10);
          case LoadingState.navigationCompleted:
            onEvent('progress', 100);
            onEvent('pageFinished', null);
            _emitPage();
          case LoadingState.none:
            break;
        }
      }),
    );
    _subs.add(controller.onLoadError.listen((_) => onEvent('loadError', null)));
    _subs.add(
      controller.onDownloadEvent.listen((e) {
        // 插件不提供取消：下载已在系统下载目录开始。只在
        // 开始时回报一次给外壳提示，不走应用内确认（那会
        // 变成同一文件下两遍）。点击触发的下载已被页内
        // 脚本拦截，不会走到这里。
        if (e.kind == WebviewDownloadEventKind.downloadStarted) {
          onEvent('downloadStarted', {'url': e.url, 'path': e.resultFilePath});
        }
      }),
    );
    _subs.add(
      controller.webMessage.listen((message) {
        if (message is Map) {
          final download = message['gitappsDownload'];
          if (download is String && download.isNotEmpty) {
            onEvent('download', download);
            return;
          }
          final external = message['gitappsExternal'];
          if (external is String && external.isNotEmpty) {
            onEvent('external', external);
          }
        }
      }),
    );
  }

  void _emitPage() {
    onEvent('page', {
      'url': _url,
      'title': _title,
      'canBack': _canBack,
      'canForward': _canForward,
    });
  }

  /// 页内点击守卫（每页注入）：下载链接与非 http(s) 外链
  /// 先拦下回报 Dart，走既有下载确认/外链白名单；普通
  /// 导航不碰。脚本主动 location 跳转拦不住，见文件头。
  static const _clickGuardJs = r'''
(function(){
  if(window.__gitappsClickGuard)return;
  window.__gitappsClickGuard=true;
  var ext=/\.(exe|msi|msix|appx|zip|7z|rar|apk|dmg|pkg|deb|rpm|appimage|tar|tgz|gz|xz|bz2|iso)(\?|#|$)/i;
  document.addEventListener('click',function(ev){
    var a=ev.target&&ev.target.closest?ev.target.closest('a[href]'):null;
    if(!a)return;
    var href=a.href||'';
    if(!href)return;
    var scheme=(href.split(':')[0]||'').toLowerCase();
    try{
      if(scheme!=='http'&&scheme!=='https'){
        if(scheme==='javascript'||scheme==='data'||scheme==='blob')return;
        ev.preventDefault();
        window.chrome.webview.postMessage({gitappsExternal:href});
        return;
      }
      if(a.hasAttribute('download')||ext.test(href)){
        ev.preventDefault();
        window.chrome.webview.postMessage({gitappsDownload:href});
      }
    }catch(e){}
  },true);
})();
''';

  static const _desktopUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const _mobileUa =
      'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  /// 与安卓通道同名的方法分发。未就绪抛 StateError，
  /// 外壳既有 try/catch 文案（浏览器尚未就绪）照常生效。
  Future<T?> invoke<T>(String method, [Object? args]) async {
    if (!isReady) throw StateError('webview not ready');
    switch (method) {
      case 'load':
        final url = '$args';
        await controller.loadUrl(
          Accelerator.instance.credentialDirectUrl(url) ?? url,
        );
      case 'reload':
        await controller.reload();
      case 'back':
        await controller.goBack();
      case 'forward':
        await controller.goForward();
      case 'stop':
        await controller.stop();
      case 'evalJs':
        // 安卓回 JSON 编码字符串，外壳 _evalJs 按此解码；
        // 这里把已解码结果重新编码，保持协议不变。
        final result = await controller.executeScript('$args');
        return jsonEncode(result) as T?;
      case 'setDesktopMode':
        await controller.setUserAgent(args == true ? _desktopUa : _mobileUa);
        await controller.reload();
      case 'find':
        await _find('$args', forward: true, restart: true);
      case 'findNext':
        await _find(_findQuery, forward: args == true, restart: false);
      case 'clearFind':
        _findQuery = '';
        _findActive = 0;
        await controller.executeScript(
          '(function(){try{window.getSelection().removeAllRanges();}catch(e){}return true;})()',
        );
      case 'setTextZoom':
        final zoom = (args as num?)?.toInt() ?? 100;
        await controller.setZoomFactor(zoom / 100);
        return zoom as T?;
      case 'setBlockImages':
        await _setBlockImages(args == true);
      case 'scrollTop':
        await controller.executeScript(
          '(function(){window.scrollTo(0,0);return true;})()',
        );
      case 'clearCache':
        await controller.clearCache();
      case 'clearCookies':
        await controller.clearCookies();
      case 'clearHistory':
        // 插件无清历史 API：清缓存+Cookie 后如实抛错，
        // 外壳显示清除失败，不假装历史已清。
        await controller.clearCache();
        await controller.clearCookies();
        throw StateError('clearHistory unsupported on Windows WebView2');
      default:
        throw StateError('unknown webview method: $method');
    }
    return null;
  }

  Future<void> _setBlockImages(bool block) async {
    _blockImages = block;
    const script = r'''
(function(){
  var id='__gitappsBlockImages';
  var el=document.getElementById(id);
  if(!el){el=document.createElement('style');el.id=id;
    (document.head||document.documentElement).appendChild(el);}
  el.textContent='img,picture,video{visibility:hidden !important}';
  return true;
})()
''';
    if (block) {
      // 当前页立即隐藏 + 后续每页注入；不省流量（见文件头）。
      _blockImagesScript ??= await controller
          .addScriptToExecuteOnDocumentCreated(script);
      await controller.executeScript(script);
    } else {
      final id = _blockImagesScript;
      _blockImagesScript = null;
      if (id != null) {
        await controller.removeScriptToExecuteOnDocumentCreated(id);
      }
      await controller.executeScript(
        "(function(){var el=document.getElementById('__gitappsBlockImages');"
        'if(el)el.remove();return true;})()',
      );
    }
  }

  /// 页内查找：window.find 高亮滚动，计数按正文文本估算。
  /// 结果经 findResult 事件回报，与安卓同形。
  Future<void> _find(
    String query, {
    required bool forward,
    required bool restart,
  }) async {
    if (query.isEmpty) {
      onEvent('findResult', {'active': 0, 'total': 0});
      return;
    }
    if (restart || query != _findQuery) {
      _findQuery = query;
      _findActive = 0;
      await controller.executeScript(
        '(function(){try{window.getSelection().removeAllRanges();'
        'window.scrollTo(0,0);}catch(e){}return true;})()',
      );
    }
    final q = jsonEncode(query);
    final result = await controller.executeScript(
      '(function(){'
      'var text=(document.body?document.body.innerText:"")||"";'
      'var needle=$q.toLowerCase();var hay=text.toLowerCase();'
      'var total=0,idx=0;'
      'while(true){idx=hay.indexOf(needle,idx);if(idx<0)break;total++;idx+=needle.length;}'
      'var found=false;'
      'try{found=window.find($q,false,${forward ? 'false' : 'true'},true,false,false,false);}catch(e){}'
      'return {total:total,found:found};'
      '})()',
    );
    var total = 0;
    var found = false;
    if (result is Map) {
      total = (result['total'] as num?)?.toInt() ?? 0;
      found = result['found'] == true;
    }
    if (total == 0 || !found) {
      _findActive = 0;
    } else if (forward) {
      _findActive = _findActive % total + 1;
    } else if (_findActive == 0) {
      // 尚未定位就找上一个：window.find 向后绕到最后一个。
      _findActive = total;
    } else {
      _findActive = (_findActive - 2) % total + 1;
    }
    onEvent('findResult', {'active': _findActive, 'total': total});
  }

  /// 网页本体控件：权限请求一律拒绝（摄像头/麦克风/定位/
  /// 通知/剪贴板读取），与安卓不授予网页权限同口径。
  Widget buildView() {
    return Webview(
      controller,
      permissionRequested: (url, kind, isUserInitiated) async =>
          WebviewPermissionDecision.deny,
    );
  }

  bool get blockImages => _blockImages;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    await controller.dispose();
    _live--;
    if (_live <= 0) {
      _live = 0;
      _envInit = null;
    }
  }
}
