// GitApps Windows rewrite · 翻译纯逻辑（逐函数审阅见 REUSE-AUDIT-tra.md）
// 只含目标语言判定/缓存键与 LRU/引擎链序/节点健康/凭据形态拦截，
// 不含任何网络引擎实现（_bing/_google 等未审不迁，后续域接入）。
// 与旧版差异：去掉 l10n tr() 依赖（文案归 UI 层），失败分类改枚举。
library;

import 'dart:async';

/// 翻译目标语言（auto=跟随界面语言）。标签用母语名。
const translateTargetOptions = <String, String>{
  'auto': 'auto',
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

/// 解析实际目标语种：显式选择优先；auto 跟随界面语言；
/// 界面 system/不支持时回落系统语种，再不支持回落 English。
/// Windows 桌面同样适用：界面语言与系统区域由调用方传入。
String resolveTranslateTarget(
  String setting,
  String uiLanguage,
  String systemLanguageCode, [
  String systemCountryCode = '',
]) {
  if (setting != 'auto' && translateTargetOptions.containsKey(setting)) {
    return setting;
  }
  final ui = uiLanguage.trim();
  if (ui == 'zh') return 'zh-CN';
  if (translateTargetOptions.containsKey(ui) && ui != 'auto') return ui;
  final code = systemLanguageCode.toLowerCase();
  if (code == 'zh') {
    return const {'TW', 'HK', 'MO'}.contains(systemCountryCode.toUpperCase())
        ? 'zh-TW'
        : 'zh-CN';
  }
  if (translateTargetOptions.containsKey(code) && code != 'auto') return code;
  return 'en';
}

/// 默认引擎链（有道/微软死线已移出，观察节点排链尾兜底）。
const defaultTranslateEngineOrder = <String>[
  'bing',
  'google',
  'mozhi',
  'simply',
  'mymemory',
  'volcano',
  'transmart',
  'lingva',
];
const observationTranslateEngines = <String>{'volcano', 'transmart', 'lingva'};
const deadTranslateEngines = <String>{'youdao', 'microsoft'};
const allTranslateEngines = <String>[
  ...defaultTranslateEngineOrder,
  'youdao',
  'microsoft',
];
const deadTranslateEndpoints = <String>{
  'fanyi.youdao.com/translate',
  'edge.microsoft.com/translate/auth',
};

const legacyDefaultTranslateOrders = <List<String>>[
  [
    'bing', 'youdao', 'microsoft', 'google', 'mozhi',
    'simply', 'mymemory', 'volcano', 'transmart', 'lingva',
  ],
  [
    'microsoft', 'google', 'bing', 'mozhi', 'simply',
    'mymemory', 'youdao', 'volcano', 'transmart', 'lingva',
  ],
  [
    'google', 'microsoft', 'mozhi', 'simply', 'bing',
    'mymemory', 'youdao', 'volcano', 'transmart', 'lingva',
  ],
];

bool _listEq(List<String> a, List<String> b) =>
    a.length == b.length &&
    List.generate(a.length, (i) => a[i] == b[i]).every((e) => e);

bool isLegacyDefaultTranslateOrder(List<String> order) =>
    legacyDefaultTranslateOrders.any((legacy) => _listEq(legacy, order));

/// 按目标语种推荐的引擎链（多国特调）。
List<String> recommendedTranslateEngineOrder(String target) {
  if (target.startsWith('zh')) return List.of(defaultTranslateEngineOrder);
  if (target == 'ja' || target == 'ko') {
    return const [
      'google', 'bing', 'mozhi', 'simply',
      'mymemory', 'volcano', 'transmart', 'lingva',
    ];
  }
  return const [
    'google', 'mozhi', 'simply', 'bing',
    'mymemory', 'volcano', 'transmart', 'lingva',
  ];
}

bool isDefaultTranslateOrder(List<String> order) =>
    _listEq(order, defaultTranslateEngineOrder) ||
    _listEq(order, recommendedTranslateEngineOrder('ja')) ||
    _listEq(order, recommendedTranslateEngineOrder('en')) ||
    isLegacyDefaultTranslateOrder(order);

/// 按配置解析实际引擎链：未手动调过按目标特调，手动尊重用户顺序；
/// 去重、补齐默认链、去掉已关闭与未知 id。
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
      if (allTranslateEngines.contains(id) &&
          seen.add(id) &&
          !disabled.contains(id))
        id,
  ];
}

