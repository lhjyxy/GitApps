import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps_windows/engine/app_settings.dart';
import 'package:gitapps_windows/engine/search/search_pipeline.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/recommend_logic.dart';
import 'package:gitapps_windows/engine/translate_recommend_auth/translate_engines.dart';

void main() {
  test('24 语言与安卓一致，RTL 三语', () {
    expect(uiLanguages24.length, 24);
    expect(uiLanguages24.first.$1, 'zh');
    expect(uiLanguages24.last.$1, 'ms');
    expect(isRtlLanguage('ar'), isTrue);
    expect(isRtlLanguage('en'), isFalse);
  });

  test('设置编解码：纯黑/语言/减动效/台账往返，坏数据回落', () {
    final s = AppSettings(
      theme: ThemeChoice.pureBlack,
      language: 'ja',
      reduceMotion: true,
    );
    s.ledger.record('a/b', RecoSignal.downloadComplete);
    s.ledger.record('a/b', RecoSignal.star);
    final back = AppSettings.decode(s.encode());
    expect(back.theme, ThemeChoice.pureBlack);
    expect(back.language, 'ja');
    expect(back.reduceMotion, isTrue);
    expect(back.ledger.boostFor('a/b'), 6.5);
    expect(AppSettings.decode('bad').theme, ThemeChoice.system);
    expect(AppSettings.decode('{"language":"xx"}').language, 'system');
  });

  test('画像台账收藏切换与封顶', () {
    final l = ProfileLedger();
    expect(l.toggleFavorite('a/b'), isTrue);
    expect(l.favorites, contains('a/b'));
    expect(l.toggleFavorite('a/b'), isFalse);
    for (var i = 0; i < 5; i++) {
      l.record('c/d', RecoSignal.star);
    }
    expect(l.boostFor('c/d'), 8);
  });

  test('减动效双路任一开即减', () {
    expect(
        effectiveReduceMotion(inApp: false, systemDisableAnimations: true),
        isTrue);
    expect(
        effectiveReduceMotion(inApp: false, systemDisableAnimations: false),
        isFalse);
  });

  test('搜索扩展滤安卓词，RRF 融合去重 Windows 加权', () {
    expect(isAndroidOnlyTerm('apk'), isTrue);
    expect(expansionQueries('音乐播放器'), isNot(contains('apk')));
    final fused = fuseSearchResults([
      const [
        RankedRepo('a/win', 100, 'Windows player'),
        RankedRepo('b/droid', 99999, 'Android player'),
      ],
      const [RankedRepo('a/win', 100, 'Windows player')],
    ]);
    expect(fused.length, 2);
    expect(fused.first.fullName, 'a/win');
  });

  test('翻译引擎解析与链换线、凭据拦截、原文跳过', () async {
    expect(parseTranslateResponse('google', '[[["你好","hello"]]]'), '你好');
    expect(
        parseTranslateResponse(
            'mymemory', '{"responseData":{"translatedText":"你好"}}'),
        '你好');
    var calls = 0;
    final chain = TranslateEngineChain(enableVolcano: false, fetcher: (uri) async {
      calls++;
      if (calls == 1) throw Exception('HTTP 500');
      return '{"responseData":{"translatedText":"你好世界"}}';
    });
    final out = await chain.translate('hello world', 'zh-CN');
    expect(out.text, '你好世界');
    expect(out.engine, 'mymemory');
    expect((await chain.translate('你好世界', 'zh-CN')).engine, '原文');
    expect(
      () => chain.translate('ghp_1234567890abcdef', 'zh-CN'),
      throwsA(anything),
    );
  });

  test('版本三处一致 0.2.9', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('0.2.9'));
    expect(File('lib/engine/self_update.dart').readAsStringSync(),
        contains("'0.2.9'"));
    expect(File('../installer/gitapps.iss').readAsStringSync(),
        contains('"0.2.9"'));
  });

  test('UI 完整性守卫：纯黑/24语言/收藏/浏览器工具栏/Hero', () {
    final src = File('lib/main.dart').readAsStringSync();
    for (final k in [
      'pureBlack',
      'uiLanguages24',
      '_favoritesPage',
      '复制链接',
      'Hero(',
      '_stagger',
      'DisableAnimations',
    ]) {
      expect(src, contains(k), reason: k);
    }
  });
}
