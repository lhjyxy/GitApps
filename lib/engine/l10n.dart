// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 界面语言核心：system 跟随系统 + 简体/繁體/English/日本語/한국어/
/// Deutsch/Français/Español/Português/Русский/العربية/हिन्दी/
/// Bahasa Indonesia/Tiếng Việt/ภาษาไทย/Italiano/Nederlands/Polski/
/// Türkçe/Українська/فارسی/اردو/বাংলা/Bahasa Melayu。
///
/// 全场景显示方案（现有 tr(中文, English) 约 1600 处不逐条改签名）：
/// 1. 简体/English 直接取对应分支（原行为不变）；
/// 2. 其他语种先查核心词典（l10n_core.dart，标签栏/设置骨架/通用
///    按钮人工译文，第一帧即显示、离线也不全是英文）；
/// 3. 其余文案运行时批量翻译：tr() 同步返回英文（繁體返回简体）
///    占位并入队，后台按批（编号行合并一请求）走用户配置的翻译
///    引擎链，译好后 bump [L10n.revision] 全界面即时换字，译文
///    持久缓存到 supportDir/ui_l10n_cache.json，下次启动直接命中。
/// 动态片段（数字/版本/网址/@账号/仓库名路径/引号内搜索词/异常
/// 尾巴）先遮罩成 {0}{1}… 占位再送译、回填还原：不把搜索词、
/// 异常详情等送给翻译引擎，同一模板只译一次。
/// 引擎全失败/离线时保持英文占位并冷却重试，不假装已翻译；
/// 用户在设置「翻译」里关掉全部引擎则界面文案同样不译（尊重配置）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale, PlatformDispatcher;

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;

import 'l10n_core.dart';

/// 一种可选界面语言：code 为设置持久化值（'zh' 沿用旧值指简体，
/// 旧配置无缝兼容），nativeName 用母语名，哪个国家的人都能认出。
class UiLanguage {
  const UiLanguage(this.code, this.nativeName, this.locale);
  final String code;
  final String nativeName;
  final Locale locale;
}

const uiLanguages = <UiLanguage>[
  UiLanguage('zh', '简体中文', Locale('zh', 'CN')),
  UiLanguage('zh-TW', '繁體中文', Locale('zh', 'TW')),
  UiLanguage('en', 'English', Locale('en', 'US')),
  UiLanguage('ja', '日本語', Locale('ja', 'JP')),
  UiLanguage('ko', '한국어', Locale('ko', 'KR')),
  UiLanguage('de', 'Deutsch', Locale('de', 'DE')),
  UiLanguage('fr', 'Français', Locale('fr', 'FR')),
  UiLanguage('es', 'Español', Locale('es', 'ES')),
  UiLanguage('pt', 'Português', Locale('pt', 'BR')),
  UiLanguage('ru', 'Русский', Locale('ru', 'RU')),
  UiLanguage('ar', 'العربية', Locale('ar', 'SA')),
  UiLanguage('hi', 'हिन्दी', Locale('hi', 'IN')),
  UiLanguage('id', 'Bahasa Indonesia', Locale('id', 'ID')),
  UiLanguage('vi', 'Tiếng Việt', Locale('vi', 'VN')),
  UiLanguage('th', 'ภาษาไทย', Locale('th', 'TH')),
  UiLanguage('it', 'Italiano', Locale('it', 'IT')),
  UiLanguage('nl', 'Nederlands', Locale('nl', 'NL')),
  UiLanguage('pl', 'Polski', Locale('pl', 'PL')),
  UiLanguage('tr', 'Türkçe', Locale('tr', 'TR')),
  UiLanguage('uk', 'Українська', Locale('uk', 'UA')),
  UiLanguage('fa', 'فارسی', Locale('fa', 'IR')),
  UiLanguage('ur', 'اردو', Locale('ur', 'PK')),
  UiLanguage('bn', 'বাংলা', Locale('bn', 'BD')),
  UiLanguage('ms', 'Bahasa Melayu', Locale('ms', 'MY')),
];

