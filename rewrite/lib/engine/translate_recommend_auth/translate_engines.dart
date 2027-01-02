// 网络翻译引擎链（Windows 接入）：免费免注册引擎逐个实现，
// 链序/缓存/凭据拦截走 translate_logic 纯逻辑。fetcher 可注入
// 便于单测；真机网络失败逐引擎换线，全失败抛错不假装译好。
library;

import 'dart:convert';
import 'dart:io';

import 'translate_logic.dart';

typedef TranslateFetcher = Future<String> Function(Uri uri);

Future<String> _httpGet(Uri uri) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(uri);
    req.headers.set('User-Agent', 'GitApps-Windows');
    final resp = await req.close().timeout(const Duration(seconds: 12));
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      throw TranslateException('HTTP ${resp.statusCode}');
    }
    return body;
  } finally {
    client.close(force: true);
  }
}

/// 单引擎解析（纯函数可测）：google gtx / mymemory / lingva。
String? parseTranslateResponse(String engine, String body) {
  try {
    final j = jsonDecode(body);
    return switch (engine) {
      'google' =>
        j is List && j.isNotEmpty && j.first is List
            ? [
                for (final seg in j.first as List)
                  if (seg is List && seg.isNotEmpty) '${seg.first}',
              ].join()
            : null,
      'mymemory' =>
        j is Map
            ? '${(j['responseData'] as Map?)?['translatedText'] ?? ''}'
            : null,
      'lingva' => j is Map ? '${j['translation'] ?? ''}' : null,
      'volcano' => j is Map
          ? '${j['translation'] ?? (j['data'] is Map ? (j['data'] as Map)['translation'] ?? '' : '')}'
          : null,
      _ => null,
    };
  } catch (_) {
    return null;
  }
}

Uri? translateEngineUri(String engine, String text, String target) {
  final q = Uri.encodeQueryComponent(text);
  return switch (engine) {
    'google' => Uri.parse(
      'https://translate.googleapis.com/translate_a/single'
      '?client=gtx&sl=auto&tl=$target&dt=t&q=$q',
    ),
    'mymemory' => Uri.parse(
      'https://api.mymemory.translated.net/get?q=$q&langpair=autodetect|$target',
    ),
    'lingva' => Uri.parse('https://lingva.ml/api/v1/auto/$target/$q'),
    _ => null,
  };
}

class TranslateEngineChain {
  TranslateEngineChain({TranslateFetcher? fetcher, TranslateCache? cache, this.enableVolcano = true})
    : _fetch = fetcher ?? _httpGet,
      cache = cache ?? TranslateCache();
  final bool enableVolcano;
  final TranslateFetcher _fetch;
  final TranslateCache cache;

  /// 已实现引擎（其余链上 id 未实现跳过，不假装）。
  static const implemented = ['google', 'volcano', 'mymemory', 'lingva'];

  Future<TranslateResult> translate(String text, String target) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || isMostlyTarget(trimmed, target)) {
      return TranslateResult(text, '原文');
    }
    if (looksLikeCredentialText(trimmed)) {
      throw CredentialTextException();
    }
    final hit = cache.get(target, trimmed);
    if (hit != null) return hit;
    Object? lastError;
    for (final engine in implemented) {
      if (engine == 'volcano') {
        if (!enableVolcano) continue;
        try {
          final body = await _volcanoPost(trimmed, target);
          final out = parseTranslateResponse(engine, body)?.trim() ?? '';
          if (out.isNotEmpty && out != trimmed) {
            final result = TranslateResult(out, engine);
            cache.put(target, trimmed, result);
            return result;
          }
        } catch (e) {
          lastError = e;
        }
        continue;
      }
      final uri = translateEngineUri(engine, trimmed, target);
      if (uri == null) continue;
      try {
        final body = await _fetch(uri);
        final out = parseTranslateResponse(engine, body)?.trim() ?? '';
        if (out.isNotEmpty && out != trimmed) {
          final result = TranslateResult(out, engine);
          cache.put(target, trimmed, result);
          return result;
        }
      } catch (e) {
        lastError = e;
      }
    }
    throw TranslateException('翻译引擎全失败：$lastError');
  }
}

/// 火山翻译：端点必须带尾斜杠，缺斜杠 307 跳转丢 POST 体
/// （Linux 串联实测教训）。观察引擎，失败换线不阻塞。
const volcanoTranslateUrl = 'https://translate.volcengine.com/crx/translate/v1/';

Future<String> _volcanoPost(String text, String target) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.postUrl(Uri.parse(volcanoTranslateUrl));
    req.headers.set('User-Agent', 'GitApps-Windows');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'source_language': 'auto',
      'target_language': target.split('-').first,
      'text': text,
    }));
    final resp = await req.close().timeout(const Duration(seconds: 12));
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      throw TranslateException('volcano HTTP ${resp.statusCode}');
    }
    return body;
  } finally {
    client.close(force: true);
  }
}
