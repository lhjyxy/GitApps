// 设置/画像台账：主题（含纯黑）、24 语言、减动效、收藏与
// 推荐信号台账的纯逻辑 + JSON 持久化形态。底层与安卓同名同义：
// 语言表与安卓 uiLanguages 一致（24 种），信号权重走 recommend_logic。
library;

import 'dart:convert';

import 'translate_recommend_auth/recommend_logic.dart';

enum ThemeChoice { system, light, dark, pureBlack }

/// 24 种界面语言（与安卓 uiLanguages 逐项一致，code 为持久化值）。
const uiLanguages24 = <(String, String)>[
  ('zh', '简体中文'),
  ('zh-TW', '繁體中文'),
  ('en', 'English'),
  ('ja', '日本語'),
  ('ko', '한국어'),
  ('de', 'Deutsch'),
  ('fr', 'Français'),
  ('es', 'Español'),
  ('pt', 'Português'),
  ('ru', 'Русский'),
  ('ar', 'العربية'),
  ('hi', 'हिन्दी'),
  ('id', 'Bahasa Indonesia'),
  ('vi', 'Tiếng Việt'),
  ('th', 'ภาษาไทย'),
  ('it', 'Italiano'),
  ('nl', 'Nederlands'),
  ('pl', 'Polski'),
  ('tr', 'Türkçe'),
  ('uk', 'Українська'),
  ('fa', 'فارسی'),
  ('ur', 'اردو'),
  ('bn', 'বাংলা'),
  ('ms', 'Bahasa Melayu'),
];

bool isRtlLanguage(String code) => const {'ar', 'fa', 'ur'}.contains(code);

/// 画像台账：每仓库累计信号分 + 收藏集，本地持久化不外发。
/// 下载后星标最强（6.5），停留弱探针——权重全走 signalBaseScore。
class ProfileLedger {
  ProfileLedger({Map<String, double>? scores, Set<String>? favorites, Set<String>? seen, List<String>? recent, Map<String, String>? updateRules, Set<String>? hidden})
    : scores = scores ?? {},
      favorites = favorites ?? {},
      seen = seen ?? {},
      recent = recent ?? [],
      updateRules = updateRules ?? {},
      hidden = hidden ?? {};
  final Map<String, double> scores;
  final Set<String> favorites;
  final Set<String> seen;
  final List<String> recent;
  final Map<String, String> updateRules;
  final Set<String> hidden;

  void record(String repo, RecoSignal signal) {
    scores[repo] = (scores[repo] ?? 0) + signalBaseScore(signal);
    if (signal == RecoSignal.favorite) favorites.add(repo);
    if (signal == RecoSignal.unfavorite) favorites.remove(repo);
  }

  bool toggleFavorite(String repo) {
    final now = !favorites.contains(repo);
    record(repo, now ? RecoSignal.favorite : RecoSignal.unfavorite);
    return now;
  }

  void recordRecent(String repo) {
    recent.remove(repo);
    recent.insert(0, repo);
    if (recent.length > 50) recent.removeRange(50, recent.length);
  }

  /// 推荐加权：台账分封顶 ±8 防单仓霸榜。
  double boostFor(String repo) => (scores[repo] ?? 0).clamp(-8, 8).toDouble();

  Map<String, Object?> toJson() => {
    'scores': scores,
    'favorites': favorites.toList()..sort(),
    'seen': seen.toList()..sort(),
    'recent': recent.take(50).toList(),
    'updateRules': updateRules,
    'hidden': hidden.toList()..sort(),
  };

  static ProfileLedger fromJson(Object? j) {
    if (j is! Map) return ProfileLedger();
    final s = j['scores'];
    final f = j['favorites'];
    return ProfileLedger(
      scores: {
        if (s is Map)
          for (final e in s.entries)
            if (e.value is num) '${e.key}': (e.value as num).toDouble(),
      },
      favorites: {
        if (f is List)
          for (final e in f) '$e',
      },
      seen: {
        if (j['seen'] is List)
          for (final e in j['seen'] as List) '$e',
      },
      recent: [
        if (j['recent'] is List)
          for (final e in (j['recent'] as List).take(50)) '$e',
      ],
      updateRules: {
        if (j['updateRules'] is Map)
          for (final e in (j['updateRules'] as Map).entries)
            '${e.key}': '${e.value}',
      },
      hidden: {
        if (j['hidden'] is List)
          for (final e in j['hidden'] as List) '$e',
      },
    );
  }
}

class AppSettings {
  AppSettings({
    this.theme = ThemeChoice.system,
    this.language = 'system',
    this.reduceMotion = false,
    this.assetPattern = '',
    this.gridView = false,
    ProfileLedger? ledger,
  }) : ledger = ledger ?? ProfileLedger();
  ThemeChoice theme;

  /// 'system' 或 uiLanguages24 之一。
  String language;
  bool reduceMotion;
  String assetPattern;
  bool gridView;
  final ProfileLedger ledger;

  String encode() => jsonEncode({
    'theme': theme.name,
    'language': language,
    'reduceMotion': reduceMotion,
    'assetPattern': assetPattern,
    'gridView': gridView,
    'ledger': ledger.toJson(),
  });

  static AppSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) return AppSettings();
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return AppSettings();
      final lang = '${j['language'] ?? 'system'}';
      return AppSettings(
        theme: ThemeChoice.values.firstWhere(
          (t) => t.name == j['theme'],
          orElse: () => ThemeChoice.system,
        ),
        language: lang == 'system' || uiLanguages24.any((l) => l.$1 == lang)
            ? lang
            : 'system',
        reduceMotion: j['reduceMotion'] == true,
        assetPattern: '${j['assetPattern'] ?? ''}',
        gridView: j['gridView'] == true,
        ledger: ProfileLedger.fromJson(j['ledger']),
      );
    } catch (_) {
      return AppSettings();
    }
  }
}

/// 系统减动效与应用内开关双路合并（任一开即减）。
bool effectiveReduceMotion({
  required bool inApp,
  required bool systemDisableAnimations,
}) => inApp || systemDisableAnimations;