/// 设置可选值：system + 全部语种 code（settings 校验共用此表）。
const uiLanguageSettingValues = <String>[
  'system',
  'zh',
  'zh-TW',
  'en',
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
  'it',
  'nl',
  'pl',
  'tr',
  'uk',
  'fa',
  'ur',
  'bn',
  'ms',
];

/// 运行时界面翻译函数：由状态层注入（走翻译引擎链，见 state.dart），
/// 入参为待译文本与目标语种（翻译目标口径，简体为 zh-CN）。
typedef UiTranslateFn = Future<String> Function(String text, String target);

class L10n {
  static String _setting = 'system';

  /// 语言变更/译文到达计数：外壳与已推入页面监听它重建，
  /// 切语言或批量译文回填后全界面即时换字，不残留旧语种。
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static bool _notifyQueued = false;
  static Timer? _revisionTimer;

  static String get setting => _setting;
  static set setting(String value) {
    final normalized = uiLanguageSettingValues.contains(value)
        ? value
        : 'system';
    if (_setting == normalized) return;
    _setting = normalized;
    // 主动切语言视为重试信号：清失败冷却，离线时选的语种
    // 联网后重选（或切走再切回）立即再译，不等冷却到期。
    _failedUntil.clear();
    _pausedUntil = null;
    _bumpRevisionSoon();
    _pump();
  }

  /// 原生读到的设备系统语言列表（Resources.getSystem，不受
  /// 单应用语言覆盖影响）。引擎 locale 在部分 ROM/单应用语言
  /// 设置下会报 en，与系统设置里的语言不一致（系统中文却
  /// 英文界面），故跟随系统以原生系统列表为准、引擎列表兜底。
  static List<Locale>? _systemLocales;

  /// 解析 BCP-47 标签（zh-Hans-CN / zh_TW / en-US）为 Locale。
  @visibleForTesting
  static Locale? parseLocaleTag(String tag) {
    final parts = tag.trim().replaceAll('_', '-').split('-');
    if (parts.isEmpty || parts.first.isEmpty) return null;
    final language = parts.first.toLowerCase();
    // und/私有使用 x-… 不是真语言，丢弃防毒化系统列表。
    if (language == 'und' || language == 'x') return null;
    String? script;
    String? country;
    for (var i = 1; i < parts.length; i++) {
      final part = parts[i];
      if (part.length == 1) break; // singleton 扩展段，停止解析
      if (i == 1 &&
          part.length == 4 &&
          RegExp(r'^[A-Za-z]{4}$').hasMatch(part)) {
        script = part[0].toUpperCase() + part.substring(1).toLowerCase();
      } else if (country == null &&
          ((part.length == 2 && RegExp(r'^[A-Za-z]{2}$').hasMatch(part)) ||
              (part.length == 3 && RegExp(r'^[0-9]{3}$').hasMatch(part)))) {
        country = part.toUpperCase();
      }
    }
    return Locale.fromSubtags(
      languageCode: language,
      scriptCode: script,
      countryCode: country,
    );
  }

  /// 注入原生系统语言列表；变化且跟随系统时即时重建界面。
  static void setSystemLocales(List<String> tags) {
    final parsed = [for (final t in tags) ?parseLocaleTag(t)];
    if (parsed.isEmpty) return;
    final before = effective;
    _systemLocales = parsed;
    if (_setting == 'system' && effective != before) {
      _failedUntil.clear();
      _pausedUntil = null;
      _bumpRevisionSoon();
      _pump();
    }
  }

  /// 系统语言列表：原生优先，引擎完整偏好列表兜底（不用单个
  /// locale，它可能只是列表首项被覆盖后的结果）。
  static List<Locale> get systemLocales {
    final native = _systemLocales;
    if (native != null && native.isNotEmpty) return native;
    final engine = PlatformDispatcher.instance.locales;
    return engine.isNotEmpty ? engine : [PlatformDispatcher.instance.locale];
  }

  /// 首选系统 Locale（翻译目标等按系统语种解析处统一用它）。
  static Locale get systemLocale => systemLocales.first;

