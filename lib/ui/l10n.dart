// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// prism_ui 的 UiLocalizations 库内无实现，必须自备一份中文。
library;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../engine/l10n.dart';

export '../engine/l10n.dart';

class GitAppsUiLocalizations implements UiLocalizations {
  const GitAppsUiLocalizations();

  static const delegate = _GitAppsUiDelegate();

  @override
  String get back => tr('返回', 'Back');
  @override
  String get cancel => tr('取消', 'Cancel');
  @override
  String get clearSearch => tr('清除搜索', 'Clear search');
  @override
  String get close => tr('关闭', 'Close');
  @override
  String get copy => tr('复制', 'Copy');
  @override
  String get cut => tr('剪切', 'Cut');
  @override
  String get dialog => tr('对话框', 'Dialog');
  @override
  String get hidePassword => tr('隐藏密码', 'Hide password');
  @override
  String get more => tr('更多', 'More');
  @override
  String get noSearchResults => tr('无匹配结果', 'No results');
  @override
  String get paste => tr('粘贴', 'Paste');
  @override
  String get reset => tr('重置', 'Reset');
  @override
  String get select => tr('选择', 'Select');
  @override
  String get search => tr('搜索', 'Search');
  @override
  String get selectAll => tr('全选', 'Select all');
  @override
  String get showLess => tr('收起', 'Show less');
  @override
  String get showMore => tr('展开', 'Show more');
  @override
  String get showPassword => tr('显示密码', 'Show password');
  @override
  String get sort => tr('排序', 'Sort');
  @override
  String get submit => tr('确定', 'OK');
}

class _GitAppsUiDelegate extends LocalizationsDelegate<UiLocalizations> {
  const _GitAppsUiDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<UiLocalizations> load(Locale locale) =>
      SynchronousFuture(const GitAppsUiLocalizations());

  @override
  bool shouldReload(_GitAppsUiDelegate old) => false;
}

/// 失败信息人性化（小改进 103）：横幅/错误态统一入口，
/// 原始异常不直接糊脸，按类型给可懂说明+下一步。
/// 已是人话文案（ApiException/GithubAuthException 等自带
/// message，含限流剩余/恢复时刻）原样保留，不二次改写
/// 丢信息；只有裸异常串（类名/堆栈形态）才分型映射。
/// 403 不单独判限流（小改进 104）：权限型 403 的人话
/// 原样显示，真限流文案本身已带恢复时刻。
String friendlyError(Object? e) {
  final s = '$e'.trim();
  if (s.isEmpty || s == 'null') {
    return tr('出了点问题，请稍后重试。', 'Something went wrong. Please retry later.');
  }
  final bare = RegExp(
    r'Exception|Error:|Bad state:|Invalid argument|'
    r'UnimplementedError|UnsupportedError|RangeError|TypeError|'
    r'ArgumentError|StateError|Concurrent modification|'
    r'Failed host lookup|Connection refused|Network is unreachable|'
    r'No space left|errno = 28',
  ).hasMatch(s);
  if (!bare) return s;
  if (s.contains('Handshake') ||
      s.contains('CERTIFICATE') ||
      s.contains('Tls')) {
    return tr(
      '网络连接被中断，可能是网络不稳定或被拦截。换个网络或稍后再试。',
      'Connection interrupted — unstable network or blocked. Try another network or retry later.',
    );
  }
  if (s.contains('No space left') || s.contains('errno = 28')) {
    return tr(
      '设备存储空间不足，清理一些空间后重试。',
      'Not enough storage space. Free up some space and retry.',
    );
  }
  if (s.contains('SocketException') ||
      s.contains('Failed host lookup') ||
      s.contains('Connection refused') ||
      s.contains('Network is unreachable')) {
    return tr(
      '连不上服务器，请检查网络（Wi-Fi/移动数据）后重试。',
      'Cannot reach the server. Check your connection and retry.',
    );
  }
  if (s.contains('Timeout') || s.contains('timed out')) {
    return tr(
      '请求超时，网络可能较慢。稍后再试，或开启镜像加速。',
      'Request timed out. Retry later, or enable a mirror for speed.',
    );
  }
  if (s.contains('429') ||
      s.contains('rate limit') ||
      s.contains('Rate limit')) {
    return tr(
      '请求太频繁被限流了，稍等一会儿再试；登录 GitHub 可提高额度。',
      'Rate limited. Wait a bit and retry; signing in to GitHub raises the limit.',
    );
  }
  if (s.contains('404')) {
    return tr(
      '找不到这个内容，可能已被删除或改名。',
      'Not found — it may have been deleted or renamed.',
    );
  }
  if (s.contains('401')) {
    return tr(
      '登录已失效，请重新登录 GitHub。',
      'Session expired. Please sign in to GitHub again.',
    );
  }
  // PlatformException(code, message, details)：原生 message
  // 是人话就用它，不把整串类名糊给用户。
  final platform = RegExp(r'PlatformException\([^,]*,\s*([^,)]+)')
      .firstMatch(s);
  final nativeMessage = platform?.group(1)?.trim() ?? '';
  if (nativeMessage.isNotEmpty &&
      nativeMessage != 'null' &&
      !nativeMessage.contains('Exception')) {
    return nativeMessage;
  }
  return tr(
    '出了点问题，请稍后重试；反复失败可到反馈群说明情况。',
    'Something went wrong. Retry later; if it persists, report it in the feedback group.',
  );
}
