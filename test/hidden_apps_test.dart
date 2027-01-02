// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 应用库隐藏回归：手动隐藏确认弹窗、内置名单、总开关、
/// 恢复显示、持久化与计数一致。
library;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/hidden_apps.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/state.dart';
import 'package:gitapps/ui/installed.dart';
import 'package:gitapps/ui/l10n.dart';
import 'package:prism_ui/prism_ui.dart';

void main() {
  setUp(() => L10n.setting = 'zh');
  tearDown(() => L10n.setting = 'system');
  test('内置名单命中大陆常见软件，精确匹配不误伤', () {
    for (final pkg in [
      'com.tencent.mm',
      'com.eg.android.alipaygphone',
      'com.taobao.taobao',
      'com.ss.android.ugc.aweme',
      'com.autonavi.minimap',
      'com.MobileTicket',
      'com.icbc',
      'com.greenpoint.android.mc10086.activity',
    ]) {
      expect(
        isHiddenFromLibrary(pkg, manualHidden: const [], builtinEnabled: true),
        isTrue,
        reason: pkg,
      );
    }
    // v3 前缀屏蔽：com.tencent. 前缀命中隐藏（开源库
    // 精确命中时 openHit 放行，见 recognition_db_v3_test）。
    expect(
      isHiddenFromLibrary(
        'com.tencent.mm.opensource',
        manualHidden: const [],
        builtinEnabled: true,
      ),
      isTrue,
    );
    expect(
      isHiddenFromLibrary(
        'com.tencent.mm.opensource',
        manualHidden: const [],
        builtinEnabled: true,
        openHit: true,
      ),
      isFalse,
    );
    expect(
      isHiddenFromLibrary(
        'org.example.app',
        manualHidden: const [],
        builtinEnabled: true,
      ),
      isFalse,
    );
  });

  test('内置名单覆盖常用软件且体积 KB 级', () {
    expect(builtinHiddenApps.length, greaterThan(4000));
    final bytes = builtinHiddenApps.fold<int>(0, (a, p) => a + p.length + 1);
    expect(bytes, lessThan(256 * 1024));
    // 开源软件绝不误藏。
    for (final pkg in [
      'org.mozilla.firefox',
      'com.videolan.vlc',
      'org.telegram.messenger',
      'com.topjohnwu.magisk',
      'com.termux',
      'org.xbmc.kodi',
      'com.jellyfin.mobile',
      'com.duckduckgo.mobile.android',
      'com.brave.browser',
    ]) {
      expect(builtinHiddenApps.contains(pkg), isFalse, reason: pkg);
    }
    for (final pkg in [
      'com.alibaba.android.rimet',
      'com.tencent.wework',
      'com.ss.android.lark',
      'com.dianping.v1',
      'com.cn.wps.moffice_eng',
      'com.baidu.netdisk',
      'com.dragon.read',
      'com.hpbr.bosszhipin',
    ]) {
      expect(builtinHiddenApps.contains(pkg), isTrue, reason: pkg);
    }
  });

  test('总开关关闭恢复内置名单，手动隐藏不受总开关影响', () {
    expect(
      isHiddenFromLibrary(
        'com.tencent.mm',
        manualHidden: const [],
        builtinEnabled: false,
      ),
      isFalse,
    );
    expect(
      isHiddenFromLibrary(
        'org.example.app',
        manualHidden: const ['org.example.app'],
        builtinEnabled: false,
      ),
      isTrue,
    );
  });

  test('隐藏设置持久化往返，默认内置隐藏开、手动名单空', () {
    expect(AppSettings().hideBuiltinCommonApps, isTrue);
    expect(AppSettings().hiddenPackages, isEmpty);
    expect(AppSettings.fromJson(const {}).hideBuiltinCommonApps, isTrue);
    final s = AppSettings(
      hideBuiltinCommonApps: false,
      hiddenPackages: const ['org.example.app', 'org.example.app'],
    );
    final back = AppSettings.fromJson(s.toJson());
    expect(back.hideBuiltinCommonApps, isFalse);
    expect(back.hiddenPackages, ['org.example.app']);
  });

  testWidgets('隐藏弹窗：取消不隐藏，确认隐藏，设置恢复后重新显示', (tester) async {
    tester.view.physicalSize = const Size(393 * 3, 852 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final state = AppState(supportDir: '/tmp', downloadDir: '/tmp');
    state.installedLoaded = true;
    state.installedApps = const [
      InstalledApp(label: 'ExampleApp', packageName: 'org.example.app'),
      InstalledApp(label: '微信', packageName: 'com.tencent.mm'),
    ];
    await tester.pumpWidget(
      PrismApp(
        locale: L10n.locale,
        supportedLocales: L10n.supportedLocales,
        localizationsDelegates: const [
          GitAppsUiLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        builder: (context, child) => ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: child ?? const SizedBox.shrink(),
        ),
        home: InstalledPage(state: state),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    // 内置名单微信默认不显示，ExampleApp 显示。
    expect(find.text('ExampleApp', skipOffstage: false), findsOneWidget);
    expect(find.text('微信', skipOffstage: false), findsNothing);

    // 隐藏不在行面：Windows 右键菜单点选隐藏才弹确认，取消不隐藏。
    await tester.tap(find.text('ExampleApp'), buttons: kSecondaryButton);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('隐藏').last);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.textContaining('不在应用库各分区显示'), findsOneWidget);
    expect(find.textContaining('已隐藏应用'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('ExampleApp', skipOffstage: false), findsOneWidget);
    expect(state.settings.hiddenPackages, isEmpty);

    // 确认隐藏后各分区不显示且持久化字段写入。
    await tester.tap(find.text('ExampleApp'), buttons: kSecondaryButton);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('隐藏').last);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('隐藏').last);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('ExampleApp', skipOffstage: false), findsNothing);
    expect(state.settings.hiddenPackages, ['org.example.app']);

    // 设置中恢复（与已隐藏应用页恢复同一字段操作）后重新显示。
    state.updateSettings((s) => s.hiddenPackages = []);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('ExampleApp', skipOffstage: false), findsOneWidget);

    // 总开关关闭后内置名单恢复显示。
    state.updateSettings((s) => s.hideBuiltinCommonApps = false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('微信', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