/// 自动换源排序：无测速时上次成功优先、冷却排后；有测速时
/// 未冷却按测速快慢排（未测通排已测通后、上次成功居未测通首），
/// 冷却仍排最后。稳定排序，同速保持配置顺序。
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
    return id == lastSuccessful ? 1 << 29 : 1 << 30;
  }

  List<String> sorted(Iterable<String> ids) {
    final list = ids.toList();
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

class TranslateResult {
  const TranslateResult(this.text, this.engine);
  final String text;
  final String engine;
}

/// 缓存键：目标语种 + NUL + 去空白原文（旧版同口径，目标变化
/// 自然 miss，不串语种）。凭据形态文本永不生成可用缓存键。
String? translateCacheKey(String target, String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || looksLikeCredentialText(trimmed)) return null;
  return '$target\u0000$trimmed';
}

/// 翻译结果 LRU 缓存（纯逻辑）：上限默认 2000，命中移队尾；
/// 空译文、原文结果、凭据形态原文不入缓存。
class TranslateCache {
  TranslateCache({this.cap = 2000});
  final int cap;
  final Map<String, TranslateResult> _cache = {};
  int get length => _cache.length;

  TranslateResult? get(String target, String text) {
    final key = translateCacheKey(target, text);
    if (key == null) return null;
    final hit = _cache.remove(key);
    if (hit == null) return null;
    _cache[key] = hit;
    return hit;
  }

  void put(String target, String text, TranslateResult result) {
    if (result.engine == '原文' || result.text.trim().isEmpty) return;
    final key = translateCacheKey(target, text);
    if (key == null) return;
    _cache.remove(key);
    _cache[key] = result;
    while (_cache.length > cap) {
      _cache.remove(_cache.keys.first);
    }
  }

  void clear() => _cache.clear();
}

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

/// 文本是否已以目标语种文字系统为主（是则无需翻译）。
/// 拉丁语种之间分不开：目标 en 时拉丁为主视为英文，目标
/// 德/法等不误判、照常提供翻译。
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
  if (total == 0) return true;
  bool dominant(int n) => n >= total * 0.5;
  return switch (target) {
    'ja' => kana > 0 && dominant(kana + han),
    'ko' => dominant(hangul),
    'ru' => dominant(cyrillic),
    'ar' => dominant(arabic),
    'hi' => dominant(devanagari),
    'th' => dominant(thai),
    'en' => dominant(latin),
    _ => false,
  };
}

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

/// 按段落/句子切分到不超过 [maxChars] 的分片。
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

class TranslateActivity {
  const TranslateActivity({this.pending = 0, this.failed = false});
  final int pending;
  final bool failed;
  bool get translating => pending > 0;
}

enum TranslateButtonState { translating, failedRetry, showOriginal, translate }

TranslateButtonState resolveTranslateButtonState({
  required bool enabled,
  required TranslateActivity activity,
}) {
  if (enabled && activity.translating) {
    return TranslateButtonState.translating;
  }
  if (enabled && activity.failed) return TranslateButtonState.failedRetry;
  return enabled
      ? TranslateButtonState.showOriginal
      : TranslateButtonState.translate;
}

/// 节点健康（EWMA 延迟 + 成功率）。
class TranslateNodeHealth {
  const TranslateNodeHealth({
    this.ewmaMs = 0,
    this.successRate = 1,
    this.samples = 0,
    this.consecutiveSuccess = 0,
    this.consecutiveFail = 0,
  });
  final double ewmaMs;
  final double successRate;
  final int samples;
  final int consecutiveSuccess;
  final int consecutiveFail;

  TranslateNodeHealth record({required bool ok, required int ms}) {
    const a = 0.3;
    return TranslateNodeHealth(
      ewmaMs: samples == 0 || ms <= 0 ? ewmaMs : ewmaMs * (1 - a) + ms * a,
      successRate: samples == 0
          ? (ok ? 1 : 0)
          : successRate * (1 - a) + (ok ? a : 0),
      samples: samples + 1,
      consecutiveSuccess: ok ? consecutiveSuccess + 1 : 0,
      consecutiveFail: ok ? 0 : consecutiveFail + 1,
    );
  }

  Map<String, Object?> toJson() => {
    'ewmaMs': ewmaMs,
    'successRate': successRate,
    'samples': samples,
    'cs': consecutiveSuccess,
    'cf': consecutiveFail,
  };