  /// 旧式语言代码归一（安卓/Java 历史代码 in/iw/tl 等）。
  static String _normalizeCode(String code) => switch (code.toLowerCase()) {
    'in' => 'id',
    'iw' => 'he',
    'ji' => 'yi',
    'tl' => 'fil',
    final c => c,
  };

  /// 设置值 + 系统 Locale → 实际界面语种（纯函数，可测）。
  /// system 时：中文按地区/繁简脚本分简繁，支持语种直达，
  /// 不支持的系统语种回落 English（保证人人有可用界面）。
  static String resolveEffective(String setting, Locale system) {
    if (setting != 'system' && uiLanguageSettingValues.contains(setting)) {
      return setting;
    }
    final code = _normalizeCode(system.languageCode);
    if (code == 'zh') {
      // script 优先于 country：zh-Hans-HK 是简体、zh-Hant 是繁體。
      if (system.scriptCode == 'Hans') return 'zh';
      if (system.scriptCode == 'Hant') return 'zh-TW';
      final country = (system.countryCode ?? '').toUpperCase();
      return const {'TW', 'HK', 'MO'}.contains(country) ? 'zh-TW' : 'zh';
    }
    return uiLanguages.any((l) => l.code == code) ? code : 'en';
  }

  /// 设置值 + 系统语言列表 → 实际语种：按偏好顺序取首个
  /// 支持语种，全不支持才回落 English。首项不支持但次项是
  /// 中文时不再误判英文。
  @visibleForTesting
  static String resolveEffectiveFromList(String setting, List<Locale> system) {
    if (setting != 'system' && uiLanguageSettingValues.contains(setting)) {
      return setting;
    }
    for (final locale in system) {
      final code = _normalizeCode(locale.languageCode);
      if (code == 'zh' || uiLanguages.any((l) => l.code == code)) {
        return resolveEffective('system', locale);
      }
    }
    return 'en';
  }

  /// 当前实际界面语种 code。
  static String get effective =>
      resolveEffectiveFromList(_setting, systemLocales);

  static bool get en => effective == 'en';
  static bool get isZhHans => effective == 'zh';
  static bool get isRtl => const {'ar', 'fa', 'ur'}.contains(effective);

  /// 当前界面 Locale（PrismApp locale 跟随设置，系统控件文案与
  /// RTL 方向同步；ar/fa/ur 由 GlobalWidgetsLocalizations 给 RTL）。
  static Locale get locale =>
      uiLanguages.firstWhere((l) => l.code == effective).locale;

  static List<Locale> get supportedLocales => [
    for (final l in uiLanguages) l.locale,
  ];

  /// 界面语种 → 翻译目标口径（简体 zh → zh-CN，其余同名）。
  static String translateTargetOf(String lang) => lang == 'zh' ? 'zh-CN' : lang;

  /// 语言选择器标签：跟随系统走当前语种译文，其余用母语名。
  static List<String> get pickerLabels => [
    tr('跟随系统', 'System'),
    for (final l in uiLanguages) l.nativeName,
  ];

  /// 某设置值在选择器中的下标与显示名。
  static int pickerIndexOf(String setting) => uiLanguageSettingValues
      .indexOf(setting)
      .clamp(0, uiLanguageSettingValues.length - 1);
  static String pickerLabelOf(String setting) =>
      pickerLabels[pickerIndexOf(setting)];

  /// 系统语种变化（setting=system 时由 main 的 didChangeLocales 调）：
  /// 清冷却并重建，界面跟随新系统语种。
  static void notifySystemLocaleChanged() {
    if (_setting != 'system') return;
    _failedUntil.clear();
    _pausedUntil = null;
    _bumpRevisionSoon();
  }

  static void _bumpRevisionSoon() {
    if (_notifyQueued) return;
    _notifyQueued = true;
    scheduleMicrotask(() {
      _notifyQueued = false;
      revision.value++;
    });
  }

