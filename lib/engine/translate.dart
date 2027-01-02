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

import 'github_preload.dart' show backgroundWorkPaused;
import 'l10n.dart';
import 'perf.dart';

import 'package:flutter/foundation.dart' show ValueNotifier;

import 'dart:convert';
import 'dart:async';
import 'dart:io';

/// 翻译引擎失败分类短语（小改进 103，纯逻辑可单测）：
/// 全引擎失败汇总只记引擎名+分类，不拼原始异常糊脸。
String translateEngineFailureKind(Object e) {
  final s = '$e';
  if (s.contains('429') || s.contains('限流') || s.contains('rate limit')) {
    return tr('被限流', 'rate-limited');
  }
  if (s.contains('额度') || s.contains('quota') || s.contains('Quota')) {
    return tr('免费额度已用完', 'free quota exhausted');
  }
  if (s.contains('Timeout') || s.contains('timed out') || s.contains('超时')) {
    return tr('超时', 'timed out');
  }
  if (s.contains('Socket') ||
      s.contains('Failed host lookup') ||
      s.contains('Handshake') ||
      s.contains('连不上') ||
      s.contains('网络')) {
    return tr('网络不通', 'network unreachable');
  }
  if (RegExp(r'HTTP 5\d\d').hasMatch(s)) {
    return tr('服务暂时出错', 'service error');
  }
  return tr('服务异常', 'service unavailable');
}

class TranslateException implements Exception {
  TranslateException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 页面离开/查询作废的主动取消：与引擎失败区分，
/// 调用方不弹错、不记引擎冷却、不冒充翻译失败。
class TranslateCancelledException extends TranslateException {
  TranslateCancelledException() : super(tr('翻译已取消', 'Translation canceled'));
}

/// 疑似凭据文本被引擎入口拦截：不外发、不入缓存、不记引擎冷却。
/// 异常信息绝不携带原文，避免凭据经横幅/日志二次泄漏。
class CredentialTextException extends TranslateException {
  CredentialTextException()
    : super(
        tr(
          '疑似凭据内容，已拒绝发送到翻译引擎',
          'Possible credential content; refused to send it to a translation engine',
        ),
      );
}

/// 文本是否呈凭据形态（纯逻辑可单测）：已知 Token 前缀、JWT、
/// 私钥头、Bearer/Basic、凭据键赋值、带凭据的 URL、带标签的
/// 设备码/验证码、整段设备码、长随机串。只提「password manager」
/// 「token refresh」等无值的普通文案不命中，照常翻译；宁可漏译
/// 一段含值的文案，也不能把凭据送到第三方翻译引擎。
bool looksLikeCredentialText(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  // 已知凭据前缀（GitHub / Slack / 云厂商 / 支付 / AI 服务等）。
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
  if (t.contains('-----BEGIN') && t.contains('PRIVATE KEY-----')) {
    return true;
  }
  // JWT 三段式。
  if (RegExp(r'\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b')
      .hasMatch(t)) {
    return true;
  }
  // Authorization 头形态。
  if (RegExp(
    r'\b(?:Bearer|Basic)\s+[A-Za-z0-9._~+/=-]{8,}',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  // 凭据键赋值：password/token/secret/api_key 等键带具体值
  // （含 GITHUB_TOKEN=、"password": "..."、密码：... 形态）。
  // 键后无值（纯标签）或普通叙述不命中。
  if (RegExp(
    r'''(?:^|[\s"'{,;])(?:[A-Za-z0-9]+[_-])*(?:password|passwd|passphrase|pwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|client[_-]?secret|session[_-]?id|cookie)(?:[_-][A-Za-z0-9]+)*["']?\s*[:=]\s*["']?[^\s"',;]{4,}''',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(r'(?:密码|口令|令牌|密钥|验证码|设备码)\s*[:：=]\s*\S{4,}').hasMatch(t)) {
    return true;
  }
  // URL 内嵌用户信息口令或敏感查询参数。
  if (RegExp(
    r'https?://[^\s/@:]+:[^\s/@]+@',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  if (RegExp(
    r'[?&](?:access_token|refresh_token|id_token|token|password|passwd|secret|api[_-]?key|client_secret|code)=[^&\s]{4,}',
    caseSensitive: false,
  ).hasMatch(t)) {
    return true;
  }
  // 带标签的设备码/一次性验证码（GitHub 设备码为 XXXX-XXXX）。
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
  // 整段就是设备码形态（大写字母数字 XXXX-XXXX，含数字）。
  if (RegExp(r'^(?=.*\d)[A-Z0-9]{4}-[A-Z0-9]{4}$').hasMatch(t)) {
    return true;
  }
  // 长随机串：整段 32+ 混合字符、或文中 40+ 位十六进制
  // （哈希/密钥形态），不送第三方。
  if (RegExp(r'^[A-Za-z0-9+/=_-]{32,}$').hasMatch(t) &&
      RegExp(r'[A-Za-z]').hasMatch(t) &&
      RegExp(r'\d').hasMatch(t)) {
    return true;
  }
  if (RegExp(r'\b[0-9a-fA-F]{40,}\b').hasMatch(t)) return true;
  return false;
}

/// GET 型引擎（有道/Google/Mozhi/SimplyTranslate/MyMemory）把
/// 文本放进 URL query，URL 会进服务端/代理日志：敏感形态
/// （邮箱、电话、URL、IP、卡号、长随机串、凭据赋值值）先掩码
/// 成占位符再进 URL，译文回来后按占位符还原。凭据形态在引擎
/// 入口已被整段拒绝，这里是第二道防线（非凭据的敏感信息）。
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
    // 纯长英文单词（无数字）不是敏感串，不掩码免伤译文。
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

/// 还原 [maskSensitiveForUrlQuery] 的占位符（容忍引擎在占位符
/// 内加空格）；占位符被引擎吞掉时敏感串不出现在译文里，
/// 宁可少一段信息也不泄漏。
String restoreMaskedSensitive(String translated, List<String> secrets) {
  if (secrets.isEmpty) return translated;
  // 单次 replaceAllMapped：还原值不作替换模板解析（敏感串含
  // $1/$& 等不被展开改写），且已还原的敏感串不再被后续占位符
  // 二次扫描替换（防级联）；越界下标保留原文不编造。
  return translated.replaceAllMapped(RegExp(r'⟦\s*M\s*(\d+)\s*⟧'), (m) {
    final i = int.tryParse(m.group(1)!);
    if (i == null || i < 0 || i >= secrets.length) return m.group(0)!;
    return secrets[i];
  });
}

/// 响应体 capped reader + 总时限（纯逻辑可单测）：累计字节超
/// [maxBytes] 立即取消订阅并抛错，不把无界响应读进内存；
/// [deadline] 是整段读取的总时限（不是每块时限），超时取消
/// 订阅并调用 [onAbort] 真断底层请求，不留后台连接继续下载。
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
            TranslateException(
              tr('翻译响应过大，已中止', 'Translation response too large; aborted'),
            ),
          ),
        );
      }
    },
    onError: (Object e, StackTrace st) {
      finish(() => completer.completeError(e, st));
    },
    onDone: () {
      finish(() => completer.complete(bytes));
    },
    cancelOnError: true,
  );
  return completer.future;
}

/// 翻译取消令牌：详情页离开/切仓库/切语种时取消。
/// 同文合并的多个订阅者各自持令牌，最后一个离开才
/// 真停底层引擎链（见 [Translator.translate]）。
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

/// 翻译引擎 id（设置页顺序/开关真配置用，顺序即默认链顺序）。
/// 有道旧端点返回 HTML、微软令牌端点 404（实测死线），
/// 已移出默认链：默认翻译不再逐段白等两个死源。实现与
/// 标签保留，用户手动把它们排进顺序仍可尝试（端点恢复
/// 时不用等发版），见 [allTranslateEngines]。
const defaultTranslateEngineOrder = <String>[
  'bing',
  'google',
  'mozhi',
  'simply',
  'mymemory',
  // 观察节点（国内免费免注册、未大陆真机验证）：排链尾只作
  // 前面全失败时的兜底验证，连续成功自动升权参与选线，
  // 不硬开为首选；设置里可关。
  'volcano',
  'transmart',
  'lingva',
];

/// 观察节点：未真机验证不作首选，靠兜底成功记录升权。
const observationTranslateEngines = <String>{'volcano', 'transmart', 'lingva'};

/// 已失效死线引擎：不在默认链，用户手动排序才进链。
const deadTranslateEngines = <String>{'youdao', 'microsoft'};