  static TranslateNodeHealth? fromJson(Object? j) {
    if (j is! Map) return null;
    double d(Object? v) => v is num ? v.toDouble() : 0;
    int i(Object? v) => v is num ? v.toInt() : 0;
    return TranslateNodeHealth(
      ewmaMs: d(j['ewmaMs']),
      successRate: d(j['successRate']).clamp(0, 1),
      samples: i(j['samples']),
      consecutiveSuccess: i(j['cs']),
      consecutiveFail: i(j['cf']),
    );
  }
}

/// 选线评分越低越优先；观察节点未连续成功 3 次前排链尾。
double translateNodeScore(
  String id, {
  TranslateNodeHealth? health,
  int? latencyMs,
}) {
  final base = (health != null && health.ewmaMs > 0)
      ? health.ewmaMs
      : (latencyMs?.toDouble() ?? 2500);
  final rate = health?.successRate ?? 1;
  var score = base / (rate < 0.1 ? 0.1 : rate);
  if (observationTranslateEngines.contains(id) &&
      (health?.consecutiveSuccess ?? 0) < 3) {
    score += 100000;
  }
  return score;
}

/// 熔断冷却：90 秒起指数退避、封顶 15 分钟。
Duration translateCircuitCooldown(int consecutiveFail) {
  final shift = (consecutiveFail - 1).clamp(0, 4);
  final seconds = 90 << shift;
  return Duration(seconds: seconds > 900 ? 900 : seconds);
}

/// 并行节点分配：非观察候选里选负载最少者，同负载按顺序。
String pickTranslateNode(List<String> ordered, Map<String, int> inUse) {
  final live = ordered
      .where((id) => id != 'ai' && !observationTranslateEngines.contains(id))
      .toList();
  final pool = live.isEmpty ? ordered : live;
  var best = pool.first;
  for (final id in pool.skip(1)) {
    if ((inUse[id] ?? 0) < (inUse[best] ?? 0)) best = id;
  }
  return best;
}

enum TranslateFailureKind {
  rateLimited,
  quotaExhausted,
  timeout,
  network,
  serviceError,
  unavailable,
}

/// 失败分类（枚举版，文案归 UI 层本地化）。
TranslateFailureKind translateEngineFailureKind(Object e) {
  final s = '$e';
  if (s.contains('429') || s.contains('限流') || s.contains('rate limit')) {
    return TranslateFailureKind.rateLimited;
  }
  if (s.contains('额度') || s.contains('quota') || s.contains('Quota')) {
    return TranslateFailureKind.quotaExhausted;
  }
  if (s.contains('Timeout') || s.contains('timed out') || s.contains('超时')) {
    return TranslateFailureKind.timeout;
  }
  if (s.contains('Socket') ||
      s.contains('Failed host lookup') ||
      s.contains('Handshake') ||
      s.contains('连不上') ||
      s.contains('网络')) {
    return TranslateFailureKind.network;
  }
  if (RegExp(r'HTTP 5\d\d').hasMatch(s)) {
    return TranslateFailureKind.serviceError;
  }
  return TranslateFailureKind.unavailable;
}

class TranslateException implements Exception {
  TranslateException(this.message);
  final String message;
  @override
  String toString() => message;
}

class TranslateCancelledException extends TranslateException {
  TranslateCancelledException() : super('Translation canceled');
}

/// 疑似凭据被拦截：异常信息绝不携带原文。
class CredentialTextException extends TranslateException {
  CredentialTextException()
    : super('Possible credential content; refused to send to translator');
}