  /// 译文批量到达后的合并重建：500ms 窗口内多批只重建一次，
  /// 避免整界面随每批译文反复重刷。
  static void _bumpRevisionDebounced() {
    if (_revisionTimer?.isActive ?? false) return;
    _revisionTimer = Timer(const Duration(milliseconds: 500), () {
      revision.value++;
    });
  }

  // ---- 运行时翻译与持久缓存 ----

  static UiTranslateFn? _translator;
  static String? _cacheDir;
  static bool _cacheLoaded = false;

  /// 语种 -> 模板 -> 译文模板（占位 {0}… 保留，回填时还原）。
  static final Map<String, Map<String, String>> _cache = {};
  static final List<({String lang, String template})> _queue = [];
  static final Set<String> _queued = {};
  static final Map<String, DateTime> _failedUntil = {};
  static DateTime? _pausedUntil;
  static bool _working = false;
  static Timer? _saveTimer;
  static Timer? _pauseTimer;
  static Future<void> _saveChain = Future.value();

  static const _maxEntriesPerLang = 4000;
  static const _maxEntriesTotal = 12000;
  static const _failureCooldown = Duration(minutes: 5);
  static const _pauseAfterFailure = Duration(minutes: 2);

  /// 状态层注入缓存目录与翻译函数（load 后调一次，重复调无害）：
  /// 读回持久译文缓存并启动队列，启动即命中旧译文不闪英文。
  static void configureRuntime({
    required String cacheDir,
    required UiTranslateFn translator,
  }) {
    _translator = translator;
    if (_cacheDir != cacheDir) {
      _cacheDir = cacheDir;
      _cacheLoaded = false;
    }
    if (!_cacheLoaded) {
      _cacheLoaded = true;
      unawaited(_loadCache());
    }
    _pump();
  }

  static File get _cacheFile => File('$_cacheDir/ui_l10n_cache.json');

  static Future<void> _loadCache() async {
    try {
      final file = _cacheFile;
      if (!await file.exists()) return;
      if (await file.length() > 8 * 1024 * 1024) return; // 异常膨胀不读
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return;
      final langs = decoded['langs'];
      if (langs is! Map) return;
      var added = 0;
      for (final entry in langs.entries) {
        final lang = '${entry.key}';
        if (!uiLanguageSettingValues.contains(lang) || entry.value is! Map) {
          continue;
        }
        final map = _cache.putIfAbsent(lang, () => {});
        for (final item in (entry.value as Map).entries) {
          if (item.key is String && item.value is String) {
            // 内存里更新的译文不被磁盘旧值覆盖。
            if (!map.containsKey(item.key)) {
              map[item.key as String] = item.value as String;
              added++;
            }
          }
        }
      }
      if (added > 0) _bumpRevisionDebounced();
    } catch (_) {
      // 缓存损坏只当没有缓存：运行时重译，不崩、不假装命中。
    }
    _pump();
  }

