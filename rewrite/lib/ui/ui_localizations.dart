// prism_ui 的 UiLocalizations 库内无实现，应用必须自备 delegate
// 并传给 PrismApp.localizationsDelegates；缺失时 NavigationSidebar
// 取 showLess/showMore 会对 null 用 ! 崩溃（0.2.3 左侧栏整块黑
// 根因）。文案与手机端 GitAppsUiLocalizations 同源，中/英按
// locale 切换，其余语言回落英文（组件自带文案仅 20 条）。
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

class GitAppsUiLocalizations implements UiLocalizations {
  const GitAppsUiLocalizations(this._zh);
  final bool _zh;

  static const delegate = _GitAppsUiDelegate();

  String _t(String zh, String en) => _zh ? zh : en;

  @override
  String get back => _t('返回', 'Back');
  @override
  String get cancel => _t('取消', 'Cancel');
  @override
  String get clearSearch => _t('清除搜索', 'Clear search');
  @override
  String get close => _t('关闭', 'Close');
  @override
  String get copy => _t('复制', 'Copy');
  @override
  String get cut => _t('剪切', 'Cut');
  @override
  String get dialog => _t('对话框', 'Dialog');
  @override
  String get hidePassword => _t('隐藏密码', 'Hide password');
  @override
  String get more => _t('更多', 'More');
  @override
  String get noSearchResults => _t('无匹配结果', 'No results');
  @override
  String get paste => _t('粘贴', 'Paste');
  @override
  String get reset => _t('重置', 'Reset');
  @override
  String get select => _t('选择', 'Select');
  @override
  String get search => _t('搜索', 'Search');
  @override
  String get selectAll => _t('全选', 'Select all');
  @override
  String get showLess => _t('收起', 'Show less');
  @override
  String get showMore => _t('展开', 'Show more');
  @override
  String get showPassword => _t('显示密码', 'Show password');
  @override
  String get sort => _t('排序', 'Sort');
  @override
  String get submit => _t('确定', 'OK');
}

class _GitAppsUiDelegate extends LocalizationsDelegate<UiLocalizations> {
  const _GitAppsUiDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<UiLocalizations> load(Locale locale) => SynchronousFuture(
    GitAppsUiLocalizations(locale.languageCode == 'zh'),
  );

  @override
  bool shouldReload(_GitAppsUiDelegate old) => false;
}
