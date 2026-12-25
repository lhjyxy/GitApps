// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  test('纯黑主题持久化往返，坏值回落跟随系统，恢复默认清掉', () {
    final s = AppSettings(themeMode: 'pureBlack');
    expect(AppSettings.fromJson(s.toJson()).themeMode, 'pureBlack');
    expect(
      AppSettings.fromJson(const {'themeMode': 'pureBlack'}).themeMode,
      'pureBlack',
    );
    expect(
      AppSettings.fromJson(const {'themeMode': 'black'}).themeMode,
      'system',
    );
    s.resetPersonalization();
    expect(s.themeMode, 'system');
  });

  test('纯黑配色 surface 为纯黑且容器层级仍分层，浅色不受影响', () {
    final dark = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0A84FF),
      brightness: Brightness.dark,
    );
    final pure = dark.toPureBlack(true);
    expect(pure.surface, const Color(0xFF000000));
    expect(pure.surfaceContainerLowest, const Color(0xFF000000));
    // 容器整体下压但保持高低层次，不糊成一片。
    expect(
      pure.surfaceContainerHighest.toARGB32(),
      greaterThan(pure.surfaceContainerLow.toARGB32()),
    );
    expect(
      pure.surfaceContainer.toARGB32(),
      lessThan(dark.surfaceContainer.toARGB32()),
    );
    // 关时原样、浅色时原样（纯黑只作用于深色外壳）。
    expect(dark.toPureBlack(false).surface, dark.surface);
    final light = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0A84FF),
      brightness: Brightness.light,
    );
    expect(light.toPureBlack(true).surface, light.surface);
  });
}