  static void _scheduleSave() {
    if (_cacheDir == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), () {
      _saveChain = _saveChain.then((_) async {
        try {
          final tmp = File('${_cacheFile.path}.tmp');
          await tmp.writeAsString(
            jsonEncode({
              'v': 1,
              'langs': {
                for (final e in _cache.entries)
                  if (e.value.isNotEmpty) e.key: e.value,
              },
            }),
            flush: true,
          );
          await tmp.rename(_cacheFile.path);
        } catch (_) {
          // 写盘失败只丢持久化，本次会话内存缓存照常生效。
        }
      });
    });
  }

  static void _store(String lang, String template, String translated) {
    final map = _cache.putIfAbsent(lang, () => {});
    map.remove(template);
    map[template] = translated;
    while (map.length > _maxEntriesPerLang) {
      map.remove(map.keys.first);
    }
    var total = _cache.values.fold<int>(0, (sum, m) => sum + m.length);
    while (total > _maxEntriesTotal) {
      // 从条目最多的语种淘汰最旧一条，防多语种轮切无限膨胀。
      final biggest = _cache.entries.reduce(
        (a, b) => a.value.length >= b.value.length ? a : b,
      );
      if (biggest.value.isEmpty) break;
      biggest.value.remove(biggest.value.keys.first);
      total--;
    }
  }

  static void _enqueue(String lang, String template) {
    final key = '$lang\u0000$template';
    if (_queued.contains(key)) return;
    final failed = _failedUntil[key];
    if (failed != null && DateTime.now().isBefore(failed)) return;
    _queued.add(key);
    _queue.add((lang: lang, template: template));
    _pump();
  }

  static void _pump() {
    if (_working || _translator == null || _queue.isEmpty) return;
    final paused = _pausedUntil;
    if (paused != null && DateTime.now().isBefore(paused)) {
      if (!(_pauseTimer?.isActive ?? false)) {
        _pauseTimer = Timer(paused.difference(DateTime.now()), _pump);
      }
      return;
    }
    _working = true;
    scheduleMicrotask(() async {
      try {
        while (_queue.isNotEmpty && _translator != null) {
          final batch = _takeBatch();
          if (batch.isEmpty) continue;
          try {
            final results = await _translateBatch(batch);
            var stored = 0;
            for (final item in batch) {
              final translated = results[item.template];
              if (translated != null &&
                  _placeholdersOf(translated).length ==
                      _placeholdersOf(item.template).length &&
                  _placeholdersOf(translated)
                      .containsAll(_placeholdersOf(item.template))) {
                _store(item.lang, item.template, translated);
                stored++;
              } else {
                // 占位被引擎吞掉/译文缺失：不缓存坏译文，冷却后重试。
                _failedUntil['${item.lang}\u0000${item.template}'] =
                    DateTime.now().add(_failureCooldown);
              }
            }
            if (stored > 0) {
              _scheduleSave();
              _bumpRevisionDebounced();
            }
          } catch (_) {
            // 引擎链全失败（离线/全关/限流）：整批冷却 + 暂停队列，
            // 不逐条轰炸引擎；界面保持英文占位如实呈现未译状态。
            final until = DateTime.now().add(_failureCooldown);
            for (final item in batch) {
              _failedUntil['${item.lang}\u0000${item.template}'] = until;
            }
            _pausedUntil = DateTime.now().add(_pauseAfterFailure);
            _pauseTimer = Timer(_pauseAfterFailure, _pump);
            break;
          }
        }
      } finally {
        _working = false;
        if (_queue.isNotEmpty) _pump();
      }
    });
  }

  /// 取一批同语种待译模板：单行短句合并编号行一请求（≤40 条/
  /// ≤3500 字），多行/长文单独一请求防编号解析错位。
  static List<({String lang, String template})> _takeBatch() {
    final batch = <({String lang, String template})>[];
    var chars = 0;
    while (_queue.isNotEmpty && batch.length < 40) {
      final item = _queue.first;
      _queue.removeAt(0);
      _queued.remove('${item.lang}\u0000${item.template}');
      if (_cache[item.lang]?.containsKey(item.template) ?? false) continue;
      final failed = _failedUntil['${item.lang}\u0000${item.template}'];
      if (failed != null && DateTime.now().isBefore(failed)) continue;
      if (batch.isNotEmpty &&
          (item.lang != batch.first.lang ||
              item.template.contains('\n') ||
              item.template.length > 800 ||
              chars + item.template.length > 3500)) {
        _queue.insert(0, item);
        _queued.add('${item.lang}\u0000${item.template}');
        break;
      }
      batch.add(item);
      chars += item.template.length;
      if (item.template.contains('\n') || item.template.length > 800) break;
    }
    return batch;
  }

  /// 批量翻译：编号行合并送译并按编号拆回；编号被引擎弄乱时
  /// 二分重试，单条直接用原文结果。引擎抛错原样上抛（整批冷却）。
  static Future<Map<String, String>> _translateBatch(
    List<({String lang, String template})> batch,
  ) async {
    final target = translateTargetOf(batch.first.lang);
    if (batch.length == 1) {
      final text = await _translator!(batch.first.template, target);
      return {batch.first.template: text.trim()};
    }
    final numbered = [
      for (var i = 0; i < batch.length; i++) '${i + 1}. ${batch[i].template}',
    ].join('\n');
    final out = await _translator!(numbered, target);
    final parsed = parseNumberedBatch(out, batch.length);
    if (parsed != null) {
      return {
        for (var i = 0; i < batch.length; i++) batch[i].template: parsed[i],
      };
    }
    final half = batch.length ~/ 2;
    return {
      ...await _translateBatch(batch.sublist(0, half)),
      ...await _translateBatch(batch.sublist(half)),
    };
  }

  /// 解析编号行译文：每行「N. 译文」，续行并入上一条；
  /// 编号缺失/重复/为空返回 null（调用方二分重试）。
  @visibleForTesting
  static List<String>? parseNumberedBatch(String out, int count) {
    final results = List<String?>.filled(count, null);
    var current = -1;
    for (final line in out.split('\n')) {
      final match = RegExp(r'^\s*(\d+)\s*[.)、:：]\s*(.*)$').firstMatch(line);
      if (match != null) {
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= count || results[index] != null) {
          return null;
        }
        current = index;
        results[index] = match.group(2)!.trim();
      } else if (current >= 0 && line.trim().isNotEmpty) {
        results[current] = '${results[current]} ${line.trim()}';
      }
    }
    if (results.any((r) => r == null || r.isEmpty)) return null;
    return [for (final r in results) r!];
  }

  static Set<int> _placeholdersOf(String text) => {
    for (final m in RegExp(r'\{(\d+)\}').allMatches(text))
      int.parse(m.group(1)!),
  };

  @visibleForTesting
  static void debugResetRuntime() {
    _cache.clear();
    _queue.clear();
    _queued.clear();
    _failedUntil.clear();
    _pausedUntil = null;
    _translator = null;
    _systemLocales = null;
    _cacheDir = null;
    _cacheLoaded = false;
    _revisionTimer?.cancel();
    _saveTimer?.cancel();
    _pauseTimer?.cancel();
  }

  @visibleForTesting
  static int get debugQueueLength => _queue.length;

  @visibleForTesting
  static String? debugCached(String lang, String template) =>
      _cache[lang]?[template];
}

