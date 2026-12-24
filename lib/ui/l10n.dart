// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// prism_ui 的 UiLocalizations 库内无实现，必须自备一份中文。
library;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

class GitAppsUiLocalizations implements UiLocalizations {
  const GitAppsUiLocalizations();

  static const delegate = _GitAppsUiDelegate();

  @override
  String get back => '返回';
  @override
  String get cancel => '取消';
  @override
  String get clearSearch => '清除搜索';
  @override
  String get close => '关闭';
  @override
  String get copy => '复制';
  @override
  String get cut => '剪切';
  @override
  String get dialog => '对话框';
  @override
  String get hidePassword => '隐藏密码';
  @override
  String get more => '更多';
  @override
  String get noSearchResults => '无匹配结果';
  @override
  String get paste => '粘贴';
  @override
  String get reset => '重置';
  @override
  String get select => '选择';
  @override
  String get search => '搜索';
  @override
  String get selectAll => '全选';
  @override
  String get showLess => '收起';
  @override
  String get showMore => '展开';
  @override
  String get showPassword => '显示密码';
  @override
  String get sort => '排序';
  @override
  String get submit => '确定';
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