/// 文本是否呈凭据形态：宁可漏译，不把凭据送第三方引擎。
bool looksLikeCredentialText(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  if (RegExp(
    r'\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{10,}'
    r'|\bgithub_pat_[A-Za-z0-9_]{10,}'
    r'|\bxox[baprs]-[A-Za-z0-9-]{10,}'
    r'|\bAKIA[0-9A-Z]{16}\b'
    r'|\bAIza[0-9A-Za-z_-]{20,}'
    r'|\bsk-(?:live|proj|ant)?-?[A-Za-z0-9_-]{16,}'
    r'|\b(?:sk|rk)_live_[A-Za-z0-9]{10,}',
  ).hasMatch(t)) {
    return true;
  }
  if (t.contains('-----BEGIN') && t.contains('PRIVATE KEY-----')) return true;
  if (RegExp(r'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b')
      .hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'''(?:^|[\s"'{,;])(?:[A-Za-z0-9]+[_-])*(?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|session[_-]?id|cookie)(?:[_-][A-Za-z0-9]+)*["']?\s*[:=]\s*["']?[^\s"',;]{4,}''',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(r'(?:密码|口令|令牌|密钥|验证码|设备码)\s*[:：=]\s*\S{4,}').hasMatch(t)) {
    return true;
  }
  if (RegExp(r'https?://[^\s/@:]+:[^\s/@]+@', caseSensitive: false)
      .hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'[?&](?:access_token|refresh_token|id_token|token|password|passwd|secret|api[_-]?key|client_secret|code)=[^&\s]{4,}',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'(?:device\s*code|user\s*code|one[-\s]?time\s*code|verification\s*code|otp|设备码|验证码|校验码)\D{0,12}[A-Za-z0-9]{4}[- ][A-Za-z0-9]{4}\b',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'(?:one[-\s]?time\s*code|verification\s*code|otp|验证码|校验码)\D{0,12}\d{4,8}\b',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(r'^(?=.*\d)[A-Z0-9]{4}-[A-Z0-9]{4}$').hasMatch(t)) return true;
  if (RegExp(r'^[A-Za-z0-9+/=_-]{32,}$').hasMatch(t) &&
      RegExp(r'[A-Za-z]').hasMatch(t) &&
      RegExp(r'\d').hasMatch(t)) {
    return true;
  }
  if (RegExp(r'\b[0-9a-fA-F]{40,}\b').hasMatch(t)) return true;
  return false;
}

/// GET 型引擎 URL query 掩码：敏感形态先占位再进 URL。
({String masked, List<String> secrets}) maskSensitiveForUrlQuery(String text) {
  final secrets = <String>[];
  final pattern = RegExp(
    r'https?://\S+'
    r'|[\w.+-]+@[\w-]+(?:\.[\w-]+)+'
    r'|\b\d{4}[- ]\d{4}[- ]\d{4}[- ]\d{4}\b'
    r'|(?:\+?86[- ]?)?1[3-9]\d{9}\b'
    r'|\+\d{1,3}[- ]\d{3,4}[- ]\d{3,4}(?:[- ]\d{3,4})?\b'
    r'|\b(?:\d{1,3}\.){3}\d{1,3}\b'
    r'|\b[A-Za-z0-9+/=_-]{24,}\b',
    caseSensitive: false,
  );
  final masked = text.replaceAllMapped(pattern, (m) {
    final value = m.group(0)!;
    if (!value.contains(RegExp(r'[@:/+.\d]')) &&
        !RegExp(r'\d').hasMatch(value)) {
      return value;
    }
    final placeholder = '⟦M${secrets.length}⟧';
    secrets.add(value);
    return placeholder;
  });
  return (masked: masked, secrets: secrets);
}

String restoreMaskedSensitive(String translated, List<String> secrets) {
  if (secrets.isEmpty) return translated;
  return translated.replaceAllMapped(RegExp(r'⟦\s*M\s*(\d+)\s*⟧'), (m) {
    final i = int.tryParse(m.group(1)!);
    if (i == null || i < 0 || i >= secrets.length) return m.group(0)!;
    return secrets[i];
  });
}

/// 响应体 capped reader + 总时限（纯逻辑，网络层调用）。
Future<List<int>> readTranslateResponseCapped(
  Stream<List<int>> stream, {
  required int maxBytes,
  required Duration deadline,
  void Function()? onAbort,
}) {
  final completer = Completer<List<int>>();
  final bytes = <int>[];
  late final StreamSubscription<List<int>> sub;
  Timer? timer;
  void finish(void Function() complete) {
    if (completer.isCompleted) return;
    timer?.cancel();
    complete();
  }

  timer = Timer(deadline, () {
    if (completer.isCompleted) return;
    onAbort?.call();
    sub.cancel();
    finish(
      () => completer.completeError(
        TimeoutException('translate response deadline', deadline),
      ),
    );
  });
  sub = stream.listen(
    (chunk) {
      if (completer.isCompleted) return;
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        onAbort?.call();
        sub.cancel();
        finish(
          () => completer.completeError(
            TranslateException('Translation response too large; aborted'),
          ),
        );
      }
    },
    onError: (Object e, StackTrace st) {
      finish(() => completer.completeError(e, st));
    },
    onDone: () => finish(() => completer.complete(bytes)),
    cancelOnError: true,
  );
  return completer.future;
}

class TranslateCancelToken {
  bool _cancelled = false;
  final List<void Function()> _callbacks = [];
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List.of(_callbacks)) {
      try {
        cb();
      } catch (_) {}
    }
    _callbacks.clear();
  }

  void onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
  }
}
