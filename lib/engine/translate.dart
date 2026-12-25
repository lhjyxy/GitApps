// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 仓库界面翻译：免费、无需手动配置（无 API Key、无账号）的多引擎链，
/// 任一引擎失败自动切下一个，全部失败如实报错不假成功。
///
/// 多国特调（按目标语种定引擎链与端点，见 [recommendedTranslateEngineOrder]）：
/// - 目标中文：必应国内版 cn.bing.com → 有道（国内直连）→ 微软 → Google…；
/// - 目标日/韩等：微软/Google 多语种引擎优先，必应走国际站，有道仅在
///   中文互译语向可用、不合语向自动跳过；
/// - 目标英/德/法/西/俄/阿等：Google → 微软 → Mozhi/SimplyTranslate →
///   必应国际站 → MyMemory 兜底（国内引擎对这些语向帮助小，不排前面
///   白等超时）。
/// 用户手动调过的顺序不被特调覆盖（见 [resolveTranslateEngines]）。
/// 文本只发给翻译引擎本身，不带任何 Token/账号信息。
library;

import 'l10n.dart';

import 'dart:convert';
import 'dart:async';
import 'dart:io';

class TranslateException implements Exception {
  TranslateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 翻译引擎 id（设置页顺序/开关真配置用，顺序即默认链顺序）。
const defaultTranslateEngineOrder = <String>[
  'bing',
  'youdao',
  'microsoft',
  'google',
  'mozhi',
  'simply',
  'mymemory',
];

Map<String, String> get translateEngineLabels => <String, String>{
  'bing': tr('必应翻译', 'Bing Translator'),
  'youdao': tr('有道翻译', 'Youdao Translate'),
  'microsoft': tr('微软翻译', 'Microsoft Translator'),
  'google': tr('Google 翻译', 'Google Translate'),
  'mozhi': 'Mozhi',
  'simply': 'SimplyTranslate',
  'mymemory': 'MyMemory',
};

Map<String, String> get translateEngineNotes => <String, String>{
  'bing': tr(
    '译中文走国内站，其他语种走国际站，免配置',
    'For Chinese translation, go to the domestic site, and for other languages, go to the international site. No configuration is required.',
  ),
  'youdao': tr(
    '仅中文互译语向可用，国内直连免配置',
    'Only Chinese language translation is available, domestic direct connection requires no configuration.',
  ),
  'microsoft': tr(
    '多语种覆盖广，免钥匙令牌，可能被停用',
    'Wide multi-lingual coverage, keyless token, may be deactivated',
  ),
  'google': tr(
    '多语种覆盖最广，免钥匙端点，国内常不可达',
    'The widest multi-lingual coverage, keyless endpoint, often unreachable in China',
  ),
  'mozhi': tr('公共实例轮换，多语种', 'Public instance rotation, multilingual'),
  'simply': tr('公共实例轮换，多语种', 'Public instance rotation, multilingual'),
  'mymemory': tr(
    '匿名免费额度兜底，按文字系统判源语',
    'Anonymous free credit limit, judge the source language according to the text system',
  ),
};

/// 翻译目标语言选项（auto=跟随界面/系统语种）。标签用母语名，
/// 哪个国家的人都能认出自己的语言。
Map<String, String> get translateTargetOptions => <String, String>{
  'auto': tr('跟随界面/系统 Auto', 'Follow UI / system (Auto)'),
  'zh-CN': '简体中文',
  'zh-TW': '繁體中文',
  'en': 'English',
  'ja': '日本語',
  'ko': '한국어',
  'de': 'Deutsch',
  'fr': 'Français',
  'es': 'Español',
  'pt': 'Português',
  'ru': 'Русский',
  'ar': 'العربية',
  'hi': 'हिन्दी',
  'id': 'Bahasa Indonesia',
  'vi': 'Tiếng Việt',
  'th': 'ภาษาไทย',
  'it': 'Italiano',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'tr': 'Türkçe',
  'uk': 'Українська',
  'fa': 'فارسی',
  'ur': 'اردو',
  'bn': 'বাংলা',
  'ms': 'Bahasa Melayu',
};

/// 解析实际目标语种：显式选择优先；auto 时界面中文→简体、界面英文→
/// English、跟随系统时按系统语种映射（繁体地区→繁體，其余支持语种
/// 直达，不支持的回落 English，保证各国用户都有可用目标）。
String resolveTranslateTarget(
  String setting,
  String uiLanguage,
  String systemLanguageCode, [
  String systemCountryCode = '',
]) {
  if (setting != 'auto' && translateTargetOptions.containsKey(setting)) {
    return setting;
  }
  if (uiLanguage == 'zh') return 'zh-CN';
  // 界面已选具体语种（繁體/日/韩/德…）时翻译目标跟随界面语种。
  if (translateTargetOptions.containsKey(uiLanguage)) return uiLanguage;
  final code = systemLanguageCode.toLowerCase();
  if (code == 'zh') {
    return const {'TW', 'HK', 'MO'}.contains(systemCountryCode.toUpperCase())
        ? 'zh-TW'
        : 'zh-CN';
  }
  return translateTargetOptions.containsKey(code) ? code : 'en';
}

/// 按目标语种推荐的引擎链（多国特调核心）。
List<String> recommendedTranslateEngineOrder(String target) {
  if (target.startsWith('zh')) return List.of(defaultTranslateEngineOrder);
  if (target == 'ja' || target == 'ko') {
    // 日韩：微软/Google 质量与可达性优先；有道仅中文源时可用排最后。
    return [
      'microsoft',
      'google',
      'bing',
      'mozhi',
      'simply',
      'mymemory',
      'youdao',
    ];
  }
  // 英/德/法/西/葡/俄/阿/印/印尼/越/泰：国际多语种引擎优先，
  // 国内引擎（必应国内站/有道）对这些语向帮助小，靠后/跳过不白等。
  return [
    'google',
    'microsoft',
    'mozhi',
    'simply',
    'bing',
    'mymemory',
    'youdao',
  ];
}

/// 当前顺序是否仍是某套默认/推荐顺序（未被用户手动调过）。
bool isDefaultTranslateOrder(List<String> order) {
  bool eq(List<String> a) =>
      a.length == order.length &&
      List.generate(a.length, (i) => a[i] == order[i]).every((e) => e);
  return eq(defaultTranslateEngineOrder) ||
      eq(recommendedTranslateEngineOrder('ja')) ||
      eq(recommendedTranslateEngineOrder('en'));
}

/// 按配置解析实际引擎链：顺序去重补齐、去掉已关闭的。
/// 顺序未被手动调过时按目标语种特调；手动调过则尊重用户顺序。
List<String> resolveTranslateEngines(
  List<String> order,
  List<String> disabled, [
  String target = 'zh-CN',
]) {
  final effective = isDefaultTranslateOrder(order)
      ? recommendedTranslateEngineOrder(target)
      : order;
  final seen = <String>{};
  return [
    for (final id in [...effective, ...defaultTranslateEngineOrder])
      if (defaultTranslateEngineOrder.contains(id) &&
          seen.add(id) &&
          !disabled.contains(id))
        id,
  ];
}

class TranslateResult {
  const TranslateResult(this.text, this.engine);
  final String text;

