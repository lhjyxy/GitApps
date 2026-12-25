// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';

void main() {
  test('独立搜索按钮位置默认右侧，旧数据/坏值回右侧', () {
    expect(AppSettings().separateSearchSide, 'right');
    expect(AppSettings.fromJson(const {}).separateSearchSide, 'right');
    expect(
      AppSettings.fromJson(const {'separateSearchSide': 'up'})
          .separateSearchSide,
      'right',
    );
  });

  test('独立搜索按钮位置左侧持久化往返，恢复默认回右侧', () {
    final custom = AppSettings(
      separateSearchButton: true,
      separateSearchSide: 'left',
    );
    final back = AppSettings.fromJson(custom.toJson());
    expect(back.separateSearchButton, isTrue);
    expect(back.separateSearchSide, 'left');
    back.resetPersonalization();
    expect(back.separateSearchSide, 'right');
  });
}
