// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
import 'package:flutter_test/flutter_test.dart';
import 'package:gitapps/engine/settings.dart';
import 'package:gitapps/engine/translate.dart';

void main() {
  test('中文为主不翻译，英文需翻译', () {
    expect(isMostlyChinese('这是一个下载管理器，支持多线程'), isTrue);
    expect(isMostlyChinese('A fast download manager for Android'), isFalse);
    expect(isMostlyChinese(''), isFalse);
  });

  test('分片不超上限且不丢内容', () {
    final text = List.generate(
      50,
      (i) => 'Sentence number $i is here.',
    ).join(' ');
    final chunks = chunkText(text, 200);
    expect(chunks.every((c) => c.length <= 200), isTrue);
    expect(chunks.join(' ').contains('Sentence number 49'), isTrue);
  });

  test('自动翻译默认全开且分项可持久化关闭', () {
    expect(AppSettings().autoTranslate, isTrue);
    expect(AppSettings().browserTranslate, isTrue);
    expect(AppSettings.fromJson(const {}).browserTranslate, isTrue);
    final off = AppSettings(browserTranslate: false);
    expect(AppSettings.fromJson(off.toJson()).browserTranslate, isFalse);
  });

  test('段落结构保留', () {
    final chunks = chunkText('First line\nSecond line', 1000);
    expect(chunks.single, 'First line\nSecond line');
  });

  test('翻译引擎顺序与开关真配置且可持久化', () {
    expect(resolveTranslateEngines(['google', 'bing'], ['bing']), [
      'google',
      'youdao',
      'microsoft',
      'mozhi',
      'simply',
      'mymemory',
    ]);
    expect(resolveTranslateEngines([], defaultTranslateEngineOrder), isEmpty);
    final custom = AppSettings(
      translateEngineOrder: ['youdao', 'bing'],
      translateEngineDisabled: ['google', 'google', 'unknown'],
    );
    expect(custom.translateEngineOrder.first, 'youdao');
    expect(custom.translateEngineDisabled, ['google']);
    final restored = AppSettings.fromJson(custom.toJson());
    expect(restored.translateEngineOrder, custom.translateEngineOrder);
    expect(restored.translateEngineDisabled, ['google']);
    expect(
      AppSettings.fromJson(const {}).translateEngineOrder,
      defaultTranslateEngineOrder,
    );
  });

  test('翻译目标语种按界面/系统解析（多国特调）', () {
    expect(resolveTranslateTarget('auto', 'zh', 'en'), 'zh-CN');
    expect(resolveTranslateTarget('auto', 'en', 'zh'), 'en');
    expect(resolveTranslateTarget('auto', 'system', 'ja'), 'ja');
    expect(resolveTranslateTarget('auto', 'system', 'zh', 'TW'), 'zh-TW');
    expect(resolveTranslateTarget('auto', 'system', 'xx'), 'en');
    expect(resolveTranslateTarget('de', 'zh', 'zh'), 'de');
    expect(resolveTranslateTarget('bogus', 'zh', 'zh'), 'zh-CN');
  });

  test('引擎链按目标语种特调，手动顺序不覆盖', () {
    expect(recommendedTranslateEngineOrder('zh-CN').first, 'bing');
    expect(recommendedTranslateEngineOrder('en').first, 'google');
    expect(recommendedTranslateEngineOrder('ja').first, 'microsoft');
    // 默认顺序 + 英文目标 → 自动特调
    expect(
      resolveTranslateEngines(
        defaultTranslateEngineOrder,
        const [],
        'en',
      ).first,
      'google',
    );
    // 手动顺序（非默认）→ 尊重用户
    expect(
      resolveTranslateEngines(['youdao', 'bing'], const [], 'en').first,
      'youdao',
    );
    expect(isDefaultTranslateOrder(defaultTranslateEngineOrder), isTrue);
    expect(isDefaultTranslateOrder(['youdao', 'bing']), isFalse);
  });

  test('已是目标语种不翻译（各文字系统）', () {
    expect(isMostlyTarget('これはダウンロード管理です', 'ja'), isTrue);
    expect(isMostlyTarget('A fast download manager', 'ja'), isFalse);
    expect(isMostlyTarget('A fast download manager', 'en'), isTrue);
    expect(isMostlyTarget('这是一个下载管理器', 'en'), isFalse);
    // 英文简介译德文不能误判已是目标
    expect(isMostlyTarget('A fast download manager', 'de'), isFalse);
    expect(isMostlyTarget('Это менеджер загрузок', 'ru'), isTrue);
    expect(detectSourceLanguage('これはテストです'), 'ja');
    expect(detectSourceLanguage('这是一个测试'), 'zh-CN');
  });

  test('翻译目标语言设置可持久化，旧数据默认 auto', () {
    expect(AppSettings().translateTarget, 'auto');
    expect(AppSettings.fromJson(const {}).translateTarget, 'auto');
    final custom = AppSettings(translateTarget: 'ja');
    expect(AppSettings.fromJson(custom.toJson()).translateTarget, 'ja');
    expect(
      AppSettings.fromJson(const {'translateTarget': 'bogus'}).translateTarget,
      'auto',
    );
  });

  test('翻译自动换源：成功源优先、失败冷却源排后但保留兜底', () {
    expect(
      orderTranslateEnginesForAutoSwitch(
        ['bing', 'youdao', 'microsoft', 'google'],
        lastSuccessful: 'microsoft',
        coolingDown: {'bing', 'microsoft'},
      ),
      ['microsoft', 'youdao', 'google', 'bing'],
    );
    expect(orderTranslateEnginesForAutoSwitch(['bing', 'youdao']), [
      'bing',
      'youdao',
    ]);
  });

  test('翻译测速排序：优先最快、测不通靠后、冷却最后、无测速保持旧口径', () {
    // 有测速：按毫秒快慢排，未测通（google）在已测通之后
    expect(
      orderTranslateEnginesForAutoSwitch(
        ['bing', 'youdao', 'microsoft', 'google'],
        latencyMs: {'bing': 900, 'youdao': 300, 'microsoft': 1500},
      ),
      ['youdao', 'bing', 'microsoft', 'google'],
    );
    // 冷却的最快也排最后；上次成功未测通排未测通最前
    expect(
      orderTranslateEnginesForAutoSwitch(
        ['bing', 'youdao', 'microsoft', 'google'],
        lastSuccessful: 'google',
        coolingDown: {'youdao'},
        latencyMs: {'bing': 900, 'youdao': 100},
      ),
      ['bing', 'google', 'microsoft', 'youdao'],
    );
    // 无测速数据：上次成功优先（旧口径不回归）
    expect(
      orderTranslateEnginesForAutoSwitch([
        'bing',
        'youdao',
      ], lastSuccessful: 'youdao'),
      ['youdao', 'bing'],
    );
  });

  test('测速结果载入过滤未知引擎，换目标语种作废、改顺序不作废', () {
    final t = Translator.instance;
    t.configure(defaultTranslateEngineOrder, const []);
    t.restoreLatencyMs({'bing': 500, 'unknown': 10, 'youdao': 0});
    expect(t.latencyMs, {'bing': 500});
    t.configure(['youdao', 'bing'], const []);
    expect(t.latencyMs, {'bing': 500});
    t.configure(defaultTranslateEngineOrder, const [], target: 'en');
    expect(t.latencyMs, isEmpty);
    t.configure(defaultTranslateEngineOrder, const []);
  });

  test('标签栏翻译与标签翻译默认关、关闭更新提示默认关，均可持久化', () {
    expect(AppSettings().tabBarTranslate, isFalse);
    expect(AppSettings().autoTranslateTopics, isFalse);
    expect(AppSettings().hideUpdateHints, isFalse);
    expect(AppSettings.fromJson(const {}).tabBarTranslate, isFalse);
    expect(AppSettings.fromJson(const {}).autoTranslateTopics, isFalse);
    expect(AppSettings.fromJson(const {}).hideUpdateHints, isFalse);
    final custom = AppSettings(
      tabBarTranslate: true,
      autoTranslateTopics: true,
      hideUpdateHints: true,
    );
    final restored = AppSettings.fromJson(custom.toJson());
    expect(restored.tabBarTranslate, isTrue);
    expect(restored.autoTranslateTopics, isTrue);
    expect(restored.hideUpdateHints, isTrue);
  });

  test('单段缓存：记住后可查、原文不入缓存、改配置清缓存', () {
    final t = Translator.instance;
    t.configure(defaultTranslateEngineOrder, const []);
    expect(t.cachedSegment('Sign in'), isNull);
    t.rememberSegment('Sign in', const TranslateResult('登录', '必应翻译'));
    expect(t.cachedSegment('Sign in')?.text, '登录');
    expect(t.cachedSegment('  Sign in  ')?.text, '登录');
    t.rememberSegment('Hello', const TranslateResult('Hello', '原文'));
    expect(t.cachedSegment('Hello'), isNull);
    t.configure(defaultTranslateEngineOrder, const [], target: 'en');
    expect(t.cachedSegment('Sign in'), isNull);
    t.configure(defaultTranslateEngineOrder, const []);
  });
}