  /// 实际命中的引擎名，界面如实标注来源。
  final String engine;
}

/// 是否以中文为主（中文字符占字母数字字符比例高）：是则无需翻译。
bool isMostlyChinese(String text) {
  var cjk = 0;
  var other = 0;
  for (final rune in text.runes) {
    if (rune >= 0x4E00 && rune <= 0x9FFF) {
      cjk++;
    } else if ((rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A)) {
      other++;
    }
  }
  if (cjk == 0) return false;
  return cjk >= other * 0.5;
}

/// 文本是否已以目标语种文字系统为主（是则无需翻译、不显示翻译按钮）。
/// 拉丁语种之间（英/德/法…）靠文字系统分不开：目标 English 时拉丁为主
/// 视为已是英文（仓库简介绝大多数英文）；目标德/法等时不误判、照常
/// 提供翻译（英文简介译德文正是所需）。
bool isMostlyTarget(String text, String target) {
  if (target.startsWith('zh')) return isMostlyChinese(text);
  var han = 0, kana = 0, hangul = 0, cyrillic = 0, arabic = 0;
  var devanagari = 0, thai = 0, latin = 0;
  for (final r in text.runes) {
    if (r >= 0x4E00 && r <= 0x9FFF) {
      han++;
    } else if (r >= 0x3040 && r <= 0x30FF) {
      kana++;
    } else if (r >= 0xAC00 && r <= 0xD7AF) {
      hangul++;
    } else if (r >= 0x0400 && r <= 0x04FF) {
      cyrillic++;
    } else if (r >= 0x0600 && r <= 0x06FF) {
      arabic++;
    } else if (r >= 0x0900 && r <= 0x097F) {
      devanagari++;
    } else if (r >= 0x0E00 && r <= 0x0E7F) {
      thai++;
    } else if ((r >= 0x41 && r <= 0x5A) || (r >= 0x61 && r <= 0x7A)) {
      latin++;
    }
  }
  final total =
      han + kana + hangul + cyrillic + arabic + devanagari + thai + latin;
  if (total == 0) return true; // 无字母（纯数字/符号）不用译
  bool dominant(int n) => n >= total * 0.5;
  return switch (target) {
    'ja' => kana > 0 && dominant(kana + han),
    'ko' => dominant(hangul),
    'ru' => dominant(cyrillic),
    'ar' => dominant(arabic),
    'hi' => dominant(devanagari),
    'th' => dominant(thai),
    'en' => dominant(latin),
    _ => false, // 德/法/西/葡/印尼/越：拉丁分不开，不误判
  };
}

/// 按文字系统粗判源语（MyMemory 需 langpair、有道需语向时用）。
String detectSourceLanguage(String text) {
  if (RegExp(r'[\u3040-\u30FF]').hasMatch(text)) return 'ja';
  if (RegExp(r'[\uAC00-\uD7AF]').hasMatch(text)) return 'ko';
  if (RegExp(r'[\u0400-\u04FF]').hasMatch(text)) return 'ru';
  if (RegExp(r'[\u0600-\u06FF]').hasMatch(text)) return 'ar';
  if (RegExp(r'[\u0900-\u097F]').hasMatch(text)) return 'hi';
  if (RegExp(r'[\u0E00-\u0E7F]').hasMatch(text)) return 'th';
  if (isMostlyChinese(text)) return 'zh-CN';
  return 'en';
}

/// 按段落/句子切分到不超过 [maxChars] 的分片，保留段落换行结构。
List<String> chunkText(String text, int maxChars) {
  final chunks = <String>[];
  var current = StringBuffer();
  void flush() {
    final s = current.toString().trim();
    if (s.isNotEmpty) chunks.add(s);
    current = StringBuffer();
  }

  for (final paragraph in text.split('\n')) {
    final p = paragraph.trim();
    if (p.isEmpty) continue;
    if (p.length > maxChars) {
      flush();
      // 长段落按句号/空格硬切。
      var rest = p;
      while (rest.length > maxChars) {
        var cut = rest.lastIndexOf('. ', maxChars);
        if (cut < maxChars ~/ 2) cut = rest.lastIndexOf(' ', maxChars);
        if (cut < maxChars ~/ 2) cut = maxChars;
        chunks.add(rest.substring(0, cut + 1).trim());
        rest = rest.substring(cut + 1).trim();
      }
      if (rest.isNotEmpty) chunks.add(rest);
      continue;
    }
    if (current.length + p.length + 1 > maxChars) flush();
    if (current.isNotEmpty) current.write('\n');
    current.write(p);
  }
  flush();
  return chunks;
}

/// 自动换源排序：上次成功引擎优先，其余按配置顺序；刚失败进入
/// 冷却的引擎排到最后（仍保留兜底，不永久禁用）。纯函数便于回归测试。
///
/// 有打开软件时后台测速结果（[latencyMs]，引擎 id -> 毫秒）时，
/// 未冷却引擎按测速快慢排、优先用最快的；测速未通/未测的排在
/// 已测通之后（上次成功者靠前，证明刚能用），冷却的仍排最后。
/// 无测速数据时保持旧口径（上次成功优先）。
List<String> orderTranslateEnginesForAutoSwitch(
  List<String> enabled, {
  String? lastSuccessful,
  Set<String> coolingDown = const {},
  Map<String, int> latencyMs = const {},
}) {
  if (latencyMs.isEmpty) {
    final head = <String>[
      if (lastSuccessful != null && enabled.contains(lastSuccessful))
        lastSuccessful,
    ];
    final rest = enabled.where((id) => !head.contains(id)).toList();
    return [
      ...head,
      ...rest.where((id) => !coolingDown.contains(id)),
      ...rest.where(coolingDown.contains),
    ];
  }
  int rank(String id) {
    final ms = latencyMs[id];
    if (ms != null) return ms;
    // 未测通：排已测通之后；上次成功刚证明能用，排未测通最前。
    return id == lastSuccessful ? 1 << 29 : 1 << 30;
  }

  List<String> sorted(Iterable<String> ids) {
    final list = ids.toList();
    // 带原下标做稳定排序，同速/同未测保持配置顺序。
    final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
    indexed.sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  return [
    ...sorted(enabled.where((id) => !coolingDown.contains(id))),
    ...sorted(enabled.where(coolingDown.contains)),
  ];
}

class Translator {
  Translator._();
  static final Translator instance = Translator._();

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'GitApps/1.5.1.4 (iOS)';

  /// 内存缓存（LRU，上限 2000 条）：原文 -> 译文。网页导航/按钮
  /// 等重复文案跨页复用，不重复联网；旧上限 300 条整页翻译一轮
  /// 就被冲掉、翻回上一页又要重译。
  final Map<String, TranslateResult> _cache = {};
  static const _cacheCap = 2000;

  void _cachePut(String key, TranslateResult result) {
    _cache.remove(key);
    _cache[key] = result;
    while (_cache.length > _cacheCap) {
      _cache.remove(_cache.keys.first);
    }
  }

  TranslateResult? _cacheGet(String key) {
    final hit = _cache.remove(key);
    if (hit == null) return null;
    _cache[key] = hit; // 命中移到队尾（LRU）
    return hit;
  }

  /// 查单段缓存（网页分批前先剔除已译段，只送未译的联网）。
  TranslateResult? cachedSegment(String text) =>
      _cacheGet('$_target\u0000${text.trim()}');

  /// 回填单段缓存（网页拼批译完后逐段存，下次同文案零联网）。
  void rememberSegment(String text, TranslateResult result) {
    if (result.engine == '原文' || result.text.trim().isEmpty) return;
    _cachePut('$_target\u0000${text.trim()}', result);
  }

  /// 必应会话参数缓存：旧实现每段翻译都先整页下载翻译页 HTML
  /// 取 IG/IID/令牌再 POST，慢网下光会话页就占一半以上耗时。
  /// 会话 10 分钟内复用、并发去重；POST 失败即失效重取。
  final Map<
    String,
    ({String ig, String iid, String key, String token, DateTime at})
  >
  _bingSessions = {};
  final Map<
    String,
    Future<({String ig, String iid, String key, String token, DateTime at})>
  >
  _bingSessionInFlight = {};

  /// 微软令牌缓存（5 分钟、并发去重），不再每段先取一次令牌。
  String? _msToken;
  DateTime? _msTokenAt;
  Future<String>? _msTokenInFlight;

  /// 预热：浏览器打开/翻译开启时后台先取首选引擎的会话/令牌，
  /// 与页面加载并行，真正翻译时省掉首段的会话往返。失败静默，
  /// 正式翻译时自动换源兜底，不假装已就绪。
  /// 各引擎实际尝试顺序：冷却排后；未手动调过顺序时按打开软件
  /// 后台测速快慢优先最快的，手动调过顺序则尊重用户顺序
  /// （只保留上次成功优先/冷却排后的自动换源）。
  List<String> _orderedEngines(List<String> enabled) {
    final now = DateTime.now();
    final cooling = _engineCooldownUntil.entries
        .where((e) => e.value.isAfter(now))
        .map((e) => e.key)
        .toSet();
    return orderTranslateEnginesForAutoSwitch(
      enabled,
      lastSuccessful: _lastSuccessfulEngine,
      coolingDown: cooling,
      latencyMs: isDefaultTranslateOrder(_order) ? _latencyMs : const {},
    );
  }

  void warmUp() {
    final enabled = resolveTranslateEngines(_order, _disabled, _target);
    if (enabled.isEmpty) return;
    final first = _orderedEngines(enabled).first;
    if (first == 'bing') {
      _bingSession(_target.startsWith('zh') ? 'cn.bing.com' : 'www.bing.com')
          .then((_) {}, onError: (_) {});
    } else if (first == 'microsoft') {
      _microsoftToken().then((_) {}, onError: (_) {});
    }
  }

  /// 同文并发去重 + 全局并发上限（6 路）：自动翻译全界面时列表
  /// 卡片/标签会同时发起很多请求，排队限流防打爆免费引擎；
  /// 3 路时网页整页批次排队过久、体感极慢，故放宽到 6 路。
  final Map<String, Future<TranslateResult>> _inFlight = {};
  int _running = 0;
  final List<Completer<void>> _waiters = [];

  Future<void> _acquire() async {
    if (_running < 6) {
      _running++;
      return;
    }
    final c = Completer<void>();
    _waiters.add(c);
    await c.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete(); // 名额直接转交，_running 不变
    } else {
      _running--;
    }
  }

  /// 自动换源健康状态：成功引擎下次优先；失败引擎短暂冷却排后，
  /// 避免每段网页文字都先白等同一个坏源超时。
  String? _lastSuccessfulEngine;
  final Map<String, DateTime> _engineCooldownUntil = {};

  /// 打开软件时后台测速结果：引擎 id -> 短句真翻译耗时毫秒。
  /// 只收测通的；测不通的不在表里、排序靠后。状态层持久化，
  /// 下次打开先按旧测速排、本轮重测完再更新。
  Map<String, int> _latencyMs = {};
  Map<String, int> get latencyMs => Map.unmodifiable(_latencyMs);

  /// 载入上次测速结果（仅收已知引擎的正数毫秒）。
  void restoreLatencyMs(Map<String, int> saved) {
    _latencyMs = {
      for (final e in saved.entries)
        if (defaultTranslateEngineOrder.contains(e.key) && e.value > 0)
          e.key: e.value,
    };
  }

  Future<Map<String, int>>? _probeInFlight;

  /// 后台测速各类翻译：已开启引擎并发各译一句短探针到当前目标
  /// 语种并计时（真翻译往返，含必应会话/微软令牌首取，顺带把
  /// 会话预热好），单引擎 8 秒封顶；测通记毫秒、测不通不记。
  /// 结果即时用于排序（未手动调顺序时优先最快），并返回供持久化。
  /// 探针译文不入翻译缓存、不冒充用户翻译；失败静默不报错。
  Future<Map<String, int>> probeEngineSpeeds() {
    final pending = _probeInFlight;
    if (pending != null) return pending;
    final future = () async {
      final enabled = resolveTranslateEngines(
        _order,
        _disabled,
        _target,
      ).where((id) => !(id == 'youdao' && _target == 'zh-TW')).toList();
      if (enabled.isEmpty) return <String, int>{};
      // 探针源语与目标错开：译中文用英文探针，其余用中文探针
      // （有道中文源语向也能测，不合语向的引擎如实测不通靠后）。
      final probe = _target.startsWith('zh')
          ? 'Hello world, speed test.'
          : '你好世界，速度测试。';
      final runners = _runners();
      final results = <String, int>{};
      await Future.wait([
        for (final id in enabled)
          () async {
            final watch = Stopwatch()..start();
            try {
              final out = await runners[id]!(
                probe,
                _target,
              ).timeout(const Duration(seconds: 8));
              if (out.trim().isEmpty) return;
              results[id] = watch.elapsedMilliseconds < 1
                  ? 1
                  : watch.elapsedMilliseconds;
            } catch (_) {
              // 测不通不记毫秒：排序自动靠后，正式翻译仍保留兜底。
            }
          }(),
      ]);
      _latencyMs = results;
      return Map<String, int>.of(results);
    }();
    _probeInFlight = future;
    return future.whenComplete(() => _probeInFlight = null);
  }

  Map<String, Future<String> Function(String, String)> _runners() => {
    'bing': _bing,
    'youdao': _youdao,
    'microsoft': _microsoft,
    'google': _google,
    'mozhi': _mozhi,
    'simply': _simply,
    'mymemory': _myMemory,
  };

  List<String> _order = List.of(defaultTranslateEngineOrder);
  List<String> _disabled = const [];
  String _target = 'zh-CN';

  /// 当前实际目标语种（设置 auto 已在状态层解析为具体语种）。
  String get target => _target;
  String get targetLabel => translateTargetOptions[_target] ?? _target;

  /// 设置页真配置：引擎顺序/开关/目标语种，改动即时生效并清缓存
  /// 防旧语种译文冒充。
  void configure(
    List<String> order,
    List<String> disabled, {
    String target = 'zh-CN',
  }) {
    _order = List.of(order);
    _disabled = List.of(disabled);
    // 测速是按目标语向测的：换目标语种旧测速作废，下次打开重测；
    // 只改顺序/开关不作废（各引擎耗时仍有效）。
    if (_target != target) _latencyMs = {};
    _target = target;
    _cache.clear();
    _lastSuccessfulEngine = null;
    _engineCooldownUntil.clear();
    _bingSessions.clear();
    _msToken = null;
    _msTokenAt = null;
  }

  static const _mozhiInstances = [
    'mozhi.adminforge.de',
    'translate.projectsegfau.lt',
    'mozhi.ducks.party',
  ];
  static const _simplyInstances = [
    'simplytranslate.org',
    'simplytranslate.pussthecat.org',
  ];

  /// 翻译到目标语种（缺省用设置解析出的目标；翻译搜索固定译英文
  /// 扩展时显式传 'en'）。已是目标语种为主直接返回原文。
  /// [force] 界面文案运行时翻译用：跳过「已是目标语种」粗判
  /// （简体译繁體、拉丁语种互译靠文字系统分不开，粗判会误放行）。
  Future<TranslateResult> translate(
    String text, {
    String? target,
    bool force = false,
  }) async {
    final to = target ?? _target;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const TranslateResult('', '原文');
    if (!force && isMostlyTarget(trimmed, to)) {
      return TranslateResult(trimmed, '原文');
    }
    final cacheKey = '$to\u0000$trimmed';
    final cached = _cacheGet(cacheKey);
    if (cached != null) return cached;
    final pending = _inFlight[cacheKey];
    if (pending != null) return pending;
    final future = _translateQueued(trimmed, to, cacheKey);
    _inFlight[cacheKey] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(cacheKey);
    }
  }

