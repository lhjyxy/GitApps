// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// Obtainium 导入/导出互通纯逻辑：导出格式
/// {apps:[{id,url,author,name,preferredApkIndex,
/// additionalSettings}], settings:null}。导入只认
/// github.com 精确主机与合法包名，settings 整段忽略
/// （可能含凭据类配置，不落盘不打日志）。
library;

import 'dart:convert';

class ObtainiumEntry {
  const ObtainiumEntry({
    required this.packageName,
    required this.fullName,
    this.name = '',
  });
  final String packageName;
  final String fullName;
  final String name;
}

class ObtainiumParseResult {
  const ObtainiumParseResult({required this.entries, required this.skipped});
  final List<ObtainiumEntry> entries;
  final int skipped;
}

final _packageRe = RegExp(r'^[a-zA-Z][\w]*(\.[a-zA-Z][\w]*)+$');

ObtainiumParseResult parseObtainiumExport(String text) {
  if (text.length > 10 * 1024 * 1024) {
    throw const FormatException('file too large');
  }
  final decoded = jsonDecode(text);
  if (decoded is! Map || decoded['apps'] is! List) {
    throw const FormatException('not an Obtainium export');
  }
  final apps = decoded['apps'] as List;
  if (apps.length > 5000) throw const FormatException('too many apps');
  final entries = <ObtainiumEntry>[];
  var skipped = 0;
  final seen = <String>{};
  for (final raw in apps) {
    if (raw is! Map) {
      skipped++;
      continue;
    }
    final id = '${raw['id'] ?? ''}'.trim();
    final url = '${raw['url'] ?? ''}'.trim();
    final uri = Uri.tryParse(url);
    if (!_packageRe.hasMatch(id) ||
        uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.toLowerCase() != 'github.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort) {
      skipped++;
      continue;
    }
    final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (seg.length < 2 || !seen.add(id)) {
      skipped++;
      continue;
    }
    var repo = seg[1];
    if (repo.endsWith('.git')) repo = repo.substring(0, repo.length - 4);
    entries.add(
      ObtainiumEntry(
        packageName: id,
        fullName: '${seg[0]}/$repo',
        name: '${raw['name'] ?? ''}'.trim(),
      ),
    );
  }
  return ObtainiumParseResult(entries: entries, skipped: skipped);
}

String buildObtainiumExport(List<ObtainiumEntry> entries) =>
    const JsonEncoder.withIndent('  ').convert({
      'apps': [
        for (final e in entries)
          {
            'id': e.packageName,
            'url': 'https://github.com/${e.fullName}',
            'author': e.fullName.split('/')[0],
            'name': e.name.isEmpty ? e.fullName.split('/')[1] : e.name,
            'preferredApkIndex': 0,
            'additionalSettings': '{}',
          },
      ],
      'settings': null,
    });