/// 全部已知引擎（默认链 + 死线）：存档/导入校验用它，
/// 手动排过的死线不被构造器过滤掉；补齐只补默认链。
const allTranslateEngines = <String>[
  ...defaultTranslateEngineOrder,
  'youdao',
  'microsoft',
];

/// 旧版默认/推荐顺序（含死线）：老用户存档顺序等于它们
/// 时视为未手动调过，自动迁到新默认链，不继续白等死源。
const legacyDefaultTranslateOrders = <List<String>>[
  [
    'bing',
    'youdao',
    'microsoft',
    'google',
    'mozhi',
    'simply',
    'mymemory',
    'volcano',
    'transmart',
    'lingva',
  ],
  [
    'microsoft',
    'google',
    'bing',
    'mozhi',
    'simply',
    'mymemory',
    'youdao',
    'volcano',
    'transmart',
    'lingva',
  ],
  [
    'google',
    'microsoft',
    'mozhi',
    'simply',
    'bing',
    'mymemory',
    'youdao',
    'volcano',
    'transmart',
    'lingva',
  ],
];

bool isLegacyDefaultTranslateOrder(List<String> order) =>
    legacyDefaultTranslateOrders.any(
      (legacy) =>
          legacy.length == order.length &&
          List.generate(
            legacy.length,
            (i) => legacy[i] == order[i],
          ).every((e) => e),
    );

/// 已失效死线（研究报告实测）：永不入池。
const deadTranslateEndpoints = <String>{
  'fanyi.youdao.com/translate', // 旧端点返回 HTML
  'edge.microsoft.com/translate/auth', // 令牌端点 404
};

Map<String, String> get translateEngineLabels => <String, String>{
  'bing': tr('必应翻译', 'Bing Translator'),
  'youdao': tr('有道翻译（已失效）', 'Youdao Translate (dead)'),
  'microsoft': tr('微软翻译（已失效）', 'Microsoft Translator (dead)'),
  'google': tr('Google 翻译', 'Google Translate'),
  'mozhi': 'Mozhi',
  'simply': 'SimplyTranslate',
  'mymemory': 'MyMemory',
  'volcano': tr('火山翻译（观察）', 'Volcano Translate (watch)'),
  'transmart': tr('腾讯 TranSmart（观察）', 'Tencent TranSmart (watch)'),
  'lingva': 'Lingva（观察）',
  'ai': tr('自定义 AI 翻译', 'Custom AI translation'),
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
  'volcano': tr(
    '国内免费免注册观察节点，未真机验证，只作兜底，连续成功自动升权',
    'Domestic free watch node, not yet device-verified; fallback only, promoted after repeated success',
  ),
  'transmart': tr(
    '国内免费免注册观察节点，未真机验证，只作兜底，连续成功自动升权',
    'Domestic free watch node, not yet device-verified; fallback only, promoted after repeated success',
  ),
  'mymemory': tr(
    '匿名免费额度兜底，按文字系统判源语',
    'Anonymous free credit limit, judge the source language according to the text system',
  ),
};

/// 翻译目标语言选项（auto=跟随界面语言，用户定版更正：
/// 界面设英语简介就译英语，不再按母语/系统译回中文）。
/// 标签用母语名，哪个国家的人都能认出自己的语言。
Map<String, String> get translateTargetOptions => <String, String>{
  'auto': tr('跟随界面语言（自动）', 'Follow interface language (Auto)'),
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

/// 解析实际目标语种：显式选择优先；auto 跟随界面语言
/// （用户定版更正，取代旧跟随母语口径）：界面英语→en、
/// 简体→zh-CN、繁體→zh-TW、其它支持语种直达；界面为
/// system/不支持时回落系统语种，再不支持回落 English。
/// 缓存键含目标语种、目标变化清缓存（Translator.configure）。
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
  if (translateTargetOptions.containsKey(ui)) return ui;
  final code = systemLanguageCode.toLowerCase();
  if (code == 'zh') {
    return const {'TW', 'HK', 'MO'}.contains(systemCountryCode.toUpperCase())
        ? 'zh-TW'
        : 'zh-CN';
  }
  if (translateTargetOptions.containsKey(code)) return code;
  return 'en';
}

/// 按目标语种推荐的引擎链（多国特调核心）。
List<String> recommendedTranslateEngineOrder(String target) {
  if (target.startsWith('zh')) return List.of(defaultTranslateEngineOrder);
  if (target == 'ja' || target == 'ko') {
    // 日韩：Google/必应质量与可达性优先（微软/有道死线已移出）。
    return [
      'google',
      'bing',
      'mozhi',
      'simply',
      'mymemory',
      'volcano',
      'transmart',
      'lingva',
    ];
  }
  // 英/德/法/西/葡/俄/阿/印/印尼/越/泰：国际多语种引擎优先，
  // 国内引擎（必应国内站/有道）对这些语向帮助小，靠后/跳过不白等。
  return [
    'google',
    'mozhi',
    'simply',
    'bing',
    'mymemory',
    'volcano',
    'transmart',
    'lingva',
  ];
}

/// 当前顺序是否仍是某套默认/推荐顺序（未被用户手动调过）。
bool isDefaultTranslateOrder(List<String> order) {
  bool eq(List<String> a) =>
      a.length == order.length &&
      List.generate(a.length, (i) => a[i] == order[i]).every((e) => e);
  return eq(defaultTranslateEngineOrder) ||
      eq(recommendedTranslateEngineOrder('ja')) ||
      eq(recommendedTranslateEngineOrder('en')) ||
      isLegacyDefaultTranslateOrder(order);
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
      if (allTranslateEngines.contains(id) &&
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

/// 翻译活动状态（按作用域：cards 列表卡片/topics 标签/detail 详情/
/// browser 网页/general 其他）：pending>0 即翻译中；failed 表示最近
/// 一轮有失败且当前无在途，按键显示可重试，不假装完成。
class TranslateActivity {
  const TranslateActivity({this.pending = 0, this.failed = false});
  final int pending;
  final bool failed;
  bool get translating => pending > 0;
}

/// 翻译按键三状态判定（纯逻辑可单测，全界面共用口径）：
/// 进行中 > 失败可重试 > 已译显示原文 > 未译显示翻译。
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

/// 节点健康（EWMA 延迟 + 成功率）：选线评分越低越优先。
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
    final a = 0.3; // EWMA 权重：近期表现说了算，旧数据衰减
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

/// 选线评分（纯逻辑可单测）：无样本用测速/默认中位；成功率低
/// 重罚；观察节点未连续成功 3 次前加观察罚分不抢首选。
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
    score += 100000; // 观察期排链尾兜底
  }
  return score;
}

/// 熔断冷却（纯逻辑）：90 秒起指数退避、封顶 15 分钟；冷却
/// 结束即半开，下一次请求就是探针，成功清零、失败再退避。
Duration translateCircuitCooldown(int consecutiveFail) {
  final shift = (consecutiveFail - 1).clamp(0, 4);
  final seconds = 90 << shift;
  return Duration(seconds: seconds > 900 ? 900 : seconds);
}

/// 多板块并行节点分配（纯逻辑）：在非观察候选里选当前
/// 负载最少的节点，同负载按选线顺序；不同板块并发时
/// 自然分到不同节点，不再全挤首选单节点串行排队。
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

class Translator {
  Translator._();
  static final Translator instance = Translator._();

  /// 各作用域翻译活动（按键状态与实际任务绑定：任务开始即变
  /// 翻译中、全部完成才恢复、失败留可重试标记）。
  final Map<String, ValueNotifier<TranslateActivity>> _activity = {};
  ValueNotifier<TranslateActivity> activityFor(String scope) => _activity
      .putIfAbsent(scope, () => ValueNotifier(const TranslateActivity()));

  /// 卡片翻译重试信号：顶栏按键失败态点按递增，列表卡片监听后
  /// 只重译未译成的，不重复请求已缓存译文。
  final ValueNotifier<int> cardRetryRevision = ValueNotifier<int>(0);
  void requestCardRetry() => cardRetryRevision.value++;

  // 活动计数先记账、中间变更通知合并到微任务：预翻译
  // 上千条时旧实现每条 start/end 都通知顶栏重建。首条
  // 开始与末条结束同步通知（按键状态即时不误显），
  // 中间同帧多次变更只通知一次，计数口径不变。
  final Map<String, int> _activityPending = {};
  final Map<String, bool> _activityFailed = {};
  final Set<String> _activityNotifyQueued = {};

  void _activityPublish(String scope) {
    final pending = _activityPending[scope] ?? 0;
    activityFor(scope).value = TranslateActivity(
      pending: pending,
      failed: pending == 0 && (_activityFailed[scope] ?? false),
    );
  }