  Future<TranslateResult> _translateQueued(
    String trimmed,
    String to,
    String cacheKey,
  ) async {
    await _acquire();
    try {
      return await _translateNow(trimmed, to, cacheKey);
    } finally {
      _release();
    }
  }

  Future<TranslateResult> _translateNow(
    String trimmed,
    String to,
    String cacheKey,
  ) async {
    final errors = <String>[];
    // 引擎链按目标语种特调（手动顺序优先）、跳过已关闭：
    // 每环整段翻译，失败/不合语向切下一环。
    final runners = _runners();
    // 有道 AUTO 只回简体：译繁體时先剔除，防简体译文冒充繁體入缓存。
    final enabled = resolveTranslateEngines(
      _order,
      _disabled,
      to,
    ).where((id) => !(id == 'youdao' && to == 'zh-TW')).toList();
    if (enabled.isEmpty) {
      throw TranslateException(
        tr(
          '翻译引擎已全部关闭，请在设置「翻译」里开启至少一个',
          'All translation engines have been closed. Please enable at least one in the settings "Translation"',
        ),
      );
    }
    final ordered = _orderedEngines(enabled);
    // 单源总时限：短段（网页/卡片）8 秒无果即自动换源，不再逐源
    // 白等 20 秒；长文按长度放宽、上限 30 秒。
    final perEngineTimeout = Duration(
      seconds: (8 + (trimmed.length / 1000).ceil() * 4).clamp(8, 30),
    );
    for (final id in ordered) {
      final name = translateEngineLabels[id] ?? id;
      try {
        final out = await runners[id]!(trimmed, to).timeout(perEngineTimeout);
        if (out.trim().isEmpty)
          throw TranslateException(tr('返回为空', 'Returns empty'));
        _lastSuccessfulEngine = id;
        _engineCooldownUntil.remove(id);
        final result = TranslateResult(out.trim(), name);
        _cachePut(cacheKey, result);
        return result;
      } catch (e) {
        // 语向不支持不是源故障，不冷却；其余失败/超时冷却 90 秒，
        // 本次立即切下一源，后续段落也不再先撞坏源。
        final msg = '$e';
        if (!msg.contains('不支持该语向') &&
            !msg.contains('not supported') &&
            !msg.contains('源语与目标相同') &&
            !msg.contains('same as the target')) {
          _engineCooldownUntil[id] = DateTime.now().add(
            const Duration(seconds: 90),
          );
          if (_lastSuccessfulEngine == id) _lastSuccessfulEngine = null;
        }
        errors.add('$name：$e');
      }
    }
    throw TranslateException(
      tr(
        '翻译失败，免费引擎均不可用（${errors.join('；')}）',
        'Translation failed, no free engines are available (${errors.join('；')})',
      ),
    );
  }

