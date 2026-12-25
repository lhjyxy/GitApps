// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/l10n.dart';
import 'package:gitapps/engine/mirrors.dart';
import 'package:gitapps/engine/models.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/translate.dart';
import 'package:gitapps/engine/update_logic.dart';

void main() {
  tearDown(() {
    L10n.setting = 'system';
    L10n.debugResetRuntime();
  });

  test('切英文后界面取词与数据表标签全英文', () {
    L10n.setting = 'en';
    expect(tr('设置', 'Settings'), 'Settings');
    expect(L10n.locale.languageCode, 'en');
    expect(translateEngineLabels['bing'], 'Bing Translator');
    expect(installMethodLabels['inApp'], 'In-app install');
    expect(seedColorPresets.first.name, 'Blue');
    expect(pickCriteria['arch'], 'Matching architecture first');
    expect(TargetArch.universal.label, 'Universal package first');
    expect(
      builtinMirrors.every(
        (m) => !RegExp(r'[\u4e00-\u9fff]').hasMatch('${m.region} ${m.note}'),
      ),
      isTrue,
    );
    expect(formatCount(260000000), '260M');
    expect(formatCount(26000), '26k');
  });

  test('切英文后翻译目标 auto 解析为 English', () {
    expect(resolveTranslateTarget('auto', 'en', 'zh', 'CN'), 'en');
    expect(resolveTranslateTarget('auto', 'zh', 'en', 'US'), 'zh-CN');
  });

  test('切回中文恢复中文取词', () {
    L10n.setting = 'zh';
    expect(tr('设置', 'Settings'), '设置');
    expect(translateEngineLabels['bing'], '必应翻译');
    expect(formatCount(26000), '2.6万');
  });

  test('常用语种全部可选且设置可持久化往返', () {
    const required = [
      'zh-TW',
      'ja',
      'ko',
      'de',
      'fr',
      'es',
      'pt',
      'ru',
      'ar',
      'hi',
      'id',
      'vi',
      'th',
    ];
    for (final code in required) {
      expect(uiLanguageSettingValues, contains(code), reason: code);
      expect(translateTargetOptions.keys, contains(code), reason: code);
      final restored = AppSettings.fromJson(
        AppSettings(language: code).toJson(),
      );
      expect(restored.language, code, reason: code);
    }
    // 非法值回落跟随系统，不崩。
    expect(AppSettings.fromJson({'language': 'xx'}).language, 'system');
    L10n.setting = 'xx';
    expect(L10n.setting, 'system');
  });

  test('跟随系统按系统语种解析（繁简/支持语种/回落英文）', () {
    expect(L10n.resolveEffective('system', const Locale('zh', 'CN')), 'zh');
    expect(L10n.resolveEffective('system', const Locale('zh', 'TW')), 'zh-TW');
    expect(L10n.resolveEffective('system', const Locale('zh', 'HK')), 'zh-TW');
    expect(L10n.resolveEffective('system', const Locale('ja', 'JP')), 'ja');
    expect(L10n.resolveEffective('system', const Locale('ar', 'EG')), 'ar');
    expect(L10n.resolveEffective('system', const Locale('pt', 'BR')), 'pt');
    expect(L10n.resolveEffective('system', const Locale('sw', 'KE')), 'en');
    expect(L10n.resolveEffective('de', const Locale('ja', 'JP')), 'de');
  });

  test('核心词典第一帧即显示（繁中日韩德法西葡俄阿印地印尼越泰）', () {
    final expected = <String, String>{
      'zh-TW': '設定',
      'ja': '設定',
      'ko': '설정',
      'de': 'Einstellungen',
      'fr': 'Paramètres',
      'es': 'Ajustes',
      'pt': 'Configurações',
      'ru': 'Настройки',
      'ar': 'الإعدادات',
      'hi': 'सेटिंग्स',
      'id': 'Pengaturan',
      'vi': 'Cài đặt',
      'th': 'การตั้งค่า',
    };
    expected.forEach((lang, settings) {
      L10n.setting = lang;
      expect(L10n.effective, lang);
      expect(tr('设置', 'Settings'), settings, reason: lang);
      expect(tr('发现', 'Discover'), isNot('Discover'), reason: lang);
      expect(L10n.locale.languageCode, lang.split('-').first, reason: lang);
    });
    L10n.setting = 'ar';
    expect(L10n.isRtl, isTrue);
    L10n.setting = 'zh-TW';
    expect(formatCount(26000), '2.6萬');
    expect(formatCount(260000000), '2.6億');
    L10n.setting = 'ja';
    expect(formatCount(26000), '26k');
  });

  test('翻译目标 auto 跟随界面语种', () {
    expect(resolveTranslateTarget('auto', 'ja', 'zh', 'CN'), 'ja');
    expect(resolveTranslateTarget('auto', 'zh-TW', 'en', 'US'), 'zh-TW');
    expect(resolveTranslateTarget('auto', 'ar', 'en', 'US'), 'ar');
    expect(resolveTranslateTarget('auto', 'system', 'ko', 'KR'), 'ko');
    expect(resolveTranslateTarget('auto', 'system', 'zh', 'HK'), 'zh-TW');
  });

  test('动态片段遮罩：数字/仓库名/搜索词/异常尾巴不送译且可还原', () {
    final a = maskUiTemplate('3 can be updated');
    expect(a.template, '{0} can be updated');
    expect(a.values, ['3']);
    expect(restoreUiTemplate('{0} 個の更新', a.values), '3 個の更新');

    final b = maskUiTemplate('Linked owner/repo v1.2.3');
    expect(b.template, contains('{0}'));
    expect(b.template, isNot(contains('owner/repo')));
    expect(b.template, isNot(contains('1.2.3')));
    expect(restoreUiTemplate('｛０｝ ｛１｝', b.values), 'owner/repo v1.2.3');

    final c = maskUiTemplate('"my secret query" not found');
    expect(c.template, isNot(contains('secret')));
    expect(
      restoreUiTemplate('「{0}」が見つかりません', c.values),
      '「my secret query」が見つかりません',
    );

    final d = maskUiTemplate(
      'Initialization failed: SocketException: Failed host lookup: x',
    );
    expect(d.template, 'Initialization failed: {0}');
    expect(d.values.single, contains('SocketException'));

    // 占位缺失不还原（防坏译文显示）。
    expect(restoreUiTemplate('更新できます', ['3']), isNull);
  });

  test('编号批量译文解析与错位判定', () {
    expect(L10n.parseNumberedBatch('1. Eins\n2. Zwei\n3. Drei', 3), [
      'Eins',
      'Zwei',
      'Drei',
    ]);
    expect(L10n.parseNumberedBatch('1. Eins\n3. Drei', 3), isNull);
    expect(L10n.parseNumberedBatch('Eins\nZwei', 2), isNull);
  });

  test('运行时翻译全场景：入队批量译好后 tr 即时换字并落盘缓存', () async {
    final dir = await Directory.systemTemp.createTemp('gitapps_l10n_');
    addTearDown(() => dir.delete(recursive: true));
    final sent = <String>[];
    L10n.configureRuntime(
      cacheDir: dir.path,
      translator: (text, target) async {
        sent.add('$target:$text');
        // 模拟引擎：编号行逐行加前缀，单条直接加前缀。
        return text
            .split('\n')
            .map((line) {
              final m = RegExp(r'^(\d+)\. (.*)$').firstMatch(line);
              return m == null ? 'DE:$line' : '${m.group(1)}. DE:${m.group(2)}';
            })
            .join('\n');
      },
    );
    L10n.setting = 'de';
    // 未译先英文占位（核心词典外），译好后换字。
    expect(tr('未收录测试文案', 'Unlisted test text'), 'Unlisted test text');
    expect(tr('3 个可更新', '3 can be updated'), '3 can be updated');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(tr('未收录测试文案', 'Unlisted test text'), 'DE:Unlisted test text');
    expect(
      tr('3 个可更新', '3 can be updated'),
      'DE:{0} can be updated'.replaceAll('{0}', '3'),
    );
    // 数字被遮罩，送译文本不含动态值。
    expect(sent.join(), isNot(contains('3 can')));
    expect(sent.join(), contains('de:'));
    // 落盘缓存（防抖 2s）后新会话读回命中。
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    final cacheFile = File('${dir.path}/ui_l10n_cache.json');
    expect(await cacheFile.exists(), isTrue);
    L10n.debugResetRuntime();
    L10n.configureRuntime(
      cacheDir: dir.path,
      translator: (text, target) async => throw StateError('offline'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(tr('未收录测试文案', 'Unlisted test text'), 'DE:Unlisted test text');
  });

  test('引擎全失败时保持英文占位不假装已翻译', () async {
    final dir = await Directory.systemTemp.createTemp('gitapps_l10n_');
    addTearDown(() => dir.delete(recursive: true));
    L10n.configureRuntime(
      cacheDir: dir.path,
      translator: (text, target) async => throw StateError('offline'),
    );
    L10n.setting = 'fr';
    expect(tr('未收录测试文案', 'Unlisted test text'), 'Unlisted test text');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(tr('未收录测试文案', 'Unlisted test text'), 'Unlisted test text');
    expect(L10n.debugCached('fr', 'Unlisted test text'), isNull);
  });

  test('引导页与各界面核心文案切语种第一帧即变（5+ 界面核实）', () {
    // 引导 / 设置骨架 / 标签栏 / 详情按钮 / 搜索 / 我的：代表文案
    // 在 zh→en→ja→de→ar 五档下互不相同且不回落英文占位。
    const samples = <(String, String)>[
      ('欢迎使用 GitApps', 'Welcome to GitApps'), // 启动配置页标题
      ('下一步', 'Next'), // 启动配置页按钮
      ('外观与个性化', 'Appearance & personalization'), // 设置
      ('数据管理', 'Data management'), // 设置-数据管理
      ('发现', 'Discover'), // 标签栏/发现
      ('搜索', 'Search'), // 搜索
      ('应用库', 'Library'), // 应用库
      ('安装', 'Install'), // 详情
      ('我的', 'Me'), // 我的
      ('翻译', 'Translation'), // 翻译设置
    ];
    final seen = <String, Set<String>>{};
    for (final lang in ['zh', 'en', 'ja', 'de', 'ar']) {
      L10n.setting = lang;
      for (final (zh, en) in samples) {
        final text = tr(zh, en);
        seen.putIfAbsent(zh, () => {}).add(text);
        if (lang != 'en') {
          expect(text, isNot(en), reason: '$lang $zh 不应回落英文占位');
        }
        if (lang != 'zh') {
          expect(text, isNot(zh), reason: '$lang $zh 不应残留中文');
        }
      }
    }
    for (final (zh, _) in samples) {
      expect(seen[zh]!.length, 5, reason: '$zh 五档语种应各不相同');
    }
  });

  test('切语言 bump revision 通知已打开页面重建', () async {
    L10n.setting = 'zh';
    final before = L10n.revision.value;
    L10n.setting = 'en';
    await Future<void>.delayed(Duration.zero);
    expect(L10n.revision.value, greaterThan(before));
    expect(tr('欢迎使用 GitApps', 'Welcome to GitApps'), 'Welcome to GitApps');
    L10n.setting = 'ja';
    await Future<void>.delayed(Duration.zero);
    expect(tr('欢迎使用 GitApps', 'Welcome to GitApps'), 'GitApps へようこそ');
  });
}