/// 动态片段遮罩：数字/版本/网址/@账号/含斜杠的仓库名路径/引号内
/// 内容/异常尾巴换成 {0}{1}…，返回模板与原值表。模板无字母时
/// （纯符号/纯动态值）原样返回不送译。
@visibleForTesting
({String template, List<String> values}) maskUiTemplate(String source) {
  final values = <String>[];
  String mask(String value) {
    values.add(value);
    return '{${values.length - 1}}';
  }

  var text = source;
  // 异常尾巴整段遮罩：错误详情（含路径/主机名）不送翻译引擎，
  // 界面保留原文错误、只译前面的说明。
  text = text.replaceAllMapped(
    RegExp(
      r'^(.{1,60}?[:：])\s*(.*(?:Exception|Error|Failed host lookup|Connection refused|timed out|Handshake).*)$',
      dotAll: true,
    ),
    (m) => '${m.group(1)} ${mask(m.group(2)!.trim())}',
  );
  // 引号内内容（搜索词/主题名等用户输入）遮罩，保留引号本身。
  text = text.replaceAllMapped(
    RegExp(r'「([^」]{1,80})」|“([^”]{1,80})”|"([^"]{1,80})"'),
    (m) {
      final inner = m.group(1) ?? m.group(2) ?? m.group(3)!;
      final quote = m.group(0)!;
      return '${quote[0]}${mask(inner)}${quote[quote.length - 1]}';
    },
  );
  // 网址/邮箱/@账号/含斜杠路径与仓库名/文件名。
  text = text.replaceAllMapped(
    RegExp(
      r'https?://\S+|www\.\S+|[\w.+-]+@[\w-]+\.[\w.]+|@[\w-]+|[\w.-]+/[\w./-]+|[\w-]+\.(?:apk|json|zip|tar|gz|txt|log|png|jpg)\b',
    ),
    (m) => mask(m.group(0)!),
  );
  // 版本号与长十六进制/带数字的标识符。
  text = text.replaceAllMapped(
    RegExp(
      r'(?<!\{)\bv?\d+\.\d+(?:\.\d+)*\b(?!\})|\b(?=[0-9a-f]*\d)[0-9a-f]{7,}\b',
    ),
    (m) => mask(m.group(0)!),
  );
  // 数字（含小数/百分比/容量单位）。
  text = text.replaceAllMapped(
    RegExp(r'(?<!\{)\d+(?:[.,]\d+)?(?:\s?(?:%|KB|MB|GB|TB|B))?(?!\})'),
    (m) => mask(m.group(0)!),
  );
  if (!RegExp(r'[A-Za-z\u4e00-\u9fff]').hasMatch(text)) {
    return (template: source, values: const []);
  }
  return (template: text, values: values);
}