  /// 兼容旧调用：译到当前目标语种（不再写死中文）。
  Future<TranslateResult> toChinese(String text) => translate(text);

  Future<String> _getJson(Uri uri) async {
    final request = await _client.getUrl(uri);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close().timeout(const Duration(seconds: 20));
    final body = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw TranslateException('HTTP ${response.statusCode}');
    }
    return body;
  }

  Future<String> _post(
    Uri uri,
    String body,
    String contentType, {
    Map<String, String> headers = const {},
  }) async {
    final request = await _client.postUrl(uri);
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    headers.forEach(request.headers.set);
    request.write(body);
    final response = await request.close().timeout(const Duration(seconds: 20));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw TranslateException('HTTP ${response.statusCode}');
    }
    return text;
  }

  /// 取必应会话（缓存 10 分钟、并发只发一次请求）。
  Future<({String ig, String iid, String key, String token, DateTime at})>
  _bingSession(String host) {
    final cached = _bingSessions[host];
    if (cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 10)) {
      return Future.value(cached);
    }
    final pending = _bingSessionInFlight[host];
    if (pending != null) return pending;
    final future = () async {
      final pageReq = await _client.getUrl(Uri.https(host, '/translator'));
      pageReq.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1',
      );
      final pageResp = await pageReq.close().timeout(
        const Duration(seconds: 20),
      );
      final html = await pageResp.transform(utf8.decoder).join();
      final ig = RegExp(r'IG:"([^"]+)"').firstMatch(html)?.group(1);
      final iid =
          RegExp(r'data-iid="([^"]+)"').firstMatch(html)?.group(1) ??
          'translator.5028';
      final helper = RegExp(
        r'params_AbusePreventionHelper\s*=\s*\[(\d+),"([^"]+)"',
      ).firstMatch(html);
      if (ig == null || helper == null) {
        throw TranslateException(
          tr('会话参数获取失败', 'Failed to obtain session parameters'),
        );
      }
      final session = (
        ig: ig,
        iid: iid,
        key: helper.group(1)!,
        token: helper.group(2)!,
        at: DateTime.now(),
      );
      _bingSessions[host] = session;
      return session;
    }();
    _bingSessionInFlight[host] = future;
    return future.whenComplete(() => _bingSessionInFlight.remove(host));
  }

  /// 必应国内版：会话参数缓存复用（见 [_bingSession]），只 POST 翻译。
  Future<String> _bing(String text, String target) async {
    // 译中文走国内站（国内直连）；其他语种走国际站，避免国内站
    // 对外语目标限流/回落。
    final host = target.startsWith('zh') ? 'cn.bing.com' : 'www.bing.com';
    final session = await _bingSession(host);
    final parts = <String>[];
    for (final chunk in chunkText(text, 900)) {
      final uri = Uri.https(host, '/ttranslatev3', {
        'isVertical': '1',
        'IG': session.ig,
        'IID': '${session.iid}.1',
      });
      final body = Uri(
        queryParameters: {
          'fromLang': 'auto-detect',
          'to': target == 'zh-CN'
              ? 'zh-Hans'
              : target == 'zh-TW'
              ? 'zh-Hant'
              : target,
          'text': chunk,
          'token': session.token,
          'key': session.key,
        },
      ).query;
      final String raw;
      try {
        raw = await _post(uri, body, 'application/x-www-form-urlencoded');
      } catch (_) {
        _bingSessions.remove(host); // 会话可能已失效，下次重取
        rethrow;
      }
      final decoded = jsonDecode(raw);
      String? out;
      if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        final tr = (decoded.first as Map)['translations'];
        if (tr is List && tr.isNotEmpty && tr.first is Map) {
          out = (tr.first as Map)['text'] as String?;
        }
      }
      if (out == null || out.trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(out);
    }
    return parts.join('\n');
  }

  /// 有道翻译免钥匙端点（国内直连）。仅中文互译语向：目标中文用
  /// AUTO；源中文译英/日/韩/法/俄/西用对应语向；其余语向如实
  /// 抛错跳过，不拿错语向译文冒充。
  Future<String> _youdao(String text, String target) async {
    const fromChinese = {
      'en': 'ZH_CN2EN',
      'ja': 'ZH_CN2JA',
      'ko': 'ZH_CN2KR',
      'fr': 'ZH_CN2FR',
      'ru': 'ZH_CN2RU',
      'es': 'ZH_CN2SP',
    };
    final String type;
    if (target.startsWith('zh')) {
      type = 'AUTO';
    } else if (isMostlyChinese(text) && fromChinese.containsKey(target)) {
      type = fromChinese[target]!;
    } else {
      throw TranslateException(
        tr('不支持该语向', 'This language direction is not supported'),
      );
    }
    final parts = <String>[];
    for (final chunk in chunkText(text, 800)) {
      final uri = Uri.https('fanyi.youdao.com', '/translate', {
        'doctype': 'json',
        'type': type,
        'i': chunk,
      });
      final decoded = jsonDecode(await _getJson(uri));
      final result = decoded is Map ? decoded['translateResult'] : null;
      if (result is! List || result.isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      final buf = StringBuffer();
      for (final row in result) {
        if (row is List) {
          for (final seg in row) {
            if (seg is Map && seg['tgt'] is String) buf.write(seg['tgt']);
          }
        }
        buf.write('\n');
      }
      if (buf.toString().trim().isEmpty)
        throw TranslateException(tr('响应为空', 'Empty response'));
      parts.add(buf.toString().trim());
    }
    return parts.join('\n');
  }

  /// 微软 Edge 翻译：免钥匙令牌 + 官方翻译 API（令牌端点可能停用，失败切下一环）。
  /// 取微软令牌（缓存 5 分钟、并发只发一次请求）。
  Future<String> _microsoftToken() {
    final cached = _msToken;
    final at = _msTokenAt;
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 5)) {
      return Future.value(cached);
    }
    final pending = _msTokenInFlight;
    if (pending != null) return pending;
    final future = () async {
      final token = (await _getJson(
        Uri.https('edge.microsoft.com', '/translate/auth'),
      )).trim();
      if (token.isEmpty || token.length < 20) {
        throw TranslateException(tr('令牌获取失败', 'Token acquisition failed'));
      }
      _msToken = token;
      _msTokenAt = DateTime.now();
      return token;
    }();
    _msTokenInFlight = future;
    return future.whenComplete(() => _msTokenInFlight = null);
  }

  Future<String> _microsoft(String text, String target) async {
    final token = await _microsoftToken();
    final parts = <String>[];
    for (final chunk in chunkText(text, 1500)) {
      final uri = Uri.https(
        'api-edge.cognitive.microsofttranslator.com',
        '/translate',
        {
          'api-version': '3.0',
          'to': target == 'zh-CN'
              ? 'zh-Hans'
              : target == 'zh-TW'
              ? 'zh-Hant'
              : target,
        },
      );
      final String raw;
      try {
        raw = await _post(
          uri,
          jsonEncode([
            {'Text': chunk},
          ]),
          'application/json',
          headers: {'Authorization': 'Bearer $token'},
        );
      } catch (_) {
        _msToken = null; // 令牌可能已失效，下次重取
        _msTokenAt = null;
        rethrow;
      }
      final decoded = jsonDecode(raw);
      String? out;
      if (decoded is List && decoded.isNotEmpty && decoded.first is Map) {
        final tr = (decoded.first as Map)['translations'];
        if (tr is List && tr.isNotEmpty && tr.first is Map) {
          out = (tr.first as Map)['text'] as String?;
        }
      }
      if (out == null || out.trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(out);
    }
    return parts.join('\n');
  }

  Future<String> _google(String text, String target) async {
    final parts = <String>[];
    for (final chunk in chunkText(text, 1200)) {
      final uri = Uri.https('translate.googleapis.com', '/translate_a/single', {
        'client': 'gtx',
        'sl': 'auto',
        'tl': target,
        'dt': 't',
        'q': chunk,
      });
      final decoded = jsonDecode(await _getJson(uri));
      // 结构：[[["译文","原文",...],...],null,"en",...]
      if (decoded is! List || decoded.isEmpty || decoded.first is! List) {
        throw TranslateException(tr('响应格式异常', 'Response format exception'));
      }
      final buf = StringBuffer();
      for (final seg in decoded.first as List) {
        if (seg is List && seg.isNotEmpty && seg.first is String) {
          buf.write(seg.first as String);
        }
      }
      if (buf.isEmpty) throw TranslateException(tr('响应为空', 'Empty response'));
      parts.add(buf.toString());
    }
    return parts.join('\n');
  }

  Future<String> _mozhi(String text, String target) async {
    Object? lastError;
    for (final host in _mozhiInstances) {
      try {
        final parts = <String>[];
        for (final chunk in chunkText(text, 1000)) {
          final uri = Uri.https(host, '/api/translate', {
            'engine': 'google',
            'from': 'auto',
            'to': target,
            'text': chunk,
          });
          final decoded = jsonDecode(await _getJson(uri));
          final translated = decoded is Map ? decoded['translated-text'] : null;
          if (translated is! String || translated.trim().isEmpty) {
            throw TranslateException(tr('响应为空', 'Empty response'));
          }
          parts.add(translated);
        }
        return parts.join('\n');
      } catch (e) {
        lastError = e;
      }
    }
    throw TranslateException('$lastError');
  }

  Future<String> _simply(String text, String target) async {
    Object? lastError;
    for (final host in _simplyInstances) {
      try {
        final parts = <String>[];
        for (final chunk in chunkText(text, 1000)) {
          final uri = Uri.https(host, '/api/translate/', {
            'engine': 'google',
            'from': 'auto',
            'to': target,
            'text': chunk,
          });
          final decoded = jsonDecode(await _getJson(uri));
          final translated = decoded is Map ? decoded['translated_text'] : null;
          if (translated is! String || translated.trim().isEmpty) {
            throw TranslateException(tr('响应为空', 'Empty response'));
          }
          parts.add(translated);
        }
        return parts.join('\n');
      } catch (e) {
        lastError = e;
      }
    }
    throw TranslateException('$lastError');
  }

  Future<String> _myMemory(String text, String target) async {
    // MyMemory 需源语：按文字系统粗判（拉丁源默认英文，仓库场景
    // 绝大多数如此）；源=目标时不送。
    final source = detectSourceLanguage(text);
    if (source == target)
      throw TranslateException(
        tr('源语与目标相同', 'The source language is the same as the target language'),
      );
    final parts = <String>[];
    // 匿名单请求约 500 字节，小分片；每日额度有限，只作兜底。
    for (final chunk in chunkText(text, 150)) {
      final uri = Uri.https('api.mymemory.translated.net', '/get', {
        'q': chunk,
        'langpair': '$source|$target',
      });
      final decoded = jsonDecode(await _getJson(uri));
      final status = decoded is Map ? decoded['responseStatus'] : null;
      if (status != null && '$status' != '200') {
        throw TranslateException(
          tr('翻译服务返回错误', 'Translation service returned an error'),
        );
      }
      final data = decoded is Map ? decoded['responseData'] : null;
      final translated = data is Map ? data['translatedText'] : null;
      if (translated is! String || translated.trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      // 超额时 HTTP 200 返回警告文案，不能当译文显示。
      if (translated.contains('MYMEMORY WARNING') ||
          translated.contains('QUERY LENGTH LIMIT')) {
        throw TranslateException(
          tr('免费额度已用完', 'Free quota has been exhausted'),
        );
      }
      parts.add(translated);
    }
    return parts.join('\n');
  }
}
