// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Windows 任务栏跳转列表任务路由：`gitapps://tab/name` 映射
/// 主界面标签下标，其余链接一律 null 不误拦普通深链。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/link_parse.dart';

void main() {
  test('四个任务标签映射正确', () {
    expect(jumpListTabIndex('gitapps://tab/discover'), 0);
    expect(jumpListTabIndex('gitapps://tab/search'), 1);
    expect(jumpListTabIndex('gitapps://tab/library'), 2);
    expect(jumpListTabIndex('gitapps://tab/settings'), 4);
  });

  test('未知标签与非任务路由返回 null', () {
    expect(jumpListTabIndex('gitapps://tab/favorites'), isNull);
    expect(jumpListTabIndex('gitapps://tab/'), isNull);
    expect(jumpListTabIndex('gitapps://github.com/lhjyxy/GitApps'), isNull);
    expect(jumpListTabIndex('https://github.com/lhjyxy/GitApps'), isNull);
    expect(jumpListTabIndex('--tab=search'), isNull);
    expect(jumpListTabIndex(''), isNull);
  });
}