/// 把译文模板的 {0}{1}… 还原为原值；占位缺失返回 null。
@visibleForTesting
String? restoreUiTemplate(String translated, List<String> values) {
  // 引擎可能把占位写成全角｛０｝，先归一再还原。
  var text = translated.replaceAllMapped(RegExp(r'[｛｝０-９]'), (m) {
    final c = m.group(0)!;
    if (c == '｛') return '{';
    if (c == '｝') return '}';
    return '${c.codeUnitAt(0) - 0xFF10}';
  });
  for (var i = 0; i < values.length; i++) {
    final pattern = RegExp('\\{\\s*$i\\s*\\}');
    if (!pattern.hasMatch(text)) return null;
    text = text.replaceAll(pattern, values[i]);
  }
  return text;
}

/// 双语取词扩展到全部语种：tr('发现', 'Discover')。
/// 简体取中文、English 取英文、其他语种查核心词典/译文缓存，
/// 未译先显示英文（繁體显示简体）并入队运行时翻译，译好自动换字。
String tr(String zh, String en) {
  final lang = L10n.effective;
  if (lang == 'zh') return zh;
  if (lang == 'en') return en;
  final core = coreUiTranslation(lang, zh, en);
  if (core != null) return core;
  // 繁體/日/韩从中文译（语义更准），其余从英文译。
  final source = (lang == 'zh-TW' || lang == 'ja' || lang == 'ko') ? zh : en;
  final masked = maskUiTemplate(source);
  final fallback = lang == 'zh-TW' ? zh : en;
  if (masked.values.isEmpty && masked.template == source) {
    // 无动态片段：模板即原文。纯符号/纯数字不送译。
    if (!RegExp(r'[A-Za-z\u4e00-\u9fff]').hasMatch(source)) return fallback;
  }
  final cached = L10n._cache[lang]?[masked.template];
  if (cached != null) {
    return restoreUiTemplate(cached, masked.values) ?? fallback;
  }
  L10n._enqueue(lang, masked.template);
  return fallback;
}

/// 限流恢复人话（小改进 6）：「约 X 分钟后恢复（HH:mm）」；
/// 不足 1 分钟说「约 X 秒后恢复」；已到恢复时刻不附加。
String rateLimitRecoveryHint(DateTime? resetAt, {DateTime? now}) {
  if (resetAt == null) return '';
  final remain = resetAt.difference(now ?? DateTime.now());
  if (remain <= Duration.zero) return '';
  final hh = resetAt.hour.toString().padLeft(2, '0');
  final mm = resetAt.minute.toString().padLeft(2, '0');
  if (remain < const Duration(minutes: 1)) {
    return tr(
      '，约 ${remain.inSeconds} 秒后恢复（$hh:$mm）',
      ', recovering in about ${remain.inSeconds}s ($hh:$mm)',
    );
  }
  final minutes = (remain.inSeconds / 60).ceil();
  return tr(
    '，约 $minutes 分钟后恢复（$hh:$mm）',
    ', recovering in about $minutes min ($hh:$mm)',
  );
}