  void _activityNotify(String scope, {bool immediate = false}) {
    if (immediate) {
      _activityPublish(scope);
      return;
    }
    if (!_activityNotifyQueued.add(scope)) return;
    scheduleMicrotask(() {
      _activityNotifyQueued.remove(scope);
      _activityPublish(scope);
    });
  }

  void _activityStart(String scope) {
    final before = _activityPending[scope] ?? 0;
    _activityPending[scope] = before + 1;
    _activityFailed[scope] = false;
    _activityNotify(scope, immediate: before == 0);
  }

  void _activityEnd(String scope, {required bool failed}) {
    final pending = (_activityPending[scope] ?? 0) - 1;
    _activityPending[scope] = pending > 0 ? pending : 0;
    if (failed) _activityFailed[scope] = true;
    _activityNotify(scope, immediate: pending <= 0);
  }

  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = 'GitApps/1.8.0.33 (Android)';

  /// 内存缓存（LRU，上限 2000 条）：原文 -> 译文。网页导航/按钮
  /// 等重复文案跨页复用，不重复联网；旧上限 300 条整页翻译一轮
  /// 就被冲掉、翻回上一页又要重译。
  final Map<String, TranslateResult> _cache = {};
  static const _cacheCap = 2000;

  void _cachePut(String key, TranslateResult result) {
    // 空译文不缓存（统一收口：单段/批译/回填任一路径的空结果
    // 都不入缓存，免后续同文命中空译文不再重试）。
    if (result.text.trim().isEmpty) return;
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
  TranslateResult? cachedSegment(String text) => looksLikeCredentialText(text)
      ? null
      : _cacheGet('$_target\u0000${text.trim()}');

  /// 回填单段缓存（网页拼批译完后逐段存，下次同文案零联网）。
  void rememberSegment(String text, TranslateResult result) {
    if (result.engine == '原文' ||
        result.text.trim().isEmpty ||
        looksLikeCredentialText(text)) {
      return;
    }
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
    final base = orderTranslateEnginesForAutoSwitch(
      enabled,
      lastSuccessful: _lastSuccessfulEngine,
      coolingDown: cooling,
      latencyMs: isDefaultTranslateOrder(_order) ? _latencyMs : const {},
    );
    if (!isDefaultTranslateOrder(_order)) return base;
    // 节点池选线：非冷却节点按 EWMA 评分稳定排序（观察节点
    // 未升权自动沉底），冷却节点保持链尾半开探针位。
    final live = base.where((id) => !cooling.contains(id)).toList();
    final indexed = [for (var i = 0; i < live.length; i++) (i, live[i])];
    indexed.sort((a, b) {
      final byScore =
          translateNodeScore(
            a.$2,
            health: _nodeHealth[a.$2],
            latencyMs: _latencyMs[a.$2],
          ).compareTo(
            translateNodeScore(
              b.$2,
              health: _nodeHealth[b.$2],
              latencyMs: _latencyMs[b.$2],
            ),
          );
      return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
    });
    return [for (final e in indexed) e.$2, ...base.where(cooling.contains)];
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
  final Map<String, _TranslateEntry> _inFlight = {};
  int _running = 0;

  /// 全局并发上限（统一默认参数写入）。
  int maxConcurrency = 4;
  final List<({Completer<void> c, int priority})> _waiters = [];

  /// 测试注入的引擎替身（id, text, target）-> 译文；
  /// 生产恒 null 走真引擎链。合并/取消单测用，不联网。
  Future<String> Function(String id, String text, String target)?
  debugEngineRunner;

  /// 测试注入的连通性探活替身；生产走各节点主机短请求。
  Future<bool> Function(String id)? debugProbeRunner;

  /// 各节点当前在途负载（多板块并行分配用）。
  final Map<String, int> _nodeLoad = {};
  Map<String, int> get nodeLoad => Map.unmodifiable(_nodeLoad);

  /// 连通性探活缓存：60 秒内复用，不每轮重复探活抢带宽。
  final Map<String, ({DateTime at, bool ok})> _probeCache = {};
  Future<void>? _probeRoundInFlight;
  static const _probeTimeout = Duration(milliseconds: 1200);
  static const _probeCacheTtl = Duration(seconds: 60);
  static const _probeHosts = {
    'bing': 'cn.bing.com',
    'youdao': 'dict.youdao.com',
    'microsoft': 'edge.microsoft.com',
    'google': 'translate.googleapis.com',
    'mozhi': 'mozhi.adminforge.de',
    'simply': 'simplytranslate.org',
    'mymemory': 'api.mymemory.translated.net',
    'volcano': 'translate.volcengine.com',
    'transmart': 'transmart.qq.com',
  };

  Future<bool> _probeNode(String id) async {
    final debug = debugProbeRunner;
    if (debug != null) {
      try {
        return await debug(id).timeout(_probeTimeout);
      } catch (_) {
        return false;
      }
    }
    final host = _probeHosts[id];
    if (host == null) return true;
    final client = HttpClient()..connectionTimeout = _probeTimeout;
    try {
      final req = await client
          .getUrl(Uri.https(host, '/'))
          .timeout(_probeTimeout);
      final resp = await req.close().timeout(_probeTimeout);
      await resp.drain<void>().timeout(_probeTimeout);
      return true; // 任意响应即连通（404 也算主机可达）
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// 翻译前短连通性测试：对前 4 个非观察候选并行探活
  /// （1.2 秒封顶、结果缓存 60 秒、整轮并发去重），
  /// 失败节点本轮跳过并记熔断；全失败回退原顺序不阻断。
  Future<List<String>> _preProbe(List<String> ordered) async {
    final candidates = ordered
        .where((id) => id != 'ai' && !observationTranslateEngines.contains(id))
        .take(4)
        .toList();
    if (candidates.length < 2) return ordered;
    final now = DateTime.now();
    // 有健康缓存跳探活（结构性提速）：近期连续成功且成功率
    // 高的节点不再每轮探活抢带宽/拖首译，健康度本身就是
    // 探活证据；无健康记录或近期失败才探。
    bool healthyCached(String id) {
      final h = _nodeHealth[id];
      return h != null &&
          h.consecutiveSuccess >= 2 &&
          h.successRate >= 0.8 &&
          h.consecutiveFail == 0;
    }

    final stale = candidates.where((id) {
      if (healthyCached(id)) return false;
      final c = _probeCache[id];
      return c == null || now.difference(c.at) > _probeCacheTtl;
    }).toList();
    if (stale.isNotEmpty) {
      _probeRoundInFlight ??= () async {
        await Future.wait([
          for (final id in stale)
            () async {
              final watch = Stopwatch()..start();
              final ok = await _probeNode(id);
              _probeCache[id] = (at: DateTime.now(), ok: ok);
              _recordNode(id, ok: ok, ms: watch.elapsedMilliseconds);
              if (!ok) {
                _engineCooldownUntil[id] = DateTime.now().add(
                  translateCircuitCooldown(
                    _nodeHealth[id]?.consecutiveFail ?? 1,
                  ),
                );
              }
            }(),
        ]);
      }();
      try {
        await _probeRoundInFlight;
      } finally {
        _probeRoundInFlight = null;
      }
    }
    final reachable = candidates
        .where((id) => healthyCached(id) || (_probeCache[id]?.ok ?? true))
        .toList();
    if (reachable.isEmpty) return ordered;
    final rest = ordered.where((id) => !reachable.contains(id)).toList();
    return [...reachable, ...rest];
  }

  Future<void> _acquire(TranslateCancelToken token, {int priority = 0}) async {
    if (token.isCancelled) throw TranslateCancelledException();
    if (_running < maxConcurrency.clamp(1, 6)) {
      _running++;
      return;
    }
    final c = Completer<void>();
    // 优先级队列：首屏可见项（高优先）排队时插到低优先之前，
    // 同优先保持先来先到；懒构建列表先建可见卡，天然首屏优先。
    var at = _waiters.length;
    while (at > 0 && _waiters[at - 1].priority < priority) {
      at--;
    }
    _waiters.insert(at, (c: c, priority: priority));
    // 排队中被取消：立即出队抛取消，不占名额、不等前面跑完
    // （慢网整页翻译排队时页面离开不再白等整条队列）。
    token.onCancel(() {
      final before = _waiters.length;
      _waiters.removeWhere((w) => identical(w.c, c));
      if (_waiters.length < before && !c.isCompleted) {
        c.completeError(TranslateCancelledException());
      }
    });
    await c.future;
    if (token.isCancelled) {
      _release();
      throw TranslateCancelledException();
    }
  }

  void _release() {
    while (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0).c;
      if (!next.isCompleted) {
        next.complete(); // 名额直接转交，_running 不变
        return;
      }
    }
    _running--;
  }

  /// 自动换源健康状态：成功引擎下次优先；失败引擎短暂冷却排后，
  /// 避免每段网页文字都先白等同一个坏源超时。
  String? _lastSuccessfulEngine;

  /// 节点健康度（EWMA/成功率/连成连败），状态层持久化，
  /// 下次启动选线直接用旧健康度，不抢带宽重测。
  final Map<String, TranslateNodeHealth> _nodeHealth = {};
  Map<String, TranslateNodeHealth> get nodeHealth =>
      Map.unmodifiable(_nodeHealth);
  String? get lastSuccessfulEngine => _lastSuccessfulEngine;

  Map<String, Object?> exportNodeHealth() => {
    for (final e in _nodeHealth.entries) e.key: e.value.toJson(),
  };

  void restoreNodeHealth(Map<String, Object?> saved) {
    _nodeHealth.clear();
    saved.forEach((id, j) {
      final h = TranslateNodeHealth.fromJson(j);
      if (h != null && defaultTranslateEngineOrder.contains(id)) {
        _nodeHealth[id] = h;
      }
    });
  }

  void _recordNode(String id, {required bool ok, required int ms}) {
    _nodeHealth[id] = (_nodeHealth[id] ?? const TranslateNodeHealth()).record(
      ok: ok,
      ms: ms,
    );
  }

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
    // 登录流程进行时暂停后台测速：不新发起（已在跑的一轮
    // 并发探针 8 秒封顶自然收尾，不中途掐断记假失败）。
    if (backgroundWorkPaused) return Future.value(const {});
    final pending = _probeInFlight;
    if (pending != null) return pending;
    final future = () async {
      final enabled = resolveTranslateEngines(_order, _disabled, _target)
          .where((id) => id != 'ai' && !(id == 'youdao' && _target == 'zh-TW'))
          .toList();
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
            final probeToken = TranslateCancelToken();
            try {
              final out = await runners[id]!(probe, _target, probeToken)
                  .timeout(
                    const Duration(seconds: 8),
                    onTimeout: () {
                      // 超时真取消：断底层请求，不留后台连接
                      // 继续占带宽与并发名额。
                      probeToken.cancel();
                      throw TimeoutException(
                        'translate probe',
                        const Duration(seconds: 8),
                      );
                    },
                  );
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

  Map<String, Future<String> Function(String, String, TranslateCancelToken)>
  _runners() => {
    'bing': _bing,
    'youdao': _youdao,
    'microsoft': _microsoft,
    'google': _google,
    'mozhi': _mozhi,
    'simply': _simply,
    'mymemory': _myMemory,
    'volcano': _volcano,
    'transmart': _transmart,
    'lingva': _lingva,
    'ai': _ai,
  };

  List<String> _order = List.of(defaultTranslateEngineOrder);
  List<String> _disabled = const [];
  String _target = 'zh-CN';
  bool _aiEnabled = false;
  String _aiBaseUrl = '';
  String _aiModel = '';
  String _aiKey = '';
  bool get aiConfigured =>
      _aiEnabled &&
      _aiBaseUrl.isNotEmpty &&
      _aiModel.isNotEmpty &&
      _aiKey.isNotEmpty;

  /// 当前实际目标语种（设置 auto 已在状态层解析为具体语种）。
  String get target => _target;
  String get targetLabel => translateTargetOptions[_target] ?? _target;

  static bool _sameIds(List<String> a, List<String> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((e) => e);

  /// 设置页真配置：引擎顺序/开关/目标语种，改动即时生效。
  /// 状态层会反复同步同一份配置：无变化直接返回，不清译文
  /// 缓存/冷却/会话（旧实现每次同步都清缓存，列表译文反复
  /// 联网重译）。目标语种变才清译文缓存（防旧语种译文冒充）
  /// 并作废按语向测的测速；只改顺序/开关只清冷却与上次成功
  /// 优先（让新顺序立即说了算），译文缓存与测速保留。必应
  /// 会话按 host 缓存、微软令牌与语种无关，均不随配置清除。
  void configure(
    List<String> order,
    List<String> disabled, {
    String target = 'zh-CN',
    bool aiEnabled = false,
    String aiBaseUrl = '',
    String aiModel = '',
    String aiKey = '',
  }) {
    final aiChanged =
        _aiEnabled != aiEnabled ||
        _aiBaseUrl != aiBaseUrl ||
        _aiModel != aiModel ||
        _aiKey != aiKey;
    _aiEnabled = aiEnabled;
    _aiBaseUrl = aiBaseUrl.trim();
    _aiModel = aiModel.trim();
    _aiKey = aiKey;
    if (aiChanged) {
      _engineCooldownUntil.remove('ai');
    }
    final targetChanged = _target != target;
    final chainChanged =
        !_sameIds(_order, order) || !_sameIds(_disabled, disabled);
    if (!targetChanged && !chainChanged && !aiChanged) return;
    _order = List.of(order);
    _disabled = List.of(disabled);
    _target = target;
    if (targetChanged) {
      _cache.clear();
      _latencyMs = {};
    }
    _lastSuccessfulEngine = null;
    _engineCooldownUntil.clear();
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
  /// 预翻译：低优先批量提前翻（范围随预加载档位），可见
  /// 翻译 priority 更高可插队；缓存命中零请求（translate
  /// 内部查缓存），失败静默保留原文，不竞速省额度。
  /// 预翻译在途喂料代次：新一轮覆盖旧轮未入队部分，
  /// 防切分类后旧预翻译继续抢带宽。
  int _pretranslateGen = 0;

  /// 性能回归计数：实际入队条数（去重/缓存命中不计）。
  int debugPretranslateEnqueued = 0;

  void pretranslate(Iterable<String> texts, {required int limit}) {
    if (limit <= 0) return;
    // 先去重+剔除已缓存/目标语种（同步只做便宜过滤），
    // 总量仍按 limit 给足；入队分批让出帧、滚动中暂停，
    // 旧实现最高 1152 条一次性同步入队+逐条通知顶栏，
    // 是全局卡顿主因之一。
    final seen = <String>{};
    final queue = <String>[];
    for (final t in texts) {
      if (queue.length >= limit) break;
      final text = t.trim();
      if (text.isEmpty || isMostlyTarget(text, _target)) continue;
      if (!seen.add(text)) continue;
      if (cachedSegment(text) != null) continue;
      queue.add(text);
    }
    if (queue.isEmpty) return;
    final gen = ++_pretranslateGen;
    unawaited(() async {
      var at = 0;
      while (at < queue.length && gen == _pretranslateGen) {
        await waitScrollSettled();
        if (gen != _pretranslateGen) return;
        final chunk = unifiedPretranslateChunk;
        final end = (at + chunk).clamp(0, queue.length);
        for (; at < end; at++) {
          debugPretranslateEnqueued++;
          translate(
            queue[at],
            scope: 'cards',
            batchable: true,
            priority: -1,
          ).then((_) {}, onError: (_) {});
        }
        // 批间让出一帧以上，后台喂料不挤占交互帧。
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
    }());
  }

  Future<TranslateResult> translate(
    String text, {
    String? target,
    bool force = false,
    TranslateCancelToken? cancelToken,
    Duration? waitTimeout,
    String scope = 'general',
    bool batchable = false,
    int priority = 0,
  }) async {
    final to = target ?? _target;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const TranslateResult('', '原文');
    // 引擎入口凭据形态拦截（所有调用方共用最后一道门）：
    // 疑似 token/password/设备码的文本整段拒绝外发、不入
    // 缓存、不查缓存；调用方保留原文。网页批量翻译在抽取
    // 后已逐段过滤，单段命中不拖垮整批。
    if (looksLikeCredentialText(trimmed)) {
      // 多行文本（如更新日志）逐行隔离：仅疑似行保留原文，
      // 其余行照常翻译，不因一行命中拖垮整段。普通技术词
      // Passkey/signature/password 字段名本身不命中（见
      // looksLikeCredentialText 只认真实凭据形态）。
      final lines = trimmed.split('\n');
      if (lines.length > 1 &&
          lines.any((l) => !looksLikeCredentialText(l.trim()))) {
        final out = <String>[];
        for (final line in lines) {
          final l = line.trim();
          if (l.isEmpty || looksLikeCredentialText(l)) {
            out.add(line);
          } else {
            try {
              out.add((await translate(l, target: to, scope: scope)).text);
            } catch (_) {
              out.add(line);
            }
          }
        }
        return TranslateResult(out.join('\n'), '逐行隔离');
      }
      throw CredentialTextException();
    }
    if (!force && isMostlyTarget(trimmed, to)) {
      return TranslateResult(trimmed, '原文');
    }
    if (cancelToken?.isCancelled ?? false) {
      throw TranslateCancelledException();
    }
    final cacheKey = '$to\u0000$trimmed';
    final cached = _cacheGet(cacheKey);
    if (cached != null) return cached;
    // 同文在途合并（原有）+ 订阅者引用计数取消（新增）：
    // 单个页面离开只脱离自己，还有订阅者时底层继续跑完
    // 并入缓存；最后一个离开才停引擎链，省慢网带宽。
    // 等待超时同理脱离，调用方保留原文/走原失败路径，
    // 不无限挂在合并队列里（超时回退）。
    var entry = _inFlight[cacheKey];
    if (entry == null) {
      final token = TranslateCancelToken();
      _activityStart(scope);
      entry = _TranslateEntry(
        token,
        _translateQueued(
          trimmed,
          to,
          cacheKey,
          token,
          batchable: batchable,
          priority: priority,
          scope: scope,
        ),
      );
      _inFlight[cacheKey] = entry;
      entry.future.then(
        (_) {
          _forgetEntry(cacheKey, entry!);
          _activityEnd(scope, failed: false);
        },
        onError: (Object e) {
          _forgetEntry(cacheKey, entry!);
          _activityEnd(
            scope,
            failed:
                e is! TranslateCancelledException &&
                e is! CredentialTextException,
          );
        },
      );
    }
    final joined = entry;
    joined.subscribers++;
    final completer = Completer<TranslateResult>();
    var detached = false;
    Timer? timer;
    void detach(Object error) {
      if (detached || completer.isCompleted) return;
      detached = true;
      timer?.cancel();
      joined.subscribers--;
      if (joined.subscribers <= 0 && !joined.done) {
        _forgetEntry(cacheKey, joined);
        joined.token.cancel();
      }
      completer.completeError(error);
    }

    cancelToken?.onCancel(() => detach(TranslateCancelledException()));
    if (waitTimeout != null && waitTimeout > Duration.zero) {
      timer = Timer(
        waitTimeout,
        () => detach(
          TranslateException(tr('翻译等待超时', 'Translation wait timed out')),
        ),
      );
    }
    joined.future.then(
      (value) {
        if (detached || completer.isCompleted) return;
        detached = true;
        timer?.cancel();
        joined.subscribers--;
        completer.complete(value);
      },
      onError: (Object e) {
        if (detached || completer.isCompleted) return;
        detached = true;
        timer?.cancel();
        joined.subscribers--;
        completer.completeError(e);
      },
    );
    return completer.future;
  }

  void _forgetEntry(String key, _TranslateEntry entry) {
    entry.done = true;
    if (identical(_inFlight[key], entry)) _inFlight.remove(key);
  }

  Future<TranslateResult> _translateQueued(
    String trimmed,
    String to,
    String cacheKey,
    TranslateCancelToken token, {
    bool batchable = false,
    int priority = 0,
    String scope = 'general',
  }) async {
    // 卡片短简介批量合并：同屏多张卡 60ms 窗口内攒成一个编号
    // 批请求（上限 10 条/3000 字），请求数降一个数量级；长文/
    // 多行不拼批，口径与网页批译一致。缓存命中在上层已返回，
    // 不进批、不发请求。
    if (batchable && trimmed.length <= 400 && !trimmed.contains('\n')) {
      return _enqueueBatch(trimmed, to, cacheKey, token, priority, scope);
    }
    await _acquire(token, priority: priority);
    try {
      return await _translateNow(
        trimmed,
        to,
        cacheKey,
        token,
        priority: priority,
        scope: scope,
      );
    } finally {
      _release();
    }
  }

  final Map<String, List<_BatchItem>> _batchQueues = {};
  final Map<String, Timer> _batchTimers = {};

  Future<TranslateResult> _enqueueBatch(
    String text,
    String to,
    String cacheKey,
    TranslateCancelToken token,
    int priority,
    String scope,
  ) {
    final item = _BatchItem(text, cacheKey, token, priority, scope);
    final queueKey = '$scope\u0000$to';
    final queue = _batchQueues.putIfAbsent(queueKey, () => []);
    queue.add(item);
    token.onCancel(() {
      if (queue.remove(item) && !item.completer.isCompleted) {
        item.completer.completeError(TranslateCancelledException());
      }
    });
    final chars = queue.fold<int>(0, (a, e) => a + e.text.length);
    if (queue.length >= 10 || chars >= 3000) {
      _flushBatch(queueKey, to);
    } else {
      _batchTimers[queueKey]?.cancel();
      _batchTimers[queueKey] = Timer(
        const Duration(milliseconds: 60),
        () => _flushBatch(queueKey, to),
      );
    }
    return item.completer.future;
  }

  void _flushBatch(String queueKey, String to) {
    _batchTimers.remove(queueKey)?.cancel();
    final queue = _batchQueues.remove(queueKey);
    if (queue == null || queue.isEmpty) return;
    // 高优先（首屏）排前；整批只占一个并发名额。
    queue.sort((a, b) => b.priority.compareTo(a.priority));
    () async {
      final batchToken = TranslateCancelToken();
      try {
        await _acquire(batchToken, priority: queue.first.priority);
      } catch (e) {
        for (final item in queue) {
          if (!item.completer.isCompleted) item.completer.completeError(e);
        }
        return;
      }
      try {
        await _runBatch(queue, to);
      } finally {
        _release();
      }
    }();
  }

  /// 编号批译：标记对不上/整批失败二分拆批，单条兜底逐条译，
  /// 不让一条坏文案拖垮整屏卡片。
  Future<void> _runBatch(List<_BatchItem> items, String to) async {
    final live = items.where((e) => !e.token.isCancelled).toList();
    for (final item in items) {
      if (item.token.isCancelled && !item.completer.isCompleted) {
        item.completer.completeError(TranslateCancelledException());
      }
    }
    if (live.isEmpty) return;
    if (live.length == 1) {
      final item = live.single;
      try {
        final r = await _translateNow(
          item.text,
          to,
          item.cacheKey,
          item.token,
          priority: item.priority,
          scope: item.scope,
        );
        if (!item.completer.isCompleted) item.completer.complete(r);
      } catch (e) {
        if (!item.completer.isCompleted) item.completer.completeError(e);
      }
      return;
    }
    final joined = [
      for (var i = 0; i < live.length; i++) '${i + 1}. ${live[i].text}',
    ].join('\n');
    try {
      final batchToken = TranslateCancelToken();
      final result = await _translateNow(
        joined,
        to,
        // 批文本不入单段缓存（各段分别入缓存，见下）。
        '\u0000batch\u0000$to\u0000$joined',
        batchToken,
        priority: live.first.priority,
        scope: live.first.scope,
      );
      final parsed = parseNumberedBatch(result.text, live.length);
      if (parsed == null) throw const FormatException('batch markers');
      for (var i = 0; i < live.length; i++) {
        final item = live[i];
        final r = TranslateResult(parsed[i], result.engine);
        _cachePut(item.cacheKey, r);
        if (!item.completer.isCompleted) item.completer.complete(r);
      }
    } catch (e) {
      if (e is CredentialTextException) {
        // 批内疑似凭据：二分隔离，正常段照常译。
      }
      final half = live.length ~/ 2;
      await Future.wait([
        _runBatch(live.sublist(0, half), to),
        _runBatch(live.sublist(half), to),
      ]);
    }
  }

  Future<TranslateResult> _translateNow(
    String trimmed,
    String to,
    String cacheKey,
    TranslateCancelToken token, {
    int priority = 0,
    String scope = 'general',
  }) async {
    final errors = <String>[];
    final runners = _runners();
    final enabled = [
      ...resolveTranslateEngines(
        _order,
        _disabled,
        to,
      ).where((id) => !(id == 'youdao' && to == 'zh-TW')),
      if (aiConfigured) 'ai',
    ];
    if (enabled.isEmpty) {
      throw TranslateException(
        tr(
          '翻译引擎已全部关闭，请在设置「翻译」里开启至少一个',
          'All translation engines have been closed. Please enable at least one in the settings "Translation"',
        ),
      );
    }
    var ordered = _orderedEngines(enabled);
    // 翻译前短连通性测试（预翻译低优先不探活省带宽，
    // 用缓存健康度选线）；探活后按负载分配节点，多板块
    // 并行分到不同节点，同文多发口径不变（在途合并）。
    if (priority >= 0 &&
        (debugEngineRunner == null || debugProbeRunner != null)) {
      ordered = await _preProbe(ordered);
    }
    final picked = pickTranslateNode(ordered, _nodeLoad);
    ordered = [picked, ...ordered.where((id) => id != picked)];
    final perEngineTimeout = Duration(
      seconds: (8 + (trimmed.length / 1000).ceil() * 4).clamp(8, 30),
    );

    Future<TranslateResult> attempt(
      String id,
      TranslateCancelToken parent,
    ) async {
      if (parent.isCancelled) throw TranslateCancelledException();
      final name = translateEngineLabels[id] ?? id;
      final engineToken = TranslateCancelToken();
      parent.onCancel(engineToken.cancel);
      final watch = Stopwatch()..start();
      _nodeLoad[id] = (_nodeLoad[id] ?? 0) + 1;
      try {
        final debug = debugEngineRunner;
        final out =
            await (debug != null
                    ? debug(id, trimmed, to)
                    : runners[id]!(trimmed, to, engineToken))
                .timeout(
                  perEngineTimeout,
                  onTimeout: () {
                    engineToken.cancel();
                    throw TimeoutException(
                      'translate engine $id',
                      perEngineTimeout,
                    );
                  },
                );
        if (out.trim().isEmpty) {
          throw TranslateException(tr('返回为空', 'Returns empty'));
        }
        _lastSuccessfulEngine = id;
        _engineCooldownUntil.remove(id);
        _recordNode(id, ok: true, ms: watch.elapsedMilliseconds);
        final result = TranslateResult(out.trim(), name);
        _cachePut(cacheKey, result);
        return result;
      } catch (e) {
        if (e is TranslateCancelledException) rethrow;
        if (e is CredentialTextException) rethrow;
        if (parent.isCancelled) throw TranslateCancelledException();
        final msg = '$e';
        if (!msg.contains('不支持该语向') &&
            !msg.contains('not supported') &&
            !msg.contains('源语与目标相同') &&
            !msg.contains('same as the target')) {
          // 熔断：指数退避冷却，结束即半开探针；健康度记账供选线。
          _recordNode(id, ok: false, ms: watch.elapsedMilliseconds);
          _engineCooldownUntil[id] = DateTime.now().add(
            translateCircuitCooldown(_nodeHealth[id]?.consecutiveFail ?? 1),
          );
          if (_lastSuccessfulEngine == id) _lastSuccessfulEngine = null;
        }
        errors.add('$name：${translateEngineFailureKind(e)}');
        rethrow;
      } finally {
        _nodeLoad[id] = ((_nodeLoad[id] ?? 1) - 1).clamp(0, 999);
      }
    }

    var index = 0;
    // 首屏关键批次双节点竞速（hedge）：高优先任务首选节点
    // 1.2 秒未回就并行起次选，先到先用、输家真取消；普通
    // 任务不竞速省免费额度。观察节点不参与竞速抢跑。
    if (priority >= 2 &&
        ordered.length >= 2 &&
        ordered[1] != 'ai' &&
        !observationTranslateEngines.contains(ordered[1])) {
      final raceToken = TranslateCancelToken();
      token.onCancel(raceToken.cancel);
      final first = attempt(ordered[0], raceToken);
      final second = Future<TranslateResult>.delayed(
        const Duration(milliseconds: 1200),
        () {
          if (raceToken.isCancelled) throw TranslateCancelledException();
          return attempt(ordered[1], raceToken);
        },
      );
      try {
        final winner = await Future.any([first, second]);
        raceToken.cancel();
        return winner;
      } catch (e) {
        if (e is TranslateCancelledException && token.isCancelled) rethrow;
        if (e is CredentialTextException) rethrow;
        // 竞速两节点都失败：继续走链上其余节点兜底。
        index = 2;
      }
    }
    for (; index < ordered.length; index++) {
      try {
        return await attempt(ordered[index], token);
      } catch (e) {
        if (e is TranslateCancelledException) rethrow;
        if (e is CredentialTextException) rethrow;
        if (token.isCancelled) throw TranslateCancelledException();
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

  /// 搜索翻译专用入口：受翻译搜索开关门控，开关关时直接
  /// 返回原文、绝不调用任何引擎联网（搜索词不外发）。
  /// [enabled] 必须由调用方显式传设置值
  /// （autoTranslate && translationSearch），不设默认值，
  /// 防新调用方忘记门控。开关开时仍走 [translate] 的凭据
  /// 形态拦截与取消令牌（搜索取消贯穿到底层请求）。
  Future<TranslateResult> translateForSearch(
    String text, {
    required bool enabled,
    String target = 'en',
    TranslateCancelToken? cancelToken,
    Duration? waitTimeout,
  }) {
    if (!enabled) {
      return Future.value(TranslateResult(text.trim(), '原文'));
    }
    return translate(
      text,
      target: target,
      cancelToken: cancelToken,
      waitTimeout: waitTimeout,
    );
  }

  /// 单请求总时限与响应上限：连接+发送+读体共用一个
  /// deadline（旧实现 close 与 join 各 20 秒、最长 40 秒且
  /// 响应无界读入内存）；超时/取消/超限都 abort 底层请求。
  static const _requestDeadline = Duration(seconds: 20);
  static const _maxResponseBytes = 2 * 1024 * 1024;

  /// 打开请求并受取消/总时限约束：时限内拿不到 request 时
  /// 标记放弃，迟到的 request 立即 abort，不留后台连接。
  Future<HttpClientRequest> _openRequest(
    Future<HttpClientRequest> pending,
    TranslateCancelToken? token,
    DateTime deadlineAt,
  ) {
    if (token?.isCancelled ?? false) {
      pending.then((r) => r.abort(), onError: (_) {});
      throw TranslateCancelledException();
    }
    final completer = Completer<HttpClientRequest>();
    var abandoned = false;
    final remaining = deadlineAt.difference(DateTime.now());
    final timer = Timer(remaining.isNegative ? Duration.zero : remaining, () {
      if (completer.isCompleted) return;
      abandoned = true;
      completer.completeError(
        TimeoutException('translate request deadline', _requestDeadline),
      );
    });
    token?.onCancel(() {
      if (completer.isCompleted) return;
      abandoned = true;
      timer.cancel();
      completer.completeError(TranslateCancelledException());
    });
    pending.then(
      (request) {
        if (abandoned || completer.isCompleted) {
          request.abort();
          return;
        }
        timer.cancel();
        completer.complete(request);
      },
      onError: (Object e, StackTrace st) {
        if (completer.isCompleted) return;
        timer.cancel();
        completer.completeError(e, st);
      },
    );
    return completer.future;
  }

  /// 发送并 capped 读取响应：总时限覆盖 close+读体，
  /// 非 2xx 不读体直接断开，超限/超时/取消 abort 请求。
  Future<String> _sendCapped(
    HttpClientRequest request,
    TranslateCancelToken? token,
    DateTime deadlineAt, {
    int maxBytes = _maxResponseBytes,
  }) async {
    if (token?.isCancelled ?? false) {
      request.abort();
      throw TranslateCancelledException();
    }
    var aborted = false;
    void abortOnce() {
      if (aborted) return;
      aborted = true;
      try {
        request.abort();
      } catch (_) {}
    }

    token?.onCancel(abortOnce);
    final remaining = deadlineAt.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      abortOnce();
      throw TimeoutException('translate request deadline', _requestDeadline);
    }
    final HttpClientResponse response;
    try {
      response = await request.close().timeout(
        remaining,
        onTimeout: () {
          abortOnce();
          throw TimeoutException(
            'translate request deadline',
            _requestDeadline,
          );
        },
      );
    } catch (e) {
      if (token?.isCancelled ?? false) throw TranslateCancelledException();
      rethrow;
    }
    if (response.statusCode < 200 || response.statusCode > 299) {
      // 错误响应不读体：取消订阅断开，防超大错误页占内存/带宽。
      final sub = response.listen((_) {}, onError: (_) {});
      await sub.cancel();
      throw TranslateException('HTTP ${response.statusCode}');
    }
    final left = deadlineAt.difference(DateTime.now());
    if (left <= Duration.zero) {
      abortOnce();
      throw TimeoutException('translate request deadline', _requestDeadline);
    }
    try {
      final bytes = await readTranslateResponseCapped(
        response,
        maxBytes: maxBytes,
        deadline: left,
        onAbort: abortOnce,
      );
      if (token?.isCancelled ?? false) throw TranslateCancelledException();
      return utf8.decode(bytes, allowMalformed: true);
    } catch (e) {
      if (token?.isCancelled ?? false) throw TranslateCancelledException();
      rethrow;
    }
  }

  /// 等待共享 Future（必应会话/微软令牌，多调用方共用）：
  /// 本调用方取消时立即脱离，但不掐断共享请求误伤他人；
  /// 共享请求自身有总时限与 capped 读取封顶。
  Future<T> _awaitShared<T>(Future<T> future, TranslateCancelToken token) {
    if (token.isCancelled) throw TranslateCancelledException();
    final completer = Completer<T>();
    token.onCancel(() {
      if (!completer.isCompleted) {
        completer.completeError(TranslateCancelledException());
      }
    });
    future.then(
      (v) {
        if (!completer.isCompleted) completer.complete(v);
      },
      onError: (Object e, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      },
    );
    return completer.future;
  }

  Future<String> _getJson(Uri uri, [TranslateCancelToken? token]) async {
    final deadlineAt = DateTime.now().add(_requestDeadline);
    final request = await _openRequest(_client.getUrl(uri), token, deadlineAt);
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    return _sendCapped(request, token, deadlineAt);
  }

  Future<String> _post(
    Uri uri,
    String body,
    String contentType, {
    Map<String, String> headers = const {},
    TranslateCancelToken? token,
  }) async {
    final deadlineAt = DateTime.now().add(_requestDeadline);
    final request = await _openRequest(_client.postUrl(uri), token, deadlineAt);
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    headers.forEach(request.headers.set);
    request.write(body);
    return _sendCapped(request, token, deadlineAt);
  }

  /// Lingva 公共实例（免费免注册观察档，链尾兜底）。
  Future<String> _lingva(
    String text,
    String target,
    TranslateCancelToken token,
  ) async {
    const hosts = [
      'lingva.ml',
      'translate.plausibility.cloud',
      'lingva.thedaviddelta.com',
    ];
    // 分片不截断：旧实现超 500 字直接 substring 截掉后半，
    // 长简介/更新日志译文静默缺尾。按 500 字分片逐片译后拼接。
    final parts = <String>[];
    for (final chunk in chunkText(text, 500)) {
      if (token.isCancelled) throw TranslateCancelledException();
      Object? last;
      String? done;
      for (final host in hosts) {
        try {
          final uri = Uri.https(
            host,
            '/api/v1/auto/$target/${Uri.encodeComponent(chunk)}',
          );
          final decoded = jsonDecode(await _getJson(uri, token));
          final out = decoded is Map ? decoded['translation'] as String? : null;
          if (out != null && out.trim().isNotEmpty) {
            done = out;
            break;
          }
          throw TranslateException(tr('响应为空', 'Empty response'));
        } catch (e) {
          if (e is TranslateCancelledException) rethrow;
          last = e;
        }
      }
      if (done == null) {
        throw last ?? TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(done);
    }
    return parts.join('\n');
  }

  /// 自定义 AI 翻译（OpenAI 兼容 chat/completions，Issue #9）。
  /// 默认关、用户自填 base_url/模型/密钥；密钥只经 Authorization
  /// 发往用户填的端点，不进日志/备份。http 明文端点密钥明文
  /// 传输，设置页明示风险。
  Future<String> _ai(
    String text,
    String target,
    TranslateCancelToken token,
  ) async {
    if (!aiConfigured) {
      throw TranslateException(
        tr('自定义 AI 未配置完整', 'Custom AI not fully configured'),
      );
    }
    return _aiRequest(
      text: text,
      target: target,
      baseUrl: _aiBaseUrl,
      model: _aiModel,
      key: _aiKey,
      token: token,
    );
  }

  /// AI 翻译测试连接（设置页）：用表单当前值真发一条翻译
  /// 请求，成功返回译文样例；不改已保存配置、不入翻译链。
  /// 失败抛 TranslateException 明示 HTTP 码与常见原因。
  Future<String> testAiConnection({
    required String baseUrl,
    required String model,
    required String key,
  }) async {
    final target = _target == 'en' ? 'zh-CN' : _target;
    try {
      return await _aiRequest(
        text: 'Hello, world!',
        target: target,
        baseUrl: baseUrl,
        model: model,
        key: key,
        token: TranslateCancelToken(),
      );
    } on TranslateException catch (e) {
      final hint = switch (e.message) {
        'HTTP 401' ||
        'HTTP 403' => tr('（密钥无效或无权限）', ' (invalid key or no permission)'),
        'HTTP 404' => tr(
          '（端点或模型不存在，检查 base_url 与模型名）',
          ' (endpoint or model not found; check base_url and model)',
        ),
        'HTTP 429' => tr('（请求过频或额度不足）', ' (rate limited or out of quota)'),
        _ => '',
      };
      throw TranslateException('${e.message}$hint');
    } on TimeoutException {
      throw TranslateException(
        tr('连接超时，检查网络与 base_url', 'Timed out; check network and base_url'),
      );
    } on SocketException catch (e) {
      throw TranslateException(
        tr('连不上端点：${e.message}', 'Cannot reach endpoint: ${e.message}'),
      );
    }
  }

  Future<String> _aiRequest({
    required String text,
    required String target,
    required String baseUrl,
    required String model,
    required String key,
    required TranslateCancelToken token,
  }) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty || model.trim().isEmpty || key.trim().isEmpty) {
      throw TranslateException(
        tr('请填全 base_url、模型与 API 密钥', 'Fill in base_url, model and API key'),
      );
    }
    final uri = Uri.tryParse(
      base.endsWith('/chat/completions') ? base : '$base/chat/completions',
    );
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty) {
      throw TranslateException(
        tr(
          'base_url 无效，应形如 https://api.example.com/v1',
          'Invalid base_url; expected e.g. https://api.example.com/v1',
        ),
      );
    }
    final body = jsonEncode({
      'model': model.trim(),
      'messages': [
        {
          'role': 'system',
          'content':
              'You are a translator. Translate the user text into language code $target. Output only the translation, no explanation.',
        },
        {'role': 'user', 'content': text},
      ],
      'temperature': 0,
    });
    final raw = await _post(
      uri,
      body,
      'application/json',
      headers: {'Authorization': 'Bearer ${key.trim()}'},
      token: token,
    );
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw TranslateException(
        tr(
          '响应不是 JSON，端点可能不是 OpenAI 兼容接口',
          'Response is not JSON; endpoint may not be OpenAI-compatible',
        ),
      );
    }
    String? out;
    if (decoded is Map &&
        decoded['choices'] is List &&
        (decoded['choices'] as List).isNotEmpty) {
      final first = (decoded['choices'] as List).first;
      if (first is Map && first['message'] is Map) {
        final content = (first['message'] as Map)['content'];
        if (content is String) {
          out = content;
        } else if (content is List) {
          // 部分兼容端点 content 为分段数组 [{type:text,text:…}]。
          out = [
            for (final part in content)
              if (part is Map && part['text'] is String) part['text'],
          ].join();
        }
      }
    }
    if (out == null || out.trim().isEmpty) {
      throw TranslateException(tr('响应为空', 'Empty response'));
    }
    return out.trim();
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
      // 会话页同样 capped + 总时限：旧实现读体无超时无上限，
      // 慢滴响应能无限挂住并把整页 HTML 读进内存。
      final deadlineAt = DateTime.now().add(_requestDeadline);
      final pageReq = await _openRequest(
        _client.getUrl(Uri.https(host, '/translator')),
        null,
        deadlineAt,
      );
      pageReq.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 Chrome/131 Mobile Safari/537.36',
      );
      final html = await _sendCapped(
        pageReq,
        null,
        deadlineAt,
        maxBytes: 4 * 1024 * 1024,
      );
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
  Future<String> _bing(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    // 译中文走国内站（国内直连）；其他语种走国际站，避免国内站
    // 对外语目标限流/回落。
    final host = target.startsWith('zh') ? 'cn.bing.com' : 'www.bing.com';
    final session = await _awaitShared(_bingSession(host), cancelToken);
    final parts = <String>[];
    for (final chunk in chunkText(text, 900)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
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
        raw = await _post(
          uri,
          body,
          'application/x-www-form-urlencoded',
          token: cancelToken,
        );
      } catch (_) {
        // 取消/超时 abort 不代表会话失效，不清缓存误伤他人。
        if (!cancelToken.isCancelled) _bingSessions.remove(host);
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
  Future<String> _youdao(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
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
      if (cancelToken.isCancelled) throw TranslateCancelledException();
      // GET query 掩码：敏感形态不进 URL（见 maskSensitiveForUrlQuery）。
      final masked = maskSensitiveForUrlQuery(chunk);
      final uri = Uri.https('fanyi.youdao.com', '/translate', {
        'doctype': 'json',
        'type': type,
        'i': masked.masked,
      });
      final decoded = jsonDecode(await _getJson(uri, cancelToken));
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
      if (buf.toString().trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(restoreMaskedSensitive(buf.toString().trim(), masked.secrets));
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

  Future<String> _microsoft(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    final token = await _awaitShared(_microsoftToken(), cancelToken);
    final parts = <String>[];
    for (final chunk in chunkText(text, 1500)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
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
          token: cancelToken,
        );
      } catch (_) {
        if (!cancelToken.isCancelled) {
          _msToken = null; // 令牌可能已失效，下次重取
          _msTokenAt = null;
        }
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

  Future<String> _google(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    final parts = <String>[];
    for (final chunk in chunkText(text, 1200)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
      final masked = maskSensitiveForUrlQuery(chunk);
      final uri = Uri.https('translate.googleapis.com', '/translate_a/single', {
        'client': 'gtx',
        'sl': 'auto',
        'tl': target,
        'dt': 't',
        'q': masked.masked,
      });
      final decoded = jsonDecode(await _getJson(uri, cancelToken));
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
      parts.add(restoreMaskedSensitive(buf.toString(), masked.secrets));
    }
    return parts.join('\n');
  }

  Future<String> _mozhi(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    Object? lastError;
    // 多实例 × 多引擎扩容：google→duckduckgo→yandex 轮换，
    // 后两引擎目标语种用 zh 而非 zh-CN（研究报告实测口径）。
    for (final host in _mozhiInstances) {
      for (final engine in const ['google', 'duckduckgo', 'yandex']) {
        try {
          final parts = <String>[];
          for (final chunk in chunkText(text, 1000)) {
            if (cancelToken.isCancelled) throw TranslateCancelledException();
            final masked = maskSensitiveForUrlQuery(chunk);
            final uri = Uri.https(host, '/api/translate', {
              'engine': engine,
              'from': 'auto',
              'to': engine == 'google' ? target : _nodeLang(target),
              'text': masked.masked,
            });
            final decoded = jsonDecode(await _getJson(uri, cancelToken));
            final translated = decoded is Map
                ? decoded['translated-text']
                : null;
            if (translated is! String || translated.trim().isEmpty) {
              throw TranslateException(tr('响应为空', 'Empty response'));
            }
            parts.add(restoreMaskedSensitive(translated, masked.secrets));
          }
          return parts.join('\n');
        } catch (e) {
          // 取消/超时真取消后不再轮换下一个实例继续发请求。
          if (e is TranslateCancelledException || cancelToken.isCancelled) {
            throw TranslateCancelledException();
          }
          lastError = e;
        }
      }
    }
    throw TranslateException('$lastError');
  }

  Future<String> _simply(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    Object? lastError;
    for (final host in _simplyInstances) {
      try {
        final parts = <String>[];
        for (final chunk in chunkText(text, 1000)) {
          if (cancelToken.isCancelled) throw TranslateCancelledException();
          final masked = maskSensitiveForUrlQuery(chunk);
          final uri = Uri.https(host, '/api/translate/', {
            'engine': 'google',
            'from': 'auto',
            'to': target,
            'text': masked.masked,
          });
          final decoded = jsonDecode(await _getJson(uri, cancelToken));
          final translated = decoded is Map ? decoded['translated_text'] : null;
          if (translated is! String || translated.trim().isEmpty) {
            throw TranslateException(tr('响应为空', 'Empty response'));
          }
          parts.add(restoreMaskedSensitive(translated, masked.secrets));
        }
        return parts.join('\n');
      } catch (e) {
        // 取消/超时真取消后不再轮换下一个实例继续发请求。
        if (e is TranslateCancelledException || cancelToken.isCancelled) {
          throw TranslateCancelledException();
        }
        lastError = e;
      }
    }
    throw TranslateException('$lastError');
  }

  String _nodeLang(String target) => target == 'zh-CN' ? 'zh' : target;

  /// 火山翻译扩展端点（观察节点）：免登录免 Key，响应形态
  /// 容错解析，形态不对即失败走下一节点，不假成功。
  Future<String> _volcano(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    final parts = <String>[];
    for (final chunk in chunkText(text, 1200)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
      final body = jsonEncode({
        'source_language': 'auto',
        'target_language': _nodeLang(target),
        'text': chunk,
      });
      final decoded = jsonDecode(
        await _post(
          Uri.https('translate.volcengine.com', '/crx/translate/v1'),
          body,
          'application/json',
          token: cancelToken,
        ),
      );
      final out = _extractNodeText(decoded);
      if (out == null || out.trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(out.trim());
    }
    return parts.join('\n');
  }

  /// 腾讯 TranSmart（观察节点）：本地生成 client_key、text_list
  /// 批量形态，免登录免 Key；响应容错解析，失败走下一节点。
  Future<String> _transmart(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    final parts = <String>[];
    for (final chunk in chunkText(text, 1200)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
      final clientKey =
          'gitapps-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
      final body = jsonEncode({
        'header': {'fn': 'auto_translation', 'client_key': clientKey},
        'type': 'plain',
        'model_category': 'normal',
        'text_domain': '',
        'source': {
          'lang': 'auto',
          'text_list': [chunk],
        },
        'target': {'lang': _nodeLang(target)},
      });
      final decoded = jsonDecode(
        await _post(
          Uri.https('transmart.qq.com', '/api/imt'),
          body,
          'application/json',
          token: cancelToken,
        ),
      );
      final out = _extractNodeText(decoded);
      if (out == null || out.trim().isEmpty) {
        throw TranslateException(tr('响应为空', 'Empty response'));
      }
      parts.add(out.trim());
    }
    return parts.join('\n');
  }

  /// 观察节点响应容错提取：常见字段/嵌套/列表形态，取不到
  /// 返回 null 由调用方判失败换源。
  String? _extractNodeText(Object? decoded) {
    if (decoded is String) return decoded;
    if (decoded is List) {
      for (final e in decoded) {
        final t = _extractNodeText(e);
        if (t != null && t.trim().isNotEmpty) return t;
      }
      return null;
    }
    if (decoded is Map) {
      for (final key in const [
        'translation',
        'translated_text',
        'translatedText',
        'text',
        'target_text',
        'result',
      ]) {
        final v = decoded[key];
        if (v is String && v.trim().isNotEmpty) return v;
        final nested = _extractNodeText(v);
        if (nested != null) return nested;
      }
      for (final key in const ['data', 'target', 'auto_translation']) {
        final nested = _extractNodeText(decoded[key]);
        if (nested != null) return nested;
      }
      final list = decoded['text_list'] ?? decoded['translations'];
      return _extractNodeText(list);
    }
    return null;
  }

  Future<String> _myMemory(
    String text,
    String target,
    TranslateCancelToken cancelToken,
  ) async {
    // MyMemory 需源语：按文字系统粗判（拉丁源默认英文，仓库场景
    // 绝大多数如此）；源=目标时不送。
    final source = detectSourceLanguage(text);
    if (source == target) {
      throw TranslateException(
        tr('源语与目标相同', 'The source language is the same as the target language'),
      );
    }
    final parts = <String>[];
    // 匿名单请求约 500 字节，小分片；每日额度有限，只作兜底。
    for (final chunk in chunkText(text, 150)) {
      if (cancelToken.isCancelled) throw TranslateCancelledException();
      final masked = maskSensitiveForUrlQuery(chunk);
      final uri = Uri.https('api.mymemory.translated.net', '/get', {
        'q': masked.masked,
        'langpair': '$source|$target',
      });
      final decoded = jsonDecode(await _getJson(uri, cancelToken));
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
      parts.add(restoreMaskedSensitive(translated, masked.secrets));
    }
    return parts.join('\n');
  }
}

class _TranslateEntry {
  _TranslateEntry(this.token, this.future);
  final TranslateCancelToken token;
  final Future<TranslateResult> future;
  int subscribers = 0;
  bool done = false;
}

class _BatchItem {
  _BatchItem(this.text, this.cacheKey, this.token, this.priority, this.scope);
  final String text;
  final String cacheKey;
  final TranslateCancelToken token;
  final int priority;
  final String scope;
  final Completer<TranslateResult> completer = Completer<TranslateResult>();
}

/// 解析编号批译文「N. 译文」逐行（纯逻辑可单测）：条数/编号
/// 任一对不上返回 null，调用方二分拆批兜底，不错位回填。
List<String>? parseNumberedBatch(String text, int count) {
  final out = List<String?>.filled(count, null);
  for (final line in text.split('\n')) {
    final m = RegExp(r'^\s*(\d+)\s*[.、)]\s*(.+)$').firstMatch(line);
    if (m == null) continue;
    final idx = int.parse(m.group(1)!) - 1;
    if (idx < 0 || idx >= count || out[idx] != null) return null;
    out[idx] = m.group(2)!.trim();
  }
  if (out.any((e) => e == null || e.isEmpty)) return null;
  return out.cast<String>();
}
